// 「消息」tab 根屏：顶部原生标题「消息」+ 系统分段（回复/提到/收到的赞）
// + 三页常驻列表（各自保留滚动位置，横滑跟手切换）+ 聚焦刷新未读计数。
// 未登录/鉴权中走状态视图；深链 tiebalite://notifications/N 选段。
import UIKit

final class TiebaNotificationsViewController: UIViewController, TiebaTabReselectable,
  TiebaTabRouteParamReceiving, TiebaNativeScreen
{
  /// 系统分段与横滑分页共用同一索引。
  lazy var tabBar: TiebaMessageTabBar = makeTabBar()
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
  /// 最近一次未读计数（TiebaNotificationCounts，reply/at/agree）：驱动页内分段栏徽章。
  var latestCounts = TiebaNotificationCounts()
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
  /// 移植自上游 MinimizedContainer.swift:603-657。
  var structureTransitionInFlight = false
  /// 挂起槽位只有一个：后到的意图覆盖先到的，中间那些就是被丢弃的「陈旧意图」。
  var pendingShowIndex: Int?
  /// 分段标题：F-G 第三段由「赞我的」换成「收到的赞」（TiebaAgreesViewController）。
  static let segmentTitles = ["回复我的", "提到我的", "收到的赞"]

  // TiebaNativeScreen：顶部显示原生标题「消息」，页内分段栏位于导航栏下方。
  var screenTitle: String? { "消息" }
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
    guard !TiebaMessageCaches.currentUID().isEmpty else { return nil }
    return [privateMessageBarItem]
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaMessageSurface.pageBackground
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
    // 页内分段在安全区顶部；容器从分段栏下缘开始铺到底（三页内容各自留底部安全区）。
    for subview in [container, stateView, tabBar] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    let safe = view.safeAreaLayoutGuide
    let tabFill = tabBar.widthAnchor.constraint(
      equalTo: safe.widthAnchor, constant: -TiebaLayout.pageMargin * 2)
    tabFill.priority = UILayoutPriority(999)
    let tabCap = tabBar.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth)
    NSLayoutConstraint.activate([
      tabBar.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
      tabBar.topAnchor.constraint(equalTo: safe.topAnchor),
      tabBar.leadingAnchor.constraint(
        greaterThanOrEqualTo: safe.leadingAnchor, constant: TiebaLayout.pageMargin),
      tabBar.trailingAnchor.constraint(
        lessThanOrEqualTo: safe.trailingAnchor, constant: -TiebaLayout.pageMargin),
      tabFill,
      tabCap,
      container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      container.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      container.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
      container.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.topAnchor.constraint(equalTo: safe.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
    ])
    TiebaMessageSurface.pinStateColumn(stateView, in: view)
    tabBar.updateCounts(latestCounts)
    installPager()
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
        guard let self else { return }
        TiebaUserAPI.refreshLoginSnapshot()
        self.applyLoginState()
        guard self.isOnScreen, TiebaUserAPI.isLoggedIn else { return }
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

  // 换号时连同系统分页器的预加载页和未结束的横滑一起丢弃。
  func installPager() {
    if pager.parent === self {
      pager.delegate = nil
      pager.dataSource = nil
      pager.willMove(toParent: nil)
      pager.view.removeFromSuperview()
      pager.removeFromParent()
      cachedPagerScrollView = nil
      pager = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
    }
    pager.dataSource = self
    pager.delegate = self
    addChild(pager)
    pager.view.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(pager.view)
    NSLayoutConstraint.activate([
      pager.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      pager.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      pager.view.topAnchor.constraint(equalTo: container.topAnchor),
      pager.view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
    pager.didMove(toParent: self)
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
    guard let current else { return }
    guard current.resolvedTrackedScrollView() != nil else { return }
    // 连续布局趟（转场/字号切换）只保留一次主队列关联，下一轮统一取最新 current。
    guard !scrollAssignmentScheduled else { return }
    scrollAssignmentScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.scrollAssignmentScheduled = false
      guard let scroll = self.current?.resolvedTrackedScrollView() else { return }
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

  /// 主题切换：根背景走页面中性底 + 分段栏动态色重取 + 子页重刷。
  func screenThemeDidChange() {
    view.backgroundColor = TiebaMessageSurface.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    stateView.isDark = TiebaChromeTheme.current.dark
    tabBar.applyTheme()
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
    guard pageViewController === pager else { return }
    structureTransitionInFlight = true
  }

  /// 横滑结束后同步当前页与系统分段，再处理挂起的切页请求。
  func pageViewController(
    _ pageViewController: UIPageViewController,
    didFinishAnimating finished: Bool,
    previousViewControllers: [UIViewController],
    transitionCompleted completed: Bool
  ) {
    guard previousViewControllers.contains(where: { old in pages.contains { $0 === old } }) else { return }
    if completed,
      let page = pageViewController.viewControllers?.first as? TiebaMessagePage,
      let index = pages.firstIndex(where: { ($0 as AnyObject) === (page as AnyObject) }) {
      activeIndex = index
      current = page
      TiebaSceneHaptics.fire("segment")
      page.loadIfNeeded()
      page.handleBecameVisible()
    }
    // 手势取消时仍选中原页。
    selectSegment(activeIndex, animated: true)
    finishStructureTransition()
  }
}
