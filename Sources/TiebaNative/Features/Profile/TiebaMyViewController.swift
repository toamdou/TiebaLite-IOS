// 「我的」tab 根屏：系统 insetGrouped 分组列表（导航栏隐藏，内容贴状态栏下）。
// 设计原则：内容层只用系统语义色与原生 cell，强调色只保留一个主题色；
// 不再自绘英雄卡/环境模糊/彩虹 Bento，避免与系统设置页的语言割裂。
import UIKit

final class TiebaMyViewController: UIViewController, TiebaTabReselectable, TiebaNativeScreen {
  private enum Section: Int, CaseIterable, Equatable {
    case account
    case stats
    case common
    case content
    case system
  }

  private let tableView = UITableView(frame: .zero, style: .insetGrouped)
  private let refreshControl = UIRefreshControl()

  /// 根屏不显示大标题「我的」，隐藏整条系统导航栏，内容贴到状态栏下。
  var screenTitle: String? { "" }
  var screenPrefersNavigationBarHidden: Bool { true }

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

  private var commonRows: [TiebaFormRow] = []
  private var contentRows: [TiebaFormRow] = []
  private var systemRows: [TiebaFormRow] = []

  private var visibleSections: [Section] {
    visibleSections(for: loggedIn)
  }

  private func visibleSections(for loggedIn: Bool) -> [Section] {
    loggedIn ? Section.allCases : [.account, .common, .content, .system]
  }

  /// 上次真正渲染到表里的内容快照：viewWillAppear / 资料刷新 / 主题变化都先比对，
  /// 内容相同就不 reloadData（保住滚动位置、避免每次出现闪一下）。
  private struct RenderedSnapshot: Equatable {
    var loggedIn: Bool
    var explicitTint: Bool
    var accountName: String
    var accountSubtitle: String
    var accountAvatarURL: String
    var accountInitial: String
    var stats: [String]
    var common: [TiebaFormRow]
    var content: [TiebaFormRow]
    var system: [TiebaFormRow]
  }
  private var renderedSnapshot: RenderedSnapshot?

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    view.tintColor = TiebaChromeTheme.current.tint
    setupTableView()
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

