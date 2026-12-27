// 「我的」：身份与统计、常用入口、内容管理、系统设置。
// 保留：登录/切号刷新、资料请求并发与代际保护、RenderedSnapshot 防无效重绘、
// 滚动锚点、tab 重选、下拉刷新、底部安全区/悬浮底栏留白、iPad 700 居中、主题/字号刷新。
import UIKit

/// 快捷入口 / 列表行快照（Equatable，用于 RenderedSnapshot 防无效重绘）。
private struct MenuRow: Equatable {
  let icon: TiebaMenuIcon
  let title: String
  var status: String? = nil
}

final class TiebaMyViewController: UIViewController, TiebaTabReselectable, TiebaNativeScreen {
  private enum Section: Int, CaseIterable, Equatable {
    case account
    case common
    case content
    case system
  }

  private let scrollView = UIScrollView()
  private let contentStack = UIStackView()
  private let refreshControl = UIRefreshControl()
  private let skeletonView = TiebaMySkeletonView(frame: .zero)

  /// 根屏沿用系统导航栏 + 「我的」标题，内容自动让位到导航栏之下。
  var screenTitle: String? { "我的" }

  func screenPrimaryScrollView() -> UIScrollView? { scrollView }

  private var account: TiebaAccountProfile?
  private var profile: TiebaUserProfile?
  private var profileUid = ""
  private var isLoadingProfile = false
  private var profileTask: Task<Void, Never>?
  private var profileTaskUid = ""
  /// 资料请求代际：取消旧任务并立即重发（登出再登录/切号回到同一 uid）时，
  /// 旧任务迟到的 defer 不得清掉新任务的 loading 状态与刷新控件。
  private var profileTaskGeneration = 0
  private var loggedIn = false
  /// 会话变化订阅（登录/切号/登出/资料回填）：登录页是上推表单，关闭后宿主页
  /// 不会收到 viewWillAppear，必须靠广播刷新登录卡片/资料/统计/行。
  private var sessionObserver: TiebaPreferenceObservation?
  private var appearanceObservation: TiebaPreferenceObservation?
  private var contentSizeRegistration: UITraitChangeRegistration?
  /// 首屏资料尚无缓存时展示专属骨架，加载完成（成功/失败）即撤下，避免内容先闪一下。
  private var showingSkeleton = false

  private var commonRows: [MenuRow] = []
  private var contentRows: [MenuRow] = []
  private var systemRows: [MenuRow] = []

  /// 当前滚动列中各分段容器（锚点恢复用）。
  private var sectionViews: [Section: UIView] = [:]
  /// 已构建视图的主题刷新闭包（主题切换/显式 tint 变化时统一重刷按钮/卡片）。
  private var themeAppliers: [() -> Void] = []

