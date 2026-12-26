// 动态页顶部分段栏（重构版，按用户修正方案）：
// 纯透明底（与页面同背景）——无轨道填充/无玻璃/无磨砂/无阴影/无悬浮胶囊；
// 选中项 = 品牌色文字 + 底部品牌色短线（指示器平滑横移，仅水平跟手，无液滴形变）；
// 高度固定 44–48pt，始终完整可点击；Dynamic Type 在必要时按段宽安全缩放不裁切。
// 保持原有公开调用 API（applyTheme / setSelectedSegmentIndex / setScrollProgress /
// finishScrollTracking / setChromeCompact / selectedSegmentIndex）完全兼容。
import UIKit

final class TiebaExploreSegmentedControl: UIControl, UIGestureRecognizerDelegate {
  private enum Metrics {
    static let visualHeight: CGFloat = 48
    static let minimumSegmentWidth: CGFloat = 56
    static let minimumHitHeight: CGFloat = 44
    static let maximumSegmentPointSize: CGFloat = 22
    static let minimumTitleScaleFactor: CGFloat = 0.5
    static let indicatorDuration: TimeInterval = 0.20
    static let indicatorWidth: CGFloat = 22
    static let indicatorHeight: CGFloat = 3
    static let indicatorBottomInset: CGFloat = 4
  }

  private static let indicatorAnimationKey = "tieba.explore.segment.slide"

  /// 未选中态文字：中性次级墨色，亮/暗/增强对比下均清晰可读。
  private static let unselectedTextColor = UIColor { trait in
    if trait.accessibilityContrast == .high { return .label }
    return trait.userInterfaceStyle == .dark
      ? UIColor(white: 0.68, alpha: 1)
      : UIColor(red: 0.36, green: 0.36, blue: 0.40, alpha: 1)
  }

  private let buttons: [UIButton]
  /// 选中短线：品牌色，仅一条短指示线，无背景块/无阴影。
  private let indicator = UIView()
  private let panGesture = UIPanGestureRecognizer()
  private(set) var selectedSegmentIndex = 0

