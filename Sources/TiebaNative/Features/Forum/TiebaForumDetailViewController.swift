// 吧信息（重构版）：统一子页壳（上下文栏 + 16/700 内容列）；
// 内容分组卡片：资料概览（头像/关注状态/统计）→ 吧管理入口 → 近 7 天趋势（真实统计）
// → 吧等级入口 → 简介 → 吧数据中心（推荐理由/热度）→ 吧信息（名称/吧 ID/浏览器打开）。
// 数据与动作仍走 TiebaForumAPI / TiebaForumStatAPI / 路由；原有幂等发布、刷新、会话切换。
import UIKit

final class TiebaForumDetailViewController: TiebaForumSubpageViewController {
  var screenTitle: String? { "吧信息" }

  /// 1–18 级头衔表入口（F-G）。走壳的右栏项，不额外改共享导航基础设施。
  var screenRightBarItems: [UIBarButtonItem]? {
    let item = UIBarButtonItem(
      image: UIImage(systemName: "list.number"),
      style: .plain,
      target: self,
      action: #selector(openLevelTableFromChrome)
    )
    item.accessibilityLabel = "吧等级头衔"
    item.accessibilityHint = "查看等级头衔与升级经验"
    return [item]
  }

  @objc private func openLevelTableFromChrome() {
    presentLevelTable()
  }

  /// 路由未带吧 ID 时由 bootstrap 解析出的真实 ID：统计/等级与子页路由要用它。
  private var resolvedForumId: String

  private let table = UITableView(frame: .zero, style: .plain)
  private let refreshControl = UIRefreshControl()
  private let stateView = TiebaStateContentView()
  private static let trendSectionTitle = "数据趋势"

  private enum Row {
    case overview
    case management
    case trend
    case levelEntry
    case intro(String)
    case dataCenter(recom: String, hot: String)
    case info(name: String, forumId: String)
  }

  private struct Section {
    let title: String?
    var rows: [Row]
  }

  private var sections: [Section] = []
  private var detail: TiebaForumDetail?
  private var isLoading = false
  private var contentSizeRegistration: UITraitChangeRegistration?

  // F-G：近 7 天活跃/签到趋势（get_statistics，需吧务权限；失败静默隐藏）与
  // 1–18 级头衔表（get_forum_level，高亮当前等级）。
  private var statistics: TiebaForumStatAPI.ForumStatistics?
  private var levelInfo: TiebaForumStatAPI.ForumLevelInfo?
  private var levelProgress: (score: Int, target: Int)?
  private var statisticsRequested = false
  private var levelRequested = false
  private var reloadTask: Task<Void, Never>?
  private var statisticsTask: Task<Void, Never>?
  private var levelTask: Task<Void, Never>?
  /// 账号切换：isLike / 等级 / 吧务统计均是账号相关，切号/登出后清空重拉。
  private var observedSessionUid = ""
  private var reloadSeq = 0
  private var isUserRefresh = false

  isolated deinit {
    reloadTask?.cancel()
    statisticsTask?.cancel()
    levelTask?.cancel()
    NotificationCenter.default.removeObserver(self)
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed else {
      return
    }
    reloadTask?.cancel()
    reloadTask = nil
    statisticsTask?.cancel()
    statisticsTask = nil
    levelTask?.cancel()
    levelTask = nil
    isLoading = false
  }

