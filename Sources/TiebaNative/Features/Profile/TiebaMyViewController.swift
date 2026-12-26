// 「我的」tab 根屏（个人中心）：
//   · 资料主卡（账号 + 三列统计合并，未登录同布局登录引导卡）
//   · 快捷功能两列网格（一键签到 / 我的收藏 / 浏览历史 / 关注的吧，中性图标 + 真实状态副标题）
//   · 内容管理 / 系统设置收敛为简洁纵向列表（section 小标题 12–13 弱文字）
//
// 视觉口径：页面底 + 16 圆角细边主卡（无玻璃 / 无大面积渐变 / 无多色图标墙），
// 圆角只用 6 / 10 / 16，间距只用 2 / 4 / 8 / 12 / 16 / 24 / 32，字号走 TiebaDesignSystem.Typography。
// 保留：登录/切号刷新、资料请求并发与代际保护、RenderedSnapshot 防无效重绘、
// 滚动锚点、tab 重选、下拉刷新、底部安全区/悬浮底栏留白、iPad 700 居中、主题/字号刷新。
import UIKit

/// 快捷入口 / 列表行快照（Equatable，用于 RenderedSnapshot 防无效重绘）。
private struct MenuRow: Equatable {
  let id: String
  let title: String
  let subtitle: String
  let icon: String
}

final class TiebaMyViewController: UIViewController, TiebaTabReselectable, TiebaNativeScreen {
  private enum Section: Int, CaseIterable, Equatable {
    case account
    case stats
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

  private var visibleSections: [Section] {
    visibleSections(for: loggedIn)
  }

  private func visibleSections(for loggedIn: Bool) -> [Section] {
    loggedIn ? Section.allCases : [.account, .common, .content, .system]
  }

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
    view.backgroundColor = TiebaListAppearance.pageBackground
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
      TiebaListAppearance.key,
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
    scrollView.backgroundColor = TiebaListAppearance.pageBackground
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
    view.backgroundColor = TiebaListAppearance.pageBackground
    scrollView.backgroundColor = TiebaListAppearance.pageBackground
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
    let intro = Self.firstNonEmpty(profile?.intro, account?.intro) ?? ""
    return intro.isEmpty ? "这个人很懒，还没有填写简介" : intro
  }

  private func avatarURL() -> String {
    let portrait = Self.firstNonEmpty(profile?.portrait, account?.portrait) ?? ""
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
    let signSubtitle: String
    let forumSubtitle: String
    if loggedIn, let forums = TiebaFollowedForums.currentSnapshot(), !forums.isEmpty {
      let signed = forums.filter(\.isSign).count
      signSubtitle = signed >= forums.count ? "今日已全签" : "已签 \(signed)/\(forums.count)"
      forumSubtitle = "\(forums.count) 个吧"
    } else {
      signSubtitle = loggedIn ? "每日签到" : "登录后签到"
      forumSubtitle = loggedIn ? "已关注" : "去逛贴吧"
    }
    return [
      MenuRow(id: "oksign", title: "一键签到", subtitle: signSubtitle, icon: "checkmark.seal"),
      MenuRow(id: "threadstore", title: "我的收藏", subtitle: "帖子书签", icon: "bookmark"),
      MenuRow(id: "history", title: "浏览历史", subtitle: "最近看过", icon: "clock"),
      MenuRow(id: "forums", title: "关注的吧", subtitle: forumSubtitle, icon: "square.grid.2x2"),
    ]
  }

  private func buildContentRows(loggedIn: Bool, uid: String) -> [MenuRow] {
    var rows: [MenuRow] = []
    if loggedIn, !uid.isEmpty {
      rows += [
        MenuRow(id: "threads", title: "我的帖子", subtitle: "", icon: "doc.text"),
        MenuRow(id: "editProfile", title: "编辑资料", subtitle: "", icon: "pencil"),
      ]
    }
    rows.append(
      MenuRow(id: "blockSettings", title: "屏蔽管理", subtitle: "屏蔽词、用户与贴吧", icon: "hand.raised")
    )
    return rows
  }