  private var lastLayoutSize: CGSize = .zero
  private var panStartIndicatorX: CGFloat = 0
  private var panPreviewIndex = 0
  private var visualHighlightedIndex = 0
  private var isTrackingExternalScroll = false
  private var externalProgress: CGFloat = 0
  private var visualFrame: CGRect = .zero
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
    setupIndicator()
    setupButtons()
    setupPanGesture()
    updateButtonStates(visualIndex: 0)
    applySurfaceColors()
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitAccessibilityContrast.self,
      UITraitUserInterfaceStyle.self,
    ]) { (control: TiebaExploreSegmentedControl, _: UITraitCollection) in
      control.applySurfaceColors()
      control.updateButtonStates(visualIndex: control.visualHighlightedIndex)
      control.invalidateIntrinsicContentSize()
      control.setNeedsLayout()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var intrinsicContentSize: CGSize {
    let widest = buttons.reduce(CGFloat(Metrics.minimumSegmentWidth)) { partial, button in
      max(partial, ceil(button.intrinsicContentSize.width))
    }
    let buttonHeight = buttons.reduce(CGFloat.zero) { partial, button in
      max(partial, button.intrinsicContentSize.height)
    }
    let visualHeight = max(
      Metrics.minimumHitHeight,
      max(Metrics.visualHeight, ceil(buttonHeight) + TiebaDesignSystem.Space.s)
    )
    let width = CGFloat(buttons.count) * widest
    return CGSize(width: ceil(width), height: visualHeight)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let buttonHeight = buttons.reduce(CGFloat.zero) { partial, button in
      max(partial, button.intrinsicContentSize.height)
    }
    let preferred = max(
      Metrics.visualHeight, ceil(buttonHeight) + TiebaDesignSystem.Space.s)
    let visualHeight = min(max(bounds.height, Metrics.minimumHitHeight), max(bounds.height, preferred))
    visualFrame = CGRect(
      x: 0,
      y: max((bounds.height - visualHeight) / 2, 0),
      width: bounds.width,
      height: visualHeight
    )
    guard bounds.width > 0, !buttons.isEmpty else { return }
    let segmentWidth = bounds.width / CGFloat(buttons.count)
    for (index, button) in buttons.enumerated() {
      button.frame = CGRect(
        x: CGFloat(index) * segmentWidth,
        y: 0,
        width: segmentWidth,
        height: bounds.height
      )
      Self.applyTitleScaling(to: button)
    }

    let sizeChanged = lastLayoutSize != bounds.size
    lastLayoutSize = bounds.size
    bringSubviewToFront(indicator)
    if isTrackingExternalScroll {
      applyIndicatorForProgress(externalProgress)
    } else {
      let selectedFrame = indicatorFrame(for: selectedSegmentIndex)
      if sizeChanged {
        indicator.layer.removeAnimation(forKey: Self.indicatorAnimationKey)
        indicator.frame = selectedFrame
      } else if indicator.layer.animation(forKey: Self.indicatorAnimationKey) == nil {
        indicator.frame = selectedFrame
      }
    }
  }

  /// 选中短线：固定宽度居中于当前段、贴近底边（留 4pt 呼吸）。
  private func indicatorFrame(for index: Int) -> CGRect {
    guard buttons.indices.contains(index) else { return .zero }
    let buttonFrame = buttons[index].frame
    let width = min(Metrics.indicatorWidth, max(buttonFrame.width - TiebaDesignSystem.Space.m, 8))
    let y = max(
      visualFrame.maxY - Metrics.indicatorBottomInset - Metrics.indicatorHeight,
      visualFrame.minY)
    return CGRect(
      x: buttonFrame.midX - width / 2,
      y: y,
      width: width,
      height: Metrics.indicatorHeight
    )
  }

  private func applySurfaceColors() {
    backgroundColor = .clear
    indicator.backgroundColor = TiebaHomeAccessibleColor.brandForeground
    indicator.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    indicator.layer.cornerCurve = .continuous
    indicator.layer.shadowOpacity = 0
  }

  // MARK: - 外部入口（签名兼容）

  /// 主题变化：重刷文字/指示器颜色与选中态，不重建按钮。
  func applyTheme() {
    applySurfaceColors()
    updateButtonStates(visualIndex: visualHighlightedIndex)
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
  /// 指示器只做水平位移，不改宽高（无液滴拉伸/压缩）。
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
    updateButtonStates(visualIndex: index)
    moveIndicator(to: index, animated: false)
  }

  /// 兼容旧调用签名：新规范下固定顶部栏不缩放/不变透明/不悬浮，保持终态。
  func setChromeCompact(_ compact: Bool, animated: Bool) {
    transform = .identity
    alpha = 1
  }

  private func applyIndicatorForProgress(_ rawProgress: CGFloat) {
    guard buttons.count > 1, let first = buttons.first else { return }
    let segmentWidth = first.frame.width
    guard segmentWidth > 0 else { return }
    let maxIdx = CGFloat(buttons.count - 1)
    // 边缘轻微阻尼，避免短线滑出栏外（只影响位置）。
    let effectiveProgress: CGFloat
    if rawProgress < 0 {
      effectiveProgress = rawProgress * 0.18
    } else if rawProgress > maxIdx {
      effectiveProgress = maxIdx + (rawProgress - maxIdx) * 0.18
    } else {
      effectiveProgress = rawProgress
    }
    let centerX = first.frame.midX + effectiveProgress * segmentWidth
    let width = min(
      Metrics.indicatorWidth,
      max(segmentWidth - TiebaDesignSystem.Space.m, 8))
    let y = max(
      visualFrame.maxY - Metrics.indicatorBottomInset - Metrics.indicatorHeight,
      visualFrame.minY)
    indicator.frame = CGRect(
      x: centerX - width / 2,
      y: y,
      width: width,
      height: Metrics.indicatorHeight
    )
  }

  // MARK: - 装配

  private func setupIndicator() {
    indicator.isUserInteractionEnabled = false
    indicator.backgroundColor = TiebaHomeAccessibleColor.brandForeground
    indicator.layer.cornerCurve = .continuous
    addSubview(indicator)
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
    config.contentInsets = NSDirectionalEdgeInsets(
      top: 0, leading: TiebaDesignSystem.Space.xs, bottom: 0, trailing: TiebaDesignSystem.Space.xs)
    config.baseForegroundColor = unselectedTextColor
    config.titleLineBreakMode = .byClipping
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
    Self.applyTitleScaling(to: button)
    button.configurationUpdateHandler = { button in
      // 顶部分段栏无缩放/无回弹/无透明度变化：仅文字/指示器状态切换。
      button.alpha = 1
      Self.applyTitleScaling(to: button)
    }
    return button
  }

  /// 单行标题自适应段宽：优先整体缩放而非截断（窄屏/大字号不裁切）。
  private static func applyTitleScaling(to button: UIButton) {
    guard let label = button.titleLabel else { return }
    if !label.adjustsFontSizeToFitWidth { label.adjustsFontSizeToFitWidth = true }
    if label.minimumScaleFactor != Metrics.minimumTitleScaleFactor {
      label.minimumScaleFactor = Metrics.minimumTitleScaleFactor
    }
    if label.numberOfLines != 1 { label.numberOfLines = 1 }
    if label.lineBreakMode != .byClipping { label.lineBreakMode = .byClipping }
  }

  private static func segmentFont(weight: UIFont.Weight) -> UIFont {
    let metrics = UIFontMetrics(forTextStyle: .footnote)
    let base = UIFont.systemFont(
      ofSize: TiebaDesignSystem.Typography.action * TiebaTypography.uiScale(),
      weight: weight
    )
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
      config?.baseForegroundColor = isSelected
        ? TiebaHomeAccessibleColor.brandForeground
        : Self.unselectedTextColor
      config?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
        var outgoing = incoming
        outgoing.font = Self.segmentFont(weight: isSelected ? .semibold : .medium)
        return outgoing
      }
      button.configuration = config
      Self.applyTitleScaling(to: button)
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
    indicator.layer.removeAnimation(forKey: key)
    guard animated, !TiebaReduceMotion.isEnabled, indicator.frame != .zero else {
      indicator.frame = targetFrame
      return
    }
    // 仅水平位移平滑横移 200ms ease-in-out；无弹簧/无缩放拉伸。
    UIView.animate(
      withDuration: Metrics.indicatorDuration,
      delay: 0,
      options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut]
    ) {
      self.indicator.frame = targetFrame
    }
  }

  // MARK: - 栏内直接跟手拖动（仅预览/落位，不拉伸）

  override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
    let velocity = pan.velocity(in: self)
    return abs(velocity.x) > abs(velocity.y)
  }

  @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
    switch pan.state {
    case .began:
      isTrackingExternalScroll = false
      panStartIndicatorX = indicator.center.x
      panPreviewIndex = selectedSegmentIndex
      indicator.layer.removeAnimation(forKey: Self.indicatorAnimationKey)
    case .changed:
      guard let first = buttons.first, let last = buttons.last else { return }
      let proposedX = panStartIndicatorX + pan.translation(in: self).x
      let x = min(max(proposedX, first.frame.midX), last.frame.midX)
      indicator.center = CGPoint(x: x, y: indicator.center.y)
      let preview = nearestIndex(to: x)
      if preview != panPreviewIndex {
        panPreviewIndex = preview
        TiebaSceneHaptics.fire("segment")
        updateButtonStates(visualIndex: preview)
      }
    case .ended:
      let projectedX = indicator.center.x + pan.velocity(in: self).x * 0.08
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