  /// tab 重选（与探索/热榜的约定一致）：不在顶部先平滑回顶；已在顶部再强制刷新资料。
  func tabReselected() {
    let top = -tableView.adjustedContentInset.top
    if tableView.contentOffset.y > top + 0.5 {
      tableView.setContentOffset(
        CGPoint(x: tableView.contentOffset.x, y: top),
        animated: !TiebaReduceMotion.isEnabled
      )
      return
    }
    guard refreshControl.isRefreshing == false else { return }
    TiebaSceneHaptics.fire("press")
    refreshControl.beginRefreshing()
    let reveal = max(refreshControl.bounds.height, 44)
    tableView.setContentOffset(
      CGPoint(x: tableView.contentOffset.x, y: top - reveal),
      animated: !TiebaReduceMotion.isEnabled
    )
    reload(force: true)
  }

  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    applyThemeChrome()
    applyAccount()
  }

  /// 主题底色 / 主色 / 下拉刷新着色统一入口。
  private func applyThemeChrome() {
    let theme = TiebaChromeTheme.current
    view.backgroundColor = theme.groupedBackground
    tableView.backgroundColor = theme.groupedBackground
    view.tintColor = theme.tint
    refreshControl.tintColor = theme.tint
  }

  /// 底部留白：iOS 26 悬浮底栏（Liquid Glass）会压在通栏表格上，自动安全区未必覆盖
  /// 悬浮栏的全部高度。按底栏 frame 与页面底边的实际重叠补足内容内白（只补安全区
  /// 未覆盖的差额，避免 automatic 调整重复叠加），再加 24pt 呼吸留白，保证「设置 /
  /// 通用设置 / 关于」等末行能滚到栏上方；滚动条内白同步。
  private func applyBottomInset() {
    guard isViewLoaded else { return }
    let safeBottom = view.safeAreaInsets.bottom
    var tabOverlap: CGFloat = 0
    if let tabBar = tabBarController?.tabBar, tabBar.window != nil, !tabBar.isHidden {
      let frame = tabBar.convert(tabBar.bounds, to: view)
      if frame.height > 0 {
        tabOverlap = max(0, view.bounds.maxY - frame.minY)
      }
    }
    let breathing: CGFloat = 24
    let extra = max(0, max(safeBottom, tabOverlap) - safeBottom) + breathing
    if abs(tableView.contentInset.bottom - extra) > 0.5 {
      tableView.contentInset.bottom = extra
    }
    if abs(tableView.verticalScrollIndicatorInsets.bottom - extra) > 0.5 {
      tableView.verticalScrollIndicatorInsets.bottom = extra
    }
  }

  // MARK: - 列表

  private func setupTableView() {
    tableView.translatesAutoresizingMaskIntoConstraints = false
    tableView.backgroundColor = TiebaChromeTheme.current.groupedBackground
    tableView.dataSource = self
    tableView.delegate = self
    tableView.rowHeight = UITableView.automaticDimension
    tableView.estimatedRowHeight = 52
    tableView.alwaysBounceVertical = true
    tableView.sectionHeaderHeight = UITableView.automaticDimension
    tableView.estimatedSectionHeaderHeight = 28
    tableView.register(TiebaFormRowCell.self, forCellReuseIdentifier: TiebaFormRowCell.reuseID)
    tableView.register(TiebaMyAccountCell.self, forCellReuseIdentifier: TiebaMyAccountCell.reuseID)
    tableView.register(TiebaMyStatsCell.self, forCellReuseIdentifier: TiebaMyStatsCell.reuseID)

    refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    tableView.refreshControl = refreshControl

    view.addSubview(tableView)
    // iPad 可读宽度：内容列最多 700pt 居中（两侧留白与页面同一底色）；
    // 窄屏（iPhone / Split View）widthFill 保持铺满原行为。
    let widthFill = tableView.widthAnchor.constraint(equalTo: view.widthAnchor)
    widthFill.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
      tableView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      tableView.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth),
      tableView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor),
      tableView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor),
      tableView.topAnchor.constraint(equalTo: view.topAnchor),
      tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      widthFill,
    ])
  }

  @objc private func handleRefresh() {
    TiebaSceneHaptics.fire("press")
    reload(force: true)
  }

  /// 结束刷新并把程序化拉出的刷新偏移收回静止位（用户手拖时交给橡皮筋自己回）。
  private func endRefreshingAndRestoreTop() {
    refreshControl.endRefreshing()
    let top = -tableView.adjustedContentInset.top
    guard !tableView.isDragging, !tableView.isDecelerating,
      tableView.contentOffset.y < top - 0.5
    else { return }
    tableView.setContentOffset(
      CGPoint(x: tableView.contentOffset.x, y: top),
      animated: !TiebaReduceMotion.isEnabled
    )
  }

  // MARK: - 数据

  private func reload(force: Bool) {
    loggedIn = TiebaUserAPI.isLoggedIn
    account = loggedIn ? currentAccount() : nil
    if profileUid != (account?.uid ?? "") {
      profile = nil
      profileUid = ""
    }
    applyAccount()
    let uid = (account?.uid).flatMap { $0.isEmpty ? nil : $0 } ?? TiebaUserAPI.uid
    guard loggedIn, !uid.isEmpty else {
      profileTaskGeneration += 1
      profileTask?.cancel()
      profileTask = nil
      profileTaskUid = ""
      isLoadingProfile = false
      profile = nil
      profileUid = ""
      endRefreshingAndRestoreTop()
      return
    }
    if !force, profile != nil, profileUid == uid {
      endRefreshingAndRestoreTop()
      return
    }
    // 同 uid 已有在途请求不重复发；切号/换 uid 则作废旧请求并立即拉新账号资料，
    // 否则旧任务期间 isLoadingProfile 会挡住新账号（登出再登录也会漏拉）。
    if isLoadingProfile, profileTaskUid == uid { return }
    profileTask?.cancel()
    isLoadingProfile = true
    profileTaskUid = uid
    profileTaskGeneration += 1
    let generation = profileTaskGeneration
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
      } catch {
        guard let self, !Task.isCancelled, self.profileTaskGeneration == generation,
          TiebaUserAPI.uid == uid
        else { return }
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

  private func applyAccount() {
    let newLoggedIn = TiebaUserAPI.isLoggedIn
    let theme = TiebaChromeTheme.current
    let tint = theme.tint
    let uid = account?.uid ?? TiebaUserAPI.uid
    let nextCommon = buildCommonRows(loggedIn: newLoggedIn, tint: tint)
    let nextContent = buildContentRows(loggedIn: newLoggedIn, uid: uid, tint: tint)
    let nextSystem = buildSystemRows(loggedIn: newLoggedIn, tint: tint)
    let nextSnapshot = RenderedSnapshot(
      loggedIn: newLoggedIn,
      explicitTint: TiebaSettingsForm.tintHex(dark: theme.dark) != nil,
      accountName: newLoggedIn ? displayName : "登录百度账号",
      accountSubtitle: newLoggedIn ? introText() : "同步关注的贴吧、一键签到与收藏夹",
      accountAvatarURL: newLoggedIn ? avatarURL() : "",
      accountInitial: String(displayName.prefix(1)),
      stats: statValues(),
      common: nextCommon,
      content: nextContent,
      system: nextSystem
    )
    guard nextSnapshot != renderedSnapshot else {
      loggedIn = newLoggedIn
      return
    }
    // 旧表内容还停留在上一次快照（结构按 renderedSnapshot.loggedIn 映射）：
    // 登出/登录会增删 stats 段，锚点必须在改状态之前用旧段序抓，否则索引错位。
    let oldSections = visibleSections(for: renderedSnapshot?.loggedIn ?? loggedIn)
    let anchor = captureScrollAnchor(sections: oldSections)
    renderedSnapshot = nextSnapshot
    loggedIn = newLoggedIn
    commonRows = nextCommon
    contentRows = nextContent
    systemRows = nextSystem
    tableView.reloadData()
    tableView.layoutIfNeeded()
    restoreScrollAnchor(anchor)
  }

  // MARK: - 滚动锚点

  private struct ScrollAnchor {
    var section: Section?
    var row: Int?
    var offsetFromRowTop: CGFloat = 0
    var rawOffset: CGFloat = 0
  }

  private func captureScrollAnchor(sections: [Section]) -> ScrollAnchor {
    let offset = tableView.contentOffset.y
    guard let first = tableView.indexPathsForVisibleRows?.sorted().first,
      sections.indices.contains(first.section)
    else {
      return ScrollAnchor(section: nil, row: nil, offsetFromRowTop: 0, rawOffset: offset)
    }
    let top = tableView.rectForRow(at: first).minY
    return ScrollAnchor(
      section: sections[first.section],
      row: first.row,
      offsetFromRowTop: offset - top,
      rawOffset: offset
    )
  }

  private func restoreScrollAnchor(_ anchor: ScrollAnchor) {
    let minY = -tableView.adjustedContentInset.top
    let maxY = max(
      minY,
      tableView.contentSize.height - tableView.bounds.height + tableView.adjustedContentInset.bottom
    )
    var target = anchor.rawOffset
    // 登录态变化会在 account 后插入/移除 stats 段：按 Section 身份找新下标，
    // 而不是死认旧 indexPath（否则会锚到别的段）。
    if let section = anchor.section, let row = anchor.row,
      let newSection = visibleSections.firstIndex(of: section),
      row < tableView.numberOfRows(inSection: newSection)
    {
      let indexPath = IndexPath(row: row, section: newSection)
      target = tableView.rectForRow(at: indexPath).minY + anchor.offsetFromRowTop
    } else if anchor.section != nil, anchor.row != nil {
      // 原锚点行已不存在（例如退出登录丢掉我的帖子行）：退回请求锚点段的段头。
      if let section = anchor.section,
        let newSection = visibleSections.firstIndex(of: section)
      {
        target = tableView.rect(forSection: newSection).minY + anchor.offsetFromRowTop
      }
    }
    target = min(max(target, minY), maxY)
    guard abs(tableView.contentOffset.y - target) > 0.5 else { return }
    tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: target), animated: false)
  }

  private var displayName: String {
    Self.firstNonEmpty(profile?.nameShow, account?.nameShow, account?.name) ?? "贴吧用户"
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

  private func buildCommonRows(loggedIn: Bool, tint: UIColor) -> [TiebaFormRow] {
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
      TiebaFormRow(
        id: "oksign", kind: .link, title: "一键签到", subtitle: signSubtitle,
        icon: "checkmark.seal", iconTint: tint
      ),
      TiebaFormRow(
        id: "threadstore", kind: .link, title: "我的收藏", subtitle: "帖子书签",
        icon: "bookmark", iconTint: tint
      ),
      TiebaFormRow(
        id: "history", kind: .link, title: "浏览历史", subtitle: "最近看过",
        icon: "clock", iconTint: tint
      ),
      TiebaFormRow(
        id: "forums", kind: .link, title: "关注的吧", subtitle: forumSubtitle,
        icon: "square.grid.2x2", iconTint: tint
      ),
    ]
  }

  private func buildContentRows(loggedIn: Bool, uid: String, tint: UIColor) -> [TiebaFormRow] {
    var rows: [TiebaFormRow] = []
    if loggedIn, !uid.isEmpty {
      rows += [
        TiebaFormRow(
          id: "threads", kind: .link, title: "我的帖子", subtitle: nil,
          icon: "doc.text", iconTint: tint
        ),
        TiebaFormRow(
          id: "editProfile", kind: .link, title: "编辑资料", subtitle: nil,
          icon: "pencil", iconTint: tint
        ),
      ]
    }
    rows.append(
      TiebaFormRow(
        id: "blockSettings", kind: .link, title: "屏蔽管理", subtitle: "屏蔽词、用户与贴吧",
        icon: "hand.raised", iconTint: tint
      )
    )
    return rows
  }

  private func buildSystemRows(loggedIn: Bool, tint: UIColor) -> [TiebaFormRow] {
    var rows: [TiebaFormRow] = [
      TiebaFormRow(
        id: "theme", kind: .link, title: "外观与主题", subtitle: "深浅色、主题色与导航栏",
        icon: "paintbrush", iconTint: tint
      ),
    ]
    if loggedIn {
      rows.append(
        TiebaFormRow(
          id: "account", kind: .link, title: "账号管理", subtitle: nil,
          icon: "person.2", iconTint: tint
        )
      )
    }
    rows += [
      TiebaFormRow(
        id: "settings", kind: .link, title: "通用设置", subtitle: "浏览、帖子与内容偏好",
        icon: "gearshape", iconTint: tint
      ),
      TiebaFormRow(
        id: "about", kind: .link, title: "关于 贴吧Lite", subtitle: nil,
        icon: "info.circle", iconTint: tint
      ),
    ]
    return rows
  }

  private func rows(in section: Section) -> [TiebaFormRow] {
    switch section {
    case .common: return commonRows
    case .content: return contentRows
    case .system: return systemRows
    case .account, .stats: return []
    }
  }

  private var formCellContext: TiebaFormCellContext {
    TiebaFormCellContext(
      tint: TiebaChromeTheme.current.tint,
      explicitTint: TiebaSettingsForm.tintHex(dark: TiebaChromeTheme.current.dark) != nil,
      rowDisabled: false,
      onToggle: { _ in },
      onPick: { _ in },
      onRowPress: {},
      onMenuPick: { _ in },
      onTextChange: { _ in },
      onColorChange: { _ in },
      onSlide: { _ in },
      previewFont: { _ in TiebaSimpleText.uiFont(style: .body) }
    )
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
      "theme": .settingsTheme,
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

// MARK: - UITableViewDataSource / Delegate

extension TiebaMyViewController: UITableViewDataSource, UITableViewDelegate {
  func numberOfSections(in tableView: UITableView) -> Int {
    visibleSections.count
  }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    guard visibleSections.indices.contains(section) else { return 0 }
    switch visibleSections[section] {
    case .account, .stats: return 1
    case .common, .content, .system: return rows(in: visibleSections[section]).count
    }
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    guard visibleSections.indices.contains(indexPath.section) else { return UITableViewCell() }
    let section = visibleSections[indexPath.section]
    switch section {
    case .account:
      guard
        let cell = tableView.dequeueReusableCell(
          withIdentifier: TiebaMyAccountCell.reuseID, for: indexPath
        ) as? TiebaMyAccountCell
      else { return UITableViewCell() }
      cell.configure(
        loggedIn: loggedIn,
        name: loggedIn ? displayName : "登录百度账号",
        subtitle: loggedIn ? introText() : "同步关注的贴吧、一键签到与收藏夹",
        avatarURL: loggedIn ? avatarURL() : "",
        initial: String(displayName.prefix(1))
      )
      return cell
    case .stats:
      guard
        let cell = tableView.dequeueReusableCell(
          withIdentifier: TiebaMyStatsCell.reuseID, for: indexPath
        ) as? TiebaMyStatsCell
      else { return UITableViewCell() }
      cell.configure(values: statValues())
      cell.onTap = { [weak self] index in self?.handleStatTap(index) }
      return cell
    case .common, .content, .system:
      let sectionRows = rows(in: section)
      guard sectionRows.indices.contains(indexPath.row),
        let cell = tableView.dequeueReusableCell(
          withIdentifier: TiebaFormRowCell.reuseID, for: indexPath
        ) as? TiebaFormRowCell
      else { return UITableViewCell() }
      cell.apply(sectionRows[indexPath.row], context: formCellContext)
      return cell
    }
  }

  func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    guard visibleSections.indices.contains(section) else { return nil }
    switch visibleSections[section] {
    case .account, .stats: return nil
    case .common: return "常用"
    case .content: return "内容"
    case .system: return "设置"
    }
  }

  func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
    switch visibleSections[section] {
    case .account: return 12
    case .stats: return 12
    default: return UITableView.automaticDimension
    }
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard visibleSections.indices.contains(indexPath.section) else { return }
    let section = visibleSections[indexPath.section]
    switch section {
    case .account:
      handleCardTap()
    case .stats:
      break
    case .common, .content, .system:
      let sectionRows = rows(in: section)
      guard sectionRows.indices.contains(indexPath.row) else { return }
      handleRowPress(sectionRows[indexPath.row].id)
    }
  }
}

