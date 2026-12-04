// 搜索页（原 src/app/search/index.tsx）：原生 UISearchController（搜索栏进
// navigationItem.searchController，不再用 36pt titleView 自绘框）+「贴/吧/人」放
// searchBar.scopeButtonTitles + 排序收进导航栏右上角原生 UIMenu。
// 2026-12 批（style.txt「搜索页」病灶）：旧实现把 TiebaSearchFieldBox 强塞
// titleView、分段与排序条另占一整行（首屏 186pt、右侧 80% 空白、缺主题刷新）；
// 现在搜索栏/分段/排序全部由系统导航栏承担，释放 76pt 死带，首屏 ~110pt。
// 结果列表：贴 = 信息流行，吧/人 = 通用行；历史/建议 + 空态沿用既有视图。
import UIKit

final class TiebaSearchViewController: UIViewController, TiebaNativeScreen {
  private enum Tab: Int, CaseIterable {
    case thread
    case forum
    case user

    var title: String {
      switch self {
      case .thread: return "贴"
      case .forum: return "吧"
      case .user: return "人"
      }
    }
  }

  /// 不要标题：搜索词在搜索框里，顶栏只留返回键 + 搜索栏（用户反馈）。
  /// 空串（而非 nil）= 显式清掉路由表的默认标题。
  var screenTitle: String? { "" }
  /// 搜索栏由宿主 navigationItem 承载（见 installSearchBar）；同时声明给壳，
  /// 这样主题切换等路径触发 syncNativeScreenChrome 时会重新落回，不会丢栏。
  var screenSearchController: UISearchController? { searchController }
  var screenHidesSearchBarWhenScrolling: Bool { false }

