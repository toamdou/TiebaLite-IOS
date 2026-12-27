// TiebaOKSignComponents —— 一键签到设置页专用组件
//
// 统一视觉：中性页面底 / 卡片表面亮一层 / 16pt 主卡圆角 / 10pt 控件圆角 /
// 6pt 小标签圆角；说明文字放相关选项下方；成功/失败/警告只用低饱和色且不铺满。
// 本文件只做展示，不持有任何业务状态；偏好读写、发起/取消签到全部留在 VC。
import UIKit

// MARK: - 主题与字体

nonisolated enum TiebaOKSignTheme {
  static var pageBackground: UIColor { TiebaChromeTheme.current.groupedBackground }
  static var cardBackground: UIColor { TiebaChromeTheme.current.elevatedSurface }
  static var insetBackground: UIColor { TiebaChromeTheme.current.nestedSurface }

  static let label = UIColor.label
  static let secondaryLabel = UIColor.secondaryLabel
  static let tertiaryLabel = UIColor.tertiaryLabel

  static let brandFill = TiebaHomeAccessibleColor.brand
  static let brandForeground = TiebaHomeAccessibleColor.brandForeground
  static let onBrand = UIColor.white
  static let seal = UIColor { traits in
    traits.userInterfaceStyle == .dark
      ? UIColor(red: 0.29, green: 0.86, blue: 0.71, alpha: 1)
      : UIColor(red: 0, green: 0.616, blue: 0.467, alpha: 1)
  }

  /// 发丝线 / 卡片描边：亮 0.10 / 暗 0.14，增强对比 0.24（规范 0.08–0.14）。
  static let hairline: UIColor = UIColor { traits in
    let base: UIColor = traits.userInterfaceStyle == .dark ? .white : .black
    let alpha: CGFloat
    if traits.accessibilityContrast == .high {
      alpha = 0.24
    } else {
      alpha = traits.userInterfaceStyle == .dark ? 0.14 : 0.10
    }
    return base.withAlphaComponent(alpha)
  }

  /// 低饱和成功色（仅用于小图标 / 进度条 / 状态文字，不铺卡片）。
  static let success: UIColor = UIColor { traits in
    if traits.accessibilityContrast == .high {
      return traits.userInterfaceStyle == .dark
        ? UIColor(red: 0.62, green: 0.86, blue: 0.70, alpha: 1)
        : UIColor(red: 0.13, green: 0.42, blue: 0.26, alpha: 1)
    }
    return traits.userInterfaceStyle == .dark
      ? UIColor(red: 0.44, green: 0.71, blue: 0.55, alpha: 1)
      : UIColor(red: 0.24, green: 0.54, blue: 0.37, alpha: 1)
  }

  /// 低饱和警告 / 错误色。
  static let warning: UIColor = UIColor { traits in
    if traits.accessibilityContrast == .high {
      return traits.userInterfaceStyle == .dark
        ? UIColor(red: 0.92, green: 0.68, blue: 0.60, alpha: 1)
        : UIColor(red: 0.48, green: 0.19, blue: 0.13, alpha: 1)
    }
    return traits.userInterfaceStyle == .dark
      ? UIColor(red: 0.82, green: 0.58, blue: 0.49, alpha: 1)
      : UIColor(red: 0.68, green: 0.35, blue: 0.28, alpha: 1)
  }
}

nonisolated enum TiebaOKSignTypography {
  static func text(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
    TiebaSimpleText.font(size: size, weight: weight)
  }

  /// 等宽数字（跟着应用内界面字号倍率 + 系统 Dynamic Type 缩放）。
  static func mono(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
    let scale = max(TiebaTypography.uiScale(), 0.1)
    let style = TiebaSimpleText.textStyle(for: size)
    return UIFontMetrics(forTextStyle: style).scaledFont(
      for: UIFont.monospacedDigitSystemFont(ofSize: size * scale, weight: weight)
    )
  }

  @MainActor
  static func makeLabel(
    font: UIFont,
    color: UIColor,
    lines: Int = 0,
    alignment: NSTextAlignment = .natural
  ) -> UILabel {
    let label = UILabel()
    label.font = font
    label.adjustsFontForContentSizeCategory = true
    label.textColor = color
    label.numberOfLines = lines
    label.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
    label.textAlignment = alignment
    label.translatesAutoresizingMaskIntoConstraints = false
    label.setContentCompressionResistancePriority(.required, for: .vertical)
    return label
  }
}

/// 1 物理像素发丝线。
final class TiebaOKSignHairlineView: UIView {
  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = TiebaOKSignTheme.hairline
    heightAnchor.constraint(equalToConstant: 0.5).isActive = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

// MARK: - 卡片

class TiebaOKSignCardView: UIView {
  let stack = UIStackView()
  private var styleRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    layer.cornerRadius = TiebaDesignSystem.Radius.card
    layer.cornerCurve = .continuous
    clipsToBounds = true
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 0
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    styleRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
      UITraitDisplayScale.self,
    ]) { (view: TiebaOKSignCardView, _: UITraitCollection) in
      view.applyTheme()
    }
    applyTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme() {
    backgroundColor = TiebaOKSignTheme.cardBackground
  }
}

