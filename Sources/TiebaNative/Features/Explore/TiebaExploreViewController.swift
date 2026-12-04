// 发现 tab 根屏（C3）：原生导航栏 + 居中 UISegmentedControl（推荐 | 关注 | 热榜 | 广场）+ 四个常驻子页。
// C3：根屏恢复系统可见导航栏后，分段从页内自绘行收进 navigationItem.titleView ——
// 省掉页内一整行「标题 + 分段」布局与 chromeTopInset 传导，也直接吃到 Liquid Glass 栏。
// 分段指示器跟手、切页淡入 + 轻微位移/弹簧收势；切换只换视图，子页滚动位置与数据常驻。
import UIKit

final class TiebaExploreViewController: UIViewController, TiebaTabReselectable, TiebaNativeScreen {
  /// 原生分段（iOS 26 起 UISegmentedControl 自带 Liquid Glass 折射滑块，不自绘玻璃容器）。
  /// 宿主把它落到 navigationItem.titleView（子 VC 的 navigationItem 会被忽略）。
  private let segmented = UISegmentedControl(items: ["推荐", "关注", "热榜", "广场"])
  private let container = UIView()
  private let personalized = TiebaExploreFeedViewController(segment: .personalized)
  private let concern = TiebaExploreFeedViewController(segment: .concern)
  private let hot = TiebaHotListViewController()
  /// F-D：贴吧广场（找吧 + 签到榜）作为第 4 个常驻分段，不新增路由。
  private let square = TiebaSquareViewController()
  private var segments: [UIViewController] { [personalized, concern, hot, square] }
  private var activeIndex = 0
  private var current: UIViewController?

  // TiebaNativeScreen：根屏大标题「动态」由系统画（navigationItem.title），分段仍居中在
  // navigationItem.titleView：大标题展开时它在下一行，上滑收起后分段接管顶栏。
  var screenTitle: String? { "动态" }
  var screenTitleView: UIView? { segmented }
  var screenPrefersLargeTitle: Bool { true }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaListAppearance.pageBackground
    segmented.selectedSegmentIndex = 0
    // 无障碍：titleView 里的分段没有可见标题兜底，VoiceOver 需要一句「内容分区」。
    segmented.accessibilityLabel = "内容分区"
    segmented.addTarget(self, action: #selector(handleSegmentChange), for: .valueChanged)
    // titleView 由导航栏按 intrinsic content size 摆放：三段文字都要抢满宽度，不能被压缩。
    segmented.setContentCompressionResistancePriority(.required, for: .horizontal)
    segmented.setContentHuggingPriority(.required, for: .horizontal)
    if #available(iOS 26.0, *) {
      // iOS 26 原生分段自动采用 Liquid Glass；这里只让系统保留默认材质，不自绘背景。
      segmented.selectedSegmentTintColor = nil
    }
    // 列表容器全屏出血：内容从屏幕最顶开始画，靠子页自己的 contentInsetTop 让出
    // 状态栏 + 导航栏高度（系统安全区是**唯一**口径，见 TiebaExploreFeedViewController.applyInsets）。
    container.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(container)
    NSLayoutConstraint.activate([
      container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      container.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      container.topAnchor.constraint(equalTo: view.topAnchor),
      container.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    show(0, animated: false)
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    // 只让当前可见段做零网络的本地回推（不可见段会白发一次）。
    (segments[activeIndex] as? TiebaExploreFeedViewController)?.handleFocus()
    #if DEBUG
    // 无头 UI 冒烟：用 simctl launch 的 env 自动触发一次「底栏重按刷新」，
    // 用于对刷新后的 top anchor 做截图/日志验收。Release 不存在此路径。
    if ProcessInfo.processInfo.environment["TIEBA_UI_AUTO_REFRESH"] == "1" {
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
        self?.tabReselected()
      }
    }
    #endif
  }

  /// 底栏重复点击（tab 根屏）：只有当前可见段响应。
  func tabReselected() {
    (segments[activeIndex] as? TiebaTabReselectable)?.tabReselected()
  }

  func screenThemeDidChange() {
    view.backgroundColor = TiebaListAppearance.pageBackground
    // 广场页自带 chip 条与行色板，主题切换时把重刷转发给容器。
    square.screenThemeDidChange()
  }

  @objc private func handleSegmentChange() {
    let index = segmented.selectedSegmentIndex
    guard index >= 0, index < segments.count else { return }
    TiebaSceneHaptics.fire("segment")
    show(index, animated: true)
  }

  /// 单实例挂载：切换只换视图，子 VC 与其滚动位置/数据都常驻。
  private func show(_ index: Int, animated: Bool) {
    guard index >= 0, index < segments.count else { return }
    let next = segments[index]
    guard next !== current else { return }
    let old = current
    let direction: CGFloat = index > activeIndex ? 1 : -1
    let shouldAnimate = animated
      && old != nil
      && UIAccessibility.isReduceMotionEnabled == false
      && view.window != nil

    // 快速连点：把上一轮仍在退场的子页清干净，保证容器里最多 old + next 两层。
    for child in children where child !== old {
      detach(child)
    }
    if shouldAnimate == false, let old {
      detach(old)
    }

    attach(next)
    current = next
    activeIndex = index
    if shouldAnimate {
      next.view.alpha = 0
      next.view.transform = CGAffineTransform(translationX: direction * 14, y: 0)
        .scaledBy(x: 0.994, y: 0.994)
    }
    (next as? TiebaExploreFeedViewController)?.handleBecameVisible()
    container.layoutIfNeeded()

    guard shouldAnimate, let old else {
      next.view.alpha = 1
      next.view.transform = .identity
      return
    }

    old.view.isUserInteractionEnabled = false
    next.view.isUserInteractionEnabled = false
    UIView.animate(
      withDuration: TiebaAnimationDuration.overlayAppear,
      delay: 0,
      usingSpringWithDamping: Self.pageDampingRatio,
      initialSpringVelocity: 0.12,
      options: [.beginFromCurrentState, .allowUserInteraction],
      animations: {
        next.view.alpha = 1
        next.view.transform = .identity
        old.view.alpha = 0
        old.view.transform = CGAffineTransform(translationX: -direction * 9, y: 0)
      },
      completion: { [weak self] _ in
        guard let self else { return }
        if self.current === next {
          next.view.alpha = 1
          next.view.transform = .identity
          next.view.isUserInteractionEnabled = true
        }
        if self.current !== old {
          self.detach(old)
        }
      }
    )
  }

  // MARK: - 子页装配

  private func attach(_ child: UIViewController) {
    addChild(child)
    child.view.translatesAutoresizingMaskIntoConstraints = false
    child.view.isUserInteractionEnabled = true
    container.addSubview(child.view)
    NSLayoutConstraint.activate([
      child.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      child.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      child.view.topAnchor.constraint(equalTo: container.topAnchor),
      child.view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
    child.didMove(toParent: self)
  }

  private func detach(_ child: UIViewController) {
    guard child.parent === self else { return }
    child.willMove(toParent: nil)
    child.view.layer.removeAllAnimations()
    child.view.removeFromSuperview()
    child.removeFromParent()
  }

  private static var pageDampingRatio: CGFloat {
    let critical = 2 * sqrt(TiebaMotionSpec.Spring.closeStiffness * TiebaMotionSpec.Spring.closeMass)
    return TiebaMotionSpec.Spring.closeDamping / critical
  }
}