  init(name: String, forumId: String) {
    let trimmedId = forumId.trimmingCharacters(in: .whitespacesAndNewlines)
    self.resolvedForumId = trimmedId
    super.init(name: name, forumId: forumId, subpageDescription: "资料 · 数据 · 吧等级")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    applyTheme()
    table.dataSource = self
    table.delegate = self
    table.separatorStyle = .none
    table.rowHeight = UITableView.automaticDimension
    table.estimatedRowHeight = 132
    table.sectionHeaderTopPadding = 0
    table.contentInsetAdjustmentBehavior = .never
    table.register(TiebaForumOverviewCell.self, forCellReuseIdentifier: TiebaForumOverviewCell.reuseID)
    table.register(TiebaForumManagementCell.self, forCellReuseIdentifier: TiebaForumManagementCell.reuseID)
    table.register(TiebaForumTrendCell.self, forCellReuseIdentifier: TiebaForumTrendCell.reuseID)
    table.register(TiebaForumLevelEntryCell.self, forCellReuseIdentifier: TiebaForumLevelEntryCell.reuseID)
    table.register(TiebaForumIntroCell.self, forCellReuseIdentifier: TiebaForumIntroCell.reuseID)
    table.register(TiebaForumDataCenterCell.self, forCellReuseIdentifier: TiebaForumDataCenterCell.reuseID)
    table.register(TiebaForumInfoCell.self, forCellReuseIdentifier: TiebaForumInfoCell.reuseID)
    table.register(
      TiebaForumSectionHeaderView.self,
      forHeaderFooterViewReuseIdentifier: TiebaForumSectionHeaderView.reuseID
    )
    refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    table.refreshControl = refreshControl

    stateView.translatesAutoresizingMaskIntoConstraints = false
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.backgroundColor = .clear
    stateView.skeletonVariant = .card
    stateView.skeletonCount = 4
    stateView.skeletonInsets = UIEdgeInsets(
      top: TiebaDesignSystem.Space.s, left: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.l, right: TiebaDesignSystem.Space.m)
    stateView.onButtonPress = { [weak self] id in
      guard id == "retry" else { return }
      self?.detail = nil
      self?.reload()
    }
    contentHost.addSubview(table)
    contentHost.addSubview(stateView)
    TiebaForumReadableColumn.constrain(table, in: contentHost)
    TiebaForumReadableColumn.constrain(stateView, in: contentHost)
    NSLayoutConstraint.activate([
      table.topAnchor.constraint(equalTo: contentHost.topAnchor),
      table.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
      stateView.topAnchor.constraint(equalTo: contentHost.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
    ])
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaForumDetailViewController, _: UITraitCollection) in
      controller.handleContentSizeChange()
    }
    observedSessionUid = TiebaSession.activeUid
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleSessionDidChange(_:)),
      name: TiebaSession.didChangeNotification,
      object: nil
    )
    reload()
  }

  @objc private func handleSessionDidChange(_ notification: Notification) {
    guard isViewLoaded else { return }
    let uid = TiebaSession.activeUid
    guard uid != observedSessionUid else { return }
    observedSessionUid = uid
    reloadSeq &+= 1
    reloadTask?.cancel()
    reloadTask = nil
    statisticsTask?.cancel()
    statisticsTask = nil
    levelTask?.cancel()
    levelTask = nil
    isLoading = false
    isUserRefresh = false
    refreshControl.endRefreshing()
    statisticsRequested = false
    levelRequested = false
    statistics = nil
    levelInfo = nil
    levelProgress = nil
    detail = nil
    sections = []
    updateContextAvatar(raw: "")
    table.reloadData()
    showLoading()
    reload()
  }

  private func applyTheme() {
    applyShellTheme()
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    table.backgroundColor = TiebaChromeTheme.current.groupedBackground
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    stateView.isDark = TiebaChromeTheme.current.dark
  }

  override func refreshMediaVisibility() {
    table.reloadData()
  }

  override func screenThemeDidChange() {
    guard isViewLoaded else { return }
    applyTheme()
    // 只重配可见行的颜色/卡片，不重建表，避免头像/图片重新请求。
    refreshVisibleAppearances()
  }

  private func handleContentSizeChange() {
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    // 字号变化优先刷新可见行与节头（cell 重新测量/重排版）；离屏行滚入时按新字号现配。
    refreshVisibleRows()
    for section in 0..<sections.count {
      (table.headerView(forSection: section) as? TiebaForumSectionHeaderView)?.refreshAppearance()
    }
    table.beginUpdates()
    table.endUpdates()
  }

  private func refreshVisibleAppearances() {
    for cell in table.visibleCells {
      switch cell {
      case let cell as TiebaForumOverviewCell: cell.refreshForumAppearance()
      case let cell as TiebaForumManagementCell: cell.refreshForumAppearance()
      case let cell as TiebaForumTrendCell: cell.refreshForumAppearance()
      case let cell as TiebaForumLevelEntryCell: cell.refreshForumAppearance()
      case let cell as TiebaForumIntroCell: cell.refreshForumAppearance()
      case let cell as TiebaForumDataCenterCell: cell.refreshForumAppearance()
      case let cell as TiebaForumInfoCell: cell.refreshForumAppearance()
      default: break
      }
    }
    for section in 0..<sections.count {
      (table.headerView(forSection: section) as? TiebaForumSectionHeaderView)?.refreshAppearance()
    }
  }

  /// 主题/字号变化：仅重载当前可见行，保留滚动位置与已有 cell。
  private func refreshVisibleRows() {
    let indexPaths = table.indexPathsForVisibleRows ?? []
    guard !indexPaths.isEmpty else { return }
    table.reloadRows(at: indexPaths, with: .none)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyInsets()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyInsets()
  }

  private func applyInsets() {
    let bottom = TiebaLayout.bottomContentInset(safeAreaBottom: view.safeAreaInsets.bottom)
    if abs(table.contentInset.bottom - bottom) > 0.5 {
      table.contentInset.bottom = bottom
    }
    let indicator = UIEdgeInsets(top: 0, left: 0, bottom: bottom, right: 0)
    if table.verticalScrollIndicatorInsets != indicator {
      table.verticalScrollIndicatorInsets = indicator
    }
  }

  // MARK: - 数据

  /// 下拉刷新与首载共用一条路径，只有用户下拉才补刷新触觉（原页面只在 onRefresh 里发）。
  @objc private func handleRefresh() {
    isUserRefresh = true
    // 趋势/等级是附加数据：下拉刷新时允许重取，失败仍静默。
    statisticsRequested = false
    levelRequested = false
    reload()
  }

  @objc private func reload() {
    guard !isLoading else {
      isUserRefresh = false
      refreshControl.endRefreshing()
      return
    }
    guard !forumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !forumId.isEmpty else {
      isUserRefresh = false
      if detail == nil { showUnavailable("缺少吧名或吧 ID，无法加载") }
      refreshControl.endRefreshing()
      return
    }
    isLoading = true
    if detail == nil { showLoading() }
    let knownId = forumId
    let name = forumName
    reloadSeq &+= 1
    let seq = reloadSeq
    reloadTask?.cancel()
    reloadTask = Task { @MainActor [weak self] in
      defer {
        if let self, seq == self.reloadSeq {
          self.isLoading = false
          self.isUserRefresh = false
          self.refreshControl.endRefreshing()
          self.reloadTask = nil
        }
      }
      do {
        let targetId = knownId.isEmpty
          ? try await TiebaForumBoardAPI.resolveForumId(forumName: name) : knownId
        guard !Task.isCancelled, let self else { return }
        guard !targetId.isEmpty else {
          if self.detail == nil { self.showError("无法获取吧信息，请稍后重试") }
          return
        }
        let result = try await TiebaForumAPI.detail(forumId: targetId)
        guard !Task.isCancelled else { return }
        // 幂等发布：下拉刷新拿到与当前完全一致的内容时不动表格（不重建 cell、不丢滚动
        // 位置）；只有内容真的变化才重建 sections 并一次性 reloadData，取代「每次刷新
        // 都整表重载」。
        let unchanged = self.detail.map { Self.sameForumDetail($0, result) } ?? false
        self.detail = result
        self.resolvedForumId = result.forumId.isEmpty ? targetId : result.forumId
        self.updateContextAvatar(raw: result.avatar)
        if !unchanged {
          self.sections = self.buildSections(result)
          self.table.reloadData()
        }
        self.stateView.isHidden = true
        self.table.isHidden = false
        self.loadExtras()
        if self.isUserRefresh { TiebaSceneHaptics.fire("toggle") }
      } catch {
        guard !Task.isCancelled, let self else { return }
        let message = TiebaErrorCopy.message(for: error)
        if TiebaErrorAvailability.isPermanent(error) {
          self.showUnavailable(message)
        } else if self.detail == nil {
          self.showError(message)
        } else {
          TiebaStatusPill.shared.show(message: message, style: .error)
        }
      }
    }
  }

  /// 两次拉取的详情内容是否一致（模型未标 Equatable 且不在本文件，就地逐字段比较）。
  private static func sameForumDetail(_ lhs: TiebaForumDetail, _ rhs: TiebaForumDetail) -> Bool {
    lhs.forumId == rhs.forumId
      && lhs.name == rhs.name
      && lhs.avatar == rhs.avatar
      && lhs.slogan == rhs.slogan
      && lhs.intro == rhs.intro
      && lhs.memberCount == rhs.memberCount
      && lhs.threadCount == rhs.threadCount
      && lhs.postCount == rhs.postCount
      && lhs.isLike == rhs.isLike
      && lhs.hotText == rhs.hotText
      && lhs.recomReason == rhs.recomReason
  }

  private func buildSections(_ detail: TiebaForumDetail) -> [Section] {
    var sections: [Section] = [
      Section(title: nil, rows: [.overview]),
      Section(title: "吧管理", rows: [.management]),
    ]
    sections.append(Section(title: "吧等级", rows: [.levelEntry]))
    if !detail.intro.isEmpty {
      sections.append(Section(title: "简介", rows: [.intro(detail.intro)]))
    }
    if let statistics {
      // 少于两个点画不出折线，整块静默隐藏。
      let activity = statistics.last(7, of: statistics.post)
      if activity.count >= 2 {
        sections.append(Section(title: Self.trendSectionTitle, rows: [.trend]))
      }
    }
    let recom = detail.recomReason.trimmingCharacters(in: .whitespacesAndNewlines)
    let hot = detail.hotText.trimmingCharacters(in: .whitespacesAndNewlines)
    if !recom.isEmpty || !hot.isEmpty {
      sections.append(Section(title: "吧数据中心", rows: [.dataCenter(recom: recom, hot: hot)]))
    }
    sections.append(Section(title: "吧信息", rows: [
      .info(name: forumName, forumId: detail.forumId.isEmpty ? resolvedForumId : detail.forumId),
    ]))
    return sections
  }

  // MARK: - 附加数据（趋势 / 吧等级，失败静默）

  /// 详情主体加载完再 best-effort 拉统计与等级：两者都缺也不影响页面主体。
  private func loadExtras() {
    guard let numericId = Int64(resolvedForumId), numericId > 0 else { return }
    if !statisticsRequested {
      statisticsRequested = true
      statisticsTask?.cancel()
      statisticsTask = Task { @MainActor [weak self] in
        // get_statistics 需要吧务权限：普通吧友会报错，静默隐藏趋势卡。
        let value = try? await TiebaForumStatAPI.statistics(forumId: numericId)
        guard !Task.isCancelled, let self, let value else { return }
        self.statistics = value
        self.statisticsTask = nil
        self.applyStatisticsUpdate()
      }
    }
    if !levelRequested {
      levelRequested = true
      levelTask?.cancel()
      levelTask = Task { @MainActor [weak self] in
        // get_forum_level 未登录/失败时静默：头衔表入口仍可用（不带高亮）。
        let value = try? await TiebaForumStatAPI.forumLevel(forumId: numericId)
        guard !Task.isCancelled, let self, let value else { return }
        // 等级接口没有经验值。优先取刚签到的吧首页，其次取同账号、同吧、同等级的缓存。
        var card = self.navigationController?.viewControllers.reversed()
          .compactMap { ($0 as? TiebaForumViewController)?.card }
          .first { $0.forumId == self.resolvedForumId }
        if card == nil, !self.forumName.isEmpty {
          card = await TiebaForumBoardAPI.cachedBootstrap(forumName: self.forumName)?.card
        }
        guard !Task.isCancelled else { return }
        self.levelProgress = nil
        if value.isFollowed, value.levelId > 0, let card, card.isLike,
           card.forumId == self.resolvedForumId, card.levelId == value.levelId,
           card.levelupScore > 0, card.curScore >= 0, card.curScore <= card.levelupScore {
          self.levelProgress = (card.curScore, card.levelupScore)
        }
        self.levelInfo = value
        self.levelTask = nil
        self.reloadRow { row in
          if case .levelEntry = row { return true }
          return false
        }
      }
    }
  }

  /// 统计到达：只有「近 7 天趋势」一节会随统计增删。结构不变时只重配趋势行；
  /// 首次出现/消失时按单节插入/删除更新，不再整表 reloadData（首屏最多重建一次）。
  private func applyStatisticsUpdate() {
    guard let detail else { return }
    let oldHasTrend = sections.contains { $0.title == Self.trendSectionTitle }
    let nextSections = buildSections(detail)
    let newHasTrend = nextSections.contains { $0.title == Self.trendSectionTitle }
    if oldHasTrend == newHasTrend {
      sections = nextSections
      reloadRow { row in
        if case .trend = row { return true }
        return false
      }
      return
    }
    let source = newHasTrend ? nextSections : sections
    guard let index = source.firstIndex(where: { $0.title == Self.trendSectionTitle }) else {
      sections = nextSections
      table.reloadData()
      return
    }
    sections = nextSections
    table.performBatchUpdates {
      if newHasTrend {
        table.insertSections(IndexSet(integer: index), with: .none)
      } else {
        table.deleteSections(IndexSet(integer: index), with: .none)
      }
    }
  }

  /// 重配单行（等级入口副标题等附加数据只影响一行），不重建整表。
  private func reloadRow(matching predicate: (Row) -> Bool) {
    for (sectionIndex, section) in sections.enumerated() {
      guard let rowIndex = section.rows.firstIndex(where: predicate) else { continue }
      guard table.numberOfSections > sectionIndex,
        table.numberOfRows(inSection: sectionIndex) > rowIndex
      else { return }
      table.reloadRows(at: [IndexPath(row: rowIndex, section: sectionIndex)], with: .none)
      return
    }
  }

  private var levelEntrySubtitle: String {
    guard let levelInfo, levelInfo.levelId > 0 else {
      return "查看 1–18 级头衔与升级经验门槛"
    }
    return levelInfo.levelName.isEmpty ? "查看 1–18 级头衔" : levelInfo.levelName
  }

  private func presentLevelTable() {
    TiebaSceneHaptics.fire("press")
    let levelTable = TiebaForumLevelTableViewController(
      forumName: forumName, avatar: detail?.avatar ?? "",
      currentLevel: levelInfo?.levelId ?? 0,
      currentTitle: levelInfo?.levelName ?? ""
    )
    let nav = UINavigationController(rootViewController: levelTable)
    // 深浅跟随窗口级 override（手动主题已锁窗口；跟随系统时保留系统切换能力），
    // 不在 sheet 上另写一份会随主题切换过期的 override。
    nav.modalPresentationStyle = .pageSheet
    if let sheet = nav.sheetPresentationController {
      sheet.detents = [.medium(), .large()]
      sheet.prefersGrabberVisible = true
    }
    present(nav, animated: true)
  }

  // MARK: - 状态

  private func showLoading() {
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.state = .loading
    stateView.isHidden = false
    table.isHidden = true
  }

  private func showError(_ message: String) {
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.state = .error(message: message)
    stateView.isHidden = false
    table.isHidden = true
  }

  /// 路由缺少吧名/吧 ID：重试不会改变结果，给不可重试的空态而非死循环重试。
  private func showUnavailable(_ message: String) {
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.state = .custom(
      image: "exclamationmark.triangle",
      text: "无法打开",
      secondary: message,
      buttons: []
    )
    stateView.isHidden = false
    table.isHidden = true
  }

  // MARK: - 动作

  private func openLink(_ route: TiebaRoute) {
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(route)
  }

  private func openBrowser() {
    TiebaSceneHaptics.fire("press")
    // 原 handleOpenInBrowser = openLink(buildForumUrl(name))：贴吧吧链接命中
    // tryTiebaInApp，站内 push 到 /forum/<name>（不是开浏览器），保持一致。
    let kw = forumName.addingPercentEncoding(withAllowedCharacters: .tiebaURLQueryValueAllowed)
      ?? forumName
    TiebaLinkOpener.open("https://tieba.baidu.com/f?kw=\(kw)")
  }

  private func open(_ row: Row) {
    switch row {
    case .levelEntry:
      presentLevelTable()
    default:
      break
    }
  }
}

