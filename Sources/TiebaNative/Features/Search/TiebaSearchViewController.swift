// 全局搜索由导航宿主承载，分类独占一行，避免窄屏挤压中文输入。
// 结果列表：帖子走连续阅读面（复用 TiebaFeedRow*），贴吧/用户走统一连续行；
// 历史/联想为覆盖层（连续淡入，保留结果列表状态与滚动位置）；摘要行展示
// 已加载数量，排序仅在帖子分类放在摘要行右侧。分页/预取/取消/缺页自愈沿用原逻辑。
import UIKit

final class TiebaSearchViewController: UIViewController, TiebaNativeScreen {
  enum Tab: Int, CaseIterable {
    case thread
    case forum
    case user

    var title: String {
      switch self {
      case .thread: return "帖子"
      case .forum: return "贴吧"
      case .user: return "用户"
      }
    }

    var buttonID: String {
      switch self {
      case .thread: return "thread"
      case .forum: return "forum"
      case .user: return "user"
      }
    }

    init?(buttonID: String) {
      switch buttonID {
      case "thread": self = .thread
      case "forum": self = .forum
      case "user": self = .user
      default: return nil
      }
    }
  }

  var screenTitle: String? { "全局搜索" }
  var screenSearchController: UISearchController? { searchController }
  var screenHidesSearchBarWhenScrolling: Bool { false }

  let searchController = UISearchController(searchResultsController: nil)
  var searchField: UISearchTextField { searchController.searchBar.searchTextField }
  let scopeControl = UISegmentedControl(items: Tab.allCases.map(\.title))

  // 搜索词留在系统输入框，摘要行展示已加载数量与帖子排序。
  let summaryBar = UIView()
  let summaryColumnGuide = UILayoutGuide()
  let summaryLabel = UILabel()
  let sortButton = UIButton(type: .system)
  let summaryTrailingStack = UIStackView()
  let summaryHairline = UIView()
  var summaryHeightConstraint: NSLayoutConstraint?

