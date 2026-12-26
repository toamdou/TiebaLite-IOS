// 广场 / 广场吧 / 签到排行共用视觉组件。
//
// 统一口径（与 Explore 表面同一套语义色）：
//   · 圆角只用 6 / 10 / 16（TiebaDesignSystem.Radius），头像为正圆；
//   · 内容列 16pt 边距、iPad 封顶 700pt 居中（TiebaLayout.constrainColumn）；
//   · 发丝线 alpha 0.10（亮）/ 0.14（暗），增强对比才抬到 0.22 / 0.30；
//   · 品牌色只做选中下划线 / 关注主按钮 / 关注吧浅底 / 图标焦点；
//   · 全部实色 + 单层发丝边，无模糊、无玻璃、无渐变、无阴影。
// 骨架全部静态占位（不扫光、不逐行动画），Reduce Motion / 低电量 / 快速滚动都零额外开销。
import UIKit

// MARK: - 语义色板

@MainActor
enum TiebaSquarePalette {
  static var pageBackground: UIColor { TiebaListAppearance.pageBackground }
  /// 亮一层表面（主卡 / 列表块 / 搜索框底）。动态解析当前主题，
  /// 已赋给 cell / 骨架的表面在主题或 trait 变化后仍跟随最新色板。
  static let surface: UIColor = UIColor { traits in
    TiebaChromeTheme.current.surface(.primary).resolvedColor(with: traits)
  }
  static let insetSurface: UIColor = UIColor { traits in
    TiebaChromeTheme.current.surface(.secondary).resolvedColor(with: traits)
  }
  static var primaryText: UIColor { TiebaHomeAccessibleColor.primaryText }
  static var secondaryText: UIColor { TiebaHomeAccessibleColor.secondaryText }
  static var metaText: UIColor { TiebaAccessibleColors.metadata }
  static var brandFill: UIColor { TiebaHomeAccessibleColor.brand }
  static var brandText: UIColor { TiebaHomeAccessibleColor.brandForeground }
  static var onBrandText: UIColor { TiebaHomeAccessibleColor.onBrand }

  /// 发丝线 / 卡片描边：亮 0.10、暗 0.14；增强对比抬到 0.22 / 0.30 保证边界清晰。
  static let hairline: UIColor = UIColor { traits in
    let dark = traits.userInterfaceStyle == .dark
    let alpha: CGFloat
    if traits.accessibilityContrast == .high {
      alpha = dark ? 0.30 : 0.22
    } else {
      alpha = dark ? 0.14 : 0.10
    }
    return (dark ? UIColor.white : UIColor.black).withAlphaComponent(alpha)
  }

  /// 浅品牌底：在「亮一层表面」上合成低饱和品牌色（实色不透明，避免灰底叠蓝发脏）。
  static let brandSoftFill: UIColor = UIColor { traits in
    let base = TiebaChromeTheme.current.surface(.primary).resolvedColor(with: traits)
    let tint = TiebaHomeAccessibleColor.brand.resolvedColor(with: traits)
    let alpha: CGFloat
    if traits.accessibilityContrast == .high {
      alpha = traits.userInterfaceStyle == .dark ? 0.26 : 0.14
    } else {
      alpha = traits.userInterfaceStyle == .dark ? 0.18 : 0.09
    }
    return composite(tint, alpha: alpha, over: base)
  }

  /// 关注吧行高亮（与主卡浅品牌底同源、略低一点面积感）。
  static let selectedRowBackground: UIColor = UIColor { traits in
    let base = TiebaChromeTheme.current.surface(.primary).resolvedColor(with: traits)
    let tint = TiebaHomeAccessibleColor.brand.resolvedColor(with: traits)
    let alpha: CGFloat
    if traits.accessibilityContrast == .high {
      alpha = traits.userInterfaceStyle == .dark ? 0.28 : 0.16
    } else {
      alpha = traits.userInterfaceStyle == .dark ? 0.18 : 0.09
    }
    return composite(tint, alpha: alpha, over: base)
  }

  /// 骨架占位块（与现有 TiebaSkeletonList 同档：systemGray5）。
  static let skeletonBlock: UIColor = .systemGray5

  nonisolated static func composite(_ foreground: UIColor, alpha: CGFloat, over background: UIColor) -> UIColor {
    var fr: CGFloat = 0, fg: CGFloat = 0, fb: CGFloat = 0, fa: CGFloat = 0
    var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
    guard foreground.getRed(&fr, green: &fg, blue: &fb, alpha: &fa),
      background.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
    else { return background }
    let t = min(max(alpha, 0), 1)
    return UIColor(
      red: fr * t + br * (1 - t),
      green: fg * t + bg * (1 - t),
      blue: fb * t + bb * (1 - t),
      alpha: 1
    )
  }
}

// MARK: - 几何 / 字体 / 数字

@MainActor
enum TiebaSquareMetrics {
  static let pageMargin: CGFloat = TiebaDesignSystem.Space.m
  static let rowAvatarSize: CGFloat = 46
  static let hairline: CGFloat = TiebaDesignSystem.Surface.hairline

  // 字体全部按当前字号档实时求值：应用内字号/系统 Dynamic Type 变化后，
  // 新配置的 cell / 骨架 / 标签立即拿到新字号，不缓存旧档位。
  static var pageTitleFont: UIFont { TiebaSimpleText.font(size: TiebaDesignSystem.Typography.heading, weight: .semibold) }
  static var sectionFont: UIFont { TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .semibold) }
  static var rowTitleFont: UIFont { TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .semibold) }
  static var rowMetaFont: UIFont { TiebaSimpleText.font(size: TiebaDesignSystem.Typography.footnote, weight: .regular) }
  static var bodyFont: UIFont { TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .regular) }
  static var captionFont: UIFont { TiebaSimpleText.font(size: TiebaDesignSystem.Typography.meta, weight: .regular) }
  static var badgeFont: UIFont { TiebaSimpleText.font(size: TiebaDesignSystem.Typography.meta, weight: .semibold) }
  static var buttonFont: UIFont { TiebaSimpleText.font(size: TiebaDesignSystem.Typography.action, weight: .semibold) }
  static var tabFont: UIFont { TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .regular) }
  static var tabSelectedFont: UIFont { TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .semibold) }
  static var rowActionFont: UIFont { TiebaSimpleText.font(size: TiebaDesignSystem.Typography.action, weight: .semibold) }
  static var rowActionFollowedFont: UIFont { TiebaSimpleText.font(size: TiebaDesignSystem.Typography.action, weight: .medium) }
  static var footerRetryFont: UIFont { TiebaSimpleText.font(size: TiebaDesignSystem.Typography.footnote, weight: .medium) }
  static var overviewTitleFont: UIFont { TiebaSimpleText.font(size: TiebaDesignSystem.Typography.meta, weight: .regular) }
  static var overviewCaptionFont: UIFont { TiebaSimpleText.font(size: TiebaDesignSystem.Typography.meta, weight: .regular) }
  static var overviewValueFont: UIFont { tabularFont(size: TiebaDesignSystem.Typography.titleLarge, weight: .semibold) }
  static func signCountFont() -> UIFont { tabularFont(size: TiebaDesignSystem.Typography.title, weight: .semibold) }
  static func rankFont(topThree: Bool) -> UIFont {
    tabularFont(size: TiebaDesignSystem.Typography.title, weight: topThree ? .semibold : .regular)
  }

  /// 等宽数字（排名 / 计数 / 百分比）。
  static func tabularFont(size: CGFloat, weight: UIFont.Weight) -> UIFont {
    TiebaFont.tabular(TiebaSimpleText.font(size: size, weight: weight))
  }

  /// 排名列固定宽度：两个字号宽（2em），随 Dynamic Type 同比放大，保证 01/02/100 对齐不裁切。
  static func rankColumnWidth() -> CGFloat {
    ceil(TiebaSimpleText.font(size: TiebaDesignSystem.Typography.title, weight: .semibold).pointSize * 2)
  }
}