final class TiebaOKSignSectionHeaderView: UILabel {
  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    font = TiebaOKSignTypography.text(16, .semibold)
    adjustsFontForContentSizeCategory = true
    textColor = TiebaOKSignTheme.label
    numberOfLines = 0
    accessibilityTraits = .header
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

// MARK: - 范围行

final class TiebaOKSignScopeRow: UIView {
  private let titleLabel = TiebaOKSignTypography.makeLabel(
    font: TiebaOKSignTypography.text(16, .regular),
    color: TiebaOKSignTheme.label
  )
  private let subtitleLabel = TiebaOKSignTypography.makeLabel(
    font: TiebaOKSignTypography.mono(13, .regular),
    color: TiebaOKSignTheme.secondaryLabel
  )

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    let stack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 3
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 14),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
    isAccessibilityElement = true
    accessibilityTraits = .staticText
    titleLabel.isAccessibilityElement = false
    subtitleLabel.isAccessibilityElement = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(title: String, subtitle: String) {
    if titleLabel.text != title { titleLabel.text = title }
    if subtitleLabel.text != subtitle { subtitleLabel.text = subtitle }
    accessibilityLabel = "\(title)，\(subtitle)"
  }
}

// MARK: - 开关行

final class TiebaOKSignToggleRow: UIView, UIGestureRecognizerDelegate {
  private let titleLabel = TiebaOKSignTypography.makeLabel(
    font: TiebaOKSignTypography.text(16, .regular),
    color: TiebaOKSignTheme.label
  )
  private let subtitleLabel = TiebaOKSignTypography.makeLabel(
    font: TiebaOKSignTypography.text(13, .regular),
    color: TiebaOKSignTheme.secondaryLabel
  )
  private let toggle = UISwitch()
  private var configuredEnabled = true
  var onToggle: ((Bool) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    toggle.translatesAutoresizingMaskIntoConstraints = false
    toggle.onTintColor = TiebaOKSignTheme.brandFill
    toggle.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      self.onToggle?(self.toggle.isOn)
    }, for: .valueChanged)

    let labels = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
    labels.axis = .vertical
    labels.alignment = .fill
    labels.spacing = 2
    labels.translatesAutoresizingMaskIntoConstraints = false
    labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
    addSubview(labels)
    addSubview(toggle)
    NSLayoutConstraint.activate([
      labels.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
      labels.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -12),
      labels.topAnchor.constraint(equalTo: topAnchor, constant: 12),
      labels.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
      toggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
      toggle.centerYAnchor.constraint(equalTo: centerYAnchor),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
    ])
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    subtitleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
    toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
    toggle.setContentHuggingPriority(.required, for: .horizontal)

    let tap = UITapGestureRecognizer(target: self, action: #selector(handleRowTap))
    tap.delegate = self
    addGestureRecognizer(tap)
    titleLabel.isAccessibilityElement = false
    subtitleLabel.isAccessibilityElement = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  @objc private func handleRowTap() {
    guard configuredEnabled else { return }
    toggle.setOn(!toggle.isOn, animated: true)
    toggle.sendActions(for: .valueChanged)
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    guard let touched = touch.view else { return true }
    return !touched.isDescendant(of: toggle)
  }

  func configure(title: String, subtitle: String, value: Bool, enabled: Bool = true) {
    if titleLabel.text != title { titleLabel.text = title }
    if subtitleLabel.text != subtitle { subtitleLabel.text = subtitle }
    configuredEnabled = enabled
    if toggle.isOn != value { toggle.setOn(value, animated: false) }
    toggle.isEnabled = enabled
    isUserInteractionEnabled = enabled
    alpha = enabled ? 1 : 0.55
    toggle.accessibilityLabel = title
    toggle.accessibilityHint = subtitle
  }
}

// MARK: - 时间行