  private func buildSystemRows(loggedIn: Bool) -> [MenuRow] {
    var rows: [MenuRow] = []
    if loggedIn {
      rows.append(MenuRow(id: "account", title: "账号管理", subtitle: "", icon: "person.2"))
    }
    rows += [
      MenuRow(id: "settings", title: "通用设置", subtitle: "浏览、帖子与内容偏好", icon: "gearshape"),
      MenuRow(id: "about", title: "关于 贴吧Lite", subtitle: "", icon: "info.circle"),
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

    let quickGrid = TiebaMyQuickGridView(items: commonRows)
    quickGrid.onSelect = { [weak self] id in self?.handleRowPress(id) }
    themeAppliers.append { [weak quickGrid] in quickGrid?.applyTheme() }
    addSection(.common, title: "快捷功能", content: quickGrid, topSpacing: TiebaDesignSystem.Space.l)

    if !contentRows.isEmpty {
      let card = makeListCard(contentRows)
      addSection(.content, title: "内容管理", content: card, topSpacing: TiebaDesignSystem.Space.l)
    }
    if !systemRows.isEmpty {
      let card = makeListCard(systemRows)
      addSection(.system, title: "系统设置", content: card, topSpacing: TiebaDesignSystem.Space.l)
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
    card.onEditProfile = { [weak self] in self?.handleRowPress("editProfile") }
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
        subtitle: row.subtitle.isEmpty ? nil : row.subtitle,
        icon: row.icon.isEmpty ? nil : row.icon,
        showsChevron: true,
        showsSeparator: index < rows.count - 1
      )
      let id = row.id
      control.onTap = { [weak self] in self?.handleRowPress(id) }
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
    for section in visibleSections {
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

  private func handleRowPress(_ id: String) {
    let uid = account?.uid ?? TiebaUserAPI.uid
    let routes: [String: TiebaRoute] = [
      "threads": .user(uid: uid, tab: "threads"),
      "editProfile": .editProfile,
      "blockSettings": .blockSettings,
      "account": .account,
      "settings": .settings,
      "about": .settingsAbout,
    ]
    if id == "oksign" {
      TiebaSceneHaptics.fire("press")
      if TiebaUserAPI.isLoggedIn {
        TiebaNavigator.shared.navigate(.settingsOKSign)
      } else {
        TiebaNavigator.shared.navigate(.login)
      }
      return
    }
    if id == "threadstore" {
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.threadstore)
      return
    }
    if id == "history" {
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.history())
      return
    }
    if id == "forums" {
      TiebaSceneHaptics.fire("press")
      if TiebaUserAPI.isLoggedIn, !uid.isEmpty {
        TiebaNavigator.shared.navigate(.user(uid: uid, tab: "forums"))
      } else {
        TiebaNavigator.shared.navigate(.index)
      }
      return
    }
    guard let route = routes[id] else { return }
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
  private let avatarView = TiebaForumAvatarView(size: 64)
  private let placeholderView = TiebaProfileAvatarPlaceholderView(size: 64)
  private let nameLabel = UILabel()
  private let handleLabel = UILabel()
  private let introLabel = UILabel()
  private let editButton = TiebaProfileButtons.make(
    title: "编辑资料", systemImage: "pencil", style: .secondary)
  private let loginButton = TiebaProfileButtons.make(
    title: "登录百度账号", systemImage: "person.crop.circle", style: .primary)
  private var statColumns: [TiebaMyStatColumn] = []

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
      size: TiebaDesignSystem.Typography.titleLarge, weight: .semibold)
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.numberOfLines = 0
    nameLabel.lineBreakMode = .byWordWrapping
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
    avatarView.configure(url: avatarURL, initial: initial)

    handleLabel.text = handle
    handleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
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

    let textStack = UIStackView(arrangedSubviews: [nameLabel, handleLabel, introLabel])
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.isUserInteractionEnabled = false

    let identityRow = UIStackView(arrangedSubviews: [avatarView, textStack])
    identityRow.axis = .horizontal
    identityRow.alignment = .top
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
    identityControl.accessibilityTraits = .button
    identityControl.accessibilityLabel = [nameLabel.text ?? "", intro].filter { !$0.isEmpty }
      .joined(separator: "，")
    identityControl.accessibilityHint = "打开个人主页"

    content.addArrangedSubview(identityControl)
    content.setCustomSpacing(TiebaDesignSystem.Space.ms, after: identityControl)

    editButton.addTarget(self, action: #selector(handleEdit), for: .touchUpInside)
    let editHolder = UIView()
    editHolder.translatesAutoresizingMaskIntoConstraints = false
    editHolder.addSubview(editButton)
    NSLayoutConstraint.activate([
      editButton.leadingAnchor.constraint(equalTo: editHolder.leadingAnchor),
      editButton.topAnchor.constraint(equalTo: editHolder.topAnchor),
      editButton.bottomAnchor.constraint(equalTo: editHolder.bottomAnchor),
      editButton.trailingAnchor.constraint(lessThanOrEqualTo: editHolder.trailingAnchor),
      editButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 108),
    ])
    content.addArrangedSubview(editHolder)
    content.setCustomSpacing(TiebaDesignSystem.Space.ms, after: editHolder)

    let hairline = TiebaProfileHairlineView()
    content.addArrangedSubview(hairline)
    content.setCustomSpacing(TiebaDesignSystem.Space.xs, after: hairline)

    let statsRow = UIStackView()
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
      statColumns.append(column)
      statsRow.addArrangedSubview(column)
    }
    content.addArrangedSubview(statsRow)
  }

  private func buildLoggedOut(intro: String, content: UIStackView) {
    placeholderView.isAccessibilityElement = false
    placeholderView.translatesAutoresizingMaskIntoConstraints = false

    let subtitleLabel = UILabel()
    subtitleLabel.text = intro
    subtitleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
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

    loginButton.addTarget(self, action: #selector(handleLogin), for: .touchUpInside)
    content.addArrangedSubview(loginButton)
  }

  func applyTheme() {
    card.applyTheme()
    if isLoggedIn {
      TiebaProfileButtons.configure(
        editButton, title: "编辑资料", systemImage: "pencil", style: .secondary)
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

// MARK: - 三列统计（值 17 semibold 等宽数字 + 标签 12 弱文字，整列 44+ 命中）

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
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.title, weight: .semibold))
    valueLabel.adjustsFontForContentSizeCategory = true
    valueLabel.textColor = .label
    valueLabel.textAlignment = .center
    valueLabel.numberOfLines = 0
    valueLabel.lineBreakMode = .byCharWrapping

    titleLabel.text = title
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular)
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

