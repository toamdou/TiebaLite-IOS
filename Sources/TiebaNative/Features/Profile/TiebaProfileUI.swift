// 个人中心共享视觉组件（账号管理 / 编辑资料 / 收藏 / 历史 / 屏蔽 / 关注粉丝 / 我的 / 用户主页）。
//
// 设计口径（2026-12 个人中心规范）：
//   · 只用 TiebaDesignSystem token：圆角 6 / 10 / 16，间距 4 / 8 / 12 / 16 / 24 / 32，字号 Token。
//   · 表面 = 实色（页面分组底 → 主卡 → 内嵌面），主卡一层 1px 细边框，无阴影/玻璃叠层。
//   · 分段 = 页内下划线（48pt 命中、2.5pt 指示器平滑横移），不再用系统 UISegmentedControl。
//   · 品牌色只用于主按钮 / 选中态 / 链接强调；普通行图标统一中性色。
//   · 两段式吸顶由 TiebaUserProfileStickyChromeView + 各页 onScroll 阈值驱动（不在本文件）。
import UIKit

// MARK: - 统一度量

enum TiebaProfileMetrics {
  /// 页面左右边距（16pt）。
  static let pageMargin: CGFloat = TiebaDesignSystem.Space.m
  /// 主内容列最大宽（700pt 居中列，两侧各 16pt 边距后的内容宽 = 668）。
  static let contentMaxWidth: CGFloat = TiebaLayout.maxContentWidth - TiebaDesignSystem.Space.m * 2
  /// 分段栏最小高（含指示器命中高度 44+；AX 可随换行增高）。
  static let segmentHeight: CGFloat = 48
  /// 主按钮 / 行最小命中高。
  static let minTapHeight: CGFloat = 44
  /// 列表行纵向内边距（12）。
  static let rowPaddingV: CGFloat = TiebaDesignSystem.Space.ms
  /// 吸顶紧凑身份栏高度。
  static let compactChromeHeight: CGFloat = 44
  /// 发丝线高度（1 物理像素）。实际绘制用 displayScale，默认 0.5。
  static let hairline: CGFloat = 0.5
}

// MARK: - 轻量语义色（跟主题 trait）

enum TiebaSelectionTone {
  /// 次级文字（元信息 / 副标题 / 弱标签）：约 55–68% label，增强对比提亮。
  static var secondaryText: UIColor {
    UIColor { traits in
      let alpha: CGFloat = traits.accessibilityContrast == .high
        ? 0.95 : (traits.userInterfaceStyle == .dark ? 0.68 : 0.58)
      return UIColor.label.resolvedColor(with: traits).withAlphaComponent(alpha)
    }
  }

  /// 三级文字（更弱的提示 / chevron）。
  static var tertiaryText: UIColor {
    UIColor { traits in
      let alpha: CGFloat = traits.accessibilityContrast == .high
        ? 0.82 : (traits.userInterfaceStyle == .dark ? 0.52 : 0.42)
      return UIColor.label.resolvedColor(with: traits).withAlphaComponent(alpha)
    }
  }

  /// 发丝线 / 分隔线：alpha 0.09（暗 0.12），增强对比提到 cardBorder 档。
  static var hairline: UIColor {
    UIColor { traits in
      if traits.accessibilityContrast == .high {
        return TiebaChromeTheme.current.cardBorder.resolvedColor(with: traits)
      }
      let alpha: CGFloat = traits.userInterfaceStyle == .dark ? 0.12 : 0.09
      return (traits.userInterfaceStyle == .dark ? UIColor.white : UIColor.black)
        .resolvedColor(with: traits).withAlphaComponent(alpha)
    }
  }

  /// 输入框 / 嵌套容器的细边（比 hairline 略明显，仍克制）。
  static var fieldBorder: UIColor {
    UIColor { traits in
      let alpha: CGFloat = traits.accessibilityContrast == .high
        ? (traits.userInterfaceStyle == .dark ? 0.20 : 0.16)
        : (traits.userInterfaceStyle == .dark ? 0.14 : 0.10)
      return (traits.userInterfaceStyle == .dark ? UIColor.white : UIColor.black)
        .resolvedColor(with: traits).withAlphaComponent(alpha)
    }
  }
}

/// 低饱和危险色：仅用于退出登录 / 移除账号 / 清除全部等弱危险操作。
enum TiebaDangerTone {
  static var foreground: UIColor {
    UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor(red: 1.0, green: 0.48, blue: 0.44, alpha: 1)
        : UIColor(red: 0.74, green: 0.24, blue: 0.22, alpha: 1)
    }
  }

  static var subtleBackground: UIColor {
    UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor.systemRed.resolvedColor(with: traits).withAlphaComponent(0.16)
        : UIColor.systemRed.resolvedColor(with: traits).withAlphaComponent(0.08)
    }
  }
}

// MARK: - 主卡片表面（16 圆角 / 细边 / 无阴影，主题自适应）