final class TiebaOKSignTimeRow: UIView {
  private static let formatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "HH:mm"
    return formatter
  }()

  private let titleLabel = TiebaOKSignTypography.makeLabel(
    font: TiebaOKSignTypography.text(16, .regular),
    color: TiebaOKSignTheme.label
  )
  private let subtitleLabel = TiebaOKSignTypography.makeLabel(
    font: TiebaOKSignTypography.text(13, .regular),
    color: TiebaOKSignTheme.secondaryLabel
  )
  private let picker = UIDatePicker()
  private var configuredEnabled = true
  var onPick: ((String) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    picker.preferredDatePickerStyle = .compact
    picker.datePickerMode = .time
    picker.minuteInterval = 1
    picker.translatesAutoresizingMaskIntoConstraints = false
    picker.setContentCompressionResistancePriority(.required, for: .horizontal)
    picker.setContentHuggingPriority(.required, for: .horizontal)
    picker.addAction(UIAction { [weak self] _ in
      guard let self, self.configuredEnabled else { return }
      let value = Self.formatter.string(from: self.picker.date)
      self.onPick?(value)
    }, for: .valueChanged)

    let labels = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
    labels.axis = .vertical
    labels.alignment = .fill
    labels.spacing = 2
    labels.translatesAutoresizingMaskIntoConstraints = false
    addSubview(labels)
    addSubview(picker)
    NSLayoutConstraint.activate([
      labels.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
      labels.trailingAnchor.constraint(lessThanOrEqualTo: picker.leadingAnchor, constant: -8),
      labels.topAnchor.constraint(equalTo: topAnchor, constant: 12),
      labels.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
      picker.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
      picker.centerYAnchor.constraint(equalTo: centerYAnchor),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
    ])
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    subtitleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
    titleLabel.isAccessibilityElement = false
    subtitleLabel.isAccessibilityElement = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private static func date(from time: String) -> Date {
    let parts = time.split(separator: ":").compactMap { Int($0) }
    let hour = parts.count == 2 ? min(max(parts[0], 0), 23) : 8
    let minute = parts.count == 2 ? min(max(parts[1], 0), 59) : 0
    var components = Calendar.current.dateComponents([.year, .month, .day], from: Date())
    components.hour = hour
    components.minute = minute
    components.second = 0
    return Calendar.current.date(from: components) ?? Date()
  }

  static func displayTime(_ time: String) -> String {
    date(from: time).formatted(date: .omitted, time: .shortened)
  }

  func configure(title: String, subtitle: String, time: String, enabled: Bool) {
    if titleLabel.text != title { titleLabel.text = title }
    if subtitleLabel.text != subtitle { subtitleLabel.text = subtitle }
    configuredEnabled = enabled
    picker.isEnabled = enabled
    picker.alpha = enabled ? 1 : 0.45
    let desired = Self.date(from: time)
    if Self.formatter.string(from: picker.date) != Self.formatter.string(from: desired) {
      picker.setDate(desired, animated: false)
    }
    picker.accessibilityLabel = title
    picker.accessibilityHint = subtitle
  }
}

// MARK: - 进度条

final class TiebaOKSignProgressBar: UIView {
  private let fillView = UIView()
  private var progress: Double = 0
  private var tintColorValue: UIColor = TiebaOKSignTheme.brandForeground

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    clipsToBounds = true
    layer.cornerRadius = 2
    layer.cornerCurve = .continuous
    backgroundColor = UIColor.tertiarySystemFill
    fillView.layer.cornerRadius = 2
    fillView.layer.cornerCurve = .continuous
    addSubview(fillView)
    isAccessibilityElement = true
    accessibilityLabel = "签到进度"
    accessibilityTraits = .updatesFrequently
    invalidateIntrinsicContentSize()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var intrinsicContentSize: CGSize {
    CGSize(width: UIView.noIntrinsicMetric, height: 4)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let clamped = min(max(progress, 0), 1)
    fillView.frame = CGRect(x: 0, y: 0, width: bounds.width * CGFloat(clamped), height: bounds.height)
  }

  func setProgress(_ value: Double, tint: UIColor, accessibilityValue: String? = nil) {
    let clamped = min(max(value.isFinite ? value : 0, 0), 1)
    let tintChanged = tintColorValue != tint
    tintColorValue = tint
    fillView.backgroundColor = tint
    if progress != clamped {
      progress = clamped
      setNeedsLayout()
    }
    if tintChanged { setNeedsLayout() }
    self.accessibilityValue = accessibilityValue
  }

  func applyTheme() {
    backgroundColor = .tertiarySystemFill
    fillView.backgroundColor = tintColorValue
  }
}

// MARK: - 逐吧进度行

struct TiebaOKSignProgressEntry: Equatable {
  let forumId: String
  let forumName: String
  /// pending / signing / success / failed / skipped / unconfirmed
  let status: String
  let exp: Int
}

final class TiebaOKSignProgressRowView: UIView {
  private let nameLabel = TiebaOKSignTypography.makeLabel(
    font: TiebaOKSignTypography.text(14, .regular),
    color: TiebaOKSignTheme.label,
    lines: 1
  )
  private let statusLabel = TiebaOKSignTypography.makeLabel(
    font: TiebaOKSignTypography.mono(13, .medium),
    color: TiebaOKSignTheme.secondaryLabel,
    lines: 1,
    alignment: .right
  )

