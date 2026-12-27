// TiebaSettingsRows —— 设置中心专用行组件（中性、可访问、Dynamic Type / AX 友好）
//
// 所有可交互行最小命中高度 44pt；文字允许换行不截断；AX 字号档位下标题与
// 右侧状态改为上下排布，避免挤压。开关 / 选择器保持「受控」语义：先上报意图，
// 页面写库成功再更新状态，失败由页面显式回弹。
import UIKit

@MainActor
protocol TiebaSettingsMenuRow: AnyObject {
  var menuIcon: TiebaMenuIconView { get }
}

// MARK: - 链接行（标题 + 简短说明 + 右侧真实状态 + 披露箭头）

final class TiebaSettingsLinkRow: UIControl, TiebaSettingsThemed, TiebaSettingsMenuRow {
  let menuIcon = TiebaMenuIconView()
  private lazy var minimumHeight = heightAnchor.constraint(greaterThanOrEqualToConstant: 52)
  private let titleLabel = UILabel()
  private let detailLabel = UILabel()
  let statusLabel = UILabel()
  private let chevronView = UIImageView()
  private let headerRow = UIStackView()
  private let textStack = UIStackView()
  private let rootStack = UIStackView()
  private let titleFirstLineGuide = UILayoutGuide()

  private lazy var rootTrailingToChevron = rootStack.trailingAnchor.constraint(
    equalTo: chevronView.leadingAnchor, constant: -TiebaDesignSystem.Space.s)
  private lazy var rootTrailingToEdge = rootStack.trailingAnchor.constraint(
    equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m)
  private lazy var titleFirstLineHeight = titleFirstLineGuide.heightAnchor.constraint(
    equalToConstant: 20)

  private var lastAccessibilityLayout: Bool?

  var onTap: (() -> Void)?
  var showsChevron = true
  var firesPressHaptic = true

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear

    titleLabel.numberOfLines = 0
    titleLabel.font = TiebaSettingsStyle.rowTitleFont()
    titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

    detailLabel.numberOfLines = 0
    detailLabel.font = TiebaSettingsStyle.detailFont()
    detailLabel.isHidden = true

    statusLabel.numberOfLines = 0
    statusLabel.font = TiebaSettingsStyle.statusFont()
    statusLabel.textAlignment = .right
    statusLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    statusLabel.isHidden = true

    chevronView.image = UIImage(
      systemName: "chevron.forward",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
    )
    chevronView.contentMode = .center
    chevronView.setContentHuggingPriority(.required, for: .horizontal)
    chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)
    chevronView.isAccessibilityElement = false

    headerRow.axis = .horizontal
    headerRow.spacing = TiebaDesignSystem.Space.s
    headerRow.alignment = .firstBaseline
    headerRow.addArrangedSubview(titleLabel)
    headerRow.addArrangedSubview(statusLabel)

    textStack.axis = .vertical
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.alignment = .fill
    textStack.addArrangedSubview(headerRow)
    textStack.addArrangedSubview(detailLabel)

    rootStack.axis = .horizontal
    rootStack.spacing = TiebaDesignSystem.Space.s
    rootStack.alignment = .center
    rootStack.addArrangedSubview(menuIcon)
    rootStack.setCustomSpacing(12, after: menuIcon)
    rootStack.addArrangedSubview(textStack)
    rootStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(rootStack)

    // 披露箭头不再按整行垂直居中：带说明的 68pt 行要贴着标题首行中心（AX 下
    // 标题/状态换行排布时同样对齐首行），说明文字向下延伸时不把箭头拽到中间。
    chevronView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(chevronView)
    addLayoutGuide(titleFirstLineGuide)

    NSLayoutConstraint.activate([
      rootStack.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      rootStack.topAnchor.constraint(
        equalTo: topAnchor, constant: 10),
      rootStack.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -10),
      minimumHeight,

      titleFirstLineGuide.topAnchor.constraint(equalTo: titleLabel.topAnchor),
      titleFirstLineGuide.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
      titleFirstLineGuide.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
      titleFirstLineHeight,

      chevronView.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      chevronView.centerYAnchor.constraint(equalTo: titleFirstLineGuide.centerYAnchor),
    ])
    updateChevronLayout()

    titleLabel.isAccessibilityElement = false
    detailLabel.isAccessibilityElement = false
    statusLabel.isAccessibilityElement = false
    isAccessibilityElement = true
    accessibilityTraits = .button

    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    applySettingsAppearance()
    updateResponsiveLayout()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(
    title: String,
    icon: TiebaMenuIcon? = nil,
    detail: String? = nil,
    status: String? = nil,
    showsChevron: Bool = true,
    enabled: Bool = true
  ) {
    menuIcon.configure(icon)
    titleLabel.text = title
    detailLabel.text = detail
    detailLabel.isHidden = (detail?.isEmpty ?? true)
    minimumHeight.constant = detailLabel.isHidden ? 52 : 68
    statusLabel.text = status
    statusLabel.isHidden = (status?.isEmpty ?? true)
    self.showsChevron = showsChevron
    isEnabled = enabled
    updateChevronLayout()
    applySettingsAppearance()
    updateAccessibility()
  }

  func setStatus(_ status: String?) {
    statusLabel.text = status
    statusLabel.isHidden = (status?.isEmpty ?? true)
    updateAccessibility()
  }

  func setDetail(_ detail: String?) {
    detailLabel.text = detail
    detailLabel.isHidden = (detail?.isEmpty ?? true)
    minimumHeight.constant = detailLabel.isHidden ? 52 : 68
    updateAccessibility()
  }

  func setRowEnabled(_ enabled: Bool) {
    guard isEnabled != enabled else { return }
    isEnabled = enabled
    updateChevronLayout()
    applySettingsAppearance()
    updateAccessibility()
  }

  private func updateChevronLayout() {
    let visible = showsChevron && isEnabled
    chevronView.isHidden = !visible
    titleFirstLineHeight.constant = ceil(titleLabel.font.lineHeight)
    if visible {
      rootTrailingToEdge.isActive = false
      rootTrailingToChevron.isActive = true
    } else {
      rootTrailingToChevron.isActive = false
      rootTrailingToEdge.isActive = true
    }
  }

  private func updateAccessibility() {
    accessibilityLabel = titleLabel.text
    let hasStatus = statusLabel.text?.isEmpty == false && !statusLabel.isHidden
    let hasDetail = detailLabel.text?.isEmpty == false && !detailLabel.isHidden
    accessibilityHint = hasDetail ? detailLabel.text : nil
    accessibilityValue = hasStatus ? statusLabel.text : nil
    accessibilityTraits = isEnabled ? .button : [.button, .notEnabled]
  }

  @objc private func handleTap() {
    guard isEnabled else { return }
    if firesPressHaptic { TiebaSceneHaptics.fire("press") }
    onTap?()
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01, isEnabled,
      self.point(inside: point, with: event)
    else { return nil }
    return self
  }

  override var isHighlighted: Bool {
    didSet {
      guard isEnabled else { return }
      backgroundColor = isHighlighted ? TiebaSettingsStyle.pressedFill : .clear
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let lineHeight = ceil(titleLabel.font.lineHeight)
    if abs(titleFirstLineHeight.constant - lineHeight) > 0.5 {
      titleFirstLineHeight.constant = lineHeight
    }
    updateResponsiveLayout()
  }

  private func updateResponsiveLayout() {
    let isAX = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      || (!statusLabel.isHidden && titleLabel.intrinsicContentSize.width
        + statusLabel.intrinsicContentSize.width + 8 > headerRow.bounds.width)
    guard lastAccessibilityLayout != isAX else { return }
    lastAccessibilityLayout = isAX
    if isAX {
      headerRow.axis = .vertical
      headerRow.alignment = .fill
      headerRow.spacing = TiebaDesignSystem.Space.xxs
      statusLabel.textAlignment = .natural
    } else {
      headerRow.axis = .horizontal
      headerRow.alignment = .firstBaseline
      headerRow.spacing = TiebaDesignSystem.Space.s
      statusLabel.textAlignment = .right
    }
  }

  func applySettingsAppearance() {
    menuIcon.alpha = isEnabled ? 1 : 0.45
    titleLabel.textColor = isEnabled ? TiebaSettingsStyle.label : TiebaSettingsStyle.tertiaryLabel
    detailLabel.textColor = isEnabled ? TiebaSettingsStyle.metadata : TiebaSettingsStyle.tertiaryLabel
    statusLabel.textColor = isEnabled ? TiebaSettingsStyle.metadata : TiebaSettingsStyle.tertiaryLabel
    chevronView.tintColor = TiebaSettingsStyle.tertiaryLabel
  }
}