class TiebaProfileCardView: UIView {
  private var traitRegistration: UITraitChangeRegistration?
  let surfaceLevel: TiebaChromeTheme.SurfaceLevel

  init(surface: TiebaChromeTheme.SurfaceLevel = .primary) {
    self.surfaceLevel = surface
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    if surface != .page {
      applyTheme()
    }
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self,
      UITraitDisplayScale.self,
    ]) { (view: TiebaProfileCardView, _: UITraitCollection) in
      view.applyTheme()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme() {
    let theme = TiebaChromeTheme.current
    switch surfaceLevel {
    case .page:
      backgroundColor = theme.surface(.page)
    case .primary:
      TiebaDesignSystem.Surface.applyCard(
        to: self, theme: theme, traits: traitCollection)
    case .secondary:
      TiebaDesignSystem.Surface.applyInset(to: self, theme: theme)
    }
  }
}

/// 轻量分隔线（随 trait 自适应的发丝线）。
final class TiebaProfileHairlineView: UIView {
  private let tone: TiebaProfileHairlineTone

  enum TiebaProfileHairlineTone {
    case separator
    case field
  }

  init(tone: TiebaProfileHairlineTone = .separator) {
    self.tone = tone
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    isUserInteractionEnabled = false
    applyTheme()
    heightAnchor.constraint(equalToConstant: TiebaProfileMetrics.hairline).isActive = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    applyTheme()
  }

  func applyTheme() {
    backgroundColor = tone == .field
      ? TiebaSelectionTone.fieldBorder : TiebaSelectionTone.hairline
  }
}

// MARK: - 页内下划线分段（无系统分段厚重感 / 无玻璃胶囊）

final class TiebaProfileUnderlineSegmentedControl: UIControl {
  struct Item: Equatable {
    let title: String
    let value: String

    init(title: String, value: String) {
      self.title = title
      self.value = value
    }
  }

  var onSelect: ((Int) -> Void)?

  private let indicator = UIView()
  private var buttons: [UIButton] = []
  private var items: [Item] = []
  private(set) var selectedIndex = 0
  private var traitRegistration: UITraitChangeRegistration?
  private var usesAccessibilityHeight = false
  private(set) var barHeight: CGFloat = TiebaProfileMetrics.segmentHeight

  var selectedValue: String? {
    items.indices.contains(selectedIndex) ? items[selectedIndex].value : nil
  }

  /// 命中高度 ≥48；AX 换行时按两行高度增高（不截断）。
  override var intrinsicContentSize: CGSize {
    CGSize(width: UIView.noIntrinsicMetric, height: barHeight)
  }

