// 「消息」tab 根屏（旧实现）：顶部分段（回复/提到/赞）
// + 三页常驻列表（各自保留滚动位置，横滑跟手切换）+ 聚焦刷新未读计数。
// 未登录/鉴权中走状态视图；深链 tiebalite://notifications/N 选段。
import UIKit

final class TiebaNotificationsViewController: UIViewController, TiebaTabReselectable,
  TiebaTabRouteParamReceiving, TiebaNativeScreen
{
  /// 顶栏分段：直接用系统 UISegmentedControl（Liquid Glass 原生材质，iOS 17+ 全版本
  /// 同一实现）。原先 iOS 26 / 旧系统分叉已收敛掉，调用面只剩 selectSegment 一个助手。
  lazy var segmented: UISegmentedControl = makeSegmentControl()
  let container = UIView()
  let stateView = TiebaStateContentView()
  /// F-G：三个页实例常驻（UIPageViewController 装卸的是视图，VC 与滚动位置都在）。
  /// 前两页 = 回复/提到（页码分页）；第三页 = 收到的赞（get_agrees 游标分页，
  /// TiebaMessageExtraAPI.agrees）。段数保持 3，深链 index 2 语义不变。
  static func makeMessagePages() -> [TiebaMessagePage] {
    [
      TiebaMessageListViewController(category: .reply),
      TiebaMessageListViewController(category: .at),
      TiebaAgreesViewController(),
    ]
  }
  lazy var pages: [TiebaMessagePage] = Self.makeMessagePages()
  /// 横滑分页器：系统滚动手势跟手（原手写 UISwipeGestureRecognizer 是翻页式）。
  lazy var pager = UIPageViewController(
    transitionStyle: .scroll,
    navigationOrientation: .horizontal
  )
  var current: TiebaMessagePage?
  var activeIndex = 0
  /// viewDidLoad 之前到达的深链目标段（宿主先切 tab 再投初始分段）。
  var pendingIndex: Int?
  /// 在途闸门：viewWillAppear 与 tabReselected 都会触发聚焦刷新，两个 counts() 同时在途时
  /// 先发后到的旧响应会把较新的 markSeen 基线**覆盖回去**（消息 API 自己注释过这个后果），
  /// 表现为已读增量又被提醒一次、角标回跳（R15-3）。存储属性必须留在类体（extension 不能存）。
  var countsInFlight = false
  /// 计数补拉合并：在途期间再次触发只记一笔，在途收尾后补拉一次。
  var countsPending = false
  var countsTask: Task<Void, Never>?
  /// 计数请求代际：切号/登出重置页面时递增，旧任务收尾不得覆盖新任务状态或写入新账号基线。
  var countsGeneration = 0
  /// 已装载页面数据归属的登录身份（未登录为空串）；UID 变化时重建三页，避免跨账号残留。
  var loadedAccountUID: String?
  /// 当前是否在屏（viewWillAppear → viewDidDisappear）：会话/前台通知只在在屏时刷新，
  /// 避免在别的 tab 登录/切号时误把未读计数写成已读基线。
  private var isOnScreen = false
  /// 登录/切号/冷启动快照装载与回前台刷新订阅（RAII 自动注销）。
  private var sessionObserver: TiebaPreferenceObservation?
  private var foregroundObserver: TiebaPreferenceObservation?
  /// 布局趟已把滚动件关联投递到下一轮主队列：连续布局趟合并为一次，避免重复 setContentScrollView。
  private var scrollAssignmentScheduled = false

  isolated deinit {
    countsTask?.cancel()
  }

  /// 结构转场占用位：同时只允许一个「会换页」的转场在跑。
  /// 移植自上游 MinimizedContainer.swift:603-657（canStartMutatingTransition /
  /// requestOrQueueMaximize / drainPendingAction / completeTransition 四处同款）。
  var structureTransitionInFlight = false
  /// 挂起槽位只有一个：后到的意图覆盖先到的，中间那些就是被丢弃的「陈旧意图」。
  var pendingShowIndex: Int?
  /// 分段标题：F-G 第三段由「赞我的」换成「收到的赞」（TiebaAgreesViewController）。
  static let segmentTitles = ["回复我的", "提到我的", "收到的赞"]

  // TiebaNativeScreen（C3）：标题「消息」+ 分段移进 navigationItem.titleView。
  // 子 VC 的 navigationItem 会被导航控制器忽略，由宿主 syncNativeScreenChrome 落地。
  var screenTitle: String? { "消息" }
  var screenTitleView: UIView? { segmented }
  // iOS 27 大标题：消息是 tab 根屏，进屏展开「消息」大标题、上滑收成小标题；
  // 列表容器已改为全屏出血（见 viewDidLoad），首行跟着大标题一起被系统收走。
  var screenPrefersLargeTitle: Bool { true }
  /// 右栏：私信入口（F-G 只读查看；缺 WS 传输层时页内给边界态，不提供发送）。
  /// 缓存同一实例：宿主按对象身份比较右栏项，每次现造会让 UIKit 每次出现都重建按钮。
  private lazy var privateMessageBarItem: UIBarButtonItem = {
    let item = UIBarButtonItem(
      image: UIImage(systemName: "envelope"),
      primaryAction: UIAction { [weak self] _ in
        guard let self else { return }
        TiebaSceneHaptics.fire("press")
        TiebaPrivateMessageViewController.open(from: self)
      }
    )
    item.accessibilityLabel = "私信"
    return item
  }()
  var screenRightBarItems: [UIBarButtonItem]? {
    guard TiebaUserAPI.isLoggedIn else { return nil }
    return [privateMessageBarItem]
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.isHidden = true
    stateView.onButtonPress = { [weak self] id in
      if id == "login" {
        TiebaNavigator.shared.navigate(.login)
      } else {
        self?.reloadCurrent()
      }
    }
    pager.dataSource = self
    pager.delegate = self
    pager.view.translatesAutoresizingMaskIntoConstraints = false
    addChild(pager)
    container.addSubview(pager.view)
    // C3：根屏恢复系统可见导航栏后，分段移到 navigationItem.titleView（宿主落地，
    // 见 screenTitleView），页内不再为它留一行。
    // iOS 27 大标题：容器改为**全屏出血**（铺到屏幕顶），让列表从大标题下滚过、上滑时
    // 大标题收成小标题；顶部让位口径统一为系统安全区（含大标题展开高度），见
    // TiebaMessageListViewController.applyInsets（contentInsetTop = 安全区 + 6）。
    for subview in [container, stateView] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    NSLayoutConstraint.activate([
      container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      container.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      container.topAnchor.constraint(equalTo: view.topAnchor),
      container.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      pager.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      pager.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      pager.view.topAnchor.constraint(equalTo: container.topAnchor),
      pager.view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
    ])
    pager.didMove(toParent: self)
    pager.setViewControllers([pages[0]] as [UIViewController], direction: .forward, animated: false)
    current = pages[0]
    applyLoginState()
    if let pendingIndex {
      self.pendingIndex = nil
      requestShow(pendingIndex)
    }
    // 冷启动快照异步装载完成 / 登录切号：在屏时立刻重算登录态与未读计数；
    // 回前台：再次校正登录态并刷新未读计数（角标/基线同步）。
    let sessionToken = NotificationCenter.default.addObserver(
      forName: TiebaSession.didChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.isOnScreen else { return }
        self.applyLoginState()
        guard TiebaUserAPI.isLoggedIn else { return }
        self.requestShow(self.activeIndex)
        self.refreshCounts()
      }
    }
    sessionObserver = TiebaPreferenceObservation(observer: sessionToken)
    let foregroundToken = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.isOnScreen else { return }
        TiebaUserAPI.refreshLoginSnapshot()
        self.applyLoginState()
        guard TiebaUserAPI.isLoggedIn else { return }
        // 后台停留超过陈旧窗口后回前台：消息列表/收到的赞也要补拉，不能只刷计数。
        self.requestShow(self.activeIndex)
        self.refreshCounts()
      }
    }
    foregroundObserver = TiebaPreferenceObservation(observer: foregroundToken)
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    isOnScreen = true
    TiebaUserAPI.refreshLoginSnapshot()
    applyLoginState()
    if TiebaUserAPI.isLoggedIn { requestShow(activeIndex) }
    refreshCounts()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    isOnScreen = false
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // UIPageViewController 的内部横向滚动视图与列表同尺寸且是 DFS 先访问者，会
    // 抢走宿主 primaryScrollView 的唯一名额（底栏滚动收纳 / 状态栏点按回顶）。
    // 宿主在其 viewDidLayoutSubviews 里先写一轮，这里异步后写即最终态：把关联与
    // scrollsToTop 名额交还给当前列表。
    //
    // 主滚动视图解析缓存：trackedScrollView / primaryScrollView 都是无早退的全树
    // DFS，此前每次布局趟最多 3 趟（转场/分段切换期逐帧 = 一次转场约百趟，pager
    // 子树横滑时还覆盖最多三个列表）。缓存放 current 实例上：列表换人（分段切换）
    // 时重解析，其余布局趟零遍历。
    guard let current else { return }
    // 先解析一次把结果缓存到 current 上（下一行的 async 块还要用）；这里只关心"有没有"。
    guard current.resolvedTrackedScrollView() != nil else { return }
    // 连续布局趟（转场/字号切换）只保留一次主队列关联，下一轮统一取最新 current。
    guard !scrollAssignmentScheduled else { return }
    scrollAssignmentScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.scrollAssignmentScheduled = false
      guard let scroll = self.current?.resolvedTrackedScrollView() else { return }
      // scrollsToTop 唯一名额由导航壳统一收敛（TiebaNavBarChrome.normalizeScrollsToTop），
      // 这里只把当前列表交给系统跟踪，不再直接改写 scrollsToTop 与壳打架。
      self.setContentScrollView(scroll, for: .top)
      self.setContentScrollView(scroll, for: .bottom)
    }
  }

  /// 宿主主滚动视图 = 当前页列表（分页器内部横向滚动件不应抢走底栏收纳 /
  /// 顶栏边缘 / 状态栏点按回顶的跟踪名额）。
  func screenPrimaryScrollView() -> UIScrollView? {
    guard isViewLoaded, !container.isHidden else { return nil }
    return current?.resolvedTrackedScrollView()
  }

  /// 状态栏点按/双击顶栏回顶：当前页若自带回顶语义则委托，否则滚当前列表回顶。
  @discardableResult
  func screenScrollToTop(animated: Bool) -> Bool {
    let effectiveAnimated = animated && !TiebaReduceMotion.isEnabled
    if let screen = current as? TiebaNativeScreen,
      screen.screenScrollToTop(animated: effectiveAnimated)
    {
      return true
    }
    guard let scroll = current?.resolvedTrackedScrollView() else { return false }
    scroll.setContentOffset(
      CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: effectiveAnimated)
    return true
  }

  /// pager 内部横向滚动视图的解析缓存（见 viewDidLayoutSubviews 注释）。
  private weak var cachedPagerScrollView: UIScrollView?
  func resolvedPagerScrollView() -> UIScrollView? {
    if let cached = cachedPagerScrollView, cached.window != nil { return cached }
    let resolved = pager.view.primaryScrollView()
    cachedPagerScrollView = resolved
    return resolved
  }

  /// 主题切换：根背景 + 空态深浅色跟着主题走（系统分段控件材质由系统自动适配）。
  func screenThemeDidChange() {
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    stateView.isDark = TiebaChromeTheme.current.dark
    for page in pages {
      page.screenThemeDidChange()
    }
  }

  /// 底栏重复点击：当前列表回顶 + 刷新，并刷新未读计数。
  func tabReselected() {
    current?.refreshFromReselect()
    refreshCounts()
  }

  /// 深链 tiebalite://notifications/N —— 选中对应分段（N = 0/1/2）。
  func receiveInitialTab(_ index: Int) {
    guard index >= 0, index < pages.count else { return }
    guard isViewLoaded else {
      pendingIndex = index
      return
    }
    requestShow(index)
  }

}

