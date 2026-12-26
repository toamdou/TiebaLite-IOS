// 搜索页（旧实现）：原生 UISearchController（搜索栏进
// navigationItem.searchController，不再用 36pt titleView 自绘框）+「贴/吧/人」放
// searchBar.scopeButtonTitles + 排序收进导航栏右上角原生 UIMenu。
// 2026-12 批（style.txt「搜索页」病灶）：旧实现把 TiebaSearchFieldBox 强塞
// titleView、分段与排序条另占一整行（首屏 186pt、右侧 80% 空白、缺主题刷新）；
// 现在搜索栏/分段/排序全部由系统导航栏承担，释放 76pt 死带，首屏 ~110pt。
// 结果列表：贴 = 信息流行，吧/人 = 通用行；历史/建议 + 空态沿用既有视图。
import UIKit

final class TiebaSearchViewController: UIViewController, TiebaNativeScreen {
  enum Tab: Int, CaseIterable {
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
  let searchController = UISearchController(searchResultsController: nil)
  var searchBar: UISearchBar { searchController.searchBar }
  /// 排序按钮（导航栏右上角，原生 UIMenu；仅贴 tab 且已出结果时显示）。
  lazy var sortItem = UIBarButtonItem(
    image: UIImage(systemName: "arrow.up.arrow.down"),
    style: .plain,
    target: nil,
    action: nil
  )
  /// 本屏所在宿主（导航壳）：搜索栏与排序按钮都落在它的 navigationItem 上。
  weak var host: TiebaRouteHostViewController?
  let historyView = TiebaSearchHistoryView()
  let list = TiebaKindListContentView()
  let stateView = TiebaStateContentView()
  /// 行页发布驱动：页键换代 / 宽度闸门 / 发布序号守卫 / 缺页自愈都归它。
  /// 本页行源就是字典（makeRows），直接吃驱动的默认载荷，不必再手写一份发布流程。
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
  var likeGeneration: [String: Int] = [:]
  var likeTasks: [String: Task<Void, Never>] = [:]
  var keyword = ""
  /// 深链/路由带进来的初始关键词：viewDidLoad 装配完即消费一次（首帧直接是加载/结果态）。
  private var initialKeyword: String
  /// 搜索入口首次出现时自动聚焦搜索框（键盘弹出、下方展示历史），返回本页不重复聚焦。
  private var didAutoFocusSearchBar = false
  var inlineLoadingIndicator = UIActivityIndicatorView(style: .medium)
  /// 顶部轻量加载条是否正在展示（展示时给列表多留一条 28pt 呼吸带，避免转圈压住首行）。
  var inlineLoadingVisible = false
  /// iOS 26+ 系统搜索栏的「贴/吧/人」分段条悬浮在安全区之外（容器高 0），
  /// 会盖住内容区首行。这里量出它的实际底部超出安全区的高度，给列表/历史加
  /// 顶部内白（内容可继续从玻璃下方滚过，但静止时首行完整露出）。
  private var scopeBarOverlap: CGFloat = 0
  /// 悬浮分段下方的一条页面底色遮罩：内容滚动到分段带时被整齐裁掉，
  /// 而不是从玻璃分段周围直接透出（r17 滚动验收：搜索图直接穿过分段胶囊）。
  let scopeBackdrop = UIView()
  private var scopeBackdropHeight: NSLayoutConstraint?
  private var inlineTopConstraint: NSLayoutConstraint?
  private var stateTopConstraint: NSLayoutConstraint?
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
  /// 当前关键词已出结果的 tab（与旧实现的已搜集合同义）：
  /// 切回已搜 tab 直接显示自己的桶，未搜 tab 才发请求并进加载态。
  var searchedTabs: Set<Tab> = []
  var order = 5
  var page = 1
  /// 贴 tab 还有下一页吗。**只由贴桶写**：吧/人两桶不分页，而它跨 tab 共享（走查 D10-2）。
  var hasMore = false
  var isLoading = false
  /// 翻页数据到位后等列表真正 land 再收 footer（避免 spinner 先消失、行后到）。
  var loadMoreAwaitingLand = false
  var requestSeq = 0
  /// 转场期间拿到的行宽（转场结束才交给驱动，见 viewDidLayoutSubviews / viewDidAppear）。
  private var pendingWidth: CGFloat = 0
  var suggestions: [String] = []
  /// 服务端联想词（SearchSug），随输入防抖刷新；本地历史前缀匹配在它后面补位。
  var remoteSuggestions: [String] = []
  var suggestTask: Task<Void, Never>?
  // MARK: F-F 贴吧号精准搜人（只做输入侧；资料卡由 f4 的用户资料卡负责）
  /// 纯数字关键词（≤20 位）并行查回的 uid 用户；命中行排在「人」tab 普通结果前。
  var uidMatch: TiebaUserCardAPI.UidUser?
  /// 命中对应的关键词：关键词一变立即作废（迟到的响应不会串台）。
  var uidMatchKeyword = ""
  var uidMatchTask: Task<Void, Never>?

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    list.palette = TiebaChromePalette.listPalette()
    setupSearchBar()
    setupSortButton()
    historyView.onSelect = { [weak self] text in self?.commit(text) }
    historyView.onDelete = { [weak self] text in self?.deleteHistory(text) }
    historyView.onClear = { [weak self] in self?.clearHistory() }
    historyView.onToggleExpand = { [weak self] in
      guard let self else { return }
      historyViewExpanded.toggle()
      // 只切展开态，不必重读历史（避免取消在途 append/remove 的内存落地）。
      refreshSuggestionDisplay()
    }
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
    stateView.onButtonPress = { [weak self] _ in self?.runSearch(reset: true) }
    // 搜索骨架：贴 tab = thread、吧/人 tab = row（旧实现同款：6 行）
    stateView.skeletonVariant = .thread
    stateView.skeletonCount = 6
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    // 缺页自愈：页记录/度量被别的屏的整页 LRU 挤掉时用同一页键重推（结果仍在
    // threadHits/forumHits/… 里）。不重推的后果是行取不到内容 → 列表静默留白。
    list.onPageDataMissing = { [weak self] in self?.driver.republishCurrentPage() }
    for subview in [historyView, list, stateView] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    // 内容区顶边 = 安全区顶（原生搜索栏已占导航栏，不再有分段/排序两行 76pt 死带）。
    let stateTop = stateView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
    stateTopConstraint = stateTop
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
      stateTop,
      stateView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    scopeBackdrop.backgroundColor = TiebaListAppearance.pageBackground
    scopeBackdrop.isUserInteractionEnabled = false
    scopeBackdrop.isHidden = true
    scopeBackdrop.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scopeBackdrop)
    let backdropHeight = scopeBackdrop.heightAnchor.constraint(equalToConstant: 0)
    scopeBackdropHeight = backdropHeight
    NSLayoutConstraint.activate([
      scopeBackdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scopeBackdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scopeBackdrop.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      backdropHeight,
    ])
    list.isHidden = true
    stateView.isHidden = true
    inlineLoadingIndicator.hidesWhenStopped = true
    inlineLoadingIndicator.isUserInteractionEnabled = false
    inlineLoadingIndicator.color = TiebaChromeTheme.current.tint
    inlineLoadingIndicator.translatesAutoresizingMaskIntoConstraints = false
    inlineLoadingIndicator.isHidden = true
    view.addSubview(inlineLoadingIndicator)
    let inlineTop = inlineLoadingIndicator.topAnchor.constraint(
      equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4)
    inlineTopConstraint = inlineTop
    NSLayoutConstraint.activate([
      inlineLoadingIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      inlineTop,
    ])
    // Dynamic Type：分段栏几何/结果行高都要按新字号档重算。
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaSearchViewController, _: UITraitCollection) in
      controller.handleContentSizeChange()
    }
    lastPreferenceSignature = preferenceSignature()
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleAppDidEnterBackground),
      name: UIApplication.didEnterBackgroundNotification,
      object: nil
    )
    preferenceObservation = TiebaPreferenceChange.observe(keys: [
      "hideMedia", "showIpLocation", "imageGridLayout", "showBothUsername", "timestampStyle",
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

  private func handleContentSizeChange() {
    guard isViewLoaded else { return }
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    lastPreferenceSignature = preferenceSignature()
    applyScopeBarTypography()
    scheduleScopeBarOverlapUpdate()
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
    // 出现动画落定后才做行测量/设页：转场期间 publish 会在推入动画里做整页测量 +
    // 快照 apply，直接表现成搜索栏弹出时掉帧（真机反馈）。
    // 转场期间记账的宽度在这里补交给驱动（驱动内部判"宽度真变了才重推"，也会把
    // 宽度未就位时暂存的那次发布连同 reveal 钩子一起补发）。
    if pendingWidth > 0 {
      pendingWidth = 0
      let width = TiebaLayout.quantize(list.bounds.width - list.horizontalInset * 2)
      if width > 0 { driver.updateWidth(width) }
    }
    // 排序按钮只在贴 tab 出结果后出现：数据/主题变化后向宿主同步一次顶栏。
    syncBarItems()
    scheduleScopeBarOverlapUpdate()
    // 搜索入口（无初始关键词）：首次出现即聚焦搜索框，键盘弹出、下方直接展示搜索历史。
    if !hasSearched, !didAutoFocusSearchBar {
      didAutoFocusSearchBar = true
      DispatchQueue.main.async { [weak self] in
        guard let self, self.view.window != nil, !self.hasSearched else { return }
        self.searchBar.becomeFirstResponder()
      }
    }
  }

  override func viewWillTransition(
    to size: CGSize,
    with coordinator: UIViewControllerTransitionCoordinator
  ) {
    super.viewWillTransition(to: size, with: coordinator)
    // 旋转 / 分屏尺寸变化期间 viewDidLayoutSubviews 把行宽记进 pendingWidth（避免把整页
    // 测量压进转场）；转场结束必须补交，否则结果行会停在旧宽度（行高按旧宽度测量，
    // 新宽度下被闸门拒绝），分段遮罩重叠量也要按新栏位重测。
    coordinator.animate { _ in } completion: { [weak self] _ in
      guard let self, self.isViewLoaded else { return }
      self.view.layoutIfNeeded()
      let width = TiebaLayout.quantize(
        self.list.bounds.width - self.list.horizontalInset * 2)
      self.pendingWidth = 0
      if width > 0 { self.driver.updateWidth(width) }
      self.scheduleScopeBarOverlapUpdate()
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    installSearchBar()
    applyPreferenceChangesIfNeeded()
    // 离屏会取消未落地的历史任务（如搜索后立刻进帖）：回来重读库里的最新历史。
    if historyTask == nil { refreshHistory() }
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    // 搜索栏必须留到 pop 动画结束：在 viewWillDisappear 里摘掉会让导航栏
    // 在退出转场的第一帧就少一行（用户反馈「退出搜索页顶部栏闪一下」）。
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    uninstallSearchBar()
    // 离屏/返回：停止旧关键词搜索、预取、联想与历史读，避免后台白耗流量。
    cancelActiveSearch()
    suggestTask?.cancel()
    suggestTask = nil
    cancelUIDMatch()
    historyTask?.cancel()
    historyTask = nil
    for task in likeTasks.values { task.cancel() }
    likeTasks.removeAll()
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
    let bottom = view.safeAreaInsets.bottom + 16
    list.contentInsetBottom = bottom
    let indicatorInsets = UIEdgeInsets(
      top: list.contentInsetTop, left: 0, bottom: bottom, right: 0
    )
    if list.collectionView.verticalScrollIndicatorInsets != indicatorInsets {
      list.collectionView.verticalScrollIndicatorInsets = indicatorInsets
    }
    updateScopeBarOverlapIfNeeded()
  }

  /// 量系统 scope 分段的实际位置：只有真正悬浮到安全区下方（超出 safeArea.top）
  /// 才计入内白；普通系统版本 scope 在导航栏内时量得 0，不影响既有布局。
  private func measuredScopeBarOverlap() -> CGFloat {
    guard let window = view.window else { return 0 }
    let safeTop = view.safeAreaInsets.top
    let contentBottom = view.bounds.maxY
    let navBar = navigationController?.navigationBar
    func overlap(of segmented: UISegmentedControl) -> CGFloat? {
      guard !segmented.isHidden, segmented.alpha > 0.01, segmented.window != nil,
        !segmented.isDescendant(of: view)
      else { return nil }
      let frame = segmented.convert(segmented.bounds, to: view)
      guard frame.width > 1, frame.height > 1, frame.minY >= safeTop - 1,
        frame.minY < contentBottom, frame.maxX > view.bounds.minX,
        frame.minX < view.bounds.maxX
      else { return nil }
      return frame.maxY - safeTop
    }
    func walk(_ candidate: UIView, visit: (UISegmentedControl) -> Void) {
      // 隐藏分支整棵跳过：底层 tab / 已弹出页的同款分段不能算进来。
      guard !candidate.isHidden, candidate.alpha > 0.01 else { return }
      if let segmented = candidate as? UISegmentedControl, segmented.window != nil {
        visit(segmented)
      }
      for sub in candidate.subviews { walk(sub, visit: visit) }
    }
    // 正常路径先只扫搜索栏 / 导航栏子树，找到归属搜索的 scope 分段即返回，
    // 避免每次布局把整棵窗口视图树（底层 tab、弹出页）都遍历一遍。
    var preferredOverlap: CGFloat = 0
    func collectPreferred(_ root: UIView) {
      walk(root) { segmented in
        if let overlap = overlap(of: segmented), overlap > preferredOverlap {
          preferredOverlap = overlap
        }
      }
    }
    if let navBar, searchBar.isDescendant(of: navBar) {
      collectPreferred(navBar)
    } else {
      collectPreferred(searchBar)
      if let navBar { collectPreferred(navBar) }
    }
    if preferredOverlap > 0 {
      return min(max(preferredOverlap, 0), 120)
    }
    var fallbackOverlap: CGFloat = 0
    walk(window) { segmented in
      let ownedBySearch = segmented.isDescendant(of: searchBar)
        || (navBar.map { segmented.isDescendant(of: $0) } ?? false)
      guard !ownedBySearch, let overlap = overlap(of: segmented) else { return }
      fallbackOverlap = max(fallbackOverlap, overlap)
    }
    return min(max(fallbackOverlap, 0), 120)
  }

  func syncListTopInset() {
    let base = scopeBarOverlap > 0 ? scopeBarOverlap + 8 : 0
    let top = base + (inlineLoadingVisible ? 28 : 0)
    list.contentInsetTop = top
    var indicatorInsets = list.collectionView.verticalScrollIndicatorInsets
    guard abs(indicatorInsets.top - top) > 0.5 else { return }
    indicatorInsets.top = top
    list.collectionView.verticalScrollIndicatorInsets = indicatorInsets
  }

  private func updateScopeBarOverlapIfNeeded() {
    let overlap = measuredScopeBarOverlap()
    guard abs(overlap - scopeBarOverlap) > 0.5 else { return }
    scopeBarOverlap = overlap
    scopeBackdropHeight?.constant = overlap
    scopeBackdrop.isHidden = overlap <= 0.5
    syncListTopInset()
    historyView.contentInsetTop = overlap > 0 ? overlap + 4 : 0
    inlineTopConstraint?.constant = overlap > 0 ? overlap + 2 : 4
    stateTopConstraint?.constant = overlap
  }

  /// 系统 scope 分段在聚焦/取消时会做出现/消失动画，内容视图本身不触发布局：
  /// 立刻量一次并在动画落定后再补量一次，避免悬浮分段长期盖住首行或残留内白。
  func scheduleScopeBarOverlapUpdate() {
    updateScopeBarOverlapIfNeeded()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
      guard let self, self.view.window != nil else { return }
      self.updateScopeBarOverlapIfNeeded()
    }
  }

  var historyViewExpanded = false

  /// 结果区当前在显示什么（nil = 列表）：退出编辑态时按它还原（见 updateChrome）。
  var currentState: TiebaState?
  /// 上一次已播报的状态文案：退出编辑态还原同一状态时不重复打断读屏。
  var lastStateAnnouncement = ""

  var isUserRefresh = false

  // MARK: - 下一页预取（issue #16 第 4 点：提升搜索进帖/翻页速度）

  /// 已预取但尚未发布的下一页。只缓存一页：预取是为了"滚到底不等待"，
  /// 不是为了把整个结果集读进内存（内存/流量换不来体验）。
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