  init(items: [Item]) {
    self.items = items
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear
    clipsToBounds = false
    isAccessibilityElement = false
    indicator.isUserInteractionEnabled = false
    indicator.isAccessibilityElement = false
    indicator.backgroundColor = TiebaChromeTheme.current.tint
    addSubview(indicator)
    rebuildButtons()
    refreshTypography()
    applyTheme()
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (control: TiebaProfileUnderlineSegmentedControl, _: UITraitCollection) in
      control.refreshTypography()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  convenience init(items: [(title: String, value: String)]) {
    self.init(items: items.map { Item(title: $0.title, value: $0.value) })
  }

  convenience init(titles: [String]) {
    self.init(items: titles.enumerated().map { Item(title: $0.element, value: String($0.offset)) })
  }

  func setItems(_ newItems: [Item], selectedValue: String? = nil, animated: Bool = false) {
    let changed = newItems != items
    let previousIndex = selectedIndex
    if changed {
      items = newItems
      rebuildButtons()
      refreshTypography()
      applyTheme()
    }
    if let selectedValue, let idx = items.firstIndex(where: { $0.value == selectedValue }) {
      selectedIndex = idx
    }
    selectedIndex = min(max(selectedIndex, 0), max(items.count - 1, 0))
    updateButtonStyles()
    setNeedsLayout()
    layoutIfNeeded()
    let shouldAnimate = animated || (!changed && previousIndex != selectedIndex && window != nil)
    moveIndicator(animated: shouldAnimate)
  }

  func setSelectedIndex(_ index: Int, animated: Bool) {
    guard index >= 0, index < items.count else { return }
    guard index != selectedIndex else {
      setNeedsLayout()
      return
    }
    selectedIndex = index
    updateButtonStyles()
    setNeedsLayout()
    layoutIfNeeded()
    moveIndicator(animated: animated)
  }

  func applyTheme() {
    indicator.backgroundColor = TiebaChromeTheme.current.tint
    updateButtonStyles()
  }

  func refreshTypography() {
    let ax = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    let font = selectedTitleFont
    let newHeight: CGFloat
    if ax {
      newHeight = max(
        TiebaProfileMetrics.segmentHeight,
        ceil(font.lineHeight) * 2 + TiebaDesignSystem.Space.ms
      )
    } else {
      newHeight = max(
        TiebaProfileMetrics.segmentHeight,
        ceil(font.lineHeight) + TiebaDesignSystem.Space.m
      )
    }
    let heightChanged = newHeight != barHeight
    let axChanged = ax != usesAccessibilityHeight
    barHeight = newHeight
    usesAccessibilityHeight = ax
    for button in buttons {
      button.titleLabel?.numberOfLines = ax ? 0 : 1
      button.titleLabel?.lineBreakMode = ax ? .byWordWrapping : .byTruncatingTail
    }
    updateButtonStyles()
    if heightChanged || axChanged {
      invalidateIntrinsicContentSize()
      setNeedsLayout()
      superview?.setNeedsLayout()
    }
  }

  private var normalTitleFont: UIFont {
    TiebaScaledSegmentedControl.scaledTitleFont(
      size: TiebaDesignSystem.Typography.body, weight: .medium)
  }

  private var selectedTitleFont: UIFont {
    TiebaScaledSegmentedControl.scaledTitleFont(
      size: TiebaDesignSystem.Typography.body, weight: .semibold)
  }

  private func rebuildButtons() {
    for button in buttons {
      button.removeFromSuperview()
    }
    buttons.removeAll()
    for (index, item) in items.enumerated() {
      let button = UIButton(type: .custom)
      button.tag = index
      button.setTitle(item.title, for: .normal)
      button.setTitle(item.title, for: .selected)
      button.titleLabel?.textAlignment = .center
      button.titleLabel?.adjustsFontForContentSizeCategory = false
      button.titleLabel?.numberOfLines = 1
      button.titleLabel?.lineBreakMode = .byTruncatingTail
      button.accessibilityLabel = item.title
      button.addTarget(self, action: #selector(handleButtonTap(_:)), for: .touchUpInside)
      button.addTarget(self, action: #selector(handleTouchDown(_:)), for: .touchDown)
      button.addTarget(
        self,
        action: #selector(handleTouchUp(_:)),
        for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
      )
      addSubview(button)
      buttons.append(button)
    }
    bringSubviewToFront(indicator)
  }

  private func updateButtonStyles() {
    let theme = TiebaChromeTheme.current
    let selectedColor = TiebaChromeTheme.accessibleForeground(
      from: theme.tint, on: TiebaListAppearance.pageBackground)
    let normalColor = theme.unselectedControl
    let normalFont = normalTitleFont
    let activeFont = selectedTitleFont
    for (index, button) in buttons.enumerated() {
      let isSelected = index == selectedIndex
      button.isSelected = isSelected
      button.titleLabel?.font = isSelected ? activeFont : normalFont
      button.setTitleColor(isSelected ? selectedColor : normalColor, for: .normal)
      button.setTitleColor(isSelected ? selectedColor : normalColor, for: .selected)
      button.accessibilityTraits = isSelected ? [.button, .selected] : .button
      button.accessibilityValue = isSelected ? "已选中" : nil
      button.isAccessibilityElement = true
    }
    indicator.backgroundColor = theme.tint
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let count = max(buttons.count, 1)
    let width = bounds.width / CGFloat(count)
    for (index, button) in buttons.enumerated() {
      button.frame = CGRect(
        x: CGFloat(index) * width, y: 0, width: width, height: bounds.height)
    }
    let lineHeight: CGFloat = 2.5
    let lineWidth: CGFloat = usesAccessibilityHeight ? 32 : 28
    indicator.bounds = CGRect(x: 0, y: 0, width: lineWidth, height: lineHeight)
    indicator.center = CGPoint(
      x: indicatorCenterX(for: selectedIndex),
      y: bounds.height - lineHeight / 2
    )
    indicator.isHidden = items.isEmpty
  }

  private func indicatorCenterX(for index: Int) -> CGFloat {
    let count = max(buttons.count, 1)
    let width = bounds.width / CGFloat(count)
    let clamped = min(max(index, 0), max(count - 1, 0))
    return CGFloat(clamped) * width + width / 2
  }

  private func moveIndicator(animated: Bool) {
    guard bounds.width > 0 else { return }
    let targetX = indicatorCenterX(for: selectedIndex)
    guard abs(indicator.center.x - targetX) > 0.5 else { return }
    guard animated, !TiebaReduceMotion.isEnabled, window != nil else {
      indicator.center.x = targetX
      return
    }
    TiebaAnimation.animate(
      curve: .easeOut,
      duration: TiebaAnimationDuration.stateChange,
      options: [.beginFromCurrentState, .allowUserInteraction],
      animations: { [weak self] in
        self?.indicator.center.x = targetX
      }
    )
  }

  @objc private func handleButtonTap(_ sender: UIButton) {
    let index = sender.tag
    guard index >= 0, index < items.count else { return }
    onSelect?(index)
  }

  @objc private func handleTouchDown(_ sender: UIButton) {
    guard !TiebaReduceMotion.isEnabled else { return }
    UIView.animate(
      withDuration: TiebaAnimationDuration.microFeedback,
      delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]
    ) {
      sender.transform = CGAffineTransform(scaleX: 0.97, y: 0.97)
    }
  }

  @objc private func handleTouchUp(_ sender: UIButton) {
    guard sender.transform != .identity else { return }
    if TiebaReduceMotion.isEnabled {
      sender.transform = .identity
    } else {
      UIView.animate(
        withDuration: TiebaAnimationDuration.tapFeedback,
        delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]
      ) {
        sender.transform = .identity
      }
    }
  }
}

// MARK: - 按钮（10 圆角 / 44 命中 / 轻微按压反馈）

enum TiebaProfileButtonStyle {
  case primary
  case secondary
  case plain
  case destructive
}

final class TiebaProfilePressButton: UIButton {
  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      guard !TiebaReduceMotion.isEnabled else {
        transform = .identity
        return
      }
      UIView.animate(
        withDuration: TiebaAnimationDuration.microFeedback,
        delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]
      ) {
        self.transform = self.isHighlighted
          ? CGAffineTransform(scaleX: 0.97, y: 0.97) : .identity
      }
    }
  }
}