@MainActor
enum TiebaSquareFormat {
  /// 与旧广场/签到榜完全一致的计数口径（≥1 万保留 1 位小数）。
  static func count(_ value: Int) -> String {
    if value >= 10_000 {
      return String(format: "%.1f万", Double(value) / 10_000)
    }
    return "\(value)"
  }

  /// 签到率（接口给 0…100 的百分比数值），保留两位小数。
  static func percent(_ value: Double) -> String {
    String(format: "%.2f%%", value)
  }
}

// MARK: - 可读列 / 动效

@MainActor
enum TiebaSquareLayout {
  /// 居中可读列：窄屏铺满安全区减 minimumInset×2，宽屏封顶 700 居中。
  static func constrainColumn(
    _ view: UIView,
    in host: UIView,
    minimumInset: CGFloat = TiebaDesignSystem.Space.m,
    maxWidth: CGFloat = TiebaLayout.maxContentWidth
  ) {
    view.translatesAutoresizingMaskIntoConstraints = false
    let guide = host.safeAreaLayoutGuide
    let fill = view.widthAnchor.constraint(equalTo: guide.widthAnchor, constant: -minimumInset * 2)
    fill.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
      view.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
      view.widthAnchor.constraint(lessThanOrEqualToConstant: maxWidth),
      fill,
    ])
  }

  /// 横向滚动 tab 条的内容左缘：与居中列同一条左边线（至少 16pt）。
  static func columnInset(for width: CGFloat, safeAreaInsets: UIEdgeInsets = .zero) -> CGFloat {
    let base = TiebaLayout.columnInset(for: width, minimum: TiebaDesignSystem.Space.m)
    return max(base, safeAreaInsets.left + TiebaDesignSystem.Space.m, safeAreaInsets.right + TiebaDesignSystem.Space.m)
  }
}

@MainActor
enum TiebaSquareMotion {
  /// 状态/页面切换：180–240ms 淡入 + 轻微位移；Reduce Motion 直接终态。
  static let pageDuration: TimeInterval = 0.2
  static let indicatorDuration: TimeInterval = 0.2

  static func animate(duration: TimeInterval = pageDuration, animations: @escaping () -> Void, completion: ((Bool) -> Void)? = nil) {
    guard !TiebaReduceMotion.isEnabled else {
      animations()
      completion?(true)
      return
    }
    UIView.animate(
      withDuration: duration,
      delay: 0,
      options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
      animations: animations,
      completion: completion
    )
  }
}

// MARK: - 基础控件

/// 全圆角中性卡面：16 圆角 + 单层发丝描边（无阴影/无模糊）。
final class TiebaSquareCardView: UIView {
  private var traitRegistration: UITraitChangeRegistration?

  init(radius: CGFloat = TiebaDesignSystem.Radius.card) {
    super.init(frame: .zero)
    layer.cornerRadius = radius
    layer.cornerCurve = .continuous
    backgroundColor = TiebaSquarePalette.surface
    applyTheme()
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
      UITraitDisplayScale.self,
    ]) { (view: TiebaSquareCardView, _: UITraitCollection) in
      view.applyTheme()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme() {
    backgroundColor = TiebaSquarePalette.surface
    layer.borderWidth = 1 / max(traitCollection.displayScale, 1)
    layer.borderColor = TiebaSquarePalette.hairline.resolvedColor(with: traitCollection).cgColor
  }
}

/// 可点整行/整卡基类：按下轻度压暗；VoiceOver 激活直接触发 .touchUpInside。
class TiebaSquareControl: UIControl {
  var highlightAlpha: CGFloat = 0.62
  var expandsHitAreaTo44 = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    isAccessibilityElement = true
    accessibilityTraits = .button
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isHighlighted: Bool {
    didSet {
      guard isHighlighted != oldValue else { return }
      alpha = isHighlighted ? highlightAlpha : 1
    }
  }

  override func accessibilityActivate() -> Bool {
    sendActions(for: .touchUpInside)
    return true
  }

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard expandsHitAreaTo44 else { return super.point(inside: point, with: event) }
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return false }
    let dx = max(44 - bounds.width, 0) / 2
    let dy = max(44 - bounds.height, 0) / 2
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }
}

/// 头像 + 文本的纯展示标签辅助（避免每处重复设置 Dynamic Type 属性）。
@MainActor
enum TiebaSquareLabel {
  static func make(
    font: UIFont,
    color: UIColor,
    lines: Int = 0,
    lineBreak: NSLineBreakMode = .byWordWrapping
  ) -> UILabel {
    let label = UILabel()
    label.font = font
    label.adjustsFontForContentSizeCategory = true
    label.textColor = color
    label.numberOfLines = lines
    label.lineBreakMode = lineBreak
    label.translatesAutoresizingMaskIntoConstraints = false
    label.isAccessibilityElement = false
    return label
  }
}

// MARK: - 轻量下划线 Tab 条

final class TiebaSquareTabButton: TiebaSquareControl {
  let titleLabel = UILabel()
  private let title: String
  private var normalFont: UIFont
  private var selectedFont: UIFont
  private(set) var isSelectedTab = false