// MARK: - 账号/资料头部 cell（原生分组行）

private final class TiebaMyAccountCell: UITableViewCell {
  static let reuseID = "TiebaMyAccountCell"

  private let avatarView = TiebaForumAvatarView(size: 60)
  private let placeholderView = UIView()
  private let placeholderIcon = UIImageView()
  private let nameLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
  private let textStack = UIStackView()

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    backgroundColor = .secondarySystemGroupedBackground
    contentView.backgroundColor = .clear
    selectionStyle = .default

    avatarView.translatesAutoresizingMaskIntoConstraints = false
    placeholderView.translatesAutoresizingMaskIntoConstraints = false
    placeholderView.backgroundColor = .secondarySystemFill
    placeholderView.layer.cornerRadius = 30
    placeholderView.clipsToBounds = true
    placeholderIcon.translatesAutoresizingMaskIntoConstraints = false
    placeholderIcon.image = UIImage(
      systemName: "person.fill",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 26, weight: .regular)
    )
    placeholderIcon.tintColor = .tertiaryLabel
    placeholderIcon.contentMode = .center
    placeholderView.addSubview(placeholderIcon)

    nameLabel.font = UIFontMetrics(forTextStyle: .title2).scaledFont(
      for: .systemFont(ofSize: 22, weight: .semibold)
    )
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.numberOfLines = 0
    nameLabel.lineBreakMode = .byWordWrapping

    subtitleLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
      for: .systemFont(ofSize: 15, weight: .regular)
    )
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = .secondaryLabel
    subtitleLabel.numberOfLines = 0
    subtitleLabel.lineBreakMode = .byWordWrapping

    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = 3
    textStack.translatesAutoresizingMaskIntoConstraints = false
    textStack.addArrangedSubview(nameLabel)
    textStack.addArrangedSubview(subtitleLabel)

    chevron.translatesAutoresizingMaskIntoConstraints = false
    chevron.tintColor = .tertiaryLabel
    chevron.contentMode = .center
    chevron.setContentHuggingPriority(.required, for: .horizontal)
    chevron.setContentCompressionResistancePriority(.required, for: .horizontal)

    contentView.addSubview(avatarView)
    contentView.addSubview(placeholderView)
    contentView.addSubview(textStack)
    contentView.addSubview(chevron)

    NSLayoutConstraint.activate([
      avatarView.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      avatarView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      avatarView.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: 12),
      avatarView.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -12),

      placeholderView.leadingAnchor.constraint(equalTo: avatarView.leadingAnchor),
      placeholderView.trailingAnchor.constraint(equalTo: avatarView.trailingAnchor),
      placeholderView.topAnchor.constraint(equalTo: avatarView.topAnchor),
      placeholderView.bottomAnchor.constraint(equalTo: avatarView.bottomAnchor),
      placeholderIcon.centerXAnchor.constraint(equalTo: placeholderView.centerXAnchor),
      placeholderIcon.centerYAnchor.constraint(equalTo: placeholderView.centerYAnchor),

      textStack.leadingAnchor.constraint(equalTo: avatarView.trailingAnchor, constant: 14),
      textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
      textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14),
      textStack.trailingAnchor.constraint(lessThanOrEqualTo: chevron.leadingAnchor, constant: -8),

      chevron.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      chevron.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      chevron.widthAnchor.constraint(equalToConstant: 12),
      chevron.heightAnchor.constraint(equalToConstant: 18),
    ])
    // 可点单元格把 label/hint 聚合为单元素，VoiceOver 不再逐个朗读内部标签。
    isAccessibilityElement = true
    accessibilityTraits = .button
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(
    loggedIn: Bool,
    name: String,
    subtitle: String,
    avatarURL: String,
    initial: String
  ) {
    nameLabel.text = name
    subtitleLabel.text = subtitle
    subtitleLabel.isHidden = subtitle.isEmpty
    avatarView.isHidden = !loggedIn
    placeholderView.isHidden = loggedIn
    if loggedIn {
      avatarView.configure(url: avatarURL, initial: initial)
    } else {
      // 退出登录：取消在途头像请求并清旧图，避免隐藏视图继续下载/复用残留。
      avatarView.configure(url: "", initial: "")
    }
    accessibilityLabel = subtitle.isEmpty ? name : "\(name)，\(subtitle)"
    accessibilityHint = loggedIn ? "打开个人主页" : "登录百度账号"
  }
}

