import UIKit

// 原生导航壳：窗口根一条只做容器的 UINavigationController +
// TiebaMainTabBarController（手机 = 底部 tab 栏，iPad = 可折叠侧边栏）+
// 每屏一个宿主 VC。替代旧实现的栈与文件路由。
//
// 结构：
//   window.rootViewController = TiebaRootNavigationController  ← 容器栈，自身不压栈
//     └── [0] TiebaMainTabBarController
//               ├── Tab0 关注 → TiebaRootNavigationController → 宿主(index)
//               ├── Tab1 动态 → 同上 → …(explore)
//               ├── Tab2 消息 → 同上 → …(notifications)
//               └── Tab3 我的 → 同上 → …(profile)
//
// ⚠️ 每个 tab 一条**自己的**导航栈（不再是"全 App 一条根栈、压栈页盖住底栏"）：
// iPad 侧边栏形态下内容区只占侧边栏右侧，压栈页若盖住侧边栏就等于把导航入口
// 一起盖掉。分栈后 push 只换内容区。代价是切 tab 不再共享堆栈——这是 iPad 的
// 常规交互。外层容器栈恒定只有一个 VC，仅为保住 statusBarStyle 链路与顶栏扫描。

// TiebaChromeTheme 已下移到 Core/TiebaChromeTheme.swift（依赖倒置：UI/设置表单
// 等下层都要读主题，不能反向依赖 App 层的导航器）。本文件只留壳。

// MARK: - 根导航栈

/// 根栈。导航栏形态与旧实现的 screenOptions 对齐：
/// 透明栏底（内容从栏下滚过）、无分隔线、返回箭头只画 chevron 不带上一屏标题、
/// 交互式返回手势常开、滚动边缘效果交给 TiebaNavBarChrome 统一管理。
public final class TiebaRootNavigationController: UINavigationController {
  public override func viewDidLoad() {
    super.viewDidLoad()
    // 只要箭头，不要"返回"文字（否则会显示上一屏标题，如 "首页"）。
    navigationBar.backIndicatorImage = UIImage(
      systemName: "chevron.backward",
      withConfiguration: UIImage.SymbolConfiguration(weight: .semibold)
    )
    navigationBar.backIndicatorTransitionMaskImage = navigationBar.backIndicatorImage
    // 导航栏按钮色跟随应用主题（默认 navTint = label；工具栏主色调档位由
    // TiebaNavigator.applyTheme 继续写入同一 token）。不写任何 UINavigationBarAppearance：
    // 系统栏材质/滚动边缘效果交还 UIKit，避免退出自动渲染管线。
    navigationBar.tintColor = TiebaChromeTheme.current.navTint
    view.backgroundColor = TiebaChromeTheme.current.background
    // 保留系统导航栏的大标题能力开关（各屏统一 .never，见 syncNativeScreenChrome）；
    // 不写 UINavigationBarAppearance，材质/折叠动画交给系统 Liquid Glass。
    navigationBar.prefersLargeTitles = true
    interactivePopGestureRecognizer?.isEnabled = true
    interactivePopGestureRecognizer?.delegate = self
    // 深色模式下栏底是深色液态玻璃，状态栏字色由各屏 preferredStatusBarStyle
    // 决定（Info.plist 是 UIViewControllerBasedStatusBarAppearance=true）。
    setNeedsStatusBarAppearanceUpdate()
  }

  /// 栈内任意一屏的 preferredStatusBarStyle 决定状态栏，而不是栈自己的。
  public override var childForStatusBarStyle: UIViewController? { topViewController }
}

extension TiebaRootNavigationController: UIGestureRecognizerDelegate {
  public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    guard viewControllers.count > 1 else { return false }
    // 转场（push/pop/系统返回）进行中不接新的交互式返回，避免栈状态错乱。
    guard transitionCoordinator == nil else { return false }
    // [移植 P0] 命中点落在横向手势容器（段页/图集/横滑带）上时让位给横滑。
    // 移植自上游 Display/Source/InteractiveTransitionGestureRecognizer.swift:10-39
    // 的 hasHorizontalGestures 命中链探测，见 TiebaInteractivePopGuard.swift。
    // 注意：这里只加准入判断，**不替换系统手势**（替换会丢 iOS 26 转场联动）。
    guard let host = gestureRecognizer.view else { return true }
    let point = gestureRecognizer.location(in: host)
    return !TiebaInteractivePopGuard.shouldBlockInteractivePop(at: point, in: host)
  }
}

// MARK: - 底栏

/// 底栏容器。四个 tab 的图标/标签/顺序与底栏 tab 声明一致；
/// 配色跟随应用内主题（不是系统外观），否则"应用强制深色 + 系统浅色"
/// 会出现亮色标签配深色内容页的脱节——机制是窗口级 override（见
/// TiebaChrome.setChromeDarkMode），本控制器不再自己写。
public final class TiebaMainTabBarController: UITabBarController {
  /// 已选中 tab 被再次点击时回调（原生直接受理 tabReselected）。
  /// 标 @MainActor：回调体要访问宿主/页面的 @MainActor 状态（TiebaNavigator.install 里那段），
  /// 声明成主 actor 闭包后调用方无需 MainActor.assumeIsolated。
  var onReselect: (@MainActor (Int) -> Void)?

  /// 即将切到另一个 tab 时回调（选中的新路由索引）。iPad 每个 tab 一条独立栈，
  /// 切 tab 不触发 navigationController(_:willShow:)，侧边栏/底栏/导航栏要由
  /// 导航器按目标栈现顶重算；tab 根屏之间的切换它保持幂等。
  var onSelect: (@MainActor (Int) -> Void)?

  /// 侧边栏/底栏形态切换后回调（true = 进入 iPad regular 的侧边栏形态）。
  /// 分屏 / Slide Over 改宽度不触发导航代理，导航器要据此按当前 tab 栈顶重算 chrome。
  var onSidebarModeChange: (@MainActor (Bool) -> Void)?