@MainActor
enum TiebaProfileButtons {
  /// 统一配置按钮（10pt 圆角，图标 + 文案，14 semibold，Dynamic Type）。
  static func configure(
    _ button: UIButton,
    title: String,
    systemImage: String? = nil,
    style: TiebaProfileButtonStyle,
    theme: TiebaChromeTheme = .current
  ) {
    var config: UIButton.Configuration
    switch style {
    case .primary, .secondary, .destructive:
      config = .filled()
    case .plain:
      config = .plain()
    }
    config.title = title
    if let systemImage {
      config.image = UIImage(
        systemName: systemImage,
        withConfiguration: UIImage.SymbolConfiguration(
          pointSize: TiebaDesignSystem.Typography.action, weight: .semibold))
      config.imagePadding = TiebaDesignSystem.Space.xs
    }
    config.imagePlacement = .leading
    config.titleLineBreakMode = .byWordWrapping
    config.titleAlignment = .center
    config.cornerStyle = .fixed
    config.background.cornerRadius = TiebaDesignSystem.Radius.media
    config.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.ms,
      leading: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.ms,
      trailing: TiebaDesignSystem.Space.m
    )
    let font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.action, weight: .semibold)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var out = incoming
      out.font = font
      return out
    }
    let scale = max(button.traitCollection.displayScale, 3)
    let borderWidth = TiebaDesignSystem.Surface.borderWidth(displayScale: scale)
    switch style {
    case .primary:
      config.baseBackgroundColor = theme.tint
      config.baseForegroundColor = theme.onTint
    case .secondary:
      config.baseForegroundColor = theme.labelColor
      config.baseBackgroundColor = theme.surface(.secondary)
      config.background.strokeColor = theme.cardBorder
      config.background.strokeWidth = borderWidth
    case .plain:
      config.baseForegroundColor = TiebaChromeTheme.accessibleForeground(
        from: theme.tint, on: theme.surface(.primary))
      config.background.backgroundColor = .clear
    case .destructive:
      config.baseForegroundColor = TiebaDangerTone.foreground
      config.baseBackgroundColor = TiebaDangerTone.subtleBackground
      config.background.strokeColor = theme.cardBorder
      config.background.strokeWidth = borderWidth
    }
    button.configuration = config
    button.titleLabel?.adjustsFontForContentSizeCategory = true
    button.titleLabel?.numberOfLines = 0
    button.titleLabel?.textAlignment = .center
    button.accessibilityLabel = title
  }

  static func make(
    title: String,
    systemImage: String? = nil,
    style: TiebaProfileButtonStyle,
    theme: TiebaChromeTheme = .current
  ) -> TiebaProfilePressButton {
    let button = TiebaProfilePressButton(type: .system)
    button.translatesAutoresizingMaskIntoConstraints = false
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: TiebaProfileMetrics.minTapHeight)
      .isActive = true
    configure(button, title: title, systemImage: systemImage, style: style, theme: theme)
    return button
  }
}

// MARK: - 通用管理行（图标 + 标题 + 副标题 + 尾随）

final class TiebaProfileRowControl: UIControl {
  private let iconView = UIImageView()
  private let iconBox = UIView()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let trailingLabel = UILabel()
  private let chevronView = UIImageView()
  private let textStack = UIStackView()
  private let stack = UIStackView()
  private let separator = TiebaProfileHairlineView()
  private var iconName: String?
  private var destructive = false

  var onTap: (() -> Void)?

  /// 内容容器：需要自定义右侧控件时可加入 `stack`（例如开关/输入）。
  let accessoryStack = UIStackView()

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear

    iconBox.translatesAutoresizingMaskIntoConstraints = false
    iconBox.layer.cornerRadius = TiebaDesignSystem.Radius.media
    iconBox.layer.cornerCurve = .continuous
    iconBox.backgroundColor = .clear
    iconBox.isUserInteractionEnabled = false
    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.contentMode = .scaleAspectFit
    iconBox.addSubview(iconView)

    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping

    subtitleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular)
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = TiebaSelectionTone.secondaryText
    subtitleLabel.numberOfLines = 0
    subtitleLabel.lineBreakMode = .byWordWrapping

    textStack.axis = .vertical
    textStack.alignment = .leading
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.isUserInteractionEnabled = false
    titleLabel.isUserInteractionEnabled = false
    subtitleLabel.isUserInteractionEnabled = false
    textStack.addArrangedSubview(titleLabel)
    textStack.addArrangedSubview(subtitleLabel)

    trailingLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular)
    trailingLabel.adjustsFontForContentSizeCategory = true
    trailingLabel.textColor = TiebaSelectionTone.secondaryText
    trailingLabel.textAlignment = .right
    trailingLabel.numberOfLines = 0
    trailingLabel.isUserInteractionEnabled = false
    trailingLabel.setContentHuggingPriority(.required, for: .horizontal)
    trailingLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    chevronView.translatesAutoresizingMaskIntoConstraints = false
    chevronView.image = UIImage(
      systemName: "chevron.right",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
    chevronView.tintColor = TiebaSelectionTone.tertiaryText
    chevronView.contentMode = .center
    chevronView.isUserInteractionEnabled = false
    chevronView.setContentHuggingPriority(.required, for: .horizontal)
    chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)

    accessoryStack.axis = .horizontal
    accessoryStack.alignment = .center
    accessoryStack.spacing = TiebaDesignSystem.Space.s
    accessoryStack.isUserInteractionEnabled = true
    accessoryStack.setContentHuggingPriority(.required, for: .horizontal)
    accessoryStack.setContentCompressionResistancePriority(.required, for: .horizontal)

    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = TiebaDesignSystem.Space.ms
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.isUserInteractionEnabled = true
    stack.addArrangedSubview(iconBox)
    stack.addArrangedSubview(textStack)
    stack.addArrangedSubview(trailingLabel)
    stack.addArrangedSubview(accessoryStack)
    stack.addArrangedSubview(chevronView)
    addSubview(stack)

    separator.isUserInteractionEnabled = false
    addSubview(separator)

    // 让子控件（如开关）接收触摸，整行点击由控件自身处理。
    accessoryStack.isUserInteractionEnabled = true

    NSLayoutConstraint.activate([
      iconBox.widthAnchor.constraint(equalToConstant: 30),
      iconBox.heightAnchor.constraint(equalToConstant: 30),
      iconView.widthAnchor.constraint(equalToConstant: 19),
      iconView.heightAnchor.constraint(equalToConstant: 19),
      iconView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
      iconView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),

      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: TiebaProfileMetrics.rowPaddingV),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaProfileMetrics.rowPaddingV),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 52),

      separator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      separator.trailingAnchor.constraint(equalTo: trailingAnchor),
      separator.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    isAccessibilityElement = true
    accessibilityTraits = .button
    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    addTarget(self, action: #selector(handleDown), for: .touchDown)
    addTarget(
      self, action: #selector(handleUp),
      for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
    )
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(
    title: String,
    subtitle: String? = nil,
    icon: String? = nil,
    trailingText: String? = nil,
    showsChevron: Bool = true,
    destructive: Bool = false,
    showsSeparator: Bool = true,
    isEnabled: Bool = true
  ) {
    self.iconName = icon
    self.destructive = destructive
    self.isEnabled = isEnabled
    alpha = isEnabled ? 1 : 0.45
    titleLabel.text = title
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    subtitleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular)
    subtitleLabel.text = subtitle
    subtitleLabel.isHidden = (subtitle ?? "").isEmpty
    trailingLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular)
    trailingLabel.text = trailingText
    trailingLabel.isHidden = (trailingText ?? "").isEmpty
    chevronView.isHidden = !showsChevron
    iconBox.isHidden = icon == nil
    if let icon {
      iconView.image = UIImage(
        systemName: icon,
        withConfiguration: UIImage.SymbolConfiguration(
          pointSize: TiebaDesignSystem.Typography.body, weight: .regular))
    } else {
      iconView.image = nil
    }
    separator.isHidden = !showsSeparator
    applyTheme()
    accessibilityLabel = [title, subtitle, trailingText].compactMap { $0 }.filter { !$0.isEmpty }
      .joined(separator: "，")
    accessibilityTraits = isEnabled ? .button : [.button, .notEnabled]
  }

  func applyTheme() {
    titleLabel.textColor = destructive ? TiebaDangerTone.foreground : .label
    subtitleLabel.textColor = TiebaSelectionTone.secondaryText
    trailingLabel.textColor = TiebaSelectionTone.secondaryText
    chevronView.tintColor = TiebaSelectionTone.tertiaryText
    iconView.tintColor = destructive ? TiebaDangerTone.foreground : TiebaSelectionTone.secondaryText
    separator.applyTheme()
  }

  @objc private func handleTap() {
    guard isEnabled else { return }
    onTap?()
  }

  @objc private func handleDown() {
    guard isEnabled else { return }
    backgroundColor = TiebaChromeTheme.current.surface(.secondary)
  }

  @objc private func handleUp() {
    backgroundColor = .clear
  }
}

