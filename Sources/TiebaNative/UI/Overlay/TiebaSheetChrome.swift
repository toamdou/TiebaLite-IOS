// TiebaSheetChrome —— 全 App 弹层/Sheet 的统一视觉骨架。
//
// 统一结构：标题 / 简短说明 / 分组操作列表 / 底部固定取消。
// 视觉基线（2026-12）：
//   · 表面：中性 elevated（亮一层于页面），无玻璃叠层、无阴影、无独立操作卡片；
//   · 轮廓由系统控制，抓手默认可见；
//   · 排版：标题 17 semibold / 说明 13 / 分组头 13 medium 弱文字 /
//           操作行 16 / 取消 16 medium；全部走 TiebaTypography（界面字号 × Dynamic Type）；
//   · 颜色：普通操作中性 label；选中/主操作/关键状态才用品牌色；危险操作用低饱和红；
//   · 命中：操作行与按钮高度 ≥ 44（实际 48）；内容列 ≤ 420pt 居中（iPad 可读）；
//   · 适配：暗色、增强对比、Dynamic Type、VoiceOver（标题 header、行 button + selected）、
//           主题/字号偏好变化与系统 trait 变化自动刷新；无自定义弹跳动画。
//
// 用法：
//   let chrome = TiebaSheetChromeView(title: "标题", subtitle: "简短说明")
//   chrome.onCancel = { [weak self] in self?.cancel() }
//   chrome.addSection(title: "分组", rows: [
//     .init(configuration: .init(title: "操作", iconName: "square.and.arrow.up")) { ... }
//   ])
//   chrome.setPrimaryButton(primaryButton) // 可选：主操作按钮（页面唯一明显品牌区域）
//   把 chrome 铺满 VC 的 view；sheet 呈现参数走 TiebaSheetChrome.configureSheetPresentation。

import UIKit

// MARK: - Tokens / helpers

@MainActor
enum TiebaSheetChrome {
  /// 内容左右边距（Token：Space.m = 16）。
  static let horizontalInset: CGFloat = TiebaDesignSystem.Space.m
  /// iPad/宽屏内容列上限，保证正文可读。
  static let maxContentWidth: CGFloat = 420
  /// 操作行最小高度（≥44pt 命中）。
  static let minRowHeight: CGFloat = 48
  /// 底部按钮最小高度（≥44pt 命中）。
  static let minButtonHeight: CGFloat = 48
  /// 分组标题与上下区块的呼吸间距（Token 4 的倍数）。
  static let sectionHeaderTop: CGFloat = TiebaDesignSystem.Space.ms
  static let sectionHeaderBottom: CGFloat = TiebaDesignSystem.Space.s
  static let sectionBottom: CGFloat = TiebaDesignSystem.Space.s
  static let headerTop: CGFloat = TiebaDesignSystem.Space.m
  static let headerBottom: CGFloat = TiebaDesignSystem.Space.s
  static let bottomBarTop: CGFloat = TiebaDesignSystem.Space.ms
  static let bottomBarBottom: CGFloat = TiebaDesignSystem.Space.s
  static let controlRadius: CGFloat = TiebaDesignSystem.Radius.media

  /// 紧凑确认 sheet 的 detent 标识。
  static let compactDetentIdentifier = UISheetPresentationController.Detent.Identifier("tieba.sheet.compact")
  /// 紧凑确认 sheet 的默认高度（标题 + 说明 + 一行确认 + 固定取消）。
  static let compactSheetHeight: CGFloat = 300

  static var surfaceColor: UIColor {
    if #available(iOS 26, *), !UIAccessibility.isReduceTransparencyEnabled,
      !UIAccessibility.isDarkerSystemColorsEnabled { return .clear }
    return TiebaChromeTheme.current.groupedBackground
  }
  static var nestedSurfaceColor: UIColor { TiebaChromeTheme.current.surface(.secondary) }
  static var primaryTextColor: UIColor { TiebaChromeTheme.current.labelColor }
  static var secondaryTextColor: UIColor { TiebaChromeTheme.current.metadataLabel }
  static var selectedColor: UIColor { TiebaChromeTheme.current.selectedForeground }
  static var separatorColor: UIColor { TiebaChromeTheme.current.separatorColor.withAlphaComponent(0.55) }