  private var lastEntry: TiebaOKSignProgressEntry?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    addSubview(nameLabel)
    addSubview(statusLabel)
    nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    statusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    statusLabel.setContentHuggingPriority(.required, for: .horizontal)
    NSLayoutConstraint.activate([
      nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
      nameLabel.topAnchor.constraint(equalTo: topAnchor),
      nameLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
      nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: statusLabel.leadingAnchor, constant: -8),
      statusLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
      statusLabel.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
    ])
    isAccessibilityElement = true
    accessibilityTraits = .staticText
    nameLabel.isAccessibilityElement = false
    statusLabel.isAccessibilityElement = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(_ entry: TiebaOKSignProgressEntry) {
    guard lastEntry != entry else { return }
    lastEntry = entry
    nameLabel.text = TiebaSignCopy.forumDisplayName(entry.forumName)
    switch entry.status {
    case "success":
      statusLabel.text = entry.exp > 0 ? "+\(entry.exp) 经验" : "已签到"
      statusLabel.textColor = TiebaOKSignTheme.success
    case "failed":
      statusLabel.text = "签到失败"
      statusLabel.textColor = TiebaOKSignTheme.warning
    case "unconfirmed":
      statusLabel.text = "结果未确认"
      statusLabel.textColor = TiebaOKSignTheme.warning
    case "signing":
      statusLabel.text = "签到中…"
      statusLabel.textColor = TiebaOKSignTheme.brandForeground
    case "skipped":
      statusLabel.text = "未执行"
      statusLabel.textColor = TiebaOKSignTheme.secondaryLabel
    default:
      statusLabel.text = "等待中"
      statusLabel.textColor = TiebaOKSignTheme.secondaryLabel
    }
    accessibilityLabel = "\(entry.forumName)，\(statusLabel.text ?? "")"
  }
}

// MARK: - 展开/收起按钮（逐吧进度）

final class TiebaOKSignDisclosureButton: UIControl {
  private let titleLabel = TiebaOKSignTypography.makeLabel(
    font: TiebaOKSignTypography.text(14, .medium),
    color: TiebaOKSignTheme.brandForeground,
    lines: 1
  )
  private let chevronView = UIImageView()

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    isAccessibilityElement = true
    accessibilityTraits = .button
    chevronView.translatesAutoresizingMaskIntoConstraints = false
    chevronView.contentMode = .scaleAspectFit
    chevronView.tintColor = TiebaOKSignTheme.brandForeground
    addSubview(titleLabel)
    addSubview(chevronView)
    titleLabel.isAccessibilityElement = false
    chevronView.isAccessibilityElement = false
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    NSLayoutConstraint.activate([
      titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
      titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 10),
      titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
      chevronView.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 4),
      chevronView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
      chevronView.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
      chevronView.widthAnchor.constraint(equalToConstant: 12),
      chevronView.heightAnchor.constraint(equalToConstant: 12),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
    addAction(UIAction { [weak self] _ in
      self?.onPress?()
    }, for: .touchUpInside)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func accessibilityActivate() -> Bool {
    guard isEnabled, !isHidden else { return false }
    sendActions(for: .touchUpInside)
    return true
  }

  var onPress: (() -> Void)?

  func configure(title: String, expanded: Bool) {
    if titleLabel.text != title { titleLabel.text = title }
    let symbol = expanded ? "chevron.up" : "chevron.down"
    let config = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
    chevronView.image = UIImage(systemName: symbol, withConfiguration: config)
    accessibilityLabel = title
    accessibilityValue = expanded ? "已展开" : "已收起"
    accessibilityHint = expanded ? "收起逐吧进度" : "展开查看逐吧进度"
  }
}

// MARK: - 结果卡

struct TiebaOKSignResultState: Equatable {
  enum Phase: Equatable {
    case idle
    case signing
    case completed
    case noTargets
    case cancelled
    case failed
    case interrupted
  }

  let phase: Phase
  let title: String
  let lines: [String]
  let currentForum: String?
  let done: Int
  let total: Int
  let success: Int
  let fail: Int
  let exp: Int
  let progress: Double
  let canDismiss: Bool
  let canRetry: Bool
  let isProgressExpanded: Bool
  let disclosureTitle: String?
  let progressEntries: [TiebaOKSignProgressEntry]
}

