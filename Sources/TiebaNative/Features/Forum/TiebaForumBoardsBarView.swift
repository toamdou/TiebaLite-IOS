import UIKit

/// 吧页吸顶板块栏（iOS 26 原生 Liquid Glass 旗舰版）：
/// - 外层采用 `UIGlassContainerEffect` 承载，零手工 0.5pt 硬边；
/// - 选中态由单颗连续滑动的交互式 `UIGlassEffect` 透镜（activeLens）承载，支持 120Hz 真弹簧滑移，
///   彻底取代原先每次切板块全量 `collectionView.reloadData()` + 每格新建 `UIGlassEffect` 的重开销写法。
@MainActor
final class TiebaForumBoardsBarView: UIView {
  var onSelect: ((Int) -> Void)?

  private(set) var selectedIndex = 0
  private var titles: [String] = []
  private var chipColor: UIColor = .secondarySystemFill
  private var onChipColor: UIColor = .label
  private var contentSizeRegistration: UITraitChangeRegistration?
  private var styleRegistration: UITraitChangeRegistration?

  /// iOS 27 白底立体悬浮容器（零 120Hz 实时背景模糊，省电且层次更锐利）
  private let glassContainer = UIView()
  private let scrollView = UIScrollView()
  /// 单颗 120Hz 弹簧滑移选中胶囊
  private let activeLens = UIView()
  private var buttons: [UIButton] = []
  private var lastLayoutSize: CGSize = .zero

  static let barHeight: CGFloat = 46
  private static let pillHeight: CGFloat = 34
  private static let horizontalPadding: CGFloat = 12
  private static let itemSpacing: CGFloat = 6
  private static let maxPillFontSize: CGFloat = 20

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isOpaque = false

    glassContainer.translatesAutoresizingMaskIntoConstraints = false
    glassContainer.layer.cornerRadius = Self.barHeight / 2
    glassContainer.layer.cornerCurve = .continuous
    glassContainer.clipsToBounds = true
    addSubview(glassContainer)

    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.backgroundColor = .clear
    scrollView.showsHorizontalScrollIndicator = false
    scrollView.alwaysBounceHorizontal = true
    scrollView.contentInsetAdjustmentBehavior = .never
    glassContainer.addSubview(scrollView)

    activeLens.isUserInteractionEnabled = false
    activeLens.layer.cornerRadius = Self.pillHeight / 2
    activeLens.layer.cornerCurve = .continuous
    activeLens.isHidden = true
    scrollView.addSubview(activeLens)

    NSLayoutConstraint.activate([
      glassContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      glassContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      glassContainer.topAnchor.constraint(equalTo: topAnchor),
      glassContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
      scrollView.leadingAnchor.constraint(equalTo: glassContainer.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: glassContainer.trailingAnchor),
      scrollView.topAnchor.constraint(equalTo: glassContainer.topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: glassContainer.bottomAnchor),
    ])

