import UIKit

/// 短分区使用原生分段。长标题、较多板块或辅助字号使用横滑列表。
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
  private let segments = UISegmentedControl(items: [])
  private weak var accessory: UIStackView?

  func attachAccessory(_ view: UIStackView) {
    accessory?.removeFromSuperview()
    accessory = view
    view.translatesAutoresizingMaskIntoConstraints = true
    addSubview(view)
    setNeedsLayout()
  }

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
  /// 尾部操作区（排序/分类）约定：右缘 8pt、与横滑区 4pt 分隔。
  static let accessoryTrailingInset: CGFloat = TiebaDesignSystem.Space.s
  static let accessoryGap: CGFloat = TiebaDesignSystem.Space.xs

  /// 当前字体档下的栏高（默认字号 32 + 12 = 44）。
  var preferredHeight: CGFloat {
    max(Self.barHeight, max(currentPillHeight(), segments.intrinsicContentSize.height) + 12)
  }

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
    segments.isHidden = true
    segments.addTarget(self, action: #selector(handleSegment), for: .valueChanged)
    addSubview(segments)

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

  // 保持系统分段固有高度，纵向命中区扩至整栏。
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let hit = super.hitTest(point, with: event)
    guard hit === self, !segments.isHidden,
          point.x >= segments.frame.minX, point.x <= segments.frame.maxX else { return hit }
    return segments
  }

  /// 系统字号/应用字号变化后重算字体与自适应高度（宿主同步刷新吸顶栏高度）。
  func refreshForContentSizeChange() {
    needsScrollSelectedIntoView = true
    refreshSegmentTypography()
    refreshButtonAppearance(animated: false)
    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let thickness = TiebaForumSurface.hairlineThickness(displayScale: traitCollection.displayScale)
    let inset = TiebaDesignSystem.Space.m
    // 尾部操作区（排序/分类）按真实约束尺寸让位：旧实现用「每项 min(88, …)」
    // 估算且 scrollView 尾端与 accessory 左缘重叠 4pt，箭头直接压在最后一级
    // 板块文字上。这里先量 accessory，再给它保留独立右缘命中区与 4pt 间隙。
    var selectionMaxX = bounds.width
    if let accessory, !accessory.isHidden {
      let fitting = accessory.systemLayoutSizeFitting(
        CGSize(width: max(bounds.width, 1), height: bounds.height),
        withHorizontalFittingPriority: .fittingSizeLevel,
        verticalFittingPriority: .required
      )
      let maxAccessoryWidth = max(44, bounds.width * 0.55)
      let accessoryWidth = min(max(44, ceil(fitting.width)), maxAccessoryWidth)
      let accessoryHeight = min(max(44, ceil(fitting.height)), bounds.height)
      let accessoryX = bounds.width - Self.accessoryTrailingInset - accessoryWidth
      accessory.frame = CGRect(
        x: accessoryX,
        y: (bounds.height - accessoryHeight) / 2,
        width: accessoryWidth,
        height: accessoryHeight
      )
      selectionMaxX = max(0, accessoryX - Self.accessoryGap)
    }
    scrollView.frame = CGRect(x: 0, y: 0, width: selectionMaxX, height: bounds.height)
    hairline.backgroundColor = TiebaForumSurface.hairlineColor
    hairline.frame = CGRect(
      x: inset,
      y: max(bounds.height - thickness, 0),
      width: max(bounds.width - inset * 2, 0),
      height: thickness
    )
    let available = max(0, scrollView.bounds.width - inset * 2)
    let size = segments.intrinsicContentSize
    let useSegments = (2...5).contains(titles.count)
      && !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      && size.width <= available
    segments.isHidden = !useSegments
    scrollView.isHidden = useSegments
    if useSegments {
      let height = min(max(size.height, 32), bounds.height)
      segments.frame = CGRect(
        x: inset,
        y: (bounds.height - height) / 2,
        width: available,
        height: height
      )
      needsScrollSelectedIntoView = true
      return
    }
    layoutButtons()
    let sizeChanged = scrollView.bounds.size != lastLayoutSize
    if sizeChanged || needsScrollSelectedIntoView {
      if scrollView.bounds.width > 0 { needsScrollSelectedIntoView = false }
      scrollSelectedIntoView(animated: false)
    }
    if sizeChanged { lastLayoutSize = scrollView.bounds.size }
  }

  // MARK: - 对外 API

  func setBoards(_ titles: [String]) {
    guard titles != self.titles else { return }
    self.titles = titles
    if selectedIndex >= titles.count { selectedIndex = max(0, titles.count - 1) }
    segments.removeAllSegments()
    if (2...5).contains(titles.count) {
      for (index, title) in titles.enumerated() {
        segments.insertSegment(withTitle: title, at: index, animated: false)
      }
    }
    refreshSegmentTypography()
    invalidateIntrinsicContentSize()
    rebuildButtons()
    needsScrollSelectedIntoView = true
    setNeedsLayout()
  }

  private func refreshSegmentTypography() {
    let font = TiebaSimpleText.cappedFont(
      size: TiebaDesignSystem.Typography.footnote, weight: .semibold, maximumPointSize: 18)
    segments.setTitleTextAttributes([.font: font], for: .normal)
    segments.setTitleTextAttributes([.font: font], for: .selected)
    segments.apportionsSegmentWidthsByContent = true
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
    if selectedIndex < segments.numberOfSegments { segments.selectedSegmentIndex = selectedIndex }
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
    let textWidths: [CGFloat] = titles.map {
      ceil(($0 as NSString).size(withAttributes: [.font: font]).width)
    }
    let available = max(scrollView.bounds.width - Self.contentInset * 2, 0)
    // 尽量收紧胶囊左右内边距与间距把 4–5 个分区一次排全；只有窄屏/AX 才横滑。
    let candidates: [(padding: CGFloat, spacing: CGFloat)] = [
      (Self.pillHorizontalPadding, Self.itemSpacing),
      (10, 6), (8, 4), (6, 4), (4, 2),
    ]
    var chosen = candidates[0]
    for candidate in candidates {
      let widths = textWidths.map { max(44, $0 + candidate.padding * 2) }
      let total = widths.reduce(0, +)
        + candidate.spacing * CGFloat(max(textWidths.count - 1, 0))
      if total <= available {
        chosen = candidate
        break
      }
    }
    let padding = chosen.padding
    let spacing = chosen.spacing
    let widths = textWidths.map { max(44, $0 + padding * 2) }
    let totalContent = widths.reduce(0, +) + spacing * CGFloat(max(widths.count - 1, 0))
    // 能一次排全时居中（或左对齐到页面栅格）；排不全时保持左栅格 + 可横滑。
    let fits = totalContent <= available
    NSLog("[BoardsDebug] bounds=%@ scroll=%@ avail=%.1f access=%@ widths=%@ pad=%.1f spacing=%.1f total=%.1f fits=%d", NSCoder.string(for: bounds), NSCoder.string(for: scrollView.frame), available, accessory.map { NSCoder.string(for: $0.frame) } ?? "nil", textWidths.map { String(format: "%.1f", $0) }.joined(separator: ","), padding, spacing, totalContent, fits ? 1 : 0)
    var x: CGFloat = fits ? Self.contentInset + max((available - totalContent) / 2, 0) : Self.contentInset
    for (index, button) in buttons.enumerated() {
      let width = widths.indices.contains(index) ? widths[index] : 44
      button.frame = CGRect(x: x, y: y, width: width, height: pillHeight)
      x += width + spacing
    }
    let contentRight = (buttons.last?.frame.maxX ?? Self.contentInset) + Self.contentInset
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
    return TiebaSimpleText.cappedFont(
      size: TiebaDesignSystem.Typography.action,
      weight: weight,
      maximumPointSize: maxPillFontSize,
      textStyle: .footnote
    )
  }

  @objc private func handleSegment() { selectBoard(segments.selectedSegmentIndex) }

  @objc private func handleButtonTap(_ sender: UIButton) { selectBoard(sender.tag) }

  private func selectBoard(_ index: Int) {
    guard titles.indices.contains(index), index != selectedIndex else { return }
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