  /// 上次真正渲染到视图树里的内容快照：viewWillAppear / 资料刷新 / 主题变化都先比对，
  /// 内容相同就不重建视图（保住滚动位置、避免每次出现闪一下）。
  private struct RenderedSnapshot: Equatable {
    var loggedIn: Bool
    var explicitTint: Bool
    var accountUid: String
    var accountName: String
    var accountSubtitle: String
    var accountHandle: String
    var accountAvatarURL: String
    var accountInitial: String
    var stats: [String]
    var common: [MenuRow]
    var content: [MenuRow]
    var system: [MenuRow]
  }
  private var renderedSnapshot: RenderedSnapshot?

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.largeTitleDisplayMode = .always
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    view.tintColor = TiebaChromeTheme.current.tint
    buildLayout()
    let token = NotificationCenter.default.addObserver(
      forName: TiebaSession.didChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        TiebaUserAPI.refreshLoginSnapshot()
        self.reload(force: true)
      }
    }
    sessionObserver = TiebaPreferenceObservation(observer: token)
    appearanceObservation = TiebaPreferenceChange.observe(keys: [
      TiebaListAppearance.key, "hideMedia", "imageLoadType",
      TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey, TiebaTypography.followsBodyKey,
    ]) { [weak self] in
      self?.handleAppearanceChange()
    }
    contentSizeRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (controller: TiebaMyViewController, _: UITraitCollection) in
      controller.handleAppearanceChange()
    }
    applyThemeChrome()
    reload(force: true)
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    applyThemeChrome()
    applyBottomInset()
    TiebaUserAPI.refreshLoginSnapshot()
    reload(force: false)
    (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyBottomInset()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyBottomInset()
  }

  isolated deinit {
    profileTask?.cancel()
  }

  /// tab 重选（与探索/热榜的约定一致）：不在顶部先平滑回顶；已在顶部再强制刷新资料。
  func tabReselected() {
    let top = -scrollView.adjustedContentInset.top
    if scrollView.contentOffset.y > top + 0.5 {
      scrollView.setContentOffset(
        CGPoint(x: scrollView.contentOffset.x, y: top),
        animated: !TiebaReduceMotion.isEnabled
      )
      return
    }
    guard refreshControl.isRefreshing == false else { return }
    TiebaSceneHaptics.fire("press")
    guard !showingSkeleton else {
      reload(force: true)
      return
    }
    refreshControl.beginRefreshing()
    let reveal = max(refreshControl.bounds.height, 44)
    scrollView.setContentOffset(
      CGPoint(x: scrollView.contentOffset.x, y: top - reveal),
      animated: !TiebaReduceMotion.isEnabled
    )
    reload(force: true)
  }

  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    applyThemeChrome()
    if showingSkeleton {
      skeletonView.applyTheme()
      return
    }
    applyAccount()
    applyThemeAppliers()
  }

  // MARK: - 布局

  private func buildLayout() {
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.backgroundColor = TiebaChromeTheme.current.groupedBackground
    scrollView.alwaysBounceVertical = true
    scrollView.keyboardDismissMode = .onDrag
    view.addSubview(scrollView)

    contentStack.axis = .vertical
    contentStack.alignment = .fill
    contentStack.spacing = 0
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    scrollView.addSubview(contentStack)

    NSLayoutConstraint.activate([
      scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scrollView.topAnchor.constraint(equalTo: view.topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      contentStack.topAnchor.constraint(
        equalTo: scrollView.contentLayoutGuide.topAnchor,
        constant: TiebaDesignSystem.Space.m),
      contentStack.bottomAnchor.constraint(
        equalTo: scrollView.contentLayoutGuide.bottomAnchor,
        constant: -TiebaDesignSystem.Space.l),
      contentStack.centerXAnchor.constraint(equalTo: scrollView.safeAreaLayoutGuide.centerXAnchor),
      contentStack.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaProfileMetrics.contentMaxWidth),
      contentStack.leadingAnchor.constraint(
        greaterThanOrEqualTo: scrollView.safeAreaLayoutGuide.leadingAnchor,
        constant: TiebaDesignSystem.Space.m),
      contentStack.trailingAnchor.constraint(
        lessThanOrEqualTo: scrollView.safeAreaLayoutGuide.trailingAnchor,
        constant: -TiebaDesignSystem.Space.m),
    ])
    let fillWidth = contentStack.widthAnchor.constraint(
      equalTo: scrollView.safeAreaLayoutGuide.widthAnchor,
      constant: -TiebaDesignSystem.Space.m * 2
    )
    fillWidth.priority = UILayoutPriority(999)
    fillWidth.isActive = true

    refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    scrollView.refreshControl = refreshControl

    skeletonView.translatesAutoresizingMaskIntoConstraints = false
    skeletonView.isHidden = true
    view.addSubview(skeletonView)
    NSLayoutConstraint.activate([
      skeletonView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      skeletonView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      skeletonView.topAnchor.constraint(equalTo: view.topAnchor),
      skeletonView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
  }

  @objc private func handleRefresh() {
    TiebaSceneHaptics.fire("press")
    reload(force: true)
  }

  /// 主题底色 / 主色 / 刷新控件着色统一入口。
  private func applyThemeChrome() {
    let theme = TiebaChromeTheme.current
    view.backgroundColor = theme.groupedBackground
    scrollView.backgroundColor = theme.groupedBackground
    view.tintColor = theme.tint
    refreshControl.tintColor = theme.tint
  }

  private func applyThemeAppliers() {
    for applier in themeAppliers { applier() }
  }

  /// 底部留白：iOS 26 悬浮底栏可能压在内容上，自动安全区未必覆盖其全部高度；
  /// 按底栏 frame 与页面底边的真实重叠补足自动安全区未覆盖的差额，再加 24pt 呼吸留白。
  private func applyBottomInset() {
    guard isViewLoaded else { return }
    let safeBottom = max(view.safeAreaInsets.bottom, 0)
    let total = TiebaLayout.bottomOverlayInset(
      in: view, tabBarController: tabBarController, spacing: TiebaDesignSystem.Space.l)
    let extra = max(0, total - safeBottom)
    if abs(scrollView.contentInset.bottom - extra) > 0.5 {
      scrollView.contentInset.bottom = extra
    }
    if abs(scrollView.verticalScrollIndicatorInsets.bottom - extra) > 0.5 {
      scrollView.verticalScrollIndicatorInsets.bottom = extra
    }
  }

  /// 结束刷新并把程序化拉出的刷新偏移收回静止位（用户手拖时交给橡皮筋自己回）。
  private func endRefreshingAndRestoreTop() {
    refreshControl.endRefreshing()
    let top = -scrollView.adjustedContentInset.top
    guard !scrollView.isDragging, !scrollView.isDecelerating,
      scrollView.contentOffset.y < top - 0.5
    else { return }
    scrollView.setContentOffset(
      CGPoint(x: scrollView.contentOffset.x, y: top),
      animated: !TiebaReduceMotion.isEnabled
    )
  }

  /// 当前 uid 还没有可用资料且视图里也还没有该 uid 的登录态内容时才展示骨架：
  /// 冷启动 / 登录成功 / 切号首屏展示；同 uid 刷新（含失败后下拉重试）保留现有内容不闪。
  private func shouldShowProfileSkeleton(uid: String) -> Bool {
    guard profile == nil else { return false }
    guard let snapshot = renderedSnapshot else { return true }
    return !snapshot.loggedIn || snapshot.accountUid != uid
  }

  private func setSkeletonVisible(_ visible: Bool) {
    guard showingSkeleton != visible else { return }
    showingSkeleton = visible
    skeletonView.isHidden = !visible
    scrollView.isHidden = visible
    if visible {
      view.bringSubviewToFront(skeletonView)
      skeletonView.setNeedsLayout()
    } else {
      view.bringSubviewToFront(scrollView)
    }
  }

  // MARK: - 数据

  private func reload(force: Bool) {
    loggedIn = TiebaUserAPI.isLoggedIn
    account = loggedIn ? currentAccount() : nil
    if profileUid != (account?.uid ?? "") {
      profile = nil
      profileUid = ""
    }
    let uid = (account?.uid).flatMap { $0.isEmpty ? nil : $0 } ?? TiebaUserAPI.uid
    guard loggedIn, !uid.isEmpty else {
      profileTaskGeneration += 1
      profileTask?.cancel()
      profileTask = nil
      profileTaskUid = ""
      isLoadingProfile = false
      profile = nil
      profileUid = ""
      setSkeletonVisible(false)
      applyAccount()
      endRefreshingAndRestoreTop()
      return
    }
    if !force, profile != nil, profileUid == uid {
      setSkeletonVisible(false)
      applyAccount()
      endRefreshingAndRestoreTop()
      return
    }
    // 同 uid 已有在途请求不重复发；切号/换 uid 则作废旧请求并立即拉新账号资料，
    // 否则旧任务期间 isLoadingProfile 会挡住新账号（登出再登录也会漏拉）。
    if isLoadingProfile, profileTaskUid == uid {
      if shouldShowProfileSkeleton(uid: uid) {
        setSkeletonVisible(true)
      }
      return
    }
    profileTask?.cancel()
    isLoadingProfile = true
    profileTaskUid = uid
    profileTaskGeneration += 1
    let generation = profileTaskGeneration
    let shouldShowSkeleton = shouldShowProfileSkeleton(uid: uid)
    if shouldShowSkeleton {
      setSkeletonVisible(true)
    } else {
      setSkeletonVisible(false)
      applyAccount()
    }
    profileTask = Task { @MainActor [weak self] in
      defer {
        if let self, self.profileTaskGeneration == generation {
          self.isLoadingProfile = false
          self.profileTask = nil
          self.profileTaskUid = ""
          self.endRefreshingAndRestoreTop()
        }
      }
      do {
        let result = try await TiebaUserAPI.profile(uid: uid)
        guard let self, !Task.isCancelled, self.profileTaskGeneration == generation,
          TiebaUserAPI.uid == uid
        else { return }
        self.profile = result
        self.profileUid = uid
        self.applyAccount()
        self.setSkeletonVisible(false)
      } catch {
        guard let self, !Task.isCancelled, self.profileTaskGeneration == generation,
          TiebaUserAPI.uid == uid
        else { return }
        if self.showingSkeleton {
          self.applyAccount()
          self.setSkeletonVisible(false)
        }
        let message = TiebaErrorCopy.message(for: error)
        TiebaStatusPill.shared.show(
          message: TiebaErrorCopy.isOffline(error) ? "网络不可用，请检查连接后重试" : message,
          style: .error,
          in: self.view
        )
      }
    }
  }

  private func currentAccount() -> TiebaAccountProfile? {
    let uid = TiebaUserAPI.uid
    var merged = TiebaAccountProfile()
    if let cached = TiebaUserAPI.cachedAccount(), uid.isEmpty || cached.uid == uid {
      merged = cached
    }
    let meta = uid.isEmpty ? TiebaSession.currentAccount() : TiebaSession.account(uid: uid)
    guard !merged.uid.isEmpty || meta != nil || !uid.isEmpty else { return nil }
    if merged.uid.isEmpty { merged.uid = meta?.uid ?? uid }
    if merged.name.isEmpty { merged.name = meta?.name ?? "" }
    if merged.nameShow.isEmpty { merged.nameShow = meta?.nameShow ?? "" }
    if merged.portrait.isEmpty { merged.portrait = meta?.portrait ?? "" }
    if merged.intro.isEmpty { merged.intro = meta?.intro ?? "" }
    if merged.fansNum == 0 { merged.fansNum = meta?.fansNum ?? 0 }
    if merged.concernNum == 0 { merged.concernNum = meta?.concernNum ?? 0 }
    if merged.postNum == 0 { merged.postNum = meta?.postNum ?? 0 }
    return merged
  }

  private static func firstNonEmpty(_ values: String?...) -> String? {
    for value in values {
      if let value, !value.isEmpty { return value }
    }
    return nil
  }

  private var displayName: String {
    Self.firstNonEmpty(profile?.nameShow, account?.nameShow, account?.name) ?? "贴吧用户"
  }

  /// 真实 @handle（优先资料/账号的 name 字段）；没有真实 name 时回退真实 UID，不编造。
  private func handleText() -> String {
    if let raw = Self.firstNonEmpty(profile?.name, account?.name) {
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty {
        return trimmed.hasPrefix("@") ? trimmed : "@\(trimmed)"
      }
    }
    let uid = account?.uid ?? TiebaUserAPI.uid
    return uid.isEmpty ? "" : "UID \(uid)"
  }

  private func introText() -> String {
    let intro = profile?.intro ?? account?.intro ?? ""
    return intro.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func avatarURL() -> String {
    let portrait = profile?.portrait ?? account?.portrait ?? ""
    return TiebaSimpleRowParser.avatarURL(portrait)?.absoluteString ?? ""
  }

  private func statValues() -> [String] {
    [
      profile?.concernNum ?? account?.concernNum ?? 0,
      profile?.fansNum ?? account?.fansNum ?? 0,
      profile?.postNum ?? account?.postNum ?? 0,
    ].map { TiebaForumFormat.count(max($0, 0)) }
  }

  private func applyAccount() {
    let newLoggedIn = TiebaUserAPI.isLoggedIn
    let theme = TiebaChromeTheme.current
    let uid = account?.uid ?? TiebaUserAPI.uid
    let nextCommon = buildCommonRows(loggedIn: newLoggedIn)
    let nextContent = buildContentRows(loggedIn: newLoggedIn, uid: uid)
    let nextSystem = buildSystemRows(loggedIn: newLoggedIn)
    let nextName = newLoggedIn ? displayName : "登录贴吧Lite"
    let nextSnapshot = RenderedSnapshot(
      loggedIn: newLoggedIn,
      explicitTint: TiebaSettingsForm.tintHex(dark: theme.dark) != nil,
      accountUid: newLoggedIn ? uid : "",
      accountName: nextName,
      accountSubtitle: newLoggedIn ? introText() : "同步关注贴吧、签到、收藏和个人资料",
      accountHandle: newLoggedIn ? handleText() : "",
      accountAvatarURL: newLoggedIn ? avatarURL() : "",
      accountInitial: String(newLoggedIn ? displayName.prefix(1) : "贴".prefix(1)),
      stats: statValues(),
      common: nextCommon,
      content: nextContent,
      system: nextSystem
    )
    guard nextSnapshot != renderedSnapshot else {
      loggedIn = newLoggedIn
      return
    }
    // 旧内容还停留在上一次快照（结构按 renderedSnapshot.loggedIn 映射）：
    // 登出/登录会增删 stats（主卡高度变化），锚点必须在改状态之前用旧布局抓。
    let anchor = captureScrollAnchor()
    renderedSnapshot = nextSnapshot
    loggedIn = newLoggedIn
    commonRows = nextCommon
    contentRows = nextContent
    systemRows = nextSystem
    rebuildContent()
    view.layoutIfNeeded()
    restoreScrollAnchor(anchor)
  }

  private func buildCommonRows(loggedIn: Bool) -> [MenuRow] {
    let forums = loggedIn ? TiebaFollowedForums.currentSnapshot() : nil
    var signStatus: String? = loggedIn ? nil : "登录后签到"
    if loggedIn, let forums = TiebaFollowedForums.freshSnapshot(), !forums.isEmpty {
      let signed = forums.filter(\.isSign).count
      signStatus = signed == forums.count ? "今日已全签" : "已签 \(signed)/\(forums.count)"
    }
    return [
      MenuRow(icon: .okSign, title: "一键签到", status: signStatus),
      MenuRow(icon: .threadstore, title: "我的收藏"),
      MenuRow(icon: .history, title: "浏览历史"),
      MenuRow(icon: .forums, title: "关注的吧", status: forums.map { "\($0.count) 个吧" }),
    ]
  }

  private func buildContentRows(loggedIn: Bool, uid: String) -> [MenuRow] {
    var rows: [MenuRow] = []
    if loggedIn, !uid.isEmpty {
      rows.append(MenuRow(icon: .threads, title: "我的帖子"))
    }
    rows.append(MenuRow(icon: .block, title: "屏蔽管理"))
    return rows
  }

  private func buildSystemRows(loggedIn: Bool) -> [MenuRow] {
    var rows: [MenuRow] = []
    if loggedIn {
      rows.append(MenuRow(icon: .account, title: "账号管理", status: "已登录"))
    }
    rows += [
      MenuRow(icon: .settings, title: "通用设置"),
      MenuRow(icon: .about, title: "关于贴吧 Lite", status: "v\(TiebaReleaseAPI.currentVersion())"),
    ]
    return rows
  }

  // MARK: - 内容构建

  private func clearContentStack() {
    for view in contentStack.arrangedSubviews {
      contentStack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
  }

  private func addSection(_ section: Section, title: String?, content: UIView, topSpacing: CGFloat) {
    let container = UIStackView()
    container.axis = .vertical
    container.alignment = .fill
    container.spacing = 0
    container.translatesAutoresizingMaskIntoConstraints = false
    if let title, !title.isEmpty {
      let header = TiebaProfileSectionHeader.make(title)
      container.addArrangedSubview(header)
      container.setCustomSpacing(TiebaDesignSystem.Space.s, after: header)
    }
    container.addArrangedSubview(content)
    sectionViews[section] = container
    if let previous = contentStack.arrangedSubviews.last {
      contentStack.setCustomSpacing(topSpacing, after: previous)
    }
    contentStack.addArrangedSubview(container)
  }

  private func rebuildContent() {
    clearContentStack()
    themeAppliers.removeAll()
    sectionViews.removeAll()

    let profileCard = makeProfileCard()
    addSection(.account, title: nil, content: profileCard, topSpacing: 0)

    addSection(.common, title: "常用功能", content: makeListCard(commonRows), topSpacing: 20)

    if !contentRows.isEmpty {
      let card = makeListCard(contentRows)
      addSection(.content, title: "内容管理", content: card, topSpacing: 20)
    }
    if !systemRows.isEmpty {
      let card = makeListCard(systemRows)
      addSection(.system, title: "系统设置", content: card, topSpacing: 20)
    }
  }

  private func makeProfileCard() -> UIView {
    let isLoggedIn = loggedIn
    let name = isLoggedIn ? displayName : "登录贴吧Lite"
    let card = TiebaMyProfileCardView(
      loggedIn: isLoggedIn,
      name: name,
      handle: isLoggedIn ? handleText() : "",
      intro: isLoggedIn ? introText() : "同步关注贴吧、签到、收藏和个人资料",
      avatarURL: isLoggedIn ? avatarURL() : "",
      initial: String(name.prefix(1)),
      stats: isLoggedIn ? statValues() : []
    )
    card.onOpenProfile = { [weak self] in self?.handleCardTap() }
    card.onEditProfile = { [weak self] in self?.handleRowPress(.editProfile) }
    card.onLogin = { [weak self] in self?.handleCardTap() }
    card.onStatTap = { [weak self] index in self?.handleStatTap(index) }
    themeAppliers.append { [weak card] in card?.applyTheme() }
    return card
  }

  private func makeListCard(_ rows: [MenuRow]) -> UIView {
    let card = TiebaProfileCardView(surface: .primary)
    card.clipsToBounds = true
    let stack = UIStackView()
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 0
    stack.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
      stack.topAnchor.constraint(equalTo: card.topAnchor),
      stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
    ])
    for (index, row) in rows.enumerated() {
      let control = TiebaProfileRowControl()
      control.configure(
        title: row.title,
        icon: row.icon,
        trailingText: row.status,
        showsChevron: true,
        showsSeparator: index < rows.count - 1
      )
      control.onTap = { [weak self] in self?.handleRowPress(row.icon) }
      themeAppliers.append { [weak control] in control?.applyTheme() }
      stack.addArrangedSubview(control)
    }
    return card
  }

  // MARK: - 滚动锚点

  private struct ScrollAnchor {
    var section: Section?
    var offsetFromSectionTop: CGFloat = 0
    var rawOffset: CGFloat = 0
  }

  private func captureScrollAnchor() -> ScrollAnchor {
    let offset = scrollView.contentOffset.y
    let raw = ScrollAnchor(section: nil, offsetFromSectionTop: 0, rawOffset: offset)
    guard !sectionViews.isEmpty, scrollView.bounds.height > 0 else { return raw }
    let contentY = offset + scrollView.adjustedContentInset.top
    var result = raw
    for section in Section.allCases {
      guard let sectionView = sectionViews[section] else { continue }
      let minY = contentStack.frame.minY + sectionView.frame.minY
      if minY <= contentY + 0.5 {
        result = ScrollAnchor(
          section: section,
          offsetFromSectionTop: max(0, contentY - minY),
          rawOffset: offset
        )
      }
    }
    return result
  }

  private func restoreScrollAnchor(_ anchor: ScrollAnchor) {
    let minOffset = -scrollView.adjustedContentInset.top
    let maxOffset = max(
      minOffset,
      scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
    )
    var target = anchor.rawOffset
    // 登录态变化会增删统计列（主卡高度变化）：按 Section 身份找新坐标，
    // 而不是死认旧偏移（否则会锚到别的段）。
    if let section = anchor.section, let sectionView = sectionViews[section] {
      let minY = contentStack.frame.minY + sectionView.frame.minY
      target = minY + anchor.offsetFromSectionTop - scrollView.adjustedContentInset.top
    }
    target = min(max(target, minOffset), maxOffset)
    guard abs(scrollView.contentOffset.y - target) > 0.5 else { return }
    scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: target), animated: false)
  }

  private func handleAppearanceChange() {
    guard isViewLoaded else { return }
    applyThemeChrome()
    applyBottomInset()
    if showingSkeleton {
      skeletonView.setNeedsLayout()
      return
    }
    // 字号/列表外观偏好改变：强制按新字体/外观重建（保留滚动锚点）。
    renderedSnapshot = nil
    applyAccount()
    applyThemeAppliers()
  }

  // MARK: - 动作

  private func handleCardTap() {
    TiebaSceneHaptics.fire("press")
    guard TiebaUserAPI.isLoggedIn else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    TiebaUserAPI.navigateToOwnProfile()
  }

  private func handleStatTap(_ index: Int) {
    let uid = account?.uid ?? TiebaUserAPI.uid
    guard TiebaUserAPI.isLoggedIn, !uid.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    switch index {
    case 0:
      presentSocialSheet(uid: uid, fans: false)
    case 1:
      presentSocialSheet(uid: uid, fans: true)
    case 2:
      TiebaNavigator.shared.navigate(.user(uid: uid, tab: "threads"))
    default:
      break
    }
  }

  private func presentSocialSheet(uid: String, fans: Bool) {
    let controller = TiebaUserSocialViewController(uid: uid, fans: fans)
    let nav = UINavigationController(rootViewController: controller)
    if let sheet = nav.sheetPresentationController {
      sheet.detents = [.large()]
      sheet.prefersGrabberVisible = true
    }
    present(nav, animated: true)
  }

  private func handleRowPress(_ id: TiebaMenuIcon) {
    let uid = account?.uid ?? TiebaUserAPI.uid
    let route: TiebaRoute
    switch id {
    case .threads: route = .user(uid: uid, tab: "threads")
    case .editProfile: route = .editProfile
    case .block: route = .blockSettings
    case .account: route = .account
    case .settings: route = .settings
    case .about: route = .settingsAbout
    case .okSign: route = TiebaUserAPI.isLoggedIn ? .settingsOKSign : .login
    case .threadstore: route = .threadstore
    case .history: route = .history()
    case .forums:
      route = TiebaUserAPI.isLoggedIn && !uid.isEmpty ? .user(uid: uid, tab: "forums") : .index
    default: return
    }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(route)
  }
}

