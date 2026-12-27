// 微光（shimmer）做成**顶层高光带**：一条横向渐变（透明 → 亮 → 透明）盖在内容之上，
// 只对 position.x 加一条限时动画，主线程不参与逐帧。
//
// 移植自上游 submodules/ShimmeringMask/Sources/ShimmeringMaskView.swift:36-41（三档 alpha）、
// :68-81（travelDelta = containerWidth + gradientWidth，additive position.x，repeatCount = .infinity）。
//
// [性能 2026-12-03] 改法：不再给 contentView.layer 挂 mask。mask 是离屏合成：CA 每帧都要把
// 内容与遮罩重新栅格化再混合一次，扫光期间一直占着 GPU 离屏缓冲（列表里每个头像占位都在扫）。
// 高光带只是叠加一层渐变，动画只改该层的 position.x —— 走的是 CA 的合成器快路径，
// 不新增离屏 pass。代价是亮带不再严格贴着内容轮廓（会盖到内容之外），本仓唯一调用点是
// 吧页页头的**占位块**（圆角浅色块），矩形亮带与占位块形状一致，观感不退化。
//
// 基线亮度沿用原 mask 口径：内容压到 baseAlpha 一档（contentView.alpha = baseAlpha），
// 亮带峰值补到 (1 - baseAlpha)，扫过处亮度与原实现接近。
import UIKit

final class TiebaShimmerMaskView: UIView {
  /// 被扫过的内容（调用方往里塞任意视图：圆、图标、文字、图片都行）。
  let contentView = UIView()

  /// 顶层高光带。加在 contentView 的 layer 之后 ⇒ 显示在最上层。
  private let highlightLayer = CAGradientLayer()
  private let baseAlpha: CGFloat
  private let duration: Double
  private var waitStarted: CFTimeInterval?
  private var wakeup: Task<Void, Never>?
  private static let startDelay: CFTimeInterval = 0.15
  private static let waitLimit: CFTimeInterval = 5
  /// 光带宽度。上游由调用方按内容尺寸给，这里按自身宽度取一个比例。
  var gradientWidth: CGFloat = 90 {
    didSet { if gradientWidth != oldValue { setNeedsLayout() } }
  }
  /// 调用方的挂起开关（宿主整块隐藏但没改本视图 isHidden 时用）。
  var isSuspended = false {
    didSet { updateAnimation() }
  }

  /// baseAlpha = 基线不透明度（亮带处补满）。上游取 [1, peak, 1]（把亮内容压出一条
  /// **暗带**）；本仓内容是平色占位块/灰图标，暗带读起来像"闪黑"，所以取反：基线压暗一档、
  /// **亮带扫过**才是微光。
  init(baseAlpha: CGFloat = 0.5, duration: Double = 1.5) {
    self.baseAlpha = baseAlpha
    self.duration = duration
    super.init(frame: .zero)
    highlightLayer.startPoint = CGPoint(x: 0, y: 0.5)
    highlightLayer.endPoint = CGPoint(x: 1, y: 0.5)
    highlightLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
    // 透明 → 亮 → 透明：亮带两端自然收边，不要一条硬边矩形。
    highlightLayer.colors = [
      UIColor(white: 1.0, alpha: 0).cgColor,
      UIColor(white: 1.0, alpha: max(0, min(1, 1 - baseAlpha))).cgColor,
      UIColor(white: 1.0, alpha: 0).cgColor,
    ]
    highlightLayer.locations = [0, 0.5, 1]
    highlightLayer.isHidden = true
    // 占位/装饰层绝不拦截触摸（相关吧胶囊等可点控件的头像区仍可点击）。
    isUserInteractionEnabled = false
    accessibilityElementsHidden = true
    clipsToBounds = true
    addSubview(contentView)
    // 基线与高光是一对：未真正播放扫光时保持内容 1.0 原始亮度，避免静态占位永久发灰。
    contentView.alpha = 1
    layer.addSublayer(highlightLayer)
    NotificationCenter.default.addObserver(
      self, selector: #selector(thermalChanged),
      name: ProcessInfo.thermalStateDidChangeNotification, object: nil
    )
    for name in TiebaDecorationAnimationGate.visibilityNotifications {
      NotificationCenter.default.addObserver(
        self, selector: #selector(handleDecorationGateChange), name: name, object: nil
      )
    }
  }

  deinit {
    wakeup?.cancel()
    NotificationCenter.default.removeObserver(self)
  }

  @objc nonisolated private func thermalChanged() {
    Task { @MainActor [weak self] in self?.updateAnimation() }
  }

