import UIKit

/// 吧页吸顶板块栏（二级导航）：
/// - 透明背景、无独立 track / 玻璃胶囊 / 阴影，吸顶后与页面背景完全融合；
/// - 选中项 = 浅品牌色底 + 品牌文字；未选中 = 中性次级文字；
/// - 横向可滚动，栏高 44（Dynamic Type 自适应），命中区 ≥44；
/// - 底部 1px 细分割线把吸顶栏与帖子流分开；
/// - 保留 `setBoards / setSelected / applyColors / onSelect` 既有调用契约。
@MainActor
final class TiebaForumBoardsBarView: UIView {
  var onSelect: ((Int) -> Void)?

  private(set) var selectedIndex = 0
  private var titles: [String] = []
  private var onChipColor: UIColor = TiebaChromeTheme.current.unselectedControl
  private var accentColor: UIColor = TiebaChromeTheme.current.tint
  private var contentSizeRegistration: UITraitChangeRegistration?
  private var styleRegistration: UITraitChangeRegistration?

  private let scrollView = UIScrollView()
  private let hairline = UIView()
  private var buttons: [TiebaForumHitTargetButton] = []
  private var lastLayoutSize: CGSize = .zero
  private var needsScrollSelectedIntoView = true

  /// 默认字号档下的栏高（44pt 命中高度）；实际高度随 Dynamic Type 自适应。
  static let barHeight: CGFloat = 44
  private static let minimumPillHeight: CGFloat = 32
  private static let contentInset: CGFloat = TiebaDesignSystem.Space.m
  private static let pillHorizontalPadding: CGFloat = 12
  private static let itemSpacing: CGFloat = 8
  private static let maxPillFontSize: CGFloat = 24

  /// 当前字体档下的栏高（默认字号 32 + 12 = 44）。
  var preferredHeight: CGFloat { max(Self.barHeight, currentPillHeight() + 12) }

