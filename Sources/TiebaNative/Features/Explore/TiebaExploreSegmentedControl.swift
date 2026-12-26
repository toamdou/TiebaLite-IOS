// 发现页顶部栏：iOS 26 液态玻璃分段控件（支持横向分页 1:1 跟手联动 + 弹簧落位 + 弹性拉伸）。
// 外框采用系统原生 UIGlassEffect（isInteractive = true），不叠乳白死底；
// 滑动分页时指示器实时跟随 progress 产生微妙液滴拉伸感，松手后以 120Hz 真弹簧收势。
import QuartzCore
import UIKit

final class TiebaExploreSegmentedControl: UIControl, UIGestureRecognizerDelegate {
  private enum Metrics {
    static let visualHeight: CGFloat = 38
    static let horizontalInset: CGFloat = 4
    static let verticalInset: CGFloat = 4
    static let minimumSegmentWidth: CGFloat = 64
    static let minimumHitHeight: CGFloat = 44
    /// 四个双字分段在 402/375pt 屏宽内并排仍不截断的封顶字号（56 + 24 内边距 ≈ 80pt/段）。
    static let maximumSegmentPointSize: CGFloat = 28
    static let indicatorDampingRatio: CGFloat = 0.82
  }

  private static let indicatorAnimationKey = "tieba.explore.segment.spring"

  /// 未选中态文字色：保持 ≥4.5:1 可读对比度；开启增强对比度直接升至 .label。
  private static let unselectedTextColor = UIColor { trait in
    if trait.accessibilityContrast == .high { return .label }
    return trait.userInterfaceStyle == .dark
      ? UIColor(white: 0.70, alpha: 1)
      : UIColor(red: 0.36, green: 0.36, blue: 0.40, alpha: 1)
  }

  /// 选中胶囊表面色：浅色模式下清透白玻璃高光，深色模式下柔和半透提亮。
  private static let indicatorFillColor = UIColor { trait in
    if trait.accessibilityContrast == .high {
      return trait.userInterfaceStyle == .dark
        ? UIColor.white.withAlphaComponent(0.28)
        : UIColor.black.withAlphaComponent(0.14)
    }
    return trait.userInterfaceStyle == .dark
      ? UIColor.white.withAlphaComponent(0.19)
      : UIColor.white.withAlphaComponent(0.88)
  }

  /// 非 iOS 26 降级时的玻璃微描边（iOS 26 由 UIGlassEffect 原生光学边缘负责）。
  private static let fallbackBorderColor = UIColor { trait in
    trait.userInterfaceStyle == .dark
      ? UIColor.white.withAlphaComponent(0.16)
      : UIColor.black.withAlphaComponent(0.06)
  }

  private let buttons: [UIButton]
  /// 透明 + 轻微模糊的轨道：系统 ultraThin 材质 + 极细描边；降低透明度时退回实色底。
  private let glassBackdrop = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
  /// 选中态抬升胶囊：浅色模式纯白微浮雕 + 接触阴影，深色模式高对比提亮，120Hz 弹簧跟手滑移。
  private let indicator = UIView()
  private let panGesture = UIPanGestureRecognizer()
  private(set) var selectedSegmentIndex = 0

  private var lastLayoutSize: CGSize = .zero
  private var panStartIndicatorX: CGFloat = 0
  private var panPreviewIndex = 0
  private var visualHighlightedIndex = 0
  private var isChromeCompact = false
  private var isTrackingExternalScroll = false
  private var externalProgress: CGFloat = 0
  private var visualFrame: CGRect = .zero
  /// 阴影 path 缓存：bounds/尺寸未变时不重建 UIBezierPath（滚动/布局高频路径）。
  private var lastIndicatorShadowSize: CGSize = .zero
  private var lastChromeShadowFrame: CGRect = .zero
  private var traitRegistration: UITraitChangeRegistration?