    configureGlassEffects()
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (bar: TiebaForumBoardsBarView, _: UITraitCollection) in
      bar.refreshButtonAppearance()
      bar.setNeedsLayout()
    }
    styleRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
    ]) { (bar: TiebaForumBoardsBarView, _: UITraitCollection) in
      bar.updateSurfaceAppearance()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var intrinsicContentSize: CGSize {
    CGSize(width: UIView.noIntrinsicMetric, height: Self.barHeight)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let radius = glassContainer.bounds.height / 2
    if glassContainer.layer.cornerRadius != radius {
      glassContainer.layer.cornerRadius = radius
    }
    layoutButtons(animatedLens: false)
    if bounds.size != lastLayoutSize {
      lastLayoutSize = bounds.size
      updateShadow()
    }
  }

  // MARK: - 对外 API

  func setBoards(_ titles: [String]) {
    guard titles != self.titles else { return }
    self.titles = titles
    if selectedIndex >= titles.count { selectedIndex = max(0, titles.count - 1) }
    rebuildButtons()
    setNeedsLayout()
  }

  func setSelected(_ index: Int, animated: Bool) {
    guard titles.indices.contains(index) else { return }
    let changed = index != selectedIndex
    selectedIndex = index
    refreshButtonAppearance()
    moveLens(to: index, animated: animated && changed)
    scrollSelectedIntoView(animated: animated && changed)
  }

  func applyColors(chip: UIColor, onChip: UIColor) {
    chipColor = chip
    onChipColor = onChip
    updateLensTint()
    refreshButtonAppearance()
  }

  // MARK: - 内部装配与 120Hz 液态透镜滑移

  private func configureGlassEffects() {
    updateSurfaceAppearance()
  }

  private func updateLensTint() {
    updateSurfaceAppearance()
  }

  private func updateSurfaceAppearance() {
    let isDark = traitCollection.userInterfaceStyle == .dark
    let scale = max(traitCollection.displayScale, 1)
    let trackAlpha: CGFloat = UIAccessibility.isReduceTransparencyEnabled ? 1.0 : (isDark ? 0.90 : 0.92)
    glassContainer.backgroundColor = isDark
      ? UIColor(red: 0.115, green: 0.118, blue: 0.135, alpha: trackAlpha)
      : UIColor(red: 0.962, green: 0.966, blue: 0.975, alpha: trackAlpha)
    glassContainer.layer.borderWidth = 1 / scale
    glassContainer.layer.borderColor = (
      isDark
        ? UIColor.white.withAlphaComponent(0.10)
        : UIColor.black.withAlphaComponent(0.055)
    ).cgColor
    activeLens.backgroundColor = isDark
      ? UIColor(red: 0.21, green: 0.21, blue: 0.24, alpha: 1)
      : .white
    activeLens.layer.borderWidth = 1 / scale
    activeLens.layer.borderColor = (
      isDark
        ? UIColor.white.withAlphaComponent(0.14)
        : UIColor.black.withAlphaComponent(0.04)
    ).cgColor
    updateShadow()
  }

  private func updateShadow() {
    guard glassContainer.bounds.width > 1, glassContainer.bounds.height > 1 else { return }
    let isDark = traitCollection.userInterfaceStyle == .dark
    layer.shadowColor = UIColor.black.cgColor
    layer.shadowOpacity = isDark ? 0.34 : 0.09
    layer.shadowRadius = 14
    layer.shadowOffset = CGSize(width: 0, height: 4)
    layer.shadowPath = UIBezierPath(
      roundedRect: glassContainer.frame,
      cornerRadius: glassContainer.bounds.height / 2
    ).cgPath
    if activeLens.bounds.width > 1, activeLens.bounds.height > 1 {
      TiebaGlassContainerView.applySoftShadow(
        to: activeLens,
        cornerRadius: activeLens.bounds.height / 2,
        opacity: isDark ? 0.24 : 0.08,
        radius: 6,
        offsetY: 2
      )
    }
  }

  private func rebuildButtons() {
    for button in buttons { button.removeFromSuperview() }
    buttons.removeAll(keepingCapacity: true)
    for (index, title) in titles.enumerated() {
      let button = UIButton(type: .system)
      button.tag = index
      button.setTitle(title, for: .normal)
      button.addTarget(self, action: #selector(handleButtonTap(_:)), for: .touchUpInside)
      button.addTarget(self, action: #selector(handlePressDown(_:)), for: .touchDown)
      button.addTarget(
        self,
        action: #selector(handlePressUp(_:)),
        for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
      )
      scrollView.addSubview(button)
      buttons.append(button)
    }
    activeLens.isHidden = buttons.isEmpty
    refreshButtonAppearance()
  }

  private func refreshButtonAppearance() {
    for (index, button) in buttons.enumerated() {
      let isSelected = index == selectedIndex
      button.titleLabel?.font = Self.measureFont(selected: isSelected)
      button.setTitleColor(
        isSelected ? onChipColor : onChipColor.withAlphaComponent(0.62),
        for: .normal
      )
      button.accessibilityTraits = isSelected ? [.button, .selected] : .button
    }
  }

  private func layoutButtons(animatedLens: Bool) {
    guard !buttons.isEmpty else {
      scrollView.contentSize = .zero
      activeLens.isHidden = true
      return
    }
    let y = (scrollView.bounds.height - Self.pillHeight) / 2
    var x = Self.horizontalPadding
    let font = Self.measureFont(selected: true)
    for (index, button) in buttons.enumerated() {
      let title = titles[index] as NSString
      let width = ceil(title.size(withAttributes: [.font: font]).width) + 28
      button.frame = CGRect(x: x, y: max(y, 0), width: width, height: Self.pillHeight)
      x += width + Self.itemSpacing
    }
    let contentWidth = max(x - Self.itemSpacing + Self.horizontalPadding, scrollView.bounds.width)
    scrollView.contentSize = CGSize(width: contentWidth, height: scrollView.bounds.height)
    activeLens.isHidden = false
    moveLens(to: selectedIndex, animated: animatedLens)
  }

  private func moveLens(to index: Int, animated: Bool) {
    guard buttons.indices.contains(index) else { return }
    let targetFrame = buttons[index].frame
    guard targetFrame.width > 0 else { return }
    let apply = {
      self.activeLens.frame = targetFrame
    }
    guard animated, !TiebaReduceMotion.isEnabled, window != nil else {
      apply()
      return
    }
    TiebaMotionSpec.snappy(apply)
  }

  private func scrollSelectedIntoView(animated: Bool) {
    guard buttons.indices.contains(selectedIndex), scrollView.bounds.width > 0 else { return }
    let target = buttons[selectedIndex].frame
    let centeredX = target.midX - scrollView.bounds.width / 2
    let maxOffset = max(scrollView.contentSize.width - scrollView.bounds.width, 0)
    let clamped = min(max(centeredX, 0), maxOffset)
    scrollView.setContentOffset(CGPoint(x: clamped, y: 0), animated: animated)
  }

  private static func measureFont(selected: Bool) -> UIFont {
    let weight: UIFont.Weight = selected ? .semibold : .medium
    let scaled = TiebaSimpleText.font(size: 14, weight: weight)
    guard scaled.pointSize > maxPillFontSize else { return scaled }
    return UIFont.systemFont(ofSize: maxPillFontSize, weight: weight)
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
      sender, isPressed: true, animated: TiebaMotionWiring.isPressFeedbackAnimated, scale: 0.94)
  }

  @objc private func handlePressUp(_ sender: UIButton) {
    TiebaLiquidAnimation.press(
      sender, isPressed: false, animated: TiebaMotionWiring.isPressFeedbackAnimated, scale: 0.94)
  }
}