final class TiebaOKSignResultCardView: TiebaOKSignCardView {
  private let bodyStack = UIStackView()
  private let headerRow = UIStackView()
  private let iconView = UIImageView()
  private let titleLabel = TiebaOKSignTypography.makeLabel(
    font: TiebaOKSignTypography.mono(17, .semibold),
    color: TiebaOKSignTheme.label
  )
  private let dismissButton = UIButton(type: .system)
  private let currentForumLabel = TiebaOKSignTypography.makeLabel(
    font: TiebaOKSignTypography.text(13, .regular),
    color: TiebaOKSignTheme.secondaryLabel,
    lines: 1
  )
  private let progressLineLabel = TiebaOKSignTypography.makeLabel(
    font: TiebaOKSignTypography.mono(17, .semibold),
    color: TiebaOKSignTheme.label
  )
  private let statsLabel = TiebaOKSignTypography.makeLabel(
    font: TiebaOKSignTypography.mono(13, .regular),
    color: TiebaOKSignTheme.secondaryLabel
  )
  private let signingExpLabel = TiebaOKSignTypography.makeLabel(
    font: TiebaOKSignTypography.mono(13, .regular),
    color: TiebaOKSignTheme.secondaryLabel
  )
  private let detailStack = UIStackView()
  private let progressBar = TiebaOKSignProgressBar()
  private let retryButton = TiebaOKSignActionButton(minHeight: 44)
  private let disclosureButton = TiebaOKSignDisclosureButton()
  private let progressListContainer = UIView()
  private let progressListStack = UIStackView()
  private var detailLabels: [UILabel] = []
  private var renderedLines: [String] = []
  private var rows: [String: TiebaOKSignProgressRowView] = [:]
  private var rowOrder: [String] = []
  private var resultGroupSizes: [Int] = []
  private var lastState: TiebaOKSignResultState?
  private var lastExpanded = false

