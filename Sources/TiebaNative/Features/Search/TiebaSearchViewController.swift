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
  var expandedIds: Set<String> = []
  var likeMirror: [String: Bool] = [:]
  var keyword = ""
  /// 深链带进来的初始关键词（只消费一次，见 viewDidAppear）。
  private var initialKeyword: String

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
    // 搜索栏必须留到 pop 动画结束：在 viewWillDisappear 里摘掉会让导航栏
    // 在退出转场的第一帧就少一行（用户反馈「退出搜索页顶部栏闪一下」）。
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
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

  var historyViewExpanded = false

  /// 结果区当前在显示什么（nil = 列表）：退出编辑态时按它还原（见 updateChrome）。
  var currentState: TiebaState?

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