  init(title: String, accessibilityLabel a11yLabel: String) {
    self.title = title
    self.normalFont = TiebaSquareMetrics.tabFont
    self.selectedFont = TiebaSquareMetrics.tabSelectedFont
    super.init(frame: .zero)
    accessibilityLabel = a11yLabel
    highlightAlpha = 1
    titleLabel.text = title
    titleLabel.font = normalFont
    titleLabel.textColor = TiebaSquarePalette.secondaryText
    titleLabel.textAlignment = .center
    titleLabel.isAccessibilityElement = false
    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    addSubview(titleLabel)
    NSLayoutConstraint.activate([
      titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
      titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1),
      titleLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func setFonts(normal: UIFont, selected: UIFont) {
    normalFont = normal
    selectedFont = selected
    applyStyle()
  }

  func setSelectedTab(_ selected: Bool) {
    guard selected != isSelectedTab else { return }
    isSelectedTab = selected
    applyStyle()
  }

  var preferredWidth: CGFloat {
    let width = ceil((title as NSString).size(withAttributes: [.font: selectedFont]).width)
    return max(44, width + TiebaDesignSystem.Space.l)
  }

  func applyStyle() {
    titleLabel.font = isSelectedTab ? selectedFont : normalFont
    titleLabel.textColor = isSelectedTab ? TiebaSquarePalette.primaryText : TiebaSquarePalette.secondaryText
    accessibilityTraits = isSelectedTab ? [.button, .selected] : .button
  }
}

/// 横向筛选 / 目录条：纯文字 + 品牌短下划线（无胶囊、无底材、无渐变），44pt 命中。
/// 自身铺满宿主宽度，内容按 700pt 居中列对齐；超出可横向滚动，选中项自动滚入视野。
final class TiebaSquareTabBar: UIView {
  struct Item {
    let title: String
    let accessibilityLabel: String
  }

  var onSelect: ((Int) -> Void)?
  private(set) var selectedIndex = 0
  private let scrollView = UIScrollView()
  private let indicator = UIView()
  private var buttons: [TiebaSquareTabButton] = []
  private var normalFont = TiebaSquareMetrics.tabFont
  private var selectedFont = TiebaSquareMetrics.tabSelectedFont
  private var isAnimatingSelection = false
  private var indicatorGeneration = 0
  private var traitRegistration: UITraitChangeRegistration?

  init(items: [Item], barAccessibilityLabel: String) {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    isAccessibilityElement = false
    accessibilityLabel = barAccessibilityLabel
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.showsHorizontalScrollIndicator = false
    scrollView.showsVerticalScrollIndicator = false
    scrollView.contentInsetAdjustmentBehavior = .never
    scrollView.alwaysBounceHorizontal = false
    scrollView.alwaysBounceVertical = false
    scrollView.isDirectionalLockEnabled = true
    scrollView.scrollsToTop = false
    scrollView.backgroundColor = .clear
    addSubview(scrollView)
    NSLayoutConstraint.activate([
      scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
      scrollView.topAnchor.constraint(equalTo: topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    indicator.isUserInteractionEnabled = false
    indicator.isAccessibilityElement = false
    indicator.backgroundColor = TiebaSquarePalette.brandText
    scrollView.addSubview(indicator)
    for (index, item) in items.enumerated() {
      let button = TiebaSquareTabButton(title: item.title, accessibilityLabel: item.accessibilityLabel)
      button.tag = index
      button.addTarget(self, action: #selector(handleTap(_:)), for: .touchUpInside)
      scrollView.addSubview(button)
      buttons.append(button)
    }
    refreshFonts()
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (bar: TiebaSquareTabBar, _: UITraitCollection) in
      bar.refreshFonts()
      bar.applyTheme()
    }
    applyTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var intrinsicContentSize: CGSize {
    let line = max(ceil(normalFont.lineHeight), ceil(selectedFont.lineHeight))
    return CGSize(width: UIView.noIntrinsicMetric, height: max(44, line + TiebaDesignSystem.Space.ms))
  }

  func refreshFonts() {
    normalFont = TiebaSquareMetrics.tabFont
    selectedFont = TiebaSquareMetrics.tabSelectedFont
    for button in buttons {
      button.setFonts(normal: normalFont, selected: selectedFont)
    }
    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  func applyTheme() {
    indicator.backgroundColor = TiebaSquarePalette.brandText
    for (index, button) in buttons.enumerated() {
      button.setSelectedTab(index == selectedIndex)
      button.applyStyle()
    }
  }

  func setSelectedIndex(_ index: Int, animated: Bool) {
    guard buttons.indices.contains(index) else { return }
    let changed = index != selectedIndex
    selectedIndex = index
    applySelectionStyles()
    layoutIfNeeded()
    if animated, changed, !TiebaReduceMotion.isEnabled, window != nil, bounds.width > 0 {
      let target = indicatorFrame(for: index)
      indicatorGeneration += 1
      let generation = indicatorGeneration
      isAnimatingSelection = true
      UIView.animate(
        withDuration: TiebaSquareMotion.indicatorDuration,
        delay: 0,
        options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]
      ) {
        self.indicator.frame = target
      } completion: { _ in
        guard generation == self.indicatorGeneration else { return }
        self.isAnimatingSelection = false
        self.indicator.frame = self.indicatorFrame(for: self.selectedIndex)
      }
    } else {
      indicatorGeneration += 1
      isAnimatingSelection = false
      indicator.frame = indicatorFrame(for: selectedIndex)
    }
    if changed || animated {
      scrollSelectedButtonIntoView(animated: animated && !TiebaReduceMotion.isEnabled)
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    scrollView.frame = bounds
    guard bounds.width > 0, bounds.height > 0 else { return }
    let columnInset = TiebaSquareLayout.columnInset(for: bounds.width, safeAreaInsets: safeAreaInsets)
    let startX = columnInset - TiebaDesignSystem.Space.ms
    let spacing = TiebaDesignSystem.Space.s
    var x = startX
    for button in buttons {
      let width = button.preferredWidth
      button.frame = CGRect(x: x, y: 0, width: width, height: max(bounds.height, 44))
      x += width + spacing
    }
    let lastEnd = buttons.last.map { $0.frame.maxX } ?? startX
    let trailingMargin = max(columnInset - TiebaDesignSystem.Space.ms, 0)
    scrollView.contentSize = CGSize(
      width: max(bounds.width, lastEnd + trailingMargin + TiebaDesignSystem.Space.s),
      height: bounds.height
    )
    if !isAnimatingSelection {
      indicator.frame = indicatorFrame(for: selectedIndex)
    }
  }

  private func indicatorFrame(for index: Int) -> CGRect {
    guard buttons.indices.contains(index) else { return .zero }
    let button = buttons[index]
    let textWidth = ceil(((button.titleLabel.text ?? "") as NSString).size(withAttributes: [.font: selectedFont]).width)
    let width = min(max(24, textWidth), max(button.bounds.width - TiebaDesignSystem.Space.m, 24))
    let height: CGFloat = 2
    return CGRect(
      x: button.frame.midX - width / 2,
      y: max(bounds.height - 3, 0),
      width: width,
      height: height
    )
  }

  private func applySelectionStyles() {
    for (index, button) in buttons.enumerated() {
      let selected = index == selectedIndex
      button.setSelectedTab(selected)
      button.applyStyle()
    }
  }

  private func scrollSelectedButtonIntoView(animated: Bool) {
    guard buttons.indices.contains(selectedIndex), bounds.width > 0 else { return }
    let button = buttons[selectedIndex]
    let columnInset = TiebaSquareLayout.columnInset(for: bounds.width, safeAreaInsets: safeAreaInsets)
    let visible = CGRect(
      x: scrollView.contentOffset.x + columnInset - TiebaDesignSystem.Space.ms,
      y: 0,
      width: bounds.width - (columnInset - TiebaDesignSystem.Space.ms) * 2,
      height: bounds.height
    )
    guard !visible.contains(button.frame) else { return }
    let targetX = max(
      0,
      min(button.frame.minX - columnInset + TiebaDesignSystem.Space.ms,
        max(0, scrollView.contentSize.width - bounds.width))
    )
    scrollView.setContentOffset(CGPoint(x: targetX, y: 0), animated: animated)
  }

  @objc private func handleTap(_ sender: TiebaSquareTabButton) {
    let index = sender.tag
    guard buttons.indices.contains(index) else { return }
    onSelect?(index)
  }
}

// MARK: - 关注按钮

/// 小型统一关注按钮：关注 = 品牌实心（6pt 圆角）+ 白字；已关注 = 中性浅底 + 次级字。
/// 视觉高 32pt，命中区扩展到 ≥44pt；状态与失败回滚由页面驱动。
final class TiebaSquareFollowButton: UIControl {
  private let label = UILabel()
  private var followed = false
  private var forumName = ""
  private var weight: UIFont.Weight = .semibold
  private var traitRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    layer.cornerRadius = TiebaDesignSystem.Radius.micro
    layer.cornerCurve = .continuous
    clipsToBounds = true
    isAccessibilityElement = true
    accessibilityTraits = .button
    label.translatesAutoresizingMaskIntoConstraints = false
    label.textAlignment = .center
    label.adjustsFontForContentSizeCategory = true
    label.isAccessibilityElement = false
    label.numberOfLines = 1
    addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.ms),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.ms),
      label.topAnchor.constraint(equalTo: topAnchor, constant: 6),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
      widthAnchor.constraint(greaterThanOrEqualToConstant: 64),
    ])
    traitRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (button: TiebaSquareFollowButton, _: UITraitCollection) in
      button.refreshFont()
    }
    refreshFont()
    applyStyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isHighlighted: Bool {
    didSet {
      guard isHighlighted != oldValue else { return }
      alpha = isHighlighted ? 0.7 : 1
    }
  }

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return false }
    let dx = max(44 - bounds.width, 0) / 2
    let dy = max(44 - bounds.height, 0) / 2
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }

  override func accessibilityActivate() -> Bool {
    sendActions(for: .touchUpInside)
    return true
  }

  var isFollowed: Bool { followed }

  func setFollowed(_ followed: Bool, forumName: String) {
    self.followed = followed
    self.forumName = forumName
    refreshFont()
    applyStyle()
  }

  func applyTheme() {
    applyStyle()
  }

  private func refreshFont() {
    weight = followed ? .medium : .semibold
    label.font = followed ? TiebaSquareMetrics.rowActionFollowedFont : TiebaSquareMetrics.rowActionFont
    applyStyle()
  }

  private func applyStyle() {
    label.text = followed ? "已关注" : "关注"
    label.textColor = followed ? TiebaSquarePalette.secondaryText : TiebaSquarePalette.onBrandText
    backgroundColor = followed ? TiebaSquarePalette.insetSurface : TiebaSquarePalette.brandFill
    accessibilityLabel = followed ? "已关注 \(forumName)" : "关注 \(forumName)"
    accessibilityValue = followed ? "已关注" : "未关注"
    accessibilityHint = followed ? "双击取消关注" : "双击关注"
    accessibilityTraits = followed ? [.button, .selected] : .button
    invalidateIntrinsicContentSize()
  }
}

// MARK: - 搜索框（自绘，无 UISearchBar / 玻璃）

final class TiebaSquareSearchBar: UIView, UITextFieldDelegate {
  var onTextChange: ((String) -> Void)?
  var onReturn: ((String) -> Void)?
  var onCancel: (() -> Void)?
  var onEditingChanged: ((Bool) -> Void)?