  private func scheduleUpdate(after seconds: CFTimeInterval) {
    guard wakeup == nil else { return }
    wakeup = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
      guard !Task.isCancelled, let self else { return }
      self.wakeup = nil
      self.updateAnimation()
    }
  }

  /// 甩动/滚停切换：updateAnimation 内部会按 TiebaDecorationAnimationGate.shouldPlayDecorative
  /// 决定继续跑还是摘掉循环动画。
  @objc private func handleDecorationGateChange() {
    updateAnimation()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    contentView.frame = bounds
    let size = bounds.size
    if size.width > 0 && size.height > 0 {
      // 光带完整地从画面外扫到画面外：容器宽 + 光带宽 的两倍余量（上游 :105 同式）。
      let travelDistance = size.width + gradientWidth
      highlightLayer.bounds = CGRect(
        origin: .zero, size: CGSize(width: gradientWidth, height: size.height)
      )
      // 起点在画面左外侧（动画 fromValue 的落点，见 updateAnimation）。
      highlightLayer.position = CGPoint(
        x: -travelDistance - gradientWidth * 0.5, y: size.height * 0.5
      )
    }
    // 尺寸归零清空 bounds 时也要走一遍停表/恢复 alpha 的同一路径。
    updateAnimation()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    updateAnimation()
  }

  override var isHidden: Bool {
    didSet { updateAnimation() }
  }

  /// 可见 + 未挂起 + 滚动不忙 + 未开"减弱动态效果"才扫（与骨架屏同一套治理口径，避免后台空转）。
  /// M-B ①：滚动轴最多 120Hz，甩动期这条无限循环扫光是最不值得看的装饰 ⇒ 统一问闸门，
  /// 不自己拼 Reduce Motion 判断（allowsDecorativeMotion 已含 RM）。
  private func updateAnimation() {
    // 仅复用、隐藏或离窗结束一次等待。滚动、热态和布局变化不能重置上限。
    let now = CACurrentMediaTime()
    if window == nil || isHidden || isSuspended {
      waitStarted = nil
      wakeup?.cancel()
      wakeup = nil
    } else if waitStarted == nil {
      waitStarted = now
    }
    let elapsed = now - (waitStarted ?? now)
    let remaining = Self.waitLimit - elapsed
    let thermal = ProcessInfo.processInfo.thermalState
    let eligible = waitStarted != nil && remaining > 0 && hasVisibleHierarchy()
      && thermal != .serious && thermal != .critical
      && TiebaMotionWiring.allowsDecorativeMotion
      && UIApplication.shared.applicationState == .active
    let shouldRun = eligible && elapsed >= Self.startDelay
    if eligible {
      scheduleUpdate(after: shouldRun ? remaining : Self.startDelay - elapsed)
    }
    guard shouldRun else {
      // 停扫（Reduce Motion / 低电量 / 甩动闸门 / 后台/不可见/挂起）必须同时
      // 撤销高光并把被压暗的内容恢复原亮度；下次 run 再重新降到 baseAlpha。
      highlightLayer.removeAnimation(forKey: "shimmer")
      highlightLayer.isHidden = true
      if contentView.alpha != 1 { contentView.alpha = 1 }
      return
    }
    // 仅在动画实际运行（或即将开始）时应用基线压暗，亮带扫过处补回亮度。
    if contentView.alpha != baseAlpha { contentView.alpha = baseAlpha }
    highlightLayer.isHidden = false
    guard highlightLayer.animation(forKey: "shimmer") == nil else { return }
    // position.x 从画面左外侧平移到右外侧：只改一个图层的位置，内容层不动、不重绘。
    let animation = CABasicAnimation(keyPath: "position.x")
    animation.fromValue = -gradientWidth * 0.5
    animation.toValue = bounds.width + gradientWidth * 1.5
    animation.duration = duration
    animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
    animation.repeatDuration = remaining
    highlightLayer.add(animation, forKey: "shimmer")
  }

  /// 真正在屏：挂窗 + 尺寸有效 + 全祖先链未隐藏 + 与窗口可视区相交（滚出屏幕/预取离屏的
  /// 占位不再让渲染服务器空扫）。窗口外的零尺寸占位直接判不可见。
  private func hasVisibleHierarchy() -> Bool {
    guard let window, bounds.width > 1, bounds.height > 1 else { return false }
    var node: UIView? = self
    while let current = node {
      if current.isHidden || current.alpha <= 0.01 { return false }
      node = current.superview
    }
    return convert(bounds, to: window).intersects(window.bounds)
  }
}