// MARK: - 分组标题

enum TiebaProfileSectionHeader {
  @MainActor
  static func make(_ text: String) -> UILabel {
    let label = UILabel()
    label.text = text
    label.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .semibold)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = TiebaSelectionTone.secondaryText
    label.numberOfLines = 0
    label.accessibilityTraits = .header
    return label
  }
}

// MARK: - 6 圆角轻量标签（屏蔽词 / 状态标签，命中区 44）

final class TiebaProfileTagView: UIView {
  private let titleLabel = UILabel()
  private let deleteButton = UIButton(type: .system)
  private let pill = UIView()
  private let deleteHandler: (() -> Void)?
  private let tapHandler: (() -> Void)?
  private let destructiveTint: Bool
  private let showsDelete: Bool
  private var traitRegistration: UITraitChangeRegistration?

  private static let visualHeight: CGFloat = 32

  init(
    title: String,
    showsDelete: Bool = false,
    destructiveTint: Bool = false,
    onTap: (() -> Void)? = nil,
    onDelete: (() -> Void)? = nil
  ) {
    self.tapHandler = onTap
    self.deleteHandler = onDelete
    self.destructiveTint = destructiveTint
    self.showsDelete = showsDelete
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear

    pill.translatesAutoresizingMaskIntoConstraints = false
    pill.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    pill.layer.cornerCurve = .continuous
    pill.layer.borderWidth = TiebaDesignSystem.Surface.borderWidth(displayScale: 3)
    pill.isUserInteractionEnabled = false
    addSubview(pill)

    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.text = title
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.action, weight: .regular)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = destructiveTint ? TiebaDangerTone.foreground : .label
    titleLabel.numberOfLines = 1
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    pill.addSubview(titleLabel)

    deleteButton.translatesAutoresizingMaskIntoConstraints = false
    deleteButton.setImage(
      UIImage(
        systemName: "xmark",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)),
      for: .normal)
    deleteButton.tintColor = TiebaSelectionTone.secondaryText
    deleteButton.accessibilityLabel = "删除\(title)"
    deleteButton.isHidden = !showsDelete
    deleteButton.addTarget(self, action: #selector(handleDelete), for: .touchUpInside)
    deleteButton.isUserInteractionEnabled = true
    pill.addSubview(deleteButton)

    let pillHeight: CGFloat = Self.visualHeight
    var constraints: [NSLayoutConstraint] = [
      heightAnchor.constraint(greaterThanOrEqualToConstant: TiebaProfileMetrics.minTapHeight),
      pill.centerYAnchor.constraint(equalTo: centerYAnchor),
      pill.leadingAnchor.constraint(equalTo: leadingAnchor),
      pill.trailingAnchor.constraint(equalTo: trailingAnchor),
      pill.heightAnchor.constraint(equalToConstant: pillHeight),
      pill.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: (44 - pillHeight) / 2),

      titleLabel.leadingAnchor.constraint(
        equalTo: pill.leadingAnchor, constant: TiebaDesignSystem.Space.ms),
      titleLabel.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
      titleLabel.topAnchor.constraint(greaterThanOrEqualTo: pill.topAnchor, constant: TiebaDesignSystem.Space.xs),
    ]
    if showsDelete {
      constraints += [
        titleLabel.trailingAnchor.constraint(
          lessThanOrEqualTo: deleteButton.leadingAnchor, constant: -TiebaDesignSystem.Space.xs),
        deleteButton.trailingAnchor.constraint(
          equalTo: pill.trailingAnchor, constant: -TiebaDesignSystem.Space.xs),
        deleteButton.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
        deleteButton.widthAnchor.constraint(equalToConstant: 32),
        deleteButton.heightAnchor.constraint(equalToConstant: 32),
      ]
      self.heightAnchor.constraint(greaterThanOrEqualToConstant: TiebaProfileMetrics.minTapHeight)
        .isActive = true
      titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    } else {
      constraints.append(
        titleLabel.trailingAnchor.constraint(
          lessThanOrEqualTo: pill.trailingAnchor, constant: -TiebaDesignSystem.Space.ms)
      )
      titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    NSLayoutConstraint.activate(constraints)

    if onTap != nil {
      let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
      tap.cancelsTouchesInView = false
      addGestureRecognizer(tap)
      isAccessibilityElement = true
      accessibilityTraits = .button
      accessibilityLabel = title
    } else {
      isAccessibilityElement = false
    }
    applyTheme()
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self,
    ]) { (view: TiebaProfileTagView, _: UITraitCollection) in
      view.applyTheme()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    applyTheme()
  }

  func applyTheme() {
    let theme = TiebaChromeTheme.current
    pill.backgroundColor = theme.surface(.secondary)
    pill.layer.borderColor = TiebaSelectionTone.fieldBorder.resolvedColor(with: traitCollection).cgColor
    pill.layer.borderWidth = TiebaDesignSystem.Surface.borderWidth(
      displayScale: traitCollection.displayScale > 0 ? traitCollection.displayScale : 3)
    titleLabel.textColor = destructiveTint ? TiebaDangerTone.foreground : .label
    deleteButton.tintColor = TiebaSelectionTone.secondaryText
  }

  @objc private func handleTap() {
    guard let tapHandler else { return }
    TiebaSceneHaptics.fire("press")
    tapHandler()
  }

  @objc private func handleDelete() {
    TiebaSceneHaptics.fire("press")
    deleteHandler?()
  }
}