// MARK: - 快捷功能两列网格（中性图标 + 标题 + 真实状态副标题）

private final class TiebaMyQuickGridView: UIView {
  var onSelect: ((String) -> Void)?

  private let card = TiebaProfileCardView(surface: .primary)
  private var cells: [TiebaMyQuickCell] = []

  init(items: [MenuRow]) {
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

    let rows = UIStackView()
    rows.axis = .vertical
    rows.alignment = .fill
    rows.spacing = 0
    rows.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(rows)
    NSLayoutConstraint.activate([
      rows.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      rows.trailingAnchor.constraint(equalTo: card.trailingAnchor),
      rows.topAnchor.constraint(equalTo: card.topAnchor),
      rows.bottomAnchor.constraint(equalTo: card.bottomAnchor),
    ])

    var index = 0
    var rowNumber = 0
    while index < items.count {
      let leftItem = items[index]
      let rightItem = index + 1 < items.count ? items[index + 1] : nil
      let leftCell = makeCell(leftItem)
      let row = UIStackView()
      row.axis = .horizontal
      row.alignment = .fill
      row.spacing = 0
      row.translatesAutoresizingMaskIntoConstraints = false
      row.addArrangedSubview(leftCell)

      let divider = UIView()
      divider.translatesAutoresizingMaskIntoConstraints = false
      divider.backgroundColor = TiebaSelectionTone.hairline
      divider.widthAnchor.constraint(equalToConstant: TiebaProfileMetrics.hairline).isActive = true
      if let rightItem {
        let rightCell = makeCell(rightItem)
        row.addArrangedSubview(divider)
        row.addArrangedSubview(rightCell)
        leftCell.widthAnchor.constraint(equalTo: rightCell.widthAnchor).isActive = true
      } else {
        let filler = UIView()
        filler.translatesAutoresizingMaskIntoConstraints = false
        row.addArrangedSubview(divider)
        row.addArrangedSubview(filler)
        leftCell.widthAnchor.constraint(equalTo: filler.widthAnchor).isActive = true
      }
      if rowNumber > 0 {
        rows.addArrangedSubview(makeHorizontalSeparator())
      }
      rows.addArrangedSubview(row)
      rowNumber += 1
      index += 2
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func makeHorizontalSeparator() -> UIView {
    let separator = TiebaProfileHairlineView()
    return separator
  }

  private func makeCell(_ item: MenuRow) -> TiebaMyQuickCell {
    let cell = TiebaMyQuickCell(item: item)
    cell.onTap = { [weak self] id in self?.onSelect?(id) }
    cells.append(cell)
    return cell
  }

  func applyTheme() {
    card.applyTheme()
    for cell in cells { cell.applyTheme() }
  }
}

private final class TiebaMyQuickCell: UIControl {
  var onTap: ((String) -> Void)?

  private let itemID: String
  private let iconView = UIImageView()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()

  init(item: MenuRow) {
    self.itemID = item.id
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityLabel = [item.title, item.subtitle].filter { !$0.isEmpty }
      .joined(separator: "，")

    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.contentMode = .scaleAspectFit
    iconView.isUserInteractionEnabled = false
    iconView.image = UIImage(
      systemName: item.icon,
      withConfiguration: UIImage.SymbolConfiguration(
        pointSize: 19, weight: .regular))

    titleLabel.text = item.title
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .medium)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping

    subtitleLabel.text = item.subtitle
    subtitleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular)
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = TiebaSelectionTone.secondaryText
    subtitleLabel.numberOfLines = 0
    subtitleLabel.lineBreakMode = .byWordWrapping
    subtitleLabel.isHidden = item.subtitle.isEmpty

    let iconHolder = UIView()
    iconHolder.translatesAutoresizingMaskIntoConstraints = false
    iconHolder.isUserInteractionEnabled = false
    iconHolder.addSubview(iconView)
    NSLayoutConstraint.activate([
      iconView.leadingAnchor.constraint(equalTo: iconHolder.leadingAnchor),
      iconView.topAnchor.constraint(equalTo: iconHolder.topAnchor),
      iconView.bottomAnchor.constraint(equalTo: iconHolder.bottomAnchor),
      iconView.trailingAnchor.constraint(lessThanOrEqualTo: iconHolder.trailingAnchor),
      iconView.widthAnchor.constraint(equalToConstant: 22),
      iconView.heightAnchor.constraint(equalToConstant: 22),
    ])

    let stack = UIStackView(arrangedSubviews: [iconHolder, titleLabel, subtitleLabel])
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 0
    stack.isUserInteractionEnabled = false
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.setCustomSpacing(TiebaDesignSystem.Space.s, after: iconHolder)
    stack.setCustomSpacing(TiebaDesignSystem.Space.xxs, after: titleLabel)
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      stack.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 88),
    ])
    applyTheme()
    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme() {
    iconView.tintColor = TiebaSelectionTone.secondaryText
    titleLabel.textColor = .label
    subtitleLabel.textColor = TiebaSelectionTone.secondaryText
    if !isHighlighted { backgroundColor = .clear }
  }

  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      backgroundColor = isHighlighted
        ? TiebaChromeTheme.current.surface(.secondary) : .clear
    }
  }

  @objc private func handleTap() {
    TiebaSceneHaptics.fire("press")
    onTap?(itemID)
  }
}