  private var theme: TiebaChromeTheme = .default

  /// 底栏选中的去重（viewController 版与 UITab 版回调可能各来一发，同一 index 50ms 内只处理一次）。见 Q7-6。
  private var lastTabSelectionIndex = -1
  private var lastTabSelectionAt: TimeInterval = 0

  public override func viewDidLoad() {
    super.viewDidLoad()
    delegate = self
    applyTheme(theme)
    // 分屏 / Slide Over 改宽度不会走 viewWillTransition，尺寸类别要单独观察。
    registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: Self, _: UITraitCollection) in
      self.configureSidebar()
    }
    // 底栏不发按压手势：底栏项的视图层级不是公开的 UIControl 保证（栏内 hitTest
    // 找不到 UIControl ⇒ 手势永远不发触觉）。底栏触觉由下面的 delegate 回调发。
  }

  /// 状态栏样式沿当前选中 tab 的导航栈向上问，保证与屏内声明/主题一致。
  public override var childForStatusBarStyle: UIViewController? {
    selectedViewController
  }

  public override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    // 入窗口后 trait 才准（viewDidLoad 时尺寸类别还是默认值），首次形态在这里落定。
    configureSidebar()
  }

  public override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard #available(iOS 18.0, *), traitCollection.userInterfaceIdiom == .pad,
      traitCollection.horizontalSizeClass == .regular, !didApplyDefaultSidebar
    else { return }
    // 只落一次默认收起。之后 sidebar.isHidden 归用户（系统折叠按钮）与
    // TiebaNavigator 的进二级页收起管——这里再写会把用户的展开顶回去。
    // iOS 27（iPad mini 竖屏实测）：默认展开会走系统 overlay 形态把主内容整块
    // 模糊遮挡；等首次布局/转场结束后再收起才不会被系统覆盖回展开。
    didApplyDefaultSidebar = true
    sidebar.isHidden = true
  }

  func applyTheme(_ theme: TiebaChromeTheme) {
    self.theme = theme
    guard isViewLoaded else { return }
    // 选中 = 品牌色，未选中 = 中性色（增强对比用 label），统一由主题语义色给值。
    tabBar.tintColor = theme.tint
    tabBar.unselectedItemTintColor = theme.unselectedControl
    view.backgroundColor = theme.background
    view.tintColor = theme.tint
    // ⚠️ 不写 tabBar.standardAppearance / scrollEdgeAppearance：任何 bar 级
    // appearance 写入都会让 UIKit 退出自动 Liquid Glass 渲染管线，底栏退化成
    // 旧磨砂（实心色带）。保持 appearance 原生态，由系统渲染真液态玻璃。
    // 只设 tintColor（选中态图标/文字的主色）。
    // 深浅不在这里写：底栏控制器是 window 根 VC 的子级，窗口级 override
    // （TiebaChrome.setChromeDarkMode，应用主题 ≠ 系统外观的唯一决策点）
    // 覆盖整个窗口的 VC/视图树，bar 材质与 systemName 图标随之深浅。
  }

  /// 底栏 / 侧边栏的形态。按**设备类型**定：只有 iPad 用侧边栏，iPhone 永远是
  /// 底栏——iPhone 横屏（Pro Max 一类）宽度也会到 regular，只按尺寸类别判会让
  /// 手机跑起 iPad 的界面。iPad 分屏 / Slide Over 收窄到 compact 时同样退回底栏。
  ///
  /// iPad（regular 宽度）：`.tabSidebar`——侧边栏与顶栏两态共存，用户可折叠
  /// （折叠按钮与快捷手势由系统提供，本仓不自造一套）。**底栏保留**：侧边栏
  /// 收起时它就是常规底栏，展开时两者是同一组 tab 的两种呈现，选中态由系统同步。
  func configureSidebar() {
    // iOS 17 没有 tabs 模型、没有 mode、没有侧边栏：底栏就是系统默认形态，
    // 这里什么都不用配（iPad 在 17 上也是底栏，与手机同形）。
    // 降级：iOS 17 无侧边栏/无 tabSidebar 形态（mode/sidebar 均为 iOS 18+）。
    guard #available(iOS 18.0, *) else { return }
    let regular = traitCollection.userInterfaceIdiom == .pad
      && traitCollection.horizontalSizeClass == .regular
    // 只在真要换形态时写 mode：赋值会重建 tab 模型，把侧边栏里刚拖好的顺序
    // （以及系统的自定义状态）一起打回默认——每次出现/旋转都写就是我们这边
    // "编辑保存后顺序不变"的原因。
    let wanted: UITabBarController.Mode = regular ? .tabSidebar : .tabBar
    let modeChanged = mode != wanted
    if modeChanged { mode = wanted }
    // 收纳方向：**手指上滑（继续往下读）时收起、手指下滑（往回翻）时恢复**。
    // 属于底栏；iPad 侧边栏形态下没有这回事，交给系统。
    //
    // 方向：枚举名里的 scrolling up/down 指**视口在内容里的走向**，不是手指方向 ——
    // scrolling down = contentOffset.y 增大 = 视口往内容后半段走 = 手指上滑，所以
    // 「手指上滑收起」对应 .onScrollDown。头文件给 .onScrollUp 的适用场景是
    // "content is aligned to the bottom"（底部对齐、只能往回翻的内容），正是本 App 的反面。
    // f19f33e 曾按"枚举名 = 手指方向"改成 .onScrollUp 读反了，2026-10-08 用户复报后改回。
    //
    // 可用性：滚动收纳（tabBarMinimizeBehavior）是 iOS 26 的能力；17/18 上该开关不生效
    // （底栏常驻）。降级：不写这个属性，底栏一直显示。
    if #available(iOS 26.0, *) {
      tabBarMinimizeBehavior = regular
        ? .automatic
        : (tabBarMinimizeEnabled ? .onScrollDown : .never)
    }
    if modeChanged {
      // mode 切换可能重建底栏/侧边栏视图：重新落一次主题（tint/中性未选中色/底色），
      // 保证 iPad 侧边栏与 iPhone 底栏是同一套颜色。
      applyTheme(theme)
      onSidebarModeChange?(regular)
    }
    guard regular else { return }
    // 默认收起放在 viewDidAppear 落定（见下）：viewWillAppear 时系统侧边栏
    // 可能尚未建好，此时写 isHidden 会被随后的首次布局覆盖回展开。
    // 不写 sidebar.preferredPlacement（iOS 27）：它只在"侧边栏与底栏互斥"的平台生效，
    // iPadOS 两种放置都支持、头文件明说对它无效果；而它的声明在 SDK 26.5 里还没有
    // （CI 的 Xcode 26.6），写了只会让 CI 编译不过。
  }

  private var didApplyDefaultSidebar = false

  public override func viewWillTransition(
    to size: CGSize,
    with coordinator: UIViewControllerTransitionCoordinator
  ) {
    super.viewWillTransition(to: size, with: coordinator)
    // coordinator 的 completion 本来就在主 actor 上回调，直接调即可
    // （原来套了一层 MainActor.assumeIsolated，属多余的绕过标注）。
    coordinator.animate { _ in } completion: { [weak self] _ in
      self?.configureSidebar()
    }
  }

  /// 底栏滚动收纳开关（设置→使用习惯→浏览，默认开）。
  var tabBarMinimizeEnabled: Bool = true {
    didSet {
      guard oldValue != tabBarMinimizeEnabled else { return }
      // 与 configureSidebar 的 regular 判定同一口径：只有 iPad regular 交给系统侧边栏；
      // iPhone 横屏也会是 regular，但它的底栏收纳仍应跟开关走。
      let sidebarRegular = traitCollection.userInterfaceIdiom == .pad
        && traitCollection.horizontalSizeClass == .regular
      guard !sidebarRegular else { return }
      // 降级：滚动收纳是 iOS 26 的能力，17/18 上不写这个属性（底栏常驻）。
      guard #available(iOS 26.0, *) else { return }
      // 方向同 configureSidebar：手指上滑收纳、下滑恢复（见那里的注释）。
      tabBarMinimizeBehavior = tabBarMinimizeEnabled ? .onScrollDown : .never
    }
  }
}