// MARK: - 我的资料主卡（登录：头像 / 名称 / 真实 handle / 简介 / 编辑资料 / 三列统计）
// 未登录：同布局登录引导卡（标题 + 说明 + 主按钮）。

private final class TiebaMyProfileCardView: UIView {
  var onOpenProfile: (() -> Void)?
  var onEditProfile: (() -> Void)?
  var onLogin: (() -> Void)?
  var onStatTap: ((Int) -> Void)?

  private let isLoggedIn: Bool
  private let card = TiebaProfileCardView(surface: .primary)
  private let identityControl = UIControl()
  private let avatarView = TiebaForumAvatarView(size: 76)
  private let placeholderView = TiebaProfileAvatarPlaceholderView(size: 60)
  private let nameLabel = UILabel()
  private let handleLabel = UILabel()
  private let introLabel = UILabel()
  private let editButton = UIButton(type: .system)
  private let statsRow = UIStackView()
  private let loginButton = TiebaProfileButtons.make(
    title: "登录百度账号", systemImage: "person.crop.circle", style: .primary)

  init(
    loggedIn: Bool,
    name: String,
    handle: String,
    intro: String,
    avatarURL: String,
    initial: String,
    stats: [String]
  ) {
    self.isLoggedIn = loggedIn
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    addSubview(card)
    card.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: leadingAnchor),
      card.trailingAnchor.constraint(equalTo: trailingAnchor),
      card.topAnchor.constraint(equalTo: topAnchor),
      card.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    let content = UIStackView()
    content.axis = .vertical
    content.alignment = .fill
    content.spacing = 0
    content.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(content)
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(
        equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      content.trailingAnchor.constraint(
        equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      content.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),
      content.bottomAnchor.constraint(
        equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
    ])