// MARK: - 动作 / 按钮行（链接、系统设置、破坏性确认）

final class TiebaSettingsActionRow: UIControl, TiebaSettingsThemed {
  enum Style {
    case brand
    case destructive
    case neutral
  }

  private let titleLabel = UILabel()
  private let detailLabel = UILabel()
  private let trailingIcon = UIImageView()
  private let textStack = UIStackView()
  private let rootStack = UIStackView()
  private var actionStyle: Style = .brand
  private var showsChevron = false

  var onTap: (() -> Void)?
  var firesPressHaptic = true

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear

    titleLabel.numberOfLines = 0
    titleLabel.font = TiebaSettingsStyle.actionFont()

    detailLabel.numberOfLines = 0
    detailLabel.font = TiebaSettingsStyle.detailFont()
    detailLabel.isHidden = true

    trailingIcon.contentMode = .center
    trailingIcon.setContentHuggingPriority(.required, for: .horizontal)
    trailingIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
    trailingIcon.isAccessibilityElement = false

    textStack.axis = .vertical
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.alignment = .fill
    textStack.addArrangedSubview(titleLabel)
    textStack.addArrangedSubview(detailLabel)

    rootStack.axis = .horizontal
    rootStack.spacing = TiebaDesignSystem.Space.s
    rootStack.alignment = .center
    rootStack.addArrangedSubview(textStack)
    rootStack.addArrangedSubview(trailingIcon)
    rootStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(rootStack)

    NSLayoutConstraint.activate([
      rootStack.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      rootStack.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      rootStack.topAnchor.constraint(
        equalTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      rootStack.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])

    titleLabel.isAccessibilityElement = false
    detailLabel.isAccessibilityElement = false
    isAccessibilityElement = true
    accessibilityTraits = .button

    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    applySettingsAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(
    title: String,
    detail: String? = nil,
    style: Style,
    showsChevron: Bool = false,
    enabled: Bool = true
  ) {
    titleLabel.text = title
    detailLabel.text = detail
    detailLabel.isHidden = (detail?.isEmpty ?? true)
    actionStyle = style
    self.showsChevron = showsChevron
    isEnabled = enabled
    if showsChevron {
      trailingIcon.image = UIImage(
        systemName: "chevron.forward",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
      )
    } else {
      trailingIcon.image = nil
    }
    trailingIcon.isHidden = !showsChevron || !enabled
    applySettingsAppearance()
    updateAccessibility()
  }

  func setTitle(_ title: String) {
    titleLabel.text = title
    updateAccessibility()
  }

  func setRowEnabled(_ enabled: Bool) {
    guard isEnabled != enabled else { return }
    isEnabled = enabled
    trailingIcon.isHidden = !showsChevron || !enabled
    applySettingsAppearance()
    updateAccessibility()
  }

  private func updateAccessibility() {
    accessibilityLabel = titleLabel.text
    accessibilityValue = nil
    accessibilityHint = detailLabel.isHidden ? nil : detailLabel.text
    accessibilityTraits = isEnabled ? .button : [.button, .notEnabled]
  }

  @objc private func handleTap() {
    guard isEnabled else { return }
    if firesPressHaptic { TiebaSceneHaptics.fire("press") }
    onTap?()
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01, isEnabled,
      self.point(inside: point, with: event)
    else { return nil }
    return self
  }

  override var isHighlighted: Bool {
    didSet {
      guard isEnabled else { return }
      backgroundColor = isHighlighted ? TiebaSettingsStyle.pressedFill : .clear
    }
  }

  func applySettingsAppearance() {
    switch actionStyle {
    case .brand:
      titleLabel.textColor = isEnabled ? TiebaSettingsStyle.brandOnCard : TiebaSettingsStyle.tertiaryLabel
    case .destructive:
      titleLabel.textColor = isEnabled ? TiebaSettingsStyle.danger : TiebaSettingsStyle.tertiaryLabel
    case .neutral:
      titleLabel.textColor = isEnabled ? TiebaSettingsStyle.label : TiebaSettingsStyle.tertiaryLabel
    }
    detailLabel.textColor = isEnabled ? TiebaSettingsStyle.metadata : TiebaSettingsStyle.tertiaryLabel
    trailingIcon.tintColor = isEnabled ? TiebaSettingsStyle.metadata : TiebaSettingsStyle.tertiaryLabel
  }
}

// MARK: - 开关行（开关本体承担 VoiceOver 语义；整行可按需点按切换）

/// 系统 UISwitch 本体高 31pt；命中区上下外扩到 44pt，满足最小触控高度。
private final class TiebaSettingsSwitch: UISwitch {
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard super.point(inside: point, with: event) else {
      let target: CGFloat = 44
      let dy = min(0, (bounds.height - target) / 2)
      let dx = min(0, (bounds.width - target) / 2)
      return bounds.insetBy(dx: dx, dy: dy).contains(point)
    }
    return true
  }
}