// MARK: - 表格

extension TiebaForumDetailViewController: UITableViewDataSource, UITableViewDelegate {
  func numberOfSections(in tableView: UITableView) -> Int { sections.count }

  func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    guard sections.indices.contains(section),
      let title = sections[section].title, !title.isEmpty
    else { return nil }
    let header = tableView.dequeueReusableHeaderFooterView(
      withIdentifier: TiebaForumSectionHeaderView.reuseID
    ) as? TiebaForumSectionHeaderView ?? TiebaForumSectionHeaderView(
      reuseIdentifier: TiebaForumSectionHeaderView.reuseID)
    header.configure(title: title)
    return header
  }

  func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
    guard sections.indices.contains(section),
      let title = sections[section].title, !title.isEmpty
    else { return TiebaDesignSystem.Space.s }
    return UITableView.automaticDimension
  }

  func tableView(_ tableView: UITableView, estimatedHeightForHeaderInSection section: Int) -> CGFloat {
    sections.indices.contains(section) && sections[section].title != nil ? 36 : 8
  }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    sections[section].rows.count
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let row = sections[indexPath.section].rows[indexPath.row]
    switch row {
    case .overview:
      let cell = tableView.dequeueReusableCell(
        withIdentifier: TiebaForumOverviewCell.reuseID, for: indexPath
      ) as! TiebaForumOverviewCell
      var stats: [(String, String, String)] = []
      if let detail {
        stats.append(("关注", TiebaForumFormat.count(detail.memberCount), String(detail.memberCount)))
        stats.append(("主题", TiebaForumFormat.count(detail.threadCount), String(detail.threadCount)))
        if let count = detail.postCount {
          stats.append(("回帖", TiebaForumFormat.count(count), String(count)))
        }
      }
      cell.configure(
        name: forumName,
        slogan: detail?.slogan ?? "",
        avatar: detail?.avatar ?? "",
        isLike: detail?.isLike ?? false,
        stats: stats
      )
      return cell
    case .management:
      let cell = tableView.dequeueReusableCell(
        withIdentifier: TiebaForumManagementCell.reuseID, for: indexPath
      ) as! TiebaForumManagementCell
      let routes: [(route: TiebaRoute, title: String, subtitle: String, icon: String)] = [
        (.forumBawu(name: forumName, forumId: resolvedForumId), "吧务团队", "查看本吧管理团队", "person.2"),
        (.forumMembers(name: forumName, forumId: resolvedForumId), "吧成员", "查看本吧成员信息", "person.3"),
        (.forumRules(name: forumName, forumId: resolvedForumId), "吧规", "查看吧内规则与说明", "doc.text"),
      ]
      cell.configure(routes: routes)
      cell.onSelectRoute = { [weak self] route in self?.openLink(route) }
      return cell
    case .trend:
      let cell = tableView.dequeueReusableCell(
        withIdentifier: TiebaForumTrendCell.reuseID, for: indexPath
      ) as! TiebaForumTrendCell
      cell.configure(statistics: statistics)
      return cell
    case .levelEntry:
      let cell = tableView.dequeueReusableCell(
        withIdentifier: TiebaForumLevelEntryCell.reuseID, for: indexPath
      ) as! TiebaForumLevelEntryCell
      cell.configure(level: levelInfo?.levelId ?? 0, subtitle: levelEntrySubtitle, progress: levelProgress)
      cell.onTap = { [weak self] in self?.presentLevelTable() }
      return cell
    case .intro(let text):
      let cell = tableView.dequeueReusableCell(
        withIdentifier: TiebaForumIntroCell.reuseID, for: indexPath
      ) as! TiebaForumIntroCell
      cell.configure(text: text)
      return cell
    case .dataCenter(let recom, let hot):
      let cell = tableView.dequeueReusableCell(
        withIdentifier: TiebaForumDataCenterCell.reuseID, for: indexPath
      ) as! TiebaForumDataCenterCell
      cell.configure(recom: recom, hot: hot)
      return cell
    case .info(let name, let forumId):
      let cell = tableView.dequeueReusableCell(
        withIdentifier: TiebaForumInfoCell.reuseID, for: indexPath
      ) as! TiebaForumInfoCell
      cell.configure(name: name, forumId: forumId)
      cell.onOpenBrowser = { [weak self] in self?.openBrowser() }
      return cell
    }
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard sections.indices.contains(indexPath.section),
      sections[indexPath.section].rows.indices.contains(indexPath.row)
    else { return }
    open(sections[indexPath.section].rows[indexPath.row])
  }

  func tableView(
    _ tableView: UITableView,
    willDisplayHeaderView view: UIView,
    forSection section: Int
  ) {
    (view as? TiebaForumSectionHeaderView)?.refreshAppearance()
  }
}

// MARK: - 概览卡（资料 + 统计）

private final class TiebaForumStatColumnView: UIView {
  let valueLabel = UILabel()
  let labelLabel = UILabel()

  init() {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    valueLabel.adjustsFontForContentSizeCategory = true
    valueLabel.textAlignment = .center
    valueLabel.numberOfLines = 0
    labelLabel.adjustsFontForContentSizeCategory = true
    labelLabel.textAlignment = .center
    labelLabel.numberOfLines = 0
    labelLabel.textColor = TiebaAccessibleColors.metadata
    let stack = UIStackView(arrangedSubviews: [valueLabel, labelLabel])
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = TiebaDesignSystem.Space.xxs
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    isAccessibilityElement = true
    valueLabel.isAccessibilityElement = false
    labelLabel.isAccessibilityElement = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(value: String, label: String) {
    valueLabel.text = value
    labelLabel.text = label
    accessibilityLabel = label
  }

  func applyTypographyAndColors() {
    valueLabel.font = TiebaForumSubpageTone.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.title, weight: .semibold))
    labelLabel.font = TiebaSimpleText.font(size: TiebaDesignSystem.Typography.meta, weight: .regular)
    valueLabel.textColor = .label
    labelLabel.textColor = TiebaAccessibleColors.metadata
  }

  func applyEmptyState() {
    valueLabel.text = "—"
    labelLabel.text = ""
    accessibilityLabel = nil
  }
}

private final class TiebaForumOverviewCell: UITableViewCell {
  static let reuseID = "TiebaForumOverviewCell"