  var onDismiss: (() -> Void)?
  var onRetry: (() -> Void)?
  var onToggleProgressList: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    setup()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func setup() {
    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.contentMode = .scaleAspectFit
    iconView.setContentHuggingPriority(.required, for: .horizontal)
    iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

    dismissButton.translatesAutoresizingMaskIntoConstraints = false
    dismissButton.setTitle("关闭", for: .normal)
    dismissButton.titleLabel?.font = TiebaOKSignTypography.text(14, .medium)
    dismissButton.titleLabel?.adjustsFontForContentSizeCategory = true
    dismissButton.setTitleColor(TiebaOKSignTheme.secondaryLabel, for: .normal)
    dismissButton.accessibilityLabel = "关闭签到结果"
    dismissButton.addAction(UIAction { [weak self] _ in
      TiebaSceneHaptics.fire("press")
      self?.onDismiss?()
    }, for: .touchUpInside)
    NSLayoutConstraint.activate([
      dismissButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      dismissButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])

    headerRow.axis = .horizontal
    headerRow.alignment = .center
    headerRow.spacing = 8
    headerRow.translatesAutoresizingMaskIntoConstraints = false
    headerRow.addArrangedSubview(iconView)
    headerRow.addArrangedSubview(titleLabel)
    headerRow.addArrangedSubview(dismissButton)
    titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    headerRow.setCustomSpacing(4, after: titleLabel)

    detailStack.axis = .vertical
    detailStack.alignment = .fill
    detailStack.spacing = 4
    detailStack.translatesAutoresizingMaskIntoConstraints = false

    retryButton.addAction(UIAction { [weak self] _ in
      self?.onRetry?()
    }, for: .touchUpInside)

    disclosureButton.onPress = { [weak self] in
      TiebaSceneHaptics.fire("press")
      self?.onToggleProgressList?()
    }

    progressListContainer.translatesAutoresizingMaskIntoConstraints = false
    progressListContainer.layer.cornerRadius = TiebaDesignSystem.Radius.media
    progressListContainer.layer.cornerCurve = .continuous
    progressListContainer.clipsToBounds = true
    progressListContainer.backgroundColor = TiebaOKSignTheme.insetBackground
    progressListStack.axis = .vertical
    progressListStack.alignment = .fill
    progressListStack.spacing = 6
    progressListStack.translatesAutoresizingMaskIntoConstraints = false
    progressListContainer.addSubview(progressListStack)
    NSLayoutConstraint.activate([
      progressListStack.leadingAnchor.constraint(equalTo: progressListContainer.leadingAnchor, constant: 12),
      progressListStack.trailingAnchor.constraint(equalTo: progressListContainer.trailingAnchor, constant: -12),
      progressListStack.topAnchor.constraint(equalTo: progressListContainer.topAnchor, constant: 10),
      progressListStack.bottomAnchor.constraint(equalTo: progressListContainer.bottomAnchor, constant: -10),
    ])

    bodyStack.axis = .vertical
    bodyStack.alignment = .fill
    bodyStack.spacing = 8
    bodyStack.translatesAutoresizingMaskIntoConstraints = false
    bodyStack.addArrangedSubview(headerRow)
    bodyStack.addArrangedSubview(currentForumLabel)
    bodyStack.addArrangedSubview(progressLineLabel)
    bodyStack.addArrangedSubview(statsLabel)
    bodyStack.addArrangedSubview(signingExpLabel)
    bodyStack.addArrangedSubview(detailStack)
    bodyStack.addArrangedSubview(progressBar)
    bodyStack.addArrangedSubview(retryButton)
    bodyStack.addArrangedSubview(disclosureButton)
    bodyStack.addArrangedSubview(progressListContainer)
    bodyStack.setCustomSpacing(2, after: currentForumLabel)

    for view in [
      currentForumLabel, progressLineLabel, statsLabel, signingExpLabel,
      detailStack, progressBar, retryButton, disclosureButton, progressListContainer,
    ] {
      view.isHidden = true
    }
    iconView.isHidden = true

    let body = UIView()
    body.translatesAutoresizingMaskIntoConstraints = false
    body.addSubview(bodyStack)
    NSLayoutConstraint.activate([
      bodyStack.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 16),
      bodyStack.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -16),
      bodyStack.topAnchor.constraint(equalTo: body.topAnchor, constant: 12),
      bodyStack.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -16),
    ])
    stack.addArrangedSubview(body)
  }

  override func applyTheme() {
    super.applyTheme()
    progressListContainer.backgroundColor = TiebaOKSignTheme.insetBackground
  }

  func apply(_ state: TiebaOKSignResultState) {
    guard lastState != state else { return }
    let phaseChanged = lastState?.phase != nil && lastState?.phase != state.phase
    let update = { [self] in
      lastState = state
      applyContent(state)
    }
    if phaseChanged {
      bodyStack.alpha = 0
      update()
      TiebaMotionSpec.animate(.snappy, motion: {}, fade: { [weak self] in
        self?.bodyStack.alpha = 1
      })
    } else {
      update()
    }
  }

  private func applyContent(_ state: TiebaOKSignResultState) {
    titleLabel.text = state.title
    dismissButton.isHidden = !state.canDismiss

    let isSigning = state.phase == .signing
    let iconName: String?
    let iconColor: UIColor
    switch state.phase {
    case .idle, .signing, .completed, .noTargets:
      iconName = "checkmark.seal.fill"
      iconColor = TiebaOKSignTheme.seal
    case .cancelled:
      iconName = "xmark.circle"
      iconColor = TiebaOKSignTheme.secondaryLabel
    case .failed:
      iconName = "exclamationmark.circle.fill"
      iconColor = TiebaOKSignTheme.warning
    case .interrupted:
      iconName = "pause.circle"
      iconColor = TiebaOKSignTheme.secondaryLabel
    }
    if let iconName {
      iconView.isHidden = false
      iconView.image = UIImage(
        systemName: iconName,
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
      )
      iconView.tintColor = iconColor
    } else {
      iconView.isHidden = true
      iconView.image = nil
    }

    // 进行中
    if isSigning {
      let forum = state.currentForum?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      if forum.isEmpty {
        currentForumLabel.text = state.total == 0 ? "正在准备签到" : (state.done >= state.total ? "正在汇总结果" : "等待下一批签到")
      } else {
        currentForumLabel.text = "正在签到 \(TiebaSignCopy.forumDisplayName(forum))"
      }
      currentForumLabel.isHidden = false

      if state.total > 0 {
        progressLineLabel.text = "已处理 \(state.done) / \(state.total)"
        progressLineLabel.isHidden = false
        statsLabel.text = "成功 \(state.success) · 失败 \(state.fail)"
        statsLabel.isHidden = false
      } else {
        progressLineLabel.isHidden = true
        statsLabel.isHidden = true
      }
      if state.exp > 0 {
        signingExpLabel.text = "今日获得 \(state.exp) 经验"
        signingExpLabel.isHidden = false
      } else {
        signingExpLabel.isHidden = true
      }
      if state.total > 0 {
        progressBar.isHidden = false
        progressBar.setProgress(
          state.progress,
          tint: TiebaOKSignTheme.seal,
          accessibilityValue: "已处理 \(state.done) / \(state.total)"
        )
      } else {
        progressBar.isHidden = true
      }
      setDetailLines([], emphasizeFirst: false)
      retryButton.isHidden = true
    } else {
      currentForumLabel.isHidden = true
      progressLineLabel.isHidden = state.total == 0 || state.phase == .idle
      progressLineLabel.text = "已处理 \(state.done) / \(state.total)"
      statsLabel.isHidden = true
      signingExpLabel.isHidden = true

      setDetailLines(state.lines, emphasizeFirst: state.phase == .failed)
      if state.lines.isEmpty {
        detailStack.isHidden = true
      } else {
        detailStack.isHidden = false
      }

      let showBar: Bool
      let barProgress: Double
      let barTint: UIColor
      switch state.phase {
      case .completed, .idle:
        showBar = state.total > 0
        barProgress = state.progress
        barTint = TiebaOKSignTheme.seal
      case .cancelled, .failed:
        showBar = state.total > 0
        barProgress = state.progress
        barTint = state.phase == .failed ? TiebaOKSignTheme.warning : TiebaOKSignTheme.secondaryLabel
      case .noTargets, .interrupted, .signing:
        showBar = false
        barProgress = 0
        barTint = TiebaOKSignTheme.secondaryLabel
      }
      progressBar.isHidden = !showBar
      if showBar {
        progressBar.setProgress(
          barProgress,
          tint: barTint,
          accessibilityValue: state.phase == .idle ? state.title : progressLineLabel.text
        )
      }
      retryButton.isHidden = !state.canRetry
      if state.canRetry {
        let failed = state.progressEntries.contains { $0.status == "failed" || $0.status == "unconfirmed" }
        let title = failed ? "重试失败或未确认的吧" : (state.progressEntries.isEmpty ? "重新获取签到范围" : "继续未执行的签到")
        retryButton.configure(title: title, icon: "arrow.clockwise", style: .outline)
        retryButton.accessibilityHint = "先核对签到状态，跳过已签到的吧"
      }
    }

    let hasEntries = !state.progressEntries.isEmpty
    disclosureButton.configure(
      title: state.disclosureTitle ?? "逐吧进度",
      expanded: state.isProgressExpanded
    )
    disclosureButton.isHidden = !hasEntries

    let showList = hasEntries && state.isProgressExpanded
    let wasHidden = progressListContainer.isHidden
    if showList {
      updateProgressRows(state.progressEntries, signing: isSigning)
    }
    progressListContainer.isHidden = !showList
    if showList && wasHidden && lastExpanded != state.isProgressExpanded {
      progressListContainer.alpha = 0
      TiebaMotionSpec.animate(.snappy, motion: {}, fade: { [weak self] in
        self?.progressListContainer.alpha = 1
      })
    } else if showList {
      progressListContainer.alpha = 1
    }
    lastExpanded = state.isProgressExpanded
  }

  private func setDetailLines(_ lines: [String], emphasizeFirst: Bool) {
    guard renderedLines != lines else { return }
    renderedLines = lines
    detailLabels.forEach { $0.removeFromSuperview() }
    detailLabels.removeAll()
    for (index, line) in lines.enumerated() {
      let color = (emphasizeFirst && index > 0)
        ? TiebaOKSignTheme.secondaryLabel
        : TiebaOKSignTheme.label
      let label = TiebaOKSignTypography.makeLabel(
        font: TiebaOKSignTypography.text(15, .regular),
        color: color
      )
      label.text = line
      detailStack.addArrangedSubview(label)
      detailLabels.append(label)
    }
  }

  private func updateProgressRows(_ entries: [TiebaOKSignProgressEntry], signing: Bool) {
    // 执行时沿用服务顺序，结束后再分组，避免已展开的列表随进度跳动。
    let groups: [(String, [TiebaOKSignProgressEntry])] = signing ? [("", entries)] : [
      ("待处理", entries.filter { $0.status != "success" }),
      ("成功", entries.filter { $0.status == "success" }),
    ]
    let sizes = groups.map { $0.1.count }
    let ids = groups.flatMap { $0.1.map(\.forumId) }
    if ids != rowOrder || sizes != resultGroupSizes {
      progressListStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
      rows.removeAll()
      rowOrder = ids
      resultGroupSizes = sizes
      for (title, group) in groups where !group.isEmpty {
        if !title.isEmpty {
          let header = TiebaOKSignSectionHeaderView()
          header.text = "\(title)（\(group.count)）"
          progressListStack.addArrangedSubview(header)
        }
        for entry in group {
          let row = TiebaOKSignProgressRowView()
          rows[entry.forumId] = row
          progressListStack.addArrangedSubview(row)
        }
      }
    }
    for entry in entries {
      rows[entry.forumId]?.configure(entry)
    }
  }
}