final class TiebaSettingsToggleRow: UIControl, TiebaSettingsThemed, TiebaSettingsMenuRow {
  let menuIcon = TiebaMenuIconView()
  private lazy var minimumHeight = heightAnchor.constraint(greaterThanOrEqualToConstant: 52)
  private let titleLabel = UILabel()
  private let detailLabel = UILabel()
  private let toggle = TiebaSettingsSwitch()
  private let failureLabel = UILabel()
  private let textStack = UIStackView()
  private let rootStack = UIStackView()

  var onToggle: ((Bool) -> Void)?
  var tapsRowToggle = true
  private(set) var rowID: String?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear

    titleLabel.numberOfLines = 0
    titleLabel.font = TiebaSettingsStyle.rowTitleFont()
    detailLabel.numberOfLines = 0
    detailLabel.font = TiebaSettingsStyle.detailFont()
    detailLabel.isHidden = true

    toggle.addTarget(self, action: #selector(toggleChanged), for: .valueChanged)
    failureLabel.numberOfLines = 0
    failureLabel.font = TiebaSettingsStyle.detailFont()
    failureLabel.textColor = TiebaSettingsStyle.danger
    failureLabel.text = "保存失败，已恢复原设置，请重试"
    failureLabel.isHidden = true
    toggle.setContentHuggingPriority(.required, for: .horizontal)
    toggle.setContentCompressionResistancePriority(.required, for: .horizontal)

    textStack.axis = .vertical
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.alignment = .fill
    textStack.addArrangedSubview(titleLabel)
    textStack.addArrangedSubview(detailLabel)
    textStack.addArrangedSubview(failureLabel)

    rootStack.axis = .horizontal
    rootStack.spacing = TiebaDesignSystem.Space.ms
    rootStack.alignment = .center
    rootStack.addArrangedSubview(menuIcon)
    rootStack.setCustomSpacing(12, after: menuIcon)
    rootStack.addArrangedSubview(textStack)
    rootStack.addArrangedSubview(toggle)
    rootStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(rootStack)

    NSLayoutConstraint.activate([
      rootStack.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      rootStack.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      rootStack.topAnchor.constraint(
        equalTo: topAnchor, constant: 10),
      rootStack.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -10),
      minimumHeight,
    ])

    titleLabel.isAccessibilityElement = false
    detailLabel.isAccessibilityElement = false
    isAccessibilityElement = false

    addTarget(self, action: #selector(rowTapped), for: .touchUpInside)
    applySettingsAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(
    id: String? = nil,
    title: String,
    icon: TiebaMenuIcon? = nil,
    detail: String? = nil,
    isOn: Bool,
    enabled: Bool = true,
    tapsRowToggle: Bool = true
  ) {
    rowID = id
    menuIcon.configure(icon)
    titleLabel.text = title
    detailLabel.text = detail
    detailLabel.isHidden = (detail?.isEmpty ?? true)
    minimumHeight.constant = detailLabel.isHidden ? 52 : 68
    self.tapsRowToggle = tapsRowToggle
    isEnabled = enabled
    toggle.setOn(isOn, animated: false)
    failureLabel.isHidden = true
    toggle.isEnabled = enabled
    toggle.accessibilityIdentifier = id
    toggle.accessibilityLabel = title
    toggle.accessibilityHint = detail
    applySettingsAppearance()
  }

  func setOn(_ on: Bool, animated: Bool) {
    toggle.setOn(on, animated: animated && !TiebaReduceMotion.isEnabled)
  }

  var isOn: Bool { toggle.isOn }

  func setRowEnabled(_ enabled: Bool) {
    isEnabled = enabled
    toggle.isEnabled = enabled
    applySettingsAppearance()
  }

  func setTitle(_ title: String) {
    titleLabel.text = title
    toggle.accessibilityLabel = title
  }

  func setDetail(_ detail: String?) {
    detailLabel.text = detail
    detailLabel.isHidden = (detail?.isEmpty ?? true)
    minimumHeight.constant = detailLabel.isHidden ? 52 : 68
    toggle.accessibilityHint = detail
  }

  /// VoiceOver 下显式声明开关的标签/状态/提示（状态读模型真值，不读瞬时控件状态）。
  func applySwitchAccessibility(label: String, value: String?, hint: String?) {
    toggle.accessibilityLabel = label
    toggle.accessibilityValue = value
    toggle.accessibilityHint = hint
  }

  @objc private func toggleChanged() {
    guard isEnabled else { return }
    let requested = toggle.isOn
    failureLabel.isHidden = true
    onToggle?(requested)
    failureLabel.isHidden = toggle.isOn == requested
    if !failureLabel.isHidden {
      let state = toggle.isOn ? "开启" : "关闭"
      UIAccessibility.post(notification: .announcement,
        argument: "\(titleLabel.text ?? "开关")保存失败，已恢复为\(state)")
    }
  }

  @objc private func rowTapped() {
    guard isEnabled, tapsRowToggle else { return }
    guard !toggle.isHidden else { return }
    toggle.setOn(!toggle.isOn, animated: !TiebaReduceMotion.isEnabled)
    toggleChanged()
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01, isEnabled else { return nil }
    let pointInToggle = toggle.convert(point, from: self)
    if !toggle.isHidden, toggle.isEnabled, toggle.point(inside: pointInToggle, with: event) {
      return toggle
    }
    guard tapsRowToggle, self.point(inside: point, with: event) else { return nil }
    return self
  }

  override var isHighlighted: Bool {
    didSet {
      guard isEnabled, tapsRowToggle else { return }
      backgroundColor = isHighlighted ? TiebaSettingsStyle.pressedFill : .clear
    }
  }

  func applySettingsAppearance() {
    menuIcon.alpha = isEnabled ? 1 : 0.45
    titleLabel.textColor = isEnabled ? TiebaSettingsStyle.label : TiebaSettingsStyle.tertiaryLabel
    detailLabel.textColor = isEnabled ? TiebaSettingsStyle.metadata : TiebaSettingsStyle.tertiaryLabel
    let dark = TiebaChromeTheme.current.dark
    let explicitTint = TiebaSettingsForm.tintHex(dark: dark) != nil
    toggle.onTintColor = (explicitTint && isEnabled) ? TiebaSettingsStyle.brand : nil
  }
}

// MARK: - 菜单选择器行（标题 + 说明 + 右侧当前值 + 上下箭头菜单）

final class TiebaSettingsPickerRow: UIView, TiebaSettingsThemed {
  private let titleLabel = UILabel()
  private let detailLabel = UILabel()
  private let valueLabel = UILabel()
  private let chevronView = UIImageView()
  private let textStack = UIStackView()
  private let trailingStack = UIStackView()
  private let rootStack = UIStackView()
  private let overlayButton = UIButton(type: .system)

  private var options: [TiebaFormOption] = []
  private var currentValue: String = ""
  private var lastAccessibilityLayout: Bool?

  var onPick: ((String) -> Void)?
  private(set) var rowID: String?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear

    titleLabel.numberOfLines = 0
    titleLabel.font = TiebaSettingsStyle.rowTitleFont()
    titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

    detailLabel.numberOfLines = 0
    detailLabel.font = TiebaSettingsStyle.detailFont()
    detailLabel.isHidden = true

    valueLabel.numberOfLines = 0
    valueLabel.font = TiebaSettingsStyle.valueFont()
    valueLabel.textAlignment = .right
    valueLabel.setContentHuggingPriority(.required, for: .horizontal)
    valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    chevronView.image = UIImage(
      systemName: "chevron.up.chevron.down",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium)
    )
    chevronView.contentMode = .center
    chevronView.setContentHuggingPriority(.required, for: .horizontal)
    chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)
    chevronView.isAccessibilityElement = false

    textStack.axis = .vertical
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.alignment = .fill
    textStack.addArrangedSubview(titleLabel)
    textStack.addArrangedSubview(detailLabel)

    trailingStack.axis = .horizontal
    trailingStack.spacing = TiebaDesignSystem.Space.xs
    trailingStack.alignment = .center
    trailingStack.addArrangedSubview(valueLabel)
    trailingStack.addArrangedSubview(chevronView)
    trailingStack.setContentHuggingPriority(.required, for: .horizontal)
    trailingStack.setContentCompressionResistancePriority(.required, for: .horizontal)

    rootStack.axis = .horizontal
    rootStack.spacing = TiebaDesignSystem.Space.s
    rootStack.alignment = .center
    rootStack.addArrangedSubview(textStack)
    rootStack.addArrangedSubview(trailingStack)
    rootStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(rootStack)

    overlayButton.translatesAutoresizingMaskIntoConstraints = false
    overlayButton.backgroundColor = .clear
    overlayButton.showsMenuAsPrimaryAction = true
    overlayButton.isPointerInteractionEnabled = true
    addSubview(overlayButton)

    NSLayoutConstraint.activate([
      rootStack.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      rootStack.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      rootStack.topAnchor.constraint(
        equalTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      rootStack.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

      overlayButton.leadingAnchor.constraint(equalTo: leadingAnchor),
      overlayButton.trailingAnchor.constraint(equalTo: trailingAnchor),
      overlayButton.topAnchor.constraint(equalTo: topAnchor),
      overlayButton.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    titleLabel.isAccessibilityElement = false
    detailLabel.isAccessibilityElement = false
    valueLabel.isAccessibilityElement = false
    isAccessibilityElement = false
    applySettingsAppearance()
    updateResponsiveLayout()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(
    id: String? = nil,
    title: String,
    detail: String? = nil,
    options: [(value: String, label: String)],
    selectedValue: String,
    enabled: Bool = true
  ) {
    rowID = id
    titleLabel.text = title
    detailLabel.text = detail
    detailLabel.isHidden = (detail?.isEmpty ?? true)
    self.options = options.map { TiebaFormOption(value: $0.value, label: $0.label) }
    currentValue = selectedValue
    overlayButton.accessibilityIdentifier = id
    overlayButton.isEnabled = enabled
    setRowEnabled(enabled)
    updateDisplayedValue()
  }

  func setValue(_ value: String) {
    currentValue = value
    updateDisplayedValue()
  }

  func setRowEnabled(_ enabled: Bool) {
    overlayButton.isEnabled = enabled
    titleLabel.textColor = enabled ? TiebaSettingsStyle.label : TiebaSettingsStyle.tertiaryLabel
    detailLabel.textColor = enabled ? TiebaSettingsStyle.metadata : TiebaSettingsStyle.tertiaryLabel
    valueLabel.textColor = enabled
      ? valueColor()
      : TiebaSettingsStyle.tertiaryLabel
    chevronView.tintColor = enabled ? TiebaSettingsStyle.metadata : TiebaSettingsStyle.tertiaryLabel
    overlayButton.accessibilityTraits = enabled ? .button : [.button, .notEnabled]
  }

  private func valueColor() -> UIColor {
    let explicit = TiebaSettingsForm.tintHex(dark: TiebaChromeTheme.current.dark) != nil
    return explicit ? TiebaSettingsStyle.brandOnCard : TiebaSettingsStyle.metadata
  }

  private func updateDisplayedValue() {
    let label = options.first(where: { $0.value == currentValue })?.label ?? currentValue
    valueLabel.text = label
    valueLabel.textColor = overlayButton.isEnabled
      ? valueColor()
      : TiebaSettingsStyle.tertiaryLabel
    let actions = options.map { option in
      UIAction(
        title: option.label,
        state: option.value == currentValue ? .on : .off,
        handler: { [weak self] _ in
          guard let self, self.overlayButton.isEnabled, self.currentValue != option.value else { return }
          self.onPick?(option.value)
        }
      )
    }
    overlayButton.menu = UIMenu(title: titleLabel.text ?? "", options: .singleSelection, children: actions)
    overlayButton.accessibilityLabel = titleLabel.text
    overlayButton.accessibilityValue = label
    overlayButton.accessibilityHint = detailLabel.isHidden
      ? "选择\(titleLabel.text ?? "")"
      : detailLabel.text
    overlayButton.accessibilityTraits = overlayButton.isEnabled ? .button : [.button, .notEnabled]
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    updateResponsiveLayout()
  }

  private func updateResponsiveLayout() {
    let isAX = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    guard lastAccessibilityLayout != isAX else { return }
    lastAccessibilityLayout = isAX
    if isAX {
      rootStack.axis = .vertical
      rootStack.alignment = .leading
      trailingStack.alignment = .leading
      valueLabel.textAlignment = .natural
    } else {
      rootStack.axis = .horizontal
      rootStack.alignment = .center
      trailingStack.alignment = .center
      valueLabel.textAlignment = .right
    }
  }

  func applySettingsAppearance() {
    setRowEnabled(overlayButton.isEnabled)
  }
}

// MARK: - 单选行 / 单选组（语义与开关区分：整组单选项带勾选与小面积选中底）

final class TiebaSettingsChoiceRow: UIControl, TiebaSettingsThemed {
  private let titleLabel = UILabel()
  private let detailLabel = UILabel()
  private let checkmarkView = UIImageView()
  private let textStack = UIStackView()
  private let rootStack = UIStackView()

  private var isChosen = false
  private var isRowEnabled = true

  var onTap: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    layer.cornerRadius = TiebaDesignSystem.Radius.media
    layer.cornerCurve = .continuous
    clipsToBounds = true

    titleLabel.numberOfLines = 0
    titleLabel.font = TiebaSettingsStyle.rowTitleFont()

    detailLabel.numberOfLines = 0
    detailLabel.font = TiebaSettingsStyle.detailFont()
    detailLabel.isHidden = true

    checkmarkView.image = UIImage(
      systemName: "checkmark",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
    )
    checkmarkView.contentMode = .center
    checkmarkView.setContentHuggingPriority(.required, for: .horizontal)
    checkmarkView.setContentCompressionResistancePriority(.required, for: .horizontal)
    checkmarkView.isAccessibilityElement = false

    textStack.axis = .vertical
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.alignment = .fill
    textStack.addArrangedSubview(titleLabel)
    textStack.addArrangedSubview(detailLabel)

    rootStack.axis = .horizontal
    rootStack.spacing = TiebaDesignSystem.Space.s
    rootStack.alignment = .center
    rootStack.addArrangedSubview(textStack)
    rootStack.addArrangedSubview(checkmarkView)
    rootStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(rootStack)

    NSLayoutConstraint.activate([
      rootStack.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.ms),
      rootStack.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.ms),
      rootStack.topAnchor.constraint(
        equalTo: topAnchor, constant: TiebaDesignSystem.Space.s),
      rootStack.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])

    titleLabel.isAccessibilityElement = false
    detailLabel.isAccessibilityElement = false
    isAccessibilityElement = true
    accessibilityTraits = .button

    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    applySettingsAppearance()
    applySelectionAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(
    title: String,
    detail: String? = nil,
    selected: Bool,
    enabled: Bool = true
  ) {
    titleLabel.text = title
    detailLabel.text = detail
    detailLabel.isHidden = (detail?.isEmpty ?? true)
    isChosen = selected
    isRowEnabled = enabled
    isEnabled = enabled
    checkmarkView.isHidden = !selected
    checkmarkView.alpha = selected ? 1 : 0
    applySettingsAppearance()
    applySelectionAppearance()
    updateAccessibility()
  }

  func setSelected(_ selected: Bool, animated: Bool) {
    guard isChosen != selected else { return }
    isChosen = selected
    updateAccessibility()
    guard animated && !TiebaReduceMotion.isEnabled else {
      checkmarkView.isHidden = !selected
      applySelectionAppearance()
      return
    }
    if selected {
      checkmarkView.isHidden = false
      checkmarkView.alpha = 0
    }
    TiebaSettingsMotion.animate({
      self.applySelectionAppearance()
    }, completion: { _ in
      if !self.isChosen {
        self.checkmarkView.isHidden = true
        self.checkmarkView.alpha = 1
      }
    })
  }

  func setRowEnabled(_ enabled: Bool) {
    guard isRowEnabled != enabled else { return }
    isRowEnabled = enabled
    isEnabled = enabled
    applySettingsAppearance()
    updateAccessibility()
  }

  private func applySelectionAppearance() {
    backgroundColor = isChosen ? TiebaSettingsStyle.selectedBackground : .clear
    checkmarkView.tintColor = TiebaSettingsStyle.selectedForeground
    checkmarkView.alpha = isChosen ? 1 : 0
  }

  private func updateAccessibility() {
    accessibilityLabel = titleLabel.text
    accessibilityValue = detailLabel.isHidden ? nil : detailLabel.text
    accessibilityHint = nil
    accessibilityTraits = .button
    if isChosen { accessibilityTraits.insert(.selected) }
    if !isRowEnabled { accessibilityTraits.insert(.notEnabled) }
  }

  @objc private func handleTap() {
    guard isRowEnabled else { return }
    onTap?()
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01, isRowEnabled,
      self.point(inside: point, with: event)
    else { return nil }
    return self
  }

  override var isHighlighted: Bool {
    didSet {
      guard isRowEnabled, !isChosen else { return }
      backgroundColor = isHighlighted ? TiebaSettingsStyle.pressedFill : .clear
    }
  }

  func applySettingsAppearance() {
    titleLabel.textColor = isRowEnabled ? TiebaSettingsStyle.label : TiebaSettingsStyle.tertiaryLabel
    detailLabel.textColor = isRowEnabled ? TiebaSettingsStyle.metadata : TiebaSettingsStyle.tertiaryLabel
    backgroundColor = isChosen ? TiebaSettingsStyle.selectedBackground : .clear
    checkmarkView.tintColor = TiebaSettingsStyle.selectedForeground
  }
}