  private let card = TiebaForumCardView()
  private let avatarView = TiebaForumAvatarView(size: 48)
  private let nameLabel = UILabel()
  private let sloganLabel = UILabel()
  private let followTag = TiebaForumTagView()
  private let textStack = UIStackView()
  private let topRow = UIStackView()
  private let divider = TiebaForumHairlineView(tone: .separator)
  private let statsStack = UIStackView()
  private let columns = [TiebaForumStatColumnView(), TiebaForumStatColumnView(), TiebaForumStatColumnView()]
  private let statSeparators = [UIView(), UIView()]
  private var columnWidthConstraints: [NSLayoutConstraint] = []

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    avatarView.accessibilityElementsHidden = true
    nameLabel.numberOfLines = 0
    nameLabel.lineBreakMode = .byWordWrapping
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    sloganLabel.numberOfLines = 0
    sloganLabel.lineBreakMode = .byWordWrapping
    sloganLabel.adjustsFontForContentSizeCategory = true
    sloganLabel.textColor = TiebaAccessibleColors.metadata
    textStack.axis = .vertical
    textStack.alignment = .leading
    textStack.spacing = TiebaDesignSystem.Space.xs
    textStack.addArrangedSubview(nameLabel)
    textStack.addArrangedSubview(sloganLabel)
    textStack.addArrangedSubview(followTag)
    topRow.axis = .horizontal
    topRow.alignment = .center
    topRow.spacing = TiebaDesignSystem.Space.ms
    topRow.addArrangedSubview(avatarView)
    topRow.addArrangedSubview(textStack)
    statsStack.axis = .horizontal
    statsStack.alignment = .center
    statsStack.distribution = .fill
    statsStack.spacing = TiebaDesignSystem.Space.s
    for (index, column) in columns.enumerated() {
      statsStack.addArrangedSubview(column)
      if index < statSeparators.count {
        let separator = statSeparators[index]
        separator.backgroundColor = TiebaForumSubpageTone.hairline
        let width = separator.widthAnchor.constraint(equalToConstant: 1)
        width.priority = UILayoutPriority(999)
        width.isActive = true
        let height = separator.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Space.xl)
        height.priority = UILayoutPriority(999)
        height.isActive = true
        statsStack.addArrangedSubview(separator)
      }
    }
    for column in columns { column.setContentHuggingPriority(.defaultLow, for: .horizontal) }
    let vertical = UIStackView(arrangedSubviews: [topRow, divider, statsStack])
    vertical.axis = .vertical
    vertical.alignment = .fill
    vertical.spacing = TiebaDesignSystem.Space.ms
    vertical.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(vertical)
    contentView.addSubview(card)
    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.s),
      card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
      vertical.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      vertical.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      vertical.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),
      vertical.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
    ])
    refreshForumAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(
    name: String,
    slogan: String,
    avatar: String,
    isLike: Bool,
    stats: [(String, String, String)]
  ) {
    let displayName = name.isEmpty ? "本吧" : "\(name)吧"
    nameLabel.text = displayName
    sloganLabel.text = slogan
    sloganLabel.isHidden = slogan.isEmpty
    followTag.text = "已关注"
    followTag.isHidden = !isLike
    let initial = String((name.isEmpty ? "吧" : name).prefix(1))
    let normalizedAvatar = TiebaSimpleRowParser.avatarURL(avatar)?.absoluteString ?? ""
    avatarView.configure(url: TiebaForumHeaderMetrics.allowsAvatar ? normalizedAvatar : "", initial: initial)
    for (index, column) in columns.enumerated() {
      if index < stats.count {
        column.isHidden = false
        column.configure(value: stats[index].1, label: stats[index].0)
        column.accessibilityValue = stats[index].2
      } else {
        column.isHidden = true
        column.applyEmptyState()
      }
    }
    divider.isHidden = stats.isEmpty
    statsStack.isHidden = stats.isEmpty
    refreshForumAppearance()
  }

  func refreshForumAppearance() {
    card.applyTheme()
    nameLabel.font = TiebaSimpleText.font(
      size: 20, weight: .semibold)
    sloganLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    followTag.setFont(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.caption, weight: .medium))
    followTag.labelColor = TiebaAccessibleColors.metadata
    followTag.applyTheme()
    nameLabel.textColor = .label
    sloganLabel.textColor = TiebaAccessibleColors.metadata
    divider.applyTheme()

    for column in columns { column.applyTypographyAndColors() }
    // 列宽等分：仅对当前可见列建立约束；每次刷新先失效旧约束，避免 trait 回调反复叠加。
    NSLayoutConstraint.deactivate(columnWidthConstraints)
    columnWidthConstraints = []
    let visibleColumns = columns.filter { !$0.isHidden }
    let stacked = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      || (visibleColumns.first?.valueLabel.font.pointSize ?? 0) > 21
    for (index, separator) in statSeparators.enumerated() {
      separator.isHidden = stacked || index + 1 >= visibleColumns.count
    }
    statsStack.axis = stacked ? .vertical : .horizontal
    statsStack.alignment = stacked ? .fill : .center
    if !stacked, let reference = visibleColumns.first, visibleColumns.count > 1 {
      columnWidthConstraints = visibleColumns.dropFirst().map {
        $0.widthAnchor.constraint(equalTo: reference.widthAnchor)
      }
      NSLayoutConstraint.activate(columnWidthConstraints)
    }
  }
}

// MARK: - 吧管理入口卡

private final class TiebaForumManagementRowControl: UIControl {
  private let iconView = UIImageView()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let chevronView = UIImageView()
  private let textStack = UIStackView()
  private let rowStack = UIStackView()
  var onTap: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    isAccessibilityElement = true
    accessibilityTraits = .button
    iconView.contentMode = .scaleAspectFit
    iconView.tintColor = TiebaAccessibleColors.metadata
    iconView.setContentHuggingPriority(.required, for: .horizontal)
    iconView.setContentCompressionResistancePriority(.required, for: .horizontal)
    iconView.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    subtitleLabel.numberOfLines = 0
    subtitleLabel.lineBreakMode = .byWordWrapping
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = TiebaAccessibleColors.metadata
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.addArrangedSubview(titleLabel)
    textStack.addArrangedSubview(subtitleLabel)
    chevronView.image = UIImage(
      systemName: "chevron.forward",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
    chevronView.contentMode = .scaleAspectFit
    chevronView.tintColor = TiebaAccessibleColors.metadata
    chevronView.setContentHuggingPriority(.required, for: .horizontal)
    chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)
    rowStack.axis = .horizontal
    rowStack.alignment = .center
    rowStack.spacing = TiebaDesignSystem.Space.ms
    rowStack.isUserInteractionEnabled = false
    rowStack.translatesAutoresizingMaskIntoConstraints = false
    rowStack.addArrangedSubview(iconView)
    rowStack.addArrangedSubview(textStack)
    rowStack.addArrangedSubview(chevronView)
    addSubview(rowStack)
    NSLayoutConstraint.activate([
      iconView.widthAnchor.constraint(equalToConstant: 30),
      iconView.heightAnchor.constraint(equalToConstant: 30),
      chevronView.widthAnchor.constraint(equalToConstant: TiebaDesignSystem.Space.ms),
      chevronView.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Space.ms),
      rowStack.leadingAnchor.constraint(equalTo: leadingAnchor),
      rowStack.trailingAnchor.constraint(equalTo: trailingAnchor),
      rowStack.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      rowStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
    ])
    addAction(UIAction { [weak self] _ in self?.onTap?() }, for: .touchUpInside)
    applyTypographyAndColors()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isHighlighted: Bool {
    didSet { backgroundColor = isHighlighted ? .tertiarySystemFill : .clear }
  }

  func configure(title: String, subtitle: String, icon: String) {
    iconView.image = UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))
    iconView.contentMode = .center
    iconView.layer.cornerRadius = 7
    iconView.layer.cornerCurve = .continuous
    switch icon {
    case "person.2": iconView.backgroundColor = UIColor(red: 0.34, green: 0.30, blue: 0.75, alpha: 1)
    case "person.3": iconView.backgroundColor = UIColor(red: 0.06, green: 0.38, blue: 0.73, alpha: 1)
    default: iconView.backgroundColor = UIColor(red: 0.03, green: 0.46, blue: 0.34, alpha: 1)
    }
    titleLabel.text = title
    subtitleLabel.text = subtitle
    accessibilityLabel = "\(title)，\(subtitle)"
    applyTypographyAndColors()
  }

  func applyTypographyAndColors() {
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .medium)
    subtitleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    titleLabel.textColor = .label
    subtitleLabel.textColor = TiebaAccessibleColors.metadata
    iconView.tintColor = .white
    chevronView.tintColor = TiebaAccessibleColors.metadata
  }
}

private final class TiebaForumManagementCell: UITableViewCell {
  static let reuseID = "TiebaForumManagementCell"