    configureName(name)
    applyTheme()
    if loggedIn {
      buildLoggedIn(
        handle: handle, intro: intro, avatarURL: avatarURL, initial: initial, stats: stats,
        content: content)
    } else {
      buildLoggedOut(intro: intro, content: content)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func configureName(_ name: String) {
    nameLabel.text = name
    nameLabel.font = TiebaSimpleText.font(
      size: isLoggedIn ? 27 : 22, weight: .semibold)
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.numberOfLines = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 0 : 2
    nameLabel.lineBreakMode = .byTruncatingTail
    nameLabel.setContentCompressionResistancePriority(.required, for: .vertical)
  }

  private func buildLoggedIn(
    handle: String,
    intro: String,
    avatarURL: String,
    initial: String,
    stats: [String],
    content: UIStackView
  ) {
    avatarView.translatesAutoresizingMaskIntoConstraints = false
    avatarView.isAccessibilityElement = false
    card.installIdentityBackground(for: avatarView)
    avatarView.configure(url: TiebaProfileCardView.allowsPortrait ? avatarURL : "", initial: initial)

    handleLabel.text = handle
    handleLabel.font = TiebaSimpleText.font(
      size: 13, weight: .regular)
    handleLabel.adjustsFontForContentSizeCategory = true
    handleLabel.textColor = TiebaSelectionTone.secondaryText
    handleLabel.numberOfLines = 0
    handleLabel.lineBreakMode = .byWordWrapping
    handleLabel.isHidden = handle.isEmpty

    introLabel.text = intro
    introLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    introLabel.adjustsFontForContentSizeCategory = true
    introLabel.textColor = TiebaSelectionTone.secondaryText
    introLabel.numberOfLines = 2
    introLabel.lineBreakMode = .byTruncatingTail
    introLabel.isHidden = intro.isEmpty

    let textStack = UIStackView(arrangedSubviews: [nameLabel, handleLabel])
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.isUserInteractionEnabled = false

    let identityRow = UIStackView(arrangedSubviews: [avatarView, textStack])
    identityRow.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
    identityRow.alignment = identityRow.axis == .vertical ? .leading : .center
    identityRow.spacing = TiebaDesignSystem.Space.ms
    identityRow.isUserInteractionEnabled = false
    identityRow.translatesAutoresizingMaskIntoConstraints = false

    identityControl.translatesAutoresizingMaskIntoConstraints = false
    identityControl.backgroundColor = .clear
    identityControl.addSubview(identityRow)
    NSLayoutConstraint.activate([
      identityRow.leadingAnchor.constraint(equalTo: identityControl.leadingAnchor),
      identityRow.trailingAnchor.constraint(equalTo: identityControl.trailingAnchor),
      identityRow.topAnchor.constraint(equalTo: identityControl.topAnchor),
      identityRow.bottomAnchor.constraint(equalTo: identityControl.bottomAnchor),
    ])
    identityControl.addTarget(self, action: #selector(handleIdentity), for: .touchUpInside)
    identityControl.isAccessibilityElement = true
    identityControl.accessibilityTraits = [.button, .header]
    identityControl.accessibilityLabel = [nameLabel.text ?? "", handle, intro].filter { !$0.isEmpty }
      .joined(separator: "，")
    identityControl.accessibilityHint = "打开个人主页"

    editButton.accessibilityLabel = "编辑资料"
    editButton.setImage(UIImage(systemName: TiebaMenuIcon.editProfile.descriptor.symbol), for: .normal)
    editButton.addTarget(self, action: #selector(handleEdit), for: .touchUpInside)
    NSLayoutConstraint.activate([
      editButton.widthAnchor.constraint(equalToConstant: 44),
      editButton.heightAnchor.constraint(equalToConstant: 44),
    ])
    let header = UIStackView(arrangedSubviews: [identityControl, editButton])
    header.alignment = .center
    header.spacing = 8
    content.addArrangedSubview(header)
    content.setCustomSpacing(12, after: header)
    if !intro.isEmpty {
      introLabel.isAccessibilityElement = false
      content.addArrangedSubview(introLabel)
      content.setCustomSpacing(12, after: introLabel)
    }

    let hairline = TiebaProfileHairlineView()
    content.addArrangedSubview(hairline)
    content.setCustomSpacing(TiebaDesignSystem.Space.xs, after: hairline)

    statsRow.axis = .horizontal
    statsRow.alignment = .fill
    statsRow.distribution = .fillEqually
    statsRow.spacing = 0
    statsRow.translatesAutoresizingMaskIntoConstraints = false
    let titles = ["关注", "粉丝", "帖子"]
    for (index, title) in titles.enumerated() {
      let column = TiebaMyStatColumn(title: title)
      let value = stats.indices.contains(index) ? stats[index] : "0"
      column.configure(value: value)
      column.onTap = { [weak self] in self?.onStatTap?(index) }
      statsRow.addArrangedSubview(column)
    }
    content.addArrangedSubview(statsRow)
    updateStatLayout()
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (card: TiebaMyProfileCardView, _: UITraitCollection) in card.updateStatLayout()
    }
  }

  private func updateStatLayout() {
    statsRow.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      ? .vertical : .horizontal
  }

  private func buildLoggedOut(intro: String, content: UIStackView) {
    placeholderView.isAccessibilityElement = false
    placeholderView.translatesAutoresizingMaskIntoConstraints = false

    let subtitleLabel = UILabel()
    subtitleLabel.text = intro
    subtitleLabel.font = TiebaSimpleText.font(
      size: 13, weight: .regular)
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = TiebaSelectionTone.secondaryText
    subtitleLabel.numberOfLines = 0
    subtitleLabel.lineBreakMode = .byWordWrapping

    let textStack = UIStackView(arrangedSubviews: [nameLabel, subtitleLabel])
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xs
    textStack.isUserInteractionEnabled = false

    let header = UIStackView(arrangedSubviews: [placeholderView, textStack])
    header.axis = .horizontal
    header.alignment = .center
    header.spacing = TiebaDesignSystem.Space.ms
    header.translatesAutoresizingMaskIntoConstraints = false
    content.addArrangedSubview(header)
    content.setCustomSpacing(TiebaDesignSystem.Space.m, after: header)

    content.addArrangedSubview(loginButton)
    content.isUserInteractionEnabled = false
    content.accessibilityElementsHidden = true
    let login = UIButton(type: .custom)
    login.translatesAutoresizingMaskIntoConstraints = false
    login.accessibilityLabel = "登录百度账号"
    login.accessibilityHint = intro
    login.addTarget(self, action: #selector(handleLogin), for: .touchUpInside)
    card.addSubview(login)
    NSLayoutConstraint.activate([
      login.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      login.trailingAnchor.constraint(equalTo: card.trailingAnchor),
      login.topAnchor.constraint(equalTo: card.topAnchor),
      login.bottomAnchor.constraint(equalTo: card.bottomAnchor),
    ])
  }

  func applyTheme() {
    card.applyTheme()
    if isLoggedIn {
      editButton.tintColor = TiebaMenuIcon.editProfile.descriptor.color.background
    } else {
      placeholderView.applyTheme()
      TiebaProfileButtons.configure(
        loginButton, title: "登录百度账号", systemImage: "person.crop.circle", style: .primary)
    }
  }

  @objc private func handleIdentity() {
    onOpenProfile?()
  }

  @objc private func handleEdit() {
    onEditProfile?()
  }

  @objc private func handleLogin() {
    onLogin?()
  }
}

// MARK: - 三列统计（值 20 semibold 等宽数字 + 标签 12 弱文字，整列 44+ 命中）

private final class TiebaMyStatColumn: UIControl {
  var onTap: (() -> Void)?

  private let titleText: String
  private let valueLabel = UILabel()
  private let titleLabel = UILabel()
  private let stack = UIStackView()

  init(title: String) {
    self.titleText = title
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityLabel = title

    valueLabel.font = TiebaFont.tabular(
      TiebaSimpleText.font(size: 20, weight: .semibold))
    valueLabel.adjustsFontForContentSizeCategory = true
    valueLabel.textColor = .label
    valueLabel.textAlignment = .center
    valueLabel.numberOfLines = 0
    valueLabel.lineBreakMode = .byCharWrapping

    titleLabel.text = title
    titleLabel.font = TiebaSimpleText.font(
      size: 13, weight: .regular)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = TiebaSelectionTone.secondaryText
    titleLabel.textAlignment = .center
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping

    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = TiebaDesignSystem.Space.xxs
    stack.isUserInteractionEnabled = false
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(valueLabel)
    stack.addArrangedSubview(titleLabel)
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.xs),
      stack.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.xs),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
    ])
    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(value: String) {
    valueLabel.text = value
    accessibilityLabel = titleText
    accessibilityValue = value
  }

  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      alpha = isHighlighted ? 0.55 : 1
    }
  }

  @objc private func handleTap() {
    onTap?()
  }
}