// MARK: - 操作按钮

final class TiebaOKSignActionButton: TiebaHomeSignButton {
  enum Style {
    case primary
    case cancel
    case outline
  }

  private let contentStack = UIStackView()
  private let iconView = UIImageView()
  private let label = UILabel()
  private let minHeight: CGFloat
  private var configuredTitle = ""
  private var currentIcon: String?
  private var currentStyle: Style = .primary
  private var styleRegistration: UITraitChangeRegistration?

  init(minHeight: CGFloat = 50) {
    self.minHeight = minHeight
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    isAccessibilityElement = true
    accessibilityTraits = .button
    layer.cornerRadius = TiebaDesignSystem.Radius.media
    layer.cornerCurve = .continuous
    layer.borderWidth = 1
    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.contentMode = .scaleAspectFit
    iconView.setContentHuggingPriority(.required, for: .horizontal)
    iconView.setContentCompressionResistancePriority(.required, for: .horizontal)
    label.translatesAutoresizingMaskIntoConstraints = false
    label.font = TiebaOKSignTypography.text(16, .semibold)
    label.adjustsFontForContentSizeCategory = true
    label.numberOfLines = 0
    label.textAlignment = .center
    label.isAccessibilityElement = false
    label.setContentCompressionResistancePriority(.required, for: .vertical)
    contentStack.axis = .horizontal
    contentStack.alignment = .center
    contentStack.spacing = 6
    contentStack.isUserInteractionEnabled = false
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    contentStack.addArrangedSubview(iconView)
    contentStack.addArrangedSubview(label)
    addSubview(contentStack)
    NSLayoutConstraint.activate([
      contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
      contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
      contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
      contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
      contentStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 10),
      contentStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -10),
      iconView.widthAnchor.constraint(equalToConstant: 18),
      iconView.heightAnchor.constraint(equalToConstant: 18),
    ])
    label.isAccessibilityElement = false
    styleRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
      UITraitPreferredContentSizeCategory.self,
    ]) { (button: TiebaOKSignActionButton, _: UITraitCollection) in
      button.applyStyleColors()
      button.invalidateIntrinsicContentSize()
    }
    addTarget(self, action: #selector(pressDown), for: [.touchDown, .touchDragEnter])
    addTarget(self, action: #selector(pressUp), for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var intrinsicContentSize: CGSize {
    let lineHeight = ceil(label.font.lineHeight)
    return CGSize(width: UIView.noIntrinsicMetric, height: max(minHeight, lineHeight + 24))
  }

  override var isHighlighted: Bool {
    didSet { alpha = isEnabled ? (isHighlighted ? 0.78 : 1) : 0.45 }
  }

  override var isEnabled: Bool {
    didSet { alpha = isEnabled ? (isHighlighted ? 0.78 : 1) : 0.45 }
  }

  override func accessibilityActivate() -> Bool {
    guard isEnabled, !isHidden else { return false }
    sendActions(for: .touchUpInside)
    return true
  }

  @objc private func pressDown() {
    isHighlighted = true
  }

  @objc private func pressUp() {
    isHighlighted = false
  }

  func configure(title: String, icon: String? = nil, style: Style) {
    if configuredTitle != title {
      cancelTracking(with: nil)
      configuredTitle = title
      label.text = title
      accessibilityLabel = title
      invalidateIntrinsicContentSize()
    }
    if currentIcon != icon {
      currentIcon = icon
      if let icon {
        iconView.isHidden = false
        iconView.image = UIImage(
          systemName: icon,
          withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        )
      } else {
        iconView.isHidden = true
        iconView.image = nil
      }
    }
    currentStyle = style
    applyStyleColors()
  }

  private func applyStyleColors() {
    switch currentStyle {
    case .primary:
      backgroundColor = TiebaOKSignTheme.brandFill
      label.textColor = TiebaOKSignTheme.onBrand
      iconView.tintColor = TiebaOKSignTheme.onBrand
      layer.borderColor = UIColor.clear.cgColor
    case .cancel:
      backgroundColor = TiebaOKSignTheme.cardBackground
      label.textColor = TiebaOKSignTheme.warning
      iconView.tintColor = TiebaOKSignTheme.warning
      layer.borderColor = TiebaOKSignTheme.warning.resolvedColor(with: traitCollection).cgColor
    case .outline:
      backgroundColor = TiebaOKSignTheme.cardBackground
      label.textColor = TiebaOKSignTheme.brandForeground
      iconView.tintColor = TiebaOKSignTheme.brandForeground
      layer.borderColor = TiebaOKSignTheme.hairline.resolvedColor(with: traitCollection).cgColor
    }
  }
}

