import UIKit

/// 吧页吸顶板块栏（iOS 26 原生 Liquid Glass 旗舰版）：
/// - 外层采用 `UIGlassContainerEffect` 承载，零手工 0.5pt 硬边；
/// - 选中态由单颗连续滑动的交互式 `UIGlassEffect` 透镜（activeLens）承载，支持 120Hz 真弹簧滑移，
///   彻底取代原先每次切板块全量 `collectionView.reloadData()` + 每格新建 `UIGlassEffect` 的重开销写法。
/// 板块栏内部滚动视图：渐变遮罩必须随自身 bounds 更新。
/// 外层栏的 layoutSubviews 往往早于嵌套在 UIVisualEffectView.contentView 里的
/// scrollView 完成首次布局，在栏里写一次 mask.frame 会永久停在 .zero 把整栏内容遮没。
private final class TiebaForumBoardsScrollView: UIScrollView {
  let edgeFadeLayer = CAGradientLayer()
  private var appliedFade = ""
  private var lastLayoutSize: CGSize = .zero
  /// 嵌套在 UIVisualEffectView.contentView 里：本视图 bounds 往往晚于外层栏布局就位，
  /// 尺寸变化时回调外层重排胶囊/选中项，避免首次布局/旋屏仍按旧宽高摆放。
  var onLayoutSizeChange: ((CGSize) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    edgeFadeLayer.colors = [
      UIColor.clear.cgColor,
      UIColor.black.cgColor,
      UIColor.black.cgColor,
      UIColor.clear.cgColor,
    ]
    edgeFadeLayer.locations = [0, 0.05, 0.95, 1]
    edgeFadeLayer.startPoint = CGPoint(x: 0, y: 0.5)
    edgeFadeLayer.endPoint = CGPoint(x: 1, y: 0.5)
    layer.mask = edgeFadeLayer
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var contentOffset: CGPoint {
    didSet {
      if oldValue.x != contentOffset.x { updateEdgeFade() }
    }
  }

  /// 只淡化真正被裁掉的一侧：停在最左时首颗胶囊保持完全不透明（此前固定 5%
  /// 左遮罩会把「最新」选中胶囊左缘洗淡）；滚到最右时右侧也恢复实色。
  func updateEdgeFade() {
    let width = bounds.width
    guard width > 1 else { return }
    let maxOffset = max(contentSize.width - width, 0)
    let atStart = contentOffset.x <= 0.5
    let atEnd = contentOffset.x >= maxOffset - 0.5
    let hasOverflow = maxOffset > 0.5
    let key = "\(atStart)|\(atEnd)|\(hasOverflow)"
    guard key != appliedFade else { return }
    appliedFade = key
    let solid = UIColor.black.cgColor
    let clear = UIColor.clear.cgColor
    let colors: [CGColor]
    let locations: [NSNumber]
    if !hasOverflow || (atStart && atEnd) {
      colors = [solid, solid, solid, solid]
      locations = [0, 0, 1, 1]
    } else if atStart {
      colors = [solid, solid, solid, clear]
      locations = [0, 0, 0.95, 1]
    } else if atEnd {
      colors = [clear, solid, solid, solid]
      locations = [0, 0.05, 1, 1]
    } else {
      colors = [clear, solid, solid, clear]
      locations = [0, 0.05, 0.95, 1]
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    edgeFadeLayer.colors = colors
    edgeFadeLayer.locations = locations
    CATransaction.commit()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if edgeFadeLayer.frame != bounds {
      edgeFadeLayer.frame = bounds
    }
    CATransaction.commit()
    updateEdgeFade()
    if bounds.size != lastLayoutSize {
      lastLayoutSize = bounds.size
      onLayoutSizeChange?(bounds.size)
    }
  }
}

@MainActor
final class TiebaForumBoardsBarView: UIView {
  var onSelect: ((Int) -> Void)?

  private(set) var selectedIndex = 0
  private var titles: [String] = []
  private var chipColor: UIColor = .secondarySystemFill
  private var onChipColor: UIColor = .label
  private var contentSizeRegistration: UITraitChangeRegistration?
  private var styleRegistration: UITraitChangeRegistration?

  /// 悬浮胶囊宿主：iOS 26+ 内嵌真实系统交互玻璃；17–25 / 降低透明度走不透明兜底。
  private let glassContainer = UIView()
  private let scrollView = TiebaForumBoardsScrollView()
  /// 单颗 120Hz 弹簧滑移选中胶囊
  private let activeLens = UIView()
  /// iOS 26+ 真实系统玻璃（makeEffect(clear: interactive: true)）；其它系统为 nil。
  private var glassEffectView: UIVisualEffectView?
  /// 系统玻璃材质本体：运行时开启「降低透明度」时临时摘掉 effect（内容视图仍可见），
  /// 关闭后原样装回，避免整个 contentHost（滚动胶囊）跟着 effectView 被隐藏。
  private let storedGlassEffect: UIVisualEffect?
  /// 选中透镜玻璃（iOS 26+）；与 activeLens 同尺寸，跟随其 frame。
  private var activeLensGlass: UIVisualEffectView?
  private let usesSystemGlass: Bool
  private static let lensShadowAnimationKey = "tieba.forumboards.lens.shadowPath"
  private var buttons: [UIButton] = []
  private var lastLayoutSize: CGSize = .zero
  private var needsScrollSelectedIntoView = true

  /// 默认字号档下的栏高（保持既有布局口径）；实际高度随 Dynamic Type 自适应。
  static let barHeight: CGFloat = 46
  private static let minimumPillHeight: CGFloat = 34
  private static let horizontalPadding: CGFloat = 12
  private static let itemSpacing: CGFloat = 6
  /// UIFontMetrics 缩放上限：超过后不再放大字号，由胶囊/栏高自适应承接。
  private static let maxPillFontSize: CGFloat = 28
  private static let verticalBarPadding: CGFloat = 12

  /// 当前字体档下的胶囊/栏高（默认字号时 = 34 / 46）。
  var preferredHeight: CGFloat { currentPillHeight() + Self.verticalBarPadding }

  private func currentPillHeight() -> CGFloat {
    let font = Self.measureFont(selected: true)
    return max(Self.minimumPillHeight, ceil(font.lineHeight) + 14)
  }

  override init(frame: CGRect) {
    // 真实系统交互玻璃仅在 iOS 26+ 且未开启「降低透明度」时启用：
    // makeEffect 在降低透明度下会返回 effect == nil 的实心兜底，这里据此判定，
    // 不再在调用方直接读 UIAccessibility（统一收敛到 TiebaGlassContainerView）。
    let systemGlassView: UIVisualEffectView?
    let systemGlassEffect: UIVisualEffect?
    if #available(iOS 26.0, *) {
      let candidate = TiebaGlassContainerView.makeEffect(
        tint: nil,
        clear: true,
        interactive: true
      )
      systemGlassView = candidate.effect == nil ? nil : candidate
      systemGlassEffect = candidate.effect
    } else {
      systemGlassView = nil
      systemGlassEffect = nil
    }
    usesSystemGlass = systemGlassView != nil
    storedGlassEffect = systemGlassEffect
    super.init(frame: frame)
    backgroundColor = .clear
    isOpaque = false

    glassContainer.translatesAutoresizingMaskIntoConstraints = false
    glassContainer.layer.cornerRadius = Self.barHeight / 2
    glassContainer.layer.cornerCurve = .continuous
    glassContainer.clipsToBounds = true
    addSubview(glassContainer)

    // 内容承载：真实系统玻璃模式下挂在 effectView.contentView（交互玻璃需触摸
    // 落在材质视图子树内才会产生系统光学响应）；兜底模式直接挂 glassContainer。
    let contentHost: UIView
    if let effectView = systemGlassView {
      effectView.translatesAutoresizingMaskIntoConstraints = false
      glassContainer.addSubview(effectView)
      NSLayoutConstraint.activate([
        effectView.leadingAnchor.constraint(equalTo: glassContainer.leadingAnchor),
        effectView.trailingAnchor.constraint(equalTo: glassContainer.trailingAnchor),
        effectView.topAnchor.constraint(equalTo: glassContainer.topAnchor),
        effectView.bottomAnchor.constraint(equalTo: glassContainer.bottomAnchor),
      ])
      glassEffectView = effectView
      contentHost = effectView.contentView
    } else {
      contentHost = glassContainer
    }

    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.backgroundColor = .clear
    scrollView.showsHorizontalScrollIndicator = false
    scrollView.alwaysBounceHorizontal = true
    scrollView.contentInsetAdjustmentBehavior = .never
    contentHost.addSubview(scrollView)
    scrollView.onLayoutSizeChange = { [weak self] _ in
      guard let self else { return }
      self.layoutButtons(animatedLens: false)
      self.needsScrollSelectedIntoView = false
      self.scrollSelectedIntoView(animated: false)
    }

    activeLens.isUserInteractionEnabled = false
    activeLens.layer.cornerRadius = Self.minimumPillHeight / 2
    activeLens.layer.cornerCurve = .continuous
    activeLens.isHidden = true
    scrollView.addSubview(activeLens)
    if usesSystemGlass, #available(iOS 26.0, *) {
      let lensGlass = TiebaGlassContainerView.makeEffect(
        tint: nil,
        clear: true,
        interactive: false
      )
      lensGlass.isUserInteractionEnabled = false
      lensGlass.layer.cornerRadius = Self.minimumPillHeight / 2
      lensGlass.layer.cornerCurve = .continuous
      lensGlass.clipsToBounds = true
      lensGlass.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      activeLens.addSubview(lensGlass)
      activeLensGlass = lensGlass
    }

    // 宽屏（iPad/横屏）下与 700pt 内容列同宽并在列内居中，避免通栏拉伸成一条
    // 超长玻璃胶囊；窄屏仍铺到左右各留 12pt。
    let fillWidth = glassContainer.widthAnchor.constraint(equalTo: widthAnchor, constant: -24)
    fillWidth.priority = .defaultHigh
    NSLayoutConstraint.activate([
      glassContainer.centerXAnchor.constraint(equalTo: centerXAnchor),
      glassContainer.widthAnchor.constraint(
        lessThanOrEqualToConstant: max(TiebaLayout.maxContentWidth - 24, 1)
      ),
      glassContainer.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
      glassContainer.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
      fillWidth,
      glassContainer.topAnchor.constraint(equalTo: topAnchor),
      glassContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
      scrollView.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
      scrollView.topAnchor.constraint(equalTo: contentHost.topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
    ])

    configureGlassEffects()
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (bar: TiebaForumBoardsBarView, _: UITraitCollection) in
      bar.refreshForContentSizeChange()
    }
    styleRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
    ]) { (bar: TiebaForumBoardsBarView, _: UITraitCollection) in
      bar.updateSurfaceAppearance()
    }
    // 控制中心/设置里实时切换「降低透明度」不触发 trait 变化：
    // 系统玻璃要当场退回不透明兜底（与 FloatingBar 同口径），关闭后再装回玻璃。
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleReduceTransparencyChange),
      name: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
      object: nil
    )
  }

  @objc private func handleReduceTransparencyChange() {
    updateSurfaceAppearance()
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
    refreshButtonAppearance()
    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let radius = glassContainer.bounds.height / 2
    if glassContainer.layer.cornerRadius != radius {
      glassContainer.layer.cornerRadius = radius
    }
    layoutButtons(animatedLens: false)
    let sizeChanged = bounds.size != lastLayoutSize
    if sizeChanged || needsScrollSelectedIntoView {
      if scrollView.bounds.width > 0 { needsScrollSelectedIntoView = false }
      scrollSelectedIntoView(animated: false)
    }
    if sizeChanged {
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
    needsScrollSelectedIntoView = true
    setNeedsLayout()
  }

  func setSelected(_ index: Int, animated: Bool) {
    guard titles.indices.contains(index) else { return }
    let changed = index != selectedIndex
    // 切板/横滑落位会重复回写同一个选中项：无变化时直接返回，不能重放
    // scrollSelectedIntoView(animated:false) 把正在进行的透镜/滚动动画打断。
    guard changed else { return }
    selectedIndex = index
    refreshButtonAppearance()
    moveLens(to: index, animated: animated)
    scrollSelectedIntoView(animated: animated)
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
    let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
    // 降低透明度：保留 contentView 里的滚动内容，只摘掉玻璃材质，避免整块胶囊消失。
    // 仅状态真正切换时改 effect：本方法在选板/取色时也会高频调用，重复赋同值会重置玻璃。
    if let glassEffectView, (glassEffectView.effect == nil) != reduceTransparency {
      glassEffectView.effect = reduceTransparency ? nil : storedGlassEffect
    }
    if glassEffectView != nil, !reduceTransparency {
      // iOS 26+ 真实系统交互玻璃：材质自带底色/边缘光学，不再叠不透明底与手写描边。
      glassContainer.backgroundColor = .clear
      glassContainer.layer.borderWidth = 0
      glassContainer.layer.borderColor = nil
      activeLens.backgroundColor = .clear
      activeLens.layer.borderWidth = 0
      activeLens.layer.borderColor = nil
      activeLensGlass?.isHidden = false
      // 纯透明玻璃在亮底上边界很淡：给选中透镜补一圈极细高光描边，
      // 保证「当前板块」胶囊始终可辨。
      activeLensGlass?.layer.borderWidth = 1 / scale
      activeLensGlass?.layer.borderColor = (
        isDark
          ? UIColor.white.withAlphaComponent(0.18)
          : UIColor.black.withAlphaComponent(0.08)
      ).cgColor
    } else {
      // iOS 17–25 / 降低透明度：不透明兜底（恒 alpha 1）。浅色底槽比页面底色
      // 略深一档，白色选中透镜才看得出边界（原 #F5F6F9 上白胶囊几乎隐形）。
      glassContainer.backgroundColor = isDark
        ? UIColor(red: 0.115, green: 0.118, blue: 0.135, alpha: 1)
        : UIColor(red: 0.914, green: 0.922, blue: 0.941, alpha: 1)
      glassContainer.layer.borderWidth = 1 / scale
      glassContainer.layer.borderColor = (
        isDark
          ? UIColor.white.withAlphaComponent(0.10)
          : UIColor.black.withAlphaComponent(0.055)
      ).cgColor
      activeLens.backgroundColor = isDark
        ? UIColor(red: 0.225, green: 0.225, blue: 0.255, alpha: 1)
        : .white
      activeLens.layer.borderWidth = 1 / scale
      activeLens.layer.borderColor = (
        isDark
          ? UIColor.white.withAlphaComponent(0.18)
          : UIColor.black.withAlphaComponent(0.08)
      ).cgColor
      activeLensGlass?.isHidden = true
    }
    // 未选中态带 alpha 的 label 需随 trait 重解析，避免深浅切换后残留旧对比度。
    refreshButtonAppearance()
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
      let button = TiebaForumHitTargetButton(type: .system)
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
        isSelected ? onChipColor : onChipColor.withAlphaComponent(0.68),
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
    let pillHeight = currentPillHeight()
    let pillRadius = pillHeight / 2
    if activeLens.layer.cornerRadius != pillRadius {
      activeLens.layer.cornerRadius = pillRadius
      activeLensGlass?.layer.cornerRadius = pillRadius
    }
    let y = (scrollView.bounds.height - pillHeight) / 2
    var x = Self.horizontalPadding
    let font = Self.measureFont(selected: true)
    for (index, button) in buttons.enumerated() {
      let title = titles[index] as NSString
      let width = ceil(title.size(withAttributes: [.font: font]).width) + 28
      button.frame = CGRect(x: x, y: max(y, 0), width: width, height: pillHeight)
      x += width + Self.itemSpacing
    }
    let contentWidth = max(x - Self.itemSpacing + Self.horizontalPadding, scrollView.bounds.width)
    scrollView.contentSize = CGSize(width: contentWidth, height: scrollView.bounds.height)
    scrollView.updateEdgeFade()
    activeLens.isHidden = false
    moveLens(to: selectedIndex, animated: animatedLens)
  }

  private func moveLens(to index: Int, animated: Bool) {
    guard buttons.indices.contains(index) else { return }
    let targetFrame = buttons[index].frame
    guard targetFrame.width > 0 else { return }
    let targetPath = UIBezierPath(
      roundedRect: CGRect(origin: .zero, size: targetFrame.size),
      cornerRadius: targetFrame.height / 2
    ).cgPath
    let apply = {
      self.activeLens.frame = targetFrame
      self.activeLensGlass?.frame = CGRect(origin: .zero, size: targetFrame.size)
      self.activeLens.layer.shadowPath = targetPath
    }
    guard animated, !TiebaReduceMotion.isEnabled, window != nil else {
      activeLens.layer.removeAnimation(forKey: Self.lensShadowAnimationKey)
      // UIView 弹簧挂在 activeLens 的 frame/bounds 上；只摘 shadowPath 不清这些动画，
      // 切板/横滑落位叠在滑动中会让透镜继续滑向旧位置再跳回。整体清掉再定终值。
      activeLens.layer.removeAllAnimations()
      activeLensGlass?.layer.removeAllAnimations()
      UIView.performWithoutAnimation { apply() }
      return
    }
    let fromPath = activeLens.layer.presentation()?.shadowPath ?? activeLens.layer.shadowPath
    activeLens.layer.removeAnimation(forKey: Self.lensShadowAnimationKey)
    TiebaMotionSpec.snappy(apply)
    if let fromPath {
      // UIView 弹簧不会自动插值 CALayer.shadowPath：显式同拍补一条，避免滑动中
      // 阴影形状跳变/滞留在旧按钮宽度。
      let shadowAnimation = CABasicAnimation(keyPath: "shadowPath")
      shadowAnimation.fromValue = fromPath
      shadowAnimation.toValue = targetPath
      shadowAnimation.duration = TiebaMotionSpec.snappyDuration
      shadowAnimation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      TiebaAnimationFrameRate.align(shadowAnimation, to: activeLens)
      activeLens.layer.add(shadowAnimation, forKey: Self.lensShadowAnimationKey)
    }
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
    // 应用内界面字号倍率先乘进基准字号，再走 UIFontMetrics + maximumPointSize；
    // 不再用未缩放的 UIFont.systemFont 硬顶 20pt。
    let appScaledSize = max(14 * max(TiebaTypography.uiScale(), 0.1), 1)
    let base = UIFont.systemFont(ofSize: appScaledSize, weight: weight)
    return UIFontMetrics(forTextStyle: .footnote).scaledFont(
      for: base,
      maximumPointSize: max(maxPillFontSize, appScaledSize)
    )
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
