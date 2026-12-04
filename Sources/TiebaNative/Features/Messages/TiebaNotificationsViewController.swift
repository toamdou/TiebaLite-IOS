// 「消息」tab 根屏（原 src/app/(tabs)/notifications.tsx）：顶部分段（回复/提到/赞）
// + 三页常驻列表（各自保留滚动位置，横滑跟手切换）+ 聚焦刷新未读计数。
// 未登录/鉴权中走状态视图；深链 tiebalite://notifications/N 选段。
import UIKit

final class TiebaNotificationsViewController: UIViewController, TiebaTabReselectable,
  TiebaTabRouteParamReceiving, TiebaNativeScreen
{
  /// 顶栏分段：iOS 26+ 直接用系统 UISegmentedControl（Liquid Glass 原生材质）；
  /// 更早系统回退 C 队的 TiebaTabSelector（白片指示器 + 横滑连续进度）。
  /// 两个版本调用面收敛到 selectSegment / applyPagerFraction 两个助手，调用点不分叉。
  private lazy var segmented: UISegmentedControl = makeSegmentControl()
  private let container = UIView()
  private let stateView = TiebaStateContentView()
  /// F-G：三个页实例常驻（UIPageViewController 装卸的是视图，VC 与滚动位置都在）。
  /// 前两页 = 回复/提到（页码分页）；第三页 = 收到的赞（get_agrees 游标分页，
  /// TiebaMessageExtraAPI.agrees）。段数保持 3，深链 index 2 语义不变。
  private lazy var pages: [TiebaMessagePage] = [
    TiebaMessageListViewController(category: .reply),
    TiebaMessageListViewController(category: .at),
    TiebaAgreesViewController(),
  ]
  /// 横滑分页器：系统滚动手势跟手（原手写 UISwipeGestureRecognizer 是翻页式）。
  private lazy var pager = UIPageViewController(
    transitionStyle: .scroll,
    navigationOrientation: .horizontal
  )
  private var current: TiebaMessagePage?
  private var activeIndex = 0
  /// viewDidLoad 之前到达的深链目标段（宿主先切 tab 再投初始分段）。
  private var pendingIndex: Int?
  /// 分段标题：F-G 第三段由「赞我的」换成「收到的赞」（TiebaAgreesViewController）。
  static let segmentTitles = ["回复我的", "提到我的", "收到的赞"]

  // TiebaNativeScreen（C3）：标题「消息」+ 分段移进 navigationItem.titleView。
  // 子 VC 的 navigationItem 会被导航控制器忽略，由宿主 syncNativeScreenChrome 落地。
  var screenTitle: String? { "消息" }
  var screenTitleView: UIView? { segmented }
  /// 右栏：私信入口（F-G 只读查看；缺 WS 传输层时页内给边界态，不提供发送）。
  var screenRightBarItems: [UIBarButtonItem]? {
    guard TiebaUserAPI.isLoggedIn else { return nil }
    return [
      UIBarButtonItem(
        image: UIImage(systemName: "envelope"),
        primaryAction: UIAction { [weak self] _ in
          guard let self else { return }
          TiebaSceneHaptics.fire("press")
          TiebaPrivateMessageViewController.open(from: self)
        }
      )
    ]
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaListAppearance.pageBackground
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
    // 见 screenTitleView），页内不再为它留一行：容器从栏下（安全区顶）铺到屏底。
    // 这样 TiebaMessageListViewController 的 contentInsetTop = 6 仍相对「栏底」成立，
    // 不必去改那个文件里假设容器已在栏下的布局代码。
    for subview in [container, stateView] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    NSLayoutConstraint.activate([
      container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      container.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      container.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      container.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      pager.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      pager.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      pager.view.topAnchor.constraint(equalTo: container.topAnchor),
      pager.view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    pager.didMove(toParent: self)
    // 旁听 pager 的横滑手势（UIPageViewController.gestureRecognizers 是公开 API）：
    // 拖动过程中把连续进度灌回分段，指示器跟手，不再等 didFinishAnimating 才动。
    for gesture in pager.gestureRecognizers {
      (gesture as? UIPanGestureRecognizer)?.addTarget(self, action: #selector(handlePagerPan(_:)))
    }
    pager.setViewControllers([pages[0]] as [UIViewController], direction: .forward, animated: false)
    current = pages[0]
    applyLoginState()
    if let pendingIndex {
      self.pendingIndex = nil
      requestShow(pendingIndex)
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    TiebaUserAPI.refreshLoginSnapshot()
    applyLoginState()
    if TiebaUserAPI.isLoggedIn { requestShow(activeIndex) }
    refreshCounts()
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
    DispatchQueue.main.async { [weak self] in
      guard let self, let scroll = self.current?.resolvedTrackedScrollView() else { return }
      self.setContentScrollView(scroll, for: .top)
      self.setContentScrollView(scroll, for: .bottom)
      scroll.scrollsToTop = true
      // pager 的内部横向滚动视图只在 setViewControllers 换人时变，不逐趟扫。
      if let pagerScroll = self.resolvedPagerScrollView() {
        pagerScroll.scrollsToTop = false
      }
    }
  }

  /// pager 内部横向滚动视图的解析缓存（见 viewDidLayoutSubviews 注释）。
  private weak var cachedPagerScrollView: UIScrollView?
  private func resolvedPagerScrollView() -> UIScrollView? {
    if let cached = cachedPagerScrollView, cached.window != nil { return cached }
    let resolved = pager.view.primaryScrollView()
    cachedPagerScrollView = resolved
    return resolved
  }

  /// 主题切换：根背景 + 空态深浅色跟着主题走（系统分段控件材质由系统自动适配）。
  func screenThemeDidChange() {
    view.backgroundColor = TiebaListAppearance.pageBackground
    stateView.isDark = TiebaChromeTheme.current.dark
    current?.screenThemeDidChange()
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

  // MARK: - 段切换

  /// 结构转场占用位：同时只允许一个「会换页」的转场在跑。
  /// 移植自上游 MinimizedContainer.swift:603-657（canStartMutatingTransition /
  /// requestOrQueueMaximize / drainPendingAction / completeTransition 四处同款）。
  private var structureTransitionInFlight = false
  /// 挂起槽位只有一个：后到的意图覆盖先到的，中间那些就是被丢弃的「陈旧意图」。
  private var pendingShowIndex: Int?

  private func handleSegmentSelect(_ index: Int) {
    guard index >= 0, index < pages.count else { return }
    TiebaSceneHaptics.fire("toggle")
    requestShow(index)
  }

  /// 请求换页：能开就开；开不了只挂起「另一个目标」，正在去同一个目标就直接丢。
  private func requestShow(_ index: Int) {
    guard index >= 0, index < pages.count else { return }
    guard !structureTransitionInFlight else {
      if index != activeIndex { pendingShowIndex = index }
      return
    }
    performShow(index)
  }

  /// 转场落定的**唯一出口**：清占用位 → 排空挂起意图（上游 completeTransition + drain）。
  private func finishStructureTransition() {
    structureTransitionInFlight = false
    guard let pending = pendingShowIndex else { return }
    pendingShowIndex = nil
    requestShow(pending)
  }

  /// 单实例常驻：切换只换视图，子 VC 与其滚动位置/数据都常驻。
  private func performShow(_ index: Int) {
    guard index >= 0, index < pages.count else { return }
    selectSegment(index, animated: true)
    let previous = activeIndex
    activeIndex = index
    guard TiebaUserAPI.isLoggedIn else { return }
    let next = pages[index]
    if !isSamePage(next, current) {
      // 手势还在进行中就被换页请求打断：先把系统滚动手势取消掉（上游 :732-735 的三行）。
      TiebaScrollGestureHandoff.cancelInFlightScroll(resolvedPagerScrollView())
      structureTransitionInFlight = true
      pager.setViewControllers(
        [next] as [UIViewController],
        direction: index >= previous ? .forward : .reverse,
        animated: current != nil
      ) { [weak self] _ in
        self?.finishStructureTransition()
      }
      current = next
    }
    next.loadIfNeeded()
    next.handleBecameVisible()
  }

  /// 手势连续进度 → 指示器（上游 HorizontalTabsComponent.updateTabSwitchFraction，:551-552）：
  /// 手指拖到一半，指示器必须也在半路，而不是松手后才播一段 0.2s。
  @objc private func handlePagerPan(_ gesture: UIPanGestureRecognizer) {
    guard gesture.state == .changed else { return }
    let width = max(view.bounds.width, 1)
    // 手指左移（translation.x < 0）= 去下一页 ⇒ 连续位置 = 当前项 - 位移 / 页宽。
    applyPagerFraction(CGFloat(activeIndex) - gesture.translation(in: view).x / width)
  }

  // MARK: - 分段控件（版本分叉只在这里）

  /// 顶栏分段。iOS 26+ 系统控件原样上桌（不叠自绘白片，材质/圆角/命中/无障碍
  /// 全由系统给）；更早系统退回 TiebaTabSelector，保持原有观感与跟手能力。
  private func makeSegmentControl() -> UISegmentedControl {
    let titles = Self.segmentTitles
    if #available(iOS 26.0, *) {
      let control = UISegmentedControl(items: titles)
      control.selectedSegmentIndex = 0
      // 无障碍：titleView 分段没可见标题兜底，VoiceOver 读「消息分类，回复」。
      control.accessibilityLabel = "消息分类"
      control.addTarget(self, action: #selector(handleSegmentValueChanged), for: .valueChanged)
      return control
    }
    let legacy = TiebaTabSelector(items: titles)
    legacy.accessibilityLabel = "消息分类"
    legacy.select(0, animated: false)
    legacy.onSelect = { [weak self] index in self?.handleSegmentSelect(index) }
    return legacy
  }

  /// 选中某段。原生 UISegmentedControl 没有"动画选段"公开 API（系统惯例就是瞬时
  /// 切换），旧系统自定义控件保留 0.25s 指示器滑动。
  private func selectSegment(_ index: Int, animated: Bool) {
    guard index >= 0, index < pages.count else { return }
    if let legacy = segmented as? TiebaTabSelector {
      legacy.select(index, animated: animated)
    } else {
      segmented.selectedSegmentIndex = index
    }
  }

  /// 横滑连续进度 → 指示器跟手。原生系统控件由 UIPageViewController 自己给横向
  /// 视觉反馈，不再需要外部灌入进度。
  private func applyPagerFraction(_ position: CGFloat) {
    (segmented as? TiebaTabSelector)?.setSwitchPosition(position, isDragging: true)
  }

  @objc private func handleSegmentValueChanged() {
    handleSegmentSelect(segmented.selectedSegmentIndex)
  }

  // MARK: - 登录态与计数

  private func applyLoginState() {
    let loggedIn = TiebaUserAPI.isLoggedIn
    stateView.isHidden = loggedIn
    // 分段已进 titleView：未登录时隐藏它（栏中间留空），登录后自动回来。
    segmented.isHidden = !loggedIn
    container.isHidden = !loggedIn
    guard loggedIn else {
      var buttons: [TiebaStateButton] = []
      stateView.showsSpinner = false
      stateView.imageName = "bell.slash"
      stateView.text = "请先登录"
      stateView.secondaryText = "登录后查看消息通知"
      buttons.append(
        TiebaStateButton(raw: [
          "id": "login",
          "title": "登录百度账号",
          "style": "glassProminent",
          "icon": "person.crop.circle.badge.checkmark",
          "capsule": true,
        ])
      )
      stateView.buttons = buttons
      return
    }
    if current == nil {
      pager.setViewControllers(
        [pages[activeIndex]] as [UIViewController], direction: .forward, animated: false)
      current = pages[activeIndex]
    }
    // 登录态会影响右栏（私信入口）→ 让宿主重新落地一次原生屏幕壳。
    (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
  }

  /// 分页器给回来的是 UIViewController；区分「是不是同一页实例」而不引入强 cast。
  private func isSamePage(_ lhs: UIViewController?, _ rhs: UIViewController?) -> Bool {
    guard let lhs, let rhs else { return false }
    return lhs === rhs
  }

  private func reloadCurrent() {
    current?.refreshFromReselect()
  }

  /// 在途闸门：viewWillAppear 与 tabReselected 都会触发聚焦刷新，两个 counts() 同时在途时
  /// 先发后到的旧响应会把较新的 markSeen 基线**覆盖回去**（消息 API 自己注释过这个后果），
  /// 表现为已读增量又被提醒一次、角标回跳（R15-3）。
  private var countsInFlight = false

  /// 聚焦刷新未读计数（失败不重置基线——原 loadNotificationCounts 语义）。
  private func refreshCounts() {
    guard TiebaUserAPI.isLoggedIn, !countsInFlight else { return }
    countsInFlight = true
    Task { @MainActor in
      defer { countsInFlight = false }
      guard let counts = try? await TiebaMessageAPI.counts() else { return }
      TiebaMessageAPI.markSeen(counts: counts)
    }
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
      TiebaSceneHaptics.fire("toggle")
      page.loadIfNeeded()
      page.handleBecameVisible()
    }
    // completed = false（没拖过半、松手弹回）时连续位置停在半路，这一句负责滑回原位。
    selectSegment(activeIndex, animated: true)
    finishStructureTransition()
  }
}