extension TiebaMainTabBarController: UITabBarControllerDelegate {
  /// iOS 18 起 UIKit 有两套「将要选中」回调：viewController 版与 UITab 版。
  /// 系统在真机上到底调哪一套（甚至是否两套都调）随版本与栏的配置方式而变，
  /// 只实现一套就可能一次都收不到 —— 「底栏点了没振动」的根因就在这（2026-09-15
  /// 用户复报）。两套都接、落到同一个处理函数，用 50ms 去重保证不双发。
  public func tabBarController(
    _ tabBarController: UITabBarController,
    shouldSelect viewController: UIViewController
  ) -> Bool {
    handleTabSelection(index(of: viewController))
    return true
  }

  // UITab 版回调是 iOS 18 才有的（17 上只有 viewController 版）。
  @available(iOS 18.0, *)
  public func tabBarController(
    _ tabBarController: UITabBarController,
    shouldSelectTab tab: UITab
  ) -> Bool {
    handleTabSelection(index(of: tab))
    return true
  }

  /// 侧边栏编辑保存后落盘：顺序的唯一权威是根分组的实际排列（displayOrder 是
  /// 排好序的完整列表；displayOrderIdentifiers 只是输入侧的自定义记录，可能为空）。
  /// 冷启动由 TiebaNavigator.orderedForDisplay 读回归位。
  // 侧边栏编辑/顺序持久化是 iOS 18 的能力（17 底栏顺序不可编辑）。
  @available(iOS 18.0, *)
  public func tabBarController(
    _ tabBarController: UITabBarController,
    displayOrderDidChangeFor group: UITabGroup
  ) {
    let order = group.displayOrder.map(\.identifier)
    guard !order.isEmpty else { return }
    TiebaNavigator.saveTabOrder(order)
  }

  /// UITab 与 UITabBarItem 两条回调都从 UITab 反查序号：tabs 一旦设置，
  /// viewControllers 就不再是权威来源。
  ///
  /// ⚠️ 序号按**标识**取（标识就是路由表里的 tab 名），不按屏幕上的位置：侧边栏
  /// 编辑保存后视觉顺序会变，而路由表索引（tabIndex / 角标 / 重按回调）必须恒定，
  /// 否则"消息"会被当成别的 tab。
  @available(iOS 18.0, *)
  private func index(of tab: UITab) -> Int {
    TiebaRouteTable.tabNames.firstIndex(of: tab.identifier) ?? -1
  }

  /// 回调给的是 tab 承载的 VC——本仓每个 tab 挂一条自己的导航栈，
  /// 所以要沿 parent 链上溯到那个栈。
  private func index(of viewController: UIViewController) -> Int {
    var cursor: UIViewController? = viewController
    while let current = cursor {
      if let name = tabIdentifier(of: current),
        let index = TiebaRouteTable.tabNames.firstIndex(of: name)
      {
        return index
      }
      cursor = current.parent
    }
    return -1
  }