  private func currentPillHeight() -> CGFloat {
    let font = Self.measureFont(selected: true)
    return max(Self.minimumPillHeight, ceil(font.lineHeight) + 10)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isOpaque = false

    scrollView.backgroundColor = .clear
    scrollView.showsHorizontalScrollIndicator = false
    scrollView.showsVerticalScrollIndicator = false
    scrollView.alwaysBounceVertical = false
    scrollView.alwaysBounceHorizontal = false
    scrollView.contentInsetAdjustmentBehavior = .never
    scrollView.isDirectionalLockEnabled = true
    addSubview(scrollView)

    hairline.isUserInteractionEnabled = false
    hairline.backgroundColor = TiebaForumSurface.hairlineColor
    addSubview(hairline)

    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (bar: TiebaForumBoardsBarView, _: UITraitCollection) in
      bar.refreshForContentSizeChange()
    }
    styleRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self,
    ]) { (bar: TiebaForumBoardsBarView, _: UITraitCollection) in
      bar.updateSurfaceAppearance()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var intrinsicContentSize: CGSize {
    CGSize(width: UIView.noIntrinsicMetric, height: preferredHeight)
  }

  /// 系统字号/应用字号变化后重算字体与自适应高度（宿主同步刷新吸顶栏高度）。
  func refreshForContentSizeChange() {
    needsScrollSelectedIntoView = true
    refreshButtonAppearance(animated: false)
    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let thickness = TiebaForumSurface.hairlineThickness(displayScale: traitCollection.displayScale)
    let inset = TiebaDesignSystem.Space.m
    scrollView.frame = bounds
    hairline.backgroundColor = TiebaForumSurface.hairlineColor
    hairline.frame = CGRect(
      x: inset,
      y: max(bounds.height - thickness, 0),
      width: max(bounds.width - inset * 2, 0),
      height: thickness
    )
    layoutButtons()
    let sizeChanged = bounds.size != lastLayoutSize
    if sizeChanged || needsScrollSelectedIntoView {
      if scrollView.bounds.width > 0 { needsScrollSelectedIntoView = false }
      scrollSelectedIntoView(animated: false)
    }
    if sizeChanged { lastLayoutSize = bounds.size }
  }

  // MARK: - 对外 API

  func setBoards(_ titles: [String]) {
    guard titles != self.titles else { return }
    self.titles = titles
    if selectedIndex >= titles.count { selectedIndex = max(0, titles.count - 1) }
    rebuildButtons()
    needsScrollSelectedIntoView = true
    setNeedsLayout()
  }

  func setSelected(_ index: Int, animated: Bool) {
    guard titles.indices.contains(index) else { return }
    let changed = index != selectedIndex
    guard changed else { return }
    selectedIndex = index
    refreshButtonAppearance(animated: animated)
    scrollSelectedIntoView(animated: animated)
  }

  func applyColors(chip: UIColor, onChip: UIColor, accent: UIColor) {
    _ = chip
    onChipColor = onChip
    accentColor = accent
    updateSurfaceAppearance()
  }

  // MARK: - 内部装配

  private func updateSurfaceAppearance() {
    hairline.backgroundColor = TiebaForumSurface.hairlineColor
    refreshButtonAppearance(animated: false)
  }

  private func rebuildButtons() {
    for button in buttons { button.removeFromSuperview() }
    buttons.removeAll(keepingCapacity: true)
    for (index, title) in titles.enumerated() {
      let button = TiebaForumHitTargetButton(type: .system)
      button.tag = index
      button.setTitle(title, for: .normal)
      button.titleLabel?.numberOfLines = 1
      button.titleLabel?.lineBreakMode = .byTruncatingTail
      button.addTarget(self, action: #selector(handleButtonTap(_:)), for: .touchUpInside)
      button.addTarget(self, action: #selector(handlePressDown(_:)), for: .touchDown)
      button.addTarget(
        self,
        action: #selector(handlePressUp(_:)),
        for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
      )
      button.layer.cornerRadius = TiebaDesignSystem.Radius.micro
      button.layer.cornerCurve = .continuous
      scrollView.addSubview(button)
      buttons.append(button)
    }
    refreshButtonAppearance(animated: false)
  }

  private func refreshButtonAppearance(animated: Bool) {
    let apply = {
      let selectedFill = TiebaChromeTheme.current.selectedBackground
      for (index, button) in self.buttons.enumerated() {
        let isSelected = index == self.selectedIndex
        button.titleLabel?.font = Self.measureFont(selected: isSelected)
        button.setTitleColor(isSelected ? self.accentColor : self.onChipColor, for: .normal)
        button.backgroundColor = isSelected ? selectedFill : .clear
        button.accessibilityTraits = isSelected ? [.button, .selected] : .button
      }
    }
    guard animated, !TiebaReduceMotion.isEnabled, TiebaMotionWiring.allowsDecorativeMotion,
      window != nil
    else {
      UIView.performWithoutAnimation(apply)
      return
    }
    UIView.animate(
      withDuration: TiebaAnimationDuration.fastFade,
      delay: 0,
      options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction],
      animations: apply
    )
  }

  private func layoutButtons() {
    guard !buttons.isEmpty else {
      scrollView.contentSize = .zero
      return
    }
    let pillHeight = currentPillHeight()
    let y = max((bounds.height - pillHeight) / 2, 0)
    let font = Self.measureFont(selected: true)
    var x: CGFloat = Self.contentInset
    for (index, button) in buttons.enumerated() {
      let title = titles[index] as NSString
      let textWidth = ceil(title.size(withAttributes: [.font: font]).width)
      let width = max(textWidth + Self.pillHorizontalPadding * 2, 44)
      button.frame = CGRect(x: x, y: y, width: width, height: pillHeight)
      x += width + Self.itemSpacing
    }
    let contentRight = buttons.isEmpty ? 0 : x - Self.itemSpacing + Self.contentInset
    let contentWidth = max(contentRight, scrollView.bounds.width)
    scrollView.contentSize = CGSize(width: contentWidth, height: scrollView.bounds.height)
  }

  private func scrollSelectedIntoView(animated: Bool) {
    guard buttons.indices.contains(selectedIndex), scrollView.bounds.width > 0 else { return }
    let target = buttons[selectedIndex].frame
    let centeredX = target.midX - scrollView.bounds.width / 2
    let maxOffset = max(scrollView.contentSize.width - scrollView.bounds.width, 0)
    let clamped = min(max(centeredX, 0), maxOffset)
    scrollView.setContentOffset(
      CGPoint(x: clamped, y: 0),
      animated: animated && !TiebaReduceMotion.isEnabled
    )
  }

  private static func measureFont(selected: Bool) -> UIFont {
    let weight: UIFont.Weight = selected ? .semibold : .medium
    let base = TiebaSimpleText.font(size: TiebaDesignSystem.Typography.action, weight: weight)
    let resolved = UIFontMetrics(forTextStyle: .footnote).scaledFont(
      for: base,
      maximumPointSize: max(maxPillFontSize, base.pointSize)
    )
    return resolved
  }

  @objc private func handleButtonTap(_ sender: UIButton) {
    let index = sender.tag
    guard index != selectedIndex else { return }
    TiebaSceneHaptics.fire("segment")
    setSelected(index, animated: true)
    onSelect?(index)
  }

  @objc private func handlePressDown(_ sender: UIButton) {
    TiebaLiquidAnimation.press(
      sender, isPressed: true, animated: TiebaMotionWiring.isPressFeedbackAnimated, scale: 0.97)
  }

  @objc private func handlePressUp(_ sender: UIButton) {
    TiebaLiquidAnimation.press(
      sender, isPressed: false, animated: TiebaMotionWiring.isPressFeedbackAnimated, scale: 0.97)
  }
}