  private let fieldContainer = UIView()
  private let iconView = UIImageView()
  private let textField = UITextField()
  private let clearButton = UIButton(type: .system)
  private let cancelButton = UIButton(type: .system)
  private let stack = UIStackView()
  private var clearButtonWidth: NSLayoutConstraint?
  private var isEditingField = false
  private var traitRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear
    fieldContainer.translatesAutoresizingMaskIntoConstraints = false
    fieldContainer.layer.cornerRadius = TiebaDesignSystem.Radius.media
    fieldContainer.layer.cornerCurve = .continuous
    fieldContainer.backgroundColor = TiebaSquarePalette.surface

    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.image = UIImage(
      systemName: "magnifyingglass",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)
    )
    iconView.tintColor = TiebaSquarePalette.metaText
    iconView.contentMode = .scaleAspectFit

    textField.translatesAutoresizingMaskIntoConstraints = false
    textField.borderStyle = .none
    textField.backgroundColor = .clear
    textField.textColor = .label
    textField.tintColor = TiebaSquarePalette.brandText
    textField.clearButtonMode = .never
    textField.returnKeyType = .search
    textField.enablesReturnKeyAutomatically = true
    textField.autocapitalizationType = .none
    textField.autocorrectionType = .no
    textField.spellCheckingType = .no
    textField.adjustsFontForContentSizeCategory = true
    textField.accessibilityLabel = "搜索贴吧"
    textField.delegate = self
    textField.addTarget(self, action: #selector(handleEditingChanged), for: .editingChanged)

    clearButton.translatesAutoresizingMaskIntoConstraints = false
    clearButton.setImage(
      UIImage(
        systemName: "xmark.circle.fill",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
      ),
      for: .normal
    )
    clearButton.tintColor = TiebaSquarePalette.metaText
    clearButton.accessibilityLabel = "清除搜索内容"
    clearButton.addTarget(self, action: #selector(handleClear), for: .touchUpInside)
    clearButton.isHidden = true

    cancelButton.translatesAutoresizingMaskIntoConstraints = false
    cancelButton.titleLabel?.numberOfLines = 0
    cancelButton.setTitle("取消", for: .normal)
    cancelButton.setTitleColor(TiebaSquarePalette.brandText, for: .normal)
    cancelButton.titleLabel?.adjustsFontForContentSizeCategory = true
    cancelButton.accessibilityLabel = "取消搜索"
    cancelButton.addTarget(self, action: #selector(handleCancel), for: .touchUpInside)
    cancelButton.isHidden = true

    for view in [iconView, textField, clearButton] as [UIView] {
      fieldContainer.addSubview(view)
    }
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = TiebaDesignSystem.Space.s
    stack.translatesAutoresizingMaskIntoConstraints = false
    // 输入框吃满剩余宽度，取消按钮只保留自身文字宽度（不随大字号被拉宽或挤压输入框）。
    fieldContainer.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
    cancelButton.setContentHuggingPriority(.required, for: .horizontal)
    stack.addArrangedSubview(fieldContainer)
    stack.addArrangedSubview(cancelButton)
    addSubview(stack)

    let fieldHug = fieldContainer.heightAnchor.constraint(equalTo: textField.heightAnchor, constant: 16)
    fieldHug.priority = UILayoutPriority(750)
    let clearWidth = clearButton.widthAnchor.constraint(equalToConstant: 0)
    clearButtonWidth = clearWidth
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),

      fieldContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      fieldHug,

      iconView.leadingAnchor.constraint(equalTo: fieldContainer.leadingAnchor, constant: TiebaDesignSystem.Space.ms),
      iconView.centerYAnchor.constraint(equalTo: fieldContainer.centerYAnchor),
      iconView.widthAnchor.constraint(equalToConstant: 18),
      iconView.heightAnchor.constraint(equalToConstant: 18),

      textField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: TiebaDesignSystem.Space.s),
      textField.trailingAnchor.constraint(
        equalTo: clearButton.leadingAnchor, constant: -TiebaDesignSystem.Space.ms),
      textField.centerYAnchor.constraint(equalTo: fieldContainer.centerYAnchor),
      textField.topAnchor.constraint(greaterThanOrEqualTo: fieldContainer.topAnchor, constant: TiebaDesignSystem.Space.s),
      textField.bottomAnchor.constraint(lessThanOrEqualTo: fieldContainer.bottomAnchor, constant: -TiebaDesignSystem.Space.s),

      clearButton.trailingAnchor.constraint(equalTo: fieldContainer.trailingAnchor),
      clearButton.centerYAnchor.constraint(equalTo: fieldContainer.centerYAnchor),
      clearWidth,
      clearButton.heightAnchor.constraint(equalToConstant: 44),

      cancelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
    refreshFonts()
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
      UITraitDisplayScale.self,
    ]) { (bar: TiebaSquareSearchBar, _: UITraitCollection) in
      bar.applyTheme()
    }
    applyTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  var text: String { textField.text ?? "" }
  var isComposing: Bool { textField.markedTextRange != nil }
  var isEditing: Bool { isEditingField }
  var isCancelVisible: Bool { !cancelButton.isHidden }

  func setText(_ value: String, resign: Bool) {
    textField.text = value
    updateClearButton()
    updateCancelVisibility()
    if resign { textField.resignFirstResponder() }
    setNeedsLayout()
  }

  func refreshFonts() {
    let fieldFont = TiebaSquareMetrics.bodyFont
    textField.font = fieldFont
    textField.attributedPlaceholder = NSAttributedString(
      string: "搜索贴吧",
      attributes: [
        .font: fieldFont,
        .foregroundColor: TiebaSquarePalette.metaText,
      ]
    )
    cancelButton.titleLabel?.font = TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .medium)
    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  func applyTheme() {
    refreshFonts()
    fieldContainer.backgroundColor = TiebaSquarePalette.surface
    fieldContainer.layer.borderWidth = 1 / max(traitCollection.displayScale, 1)
    fieldContainer.layer.borderColor = TiebaSquarePalette.hairline.resolvedColor(with: traitCollection).cgColor
    cancelButton.setTitleColor(TiebaSquarePalette.brandText, for: .normal)
    iconView.tintColor = TiebaSquarePalette.metaText
    clearButton.tintColor = TiebaSquarePalette.metaText
    textField.tintColor = TiebaSquarePalette.brandText
    textField.textColor = TiebaSquarePalette.primaryText
  }

  private func updateClearButton() {
    let empty = text.isEmpty
    clearButton.isHidden = empty
    clearButtonWidth?.constant = empty ? 0 : 44
  }

  private func updateCancelVisibility() {
    cancelButton.isHidden = !(isEditingField || !text.isEmpty)
  }

  @objc private func handleEditingChanged() {
    updateClearButton()
    updateCancelVisibility()
    onTextChange?(textField.text ?? "")
  }

  @objc private func handleClear() {
    textField.text = ""
    updateClearButton()
    updateCancelVisibility()
    onTextChange?("")
    // 键盘连续：保留第一响应者，光标仍在原输入框。
  }

  @objc private func handleCancel() {
    onCancel?()
  }

  func textFieldDidBeginEditing(_ textField: UITextField) {
    isEditingField = true
    updateCancelVisibility()
    onEditingChanged?(true)
  }

  func textFieldDidEndEditing(_ textField: UITextField) {
    isEditingField = false
    updateCancelVisibility()
    onEditingChanged?(false)
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    onReturn?(textField.text ?? "")
    return true
  }
}

// MARK: - 列表页脚（加载中 / 失败重试）

final class TiebaSquareFooterCell: UICollectionViewCell {
  enum State: Equatable {
    case loading
    case retry
  }

  static let reuseIdentifier = "TiebaSquareFooterCell"

  private let spinner = UIActivityIndicatorView(style: .medium)
  private let loadingLabel = UILabel()
  private let retryControl = TiebaSquareControl(frame: .zero)
  private let retryLabel = UILabel()
  private let loadingStack = UIStackView()
  private var onRetry: (() -> Void)?
  private var isLoadingState = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    spinner.hidesWhenStopped = true
    spinner.color = TiebaSquarePalette.metaText
    loadingLabel.font = TiebaSquareMetrics.captionFont
    loadingLabel.adjustsFontForContentSizeCategory = true
    loadingLabel.textColor = TiebaSquarePalette.metaText
    loadingLabel.text = "加载中…"
    loadingLabel.isAccessibilityElement = true
    loadingLabel.accessibilityLabel = "加载中"
    loadingStack.axis = .horizontal
    loadingStack.alignment = .center
    loadingStack.spacing = TiebaDesignSystem.Space.s
    loadingStack.translatesAutoresizingMaskIntoConstraints = false
    loadingStack.addArrangedSubview(spinner)
    loadingStack.addArrangedSubview(loadingLabel)

    retryControl.translatesAutoresizingMaskIntoConstraints = false
    retryControl.highlightAlpha = 0.6
    retryControl.accessibilityLabel = "加载失败，点击重试"
    retryLabel.translatesAutoresizingMaskIntoConstraints = false
    retryLabel.text = "加载失败，点击重试"
    retryLabel.font = TiebaSimpleText.font(size: TiebaDesignSystem.Typography.footnote, weight: .medium)
    retryLabel.adjustsFontForContentSizeCategory = true
    retryLabel.textColor = TiebaSquarePalette.brandText
    retryLabel.textAlignment = .center
    retryLabel.numberOfLines = 0
    retryLabel.isAccessibilityElement = false
    retryControl.addSubview(retryLabel)
    retryControl.addTarget(self, action: #selector(handleRetry), for: .touchUpInside)
    retryControl.isHidden = true

    contentView.addSubview(loadingStack)
    contentView.addSubview(retryControl)
    NSLayoutConstraint.activate([
      contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
      loadingStack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
      loadingStack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      loadingStack.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.s),
      loadingStack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.s),

      retryControl.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      retryControl.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      retryControl.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
      retryControl.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.s),
      retryControl.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      retryControl.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