  /// 低饱和危险红：亮/暗/增强对比三档都满足 ≥4.5:1 对比，不用高饱和 systemRed。
  static let destructiveColor = UIColor { traits in
    if traits.userInterfaceStyle == .dark {
      return traits.accessibilityContrast == .high
        ? UIColor(red: 1.0, green: 0.64, blue: 0.60, alpha: 1)
        : UIColor(red: 0.93, green: 0.49, blue: 0.46, alpha: 1)
    }
    return traits.accessibilityContrast == .high
      ? UIColor(red: 0.57, green: 0.11, blue: 0.10, alpha: 1)
      : UIColor(red: 0.70, green: 0.23, blue: 0.21, alpha: 1)
  }

  /// 标题字（17 semibold）。
  static func titleFont() -> UIFont {
    TiebaTypography.uiFont(.listTitle, weight: .semibold)
  }

  /// 简短说明字（13 regular）。
  static func subtitleFont() -> UIFont {
    TiebaTypography.uiFont(.footnote, weight: .regular)
  }

  /// 分组标题字（13 medium 弱文字）。
  static func sectionHeaderFont() -> UIFont {
    TiebaTypography.uiFont(.footnote, weight: .medium)
  }

  /// 操作行标题字（16）。
  static func rowTitleFont(destructive: Bool) -> UIFont {
    TiebaTypography.uiFont(.body, weight: destructive ? .medium : .regular)
  }

  /// 操作行副文本（13 regular）。
  static func rowDetailFont() -> UIFont {
    TiebaTypography.uiFont(.footnote, weight: .regular)
  }

  /// 底部按钮字（16 medium）。
  static func buttonFont(weight: UIFont.Weight = .medium) -> UIFont {
    TiebaTypography.uiFont(.body, weight: weight)
  }

  /// 统一停靠高度和抓手，外部轮廓跟随系统。
  static func configureSheetPresentation(
    for controller: UIViewController,
    detents: [UISheetPresentationController.Detent] = [.medium(), .large()],
    selectedDetentIdentifier: UISheetPresentationController.Detent.Identifier? = nil,
    largestUndimmedDetentIdentifier: UISheetPresentationController.Detent.Identifier? = nil,
    prefersGrabberVisible: Bool = true
  ) {
    controller.modalPresentationStyle = .pageSheet
    guard let sheet = controller.sheetPresentationController else { return }
    if let delegate = controller as? UISheetPresentationControllerDelegate { sheet.delegate = delegate }
    sheet.detents = detents
    if let selectedDetentIdentifier {
      sheet.selectedDetentIdentifier = selectedDetentIdentifier
    }
    sheet.largestUndimmedDetentIdentifier = largestUndimmedDetentIdentifier
    sheet.prefersGrabberVisible = prefersGrabberVisible
    // 内容超高时可上拉展开；内容区自己滚动，关闭仍只走取消/下滑。
    sheet.prefersScrollingExpandsWhenScrolledToEdge = true
  }

  /// 紧凑确认 sheet 的 detent 组：默认小高度，大字号溢出时可上拉到 large。
  static var compactDetents: [UISheetPresentationController.Detent] {
    [
      .custom(identifier: compactDetentIdentifier) { _ in compactSheetHeight },
      .large(),
    ]
  }
}

// MARK: - Row models

struct TiebaSheetRowConfiguration {
  var title: String
  var detail: String? = nil
  var iconName: String? = nil
  var showsCheckmark: Bool = false
  var isSelected: Bool = false
  var isDestructive: Bool = false
  var isEnabled: Bool = true
  var accessibilityLabel: String? = nil
  var accessibilityHint: String? = nil

  init(
    title: String,
    detail: String? = nil,
    iconName: String? = nil,
    showsCheckmark: Bool = false,
    isSelected: Bool = false,
    isDestructive: Bool = false,
    isEnabled: Bool = true,
    accessibilityLabel: String? = nil,
    accessibilityHint: String? = nil
  ) {
    self.title = title
    self.detail = detail
    self.iconName = iconName
    self.showsCheckmark = showsCheckmark
    self.isSelected = isSelected
    self.isDestructive = isDestructive
    self.isEnabled = isEnabled
    self.accessibilityLabel = accessibilityLabel
    self.accessibilityHint = accessibilityHint
  }
}

struct TiebaSheetActionRow {
  let configuration: TiebaSheetRowConfiguration
  let onTap: () -> Void