final class TiebaSettingsChoiceGroupView: UIView, TiebaSettingsThemed {
  struct Option {
    let value: String
    let title: String
    let detail: String?
  }

  private let fieldTitleLabel = UILabel()
  private let titleContainer = UIStackView()
  private let optionsStack = UIStackView()
  private let rootStack = UIStackView()
  private var rows: [(value: String, row: TiebaSettingsChoiceRow)] = []
  private var selectedValue: String
  private var options: [Option] = []
  private var callbacksEnabled = true

  var onSelect: ((String) -> Void)?

  init(options: [Option], selectedValue: String, fieldTitle: String? = nil) {
    self.selectedValue = selectedValue
    self.options = options
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false

    fieldTitleLabel.text = fieldTitle
    fieldTitleLabel.numberOfLines = 0
    fieldTitleLabel.font = TiebaSettingsStyle.fieldTitleFont()
    fieldTitleLabel.textColor = TiebaSettingsStyle.metadata
    fieldTitleLabel.isHidden = (fieldTitle?.isEmpty ?? true)
    fieldTitleLabel.isAccessibilityElement = true
    fieldTitleLabel.accessibilityTraits = .header

    titleContainer.axis = .vertical
    titleContainer.alignment = .fill
    titleContainer.isLayoutMarginsRelativeArrangement = true
    titleContainer.directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.xs, leading: TiebaDesignSystem.Space.ms,
      bottom: TiebaDesignSystem.Space.xs, trailing: TiebaDesignSystem.Space.ms)
    titleContainer.addArrangedSubview(fieldTitleLabel)
    titleContainer.isHidden = fieldTitleLabel.isHidden

    optionsStack.axis = .vertical
    optionsStack.spacing = TiebaDesignSystem.Space.xs
    optionsStack.alignment = .fill