  private let card = TiebaForumCardView()
  private let rowsStack = UIStackView()
  private var rowControls: [TiebaForumManagementRowControl] = []
  private var separators: [TiebaForumHairlineView] = []
  var onSelectRoute: ((TiebaRoute) -> Void)?

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    rowsStack.axis = .vertical
    rowsStack.alignment = .fill
    rowsStack.spacing = 0
    rowsStack.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(rowsStack)
    contentView.addSubview(card)
    for index in 0..<3 {
      if index > 0 {
        let separator = TiebaForumHairlineView(tone: .separator)
        let inset = UIView()
        inset.addSubview(separator)
        NSLayoutConstraint.activate([
          separator.leadingAnchor.constraint(equalTo: inset.leadingAnchor, constant: 30 + TiebaDesignSystem.Space.ms),
          separator.trailingAnchor.constraint(equalTo: inset.trailingAnchor),
          separator.topAnchor.constraint(equalTo: inset.topAnchor),
          separator.bottomAnchor.constraint(equalTo: inset.bottomAnchor),
        ])
        rowsStack.addArrangedSubview(inset)
        separators.append(separator)
      }
      let control = TiebaForumManagementRowControl()
      rowsStack.addArrangedSubview(control)
      rowControls.append(control)
    }
    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.xs),
      card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
      rowsStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      rowsStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      rowsStack.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.xs),
      rowsStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
    ])
    refreshForumAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(routes: [(route: TiebaRoute, title: String, subtitle: String, icon: String)]) {
    for (index, control) in rowControls.enumerated() {
      guard index < routes.count else {
        control.isHidden = true
        control.onTap = nil
        continue
      }
      let item = routes[index]
      control.isHidden = false
      control.configure(title: item.title, subtitle: item.subtitle, icon: item.icon)
      control.onTap = { [weak self] in self?.onSelectRoute?(item.route) }
    }
    refreshForumAppearance()
  }

  func refreshForumAppearance() {
    card.applyTheme()
    for separator in separators { separator.applyTheme() }
    for control in rowControls { control.applyTypographyAndColors() }
  }
}

// MARK: - 近 7 天趋势卡（真实统计；中性低饱和双折线）

private final class TiebaForumTrendCell: UITableViewCell {
  static let reuseID = "TiebaForumTrendCell"
  /// 折线图绘制区高度（组件几何）。
  private static let chartHeight: CGFloat = 72
  private static let legendFontSize = TiebaDesignSystem.Typography.caption

  private let card = TiebaForumCardView()
  private let titleLabel = UILabel()
  private let legendLabel = UILabel()
  private let chart = TiebaForumSparklineView(frame: .zero)
  private let rangeRow = UIStackView()
  private let rangeStartLabel = UILabel()
  private let rangeEndLabel = UILabel()
  private let dailyRows = UIStackView()
  private var activity: [CGFloat] = []
  private var signRate: [CGFloat] = []

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    legendLabel.numberOfLines = 0
    legendLabel.lineBreakMode = .byWordWrapping
    legendLabel.textColor = TiebaAccessibleColors.metadata
    chart.translatesAutoresizingMaskIntoConstraints = false
    chart.isAccessibilityElement = false
    chart.accessibilityElementsHidden = true
    rangeStartLabel.adjustsFontForContentSizeCategory = true
    rangeStartLabel.textColor = TiebaAccessibleColors.metadata
    rangeEndLabel.text = "最新"
    rangeEndLabel.adjustsFontForContentSizeCategory = true
    rangeEndLabel.textColor = TiebaAccessibleColors.metadata
    rangeEndLabel.textAlignment = .right
    rangeRow.axis = .horizontal
    rangeRow.alignment = .center
    rangeRow.addArrangedSubview(rangeStartLabel)
    rangeRow.addArrangedSubview(UIView())
    rangeRow.addArrangedSubview(rangeEndLabel)
    dailyRows.axis = .vertical
    dailyRows.spacing = TiebaDesignSystem.Space.xs
    let vertical = UIStackView(arrangedSubviews: [titleLabel, legendLabel, chart, rangeRow, dailyRows])
    vertical.axis = .vertical
    vertical.alignment = .fill
    vertical.spacing = TiebaDesignSystem.Space.s
    vertical.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(vertical)
    contentView.addSubview(card)
    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.xs),
      card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
      vertical.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      vertical.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      vertical.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),
      vertical.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
      chart.heightAnchor.constraint(equalToConstant: Self.chartHeight),
    ])
    isAccessibilityElement = true
    accessibilityTraits = .staticText
    refreshForumAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(statistics: TiebaForumStatAPI.ForumStatistics?) {
    guard let statistics else { return }
    activity = statistics.last(7, of: statistics.post).map { CGFloat($0) }
    // 接口仅提供按日排列的数值，不假定末项是今天。缺失的签到序列不画成零值。
    let rates = statistics.last(activity.count, of: statistics.signRatio)
    signRate = rates.count == activity.count ? rates.map { CGFloat($0) } : []
    titleLabel.text = "近 \(activity.count) 天" + (signRate.isEmpty ? "回复" : "回复与签到")
    rangeStartLabel.text = "第 1 天"
    rangeEndLabel.text = "第 \(activity.count) 天（最新）"
    rangeEndLabel.numberOfLines = 0
    rangeStartLabel.numberOfLines = 0
    accessibilityLabel = titleLabel.text
    refreshForumAppearance()
  }

  func refreshForumAppearance() {
    card.applyTheme()
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .semibold)
    rangeStartLabel.font = TiebaFont.tabular(TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.caption, weight: .regular))
    rangeEndLabel.font = rangeStartLabel.font
    titleLabel.textColor = .label
    rangeStartLabel.textColor = TiebaAccessibleColors.metadata
    rangeEndLabel.textColor = TiebaAccessibleColors.metadata
    let latestActivity = activity.last.map { Int($0) } ?? 0
    let legend = NSMutableAttributedString()
    let wordFont = TiebaSimpleText.font(size: Self.legendFontSize, weight: .semibold)
    let valueFont = TiebaForumSubpageTone.tabular(
      TiebaSimpleText.font(size: Self.legendFontSize, weight: .regular))
    legend.append(NSAttributedString(
      string: "● 回复",
      attributes: [.font: wordFont, .foregroundColor: UIColor.label]
    ))
    legend.append(NSAttributedString(
      string: "  最新 \(latestActivity) 条",
      attributes: [.font: valueFont, .foregroundColor: TiebaAccessibleColors.metadata]
    ))
    if let rate = signRate.last {
      legend.append(NSAttributedString(
        string: "    ● 签到率 \(Int(rate))%",
        attributes: [.font: valueFont, .foregroundColor: TiebaAccessibleColors.metadata]
      ))
    }
    dailyRows.arrangedSubviews.forEach { $0.removeFromSuperview() }
    var spoken: [String] = []
    let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    for index in activity.indices.reversed() {
      var values = ["第 \(index + 1) 天", "回复 \(Int(activity[index])) 条"]
      if signRate.indices.contains(index) { values.append("签到率 \(Int(signRate[index]))%") }
      spoken.append(values.joined(separator: "，"))
      let line = UIStackView()
      line.axis = large ? .vertical : .horizontal
      line.distribution = large ? .fill : .fillEqually
      line.spacing = TiebaDesignSystem.Space.xs
      for (column, text) in values.enumerated() {
        let label = UILabel()
        label.numberOfLines = 0
        label.text = text
        label.font = valueFont
        label.textColor = column == 0 ? TiebaAccessibleColors.metadata : .label
        label.textAlignment = large || column == 0 ? .left : .right
        line.addArrangedSubview(label)
      }
      dailyRows.addArrangedSubview(line)
    }
    accessibilityValue = spoken.joined(separator: "。")
    legendLabel.attributedText = legend
    chart.configure(activity: activity, signRate: signRate)
  }
}

/// 两条中性低饱和折线（实线/虚线区分，不靠颜色单独表意）：
/// 统一归一化后叠加绘制（避免两条量级不同的序列互相压扁）。
private final class TiebaForumSparklineView: UIView {
  private let gridLayer = CAShapeLayer()
  private let activityLayer = CAShapeLayer()
  private let signLayer = CAShapeLayer()
  private let activityDot = CAShapeLayer()
  private let signDot = CAShapeLayer()
  private var activity: [CGFloat] = []
  private var signRate: [CGFloat] = []
  private var lastRebuiltSize: CGSize = .zero
  private let chartInsets = UIEdgeInsets(
    top: TiebaDesignSystem.Space.xs, left: TiebaDesignSystem.Space.xs,
    bottom: TiebaDesignSystem.Space.xs, right: TiebaDesignSystem.Space.xs)
  private var styleRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = false
    backgroundColor = .clear
    for layer in [gridLayer, activityLayer, signLayer, activityDot, signDot] {
      layer.fillColor = nil
      self.layer.addSublayer(layer)
    }
    gridLayer.lineWidth = 0.5
    gridLayer.lineDashPattern = [2, 3]
    activityLayer.lineWidth = 2
    activityLayer.lineCap = .round
    activityLayer.lineJoin = .round
    signLayer.lineWidth = 1.5
    signLayer.lineCap = .round
    signLayer.lineJoin = .round
    signLayer.lineDashPattern = [3, 3]
    styleRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
      UITraitDisplayScale.self,
    ]) { (view: TiebaForumSparklineView, _: UITraitCollection) in
      view.rebuild()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(activity: [CGFloat], signRate: [CGFloat]) {
    self.activity = activity
    self.signRate = signRate
    lastRebuiltSize = .zero
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard bounds.size != lastRebuiltSize else { return }
    lastRebuiltSize = bounds.size
    rebuild()
  }

  private func rebuild() {
    let rect = bounds.inset(by: chartInsets)
    guard rect.width > 0, rect.height > 0 else { return }
    // 子 layer 的 path/strokeColor 默认带 0.25s 隐式动画：尺寸变化/主题切换时会
    // 出现整条折线变形淡入；重绘一律直接落终态。
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    let traits = traitCollection
    gridLayer.lineWidth = TiebaDesignSystem.Surface.borderWidth(
      displayScale: traits.displayScale)
    let grid = UIBezierPath()
    for step in 0...2 {
      let y = rect.minY + rect.height * CGFloat(step) / 2
      grid.move(to: CGPoint(x: rect.minX, y: y))
      grid.addLine(to: CGPoint(x: rect.maxX, y: y))
    }
    gridLayer.path = grid.cgPath
    gridLayer.strokeColor = TiebaForumSubpageTone.hairline.resolvedColor(with: traits).cgColor
    draw(
      series: activity, layer: activityLayer, dot: activityDot, rect: rect,
      color: UIColor.label.resolvedColor(with: traits))
    draw(
      series: signRate, layer: signLayer, dot: signDot, rect: rect,
      color: TiebaAccessibleColors.metadata.resolvedColor(with: traits))
  }

  private func draw(
    series: [CGFloat],
    layer: CAShapeLayer,
    dot: CAShapeLayer,
    rect: CGRect,
    color: UIColor
  ) {
    guard series.count >= 2 else {
      layer.path = nil
      dot.path = nil
      return
    }
    let maxValue = max(series.max() ?? 1, 1)
    let stepX = rect.width / CGFloat(series.count - 1)
    let path = UIBezierPath()
    var lastPoint = CGPoint(x: rect.minX, y: rect.maxY)
    for (index, value) in series.enumerated() {
      let x = rect.minX + stepX * CGFloat(index)
      let normalized = max(min(value / maxValue, 1), 0)
      let y = rect.maxY - normalized * rect.height
      let point = CGPoint(x: x, y: y)
      lastPoint = point
      if index == 0 {
        path.move(to: point)
      } else {
        path.addLine(to: point)
      }
    }
    layer.path = path.cgPath
    layer.strokeColor = color.cgColor
    let dotDiameter: CGFloat = 6
    dot.path = UIBezierPath(
      ovalIn: CGRect(
        x: lastPoint.x - dotDiameter / 2, y: lastPoint.y - dotDiameter / 2,
        width: dotDiameter, height: dotDiameter)
    ).cgPath
    dot.fillColor = color.cgColor
  }
}