// MARK: - 社交数据行（关注 / 粉丝 / 帖子）

private final class TiebaMyStatsCell: UITableViewCell {
  static let reuseID = "TiebaMyStatsCell"

  var onTap: ((Int) -> Void)?

  private let stack = UIStackView()
  private var columns: [TiebaMyStatColumn] = []

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    backgroundColor = .secondarySystemGroupedBackground
    contentView.backgroundColor = .clear
    selectionStyle = .none

    stack.axis = .horizontal
    stack.alignment = .fill
    stack.distribution = .fill
    stack.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(stack)

    let titles = ["关注", "粉丝", "帖子"]
    for (index, title) in titles.enumerated() {
      let column = TiebaMyStatColumn(title: title)
      column.onTap = { [weak self] in self?.onTap?(index) }
      columns.append(column)
      stack.addArrangedSubview(column)
      if index < titles.count - 1 {
        let separator = UIView()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.backgroundColor = .separator
        separator.widthAnchor.constraint(equalToConstant: 0.5).isActive = true
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(separator)
        NSLayoutConstraint.activate([
          separator.centerXAnchor.constraint(equalTo: container.centerXAnchor),
          separator.centerYAnchor.constraint(equalTo: container.centerYAnchor),
          separator.heightAnchor.constraint(equalToConstant: 26),
          container.widthAnchor.constraint(equalToConstant: 1),
        ])
        stack.addArrangedSubview(container)
      }
    }
    NSLayoutConstraint.activate([
      columns[1].widthAnchor.constraint(equalTo: columns[0].widthAnchor),
      columns[2].widthAnchor.constraint(equalTo: columns[0].widthAnchor),
    ])

    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      stack.topAnchor.constraint(equalTo: contentView.topAnchor),
      stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 68),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(values: [String]) {
    for (index, column) in columns.enumerated() {
      column.setValue(index < values.count ? values[index] : "0")
    }
  }
}