  /// 承载该 VC 的底栏项的标识（= 路由表里的 tab 名）。iOS 18 取自 UITab；
  /// 17 取自底栏项上的 accessibilityIdentifier（顺序被保存的顺序重排过，
  /// 只有标识能可靠回归，位置不行）。
  /// 降级：17 走 viewControllers + tabBarItem.accessibilityIdentifier，
  /// 与 18 的 UITab.identifier 是同一份路由标识，索引语义两边不分叉。
  private func tabIdentifier(of viewController: UIViewController) -> String? {
    if #available(iOS 18.0, *) {
      return flatten(tabs).first {
        $0.viewController === viewController
      }?.identifier
    }
    return viewControllers?.first { $0 === viewController }?
      .tabBarItem.accessibilityIdentifier
  }

  /// 展开根分组：屏幕上的 tab 项来自子 tab，序号以扁平顺序为准。
  @available(iOS 18.0, *)
  private func flatten(_ list: [UITab]) -> [UITab] {
    list.flatMap { ($0 as? UITabGroup)?.children ?? [$0] }
  }

  /// 底栏一次选中的全部动作（触觉 + 重按回调）。dedupWindow 内同一 tab 只处理一次：
  /// 两套 UIKit 回调可能在同一次点击里各来一发。
  private func handleTabSelection(_ index: Int) {
    guard index >= 0 else { return }
    let now = ProcessInfo.processInfo.systemUptime
    // Q7-6：去重时间戳是本控制器自己的状态，收成实例字段（原来放在 chrome 的
    // nonisolated(unsafe) static 里，靠"都在主线程"兜底，壳层还因此反向依赖 chrome 内部枚举）。
    if index == lastTabSelectionIndex, now - lastTabSelectionAt < 0.05 { return }
    lastTabSelectionIndex = index
    lastTabSelectionAt = now
    let selected = indexOfSelected
    if index == selected {
      // 重按已选中 tab（回顶/刷新由各 tab 根屏的 tabReselected 受理），档位
      // 与旧实现的 tab 重选同一档位（'press'）。
      TiebaSceneHaptics.fire("press")
      onReselect?(index)
    } else {
      // 换 tab：档位对齐旧实现底栏按钮的 'segment'。程序化赋值 selectedTab
      // 不触发本回调，深链切 tab 不会误振。
      onSelect?(index)
      TiebaSceneHaptics.fire("segment")
    }
  }

  private var indexOfSelected: Int { selectedRouteIndex }

  /// 当前选中 tab 的**路由索引**（与屏幕位置无关）。iOS 18 走 UITab 标识；
  /// 17 走底栏项上的标识，取不到才回落位置。
  /// 降级：17 读 selectedViewController + tabBarItem 标识（无 UITab/selectedTab）。
  var selectedRouteIndex: Int {
    if #available(iOS 18.0, *) {
      guard let sel = selectedTab else { return -1 }
      return index(of: sel)
    }
    guard let vc = selectedViewController,
      let name = vc.tabBarItem.accessibilityIdentifier,
      let index = TiebaRouteTable.tabNames.firstIndex(of: name)
    else { return selectedIndex }
    return index
  }

  /// 程序化切 tab（深链 / 切 tab 路由）：按标识定位，不按屏幕位置。
  /// 降级：17 用 selectedIndex 定位（底栏项标识 = 路由名）。
  func selectRoute(_ routeIndex: Int) {
    guard routeIndex >= 0, routeIndex < TiebaRouteTable.tabNames.count else { return }
    let name = TiebaRouteTable.tabNames[routeIndex]
    if #available(iOS 18.0, *) {
      if let tab = tabs.first(where: { $0.identifier == name }) { selectedTab = tab }
    } else {
      let position = viewControllers?.firstIndex {
        $0.tabBarItem.accessibilityIdentifier == name
      }
      selectedIndex = position ?? routeIndex
    }
  }

  /// 写底栏角标（按路由索引）。⚠️ 只写 tab 项自己的 badgeValue，不碰
  /// bar 级 appearance：任何 appearance 写入都会让 UIKit 退出自动 Liquid Glass
  /// 渲染管线，底栏退化成旧磨砂（v34 起的既有结论）。
  /// 降级：17 写 tabBarItem.badgeValue（18 是 UITab.badgeValue）。
  func setBadge(_ text: String?, routeIndex: Int) {
    guard routeIndex >= 0, routeIndex < TiebaRouteTable.tabNames.count else { return }
    let name = TiebaRouteTable.tabNames[routeIndex]
    if #available(iOS 18.0, *) {
      tabs.first { $0.identifier == name }?.badgeValue = text
    } else {
      viewControllers?.first {
        $0.tabBarItem.accessibilityIdentifier == name
      }?.tabBarItem.badgeValue = text
    }
  }

  /// 默认交给 UIKit。对照组仅作不透明平移，不改变任何材质祖先的透明度。
  public func tabBarController(
    _ tabBarController: UITabBarController,
    animationControllerForTransitionFrom fromVC: UIViewController,
    to toVC: UIViewController
  ) -> UIViewControllerAnimatedTransitioning? {
    guard UserDefaults.standard.bool(forKey: "TiebaTabSlideExperiment"),
      !TiebaReduceMotion.isEnabled, !UIAccessibility.prefersCrossFadeTransitions,
      !ProcessInfo.processInfo.isLowPowerModeEnabled else { return nil }
    let fromIndex = index(of: fromVC)
    let toIndex = index(of: toVC)
    guard fromIndex >= 0, toIndex >= 0, fromIndex != toIndex else { return nil }
    return TiebaTabTransitionAnimator(direction: toIndex > fromIndex ? 1 : -1)
  }

  /// 在视图树里找"主滚动视图"，返回面积最大的那个。
  ///
  /// 实现唯一一份在 UIView.primaryScrollView（TiebaTopViewController.swift）；
  /// 为什么是"面积最大"而不是"第一个"（横向药丸行/分页器会骗过系统栏的跟踪）
  /// 见该处注释。这里保留本方法作为底栏侧的入口名。
  func primaryScrollView(in vc: UIViewController) -> UIScrollView? {
    vc.view.primaryScrollView()
  }
}