// MARK: - 吧等级入口卡

private final class TiebaForumLevelEntryCell: UITableViewCell {
  static let reuseID = "TiebaForumLevelEntryCell"

  private let card = TiebaForumCardView()
  private let iconBox = UIView()
  private let iconView = UIImageView()
  private let badge = UILabel()
  private let progressView = UIProgressView(progressViewStyle: .default)
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let chevronView = UIImageView()
  private let textStack = UIStackView()
  private let rowStack = UIStackView()
  private let hitButton = TiebaForumHitTargetButton(type: .system)
  var onTap: (() -> Void)?

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    iconBox.layer.cornerRadius = TiebaDesignSystem.Radius.media
    iconBox.layer.cornerCurve = .continuous
    iconBox.translatesAutoresizingMaskIntoConstraints = false
    iconView.image = UIImage(systemName: "list.number")
    iconView.contentMode = .scaleAspectFit
    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconBox.addSubview(iconView)
    badge.translatesAutoresizingMaskIntoConstraints = false
    badge.textAlignment = .center
    badge.adjustsFontForContentSizeCategory = true
    badge.setContentCompressionResistancePriority(.required, for: .horizontal)
    badge.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    iconBox.addSubview(badge)
    titleLabel.text = "吧等级头衔"
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    subtitleLabel.numberOfLines = 0
    subtitleLabel.lineBreakMode = .byWordWrapping
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = TiebaAccessibleColors.metadata
    chevronView.image = UIImage(
      systemName: "chevron.forward",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
    chevronView.contentMode = .scaleAspectFit
    chevronView.tintColor = TiebaAccessibleColors.metadata
    chevronView.setContentHuggingPriority(.required, for: .horizontal)
    chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.addArrangedSubview(titleLabel)
    textStack.addArrangedSubview(subtitleLabel)
    textStack.addArrangedSubview(progressView)
    progressView.isHidden = true
    rowStack.axis = .horizontal
    rowStack.alignment = .center
    rowStack.spacing = TiebaDesignSystem.Space.ms
    rowStack.isUserInteractionEnabled = false
    rowStack.translatesAutoresizingMaskIntoConstraints = false
    rowStack.addArrangedSubview(iconBox)
    rowStack.addArrangedSubview(textStack)
    rowStack.addArrangedSubview(chevronView)
    card.addSubview(rowStack)
    contentView.addSubview(card)
    hitButton.backgroundColor = .clear
    hitButton.translatesAutoresizingMaskIntoConstraints = false
    rowStack.accessibilityElementsHidden = true
    hitButton.accessibilityHint = "查看 1–18 级头衔与升级经验"
    contentView.addSubview(hitButton)
    hitButton.addAction(UIAction { [weak self] _ in self?.onTap?() }, for: .touchUpInside)
    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.xs),
      card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
      iconBox.widthAnchor.constraint(greaterThanOrEqualToConstant: 48),
      badge.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
      badge.leadingAnchor.constraint(equalTo: iconBox.leadingAnchor, constant: 3),
      badge.trailingAnchor.constraint(equalTo: iconBox.trailingAnchor, constant: -3),
      iconBox.heightAnchor.constraint(greaterThanOrEqualToConstant: TiebaDesignSystem.Space.xl + TiebaDesignSystem.Space.xs),
      badge.topAnchor.constraint(equalTo: iconBox.topAnchor, constant: 8),
      iconView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
      iconView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
      iconView.widthAnchor.constraint(equalToConstant: TiebaDesignSystem.Space.l - TiebaDesignSystem.Space.xs),
      iconView.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Space.l - TiebaDesignSystem.Space.xs),
      chevronView.widthAnchor.constraint(equalToConstant: TiebaDesignSystem.Space.ms),
      chevronView.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Space.ms),
      rowStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      rowStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      rowStack.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.ms),
      rowStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      hitButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      hitButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      hitButton.topAnchor.constraint(equalTo: contentView.topAnchor),
      hitButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
    ])
    refreshForumAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(level: Int, subtitle: String, progress: (score: Int, target: Int)?) {
    badge.isHidden = level <= 0
    iconView.isHidden = level > 0
    badge.text = level > 0 ? "Lv.\(level)" : nil
    progressView.isHidden = true
    var description = subtitle
    if let progress, progress.target > 0 {
      progressView.progress = min(1, Float(progress.score) / Float(progress.target))
      progressView.isHidden = false
      description += " · \(progress.score)/\(progress.target)"
    }
    subtitleLabel.text = description
    hitButton.accessibilityLabel = "吧等级头衔"
    hitButton.accessibilityValue = [badge.text, description].compactMap { $0 }.joined(separator: "，")
    refreshForumAppearance()
  }

  func refreshForumAppearance() {
    card.applyTheme()
    let tint = TiebaChromeTheme.current.tint
    if let text = badge.text, let level = Int(text.dropFirst(3)) {
      iconBox.backgroundColor = TiebaForumTagView.levelBackground(level)
    } else {
      iconBox.backgroundColor = tint.withAlphaComponent(0.10)
    }
    badge.font = TiebaFont.tabular(TiebaSimpleText.font(size: 13, weight: .semibold))
    badge.textColor = .label
    progressView.progressTintColor = tint
    iconView.tintColor = tint
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .semibold)
    subtitleLabel.font = TiebaForumSubpageTone.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.footnote, weight: .regular))
    titleLabel.textColor = .label
    subtitleLabel.textColor = TiebaAccessibleColors.metadata
    chevronView.tintColor = TiebaAccessibleColors.metadata
  }
}

// MARK: - 简介 / 吧数据中心 / 吧信息（可选中文本）

private final class TiebaForumIntroCell: UITableViewCell {
  static let reuseID = "TiebaForumIntroCell"
  private let card = TiebaForumCardView()
  private let textView = TiebaSelectableLabel(
    font: TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .regular),
    color: .label
  )

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    textView.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(textView)
    contentView.addSubview(card)
    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.xs),
      card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
      textView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      textView.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      textView.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.ms),
      textView.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
    ])
    refreshForumAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(text: String) {
    textView.text = text
    refreshForumAppearance()
  }

  func refreshForumAppearance() {
    card.applyTheme()
    textView.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    textView.textColor = .label
    textView.backgroundColor = .clear
  }
}