// MARK: - 分页器

extension TiebaNotificationsViewController: UIPageViewControllerDataSource {
  func pageViewController(
    _ pageViewController: UIPageViewController,
    viewControllerBefore viewController: UIViewController
  ) -> UIViewController? {
    guard let page = viewController as? TiebaMessagePage,
      let index = pages.firstIndex(where: { ($0 as AnyObject) === (page as AnyObject) }), index > 0
    else { return nil }
    return pages[index - 1]
  }

  func pageViewController(
    _ pageViewController: UIPageViewController,
    viewControllerAfter viewController: UIViewController
  ) -> UIViewController? {
    guard let page = viewController as? TiebaMessagePage,
      let index = pages.firstIndex(where: { ($0 as AnyObject) === (page as AnyObject) }),
      index < pages.count - 1
    else { return nil }
    return pages[index + 1]
  }
}

extension TiebaNotificationsViewController: UIPageViewControllerDelegate {
  /// 手势开始 = 一次结构转场占用（期间的换页请求进挂起槽，不跟手势抢）。
  func pageViewController(
    _ pageViewController: UIPageViewController,
    willTransitionTo pendingViewControllers: [UIViewController]
  ) {
    structureTransitionInFlight = true
  }

  /// 手势翻页落地：同步当前页 → 指示器从「手指拖到的连续位置」滑到最终段 → 排空挂起意图。
  func pageViewController(
    _ pageViewController: UIPageViewController,
    didFinishAnimating finished: Bool,
    previousViewControllers: [UIViewController],
    transitionCompleted completed: Bool
  ) {
    if completed,
      let page = pageViewController.viewControllers?.first as? TiebaMessagePage,
      let index = pages.firstIndex(where: { ($0 as AnyObject) === (page as AnyObject) }) {
      activeIndex = index
      current = page
      TiebaSceneHaptics.fire("segment")
      page.loadIfNeeded()
      page.handleBecameVisible()
    }
    // completed = false（没拖过半、松手弹回）时连续位置停在半路，这一句负责滑回原位。
    selectSegment(activeIndex, animated: true)
    finishStructureTransition()
  }
}