  init(configuration: TiebaSheetRowConfiguration, onTap: @escaping () -> Void) {
    self.configuration = configuration
    self.onTap = onTap
  }
}

// MARK: - Row control

/// 弹层里的单行操作/选择控件：44pt+ 命中、高对比、VoiceOver、按压轻反馈（即时底色，无动画）。
@MainActor
final class TiebaSheetRowControl: UIControl {
  private let configuration: TiebaSheetRowConfiguration
  private let onTap: () -> Void
  private let iconView = UIImageView()
  private let titleLabel = UILabel()
  private let detailLabel = UILabel()
  private let checkmarkView = UIImageView()
  private let textStack = UIStackView()
  private let contentStack = UIStackView()
  private(set) var rowSelected: Bool

  init(configuration: TiebaSheetRowConfiguration, onTap: @escaping () -> Void) {
    self.configuration = configuration
    self.onTap = onTap
    self.rowSelected = configuration.isSelected
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false

    layer.cornerRadius = TiebaSheetChrome.controlRadius
    layer.cornerCurve = .continuous
    clipsToBounds = true
    backgroundColor = .clear

    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.contentMode = .scaleAspectFit
    iconView.setContentHuggingPriority(.required, for: .horizontal)
    iconView.setContentCompressionResistancePriority(.required, for: .horizontal)
    iconView.isHidden = (configuration.iconName?.isEmpty ?? true)
    let iconWidth = iconView.widthAnchor.constraint(equalToConstant: 22)
    iconWidth.priority = .defaultHigh
    iconWidth.isActive = true
    iconView.isAccessibilityElement = false

    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.text = configuration.title
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
    titleLabel.isAccessibilityElement = false

    detailLabel.translatesAutoresizingMaskIntoConstraints = false
    detailLabel.text = configuration.detail
    detailLabel.numberOfLines = 0
    detailLabel.lineBreakMode = .byWordWrapping
    detailLabel.adjustsFontForContentSizeCategory = true
    detailLabel.setContentCompressionResistancePriority(.required, for: .vertical)
    detailLabel.isHidden = (configuration.detail?.isEmpty ?? true)
    detailLabel.isAccessibilityElement = false

    textStack.translatesAutoresizingMaskIntoConstraints = false
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xs
    textStack.addArrangedSubview(titleLabel)
    textStack.addArrangedSubview(detailLabel)
    textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)