private final class TiebaForumDataCenterCell: UITableViewCell {
  static let reuseID = "TiebaForumDataCenterCell"
  private let card = TiebaForumCardView()
  private let rowsStack = UIStackView()
  private let recomRow = UIView()
  private let hotRow = UIView()
  private let divider = TiebaForumHairlineView(tone: .separator)
  private let recomIcon = UIImageView()
  private let hotIcon = UIImageView()
  private let recomTitleLabel = UILabel()
  private let hotTitleLabel = UILabel()
  private let recomTextView = TiebaSelectableLabel(
    font: TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .regular),
    color: .label
  )
  private let hotTextView = TiebaSelectableLabel(
    font: TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .regular),
    color: .label
  )

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    recomIcon.image = UIImage(systemName: "sparkles")
    hotIcon.image = UIImage(systemName: "flame")
    for icon in [recomIcon, hotIcon] {
      icon.contentMode = .scaleAspectFit
      icon.tintColor = TiebaAccessibleColors.metadata
      icon.setContentHuggingPriority(.required, for: .horizontal)
      icon.setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    recomTitleLabel.text = "推荐理由"
    hotTitleLabel.text = "热度"
    for label in [recomTitleLabel, hotTitleLabel] {
      label.font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.footnote, weight: .medium)
      label.adjustsFontForContentSizeCategory = true
      label.textColor = TiebaAccessibleColors.metadata
      label.numberOfLines = 0
    }
    recomTextView.translatesAutoresizingMaskIntoConstraints = false
    hotTextView.translatesAutoresizingMaskIntoConstraints = false
    recomRow.translatesAutoresizingMaskIntoConstraints = false
    hotRow.translatesAutoresizingMaskIntoConstraints = false
    configureRow(recomRow, icon: recomIcon, title: recomTitleLabel, textView: recomTextView)
    configureRow(hotRow, icon: hotIcon, title: hotTitleLabel, textView: hotTextView)
    rowsStack.axis = .vertical
    rowsStack.alignment = .fill
    rowsStack.spacing = 0
    rowsStack.translatesAutoresizingMaskIntoConstraints = false
    rowsStack.addArrangedSubview(recomRow)
    rowsStack.addArrangedSubview(divider)
    rowsStack.addArrangedSubview(hotRow)
    card.addSubview(rowsStack)
    contentView.addSubview(card)
    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.xs),
      card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
      rowsStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      rowsStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      rowsStack.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.xs),
      rowsStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
    ])
    refreshForumAppearance()
  }

  private func configureRow(_ row: UIView, icon: UIImageView, title: UILabel, textView: TiebaSelectableLabel) {
    let textStack = UIStackView(arrangedSubviews: [title, textView])
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xxs
    icon.translatesAutoresizingMaskIntoConstraints = false
    let rowStack = UIStackView(arrangedSubviews: [icon, textStack])
    rowStack.axis = .horizontal
    rowStack.alignment = .top
    rowStack.spacing = TiebaDesignSystem.Space.s
    rowStack.translatesAutoresizingMaskIntoConstraints = false
    row.addSubview(rowStack)
    NSLayoutConstraint.activate([
      icon.widthAnchor.constraint(equalToConstant: TiebaDesignSystem.Space.l - TiebaDesignSystem.Space.xs),
      icon.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Space.l - TiebaDesignSystem.Space.xs),
      rowStack.leadingAnchor.constraint(equalTo: row.leadingAnchor),
      rowStack.trailingAnchor.constraint(equalTo: row.trailingAnchor),
      rowStack.topAnchor.constraint(equalTo: row.topAnchor, constant: TiebaDesignSystem.Space.ms),
      rowStack.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(recom: String, hot: String) {
    let hasRecom = !recom.isEmpty
    let hasHot = !hot.isEmpty
    recomRow.isHidden = !hasRecom
    hotRow.isHidden = !hasHot
    divider.isHidden = !(hasRecom && hasHot)
    recomTextView.text = recom
    hotTextView.text = hot
    refreshForumAppearance()
  }

  func refreshForumAppearance() {
    card.applyTheme()
    divider.applyTheme()
    recomIcon.tintColor = TiebaAccessibleColors.metadata
    hotIcon.tintColor = TiebaAccessibleColors.metadata
    for label in [recomTitleLabel, hotTitleLabel] {
      label.font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.footnote, weight: .medium)
      label.textColor = TiebaAccessibleColors.metadata
    }
    for textView in [recomTextView, hotTextView] {
      let body = TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .regular)
      textView.font = textView === hotTextView ? TiebaFont.tabular(body) : body
      textView.textColor = .label
      textView.backgroundColor = .clear
    }
  }
}

private final class TiebaForumInfoCell: UITableViewCell {
  static let reuseID = "TiebaForumInfoCell"
  private let card = TiebaForumCardView()
  private let nameTitleLabel = UILabel()
  private let idTitleLabel = UILabel()
  private let nameValueView = TiebaSelectableLabel(
    font: TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .regular),
    color: .label
  )
  private let idValueView = TiebaSelectableLabel(
    font: TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .regular),
    color: .label
  )
  private let nameRow = UIView()
  private let idRow = UIView()
  private let divider1 = TiebaForumHairlineView(tone: .separator)
  private let divider2 = TiebaForumHairlineView(tone: .separator)
  private let browserButton = TiebaForumHitTargetButton(type: .system)
  private let rowsStack = UIStackView()
  var onOpenBrowser: (() -> Void)?

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    nameTitleLabel.text = "吧名称"
    idTitleLabel.text = "吧ID"
    for label in [nameTitleLabel, idTitleLabel] {
      label.adjustsFontForContentSizeCategory = true
      label.textColor = TiebaAccessibleColors.metadata
      label.numberOfLines = 0
      label.setContentHuggingPriority(.required, for: .horizontal)
      label.setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    nameValueView.translatesAutoresizingMaskIntoConstraints = false
    idValueView.translatesAutoresizingMaskIntoConstraints = false
    nameRow.translatesAutoresizingMaskIntoConstraints = false
    idRow.translatesAutoresizingMaskIntoConstraints = false
    configureRow(nameRow, titleLabel: nameTitleLabel, valueView: nameValueView)
    configureRow(idRow, titleLabel: idTitleLabel, valueView: idValueView)
    browserButton.contentHorizontalAlignment = .leading
    browserButton.translatesAutoresizingMaskIntoConstraints = false
    browserButton.addAction(UIAction { [weak self] _ in self?.onOpenBrowser?() }, for: .touchUpInside)
    rowsStack.axis = .vertical
    rowsStack.alignment = .fill
    rowsStack.spacing = 0
    rowsStack.translatesAutoresizingMaskIntoConstraints = false
    rowsStack.addArrangedSubview(nameRow)
    rowsStack.addArrangedSubview(divider1)
    rowsStack.addArrangedSubview(idRow)
    rowsStack.addArrangedSubview(divider2)
    rowsStack.addArrangedSubview(browserButton)
    card.addSubview(rowsStack)
    contentView.addSubview(card)
    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.xs),
      card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
      rowsStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      rowsStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      rowsStack.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.xs),
      rowsStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
      browserButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
    ])
    refreshForumAppearance()
  }

  private var infoStacks: [UIStackView] = []

  private func configureRow(_ row: UIView, titleLabel: UILabel, valueView: TiebaSelectableLabel) {
    let rowStack = UIStackView(arrangedSubviews: [titleLabel, valueView])
    infoStacks.append(rowStack)
    rowStack.axis = .horizontal
    rowStack.alignment = .top
    rowStack.spacing = TiebaDesignSystem.Space.ms
    rowStack.translatesAutoresizingMaskIntoConstraints = false
    row.addSubview(rowStack)
    NSLayoutConstraint.activate([
      titleLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 52),
      rowStack.leadingAnchor.constraint(equalTo: row.leadingAnchor),
      rowStack.trailingAnchor.constraint(equalTo: row.trailingAnchor),
      rowStack.topAnchor.constraint(equalTo: row.topAnchor, constant: TiebaDesignSystem.Space.ms),
      rowStack.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(name: String, forumId: String) {
    nameValueView.text = name
    idValueView.text = forumId
    browserButton.accessibilityLabel = "在浏览器中打开\(name.isEmpty ? "本吧" : name + "吧")"
    refreshForumAppearance()
  }

  private func applyBrowserButton() {
    var config = UIButton.Configuration.plain()
    config.title = "在浏览器中打开"
    config.image = UIImage(systemName: "safari")
    config.imagePadding = TiebaDesignSystem.Space.s
    config.imagePlacement = .leading
    config.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.ms, leading: 0,
      bottom: TiebaDesignSystem.Space.ms, trailing: 0)
    config.baseForegroundColor = TiebaChromeTheme.current.tint
    config.titleLineBreakMode = .byWordWrapping
    config.titleAlignment = .leading
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.body, weight: .medium)
      return outgoing
    }
    browserButton.configuration = config
    browserButton.accessibilityHint = "打开本吧链接"
  }

  func refreshForumAppearance() {
    card.applyTheme()
    divider1.applyTheme()
    divider2.applyTheme()
    for label in [nameTitleLabel, idTitleLabel] {
      label.font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.footnote, weight: .medium)
      label.textColor = TiebaAccessibleColors.metadata
    }
    let stacked = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    for stack in infoStacks {
      stack.axis = stacked ? .vertical : .horizontal
      stack.alignment = stacked ? .fill : .top
      stack.spacing = stacked ? TiebaDesignSystem.Space.xs : TiebaDesignSystem.Space.ms
    }
    nameValueView.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    idValueView.font = TiebaForumSubpageTone.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .regular))
    nameValueView.textColor = .label
    idValueView.textColor = .label
    nameValueView.backgroundColor = .clear
    idValueView.backgroundColor = .clear
    applyBrowserButton()
  }
}

// MARK: - 1–18 级头衔表（F-G）