// MARK: - 空态 / 未登录引导（保持页面上下文，支持按钮）

final class TiebaProfileEmptyStateView: UIView {
  private let iconView = UIImageView()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let button = TiebaProfilePressButton(type: .system)
  private let stack = UIStackView()
  private var onButton: (() -> Void)?
  private var buttonTitle: String?
  private var buttonImage: String?
  private var buttonStyle: TiebaProfileButtonStyle = .primary

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.contentMode = .scaleAspectFit
    iconView.tintColor = TiebaSelectionTone.tertiaryText

    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 0
    titleLabel.textAlignment = .center

    subtitleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = TiebaSelectionTone.secondaryText
    subtitleLabel.numberOfLines = 0
    subtitleLabel.textAlignment = .center

    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = TiebaDesignSystem.Space.s
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(iconView)
    stack.setCustomSpacing(TiebaDesignSystem.Space.ms, after: iconView)
    stack.addArrangedSubview(titleLabel)
    stack.addArrangedSubview(subtitleLabel)
    stack.setCustomSpacing(TiebaDesignSystem.Space.m, after: subtitleLabel)
    stack.addArrangedSubview(button)
    addSubview(stack)

    button.translatesAutoresizingMaskIntoConstraints = false
    button.addTarget(self, action: #selector(handleButton), for: .touchUpInside)
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: TiebaProfileMetrics.minTapHeight)
      .isActive = true
    NSLayoutConstraint.activate([
      iconView.widthAnchor.constraint(equalToConstant: 40),
      iconView.heightAnchor.constraint(equalToConstant: 40),
      stack.centerXAnchor.constraint(equalTo: centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      stack.leadingAnchor.constraint(
        greaterThanOrEqualTo: leadingAnchor, constant: TiebaDesignSystem.Space.l),
      stack.trailingAnchor.constraint(
        lessThanOrEqualTo: trailingAnchor, constant: -TiebaDesignSystem.Space.l),
      stack.topAnchor.constraint(
        greaterThanOrEqualTo: topAnchor, constant: TiebaDesignSystem.Space.m
      ).withPriority(UILayoutPriority(750)),
      stack.bottomAnchor.constraint(
        lessThanOrEqualTo: bottomAnchor, constant: -TiebaDesignSystem.Space.m
      ).withPriority(UILayoutPriority(750)),
      stack.widthAnchor.constraint(lessThanOrEqualToConstant: 320).withPriority(UILayoutPriority(750)),
      button.widthAnchor.constraint(greaterThanOrEqualToConstant: 132),
    ])
    isAccessibilityElement = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(
    icon: String,
    title: String,
    subtitle: String,
    buttonTitle: String? = nil,
    buttonImage: String? = nil,
    buttonStyle: TiebaProfileButtonStyle = .primary,
    onButton: (() -> Void)? = nil
  ) {
    iconView.image = UIImage(
      systemName: icon,
      withConfiguration: UIImage.SymbolConfiguration(
        pointSize: TiebaDesignSystem.Typography.titleLarge, weight: .regular))
    titleLabel.text = title
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold)
    subtitleLabel.text = subtitle
    subtitleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    subtitleLabel.isHidden = subtitle.isEmpty
    self.onButton = onButton
    self.buttonTitle = buttonTitle
    self.buttonImage = buttonImage
    self.buttonStyle = buttonStyle
    if let buttonTitle, !buttonTitle.isEmpty {
      button.isHidden = false
      TiebaProfileButtons.configure(
        button, title: buttonTitle, systemImage: buttonImage, style: buttonStyle)
    } else {
      button.isHidden = true
    }
    accessibilityLabel = [title, subtitle].filter { !$0.isEmpty }.joined(separator: "，")
  }

  func applyTheme() {
    iconView.tintColor = TiebaSelectionTone.tertiaryText
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold)
    subtitleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    subtitleLabel.textColor = TiebaSelectionTone.secondaryText
    if !button.isHidden, let buttonTitle, !buttonTitle.isEmpty {
      TiebaProfileButtons.configure(
        button, title: buttonTitle, systemImage: buttonImage, style: buttonStyle)
    }
  }

  @objc private func handleButton() {
    TiebaSceneHaptics.fire("press")
    onButton?()
  }
}

private extension NSLayoutConstraint {
  func withPriority(_ priority: UILayoutPriority) -> NSLayoutConstraint {
    self.priority = priority
    return self
  }
}

// MARK: - 自定义骨架容器（几何与真实页面同构 + 统一扫光）