/// 可选的平级页面位移对照。
@MainActor
private final class TiebaTabTransitionAnimator: NSObject, UIViewControllerAnimatedTransitioning {
  private let direction: CGFloat

  init(direction: CGFloat) {
    self.direction = direction
    super.init()
  }

  func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
    0.20
  }

  func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
    guard
      let fromView = transitionContext.view(forKey: .from),
      let toView = transitionContext.view(forKey: .to),
      let toViewController = transitionContext.viewController(forKey: .to)
    else {
      transitionContext.completeTransition(false)
      return
    }
    let container = transitionContext.containerView
    let finalFrame = transitionContext.finalFrame(for: toViewController)
    toView.frame = finalFrame.isEmpty ? container.bounds : finalFrame
    let travel: CGFloat = 10
    toView.transform = CGAffineTransform(translationX: direction * travel, y: 0)
    container.addSubview(toView)

    let animator = UIViewPropertyAnimator(
      duration: transitionDuration(using: transitionContext),
      timingParameters: TiebaMotionSpec.fluidSpring.timingParameters
    )
    animator.addAnimations {
      toView.transform = .identity
      fromView.transform = CGAffineTransform(translationX: -self.direction * (travel * 0.5), y: 0)
    }
    animator.addCompletion { _ in
      fromView.transform = .identity
      toView.transform = .identity
      if transitionContext.transitionWasCancelled { toView.removeFromSuperview() }
      transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
    }
    animator.startAnimation()
  }
}

// MARK: - 单屏宿主

/// 一屏一个宿主 VC，视图体由原生页面（TiebaNativeRouteTable 登记）提供。
public final class TiebaRouteHostViewController: UIViewController {
  public let route: TiebaRoute
  public let hostId: Int

  /// 原生页面。用 addChild 承载而不是取其 view 直接 addSubview——页面要拿得到
  /// viewDidLoad/viewWillAppear 这些正常生命周期。
  private let nativeChild: UIViewController
  /// 原生页面的协议视图（导航代理要读它的栏隐藏/标题声明）。
  var nativeScreen: TiebaNativeScreen? { nativeChild as? TiebaNativeScreen }
  /// 原生页面本身。宿主 loadView 之前 `children` 为空（子 VC 在 loadView 里才 addChild），
  /// 而切 tab 深链参数等投递要在未加载时也能直达子页——避免为了拿 children 提前建整棵树。
  var nativePage: UIViewController { nativeChild }
  private var content: UIView?