    rootStack.axis = .vertical
    rootStack.spacing = TiebaDesignSystem.Space.xxs
    rootStack.alignment = .fill
    rootStack.addArrangedSubview(titleContainer)
    rootStack.addArrangedSubview(optionsStack)
    rootStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(rootStack)
    NSLayoutConstraint.activate([
      rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
      rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
      rootStack.topAnchor.constraint(equalTo: topAnchor),
      rootStack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    rebuildOptions()
    applySettingsAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func rebuildOptions() {
    optionsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    rows.removeAll()
    for option in options {
      let row = TiebaSettingsChoiceRow()
      row.configure(
        title: option.title,
        detail: option.detail,
        selected: option.value == selectedValue
      )
      row.onTap = { [weak self] in
        guard let self, self.callbacksEnabled else { return }
        guard option.value != self.selectedValue else { return }
        self.onSelect?(option.value)
      }
      rows.append((option.value, row))
      optionsStack.addArrangedSubview(row)
    }
  }

  func setSelected(_ value: String, animated: Bool) {
    selectedValue = value
    for entry in rows {
      entry.row.setSelected(entry.value == value, animated: animated)
    }
  }

  func setRowEnabled(_ enabled: Bool) {
    callbacksEnabled = enabled
    for entry in rows { entry.row.setRowEnabled(enabled) }
  }

  func applySettingsAppearance() {
    fieldTitleLabel.textColor = TiebaSettingsStyle.metadata
  }
}

// MARK: - 无级滑杆行（受控上报 + 实时示例 + 重置）

final class TiebaSettingsSliderRow: UIView, TiebaSettingsThemed {
  private let titleLabel = UILabel()
  private let valueLabel = UILabel()
  private let resetButton = UIButton(type: .system)
  private let slider = UISlider()
  private let decrease = UIButton(type: .system)
  private let increase = UIButton(type: .system)
  private var initialValue: Float?
  private let previewBox = UIView()
  private let previewLabel = UILabel()
  private let headerRow = UIStackView()
  private let stack = UIStackView()

  private var minValue: Double = 0
  private var maxValue: Double = 1
  private var step: Double = 0
  private var resetValue: Double?
  private var previewFontProvider: ((Double) -> UIFont)?
  var previewMetadata: String? {
    didSet { if oldValue != previewMetadata { updatePreview() } }
  }
  private var sampleText = ""
  private var lastAccessibilityLayout: Bool?
  private(set) var rowID: String?

  var onSlide: ((Double) -> Void)?
  var onTrackingChanged: ((Bool) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false

    titleLabel.numberOfLines = 0
    titleLabel.font = TiebaSettingsStyle.rowTitleFont()
    titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    titleLabel.isAccessibilityElement = false

    valueLabel.numberOfLines = 1
    valueLabel.isAccessibilityElement = false
    valueLabel.textAlignment = .right
    valueLabel.font = TiebaSettingsStyle.tabular(TiebaSettingsStyle.font(13, .medium))
    valueLabel.setContentHuggingPriority(.required, for: .horizontal)
    valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    resetButton.setTitle("重置", for: .normal)
    resetButton.isPointerInteractionEnabled = true
    resetButton.titleLabel?.font = TiebaSettingsStyle.font(14, .regular)
    resetButton.setContentHuggingPriority(.required, for: .horizontal)
    resetButton.setContentCompressionResistancePriority(.required, for: .horizontal)
    resetButton.addTarget(self, action: #selector(resetTapped), for: .primaryActionTriggered)
    resetButton.isHidden = true
    resetButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    resetButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

    headerRow.axis = .horizontal
    headerRow.spacing = TiebaDesignSystem.Space.s
    headerRow.alignment = .center
    headerRow.addArrangedSubview(titleLabel)
    headerRow.addArrangedSubview(valueLabel)
    headerRow.addArrangedSubview(resetButton)

    slider.isContinuous = true
    slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)
    slider.addTarget(self, action: #selector(sliderTouchDown), for: .touchDown)
    slider.addTarget(
      self, action: #selector(sliderTouchUp),
      for: [.touchUpInside, .touchUpOutside])
    slider.addTarget(self, action: #selector(cancelSlide), for: .touchCancel)
    slider.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

    previewBox.layer.cornerRadius = TiebaDesignSystem.Radius.media
    previewBox.layer.cornerCurve = .continuous
    previewBox.translatesAutoresizingMaskIntoConstraints = false
    previewLabel.numberOfLines = 0
    previewLabel.textColor = TiebaSettingsStyle.label
    previewLabel.translatesAutoresizingMaskIntoConstraints = false
    previewLabel.isAccessibilityElement = false
    previewBox.addSubview(previewLabel)

    stack.axis = .vertical
    stack.spacing = TiebaDesignSystem.Space.s
    stack.addArrangedSubview(headerRow)
    let adjustments = UIStackView(arrangedSubviews: [decrease, slider, increase])
    adjustments.alignment = .center
    adjustments.spacing = TiebaDesignSystem.Space.xs
    for button in [decrease, increase] {
      button.setImage(UIImage(systemName: button === decrease ? "minus" : "plus"), for: .normal)
      button.isPointerInteractionEnabled = true
      button.widthAnchor.constraint(equalToConstant: 44).isActive = true
      button.heightAnchor.constraint(equalToConstant: 44).isActive = true
      button.addTarget(self, action: #selector(adjustSize(_:)), for: .primaryActionTriggered)
    }
    stack.addArrangedSubview(adjustments)
    stack.addArrangedSubview(previewBox)
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)

    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      stack.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      stack.topAnchor.constraint(
        equalTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      stack.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.m),
      previewLabel.leadingAnchor.constraint(
        equalTo: previewBox.leadingAnchor, constant: TiebaDesignSystem.Space.ms),
      previewLabel.trailingAnchor.constraint(
        equalTo: previewBox.trailingAnchor, constant: -TiebaDesignSystem.Space.ms),
      previewLabel.topAnchor.constraint(
        equalTo: previewBox.topAnchor, constant: TiebaDesignSystem.Space.s),
      previewLabel.bottomAnchor.constraint(
        equalTo: previewBox.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
    ])

    applySettingsAppearance()
    updateResponsiveLayout()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(
    id: String,
    title: String,
    value: Double,
    minValue: Double,
    maxValue: Double,
    step: Double,
    defaultValue: Double?,
    previewText: String,
    previewFont: @escaping (Double) -> UIFont
  ) {
    rowID = id
    self.minValue = minValue
    self.maxValue = maxValue
    self.step = step
    resetValue = defaultValue
    previewFontProvider = previewFont
    titleLabel.text = title
    sampleText = previewText
    previewLabel.accessibilityLabel = nil
    slider.minimumValue = Float(minValue)
    slider.maximumValue = Float(maxValue)
    slider.accessibilityLabel = title
    let range = "最小 \(TiebaSettingsStyle.sliderValueText(minValue))，最大 \(TiebaSettingsStyle.sliderValueText(maxValue))"
    slider.accessibilityHint = range + (defaultValue.map { "，默认 \(TiebaSettingsStyle.sliderValueText($0))" } ?? "")
    slider.accessibilityIdentifier = id
    decrease.accessibilityLabel = "减小\(title)"
    increase.accessibilityLabel = "增大\(title)"
    resetButton.accessibilityLabel = "重置\(title)"
    slider.setValue(Float(min(max(value, minValue), maxValue)), animated: false)
    updateValueLabel()
    updatePreview()
    updateResetButton()
  }

  func setValue(_ value: Double, animated: Bool) {
    guard initialValue == nil else { return }
    let clamped = min(max(value, minValue), maxValue)
    if abs(Double(slider.value) - clamped) > 0.0001 {
      slider.setValue(Float(clamped), animated: animated && !TiebaReduceMotion.isEnabled)
    }
    updateValueLabel()
    updatePreview()
    updateResetButton()
  }

  var isTracking: Bool { slider.isTracking }

  var hasAccessibilityFocus: Bool {
    [slider, decrease, increase, resetButton].contains { $0.accessibilityElementIsFocused() }
  }

  func focusSlider() {
    UIAccessibility.post(notification: .layoutChanged, argument: slider)
  }

  func refreshTypography() {
    titleLabel.font = TiebaSettingsStyle.rowTitleFont()
    valueLabel.font = TiebaSettingsStyle.tabular(TiebaSettingsStyle.font(13, .medium))
    resetButton.titleLabel?.font = TiebaSettingsStyle.font(14, .regular)
    updatePreview()
  }

  @objc private func sliderChanged() {
    let value = quantized(Double(slider.value))
    if initialValue == nil { slider.value = Float(value) }
    updateValueLabel()
    updatePreview()
    updateResetButton()
    if initialValue == nil { onSlide?(value) }
  }

  @objc private func sliderTouchDown() {
    initialValue = slider.value
    onTrackingChanged?(true)
  }

  @objc private func sliderTouchUp() {
    guard let start = initialValue else { return }
    guard quantized(Double(start)) != quantized(Double(slider.value)) else {
      cancelSlide()
      return
    }
    initialValue = nil
    sliderChanged()
    onTrackingChanged?(false)
  }

  @objc private func cancelSlide() {
    guard let start = initialValue else { return }
    slider.value = start
    initialValue = nil
    updateValueLabel()
    updatePreview()
    updateResetButton()
    onTrackingChanged?(false)
  }

  @objc private func adjustSize(_ sender: UIButton) {
    guard initialValue == nil, slider.isEnabled else { return }
    let delta = step > 0 ? step : (maxValue - minValue) / 100
    let current = quantized(Double(slider.value))
    let target = min(maxValue, max(minValue, current + (sender === decrease ? -delta : delta)))
    guard target != current else { return }
    slider.value = Float(target)
    sliderChanged()
  }

  @objc private func resetTapped() {
    guard let resetValue, slider.isEnabled, initialValue == nil else { return }
    let target = Float(min(max(resetValue, minValue), maxValue))
    guard abs(slider.value - target) > 0.001 else { return }
    slider.setValue(target, animated: !TiebaReduceMotion.isEnabled)
    updateValueLabel()
    updatePreview()
    updateResetButton()
    TiebaSceneHaptics.fire("press")
    onSlide?(quantized(Double(target)))
  }

  private func updateResetButton() {
    guard let resetValue else {
      resetButton.isHidden = true
      return
    }
    resetButton.isHidden = quantized(Double(slider.value)) == quantized(resetValue)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    updateResponsiveLayout()
  }

  private func updateResponsiveLayout() {
    let isAX = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    guard lastAccessibilityLayout != isAX else { return }
    lastAccessibilityLayout = isAX
    if isAX {
      headerRow.axis = .vertical
      headerRow.alignment = .leading
      valueLabel.textAlignment = .natural
      resetButton.contentHorizontalAlignment = .leading
    } else {
      headerRow.axis = .horizontal
      headerRow.alignment = .center
      valueLabel.textAlignment = .right
      resetButton.contentHorizontalAlignment = .center
    }
  }

  private func quantized(_ raw: Double) -> Double {
    guard step > 0 else { return raw }
    let stepped = ((raw - minValue) / step).rounded() * step + minValue
    return min(max(stepped, minValue), maxValue)
  }

  private func updateValueLabel() {
    let text = TiebaSettingsStyle.sliderValueText(quantized(Double(slider.value)))
    valueLabel.text = text
    slider.accessibilityValue = text
    decrease.accessibilityValue = text
    increase.accessibilityValue = text
    let current = quantized(Double(slider.value))
    decrease.isEnabled = current > minValue
    increase.isEnabled = current < maxValue
  }

  private func updatePreview() {
    let value = quantized(Double(slider.value))
    let font = previewFontProvider?(value)
      ?? TiebaSimpleText.scaledFont(
        size: CGFloat(value), weight: .regular, scale: TiebaTypography.uiScale())
    let sample = NSMutableAttributedString(string: sampleText, attributes: [
      .font: font, .foregroundColor: TiebaSettingsStyle.label,
    ])
    if let metadata = previewMetadata {
      let metaFont = TiebaSimpleText.scaledFont(
        size: 12, weight: .regular, scale: CGFloat(value / TiebaTypography.referenceSize))
      sample.append(NSAttributedString(string: "\n" + metadata, attributes: [
        .font: metaFont, .foregroundColor: TiebaSettingsStyle.metadata,
      ]))
    }
    previewLabel.attributedText = sample
  }

  func applySettingsAppearance() {
    titleLabel.textColor = TiebaSettingsStyle.label
    valueLabel.textColor = TiebaSettingsStyle.secondaryLabel
    resetButton.tintColor = TiebaSettingsStyle.brandOnCard
    slider.minimumTrackTintColor = TiebaSettingsStyle.brand
    decrease.tintColor = TiebaSettingsStyle.brandOnCard
    increase.tintColor = TiebaSettingsStyle.brandOnCard
    previewBox.backgroundColor = TiebaSettingsStyle.insetBackground
    updatePreview()
  }
}

// MARK: - 主色行（系统色井）

final class TiebaSettingsColorRow: UIView, TiebaSettingsThemed {
  private let titleLabel = UILabel()
  private let detailLabel = UILabel()
  private let valueLabel = UILabel()
  private let colorWell = UIColorWell()
  private var savedHex = ""
  private let colorActions = UIStackView()
  private let textStack = UIStackView()
  private let trailingStack = UIStackView()
  private let rootStack = UIStackView()
  private var lastAccessibilityLayout: Bool?

  var onColorChange: ((String) -> Void)?
  var onColorPreview: ((String) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false

    titleLabel.numberOfLines = 0
    titleLabel.font = TiebaSettingsStyle.rowTitleFont()
    detailLabel.numberOfLines = 0
    detailLabel.font = TiebaSettingsStyle.detailFont()
    detailLabel.textColor = TiebaSettingsStyle.metadata

    valueLabel.numberOfLines = 0
    valueLabel.font = TiebaSettingsStyle.valueFont()
    valueLabel.textAlignment = .right
    valueLabel.setContentHuggingPriority(.required, for: .horizontal)
    valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    colorWell.supportsAlpha = false
    colorWell.addTarget(self, action: #selector(colorChanged), for: .valueChanged)
    colorWell.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    colorWell.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    colorWell.setContentHuggingPriority(.required, for: .horizontal)
    colorWell.setContentCompressionResistancePriority(.required, for: .horizontal)

    textStack.axis = .vertical
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.alignment = .fill
    textStack.addArrangedSubview(titleLabel)
    textStack.addArrangedSubview(detailLabel)

    trailingStack.axis = .horizontal
    trailingStack.spacing = TiebaDesignSystem.Space.s
    trailingStack.alignment = .center
    trailingStack.addArrangedSubview(valueLabel)
    trailingStack.addArrangedSubview(colorWell)
    trailingStack.setContentHuggingPriority(.required, for: .horizontal)
    trailingStack.setContentCompressionResistancePriority(.required, for: .horizontal)

    rootStack.axis = .horizontal
    rootStack.spacing = TiebaDesignSystem.Space.s
    rootStack.alignment = .center
    rootStack.addArrangedSubview(textStack)
    rootStack.addArrangedSubview(trailingStack)
    colorActions.distribution = .fillEqually
    colorActions.isHidden = true
    for (title, action) in [("取消", #selector(cancelColor)), ("应用主色", #selector(applyColor))] {
      let button = UIButton(type: .system)
      button.setTitle(title, for: .normal)
      button.titleLabel?.font = TiebaSettingsStyle.actionFont()
      button.titleLabel?.numberOfLines = 0
      button.isPointerInteractionEnabled = true
      button.addTarget(self, action: action, for: .primaryActionTriggered)
      colorActions.addArrangedSubview(button)
    }
    let content = UIStackView(arrangedSubviews: [rootStack, colorActions])
    content.axis = .vertical
    content.translatesAutoresizingMaskIntoConstraints = false
    addSubview(content)
    let minimum = colorActions.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
    minimum.priority = .defaultHigh
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      content.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      minimum,
    ])
    titleLabel.isAccessibilityElement = false
    detailLabel.isAccessibilityElement = false
    valueLabel.isAccessibilityElement = false
    isAccessibilityElement = false
    applySettingsAppearance()
    updateResponsiveLayout()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(title: String, detail: String?, hex: String) {
    titleLabel.text = title
    detailLabel.text = detail
    detailLabel.isHidden = (detail?.isEmpty ?? true)
    setColor(hex)
  }

  func setColor(_ hex: String, preview: String? = nil) {
    let upper = hex.uppercased()
    savedHex = upper
    let displayed = preview ?? upper
    colorWell.selectedColor = TiebaFormColor.hex(displayed) ?? .systemBlue
    displayColor(displayed)
    colorWell.accessibilityLabel = titleLabel.text
    colorWell.accessibilityHint = detailLabel.isHidden ? nil : detailLabel.text
  }

  private func displayColor(_ hex: String) {
    valueLabel.text = hex
    colorActions.isHidden = hex == savedHex
    colorWell.accessibilityValue = hex == savedHex ? hex : "\(hex)，尚未应用"
  }

  @objc private func colorChanged() {
    guard let color = colorWell.selectedColor else { return }
    let hex = TiebaFormColor.hexString(from: color).uppercased()
    displayColor(hex)
    onColorPreview?(hex)
  }

  @objc func cancelColor() {
    setColor(savedHex)
    onColorPreview?(savedHex)
    UIAccessibility.post(notification: .layoutChanged, argument: colorWell)
  }

  @objc private func applyColor() {
    guard let value = valueLabel.text, value != savedHex else { return }
    onColorChange?(value)
    UIAccessibility.post(notification: .layoutChanged, argument: colorWell)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    updateResponsiveLayout()
  }

  private func updateResponsiveLayout() {
    let isAX = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    guard lastAccessibilityLayout != isAX else { return }
    lastAccessibilityLayout = isAX
    if isAX {
      rootStack.axis = .vertical
      rootStack.alignment = .leading
      trailingStack.alignment = .leading
      valueLabel.textAlignment = .natural
    } else {
      rootStack.axis = .horizontal
      rootStack.alignment = .center
      trailingStack.alignment = .center
      valueLabel.textAlignment = .right
    }
  }

  func applySettingsAppearance() {
    colorActions.tintColor = TiebaSettingsStyle.brandOnCard
    titleLabel.textColor = TiebaSettingsStyle.label
    detailLabel.textColor = TiebaSettingsStyle.metadata
    valueLabel.textColor = TiebaSettingsStyle.metadata
  }
}

// MARK: - 文本行（更新检查结果 / 错误等）

final class TiebaSettingsTextRow: UIView, TiebaSettingsThemed {
  enum Style {
    case primary
    case secondary
    case danger
  }

  private let label = UILabel()
  private var textStyle: Style = .secondary

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    label.numberOfLines = 0
    label.font = TiebaSettingsStyle.detailFont()
    label.translatesAutoresizingMaskIntoConstraints = false
    addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      label.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      label.topAnchor.constraint(
        equalTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      label.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
    applySettingsAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(text: String, style: Style) {
    label.text = text
    textStyle = style
    label.accessibilityIdentifier = nil
    applySettingsAppearance()
  }

  func applySettingsAppearance() {
    switch textStyle {
    case .primary: label.textColor = TiebaSettingsStyle.label
    case .secondary: label.textColor = TiebaSettingsStyle.metadata
    case .danger: label.textColor = TiebaSettingsStyle.danger
    }
  }
}

// MARK: - 静态信息行（版本号：保留可被「连点版本号」手势命中的 UILabel）

final class TiebaSettingsStaticValueRow: UIView, TiebaSettingsThemed {
  let titleLabel = UILabel()
  let valueLabel = UILabel()
  private let rootStack = UIStackView()
  private var lastAccessibilityLayout: Bool?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false

    titleLabel.numberOfLines = 0
    titleLabel.font = TiebaSettingsStyle.rowTitleFont()
    valueLabel.numberOfLines = 0
    valueLabel.font = TiebaSettingsStyle.valueFont()
    valueLabel.textAlignment = .right
    valueLabel.setContentHuggingPriority(.required, for: .horizontal)
    valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    rootStack.axis = .horizontal
    rootStack.spacing = TiebaDesignSystem.Space.s
    rootStack.alignment = .firstBaseline
    rootStack.addArrangedSubview(titleLabel)
    rootStack.addArrangedSubview(valueLabel)
    rootStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(rootStack)

    NSLayoutConstraint.activate([
      rootStack.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      rootStack.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      rootStack.topAnchor.constraint(
        equalTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      rootStack.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
    isAccessibilityElement = false
    applySettingsAppearance()
    updateResponsiveLayout()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(title: String, value: String) {
    titleLabel.text = title
    valueLabel.text = value
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    updateResponsiveLayout()
  }

  private func updateResponsiveLayout() {
    let isAX = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    guard lastAccessibilityLayout != isAX else { return }
    lastAccessibilityLayout = isAX
    if isAX {
      rootStack.axis = .vertical
      rootStack.alignment = .leading
      valueLabel.textAlignment = .natural
    } else {
      rootStack.axis = .horizontal
      rootStack.alignment = .firstBaseline
      valueLabel.textAlignment = .right
    }
  }

  func applySettingsAppearance() {
    titleLabel.textColor = TiebaSettingsStyle.label
    valueLabel.textColor = TiebaSettingsStyle.metadata
  }
}