class TiebaProfileSkeletonContainerView: UIView {
  private(set) var bones: [TiebaSkeletonBoneView] = []
  private var isPulsing = false
  private var observers: [NSObjectProtocol] = []

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear
    isAccessibilityElement = true
    accessibilityLabel = "内容加载中"
    accessibilityTraits = .updatesFrequently
    clipsToBounds = true
    let center = NotificationCenter.default
    for name in [
      UIApplication.didEnterBackgroundNotification,
      UIApplication.willEnterForegroundNotification,
      UIApplication.didBecomeActiveNotification,
      UIAccessibility.reduceMotionStatusDidChangeNotification,
      .NSProcessInfoPowerStateDidChange,
    ] {
      let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.updatePulse() }
      }
      observers.append(token)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  isolated deinit {
    for token in observers { NotificationCenter.default.removeObserver(token) }
  }

  /// 造一个骨块（统一占位色 + 高光）。
  func makeBone(radius: CGFloat = TiebaDesignSystem.Radius.micro) -> TiebaSkeletonBoneView {
    let bone = TiebaSkeletonBoneView(radius: radius)
    bone.translatesAutoresizingMaskIntoConstraints = false
    bone.backgroundColor = .systemGray5
    bone.setShimmerHighlight(UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor.white.withAlphaComponent(0.14)
        : UIColor.white.withAlphaComponent(0.55)
    })
    bones.append(bone)
    if isPulsing {
      bone.setShimmering(true, delay: Double((bones.count - 1) % 8) * 0.08)
    }
    return bone
  }

  func makeBar(height: CGFloat, radius: CGFloat = TiebaDesignSystem.Radius.micro) -> UIView {
    let view = makeBone(radius: radius)
    view.heightAnchor.constraint(equalToConstant: height).isActive = true
    return view
  }

  override var isHidden: Bool {
    didSet { updatePulse() }
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    updatePulse()
  }

  private func updatePulse() {
    let shouldRun = TiebaReduceMotion.allowsDecorations
      && !isHidden
      && window != nil
      && !ProcessInfo.processInfo.isLowPowerModeEnabled
      && UIApplication.shared.applicationState == .active
    guard shouldRun != isPulsing else { return }
    isPulsing = shouldRun
    for (index, bone) in bones.enumerated() {
      bone.setShimmering(shouldRun, delay: shouldRun ? Double(index % 8) * 0.08 : 0)
    }
  }
}

// MARK: - 小型状态标签（6 圆角 / 11 semibold / 主色 12% 底）

final class TiebaProfileStatusTagView: UIView {
  private let label = UILabel()
  private let customTint: UIColor?
  private var traitRegistration: UITraitChangeRegistration?

  init(text: String, tint: UIColor? = nil) {
    self.customTint = tint
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    layer.cornerRadius = TiebaDesignSystem.Radius.micro
    layer.cornerCurve = .continuous
    clipsToBounds = true
    label.translatesAutoresizingMaskIntoConstraints = false
    label.text = text
    label.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.caption, weight: .semibold)
    label.adjustsFontForContentSizeCategory = true
    label.numberOfLines = 0
    label.lineBreakMode = .byWordWrapping
    addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.s),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.s),
      label.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.xs),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
    ])
    isAccessibilityElement = false
    applyTheme()
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self,
    ]) { (view: TiebaProfileStatusTagView, _: UITraitCollection) in
      view.applyTheme()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func setText(_ text: String) {
    label.text = text
  }

  func applyTheme() {
    let theme = TiebaChromeTheme.current
    let color = customTint ?? theme.tint
    backgroundColor = color.resolvedColor(with: traitCollection).withAlphaComponent(0.12)
    label.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.caption, weight: .semibold)
    label.textColor = TiebaChromeTheme.accessibleForeground(
      from: color, on: theme.surface(.primary))
  }
}

// MARK: - 圆形头像占位（未登录 / 空账号）

final class TiebaProfileAvatarPlaceholderView: UIView {
  private let iconView = UIImageView()
  private var traitRegistration: UITraitChangeRegistration?

  init(size: CGFloat, symbol: String = "person.fill") {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    layer.cornerRadius = size / 2
    layer.cornerCurve = .continuous
    clipsToBounds = true
    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.image = UIImage(
      systemName: symbol,
      withConfiguration: UIImage.SymbolConfiguration(
        pointSize: size * 0.4, weight: .regular))
    iconView.contentMode = .scaleAspectFit
    iconView.tintColor = TiebaSelectionTone.tertiaryText
    addSubview(iconView)
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: size),
      heightAnchor.constraint(equalToConstant: size),
      iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
      iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    isAccessibilityElement = false
    applyTheme()
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self,
    ]) { (view: TiebaProfileAvatarPlaceholderView, _: UITraitCollection) in
      view.applyTheme()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme() {
    backgroundColor = TiebaChromeTheme.current.surface(.secondary)
    iconView.tintColor = TiebaSelectionTone.tertiaryText
  }
}