    checkmarkView.translatesAutoresizingMaskIntoConstraints = false
    checkmarkView.contentMode = .scaleAspectFit
    checkmarkView.image = UIImage(
      systemName: "checkmark",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
    checkmarkView.setContentHuggingPriority(.required, for: .horizontal)
    checkmarkView.setContentCompressionResistancePriority(.required, for: .horizontal)
    checkmarkView.isAccessibilityElement = false

    contentStack.translatesAutoresizingMaskIntoConstraints = false
    contentStack.axis = .horizontal
    contentStack.isUserInteractionEnabled = false
    contentStack.alignment = .center
    contentStack.spacing = TiebaDesignSystem.Space.ms
    contentStack.addArrangedSubview(iconView)
    contentStack.addArrangedSubview(textStack)
    contentStack.addArrangedSubview(checkmarkView)
    addSubview(contentStack)

    // 单行时恒为 48pt；多行/大字号按文字高度自然增高（≥48 且 ≥ 文本高度 + 上下各 12）。
    let compactHeight = heightAnchor.constraint(equalToConstant: TiebaSheetChrome.minRowHeight)
    compactHeight.priority = UILayoutPriority(750)
    let hugTop = contentStack.topAnchor.constraint(
      equalTo: topAnchor, constant: TiebaDesignSystem.Space.ms)
    hugTop.priority = UILayoutPriority(749)
    NSLayoutConstraint.activate([
      contentStack.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaSheetChrome.horizontalInset),
      contentStack.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaSheetChrome.horizontalInset),
      contentStack.topAnchor.constraint(
        greaterThanOrEqualTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      contentStack.bottomAnchor.constraint(
        lessThanOrEqualTo: bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
      heightAnchor.constraint(greaterThanOrEqualToConstant: TiebaSheetChrome.minRowHeight),
      compactHeight,
      hugTop,
    ])

    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    isEnabled = configuration.isEnabled
    applyTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isHighlighted: Bool {
    didSet { updateHighlight() }
  }

  override var isEnabled: Bool {
    didSet {
      applyTheme()
      updateHighlight()
      updateAccessibility()
    }
  }

  @objc private func handleTap() {
    guard isEnabled else { return }
    onTap()
  }

  override func accessibilityActivate() -> Bool {
    guard isEnabled else { return false }
    onTap()
    return true
  }

  /// 选择态（单选/多选）：立即更新对勾与 VoiceOver 的 selected 特征。
  func setRowSelected(_ selected: Bool) {
    guard rowSelected != selected else { return }
    rowSelected = selected
    updateSelectionAppearance()
    updateAccessibility()
  }

  func applyTheme() {
    let destructive = configuration.isDestructive
    titleLabel.font = TiebaSheetChrome.rowTitleFont(destructive: destructive)
    titleLabel.textColor = destructive
      ? TiebaSheetChrome.destructiveColor
      : (isEnabled
        ? TiebaSheetChrome.primaryTextColor
        : TiebaSheetChrome.secondaryTextColor)
    detailLabel.font = TiebaSheetChrome.rowDetailFont()
    detailLabel.textColor = TiebaSheetChrome.secondaryTextColor

    if let iconName = configuration.iconName, !iconName.isEmpty {
      iconView.image = TiebaSymbols.image(iconName, pointSize: 17, weight: .medium)
        ?? UIImage(systemName: "ellipsis.circle")
      iconView.tintColor = destructive
        ? TiebaSheetChrome.destructiveColor
        : (isEnabled ? TiebaSheetChrome.selectedColor : TiebaSheetChrome.secondaryTextColor)
    } else {
      iconView.image = nil
    }
    checkmarkView.tintColor = TiebaSheetChrome.selectedColor
    updateSelectionAppearance()
    updateHighlight()
    updateAccessibility()
  }

  private func updateSelectionAppearance() {
    checkmarkView.isHidden = !(configuration.showsCheckmark && rowSelected)
  }

  private func updateHighlight() {
    backgroundColor = (isEnabled && isHighlighted) ? TiebaSheetChrome.nestedSurfaceColor : .clear
  }

  private func updateAccessibility() {
    isAccessibilityElement = true
    accessibilityLabel = configuration.accessibilityLabel ?? configuration.title
    accessibilityHint = configuration.accessibilityHint
    if let detail = configuration.detail, !detail.isEmpty {
      accessibilityValue = detail
    } else {
      accessibilityValue = nil
    }
    var traits: UIAccessibilityTraits = .button
    if configuration.showsCheckmark && rowSelected {
      traits.insert(.selected)
    }
    if !isEnabled {
      traits.insert(.notEnabled)
    }
    accessibilityTraits = traits
  }
}

// MARK: - Primary button

/// 轻量主按钮：纯色底 + 固定圆角（Radius.media=10），非玻璃/非胶囊/非大渐变。
/// 一屏最多一个（Dislike 的「提交」），品牌色只出现在这里。
@MainActor
final class TiebaSheetPrimaryButton: UIButton {
  private let defaultTitle: String
  private let iconName: String?
  private(set) var isBusy = false
  private var busyTitle = "提交中…"
  var onTap: (() -> Void)?