// MARK: - 固定底部操作区

final class TiebaOKSignBottomBar: UIView {
  let actionButton = TiebaOKSignActionButton(minHeight: 50)
  private var styleRegistration: UITraitChangeRegistration?
  private let statusLabel = TiebaOKSignTypography.makeLabel(
    font: TiebaOKSignTypography.text(12, .regular),
    color: TiebaOKSignTheme.secondaryLabel,
    lines: 0,
    alignment: .center
  )

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    let hairline = TiebaOKSignHairlineView()
    addSubview(hairline)
    let content = UIStackView(arrangedSubviews: [statusLabel, actionButton])
    content.axis = .vertical
    content.alignment = .fill
    content.spacing = 8
    content.translatesAutoresizingMaskIntoConstraints = false
    addSubview(content)
    statusLabel.text = "设置修改即时生效"

    let fillWidth = content.widthAnchor.constraint(equalTo: widthAnchor, constant: -32)
    fillWidth.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
      hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
      hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
      hairline.topAnchor.constraint(equalTo: topAnchor),
      content.topAnchor.constraint(equalTo: topAnchor, constant: 10),
      content.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -10),
      content.centerXAnchor.constraint(equalTo: centerXAnchor),
      content.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
      content.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
      content.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth),
      fillWidth,
    ])
    content.setCustomSpacing(6, after: statusLabel)
    styleRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (bar: TiebaOKSignBottomBar, _: UITraitCollection) in
      bar.applyTheme()
    }
    applyTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme() {
    backgroundColor = TiebaOKSignTheme.cardBackground
  }
}