      retryLabel.leadingAnchor.constraint(equalTo: retryControl.leadingAnchor, constant: TiebaDesignSystem.Space.s),
      retryLabel.trailingAnchor.constraint(equalTo: retryControl.trailingAnchor, constant: -TiebaDesignSystem.Space.s),
      retryLabel.centerYAnchor.constraint(equalTo: retryControl.centerYAnchor),
      retryLabel.topAnchor.constraint(greaterThanOrEqualTo: retryControl.topAnchor, constant: TiebaDesignSystem.Space.s),
      retryLabel.bottomAnchor.constraint(lessThanOrEqualTo: retryControl.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func prepareForReuse() {
    super.prepareForReuse()
    spinner.stopAnimating()
    isLoadingState = false
    onRetry = nil
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil {
      spinner.stopAnimating()
    } else if isLoadingState {
      spinner.startAnimating()
    }
  }

  func configure(state: State, onRetry: @escaping () -> Void) {
    self.onRetry = onRetry
    switch state {
    case .loading:
      isLoadingState = true
      loadingStack.isHidden = false
      retryControl.isHidden = true
      spinner.startAnimating()
      accessibilityLabel = "加载中"
    case .retry:
      isLoadingState = false
      spinner.stopAnimating()
      loadingStack.isHidden = true
      retryControl.isHidden = false
      accessibilityLabel = nil
    }
    applyTheme()
  }

  func applyTheme() {
    loadingLabel.font = TiebaSquareMetrics.captionFont
    retryLabel.font = TiebaSquareMetrics.footerRetryFont
    loadingLabel.textColor = TiebaSquarePalette.metaText
    retryLabel.textColor = TiebaSquarePalette.brandText
    spinner.color = TiebaSquarePalette.metaText
  }

  @objc private func handleRetry() {
    TiebaSceneHaptics.fire("press")
    onRetry?()
  }
}

// MARK: - 静态骨架占位（与最终行同构，不扫光）

final class TiebaSquareSkeletonBlockView: UIView {
  init(radius: CGFloat) {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = TiebaSquarePalette.skeletonBlock
    layer.cornerRadius = radius
    layer.cornerCurve = .continuous
    isUserInteractionEnabled = false
    isAccessibilityElement = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// 广场吧列表骨架：连续行（头像圆 + 标题/元信息条 + 关注块或箭头条），与真实行同轮距。
/// 外层按 ≤700pt 居中列收拢（窄屏 0 / 宽屏 (宽−700)/2），行内 16pt 内容边距与真实 cell 同源。
final class TiebaSquareForumSkeletonView: UIView {
  struct Mode: Equatable {
    var rowCount: Int
    var showsFollowPlaceholder: Bool
  }

  private let stack = UIStackView()
  private var leadingConstraint: NSLayoutConstraint?
  private var trailingConstraint: NSLayoutConstraint?
  private var lastColumnInset: CGFloat = -1
  private var currentMode: Mode?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear
    clipsToBounds = true
    isUserInteractionEnabled = false
    isAccessibilityElement = true
    accessibilityLabel = "内容加载中"
    accessibilityTraits = .updatesFrequently
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 0
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    let lead = stack.leadingAnchor.constraint(equalTo: leadingAnchor)
    let trail = stack.trailingAnchor.constraint(equalTo: trailingAnchor)
    leadingConstraint = lead
    trailingConstraint = trail
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor),
      lead,
      trail,
    ])
    configure(mode: Mode(rowCount: 6, showsFollowPlaceholder: true))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    let inset = max(
      TiebaLayout.columnInset(for: bounds.width, minimum: 0),
      safeAreaInsets.left,
      safeAreaInsets.right
    )
    guard abs(inset - lastColumnInset) > 0.5 else { return }
    lastColumnInset = inset
    leadingConstraint?.constant = inset
    trailingConstraint?.constant = -inset
  }

  func configure(mode: Mode) {
    guard mode != currentMode else { return }
    currentMode = mode
    rebuild(mode)
  }

  /// 字号档变化（应用内字号 / Dynamic Type）后按新行高重建占位。
  func refreshMetrics() {
    guard let currentMode else { return }
    rebuild(currentMode)
  }

  private func rebuild(_ mode: Mode) {
    for view in stack.arrangedSubviews {
      stack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
    for _ in 0..<max(mode.rowCount, 0) {
      stack.addArrangedSubview(makeRow(showsFollow: mode.showsFollowPlaceholder))
    }
  }

  private func makeRow(showsFollow: Bool) -> UIView {
    let row = UIView()
    row.translatesAutoresizingMaskIntoConstraints = false
    row.backgroundColor = TiebaSquarePalette.surface
    let accessibility = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    let hairline = UIView()
    hairline.translatesAutoresizingMaskIntoConstraints = false
    hairline.backgroundColor = TiebaSquarePalette.hairline
    hairline.isUserInteractionEnabled = false
    let avatar = TiebaSquareSkeletonBlockView(radius: TiebaSquareMetrics.rowAvatarSize / 2)
    let title = TiebaSquareSkeletonBlockView(radius: TiebaDesignSystem.Radius.micro)
    let meta = TiebaSquareSkeletonBlockView(radius: TiebaDesignSystem.Radius.micro)
    let titleHeight = max(ceil(TiebaSquareMetrics.rowTitleFont.lineHeight * 0.72), 14)
    let metaHeight = max(ceil(TiebaSquareMetrics.rowMetaFont.lineHeight * 0.72), 11)
    for subview in [avatar, title, meta, hairline] as [UIView] {
      row.addSubview(subview)
    }
    var constraints: [NSLayoutConstraint] = [
      row.heightAnchor.constraint(greaterThanOrEqualToConstant: 72),

      avatar.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: TiebaSquareMetrics.pageMargin),
      avatar.centerYAnchor.constraint(equalTo: row.centerYAnchor),
      avatar.widthAnchor.constraint(equalToConstant: TiebaSquareMetrics.rowAvatarSize),
      avatar.heightAnchor.constraint(equalToConstant: TiebaSquareMetrics.rowAvatarSize),
      avatar.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: TiebaDesignSystem.Space.ms),
      avatar.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),

      title.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
      title.topAnchor.constraint(equalTo: row.topAnchor, constant: TiebaDesignSystem.Space.ms),
      title.heightAnchor.constraint(equalToConstant: titleHeight),

      meta.leadingAnchor.constraint(equalTo: title.leadingAnchor),
      meta.topAnchor.constraint(equalTo: title.bottomAnchor, constant: TiebaDesignSystem.Space.s),
      meta.heightAnchor.constraint(equalToConstant: metaHeight),

      hairline.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: TiebaSquareMetrics.pageMargin),
      hairline.trailingAnchor.constraint(equalTo: row.trailingAnchor),
      hairline.bottomAnchor.constraint(equalTo: row.bottomAnchor),
      hairline.heightAnchor.constraint(equalToConstant: TiebaSquareMetrics.hairline),
    ]
    let titleWidth = title.widthAnchor.constraint(equalToConstant: 132)
    titleWidth.priority = UILayoutPriority(750)
    let metaWidth = meta.widthAnchor.constraint(equalToConstant: 188)
    metaWidth.priority = UILayoutPriority(750)
    constraints += [titleWidth, metaWidth]

    if accessibility {
      // AX 字号档：与真实行同构 —— 文字占满可用宽度，关注块/箭头落在文字下方，不挤压。
      constraints += [
        title.trailingAnchor.constraint(
          lessThanOrEqualTo: row.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),
        meta.trailingAnchor.constraint(
          lessThanOrEqualTo: row.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),
      ]
      if showsFollow {
        let button = TiebaSquareSkeletonBlockView(radius: TiebaDesignSystem.Radius.micro)
        row.addSubview(button)
        constraints += [
          button.trailingAnchor.constraint(
            equalTo: row.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),
          button.topAnchor.constraint(
            equalTo: meta.bottomAnchor, constant: TiebaDesignSystem.Space.ms),
          button.bottomAnchor.constraint(
            equalTo: row.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
          button.widthAnchor.constraint(equalToConstant: 64),
          button.heightAnchor.constraint(equalToConstant: 32),
        ]
      } else {
        let defaultHeight = row.heightAnchor.constraint(equalToConstant: 72)
        defaultHeight.priority = UILayoutPriority(750)
        let chevron = TiebaSquareSkeletonBlockView(radius: TiebaDesignSystem.Radius.micro)
        row.addSubview(chevron)
        constraints += [
          defaultHeight,
          chevron.trailingAnchor.constraint(
            equalTo: row.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),
          chevron.centerYAnchor.constraint(equalTo: row.centerYAnchor),
          chevron.widthAnchor.constraint(equalToConstant: 10),
          chevron.heightAnchor.constraint(equalToConstant: 16),
        ]
      }
    } else {
      let defaultHeight = row.heightAnchor.constraint(equalToConstant: 72)
      defaultHeight.priority = UILayoutPriority(750)
      constraints += [
        defaultHeight,
        meta.bottomAnchor.constraint(
          lessThanOrEqualTo: row.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      ]
      if showsFollow {
        let button = TiebaSquareSkeletonBlockView(radius: TiebaDesignSystem.Radius.micro)
        row.addSubview(button)
        constraints += [
          button.trailingAnchor.constraint(
            equalTo: row.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),
          button.centerYAnchor.constraint(equalTo: row.centerYAnchor),
          button.widthAnchor.constraint(equalToConstant: 64),
          button.heightAnchor.constraint(equalToConstant: 32),
          title.trailingAnchor.constraint(
            lessThanOrEqualTo: button.leadingAnchor, constant: -TiebaDesignSystem.Space.s),
          meta.trailingAnchor.constraint(
            lessThanOrEqualTo: button.leadingAnchor, constant: -TiebaDesignSystem.Space.s),
        ]
      } else {
        let chevron = TiebaSquareSkeletonBlockView(radius: TiebaDesignSystem.Radius.micro)
        row.addSubview(chevron)
        constraints += [
          chevron.trailingAnchor.constraint(
            equalTo: row.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),
          chevron.centerYAnchor.constraint(equalTo: row.centerYAnchor),
          chevron.widthAnchor.constraint(equalToConstant: 10),
          chevron.heightAnchor.constraint(equalToConstant: 16),
          title.trailingAnchor.constraint(
            lessThanOrEqualTo: chevron.leadingAnchor, constant: -TiebaDesignSystem.Space.s),
          meta.trailingAnchor.constraint(
            lessThanOrEqualTo: chevron.leadingAnchor, constant: -TiebaDesignSystem.Space.s),
        ]
      }
    }
    NSLayoutConstraint.activate(constraints)
    return row
  }
}