  init(title: String, iconName: String? = nil) {
    self.defaultTitle = title
    self.iconName = iconName
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    heightAnchor.constraint(greaterThanOrEqualToConstant: TiebaSheetChrome.minButtonHeight).isActive = true
    titleLabel?.adjustsFontForContentSizeCategory = true
    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    applyTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  @objc private func handleTap() {
    guard !isBusy, isEnabled else { return }
    onTap?()
  }

  /// 提交中：禁用 + 转圈 + 切换标题（防重复提交；由调用方在真正提交前调用）。
  func setBusy(_ busy: Bool, title: String? = nil) {
    isBusy = busy
    isEnabled = !busy
    if let title, !title.isEmpty { busyTitle = title }
    applyTheme()
    if busy {
      UIAccessibility.post(notification: .announcement, argument: busyTitle)
    }
  }

  func applyTheme() {
    let theme = TiebaChromeTheme.current
    let fill = theme.tint
    let foreground = theme.onTint
    let title = isBusy ? busyTitle : defaultTitle
    var config = UIButton.Configuration.filled()
    config.cornerStyle = .fixed
    config.background.cornerRadius = TiebaSheetChrome.controlRadius
    config.baseBackgroundColor = fill
    config.baseForegroundColor = foreground
    config.background.backgroundColor = fill
    config.background.backgroundColorTransformer = UIConfigurationColorTransformer { _ in fill }
    config.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.ms, leading: TiebaSheetChrome.horizontalInset,
      bottom: TiebaDesignSystem.Space.ms, trailing: TiebaSheetChrome.horizontalInset)
    config.title = title
    config.titleAlignment = .center
    config.titleLineBreakMode = .byWordWrapping
    let font = TiebaSheetChrome.buttonFont(weight: .semibold)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = font
      outgoing.foregroundColor = foreground
      return outgoing
    }
    if isBusy {
      config.showsActivityIndicator = true
      config.activityIndicatorColorTransformer = UIConfigurationColorTransformer { _ in foreground }
      config.image = nil
      config.imagePadding = 0
    } else if let iconName, !iconName.isEmpty {
      config.image = UIImage(
        systemName: iconName,
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
      config.imagePlacement = .leading
      config.imagePadding = TiebaDesignSystem.Space.s
    }
    configuration = config
    accessibilityLabel = title
    accessibilityTraits = isBusy ? [.button, .notEnabled] : .button
  }
}

// MARK: - Cancel button

/// 固定底部取消：中性色文字，无重背景；按下立即浅底反馈。
@MainActor
final class TiebaSheetCancelButton: UIButton {
  private let cancelTitle: String
  var onTap: (() -> Void)?

  init(title: String) {
    self.cancelTitle = title
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    layer.cornerRadius = TiebaSheetChrome.controlRadius
    layer.cornerCurve = .continuous
    clipsToBounds = true
    heightAnchor.constraint(greaterThanOrEqualToConstant: TiebaSheetChrome.minButtonHeight).isActive = true
    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    applyTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isHighlighted: Bool {
    didSet { updateHighlight() }
  }

  @objc private func handleTap() {
    guard isEnabled else { return }
    onTap?()
  }

  func applyTheme() {
    setTitle(cancelTitle, for: .normal)
    setTitleColor(TiebaSheetChrome.primaryTextColor, for: .normal)
    titleLabel?.font = TiebaSheetChrome.buttonFont(weight: .medium)
    titleLabel?.adjustsFontForContentSizeCategory = true
    accessibilityLabel = cancelTitle
    accessibilityTraits = .button
    updateHighlight()
  }

  private func updateHighlight() {
    backgroundColor = isHighlighted ? TiebaSheetChrome.nestedSurfaceColor : .clear
  }
}

// MARK: - Sheet chrome view

/// 统一弹层骨架：标题 + 简短说明 + 可滚动分组列表 + 固定底部取消（可选主按钮）。
/// 背景中性 elevated；圆角由 sheet presentation controller 的 16pt 提供。
@MainActor
final class TiebaSheetChromeView: UIView {
  override var canBecomeFirstResponder: Bool { cancelButton != nil }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil, canBecomeFirstResponder { becomeFirstResponder() }
  }