// MARK: - 专属骨架（结构与最终布局一致：资料主卡 + 快捷网格 2×2 + 两段纵向列表）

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

    // 2. 快捷功能占位：section 小标题 + 2×2 网格卡片
    stack.addArrangedSubview(leftBarHolder(width: 64, height: 12))
    stack.setCustomSpacing(TiebaDesignSystem.Space.s, after: stack.arrangedSubviews.last!)
    stack.addArrangedSubview(makeQuickGridSkeleton())
    stack.setCustomSpacing(TiebaDesignSystem.Space.l, after: stack.arrangedSubviews.last!)

    // 3. 列表占位：section 小标题 + 两行列表卡片
    stack.addArrangedSubview(leftBarHolder(width: 72, height: 12))
    stack.setCustomSpacing(TiebaDesignSystem.Space.s, after: stack.arrangedSubviews.last!)
    stack.addArrangedSubview(makeListCardSkeleton())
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

    let avatar = makeBone(radius: 32)
    avatar.widthAnchor.constraint(equalToConstant: 64).isActive = true
    avatar.heightAnchor.constraint(equalToConstant: 64).isActive = true

    let texts = UIStackView()
    texts.axis = .vertical
    texts.alignment = .fill
    texts.spacing = TiebaDesignSystem.Space.s
    texts.addArrangedSubview(leftBarHolder(width: 132, height: 20))
    texts.addArrangedSubview(leftBarHolder(width: 84, height: 12))
    texts.addArrangedSubview(fullBarHolder(height: 13))
    texts.addArrangedSubview(fullBarHolder(height: 13, trailingInset: 64))

    let identityRow = UIStackView(arrangedSubviews: [avatar, texts])
    identityRow.axis = .horizontal
    identityRow.alignment = .top
    identityRow.spacing = TiebaDesignSystem.Space.ms
    content.addArrangedSubview(identityRow)
    content.setCustomSpacing(TiebaDesignSystem.Space.ms, after: identityRow)

    content.addArrangedSubview(leftBarHolder(width: 108, height: 44, radius: TiebaDesignSystem.Radius.media))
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

  private func makeQuickGridSkeleton() -> UIView {
    let card = registerSkeletonCard(TiebaProfileCardView(surface: .primary))
    let content = UIStackView()
    content.axis = .vertical
    content.alignment = .fill
    content.spacing = TiebaDesignSystem.Space.ms
    content.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(content)
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      content.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),
      content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
    ])
    for _ in 0..<2 {
      let row = UIStackView()
      row.axis = .horizontal
      row.alignment = .fill
      row.distribution = .fillEqually
      row.spacing = TiebaDesignSystem.Space.ms
      for _ in 0..<2 {
        let cell = UIStackView()
        cell.axis = .vertical
        cell.alignment = .fill
        cell.spacing = TiebaDesignSystem.Space.s
        cell.addArrangedSubview(leftBarHolder(width: 22, height: 22, radius: TiebaDesignSystem.Radius.micro))
        cell.addArrangedSubview(leftBarHolder(width: 72, height: 14))
        cell.addArrangedSubview(leftBarHolder(width: 96, height: 11))
        row.addArrangedSubview(cell)
      }
      content.addArrangedSubview(row)
    }
    return card
  }

  private func makeListCardSkeleton() -> UIView {
    let card = registerSkeletonCard(TiebaProfileCardView(surface: .primary))
    let content = UIStackView()
    content.axis = .vertical
    content.alignment = .fill
    content.spacing = TiebaDesignSystem.Space.ms
    content.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(content)
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      content.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),
      content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
    ])
    for _ in 0..<2 {
      let row = UIView()
      row.translatesAutoresizingMaskIntoConstraints = false
      let icon = makeBone(radius: TiebaDesignSystem.Radius.media)
      icon.widthAnchor.constraint(equalToConstant: 30).isActive = true
      icon.heightAnchor.constraint(equalToConstant: 30).isActive = true
      let title = makeBar(height: 14, radius: TiebaDesignSystem.Radius.micro)
      title.widthAnchor.constraint(equalToConstant: 128).isActive = true
      let subtitle = makeBar(height: 11, radius: TiebaDesignSystem.Radius.micro)
      subtitle.widthAnchor.constraint(equalToConstant: 176).isActive = true
      row.addSubview(icon)
      row.addSubview(title)
      row.addSubview(subtitle)
      NSLayoutConstraint.activate([
        icon.leadingAnchor.constraint(equalTo: row.leadingAnchor),
        icon.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        icon.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor),
        icon.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor),
        title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
        title.topAnchor.constraint(equalTo: row.topAnchor),
        title.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor),
        subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
        subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: TiebaDesignSystem.Space.xs),
        subtitle.bottomAnchor.constraint(equalTo: row.bottomAnchor),
        subtitle.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor),
      ])
      content.addArrangedSubview(row)
    }
    return card
  }
}