// MARK: - 身份与菜单骨架

private final class TiebaMySkeletonView: TiebaProfileSkeletonContainerView {
  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = true
    backgroundColor = .clear

    let guide = UILayoutGuide()
    addLayoutGuide(guide)
    let stack = UIStackView()
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 0
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)

    NSLayoutConstraint.activate([
      guide.centerXAnchor.constraint(equalTo: centerXAnchor),
      guide.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaProfileMetrics.contentMaxWidth),
      guide.leadingAnchor.constraint(
        greaterThanOrEqualTo: leadingAnchor, constant: TiebaProfileMetrics.pageMargin),
      guide.trailingAnchor.constraint(
        lessThanOrEqualTo: trailingAnchor, constant: -TiebaProfileMetrics.pageMargin),

      stack.topAnchor.constraint(
        equalTo: safeAreaLayoutGuide.topAnchor,
        constant: TiebaDesignSystem.Space.m),
      stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
    ])
    let fillWidth = guide.widthAnchor.constraint(
      equalTo: widthAnchor, constant: -TiebaProfileMetrics.pageMargin * 2)
    fillWidth.priority = UILayoutPriority(999)
    fillWidth.isActive = true

    // 1. 资料主卡占位：头像 / 名称 / handle / 两行简介 / 编辑按钮 / 三列统计
    stack.addArrangedSubview(makeProfileCardSkeleton())
    stack.setCustomSpacing(TiebaDesignSystem.Space.l, after: stack.arrangedSubviews.last!)

    stack.addArrangedSubview(leftBarHolder(width: 72, height: 12))
    stack.setCustomSpacing(8, after: stack.arrangedSubviews.last!)
    stack.addArrangedSubview(makeListCardSkeleton(count: 4))
    stack.setCustomSpacing(20, after: stack.arrangedSubviews.last!)

    // 3. 列表占位：section 小标题 + 两行列表卡片
    stack.addArrangedSubview(leftBarHolder(width: 72, height: 12))
    stack.setCustomSpacing(TiebaDesignSystem.Space.s, after: stack.arrangedSubviews.last!)
    stack.addArrangedSubview(makeListCardSkeleton(count: 2))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme() {
    for card in themeCards { card.applyTheme() }
  }

  private func leftBarHolder(
    width: CGFloat,
    height: CGFloat,
    radius: CGFloat = TiebaDesignSystem.Radius.micro
  ) -> UIView {
    let holder = UIView()
    holder.translatesAutoresizingMaskIntoConstraints = false
    let bone = makeBar(height: height, radius: radius)
    holder.addSubview(bone)
    NSLayoutConstraint.activate([
      bone.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
      bone.topAnchor.constraint(equalTo: holder.topAnchor),
      bone.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
      bone.widthAnchor.constraint(equalToConstant: width),
    ])
    return holder
  }

  private func fullBarHolder(
    height: CGFloat,
    trailingInset: CGFloat = 0,
    radius: CGFloat = TiebaDesignSystem.Radius.micro
  ) -> UIView {
    let holder = UIView()
    holder.translatesAutoresizingMaskIntoConstraints = false
    let bone = makeBar(height: height, radius: radius)
    holder.addSubview(bone)
    NSLayoutConstraint.activate([
      bone.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
      bone.trailingAnchor.constraint(
        equalTo: holder.trailingAnchor, constant: -trailingInset),
      bone.topAnchor.constraint(equalTo: holder.topAnchor),
      bone.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
    ])
    return holder
  }

  private func centeredBarHolder(
    width: CGFloat,
    height: CGFloat,
    radius: CGFloat = TiebaDesignSystem.Radius.micro
  ) -> UIView {
    let holder = UIView()
    holder.translatesAutoresizingMaskIntoConstraints = false
    let bone = makeBar(height: height, radius: radius)
    holder.addSubview(bone)
    NSLayoutConstraint.activate([
      holder.widthAnchor.constraint(equalToConstant: width),
      bone.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
      bone.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
      bone.topAnchor.constraint(equalTo: holder.topAnchor),
      bone.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
    ])
    return holder
  }

  private var themeCards: [TiebaProfileCardView] = []

  private func registerSkeletonCard(_ card: TiebaProfileCardView) -> TiebaProfileCardView {
    themeCards.append(card)
    return card
  }

  private func makeProfileCardSkeleton() -> UIView {
    let card = registerSkeletonCard(TiebaProfileCardView(surface: .primary))
    let content = UIStackView()
    content.axis = .vertical
    content.alignment = .fill
    content.spacing = 0
    content.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(content)
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      content.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),
      content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
    ])

    let avatar = makeBone(radius: 38)
    avatar.widthAnchor.constraint(equalToConstant: 76).isActive = true
    avatar.heightAnchor.constraint(equalToConstant: 76).isActive = true

    let texts = UIStackView()
    texts.axis = .vertical
    texts.alignment = .fill
    texts.spacing = TiebaDesignSystem.Space.s
    texts.addArrangedSubview(leftBarHolder(width: 132, height: 20))
    texts.addArrangedSubview(leftBarHolder(width: 84, height: 12))

    let identityRow = UIStackView(arrangedSubviews: [avatar, texts])
    identityRow.axis = .horizontal
    identityRow.alignment = .center
    identityRow.spacing = TiebaDesignSystem.Space.ms
    content.addArrangedSubview(identityRow)
    content.setCustomSpacing(TiebaDesignSystem.Space.ms, after: identityRow)

    content.addArrangedSubview(fullBarHolder(height: 13, trailingInset: 64))
    content.setCustomSpacing(TiebaDesignSystem.Space.ms, after: content.arrangedSubviews.last!)

    content.addArrangedSubview(fullBarHolder(height: TiebaProfileMetrics.hairline, radius: 0))
    content.setCustomSpacing(TiebaDesignSystem.Space.xs, after: content.arrangedSubviews.last!)

    let statsRow = UIStackView()
    statsRow.axis = .horizontal
    statsRow.alignment = .fill
    statsRow.distribution = .fillEqually
    statsRow.spacing = 0
    for _ in 0..<3 {
      let column = UIStackView()
      column.axis = .vertical
      column.alignment = .center
      column.spacing = TiebaDesignSystem.Space.xs
      column.addArrangedSubview(centeredBarHolder(width: 38, height: 17))
      column.addArrangedSubview(centeredBarHolder(width: 28, height: 11))
      let holder = UIView()
      holder.translatesAutoresizingMaskIntoConstraints = false
      holder.addSubview(column)
      column.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        column.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
        column.topAnchor.constraint(equalTo: holder.topAnchor, constant: TiebaDesignSystem.Space.ms),
        column.bottomAnchor.constraint(
          equalTo: holder.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      ])
      statsRow.addArrangedSubview(holder)
    }
    content.addArrangedSubview(statsRow)
    return card
  }

  private func makeListCardSkeleton(count: Int) -> UIView {
    let card = registerSkeletonCard(TiebaProfileCardView(surface: .primary))
    let content = UIStackView()
    content.axis = .vertical
    content.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(content)
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
      content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
      content.topAnchor.constraint(equalTo: card.topAnchor),
      content.bottomAnchor.constraint(equalTo: card.bottomAnchor),
    ])
    for _ in 0..<count {
      let icon = makeBone(radius: TiebaDesignSystem.Radius.icon)
      icon.widthAnchor.constraint(equalToConstant: 30).isActive = true
      icon.heightAnchor.constraint(equalToConstant: 30).isActive = true
      let row = UIStackView(arrangedSubviews: [icon, leftBarHolder(width: 92, height: 16)])
      row.spacing = 12
      row.alignment = .center
      row.heightAnchor.constraint(equalToConstant: 52).isActive = true
      content.addArrangedSubview(row)
    }
    return card
  }
}