  /// 原生搜索控制器：搜索栏挂在宿主 navigationItem.searchController 上，
  /// 「贴 / 吧 / 人」进 searchBar.scopeButtonTitles（系统自带分段 + 动画），
  /// 排序在导航栏右上角 UIMenu。不再自绘 36pt 搜索框/分段行/排序行。
  private let searchController = UISearchController(searchResultsController: nil)
  private var searchBar: UISearchBar { searchController.searchBar }
  /// 排序按钮（导航栏右上角，原生 UIMenu；仅贴 tab 且已出结果时显示）。
  private lazy var sortItem = UIBarButtonItem(
    image: UIImage(systemName: "arrow.up.arrow.down"),
    style: .plain,
    target: nil,
    action: nil
  )
  /// 本屏所在宿主（导航壳）：搜索栏与排序按钮都落在它的 navigationItem 上。
  private weak var host: TiebaRouteHostViewController?
  private let historyView = TiebaSearchHistoryView()
  private let list = TiebaKindListContentView()
  private let stateView = TiebaStateContentView()
  private let pill = TiebaPhotoBrowserPillView()
  /// 行页发布驱动：页键换代 / 宽度闸门 / 发布序号守卫 / 缺页自愈都归它。
  /// 本页行源就是字典（makeRows），直接吃驱动的默认载荷，不必再手写一份发布流程。
  private lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "search")

  private var threadHits: [TiebaSearchAPI.ThreadHit] = []
  private var forumHits: [TiebaSearchAPI.ForumHit] = []
  private var userHits: [TiebaSearchAPI.UserHit] = []
  private var history: [TiebaSearchHistory.Item] = []
  private var expandedIds: Set<String> = []
  private var likeMirror: [String: Bool] = [:]
  private var keyword = ""
  /// 深链带进来的初始关键词（只消费一次，见 viewDidAppear）。
  private var initialKeyword: String

  init(initialKeyword: String = "") {
    self.initialKeyword = initialKeyword
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  private var hasSearched = false
  private var activeTab: Tab = .thread
  /// 当前关键词已出结果的 tab（JS useSearchController.searchedTabsRef 同义）：
  /// 切回已搜 tab 直接显示自己的桶，未搜 tab 才发请求并进加载态。
  private var searchedTabs: Set<Tab> = []
  private var order = 5
  private var page = 1
  /// 贴 tab 还有下一页吗。**只由贴桶写**：吧/人两桶不分页，而它跨 tab 共享（走查 D10-2）。
  private var hasMore = false
  private var isLoading = false
  private var requestSeq = 0
  /// 转场期间拿到的行宽（转场结束才交给驱动，见 viewDidLayoutSubviews / viewDidAppear）。
  private var pendingWidth: CGFloat = 0
  private var suggestions: [String] = []
  /// 服务端联想词（SearchSug），随输入防抖刷新；本地历史前缀匹配在它后面补位。
  private var remoteSuggestions: [String] = []
  private var suggestTask: Task<Void, Never>?
  // MARK: F-F 贴吧号精准搜人（只做输入侧；资料卡由 f4 的用户资料卡负责）
  /// 纯数字关键词（≤20 位）并行查回的 uid 用户；命中行排在「人」tab 普通结果前。
  private var uidMatch: TiebaUserCardAPI.UidUser?
  /// 命中对应的关键词：关键词一变立即作废（迟到的响应不会串台）。
  private var uidMatchKeyword = ""
  private var uidMatchTask: Task<Void, Never>?

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaListAppearance.pageBackground
    setupSearchBar()
    setupSortButton()
    historyView.onSelect = { [weak self] text in self?.commit(text) }
    historyView.onDelete = { [weak self] text in self?.deleteHistory(text) }
    historyView.onClear = { [weak self] in self?.clearHistory() }
    historyView.onToggleExpand = { [weak self] in
      guard let self else { return }
      historyViewExpanded.toggle()
      refreshHistory()
    }
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.onButtonPress = { [weak self] _ in self?.runSearch(reset: true) }
    // 搜索骨架：贴 tab = thread、吧/人 tab = row（原 SearchResultList.tsx count 6）
    stateView.skeletonVariant = .thread
    stateView.skeletonCount = 6
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    // 缺页自愈：页记录/度量被别的屏的整页 LRU 挤掉时用同一页键重推（结果仍在
    // threadHits/forumHits/… 里）。不重推的后果是行取不到内容 → 列表静默留白。
    list.onPageDataMissing = { [weak self] in self?.driver.republishCurrentPage() }
    for subview in [historyView, list, stateView, pill] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    // 内容区顶边 = 安全区顶（原生搜索栏已占导航栏，不再有分段/排序两行 76pt 死带）。
    NSLayoutConstraint.activate([
      historyView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      historyView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      historyView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      historyView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      pill.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
      pill.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.82),
      pill.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.floatingMaxWidth),
    ])
    list.isHidden = true
    stateView.isHidden = true
    refreshHistory()
    updateChrome()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    // 出现动画落定后才做行测量/设页：转场期间 publish 会在推入动画里做整页测量 +
    // 快照 apply，直接表现成搜索栏弹出时掉帧（真机反馈）。
    // 转场期间记账的宽度在这里补交给驱动（驱动内部判"宽度真变了才重推"，也会把
    // 宽度未就位时暂存的那次发布连同 reveal 钩子一起补发）。
    if pendingWidth > 0 {
      let width = pendingWidth
      pendingWidth = 0
      driver.updateWidth(width)
    }
    // 排序按钮只在贴 tab 出结果后出现：数据/主题变化后向宿主同步一次顶栏。
    syncBarItems()
    // 深链带关键词（tiebalite://search?q=…）：出现后直接出结果，不再抢焦点。
    if !initialKeyword.isEmpty, !hasSearched {
      let keyword = initialKeyword
      initialKeyword = ""
      commit(keyword)
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    installSearchBar()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    uninstallSearchBar()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // 行宽契约 = 列表宽 − 2×horizontalInset（内缩含居中留白），量化走全仓唯一实现。
    // 宽度变化（旋转/分屏）必须按新宽度重测重推：行高按精确宽度键控，旧宽度的度量
    // 会被宽度闸门拒绝 —— 这条重推由驱动负责（它自己判"量化宽度真变了才重推"）。
    let width = TiebaLayout.quantize(list.bounds.width - list.horizontalInset * 2)
    // 转场未结束时只记账（见 viewDidAppear）：transitionCoordinator 非 nil 期间
    // 布局每次变化都会走这里，就地重推会把整页 TextKit 测量压进推入动画。
    if transitionCoordinator == nil {
      driver.updateWidth(width)
    } else {
      pendingWidth = width
    }
    list.contentInsetBottom = view.safeAreaInsets.bottom + 16
  }

  // MARK: - 顶部控件

  /// 搜索栏挂宿主 navigationItem.searchController：系统负责键盘/清空钮/取消钮/
  /// 分段栏（scopeButtonTitles）与导航栏联动，低版本 iOS 17 同样可用。
  private func setupSearchBar() {
    guard let host = parent as? TiebaRouteHostViewController else {
      preconditionFailure("搜索页必须挂在 TiebaRouteHostViewController 下")
    }
    self.host = host
    searchController.searchBar.delegate = self
    searchController.searchBar.placeholder = "搜吧、搜贴、搜人"
    searchController.searchBar.returnKeyType = .search
    searchController.searchBar.autocorrectionType = .no
    searchController.searchBar.autocapitalizationType = .none
    // 「贴 / 吧 / 人」= 系统分段（scope bar），替代旧页自绘 UISegmentedControl。
    searchController.searchBar.scopeButtonTitles = Tab.allCases.map(\.title)
    searchController.searchBar.selectedScopeButtonIndex = Tab.thread.rawValue
    // 结果由本页自己画（searchResultsController = nil），不要系统盖一层遮罩。
    searchController.obscuresBackgroundDuringPresentation = false
    // 保留导航栏（返回键）在搜索激活时仍可见，不整条顶栏消失。
    searchController.hidesNavigationBarDuringPresentation = false
  }

  /// 搜索栏挂在宿主上：离开本屏（push/切屏/弹面板）时摘掉，回来再挂，避免
  /// 搜索栏泄漏到别的屏；同时固定 .stacked 放置（iOS 26 默认可能走 integrated），
  /// 保证搜索栏始终是标题下方整行，而不是被塞进尾随边。
  private func installSearchBar() {
    guard let host else { return }
    host.navigationItem.searchController = searchController
    host.navigationItem.hidesSearchBarWhenScrolling = false
    if #available(iOS 16.0, *) {
      host.navigationItem.preferredSearchBarPlacement = .stacked
    }
  }

  private func uninstallSearchBar() {
    guard let host else { return }
    if searchController.isActive { searchController.isActive = false }
    if host.navigationItem.searchController === searchController {
      host.navigationItem.searchController = nil
    }
  }

  private func setupSortButton() {
    rebuildSortMenu()
  }

  private func rebuildSortMenu() {
    let options: [(value: Int, title: String)] = [(5, "按时间"), (2, "按相关性")]
    let actions = options.map { option in
      UIAction(
        title: option.title,
        state: order == option.value ? .on : .off
      ) { [weak self] _ in
        guard let self, order != option.value else { return }
        order = option.value
        rebuildSortMenu()
        if !keyword.isEmpty { runSearch(reset: true) }
      }
    }
    sortItem.menu = UIMenu(title: "排序", children: actions)
    sortItem.accessibilityLabel = options.first { $0.value == order }?.title ?? "排序"
  }

  /// 右上角排序按钮的显示条件（原生 UIMenu 收入导航栏；不占内容区高度）。
  private var showsSortItem: Bool { hasSearched && activeTab == .thread }

  var screenRightBarItems: [UIBarButtonItem]? {
    showsSortItem ? [sortItem] : nil
  }

  /// 数据/选中态变化后向宿主重同步顶栏（搜索栏 + 排序按钮都挂在宿主上）。
  private func syncBarItems() {
    host?.syncNativeScreenChrome()
  }

  /// 主题变化：背景、空态、行色（行字典里的主题色是发布时注入的）一起重刷。
  func screenThemeDidChange() {
    view.backgroundColor = TiebaListAppearance.pageBackground
    stateView.isDark = TiebaChromeTheme.current.dark
    refreshSuggestionDisplay()
    if hasSearched, !list.isHidden {
      publish(fresh: true)
    }
    syncBarItems()
  }

  private var historyViewExpanded = false

  private func updateChrome() {
    // 聚焦就进历史/建议区（含"搜索后再点搜索框改词"，输入中的联想词才有地方显示）；
    // 收起键盘（commit / 滚动列表）立刻回到结果列表。
    let editing = searchBar.isFirstResponder
    let showHistory = !hasSearched || editing
    historyView.isHidden = !showHistory
    if showHistory {
      list.isHidden = true
      stateView.isHidden = true
    } else if let currentState {
      // 退出编辑态要把结果区按原状态放回来：只藏不还原（清空后又输入）会剩下
      // 整块空白——historyView 藏了、列表还被关着。
      showState(currentState)
    } else {
      showList()
    }
    syncBarItems()
  }

  // MARK: - 历史

  private func refreshHistory() {
    history = TiebaSearchHistory.load(forumId: nil, limit: 20)
    refreshSuggestionDisplay()
  }

  /// 建议区 = 服务端联想词在前，本地历史前缀匹配补位（去重，最多 8 条）。
  private func currentSuggestions() -> [String] {
    let text = (searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return [] }
    // 服务端联想词直接采信（它们就是为这个词生成的，未必前缀命中）；历史只补前缀命中。
    // 前缀比对除了原样，再比一遍**折叠形**（小写 + 去重音 + 西里尔/希腊/汉字转拉丁）：
    // 俄语吧名「Москва」敲 moskva 能命中，反过来敲「МОСКВА」也能被 mosk 命中。
    // 只放宽本地历史，不动发给服务端的查询词——服务端按原词检索，客户端改不了它的规则。
    let foldedQuery = TiebaTransliteration.searchFolded(text)
    let localMatches = history.map(\.keyword).filter { keyword in
      if keyword.hasPrefix(text) { return true }
      guard !foldedQuery.isEmpty else { return false }
      return TiebaTransliteration.searchFolded(keyword).hasPrefix(foldedQuery)
    }
    var seen: Set<String> = []
    var out: [String] = []
    for candidate in remoteSuggestions + localMatches where !candidate.isEmpty {
      if seen.insert(candidate).inserted { out.append(candidate) }
      if out.count >= 8 { break }
    }
    return out
  }

  private func refreshSuggestionDisplay() {
    suggestions = currentSuggestions()
    historyView.configure(
      suggestions: suggestions,
      history: history,
      expanded: historyViewExpanded
    )
  }

  /// 输入联想：250ms 防抖 + 词一致才落库（旧请求回来时输入已变则丢弃）。
  private func scheduleSuggestions(for text: String) {
    suggestTask?.cancel()
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      remoteSuggestions = []
      refreshSuggestionDisplay()
      return
    }
    suggestTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 250_000_000)
      guard !Task.isCancelled else { return }
      let list = (try? await TiebaSearchAPI.suggest(word: trimmed)) ?? []
      guard let self, !Task.isCancelled else { return }
      let current = (self.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard current == trimmed else { return }
      self.remoteSuggestions = list
      self.refreshSuggestionDisplay()
    }
  }

  private func deleteHistory(_ text: String) {
    history = TiebaSearchHistory.remove(keyword: text, forumId: nil, limit: 20)
    refreshHistory()
  }

  private func clearHistory() {
    TiebaSceneHaptics.fire("destructive")
    TiebaSearchHistory.clear(forumId: nil)
    refreshHistory()
  }

  // MARK: - 搜索

  /// 切 tab（系统 scope bar 选中项变化）：已搜过的 tab 直接显示自己的桶（零请求），
  /// 未搜的才发起——与旧页 JS selectTab 同语义。
  private func handleScopeChange(_ index: Int) {
    guard let next = Tab(rawValue: index), next != activeTab else { return }
    TiebaSceneHaptics.fire("segment")
    activeTab = next
    updateChrome()
    guard hasSearched, !keyword.isEmpty else { return }
    if searchedTabs.contains(next) {
      showCurrentTabContent()
    } else {
      runSearch(reset: true)
    }
  }

  /// 切回已搜 tab：立即上该 tab 自己的桶（空桶 = 空态，有行 = 列表）。
  private func showCurrentTabContent() {
    if currentCount == 0 {
      showState(.empty(image: "doc.text.magnifyingglass", text: emptyText, retryTitle: "重试"))
      return
    }
    list.footerState = activeTab == .thread && hasMore ? .more : .none
    // 行测量 + 设页完成后才显示（reveal）：否则上一 tab 的旧页会多停一帧。
    stateView.isHidden = true
    publish(fresh: true, reveal: true)
  }

  private func commit(_ text: String) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    searchBar.text = trimmed
    searchBar.resignFirstResponder()
    suggestTask?.cancel()
    remoteSuggestions = []
    suggestions = []
    // 历史写盘（3 条写 + 重读）不在主线程同步跑；回来后只更内存副本。
    Task { @MainActor in
      history = await TiebaSearchHistory.append(keyword: trimmed, forumId: nil, limit: 20)
    }
    if trimmed == keyword, hasSearched {
      updateChrome()
      return
    }
    keyword = trimmed
    hasSearched = true
    // 新关键词：三桶全清 + 已搜集合只剩当前 tab（JS commitKeyword 同）。
    threadHits = []
    forumHits = []
    userHits = []
    searchedTabs = [activeTab]
    expandedIds = []
    // F-F：纯数字（≤20 位）= 可能是贴吧号，与普通搜索**并行**按 uid 查人。
    cancelUIDMatch()
    if let tiebaUid = Self.numericTiebaUid(in: trimmed) {
      startUIDMatch(tiebaUid: tiebaUid)
    }
    updateChrome()
    runSearch(reset: true)
  }

  // MARK: - F-F 贴吧号精准搜人

  /// 纯数字贴吧号（1…20 位）；含任何非 ASCII 数字一律不当作 uid。
  private static func numericTiebaUid(in text: String) -> String? {
    guard (1...20).contains(text.count) else { return nil }
    return text.allSatisfy { $0.isASCII && $0.isNumber } ? text : nil
  }

  private func startUIDMatch(tiebaUid: String) {
    uidMatchTask = Task { @MainActor [weak self] in
      guard let self else { return }
      guard let user = try? await TiebaUserCardAPI.userByTiebaUid(tiebaUid),
            user.tiebaUid == tiebaUid else { return }
      guard !Task.isCancelled else { return }
      applyUIDMatch(user)
    }
  }

  private func cancelUIDMatch() {
    uidMatchTask?.cancel()
    uidMatchTask = nil
    uidMatch = nil
    uidMatchKeyword = ""
  }

  /// 命中后置顶到「人」tab：普通搜索结果照旧并行跑，人 tab 首次出结果时把命中行排在最前。
  /// 未搜过人 tab 时主动切过去（否则用户看不到命中），已搜过就直接重发当前桶。
  private func applyUIDMatch(_ user: TiebaUserCardAPI.UidUser) {
    guard hasSearched, uidMatchKeyword.isEmpty || uidMatchKeyword == keyword else { return }
    uidMatch = user
    uidMatchKeyword = keyword
    if activeTab != .user {
      activeTab = .user
      searchBar.selectedScopeButtonIndex = Tab.user.rawValue
    }
    updateChrome()
    if searchedTabs.contains(.user) {
      showCurrentTabContent()
    } else {
      runSearch(reset: true)
    }
  }

  /// 已生效的 uid 命中行（人 tab 已有一条同 uid 的普通结果时不再重复置顶）。
  private var visibleUIDMatch: TiebaUserCardAPI.UidUser? {
    guard let uidMatch, uidMatchKeyword == keyword else { return nil }
    guard !userHits.contains(where: { $0.uid == uidMatch.tiebaUid }) else { return nil }
    return uidMatch
  }

  /// uid 命中行：与 TiebaSearchAPI.UserHit 的 row 同 schema（kind simple + variant user），
  /// 左侧头像区用贴吧号做角标，副标题给简介 / 吧龄 / 贴吧号，点击走既有 .user(uid:)。
  private func uidMatchRow(_ user: TiebaUserCardAPI.UidUser) -> [String: Any] {
    var subtitle: [String] = []
    if !user.intro.isEmpty { subtitle.append(user.intro) }
    if !user.tbAge.isEmpty { subtitle.append("吧龄 \(user.tbAge)") }
    subtitle.append("贴吧号 \(user.tiebaUid)")
    return [
      "kind": "simple",
      "variant": "user",
      "a11y": "贴吧号精确命中 \(user.displayName)",
      "avatar": user.portrait,
      "avatarInitial": String(user.displayName.prefix(1)),
      "avatarSize": 44,
      "title": user.displayName,
      "titleSize": 16,
      "titleWeight": 600,
      "titleLineHeight": 21,
      "subtitle": subtitle.joined(separator: " · "),
      "subtitleSize": 13,
      "subtitleLineHeight": 18,
      "subtitleMarginTop": 2,
      "badge": "贴吧号",
      "badgeSize": 12,
      "badgeWeight": 600,
      "badgePaddingH": 7,
      "badgePaddingV": 3,
      "badgeRadius": 8,
      "chevron": true,
      "marginH": 10,
      "marginV": 6,
      "paddingH": 14,
      "paddingV": 14,
      "gap": 12,
      "radius": 20,
      "borderWidth": 0.5,
    ]
  }

  /// 结果区当前在显示什么（nil = 列表）：退出编辑态时按它还原（见 updateChrome）。
  private var currentState: TiebaState?

  private func showState(_ state: TiebaState) {
    if case .loading = state {
      // 贴 tab 的真实行是 TweetCard → thread 同形；吧/人 = 通用行
      stateView.skeletonVariant = activeTab == .thread ? .thread : .row
    }
    currentState = state
    stateView.state = state
    stateView.isHidden = false
    list.isHidden = true
  }

  private func showList() {
    currentState = nil
    stateView.isHidden = true
    list.isHidden = false
  }

  private func runSearch(reset: Bool) {
    guard !keyword.isEmpty else { return }
    // 下一页页码只在成功后提交：失败不回退就会跳过一页（page 保持原值可重试）。
    let requestPage = reset ? 1 : page + 1
    if reset {
      page = 1
      prefetched = nil
      prefetchingPage = 0
    }
    requestSeq += 1
    let seq = requestSeq
    let target = activeTab
    isLoading = true
    if reset {
      // 只清当前桶：切 tab / 换排序重搜时其它桶的已有结果保留（与旧页同）。
      switch target {
      case .thread: threadHits = []
      case .forum: forumHits = []
      case .user: userHits = []
      }
      expandedIds = []
      publish(fresh: true)
      // 桶已清空 → 立即加载态（不再沿用上一 tab 留在屏上的列表页）。
      showState(.loading)
    }
    Task { @MainActor in
      defer {
        if seq == requestSeq { isLoading = false }
      }
      do {
        switch target {
        case .thread:
          let result = try await TiebaSearchAPI.threads(keyword: keyword, page: requestPage, order: order)
          guard seq == requestSeq else { return }
          if reset {
            threadHits = dedupedThreads(visibleThreadHits(result.hits), excluding: [])
          } else {
            threadHits.append(
              contentsOf: dedupedThreads(
                visibleThreadHits(result.hits), excluding: Set(threadHits.map(\.id))
              )
            )
          }
          page = requestPage
          hasMore = result.hasMore
        // 吧/人两桶不分页，**不写 hasMore**：它跨 tab 共享，这里清零会把贴桶的分页游标
        // 一起抹掉——切回贴 tab 后页脚变 .none、loadMore 直接被拒（走查 D10-2）。
        // 两桶的页脚本来就由 target == .thread 判定压成 .none，不需要它参与。
        case .forum:
          let hits = try await TiebaSearchAPI.forums(keyword: keyword)
          guard seq == requestSeq else { return }
          forumHits = dedupedForums(hits)
        case .user:
          let hits = try await TiebaSearchAPI.users(keyword: keyword)
          guard seq == requestSeq else { return }
          var users = dedupedUsers(hits)
          // F-F：uid 精确命中优先占位（同 uid 的模糊结果去掉，避免一行重复两次）。
          if let match = uidMatch, uidMatchKeyword == keyword {
            users.removeAll { $0.uid == match.tiebaUid }
          }
          userHits = users
        }
        searchedTabs.insert(target)
        // 只有目标 tab 还是当前 tab 才动 UI：切到已缓存 tab 期间到达的响应
        // 只落桶，屏上显示的是新 activeTab 自己的内容。
        if target == activeTab {
          if currentCount == 0 {
            showState(.empty(image: "doc.text.magnifyingglass", text: emptyText, retryTitle: "重试"))
          } else {
            list.footerState = target == .thread && hasMore ? .more : .none
            // 设页完成后再显示：新页落位前不露出上一 tab 的旧页。
            publish(fresh: true, reveal: true)
          }
          if reset, isUserRefresh { TiebaSceneHaptics.fire("toggle") }
        }
      } catch {
        guard seq == requestSeq else { return }
        if target == activeTab, currentCount == 0 {
          showState(.error(message: error.localizedDescription))
        } else if target == activeTab {
          // 已有结果时静默失败：底部 loadMore 态要复位，否则 spinner 卡住。
          list.footerState = target == .thread && hasMore ? .more : .none
          pill.showResult(success: false, text: "加载失败")
        }
      }
      isUserRefresh = false
      list.endRefreshing()
      syncBarItems()
    }
  }

  private var isUserRefresh = false

  private var currentCount: Int {
    switch activeTab {
    case .thread: return threadHits.count
    case .forum: return forumHits.count
    case .user: return userHits.count + (visibleUIDMatch == nil ? 0 : 1)
    }
  }

  private var emptyText: String {
    switch activeTab {
    case .thread: return "未找到相关贴子"
    case .forum: return "未找到相关贴吧"
    case .user: return "未找到相关用户"
    }
  }

  private func loadMore() {
    guard activeTab == .thread, hasMore, !isLoading else { return }
    // 预取命中：直接发布，不再发一次网络（用户滚到底的等待被提前消化掉了）。
    if let ready = prefetched, ready.page == page + 1,
      ready.keyword == keyword, ready.order == order
    {
      prefetched = nil
      // 预取页在"预取之后才拉黑"的情况下可能带旧行：落地时同样过一遍屏蔽表。
      threadHits.append(contentsOf: visibleThreadHits(ready.hits))
      page = ready.page
      hasMore = ready.hasMore
      list.footerState = ready.hasMore ? .more : .none
      publish(fresh: true)
      return
    }
    list.footerState = .loading
    runSearch(reset: false)
  }

  // MARK: - 下一页预取（issue #16 第 4 点：提升搜索进帖/翻页速度）

  /// 已预取但尚未发布的下一页。只缓存一页：预取是为了"滚到底不等待"，
  /// 不是为了把整个结果集读进内存（内存/流量换不来体验）。
  private struct PrefetchedPage {
    let keyword: String
    let order: Int
    let page: Int
    let hits: [TiebaSearchAPI.ThreadHit]
    let hasMore: Bool
  }

  private var prefetched: PrefetchedPage?
  private var prefetchingPage = 0

  /// 距页尾 ≤4 行时提前拉下一页；关键词/排序/页码任一变化即作废。
  private func prefetchNextPageIfNeeded(visibleEnd: Int, total: Int) {
    guard activeTab == .thread, hasMore, !isLoading, total > 0 else { return }
    guard total - visibleEnd <= 4 else { return }
    let next = page + 1
    if let prefetched, prefetched.page == next,
      prefetched.keyword == keyword, prefetched.order == order
    {
      return
    }
    guard prefetchingPage != next else { return }
    prefetchingPage = next
    let word = keyword
    let sortOrder = order
    Task { @MainActor in
      defer {
        if prefetchingPage == next { prefetchingPage = 0 }
      }
      guard let result = try? await TiebaSearchAPI.threads(
        keyword: word, page: next, order: sortOrder
      ) else { return }
      // 响应回来时用户可能已经改词/改排序/翻页：只在"游标没动"时才收下。
      guard word == keyword, sortOrder == order, page + 1 == next, !isLoading else { return }
      prefetched = PrefetchedPage(
        keyword: word, order: sortOrder, page: next,
        hits: result.hits, hasMore: result.hasMore
      )
    }
  }

  /// 拉黑/屏蔽词过滤（审计 B8）：贴子结果落地前过 TiebaPostBlockFilter。
  /// 屏蔽作者只在本地 removeAll 行不够——重搜/翻页/预取命中时同一批内容会复活，
  /// 所以过滤放在每次写 threadHits 的入口（runSearch 两个分支 + 预取消费）。
  private func visibleThreadHits(_ hits: [TiebaSearchAPI.ThreadHit]) -> [TiebaSearchAPI.ThreadHit] {
    let filter = TiebaPostBlockFilter.load()
    guard !filter.isEmpty || !filter.users.isEmpty else { return hits }
    return hits.filter { hit in
      let row = hit.row
      if !filter.isEmpty {
        let title = TiebaSimpleRowParser.string(row["title"]) ?? ""
        let abstract = TiebaSimpleRowParser.string(row["abstract"]) ?? ""
        if filter.isContentBlocked("\(title) \(abstract)") { return false }
      }
      if !filter.users.isEmpty {
        let uid = TiebaSimpleRowParser.string(row["authorId"]) ?? ""
        let name = TiebaSimpleRowParser.nonEmpty(row["authorNameShow"])
          ?? TiebaSimpleRowParser.string(row["authorName"]) ?? ""
        if filter.isUserBlocked(uid: uid, name: name) { return false }
      }
      return true
    }
  }

  /// 结果去重（服务端跨页重复/抖动）：贴按 id、吧按名、人按 uid；空 id 原样保留。
  private func dedupedThreads(
    _ hits: [TiebaSearchAPI.ThreadHit], excluding existing: Set<String>
  ) -> [TiebaSearchAPI.ThreadHit] {
    var seen = existing
    return hits.filter { hit in
      guard !hit.id.isEmpty else { return true }
      return seen.insert(hit.id).inserted
    }
  }

  private func dedupedForums(_ hits: [TiebaSearchAPI.ForumHit]) -> [TiebaSearchAPI.ForumHit] {
    var seen = Set<String>()
    return hits.filter { $0.name.isEmpty || seen.insert($0.name).inserted }
  }

  private func dedupedUsers(_ hits: [TiebaSearchAPI.UserHit]) -> [TiebaSearchAPI.UserHit] {
    var seen = Set<String>()
    return hits.filter { $0.uid.isEmpty || seen.insert($0.uid).inserted }
  }

  // MARK: - 发布行

  /// 造行 + 发布交给驱动：页键换代、宽度闸门、序号守卫、后台整页测量、换页全在驱动里，
  /// 本页只提供行源与"新页落地后要不要露出列表"。
  private func publish(fresh: Bool, reveal: Bool = false) {
    // reveal 必须等新页真正落到列表之后再做：否则上一 tab 的旧页会多停一帧。
    // 宽度未就位时驱动会把这次发布连同钩子一起暂存，补发落地时同样会回调它。
    var onLanded: (@MainActor () -> Void)?
    if reveal {
      onLanded = { [weak self] in self?.showList() }
    }
    driver.publish(
      fresh: fresh,
      onLanded: onLanded,
      makeRows: { [weak self] in self?.makeRows() ?? [] }
    )
  }

  private func makeRows() -> [[String: Any]] {
    switch activeTab {
    case .thread:
      return threadHits.map { hit in
        var row = hit.row
        row["expanded"] = expandedIds.contains(hit.id)
        return row
      }
    case .forum:
      return forumHits.map { themed($0.row) }
    case .user:
      var rows: [[String: Any]] = []
      if let match = visibleUIDMatch {
        rows.append(themed(uidMatchRow(match)))
      }
      rows.append(contentsOf: userHits.map { themed($0.row) })
      return rows
    }
  }

  /// 通用行的主题色（发布时注入：深色/自定义主题下卡片底与描边才正确）。
  private func themed(_ row: [String: Any]) -> [String: Any] {
    var row = row
    row["colors"] = TiebaRowTheme.colors()
    return row
  }

  // MARK: - 事件

  private func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, let region, let actionIndex):
      handleRowTap(index: index, region: region, actionIndex: actionIndex)
    case .menuAction(let index, let action):
      handleMenuAction(index: index, action: action)
    case .mediaAction(let index, _, let action, let url, let originURL):
      handleMediaAction(index: index, action: action, url: url, originURL: originURL)
    case .reachEnd, .footerTap:
      loadMore()
    case .visibleRangeChange(let start, let end, let count):
      if activeTab == .thread {
        // 滚动停稳后预热可见的前两条帖子（issue #16 第 4 点：进帖更快）。
        let ids = (start..<min(end, threadHits.count)).map { threadHits[$0].id }
        TiebaThreadWarmup.schedule(ids)
        // 距页尾 ≤4 行时预取下一页，用户滚到底时直接发布（issue #16 第 4 点）。
        prefetchNextPageIfNeeded(visibleEnd: end, total: count)
      }
    case .refreshRequested:
      isUserRefresh = true
      // 下拉刷新 = 用户主动要最新结果：丢掉进程内搜索页缓存，否则会拿回 5 分钟内的旧页。
      TiebaSearchAPI.clearThreadPageCache()
      runSearch(reset: true)
    default:
      break
    }
  }

  private func handleRowTap(index: Int, region: String, actionIndex: Int?) {
    switch activeTab {
    case .thread:
      guard threadHits.indices.contains(index) else { return }
      let thread = threadHits[index]
      switch region {
      case "chip":
        let forumName = TiebaSimpleRowParser.string(thread.row["forumName"]) ?? ""
        guard !forumName.isEmpty else { return }
        TiebaNavigator.shared.navigate(.forum(name: forumName))
      case "action":
        switch actionIndex {
        case 1: shareThread(thread)
        case 2: toggleLike(thread, index: index)
        default: openThread(thread)
        }
      case "showMore":
        guard !thread.id.isEmpty, expandedIds.insert(thread.id).inserted else { return }
        TiebaSceneHaptics.fire("toggle")
        publish(fresh: true)
      case "quote":
        // 转发引用卡 → 原帖；老数据缺 tid 退回整卡进帖。
        if let quoteId = TiebaFeedRowInteraction.quotedThreadId(in: thread.row) {
          TiebaSceneHaptics.fire("press")
          TiebaNavigator.shared.navigate(.thread(id: quoteId))
        } else {
          openThread(thread)
        }
      default:
        openThread(thread)
      }
    case .forum:
      guard forumHits.indices.contains(index) else { return }
      let name = forumHits[index].name
      guard !name.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.forum(name: name))
    case .user:
      var index = index
      if let match = visibleUIDMatch {
        if index == 0 {
          TiebaSceneHaptics.fire("press")
          TiebaNavigator.shared.navigate(.user(uid: match.tiebaUid))
          return
        }
        index -= 1
      }
      guard userHits.indices.contains(index) else { return }
      let uid = userHits[index].uid
      guard !uid.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.user(uid: uid))
    }
  }

  private func handleMenuAction(index: Int, action: String) {
    guard activeTab == .thread, threadHits.indices.contains(index) else { return }
    let thread = threadHits[index]
    switch action {
    case "block":
      blockAuthor(thread)
    case "dislike":
      presentDislikeSheet(thread, index: index)
    case "copy-title":
      let title = TiebaSimpleRowParser.string(thread.row["title"]) ?? ""
      guard !title.isEmpty else { return }
      TiebaClipboard.setString(title)
    default:
      break
    }
  }

  /// 行内图片长按菜单（保存照片 / 分享照片）：url 优先 originURL（空串按缺省，
  /// 与旧 payload 判读同）。
  private func handleMediaAction(index: Int, action: String, url: String?, originURL: String?) {
    guard activeTab == .thread, threadHits.indices.contains(index) else { return }
    let source = (originURL.flatMap { $0.isEmpty ? nil : $0 }) ?? url ?? ""
    guard !source.isEmpty else { return }
    let forumName = TiebaSimpleRowParser.string(threadHits[index].row["forumName"]) ?? ""
    if action == "save-image" {
      TiebaFeedImageActions.save(url: source, forumName: forumName, presenter: self)
    } else {
      TiebaFeedImageActions.share(
        url: source,
        forumName: forumName,
        presenter: self,
        sourceRect: CGRect(x: view.bounds.midX, y: view.bounds.maxY - 40, width: 1, height: 1)
      )
    }
  }

  /// 不感兴趣：原因面板 → 上报 → 折叠退场（与动态流同一面板类/上报接口）。
  private func presentDislikeSheet(_ hit: TiebaSearchAPI.ThreadHit, index: Int) {
    TiebaSceneHaptics.fire("sheet-present")
    let sheet = TiebaDislikeSheetViewController { [weak self] ids in
      self?.submitDislike(hit, index: index, ids: ids)
    }
    present(sheet, animated: true)
  }

  private func submitDislike(_ hit: TiebaSearchAPI.ThreadHit, index: Int, ids: String) {
    guard !hit.id.isEmpty else { return }
    let forumId = TiebaSimpleRowParser.string(hit.row["forumId"]) ?? ""
    Task { @MainActor in
      do {
        try await TiebaFeedAPI.submitDislike(
          threadId: hit.id,
          dislikeIds: ids,
          forumId: forumId
        )
        TiebaSceneHaptics.fire("action-success")
        // 先折叠再删（原 JS collapsingId + 360ms 兜底）：下面卡片等新快照补位。
        list.collapseRowThen(atIndex: index) { [weak self] in
          guard let self else { return }
          threadHits.removeAll { $0.id == hit.id }
          if threadHits.isEmpty {
            showState(.empty(image: "doc.text.magnifyingglass", text: emptyText, retryTitle: "重试"))
          } else {
            publish(fresh: true)
          }
        }
      } catch {
        TiebaSceneHaptics.fire("action-fail")
        pill.showResult(success: false, text: "提交失败，请稍后重试")
      }
    }
  }

  private func openThread(_ hit: TiebaSearchAPI.ThreadHit) {
    guard !hit.id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.thread(id: hit.id))
  }

  private func shareThread(_ hit: TiebaSearchAPI.ThreadHit) {
    let url = "https://tieba.baidu.com/p/\(hit.id)"
    let title = TiebaSimpleRowParser.string(hit.row["title"]) ?? ""
    TiebaShareSheet.present(text: title.isEmpty ? url : "\(title)\n\(url)", from: self)
  }

  private func toggleLike(_ hit: TiebaSearchAPI.ThreadHit, index: Int) {
    guard !hit.id.isEmpty else { return }
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    let latest = likeMirror[hit.id] ?? (TiebaSimpleRowParser.bool(hit.row["hasAgree"]) ?? false)
    let next = !latest
    likeMirror[hit.id] = next
    TiebaSceneHaptics.fire("like")
    applyLike(index, next)
    Task { @MainActor in
      do {
        try await TiebaThreadActionAPI.setAgree(threadId: hit.id, postId: hit.id, agree: next)
        TiebaSceneHaptics.fire("action-success")
        pill.showResult(success: true, text: next ? "点赞成功" : "已取消点赞")
      } catch {
        if let vmError = error as? TiebaViewModelError, vmError.message.contains("点过赞") {
          TiebaSceneHaptics.fire("action-success")
          return
        }
        TiebaSceneHaptics.fire("action-fail")
        likeMirror[hit.id] = latest
        applyLike(index, latest)
        pill.showResult(success: false, text: "点赞失败，请稍后重试")
      }
    }
  }

  private func applyLike(_ index: Int, _ liked: Bool) {
    guard threadHits.indices.contains(index) else { return }
    var row = threadHits[index].row
    row["hasAgree"] = liked
    let count = TiebaSimpleRowParser.double(row["zanNum"]) ?? 0
    row["zanNum"] = max(0, count + (liked ? 1 : -1))
    threadHits[index].row = row
    publish(fresh: false)
  }

  private func blockAuthor(_ hit: TiebaSearchAPI.ThreadHit) {
    let uid = TiebaSimpleRowParser.string(hit.row["authorId"]) ?? ""
    guard !uid.isEmpty else { return }
    let name = TiebaSimpleRowParser.string(hit.row["authorName"]) ?? ""
    let user = TiebaBlockedUser(
      id: String(Int(Date().timeIntervalSince1970 * 1000)),
      uid: uid,
      username: name.isEmpty ? nil : name
    )
    do {
      try TiebaBlockStore.add(user: user)
    } catch {
      TiebaSceneHaptics.fire("action-fail")
      return
    }
    TiebaSceneHaptics.fire("action-success")
    threadHits.removeAll { $0.id == hit.id }
    if threadHits.isEmpty {
      showState(.empty(image: "doc.text.magnifyingglass", text: emptyText, retryTitle: "重试"))
    } else {
      publish(fresh: true)
    }
  }
}

// MARK: - UISearchBarDelegate

extension TiebaSearchViewController: UISearchBarDelegate {
  func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
    // 编辑态决定历史/建议区可见性（聚焦显示建议，收起键盘回结果）。
    updateChrome()
    scheduleSuggestions(for: searchText)
    refreshSuggestionDisplay()
  }

  func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
    updateChrome()
    refreshSuggestionDisplay()
  }

  func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
    updateChrome()
  }

  func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
    searchBar.resignFirstResponder()
    commit(searchBar.text ?? "")
  }

  /// 「贴 / 吧 / 人」= 系统 scope bar 的选中项（替代旧页自绘分段行）。
  func searchBar(_ searchBar: UISearchBar, selectedScopeButtonIndexDidChange selectedScope: Int) {
    handleScopeChange(selectedScope)
  }

  func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
    // 系统搜索控制器的取消既清文本又收起搜索态（scope bar 一并消失）；
    // 空文本点取消 = 返回上一屏（旧页交互保留）。
    if (searchBar.text ?? "").isEmpty {
      TiebaNavigator.shared.goBack()
      return
    }
    searchBar.text = ""
    suggestTask?.cancel()
    remoteSuggestions = []
    refreshHistory()
    updateChrome()
  }
}