  init(titles: [String]) {
    if titles.isEmpty { fatalError("分段控件至少需要一个 segment") }
    self.buttons = titles.enumerated().map { index, title in
      Self.makeButton(title: title, index: index)
    }
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    isAccessibilityElement = false
    backgroundColor = .clear
    setupGlass()
    setupIndicator()
    setupButtons()
    setupPanGesture()
    updateButtonStates(visualIndex: 0)
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleReduceTransparencyChange),
      name: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
      object: nil
    )
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitAccessibilityContrast.self,
      UITraitUserInterfaceStyle.self,
    ]) { (control: TiebaExploreSegmentedControl, _: UITraitCollection) in
      control.updateButtonStates(visualIndex: control.visualHighlightedIndex)
      control.updateBorderAppearance()
      control.updateChromeShadow()
      control.invalidateIntrinsicContentSize()
      control.setNeedsLayout()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  isolated deinit {
    NotificationCenter.default.removeObserver(self)
  }

  @objc private func handleReduceTransparencyChange() {
    updateBorderAppearance()
  }

  override var intrinsicContentSize: CGSize {
    let widest = buttons.reduce(CGFloat(Metrics.minimumSegmentWidth)) { partial, button in
      max(partial, ceil(button.intrinsicContentSize.width))
    }
    let buttonHeight = buttons.reduce(CGFloat.zero) { partial, button in
      max(partial, button.intrinsicContentSize.height)
    }
    let visualHeight = max(Metrics.visualHeight, ceil(buttonHeight) + Metrics.verticalInset * 2)
    let width = CGFloat(buttons.count) * widest + Metrics.horizontalInset * 2
    return CGSize(width: ceil(width), height: max(Metrics.minimumHitHeight, visualHeight))
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let buttonHeight = buttons.reduce(CGFloat.zero) { partial, button in
      max(partial, button.intrinsicContentSize.height)
    }
    let preferredVisualHeight = max(
      Metrics.visualHeight,
      ceil(buttonHeight) + Metrics.verticalInset * 2
    )
    let visualHeight = min(bounds.height, preferredVisualHeight)
    visualFrame = CGRect(
      x: 0,
      y: (bounds.height - visualHeight) / 2,
      width: bounds.width,
      height: visualHeight
    )
    glassBackdrop.frame = visualFrame
    glassBackdrop.layer.cornerRadius = visualFrame.height / 2

    let content = visualFrame.insetBy(dx: Metrics.horizontalInset, dy: Metrics.verticalInset)
    guard content.width > 0, content.height > 0, !buttons.isEmpty else { return }
    let segmentWidth = content.width / CGFloat(buttons.count)
    for (index, button) in buttons.enumerated() {
      button.frame = CGRect(
        x: content.minX + CGFloat(index) * segmentWidth,
        y: 0,
        width: segmentWidth,
        height: bounds.height
      )
    }

    let sizeChanged = lastLayoutSize != bounds.size
    lastLayoutSize = bounds.size
    if isTrackingExternalScroll {
      applyIndicatorForProgress(externalProgress)
    } else {
      let selectedFrame = indicatorFrame(for: selectedSegmentIndex)
      if sizeChanged {
        indicator.layer.removeAnimation(forKey: Self.indicatorAnimationKey)
        indicator.transform = .identity
        indicator.frame = selectedFrame
      } else if indicator.layer.animation(forKey: Self.indicatorAnimationKey) == nil {
        indicator.transform = .identity
        indicator.frame = selectedFrame
      }
    }
    let indicatorRadius = indicator.bounds.height / 2
    if indicator.layer.cornerRadius != indicatorRadius {
      indicator.layer.cornerRadius = indicatorRadius
    }
    if indicator.bounds.size != lastIndicatorShadowSize {
      lastIndicatorShadowSize = indicator.bounds.size
      indicator.layer.shadowPath = UIBezierPath(
        roundedRect: indicator.bounds,
        cornerRadius: indicatorRadius
      ).cgPath
    }
    if visualFrame != lastChromeShadowFrame {
      updateChromeShadow()
    }
  }

  private func indicatorFrame(for index: Int) -> CGRect {
    guard buttons.indices.contains(index) else { return .zero }
    return CGRect(
      x: buttons[index].frame.minX,
      y: visualFrame.minY + Metrics.verticalInset,
      width: buttons[index].frame.width,
      height: max(visualFrame.height - Metrics.verticalInset * 2, 0)
    )
  }

  private func updateBorderAppearance() {
    let isDark = traitCollection.userInterfaceStyle == .dark
    let scale = max(traitCollection.displayScale, 1)
    let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
    if reduceTransparency {
      if glassBackdrop.effect != nil { glassBackdrop.effect = nil }
      glassBackdrop.backgroundColor = isDark
        ? UIColor(red: 0.115, green: 0.118, blue: 0.135, alpha: 1)
        : UIColor(red: 0.962, green: 0.966, blue: 0.975, alpha: 1)
    } else {
      if glassBackdrop.effect == nil {
        glassBackdrop.effect = UIBlurEffect(style: .systemUltraThinMaterial)
      }
      glassBackdrop.backgroundColor = .clear
    }
    glassBackdrop.layer.borderWidth = 1 / scale
    glassBackdrop.layer.borderColor = (
      isDark
        ? UIColor.white.withAlphaComponent(0.10)
        : UIColor.black.withAlphaComponent(0.055)
    ).cgColor
    indicator.backgroundColor = TiebaGlassContainerView.tactileSurfaceColor(
      for: .pill,
      traits: traitCollection
    )
    indicator.layer.borderWidth = 1 / scale
    indicator.layer.borderColor = (
      isDark
        ? UIColor.white.withAlphaComponent(0.14)
        : UIColor.black.withAlphaComponent(0.04)
    ).cgColor
    indicator.layer.shadowOpacity = isDark ? 0.28 : 0.10
  }

  private func updateChromeShadow() {
    lastChromeShadowFrame = visualFrame
    guard visualFrame.width > 1, visualFrame.height > 1 else { return }
    layer.shadowColor = UIColor.black.cgColor
    layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0.36 : 0.10
    layer.shadowRadius = 16
    layer.shadowOffset = CGSize(width: 0, height: 5)
    layer.shadowPath = UIBezierPath(
      roundedRect: visualFrame,
      cornerRadius: visualFrame.height / 2
    ).cgPath
  }

  // MARK: - 外部入口

  /// 主题变化：重刷自绘色（胶囊/描边/阴影）与选中态，不重建按钮。
  func applyTheme() {
    updateButtonStates(visualIndex: visualHighlightedIndex)
    updateBorderAppearance()
    updateChromeShadow()
    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  func setSelectedSegmentIndex(_ index: Int, animated: Bool, notify: Bool) {
    guard buttons.indices.contains(index) else { return }
    let changed = index != selectedSegmentIndex
    isTrackingExternalScroll = false
    selectedSegmentIndex = index
    externalProgress = CGFloat(index)
    updateButtonStates(visualIndex: index)
    moveIndicator(to: index, animated: animated)
    if changed, notify {
      super.sendActions(for: .valueChanged)
    }
  }

  /// 横向分页滚动时的 1:1 连续进度驱动（progress ∈ [0, count - 1]，支持边缘阻尼回弹）。
  func setScrollProgress(_ progress: CGFloat) {
    guard !buttons.isEmpty else { return }
    isTrackingExternalScroll = true
    externalProgress = progress
    indicator.layer.removeAnimation(forKey: Self.indicatorAnimationKey)
    applyIndicatorForProgress(progress)

    let maxIndex = buttons.count - 1
    let nearest = min(max(Int(progress.rounded()), 0), maxIndex)
    if nearest != visualHighlightedIndex {
      updateButtonStates(visualIndex: nearest)
    }
  }

  /// 横向分页停稳时收束状态，同步最终选中索引。
  func finishScrollTracking(at index: Int) {
    guard buttons.indices.contains(index) else { return }
    isTrackingExternalScroll = false
    selectedSegmentIndex = index
    externalProgress = CGFloat(index)
    indicator.transform = .identity
    updateButtonStates(visualIndex: index)
    moveIndicator(to: index, animated: false)
  }

  /// 纵向滚动时的轻收纳态：柔和缩小 5% 并轻收 2pt，保持可点击、不生硬消失。
  func setChromeCompact(_ compact: Bool, animated: Bool) {
    guard compact != isChromeCompact else { return }
    isChromeCompact = compact
    let apply = {
      self.transform = compact
        ? CGAffineTransform(translationX: 0, y: -2).scaledBy(x: 0.95, y: 0.95)
        : .identity
      self.alpha = compact ? 0.92 : 1.0
    }
    guard animated, !TiebaReduceMotion.isEnabled else {
      apply()
      return
    }
    TiebaMotionSpec.snappy(apply)
  }

  private func applyIndicatorForProgress(_ rawProgress: CGFloat) {
    guard buttons.count > 1, let first = buttons.first else { return }
    let segmentWidth = first.frame.width
    guard segmentWidth > 0 else { return }
    let maxIdx = CGFloat(buttons.count - 1)
    // 边缘轻微橡皮筋阻尼，避免滑出胶囊外框。
    let effectiveProgress: CGFloat
    if rawProgress < 0 {
      effectiveProgress = rawProgress * 0.18
    } else if rawProgress > maxIdx {
      effectiveProgress = maxIdx + (rawProgress - maxIdx) * 0.18
    } else {
      effectiveProgress = rawProgress
    }
    let centerX = first.frame.midX + effectiveProgress * segmentWidth
    let height = max(visualFrame.height - Metrics.verticalInset * 2, 0)
    indicator.transform = .identity
    indicator.bounds = CGRect(x: 0, y: 0, width: segmentWidth, height: height)
    indicator.center = CGPoint(x: centerX, y: visualFrame.midY)

    // 中间态（靠近 x.5）轻微横向拉伸 6%，模拟液态玻璃液滴流动感。
    if !TiebaReduceMotion.isEnabled {
      let clamped = min(max(rawProgress, 0), maxIdx)
      let frac = clamped - floor(clamped)
      let stretch = sin(frac * .pi) * 0.06
      if stretch > 0.001 {
        indicator.transform = CGAffineTransform(scaleX: 1 + stretch, y: 1 - stretch * 0.35)
      }
    }
  }

  // MARK: - 装配

  private func setupGlass() {
    glassBackdrop.isUserInteractionEnabled = false
    glassBackdrop.contentView.isUserInteractionEnabled = false
    glassBackdrop.layer.cornerRadius = Metrics.visualHeight / 2
    glassBackdrop.layer.cornerCurve = .continuous
    glassBackdrop.clipsToBounds = true
    updateBorderAppearance()
    addSubview(glassBackdrop)
  }

  private func setupIndicator() {
    indicator.isUserInteractionEnabled = false
    indicator.backgroundColor = TiebaGlassContainerView.tactileSurfaceColor(
      for: .pill,
      traits: traitCollection
    )
    indicator.layer.cornerCurve = .continuous
    indicator.layer.shadowColor = UIColor.black.cgColor
    indicator.layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0.28 : 0.10
    indicator.layer.shadowRadius = 6
    indicator.layer.shadowOffset = CGSize(width: 0, height: 2)
    insertSubview(indicator, aboveSubview: glassBackdrop)
  }

  private func setupButtons() {
    for button in buttons {
      button.addTarget(self, action: #selector(handleButtonTap(_:)), for: .touchUpInside)
      addSubview(button)
    }
  }

  private func setupPanGesture() {
    panGesture.addTarget(self, action: #selector(handlePan(_:)))
    panGesture.delegate = self
    panGesture.cancelsTouchesInView = true
    addGestureRecognizer(panGesture)
  }

  private static func makeButton(title: String, index: Int) -> UIButton {
    var config = UIButton.Configuration.plain()
    config.title = title
    config.image = nil
    config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12)
    config.baseForegroundColor = unselectedTextColor
    config.titleLineBreakMode = .byTruncatingTail
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = Self.segmentFont(weight: .medium)
      return outgoing
    }
    let button = UIButton(type: .system)
    button.configuration = config
    button.tag = index
    button.accessibilityLabel = title
    button.accessibilityHint = "切换动态内容分类"
    button.accessibilityTraits = .button
    button.configurationUpdateHandler = { button in
      button.alpha = button.isHighlighted ? 0.72 : 1
      TiebaLiquidAnimation.press(
        button,
        isPressed: button.isHighlighted,
        animated: TiebaMotionWiring.isPressFeedbackAnimated,
        scale: 0.95
      )
    }
    return button
  }

  private static func segmentFont(weight: UIFont.Weight) -> UIFont {
    // 跟随系统 Dynamic Type + 应用内界面字号；封顶 28pt：AX 档仍明显放大，
    // 但不会把胶囊撑出屏宽导致四段标题尾部截断（大字号下胶囊高度/宽度自适应）。
    let metrics = UIFontMetrics(forTextStyle: .footnote)
    let base = UIFont.systemFont(ofSize: 14 * TiebaTypography.uiScale(), weight: weight)
    return metrics.scaledFont(for: base, maximumPointSize: Metrics.maximumSegmentPointSize)
  }

  // MARK: - Selection

  @objc private func handleButtonTap(_ sender: UIButton) {
    guard buttons.indices.contains(sender.tag) else { return }
    if sender.tag != selectedSegmentIndex {
      TiebaSceneHaptics.fire("segment")
    }
    setSelectedSegmentIndex(sender.tag, animated: true, notify: true)
  }

  private func updateButtonStates(visualIndex: Int) {
    visualHighlightedIndex = visualIndex
    for (index, button) in buttons.enumerated() {
      let isSelected = index == visualIndex
      var config = button.configuration
      config?.baseForegroundColor = isSelected ? .label : Self.unselectedTextColor
      config?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
        var outgoing = incoming
        outgoing.font = Self.segmentFont(weight: isSelected ? .semibold : .medium)
        return outgoing
      }
      button.configuration = config
      var traits = button.accessibilityTraits
      if isSelected {
        traits.insert(.selected)
      } else {
        traits.remove(.selected)
      }
      button.accessibilityTraits = traits
    }
  }

  private func moveIndicator(to index: Int, animated: Bool) {
    guard buttons.indices.contains(index) else { return }
    let targetFrame = indicatorFrame(for: index)
    guard targetFrame.width > 0 else { return }
    let key = Self.indicatorAnimationKey
    indicator.transform = .identity
    if !animated || TiebaReduceMotion.isEnabled {
      indicator.layer.removeAnimation(forKey: key)
      indicator.frame = targetFrame
      return
    }

    let fromX = indicator.layer.presentation()?.position.x ?? indicator.center.x
    indicator.layer.removeAnimation(forKey: key)
    indicator.frame = targetFrame

    let spring = CASpringAnimation(keyPath: "position.x")
    let mass = TiebaMotionSpec.Spring.ios26Mass
    let stiffness = TiebaMotionSpec.Spring.ios26Stiffness
    spring.mass = mass
    spring.stiffness = stiffness
    spring.damping = 2 * sqrt(stiffness * mass) * Metrics.indicatorDampingRatio
    spring.fromValue = fromX
    spring.toValue = targetFrame.midX
    spring.duration = spring.settlingDuration
    spring.isRemovedOnCompletion = true
    TiebaAnimationFrameRate.align(spring, to: self)
    indicator.layer.add(spring, forKey: key)
  }

  // MARK: - 胶囊内直接跟手拖动

  override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
    let velocity = pan.velocity(in: self)
    return abs(velocity.x) > abs(velocity.y)
  }

  @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
    switch gesture.state {
    case .began:
      isTrackingExternalScroll = false
      panStartIndicatorX = indicator.layer.presentation()?.position.x ?? indicator.center.x
      panPreviewIndex = selectedSegmentIndex
      indicator.layer.removeAnimation(forKey: Self.indicatorAnimationKey)
      indicator.transform = .identity
    case .changed:
      guard let first = buttons.first, let last = buttons.last else { return }
      let proposedX = panStartIndicatorX + gesture.translation(in: self).x
      let x = min(max(proposedX, first.frame.midX), last.frame.midX)
      indicator.center = CGPoint(x: x, y: indicator.center.y)
      let preview = nearestIndex(to: x)
      if preview != panPreviewIndex {
        panPreviewIndex = preview
        TiebaSceneHaptics.fire("segment")
        updateButtonStates(visualIndex: preview)
      }
    case .ended:
      let projectedX = indicator.center.x + gesture.velocity(in: self).x * 0.08
      let target = nearestIndex(to: projectedX)
      let previous = selectedSegmentIndex
      selectedSegmentIndex = target
      externalProgress = CGFloat(target)
      updateButtonStates(visualIndex: target)
      moveIndicator(to: target, animated: true)
      if target != previous {
        sendActions(for: .valueChanged)
      }
    case .cancelled, .failed:
      updateButtonStates(visualIndex: selectedSegmentIndex)
      moveIndicator(to: selectedSegmentIndex, animated: true)
    default:
      break
    }
  }

  private func nearestIndex(to x: CGFloat) -> Int {
    guard !buttons.isEmpty else { return 0 }
    var result = 0
    var minDistance = CGFloat.greatestFiniteMagnitude
    for (index, button) in buttons.enumerated() {
      let distance = abs(button.frame.midX - x)
      if distance < minDistance {
        minDistance = distance
        result = index
      }
    }
    return result
  }
}