  public init(route: TiebaRoute, hostId: Int, nativeChild: UIViewController) {
    self.route = route
    self.hostId = hostId
    self.nativeChild = nativeChild
    super.init(nibName: nil, bundle: nil)
    applyRouteChrome()
    syncNativeScreenChrome()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  public override func loadView() {
    let root = UIView()
    // 底色用应用主题（不是 .systemBackground）：深色主题 + 系统浅色时，
    // .systemBackground 是白的，push 转场的第一帧会闪一下白。
    root.backgroundColor = TiebaChromeTheme.current.background
    let child = nativeChild
    addChild(child)
    let content: UIView = child.view
    child.didMove(toParent: self)
    self.content = content
    content.translatesAutoresizingMaskIntoConstraints = false
    // 宿主底＝子页自己的底色：分组灰页面（我的/设置）与白底页面（帖子/吧）在
    // push/pop 的第一帧就是正确颜色，不再出现「先白一下再变灰/变白」的闪屏。
    root.backgroundColor = hostBackground(for: content)
    root.addSubview(content)
    // 左右让到安全区：iPad 侧边栏展开时系统把侧边栏宽度记进安全区，内容随之
    // 右移收窄、不被压在侧边栏下面（UIKit 文档对 overlap 形态的原文要求）。
    // 手机与 iPad 全屏左右安全区都是 0，逐位不变；上下仍贴边（内容要从栏下滚过）。
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(equalTo: root.safeAreaLayoutGuide.leadingAnchor),
      content.trailingAnchor.constraint(equalTo: root.safeAreaLayoutGuide.trailingAnchor),
      content.topAnchor.constraint(equalTo: root.topAnchor),
      content.bottomAnchor.constraint(equalTo: root.bottomAnchor)
    ])
    view = root
    // 原生子页的标题/状态栏/trait 要用它自己的声明（子 VC 的 navigationItem 会被
    // 导航控制器忽略，必须由宿主落到自己的 navigationItem 上）。
    syncNativeScreenChrome()
  }

  /// 搜索框重新挂栏的兜底点（关注页搜索栏缺失）。
  ///
  /// iOS 26/27 的大标题栏在**首次 layout 之后**才真正接管 navigationItem.searchController：
  /// 只在 init / loadView 里同步一次时，被压栈、切 tab、或 sheet 栈复用时栏上可能没有
  /// 搜索框。viewWillAppear 早于转场动画，幂等重同步一次即可把漏挂的搜索框补上，
  /// 且此时转场尚未开始，不会在动画帧里改可见内容。
  public override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    syncNativeScreenChrome()
    // 自绘顶栏的根屏（动态页）：切 tab / 冷启动不会触发导航代理的 willShow，
    // 这里按屏兜一次系统栏显隐；压栈子页与其它根屏保持系统栏可见。
    if let screen = nativeScreen,
      let barHidden = navigationController?.isNavigationBarHidden,
      barHidden != screen.screenPrefersNavigationBarHidden
    {
      navigationController?.setNavigationBarHidden(
        screen.screenPrefersNavigationBarHidden,
        animated: false
      )
    }
    // 每次回到屏上都重新核对主滚动视图：pop 回来、tab 切换或子页换列表后，
    // 把 scrollsToTop 唯一名额收回本屏并保证系统跟踪的是当前列表。
    syncContentScrollView(forceNormalize: true)
  }

  /// 转场落定后再校一次（同一职责放在动画结束后，避免在转场中触发栏内 item 重建）。
  /// syncNativeScreenChrome 全字段幂等（同实例不写入），重复调用无副作用。
  public override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    syncNativeScreenChrome()
    syncContentScrollView(forceNormalize: true)
  }

  private func applyRouteChrome() {
    let entry = TiebaRouteTable.entry(named: route.name)
    switch entry?.chrome ?? .standard {
    case .hidden:
      navigationItem.title = ""
      // 栏隐藏由 TiebaNavigator 在 push 时逐屏设置（UINavigationController
      // 的 setNavigationBarHidden 是整条栈级别的，不能按屏声明）。
      break
    case .standard:
      navigationItem.title = entry?.title ?? ""
      // 只要箭头：上一屏标题不进返回按钮（'minimal' 语义）。
      navigationItem.backButtonDisplayMode = .minimal
    }
  }

  /// 屏幕标题（可被外部覆盖，如吧页标题要等吧名解析出来）。
  func setTitle(_ title: String) {
    navigationItem.title = title
  }

  /// 把原生子页声明的标题/状态栏字色落到宿主上，并把应用主题的深浅强制进它的
  /// 视图树。主题变化时由 TiebaNavigator.applyTheme 再调一次。
  ///
  /// 为什么标题要转一手：压进导航栈的是宿主，UINavigationController 只认宿主的
  /// navigationItem，子 VC 的会被忽略。
  ///
  /// 为什么子页这处 override **不能**随 window 继承（其余逐处写入已删）：压栈前
  /// 的 loadViewIfNeeded 会在页面**未入窗口**时把整棵树建好（见 TiebaNavigator
  /// 的 eager host），此时窗口 trait 不可达，页面里"动态色 → CGColor"的取值
  /// （骨架描边、已知主贴卡描边等）会按默认档解析成浅色。宿主是这棵离屏树的
  /// trait 源；值仍取自 navigator 的同一主题决定，不新增判据。
  func syncNativeScreenChrome() {
    let child = nativeChild
    // 离屏宿主是子页 trait 源（压栈前 eager loadView 尚未入窗）；只在真的换了
    // 深浅档时写入，避免每次出现/主题广播都重触发整棵子树的 trait 刷新。
    let style: UIUserInterfaceStyle = TiebaChromeTheme.current.dark ? .dark : .light
    if child.overrideUserInterfaceStyle != style {
      child.overrideUserInterfaceStyle = style
    }
    // 子页显式选择大标题，其余页面保持紧凑，避免继承上一屏的展开状态。
    let titleMode: UINavigationItem.LargeTitleDisplayMode =
      child.navigationItem.largeTitleDisplayMode == .always ? .always : .never
    if navigationItem.largeTitleDisplayMode != titleMode {
      navigationItem.largeTitleDisplayMode = titleMode
    }
    if let navBar = navigationController?.navigationBar {
      let desired = TiebaChromeTheme.current.navTint
      let traits = navBar.traitCollection
      if let current = navBar.tintColor,
        current.resolvedColor(with: traits) == desired.resolvedColor(with: traits)
      {
        // 已是目标色。
      } else {
        navBar.tintColor = desired
      }
    }
    guard let screen = child as? TiebaNativeScreen else { return }
    // 屏声明优先；没声明时回落到路由表标题（如「我的」这类纯静态标题的根屏，
    // 页面里不必重复抄一份字符串）。
    navigationItem.title =
      screen.screenTitle ?? TiebaRouteTable.entry(named: route.name)?.title ?? ""
    // 每屏都重新落定：上一屏的覆盖必须清掉（nil = 跟随全局默认），否则压栈/切 tab
    // 后残留上一屏的浅色状态栏，在浅色页面（关注/动态）上白字直接不可见。
    statusBarStyleOverride = screen.preferredScreenStatusBarStyle
    // 只在真的换了按钮对象时才写：同一份缓存 item 反复赋给 navigationItem 会让
    // UIKit 重建 customView（头像重新 load）——用户反馈「从楼中楼退回帖子时栏内头像闪一下」。
    let rightItems = screen.screenRightBarItems
    if !barButtonItemsEqual(navigationItem.rightBarButtonItems, rightItems) {
      navigationItem.rightBarButtonItems = rightItems
    }
    // C3：根屏恢复系统可见导航栏后，原生搜索与居中 titleView 也属于「子页声明、
    // 宿主落地」的形态（navigationItem 同样是宿主的）。nil 即清除，避免宿主复用
    // 时残留上一屏的 titleView / 搜索框。
    // 每项只读一次：读取即惰性构视图的屏（或每次现造新对象的实现）若比较与赋值
    // 各取一遍，会把刚挂上的 view 误判成不同实例而反复重建（搜索框丢焦点）。
    let titleView = screen.screenTitleView
    if navigationItem.titleView !== titleView {
      navigationItem.titleView = titleView
    }
    let searchController = screen.screenSearchController
    if navigationItem.searchController !== searchController {
      navigationItem.searchController = searchController
    }
    // 系统默认值即 true；这里显式写一次，保证屏内旋屏/重进时行为一致（搜索框随滚动收起）。
    // 搜索页声明 false：搜索栏是本屏主体，不能被滚动卷走。
    let hidesSearchBar = screen.screenHidesSearchBarWhenScrolling
    if navigationItem.hidesSearchBarWhenScrolling != hidesSearchBar {
      navigationItem.hidesSearchBarWhenScrolling = hidesSearchBar
    }
    // iOS 26 起系统对栏内搜索框有了新的落位策略：`automatic` 会按栏形态/大标题/滚动
    // 状态自行挑「整合态 / 居中式 / 折叠成按钮」，大标题根屏上最常见的结果就是
    // **整条搜索框不出现**（用户反馈「关注页顶部搜索栏不见了」；本屏此前在 classic
    // 栏下可见，问题随 e38279e「全局 prefersLargeTitles」出现）。
    // 这里只声明 navigationItem 的落位（iOS 16+，不写任何 UINavigationBarAppearance）：
    // 有搜索框的屏钉成 .stacked —— 搜索框独占栏下一整行、与大标题共存；没搜索框的屏
    // 恢复 .automatic（避免宿主复用残留上一屏的落位声明）。
    let placement: UINavigationItem.SearchBarPlacement =
      navigationItem.searchController == nil ? .automatic : .stacked
    if navigationItem.preferredSearchBarPlacement != placement {
      navigationItem.preferredSearchBarPlacement = placement
    }
    // nil = 保留系统返回箭头（只替换显式声明左侧按钮的屏，如登录页的 xmark）。
    // 必须与上次比较：宿主复用到不声明左按钮的屏时把旧 xmark/按钮清掉，
    // 同时同实例重复同步不触发 UIKit 重建。
    let leftItems = screen.screenLeftBarItems
    if !barButtonItemsEqual(navigationItem.leftBarButtonItems, leftItems) {
      navigationItem.leftBarButtonItems = leftItems
    }
  }

  /// 按「数量 + 每个 item 是否为同一实例」比较：同一实例＝UIKit 无需重建视图。
  private func barButtonItemsEqual(
    _ lhs: [UIBarButtonItem]?,
    _ rhs: [UIBarButtonItem]?
  ) -> Bool {
    switch (lhs, rhs) {
    case (nil, nil): return true
    case let (l?, r?):
      guard l.count == r.count else { return false }
      return zip(l, r).allSatisfy { $0 === $1 }
    default: return false
    }
  }

  private func hostBackground(for content: UIView) -> UIColor {
    if let color = content.backgroundColor, color != .clear { return color }
    if let entry = TiebaRouteTable.entry(named: route.name), case .sheet = entry.presentation {
      return TiebaSheetChrome.surfaceColor
    }
    return TiebaChromeTheme.current.background
  }

  /// 主题变化 → 转给子页（含分段容器里的常驻子页，所以递归整棵子 VC 树）。
  func refreshScreenTheme() {
    func visit(_ vc: UIViewController) {
      guard vc.isViewLoaded else { return }
      (vc as? TiebaNativeScreen)?.screenThemeDidChange()
      for child in vc.children { visit(child) }
    }
    visit(nativeChild)
    if let content { viewIfLoaded?.backgroundColor = hostBackground(for: content) }
  }

  public override var preferredStatusBarStyle: UIStatusBarStyle {
    // 逐屏覆盖优先，否则用全局默认（由原生按"工具栏主色调 / 状态栏字色"
    // 偏好算出后注入）。应用内主题 ≠ 系统外观，所以不能交给 UIKit 自己判。
    if let override = statusBarStyleOverride { return override }
    let fallback = TiebaNavigator.shared.defaultStatusBarStyle
    if fallback != .default { return fallback }
    // 启动早期钩子尚未落值时，直接按当前主题给可读性兜底。
    return TiebaChromeTheme.current.dark ? .lightContent : .darkContent
  }

  public override var prefersStatusBarHidden: Bool { false }

  /// 逐屏覆盖（原生显式设置 statusBarStyle 时才有值）。
  var statusBarStyleOverride: UIStatusBarStyle? {
    didSet { setNeedsStatusBarAppearanceUpdate() }
  }

  /// 全局默认变了 → 没有逐屏覆盖的屏要重新取值。
  func refreshStatusBarStyle() {
    guard statusBarStyleOverride == nil else { return }
    setNeedsStatusBarAppearanceUpdate()
  }

  /// 供底栏/顶栏找滚动视图用。
  ///
  /// 解析缓存：viewDidLayoutSubviews 每布局趟都会进 sync，此前每趟一次全树
  /// DFS（primaryScrollView 取面积最大、无法早退；转场期逐帧布局＝每帧一趟，
  /// 重页面单棵树数百上千节点，一次转场合计数万次节点访问，纯浪费在重复解析
  /// 同一个结果）。重解析只在三件事发生时：从未解析过、缓存实例已离开窗口
  /// （页面被拆/换容器）、或结构纪元前进了（页面级滚动视图挂载/栏结构变化推
  /// 纪元，见 TiebaChrome.markChromeDirty）。
  func scrollViewForSystem() -> UIScrollView? {
    if let custom = nativeScreen?.screenPrimaryScrollView() { return custom }
    if let cached = cachedPrimaryScrollView,
      resolvedEpoch == TiebaChrome.structuralEpoch,
      isUsablePrimaryScrollView(cached)
    {
      return cached
    }
    let resolved = view.primaryScrollView()
    cachedPrimaryScrollView = resolved
    resolvedEpoch = TiebaChrome.structuralEpoch
    return resolved
  }

  /// 系统查询「本屏跟踪哪个滚动视图」时总是返回当前主滚动视图：吧页换板块、
  /// 列表从骨架/空态显形并不一定伴随宿主 viewDidLayoutSubviews；只依赖上次
  /// setContentScrollView 会继续跟踪旧实例（顶栏边缘效果/底栏收纳/状态栏回顶失灵）。
  public override func contentScrollView(for edge: NSDirectionalRectEdge) -> UIScrollView? {
    guard isViewLoaded else { return super.contentScrollView(for: edge) }
    guard let scrollView = scrollViewForSystem() else {
      return super.contentScrollView(for: edge)
    }
    if scrollView !== trackedContentScrollView, !contentScrollSyncScheduled {
      contentScrollSyncScheduled = true
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.contentScrollSyncScheduled = false
        self.syncContentScrollView()
      }
    }
    return scrollView
  }

  /// 缓存实例是否仍是「屏上可见的主滚动视图」：旧页被分页器移出视口、祖先隐藏
  /// 或离窗都视为失效，下次查询重新解析（缓存仍只在结构纪元变化/实例失效时失效，
  /// 不会每帧全树 DFS）。
  private func isUsablePrimaryScrollView(_ scrollView: UIScrollView) -> Bool {
    guard let window = scrollView.window, !scrollView.isHidden, scrollView.alpha > 0.01,
      scrollView.bounds.width > 1, scrollView.bounds.height > 1
    else { return false }
    var ancestor: UIView? = scrollView.superview
    while let current = ancestor {
      if current.isHidden || current.alpha <= 0.01 { return false }
      ancestor = current.superview
    }
    let frame = scrollView.convert(scrollView.bounds, to: window)
    return frame.width > 1 && frame.height > 1 && frame.intersects(window.bounds)
  }

  /// 当前是否是本屏链路上真正可见的栈顶宿主：离屏/被 push 盖住/被模态盖住时
  /// 不参与 scrollsToTop 收敛，避免转场期间把在屏页的唯一名额抢走。
  private var isActiveTopHost: Bool {
    guard let window = viewIfLoaded?.window, !view.isHidden, view.alpha > 0.01 else {
      return false
    }
    var ancestor: UIView? = view
    while let current = ancestor {
      if current.isHidden || current.alpha <= 0.01 { return false }
      ancestor = current.superview
    }
    if let nav = navigationController {
      guard nav.topViewController === self, nav.presentedViewController == nil else {
        return false
      }
    }
    guard presentedViewController == nil,
      window.rootViewController?.presentedViewController == nil
    else { return false }
    let frame = view.convert(view.bounds, to: window)
    return frame.width > 1 && frame.height > 1 && frame.intersects(window.bounds)
  }

  /// 回到顶部：优先让屏内自己处理（JXPaging 需同时归位主表与子列表），否则滚动主滚动视图。
  @discardableResult
  func scrollToTop(animated: Bool) -> Bool {
    if let screen = nativeScreen, screen.screenScrollToTop(animated: animated) {
      return true
    }
    guard let sv = scrollViewForSystem() else { return false }
    let top = CGPoint(x: 0, y: -sv.adjustedContentInset.top)
    sv.setContentOffset(top, animated: animated)
    return true
  }

  /// 把本屏的主滚动视图交给系统跟踪（栏边缘模糊 + 底栏收纳都靠这个关联）。
  ///
  /// ⚠️ 机制是 **子 VC 自己** 调 `setContentScrollView(_:forEdge:)`，不是
  /// 父容器替它设——UITabBarController 上并没有 setContentScrollView:for: 这个
  /// 方法（只有 tvOS 废弃的 tabBarObservedScrollView 属性）。文档语义：
  /// "a containing UINavigationController, UITabBarController, or both will
  /// observe the UIScrollView instance ... to determine the background blur for
  /// the bars and to update contentInset adjustments"。
  ///
  /// ⚠️ 必须反复同步而不是挂载时设一次：滚动容器会随页面状态重建（如列表从
  /// 骨架换成真列表），首次布局时目标实例可能还不存在。所以放在
  /// viewDidLayoutSubviews 里按实例比对。
  private func syncContentScrollView(forceNormalize: Bool = false) {
    guard let sv = scrollViewForSystem() else { return }
    let active = isActiveTopHost
    if sv !== trackedContentScrollView {
      trackedContentScrollView = sv
      // Swift 侧名字是 setContentScrollView(_:for:)（ObjC 选择子是
      // setContentScrollView:forEdge:，SDK 做了 NS_SWIFT_NAME 重命名）。
      setContentScrollView(sv, for: .top)
      setContentScrollView(sv, for: .bottom)
      if active { normalizeScrollsToTop(primary: sv) }
      // 主滚动视图换人 = chrome 相关结构变化（骨架 → 列表、加载完成换数据）：
      // 标脏让重扫把顶/底边效果挂到新列表上。放在这里而不是靠滚动件挂载事件，
      // 是因为挂载事件只认"页面级"滚动视图（见 TiebaNavBarChrome 的收紧）。
      // 转场（push/pop/交互式返回）期间不重算 chrome：重算会把栏的玻璃/边缘效果
      // 重新贴一遍，转场快照与新层级之间就闪一下（用户反馈「进吧/进帖/开图或返回时闪」）。
      // 等转场落定后再标脏，下一帧一次到位。
      if let coordinator = transitionCoordinator {
        coordinator.animate(alongsideTransition: nil) { _ in
          TiebaChrome.markChromeDirty()
          TiebaChrome.scheduleChromeTick()
        }
      } else {
        TiebaChrome.markChromeDirty()
        TiebaChrome.scheduleChromeTick()
      }
    } else if active, forceNormalize || !sv.scrollsToTop {
      // 唯一名额被后压的屏抢走后本屏重新可见（pop 回来）：收回给自己。
      normalizeScrollsToTop(primary: sv)
    }
  }

  /// 状态栏点按回顶：系统只在"屏上恰好一个 scrollsToTop == YES"时执行手势
  ///（SDK 原文；UIScrollView 默认 YES，行内横滑条/页内滚动件都会占掉唯一名额，
  /// 导致点状态栏毫无反应）——所以按窗口收敛成唯一一个。主实例不变时只在被
  /// 抢走（变 false）才重做，正常布局路径零扫描。
  private func normalizeScrollsToTop(primary: UIScrollView) {
    let root: UIView = primary.window ?? view
    root.forEachSubviewRecursively { candidate in
      guard let scroll = candidate as? UIScrollView else { return }
      let wanted = scroll === primary
      if scroll.scrollsToTop != wanted { scroll.scrollsToTop = wanted }
    }
  }

  private weak var trackedContentScrollView: UIScrollView?
  private weak var cachedPrimaryScrollView: UIScrollView?
  private var resolvedEpoch = -1
  private var contentScrollSyncScheduled = false

  public override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    syncContentScrollView()
  }
}