/// 吧等级头衔表：1–18 级 + 本地可算的累计经验门槛，当前等级高亮。
/// 头衔文案只有服务端下发当前级（每吧自定义），其余级回退 "Lv.N"。
private final class TiebaForumLevelTableViewController: UIViewController {
  private let identity = TiebaForumSubpageContextBar()
  private let scrollView = UIScrollView()
  private let contentStack = UIStackView()
  private let noteLabel = UILabel()
  private let card = TiebaForumCardView()
  private let rowsStack = UIStackView()
  private let rows: [TiebaForumStatAPI.ForumLevelRow]
  private var rowViews: [TiebaForumLevelRowView] = []
  private var contentSizeRegistration: UITraitChangeRegistration?
  private var themeRegistration: UITraitChangeRegistration?

  init(forumName: String, avatar: String, currentLevel: Int, currentTitle: String) {
    rows = TiebaForumLevelCatalog.rows(currentLevel: currentLevel, currentTitle: currentTitle)
    super.init(nibName: nil, bundle: nil)
    title = "吧等级头衔"
    identity.configure(
      displayName: forumName.isEmpty ? "本吧" : "\(forumName)吧",
      description: currentLevel > 0 ? "当前等级 Lv.\(currentLevel)" : "等级与累计经验",
      avatarURL: TiebaSimpleRowParser.avatarURL(avatar)?.absoluteString ?? "",
      initial: String((forumName.isEmpty ? "吧" : forumName).prefix(1)))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    view.tintColor = TiebaChromeTheme.current.tint
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      title: "关闭", style: .plain, target: self, action: #selector(closeTapped)
    )
    scrollView.alwaysBounceVertical = true
    scrollView.contentInsetAdjustmentBehavior = .always
    scrollView.showsVerticalScrollIndicator = true
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scrollView)
    TiebaForumReadableColumn.constrain(scrollView, in: view)
    NSLayoutConstraint.activate([
      scrollView.topAnchor.constraint(equalTo: view.topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    noteLabel.text = "各吧可自定义头衔。下表列出达到各等级所需的累计经验。"
    noteLabel.numberOfLines = 0
    noteLabel.lineBreakMode = .byWordWrapping
    noteLabel.adjustsFontForContentSizeCategory = true
    noteLabel.textColor = TiebaAccessibleColors.metadata
    rowsStack.axis = .vertical
    rowsStack.alignment = .fill
    rowsStack.spacing = 0
    rowsStack.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(rowsStack)
    contentStack.axis = .vertical
    contentStack.alignment = .fill
    contentStack.spacing = TiebaDesignSystem.Space.m
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    contentStack.addArrangedSubview(identity)
    contentStack.addArrangedSubview(noteLabel)
    contentStack.addArrangedSubview(card)
    scrollView.addSubview(contentStack)
    NSLayoutConstraint.activate([
      contentStack.leadingAnchor.constraint(
        equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      contentStack.trailingAnchor.constraint(
        equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      contentStack.topAnchor.constraint(
        equalTo: scrollView.contentLayoutGuide.topAnchor, constant: TiebaDesignSystem.Space.m),
      contentStack.bottomAnchor.constraint(
        equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -TiebaDesignSystem.Space.l),
      contentStack.widthAnchor.constraint(
        equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -TiebaDesignSystem.Space.m * 2),
      rowsStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.ms),
      rowsStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.ms),
      rowsStack.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.xs),
      rowsStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
    ])
    for (index, row) in rows.enumerated() {
      if index > 0 {
        let separator = TiebaForumHairlineView(tone: .separator)
        let holder = UIView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(separator)
        NSLayoutConstraint.activate([
          separator.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: TiebaDesignSystem.Space.ms),
          separator.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -TiebaDesignSystem.Space.ms),
          separator.topAnchor.constraint(equalTo: holder.topAnchor),
          separator.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
        ])
        rowsStack.addArrangedSubview(holder)
      }
      let rowView = TiebaForumLevelRowView(row: row)
      rowsStack.addArrangedSubview(rowView)
      rowViews.append(rowView)
    }
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaForumLevelTableViewController, _: UITraitCollection) in
      TiebaTypography.invalidateForSystemContentSizeCategoryChange()
      controller.applyAppearance()
    }
    themeRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (controller: TiebaForumLevelTableViewController, _: UITraitCollection) in
      controller.applyAppearance()
    }
    applyAppearance()
  }

  @objc private func closeTapped() {
    dismiss(animated: true)
  }

  private func applyAppearance() {
    identity.applyTheme()
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    view.tintColor = TiebaChromeTheme.current.tint
    noteLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    noteLabel.textColor = TiebaAccessibleColors.metadata
    card.applyTheme()
    for rowView in rowViews { rowView.applyAppearance() }
  }
}

private final class TiebaForumLevelRowView: UIView {
  private let highlightView = UIView()
  private let levelLabel = UILabel()
  private let titleLabel = UILabel()
  private let thresholdLabel = UILabel()
  private let checkView = UIImageView()
  private let textStack = UIStackView()
  private let rowStack = UIStackView()
  private let row: TiebaForumStatAPI.ForumLevelRow

  init(row: TiebaForumStatAPI.ForumLevelRow) {
    self.row = row
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    highlightView.translatesAutoresizingMaskIntoConstraints = false
    highlightView.layer.cornerRadius = TiebaDesignSystem.Radius.media
    highlightView.layer.cornerCurve = .continuous
    addSubview(highlightView)
    levelLabel.numberOfLines = 0
    levelLabel.adjustsFontForContentSizeCategory = true
    levelLabel.setContentHuggingPriority(.required, for: .horizontal)
    levelLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.adjustsFontForContentSizeCategory = true
    thresholdLabel.numberOfLines = 0
    thresholdLabel.lineBreakMode = .byWordWrapping
    thresholdLabel.adjustsFontForContentSizeCategory = true
    thresholdLabel.textColor = TiebaAccessibleColors.metadata
    let levelText = "Lv.\(row.level)"
    let hasDistinctTitle = !row.title.isEmpty && row.title != levelText
    titleLabel.text = row.title
    titleLabel.isHidden = !hasDistinctTitle
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.addArrangedSubview(titleLabel)
    textStack.addArrangedSubview(thresholdLabel)
    checkView.image = UIImage(
      systemName: "checkmark",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
    checkView.contentMode = .scaleAspectFit
    checkView.setContentHuggingPriority(.required, for: .horizontal)
    checkView.setContentCompressionResistancePriority(.required, for: .horizontal)
    checkView.alpha = row.isCurrent ? 1 : 0
    rowStack.axis = .horizontal
    rowStack.alignment = .center
    rowStack.spacing = TiebaDesignSystem.Space.ms
    rowStack.translatesAutoresizingMaskIntoConstraints = false
    rowStack.addArrangedSubview(levelLabel)
    rowStack.addArrangedSubview(textStack)
    if row.isCurrent { rowStack.addArrangedSubview(checkView) }
    addSubview(rowStack)
    NSLayoutConstraint.activate([
      highlightView.leadingAnchor.constraint(equalTo: leadingAnchor),
      highlightView.trailingAnchor.constraint(equalTo: trailingAnchor),
      highlightView.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.xxs),
      highlightView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.xxs),
      levelLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: TiebaDesignSystem.Space.xl + TiebaDesignSystem.Space.ms),
      checkView.widthAnchor.constraint(equalToConstant: TiebaDesignSystem.Space.m),
      checkView.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Space.m),
      rowStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.ms),
      rowStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.ms),
      rowStack.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      rowStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
    ])
    isAccessibilityElement = true
    accessibilityTraits = .staticText
    applyAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyAppearance() {
    let tint = TiebaChromeTheme.current.tint
    let levelText = "Lv.\(row.level)"
    let hasDistinctTitle = !row.title.isEmpty && row.title != levelText
    let thresholdText = row.threshold > 0
      ? "升级所需累计经验 \(row.threshold)"
      : "初始等级"
    levelLabel.text = levelText
    thresholdLabel.text = thresholdText
    levelLabel.font = TiebaForumSubpageTone.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .semibold))
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    thresholdLabel.font = TiebaForumSubpageTone.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.footnote, weight: .regular))
    let stacked = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    rowStack.axis = stacked ? .vertical : .horizontal
    rowStack.alignment = stacked ? .leading : .center
    levelLabel.textAlignment = .center
    levelLabel.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    levelLabel.clipsToBounds = true
    levelLabel.backgroundColor = TiebaForumTagView.levelBackground(row.level)
    levelLabel.textColor = .label
    titleLabel.textColor = .label
    thresholdLabel.textColor = TiebaAccessibleColors.metadata
    checkView.tintColor = tint
    highlightView.backgroundColor = row.isCurrent ? tint.withAlphaComponent(0.08) : .clear
    let parts = [levelText, hasDistinctTitle ? row.title : "", thresholdText].filter { !$0.isEmpty }
    accessibilityLabel = row.isCurrent
      ? "当前等级，" + parts.joined(separator: "，")
      : parts.joined(separator: "，")
    accessibilityTraits = row.isCurrent ? [.staticText, .selected] : .staticText
  }
}