private final class TiebaMyStatColumn: UIControl {
  private let valueLabel = UILabel()
  private let titleLabel = UILabel()

  var onTap: (() -> Void)?

  init(title: String) {
    super.init(frame: .zero)
    isAccessibilityElement = true
    accessibilityTraits = .button

    valueLabel.font = TiebaFont.tabular(
      UIFontMetrics(forTextStyle: .title3).scaledFont(
        for: .systemFont(ofSize: 20, weight: .semibold)
      )
    )
    valueLabel.adjustsFontForContentSizeCategory = true
    valueLabel.textColor = .label
    valueLabel.textAlignment = .center
    valueLabel.text = "0"
    valueLabel.adjustsFontSizeToFitWidth = true
    valueLabel.minimumScaleFactor = 0.6
    valueLabel.isUserInteractionEnabled = false

    titleLabel.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
      for: .systemFont(ofSize: 12, weight: .regular)
    )
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .secondaryLabel
    titleLabel.textAlignment = .center
    titleLabel.text = title
    titleLabel.isUserInteractionEnabled = false

    let stack = UIStackView(arrangedSubviews: [valueLabel, titleLabel])
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 2
    stack.isUserInteractionEnabled = false
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: centerXAnchor),
      stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 4),
      stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
    ])

    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      backgroundColor = isHighlighted ? .tertiarySystemFill : .clear
    }
  }

  func setValue(_ text: String) {
    valueLabel.text = text
    accessibilityLabel = "\(titleLabel.text ?? "") \(text)"
  }

  @objc private func handleTap() {
    onTap?()
  }
}