  let historyView = TiebaSearchHistoryView()
  let queryPrompt = UILabel()
  var returnAfterSearchDismissal = false
  let list = TiebaKindListContentView()
  let stateView = TiebaStateContentView()
  let skeletonView = TiebaSearchSkeletonView()
  /// 行页发布驱动：页键换代 / 宽度闸门 / 发布序号守卫 / 缺页自愈都归它。
  lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "search")

  var threadHits: [TiebaSearchAPI.ThreadHit] = []
  var forumHits: [TiebaSearchAPI.ForumHit] = []
  var userHits: [TiebaSearchAPI.UserHit] = []
  var history: [TiebaSearchHistory.Item] = []
  /// 历史关键词的折叠形缓存（小写/去音标/转写）：随 history 变化整体失效，
  /// 输入防抖期间不重复跑 ICU 转写。
  var historyFoldedCache: [String: String] = [:]
  var expandedIds: Set<String> = []
  var likeMirror: [String: Bool] = [:]
  private var searchOwner = TiebaSession.activeUid
  var likeGeneration: [String: Int] = [:]
  var likeTasks: [String: Task<Void, Never>] = [:]
  var keyword = ""
  /// 深链/路由带进来的初始关键词：viewDidLoad 装配完即消费一次（首帧直接是加载/结果态）。
  private var initialKeyword: String
  /// 搜索入口首次出现时自动聚焦搜索框（键盘弹出、下方展示历史），返回本页不重复聚焦。
  private var didAutoFocusSearchBar = false
  var inlineLoadingIndicator = UIActivityIndicatorView(style: .medium)
  /// 顶部轻量加载提示是否正在展示（摘要行内的小 spinner，不切全屏骨架）。
  var inlineLoadingVisible = false
  private var contentSizeRegistration: UITraitChangeRegistration?
  /// 当前搜索请求：新搜索/切 tab/改排序/离屏/deinit 时取消，旧关键词网络工作立即停止。
  var searchTask: Task<Void, Never>?
  /// 下一页预取任务：同上取消。
  var prefetchTask: Task<Void, Never>?
  var prefetchSeq = 0
  /// 历史异步读写任务（loadAsync/removeAsync/clearAsync/append）。
  var historyTask: Task<Void, Never>?
  var historySeq = 0
  /// 显示偏好订阅与上次已应用指纹（字号/隐藏媒体/外观档等）。
  var preferenceObservation: TiebaPreferenceObservation?
  var lastPreferenceSignature = ""

  init(initialKeyword: String = "") {
    self.initialKeyword = initialKeyword
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  var hasSearched = false
  var activeTab: Tab = .thread
  /// 当前关键词已出结果的 tab：切回已搜 tab 直接显示自己的桶，未搜 tab 才发请求并进加载态。
  var searchedTabs: Set<Tab> = []
  var order = 5
  var pendingSortRollback: Int?
  var page = 1
  /// 贴 tab 还有下一页吗。只由贴桶写；吧/人两桶不分页。
  var hasMore = false
  var isLoading = false
  /// 翻页数据到位后等列表真正 land 再收 footer。
  var loadMoreAwaitingLand = false
  var requestSeq = 0
  /// 转场期间拿到的行宽（转场结束才交给驱动）。
  private var pendingWidth: CGFloat = 0
  var suggestions: [String] = []
  /// 服务端联想词（SearchSug），随输入防抖刷新；本地历史前缀匹配在它后面补位。
  var remoteSuggestions: [String] = []
  var suggestTask: Task<Void, Never>?
  // MARK: F-F 贴吧号精准搜人
  var uidMatch: TiebaUserCardAPI.UidUser?
  var uidMatchKeyword = ""
  var uidMatchTask: Task<Void, Never>?
  var historyViewExpanded = false
  /// 结果区当前在显示什么（nil = 列表）。
  var currentState: TiebaState?
  /// 上一次已播报的状态文案。
  var lastStateAnnouncement = ""
  var isUserRefresh = false

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaForumSurface.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    list.palette = TiebaChromePalette.listPalette()
    list.horizontalInset = 0
    list.backgroundColor = TiebaForumSurface.pageBackground
    buildTopChrome()
    buildSummaryBar()
    buildContent()
    setupSearchField()
    setupHistoryCallbacks()
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
    stateView.onButtonPress = { [weak self] id in self?.handleStateButton(id) }
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    // 缺页自愈：页记录/度量被别的屏的整页 LRU 挤掉时用同一页键重推。
    list.onPageDataMissing = { [weak self] in self?.driver.republishCurrentPage() }
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaSearchViewController, _: UITraitCollection) in
      controller.handleContentSizeChange()
    }
    lastPreferenceSignature = preferenceSignature()
    searchOwner = TiebaSession.activeUid
    NotificationCenter.default.addObserver(
      self, selector: #selector(searchSessionChanged(_:)), name: TiebaSession.didChangeNotification, object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleAppDidEnterBackground),
      name: UIApplication.didEnterBackgroundNotification,
      object: nil
    )
    preferenceObservation = TiebaPreferenceChange.observe(keys: [
      "hideMedia", "imageLoadType", "showIpLocation", "imageGridLayout", "showBothUsername", "timestampStyle",
      TiebaListAppearance.key,
      TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey, TiebaTypography.followsBodyKey,
    ]) { [weak self] in
      self?.applyPreferenceChangesIfNeeded()
    }
    refreshHistory()
    // 带初始关键词：首帧就进入搜索态（骨架/结果），不能先把历史区露出一帧再提交。
    if !initialKeyword.isEmpty {
      let keyword = initialKeyword
      initialKeyword = ""
      commit(keyword)
    }
    updateChrome()
  }

  private func setupSearchField() {
    parent?.definesPresentationContext = true
    searchController.obscuresBackgroundDuringPresentation = false
    searchController.hidesNavigationBarDuringPresentation = false
    searchController.delegate = self
    searchController.searchBar.delegate = self
    searchController.searchBar.placeholder = "全站搜索帖子、贴吧或用户"
    TiebaSearchFieldStyle.configureSystemSearchField(
      searchField,
      placeholder: "全站搜索帖子、贴吧或用户",
      accessibilityLabel: "搜索帖子、贴吧和用户",
      accessibilityHint: "输入关键词后搜索，可切换帖子、贴吧、用户分类",
      tint: TiebaChromeTheme.current.tint
    )
  }

  private func setupHistoryCallbacks() {
    historyView.backgroundColor = TiebaForumSurface.pageBackground
    historyView.onSelect = { [weak self] text in self?.commit(text) }
    historyView.onDirectSearch = { [weak self] text in self?.commit(text) }
    historyView.onDelete = { [weak self] text in self?.deleteHistory(text) }
    historyView.onClear = { [weak self] in self?.clearHistory() }
    historyView.onToggleExpand = { [weak self] in
      guard let self else { return }
      self.historyViewExpanded.toggle()
      // 只切展开态，不必重读历史（避免取消在途 append/remove 的内存落地）。
      self.refreshSuggestionDisplay()
    }
  }

  private func handleContentSizeChange() {
    guard isViewLoaded else { return }
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    lastPreferenceSignature = preferenceSignature()
    applyTopChromeTypography()
    updateSummaryBar(animated: false)
    guard hasSearched, currentState == nil, !list.isHidden else { return }
    publish(fresh: true)
  }

  isolated deinit {
    NotificationCenter.default.removeObserver(self)
    searchTask?.cancel()
    prefetchTask?.cancel()
    suggestTask?.cancel()
    uidMatchTask?.cancel()
    historyTask?.cancel()
    for task in likeTasks.values { task.cancel() }
  }

  @objc private func searchSessionChanged(_ notification: Notification) {
    guard searchOwner != TiebaSession.activeUid else { return }
    searchOwner = TiebaSession.activeUid
    for task in likeTasks.values { task.cancel() }
    likeTasks.removeAll()
    likeMirror.removeAll()
    // 保留各 ID 的代际，旧任务的 defer 不能移除新账号的任务。
    clearSearchQuery()
  }

  @objc private func handleAppDidEnterBackground() {
    // 后台取消投机联想/下一页预取；用户已提交的搜索任务保持不动。
    suggestTask?.cancel()
    suggestTask = nil
    prefetchTask?.cancel()
    prefetchTask = nil
    prefetchingPage = 0
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if pendingWidth > 0 {
      pendingWidth = 0
      let width = TiebaLayout.quantize(list.bounds.width - list.horizontalInset * 2)
      if width > 0 { driver.updateWidth(width) }
    }
    updateSummaryBar(animated: false)
    // 搜索入口（无初始关键词）：首次出现即聚焦搜索框，键盘弹出、下方直接展示搜索历史。
    if !hasSearched, !didAutoFocusSearchBar {
      didAutoFocusSearchBar = true
      DispatchQueue.main.async { [weak self] in
        guard let self, self.view.window != nil, !self.hasSearched else { return }
        self.searchController.isActive = true
      }
    }
  }

  override func viewWillTransition(
    to size: CGSize,
    with coordinator: UIViewControllerTransitionCoordinator
  ) {
    super.viewWillTransition(to: size, with: coordinator)
    coordinator.animate { _ in } completion: { [weak self] _ in
      guard let self, self.isViewLoaded else { return }
      self.view.layoutIfNeeded()
      let width = TiebaLayout.quantize(
        self.list.bounds.width - self.list.horizontalInset * 2)
      self.pendingWidth = 0
      if width > 0 { self.driver.updateWidth(width) }
      self.updateSummaryBar(animated: false)
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    applyPreferenceChangesIfNeeded()
    // 离屏会取消未落地的历史任务（如搜索后立刻进帖）：回来重读库里的最新历史。
    if historyTask == nil { refreshHistory() }
    updateSummaryBar(animated: false)
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    // 离屏/返回：停止旧关键词搜索、预取、联想与历史读，避免后台白耗流量。
    cancelActiveSearch()
    suggestTask?.cancel()
    suggestTask = nil
    cancelUIDMatch()
    historyTask?.cancel()
    historyTask = nil
    // 进帖、打开查看器时保留已接受的写入，回包仍按账号和帖子校验。
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let bar = searchController.searchBar
    let margin = max(24, floor((bar.bounds.width - 560) / 2))
    if bar.directionalLayoutMargins.leading != margin || bar.directionalLayoutMargins.trailing != margin {
      var margins = bar.directionalLayoutMargins
      margins.leading = margin
      margins.trailing = margin
      bar.directionalLayoutMargins = margins
    }
    // 行宽契约 = 列表宽 − 2×horizontalInset（内缩含居中留白），量化走全仓唯一实现。
    let width = TiebaLayout.quantize(list.bounds.width - list.horizontalInset * 2)
    if transitionCoordinator == nil {
      driver.updateWidth(width)
    } else {
      pendingWidth = width
    }
    let bottom = view.safeAreaInsets.bottom + TiebaDesignSystem.Space.l
    if abs(list.contentInsetBottom - bottom) > 0.5 {
      list.contentInsetBottom = bottom
    }
    let indicatorInsets = UIEdgeInsets(
      top: list.contentInsetTop, left: 0, bottom: bottom, right: 0
    )
    if list.collectionView.verticalScrollIndicatorInsets != indicatorInsets {
      list.collectionView.verticalScrollIndicatorInsets = indicatorInsets
    }
  }

  // MARK: - 下一页预取

  struct PrefetchedPage {
    let keyword: String
    let order: Int
    let page: Int
    let hits: [TiebaSearchAPI.ThreadHit]
    let hasMore: Bool
  }

  var prefetched: PrefetchedPage?
  var prefetchingPage = 0
}