  override var keyCommands: [UIKeyCommand]? {
    guard cancelButton?.isEnabled == true else { return nil }
    return [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleCancel))]
  }
  private let scrollView = UIScrollView()
  private let contentColumn = UIView()
  private let contentStack = UIStackView()
  private let headerContainer = UIView()
  private let headerStack = UIStackView()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let bottomContainer = UIView()
  private let bottomSeparator = UIView()
  private let bottomStack = UIStackView()
  private var cancelButton: TiebaSheetCancelButton?
  private var primaryButton: TiebaSheetPrimaryButton?

  private var rows: [TiebaSheetRowControl] = []
  private var groups: [UIStackView] = []
  private var sectionHeaders: [UILabel] = []
  private var separators: [UIView] = []
  private var traitRegistration: UITraitChangeRegistration?
  private var preferenceObservation: TiebaPreferenceObservation?

  /// 取消按钮回调（由宿主 VC 提供：dismiss / 路由关闭）。
  var onCancel: (() -> Void)?

  init(
    title: String,
    subtitle: String? = nil,
    cancelTitle: String = "取消",
    showsCancel: Bool = true
  ) {
    super.init(frame: .zero)

    backgroundColor = TiebaSheetChrome.surfaceColor

    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.backgroundColor = .clear
    scrollView.alwaysBounceVertical = false
    scrollView.showsVerticalScrollIndicator = true
    scrollView.showsHorizontalScrollIndicator = false
    scrollView.contentInsetAdjustmentBehavior = .never
    scrollView.keyboardDismissMode = .interactive
    addSubview(scrollView)

    contentColumn.translatesAutoresizingMaskIntoConstraints = false
    contentColumn.backgroundColor = .clear
    scrollView.addSubview(contentColumn)

    contentStack.translatesAutoresizingMaskIntoConstraints = false
    contentStack.axis = .vertical
    contentStack.alignment = .fill
    contentStack.spacing = 0
    contentColumn.addSubview(contentStack)

    titleLabel.text = title
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.textAlignment = .center
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.accessibilityTraits = .header

    subtitleLabel.text = subtitle
    subtitleLabel.numberOfLines = 0
    subtitleLabel.lineBreakMode = .byWordWrapping
    subtitleLabel.textAlignment = .center
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.isHidden = (subtitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)

    headerStack.translatesAutoresizingMaskIntoConstraints = false
    headerStack.axis = .vertical
    headerStack.alignment = .fill
    headerStack.spacing = TiebaDesignSystem.Space.xs
    headerStack.addArrangedSubview(titleLabel)
    headerStack.addArrangedSubview(subtitleLabel)
    headerContainer.translatesAutoresizingMaskIntoConstraints = false
    headerContainer.addSubview(headerStack)
    contentStack.addArrangedSubview(headerContainer)
    contentStack.setCustomSpacing(TiebaDesignSystem.Space.s, after: headerContainer)

    bottomContainer.translatesAutoresizingMaskIntoConstraints = false
    bottomContainer.backgroundColor = TiebaSheetChrome.surfaceColor
    addSubview(bottomContainer)

    bottomSeparator.translatesAutoresizingMaskIntoConstraints = false
    bottomSeparator.backgroundColor = TiebaSheetChrome.separatorColor
    bottomSeparator.isUserInteractionEnabled = false
    bottomContainer.addSubview(bottomSeparator)

    bottomStack.translatesAutoresizingMaskIntoConstraints = false
    bottomStack.axis = .vertical
    bottomStack.alignment = .fill
    bottomStack.spacing = TiebaDesignSystem.Space.s
    bottomContainer.addSubview(bottomStack)

    if showsCancel {
      let button = TiebaSheetCancelButton(title: cancelTitle)
      button.onTap = { [weak self] in self?.handleCancel() }
      cancelButton = button
      bottomStack.addArrangedSubview(button)
    } else {
      cancelButton = nil
    }

    let safe = safeAreaLayoutGuide
    let columnFill = contentStack.widthAnchor.constraint(equalTo: contentColumn.widthAnchor)
    columnFill.priority = UILayoutPriority(999)
    // 宽屏下把内容列钉在 420（低于 999 的 fill 让位后仍有确定宽度）。
    let columnMax = contentStack.widthAnchor.constraint(equalToConstant: TiebaSheetChrome.maxContentWidth)
    columnMax.priority = UILayoutPriority(998)
    let buttonColumnMax = TiebaSheetChrome.maxContentWidth - TiebaSheetChrome.horizontalInset * 2
    let bottomFill = bottomStack.widthAnchor.constraint(
      equalTo: safe.widthAnchor, constant: -TiebaSheetChrome.horizontalInset * 2)
    bottomFill.priority = UILayoutPriority(999)
    let bottomMax = bottomStack.widthAnchor.constraint(equalToConstant: buttonColumnMax)
    bottomMax.priority = UILayoutPriority(998)

    NSLayoutConstraint.activate([
      // 滚动内容区：左右让开安全区，底部止于固定取消栏上沿。
      scrollView.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
      scrollView.topAnchor.constraint(equalTo: topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: bottomContainer.topAnchor),

      contentColumn.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
      contentColumn.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
      contentColumn.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
      contentColumn.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
      contentColumn.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),

      // 内容列：iPhone 铺满（文字左右各 16 内边距）；iPad/宽屏封顶 420 居中。
      contentStack.centerXAnchor.constraint(equalTo: contentColumn.centerXAnchor),
      contentStack.topAnchor.constraint(equalTo: contentColumn.topAnchor),
      contentStack.bottomAnchor.constraint(equalTo: contentColumn.bottomAnchor),
      contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaSheetChrome.maxContentWidth),
      columnFill,
      columnMax,

      headerStack.leadingAnchor.constraint(
        equalTo: headerContainer.leadingAnchor, constant: TiebaSheetChrome.horizontalInset),
      headerStack.trailingAnchor.constraint(
        equalTo: headerContainer.trailingAnchor, constant: -TiebaSheetChrome.horizontalInset),
      headerStack.topAnchor.constraint(
        equalTo: headerContainer.topAnchor, constant: TiebaSheetChrome.headerTop),
      headerStack.bottomAnchor.constraint(
        equalTo: headerContainer.bottomAnchor, constant: -TiebaSheetChrome.headerBottom),

      // 固定底部栏：铺满背景，取消/主按钮保持 16pt 边距且内容列 ≤ 420。
      bottomContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
      bottomContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
      bottomContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
      bottomContainer.topAnchor.constraint(equalTo: bottomStack.topAnchor, constant: -TiebaSheetChrome.bottomBarTop),

      bottomSeparator.leadingAnchor.constraint(equalTo: bottomContainer.leadingAnchor),
      bottomSeparator.trailingAnchor.constraint(equalTo: bottomContainer.trailingAnchor),
      bottomSeparator.topAnchor.constraint(equalTo: bottomContainer.topAnchor),
      bottomSeparator.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Surface.hairline),

      bottomStack.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
      bottomStack.leadingAnchor.constraint(
        greaterThanOrEqualTo: safe.leadingAnchor, constant: TiebaSheetChrome.horizontalInset),
      bottomStack.trailingAnchor.constraint(
        lessThanOrEqualTo: safe.trailingAnchor, constant: -TiebaSheetChrome.horizontalInset),
      bottomStack.widthAnchor.constraint(lessThanOrEqualToConstant: buttonColumnMax),
      bottomFill,
      bottomMax,
      bottomStack.bottomAnchor.constraint(
        equalTo: keyboardLayoutGuide.topAnchor, constant: -TiebaSheetChrome.bottomBarBottom),
    ])

    // 最后贴底留白，避免滚到底最后一行紧贴取消栏上沿。
    let footerSpacer = UIView()
    footerSpacer.translatesAutoresizingMaskIntoConstraints = false
    footerSpacer.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Space.ms).isActive = true
    contentStack.addArrangedSubview(footerSpacer)

    applyTheme()
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitPreferredContentSizeCategory.self,
      UITraitAccessibilityContrast.self,
    ]) { (view: TiebaSheetChromeView, _: UITraitCollection) in
      view.applyTheme()
    }
    NotificationCenter.default.addObserver(self, selector: #selector(applyTheme),
      name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
    preferenceObservation = TiebaPreferenceChange.observe(key: nil) { [weak self] in
      self?.applyTheme()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// 添加一个分组（可选分组标题 + 若干操作行 + 行间细分隔线）。返回行控件便于更新选中态。
  @discardableResult
  func addSection(
    title: String?,
    rows models: [TiebaSheetActionRow]
  ) -> [TiebaSheetRowControl] {
    guard !models.isEmpty else { return [] }
    let sectionStack = UIStackView()
    sectionStack.translatesAutoresizingMaskIntoConstraints = false
    sectionStack.axis = .vertical
    sectionStack.alignment = .fill
    sectionStack.spacing = 0

    if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      let headerContainer = UIView()
      headerContainer.translatesAutoresizingMaskIntoConstraints = false
      let label = UILabel()
      label.translatesAutoresizingMaskIntoConstraints = false
      label.text = title
      label.numberOfLines = 0
      label.lineBreakMode = .byWordWrapping
      label.adjustsFontForContentSizeCategory = true
      label.accessibilityTraits = .header
      label.isAccessibilityElement = true
      headerContainer.addSubview(label)
      NSLayoutConstraint.activate([
        label.leadingAnchor.constraint(
          equalTo: headerContainer.leadingAnchor, constant: TiebaSheetChrome.horizontalInset),
        label.trailingAnchor.constraint(
          equalTo: headerContainer.trailingAnchor, constant: -TiebaSheetChrome.horizontalInset),
        label.topAnchor.constraint(
          equalTo: headerContainer.topAnchor, constant: TiebaSheetChrome.sectionHeaderTop),
        label.bottomAnchor.constraint(
          equalTo: headerContainer.bottomAnchor, constant: -TiebaSheetChrome.sectionHeaderBottom),
      ])
      sectionHeaders.append(label)
      sectionStack.addArrangedSubview(headerContainer)
    }

    let group = UIStackView()
    group.axis = .vertical
    group.layer.cornerCurve = .continuous
    group.layer.cornerRadius = TiebaDesignSystem.Radius.card
    group.clipsToBounds = true
    groups.append(group)
    sectionStack.addArrangedSubview(group)
    var controls: [TiebaSheetRowControl] = []
    for (index, model) in models.enumerated() {
      if index > 0 {
        let separator = makeSeparator(hasIcon: !(model.configuration.iconName?.isEmpty ?? true))
        group.addArrangedSubview(separator)
      }
      let control = TiebaSheetRowControl(configuration: model.configuration, onTap: model.onTap)
      controls.append(control)
      rows.append(control)
      group.addArrangedSubview(control)
    }

    let bottomSpacer = UIView()
    bottomSpacer.translatesAutoresizingMaskIntoConstraints = false
    bottomSpacer.heightAnchor.constraint(equalToConstant: TiebaSheetChrome.sectionBottom).isActive = true
    sectionStack.addArrangedSubview(bottomSpacer)

    contentStack.insertArrangedSubview(sectionStack, at: contentStack.arrangedSubviews.count - 1)
    applyTheme()
    return controls
  }

  /// 可选主操作按钮：排列在固定底部取消之上（页面唯一明显品牌色区域）。
  func setPrimaryButton(_ button: TiebaSheetPrimaryButton) {
    if let existing = primaryButton, existing.superview === bottomStack {
      bottomStack.removeArrangedSubview(existing)
      existing.removeFromSuperview()
    }
    primaryButton = button
    button.applyTheme()
    if bottomStack.arrangedSubviews.isEmpty {
      bottomStack.addArrangedSubview(button)
    } else {
      bottomStack.insertArrangedSubview(button, at: 0)
    }
  }

  /// 主题/字号变化：重刷背景、文字、图标、分隔线与按钮。
  @objc func applyTheme() {
    backgroundColor = TiebaSheetChrome.surfaceColor
    titleLabel.font = TiebaSheetChrome.titleFont()
    titleLabel.textColor = TiebaSheetChrome.primaryTextColor
    subtitleLabel.font = TiebaSheetChrome.subtitleFont()
    subtitleLabel.textColor = TiebaSheetChrome.secondaryTextColor
    for group in groups { group.backgroundColor = TiebaChromeTheme.current.cardSurface }
    for label in sectionHeaders {
      label.font = TiebaSheetChrome.sectionHeaderFont()
      label.textColor = TiebaSheetChrome.secondaryTextColor
    }
    for line in separators {
      line.backgroundColor = TiebaSheetChrome.separatorColor
    }
    bottomContainer.backgroundColor = TiebaSheetChrome.surfaceColor
    bottomSeparator.backgroundColor = TiebaSheetChrome.separatorColor
    cancelButton?.applyTheme()
    primaryButton?.applyTheme()
    for row in rows {
      row.applyTheme()
    }
  }

  /// 供宿主 VC 更新底部取消可用态（如提交中/确认中避免重复触发）。
  func setCancelEnabled(_ enabled: Bool) {
    cancelButton?.isEnabled = enabled
    cancelButton?.alpha = enabled ? 1 : 0.5
  }

  private func makeSeparator(hasIcon: Bool) -> UIView {
    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false
    let line = UIView()
    line.translatesAutoresizingMaskIntoConstraints = false
    line.backgroundColor = TiebaSheetChrome.separatorColor
    line.isUserInteractionEnabled = false
    container.addSubview(line)
    NSLayoutConstraint.activate([
      container.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Surface.hairline),
      line.leadingAnchor.constraint(
        equalTo: container.leadingAnchor, constant: TiebaSheetChrome.horizontalInset + (hasIcon ? 34 : 0)),
      line.trailingAnchor.constraint(
        equalTo: container.trailingAnchor, constant: -TiebaSheetChrome.horizontalInset),
      line.topAnchor.constraint(equalTo: container.topAnchor),
      line.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
    separators.append(line)
    return container
  }

  override func accessibilityPerformEscape() -> Bool {
    guard cancelButton?.isEnabled == true, let onCancel else { return false }
    onCancel()
    return true
  }

  @objc private func handleCancel() {
    guard cancelButton?.isEnabled == true else { return }
    onCancel?()
  }
}