/// 签到排行骨架：概览卡（16 圆角三列，左右 16pt 边距）+ 连续榜单行
/// （固定排名块 / 头像 / 名称 / 右侧签到值），与真实结构同几何。
final class TiebaSquareRankSkeletonView: UIView {
  private let stack = UIStackView()
  private var leadingConstraint: NSLayoutConstraint?
  private var trailingConstraint: NSLayoutConstraint?
  private var lastColumnInset: CGFloat = -1

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear
    clipsToBounds = true
    isUserInteractionEnabled = false
    isAccessibilityElement = true
    accessibilityLabel = "内容加载中"
    accessibilityTraits = .updatesFrequently
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 0
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    let lead = stack.leadingAnchor.constraint(equalTo: leadingAnchor)
    let trail = stack.trailingAnchor.constraint(equalTo: trailingAnchor)
    leadingConstraint = lead
    trailingConstraint = trail
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor),
      lead,
      trail,
    ])
    build()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    let inset = max(
      TiebaLayout.columnInset(for: bounds.width, minimum: 0),
      safeAreaInsets.left,
      safeAreaInsets.right
    )
    guard abs(inset - lastColumnInset) > 0.5 else { return }
    lastColumnInset = inset
    leadingConstraint?.constant = inset
    trailingConstraint?.constant = -inset
  }

  /// 字号档变化后按新行高重建占位。
  func refreshMetrics() {
    build()
  }

  private func build() {
    for view in stack.arrangedSubviews {
      stack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
    let overviewWrapper = UIView()
    overviewWrapper.translatesAutoresizingMaskIntoConstraints = false
    overviewWrapper.backgroundColor = .clear
    let overview = TiebaSquareCardView()
    overview.translatesAutoresizingMaskIntoConstraints = false
    let accessibility = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    let metricsStack = UIStackView()
    metricsStack.axis = accessibility ? .vertical : .horizontal
    metricsStack.alignment = accessibility ? .fill : .top
    metricsStack.distribution = accessibility ? .fill : .fillEqually
    metricsStack.spacing = TiebaDesignSystem.Space.ms
    metricsStack.translatesAutoresizingMaskIntoConstraints = false
    let titleHeight = max(ceil(TiebaSquareMetrics.overviewTitleFont.lineHeight * 0.8), 11)
    let valueHeight = max(ceil(TiebaSquareMetrics.overviewValueFont.lineHeight * 0.72), 22)
    for _ in 0..<3 {
      let column = UIStackView()
      column.axis = .vertical
      column.alignment = .leading
      column.spacing = TiebaDesignSystem.Space.s
      let title = TiebaSquareSkeletonBlockView(radius: TiebaDesignSystem.Radius.micro)
      let value = TiebaSquareSkeletonBlockView(radius: TiebaDesignSystem.Radius.micro)
      let caption = TiebaSquareSkeletonBlockView(radius: TiebaDesignSystem.Radius.micro)
      NSLayoutConstraint.activate([
        title.heightAnchor.constraint(equalToConstant: titleHeight),
        title.widthAnchor.constraint(equalToConstant: 48),
        value.heightAnchor.constraint(equalToConstant: valueHeight),
        value.widthAnchor.constraint(equalToConstant: 68),
        caption.heightAnchor.constraint(equalToConstant: titleHeight),
        caption.widthAnchor.constraint(equalToConstant: 76),
      ])
      column.addArrangedSubview(title)
      column.addArrangedSubview(value)
      column.addArrangedSubview(caption)
      metricsStack.addArrangedSubview(column)
    }
    overview.addSubview(metricsStack)
    overviewWrapper.addSubview(overview)
    NSLayoutConstraint.activate([
      overview.leadingAnchor.constraint(equalTo: overviewWrapper.leadingAnchor, constant: TiebaSquareMetrics.pageMargin),
      overview.trailingAnchor.constraint(equalTo: overviewWrapper.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),
      overview.topAnchor.constraint(equalTo: overviewWrapper.topAnchor),
      overview.bottomAnchor.constraint(equalTo: overviewWrapper.bottomAnchor),

      metricsStack.leadingAnchor.constraint(equalTo: overview.leadingAnchor, constant: TiebaSquareMetrics.pageMargin),
      metricsStack.trailingAnchor.constraint(equalTo: overview.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),
      metricsStack.topAnchor.constraint(equalTo: overview.topAnchor, constant: TiebaDesignSystem.Space.m),
      metricsStack.bottomAnchor.constraint(equalTo: overview.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
    ])
    stack.addArrangedSubview(overviewWrapper)
    stack.setCustomSpacing(TiebaDesignSystem.Space.ms, after: overviewWrapper)

    for _ in 0..<8 {
      stack.addArrangedSubview(makeRow())
    }
  }

  private func makeRow() -> UIView {
    let row = UIView()
    row.translatesAutoresizingMaskIntoConstraints = false
    row.backgroundColor = TiebaSquarePalette.surface
    let accessibility = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    let hairline = UIView()
    hairline.translatesAutoresizingMaskIntoConstraints = false
    hairline.backgroundColor = TiebaSquarePalette.hairline
    hairline.isUserInteractionEnabled = false
    let rank = TiebaSquareSkeletonBlockView(radius: TiebaDesignSystem.Radius.micro)
    let avatar = TiebaSquareSkeletonBlockView(radius: TiebaSquareMetrics.rowAvatarSize / 2)
    let name = TiebaSquareSkeletonBlockView(radius: TiebaDesignSystem.Radius.micro)
    let meta = TiebaSquareSkeletonBlockView(radius: TiebaDesignSystem.Radius.micro)
    let value = TiebaSquareSkeletonBlockView(radius: TiebaDesignSystem.Radius.micro)
    let caption = TiebaSquareSkeletonBlockView(radius: TiebaDesignSystem.Radius.micro)
    let rankWidth = TiebaSquareMetrics.rankColumnWidth()
    let titleHeight = max(ceil(TiebaSquareMetrics.rowTitleFont.lineHeight * 0.72), 14)
    let metaHeight = max(ceil(TiebaSquareMetrics.rowMetaFont.lineHeight * 0.72), 11)
    let valueHeight = max(titleHeight, 14)
    for subview in [hairline, rank, avatar, name, meta, value, caption] as [UIView] {
      row.addSubview(subview)
    }
    var constraints: [NSLayoutConstraint] = [
      row.heightAnchor.constraint(greaterThanOrEqualToConstant: 72),

      rank.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: TiebaSquareMetrics.pageMargin),
      rank.centerYAnchor.constraint(equalTo: row.centerYAnchor),
      rank.widthAnchor.constraint(equalToConstant: rankWidth),
      rank.heightAnchor.constraint(equalToConstant: 16),

      avatar.leadingAnchor.constraint(equalTo: rank.trailingAnchor, constant: TiebaDesignSystem.Space.s),
      avatar.centerYAnchor.constraint(equalTo: row.centerYAnchor),
      avatar.widthAnchor.constraint(equalToConstant: TiebaSquareMetrics.rowAvatarSize),
      avatar.heightAnchor.constraint(equalToConstant: TiebaSquareMetrics.rowAvatarSize),
      avatar.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: TiebaDesignSystem.Space.ms),
      avatar.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),

      name.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
      name.topAnchor.constraint(equalTo: row.topAnchor, constant: TiebaDesignSystem.Space.ms),
      name.heightAnchor.constraint(equalToConstant: titleHeight),

      meta.leadingAnchor.constraint(equalTo: name.leadingAnchor),
      meta.topAnchor.constraint(equalTo: name.bottomAnchor, constant: TiebaDesignSystem.Space.s),
      meta.heightAnchor.constraint(equalToConstant: metaHeight),

      value.widthAnchor.constraint(equalToConstant: 48),
      value.heightAnchor.constraint(equalToConstant: valueHeight),
      caption.widthAnchor.constraint(equalToConstant: 28),
      caption.heightAnchor.constraint(equalToConstant: metaHeight),

      hairline.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: TiebaSquareMetrics.pageMargin),
      hairline.trailingAnchor.constraint(equalTo: row.trailingAnchor),
      hairline.bottomAnchor.constraint(equalTo: row.bottomAnchor),
      hairline.heightAnchor.constraint(equalToConstant: TiebaSquareMetrics.hairline),
    ]
    let nameWidth = name.widthAnchor.constraint(equalToConstant: 108)
    nameWidth.priority = UILayoutPriority(750)
    let metaWidth = meta.widthAnchor.constraint(equalToConstant: 148)
    metaWidth.priority = UILayoutPriority(750)
    constraints += [nameWidth, metaWidth]

    if accessibility {
      // AX 字号档：与真实行同构 —— 名称/元信息占满宽度，签到值 + 单位落在下方右侧。
      constraints += [
        name.trailingAnchor.constraint(
          lessThanOrEqualTo: row.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),
        meta.trailingAnchor.constraint(
          lessThanOrEqualTo: row.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),
        value.trailingAnchor.constraint(
          equalTo: row.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),
        value.topAnchor.constraint(
          equalTo: meta.bottomAnchor, constant: TiebaDesignSystem.Space.ms),
        caption.trailingAnchor.constraint(equalTo: value.trailingAnchor),
        caption.topAnchor.constraint(equalTo: value.bottomAnchor, constant: 2),
        caption.bottomAnchor.constraint(
          equalTo: row.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      ]
    } else {
      let defaultHeight = row.heightAnchor.constraint(equalToConstant: 72)
      defaultHeight.priority = UILayoutPriority(750)
      constraints += [
        defaultHeight,
        meta.bottomAnchor.constraint(
          lessThanOrEqualTo: row.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
        value.trailingAnchor.constraint(
          equalTo: row.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),
        value.centerYAnchor.constraint(equalTo: row.centerYAnchor, constant: -9),
        caption.trailingAnchor.constraint(equalTo: value.trailingAnchor),
        caption.centerYAnchor.constraint(equalTo: row.centerYAnchor, constant: 11),
        name.trailingAnchor.constraint(
          lessThanOrEqualTo: value.leadingAnchor, constant: -TiebaDesignSystem.Space.s),
        meta.trailingAnchor.constraint(
          lessThanOrEqualTo: caption.leadingAnchor, constant: -TiebaDesignSystem.Space.s),
      ]
    }
    NSLayoutConstraint.activate(constraints)
    return row
  }
}
