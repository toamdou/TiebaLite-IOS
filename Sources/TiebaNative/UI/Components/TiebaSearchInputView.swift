// 统一搜索输入控件与系统搜索框样式。
//
// - `TiebaSearchInputView`：吧内搜索 / 广场搜索共用的「放大镜 + UITextField + 清除」
//   胶囊输入框。IME 组合期（markedText）照常抛出 onTextChange，由业务方按 isComposing
//   自行决定是否发起搜索（保持各页既有行为）；程序化 setText 不触发回调。
// - `TiebaSearchFieldStyle.configureSystemSearchField`：全局搜索保留系统
//   UISearchController / UISearchTextField，只统一字号、键盘与无障碍配置。
import UIKit

@MainActor
enum TiebaSearchFieldStyle {
  /// 顶栏/搜索框字体：跟随 Dynamic Type 与应用字号，封顶避免撑破 44pt 输入框。
  static func cappedFont(
    size: CGFloat,
    weight: UIFont.Weight,
    maximum: CGFloat
  ) -> UIFont {
    TiebaSimpleText.cappedFont(
      size: size, weight: weight, maximumPointSize: maximum)
  }

  /// 全局搜索（系统 UISearchTextField）统一配置。
  static func configureSystemSearchField(
    _ field: UISearchTextField,
    placeholder: String,
    accessibilityLabel: String,
    accessibilityHint: String,
    tint: UIColor
  ) {
    field.font = cappedFont(
      size: TiebaDesignSystem.Typography.body, weight: .regular, maximum: 22)
    field.textColor = .label
    field.tintColor = tint
    field.placeholder = placeholder
    field.returnKeyType = .search
    field.autocorrectionType = .no
    field.autocapitalizationType = .none
    field.spellCheckingType = .no
    field.enablesReturnKeyAutomatically = true
    field.clearButtonMode = .whileEditing
    field.accessibilityLabel = accessibilityLabel
    field.accessibilityHint = accessibilityHint
  }
}

struct TiebaSearchInputStyle {
  var placeholder: String
  var font: UIFont
  var placeholderColor: UIColor
  var textColor: UIColor
  var tintColor: UIColor
  var boxBackgroundColor: UIColor
  var iconColor: UIColor
  var clearColor: UIColor
  var borderColor: UIColor?
  var borderWidth: CGFloat
  var cornerRadius: CGFloat = TiebaDesignSystem.Radius.media
}

@MainActor
final class TiebaSearchInputView: UIView, UITextFieldDelegate {
  var onTextChange: ((String) -> Void)?
  var onReturn: ((String) -> Void)?
  var onClear: (() -> Void)?
  var onEditingChanged: ((Bool) -> Void)?

  let textField = UITextField()
  private let iconView = UIImageView()
  private let clearButton = UIButton(type: .system)
  private var clearButtonWidth: NSLayoutConstraint?
  private var isEditingField = false

  var text: String { textField.text ?? "" }
  var isComposing: Bool { textField.markedTextRange != nil }
  var isEditing: Bool { isEditingField }

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    layer.masksToBounds = true
    layer.cornerCurve = .continuous

    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.image = UIImage(
      systemName: "magnifyingglass",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .regular))
    iconView.contentMode = .center
    iconView.isAccessibilityElement = false

    textField.translatesAutoresizingMaskIntoConstraints = false
    textField.backgroundColor = .clear
    textField.borderStyle = .none
    textField.clearButtonMode = .never
    textField.returnKeyType = .search
    textField.enablesReturnKeyAutomatically = true
    textField.autocorrectionType = .no
    textField.autocapitalizationType = .none
    textField.spellCheckingType = .no
    textField.delegate = self
    textField.addTarget(self, action: #selector(handleEditingChanged), for: .editingChanged)

    clearButton.translatesAutoresizingMaskIntoConstraints = false
    var clearConfig = UIButton.Configuration.plain()
    clearConfig.image = UIImage(
      systemName: "xmark.circle.fill",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .regular))
    clearConfig.contentInsets = .zero
    clearButton.configuration = clearConfig
    clearButton.accessibilityLabel = "清除搜索内容"
    clearButton.addTarget(self, action: #selector(handleClear), for: .touchUpInside)

    addSubview(iconView)
    addSubview(textField)
    addSubview(clearButton)
    let clearWidth = clearButton.widthAnchor.constraint(equalToConstant: 0)
    clearButtonWidth = clearWidth
    let fieldHug = heightAnchor.constraint(equalTo: textField.heightAnchor, constant: 16)
    fieldHug.priority = UILayoutPriority(750)
    NSLayoutConstraint.activate([
      heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      fieldHug,

      iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.ms),
      iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
      iconView.widthAnchor.constraint(equalToConstant: 18),
      iconView.heightAnchor.constraint(equalToConstant: 18),

      textField.leadingAnchor.constraint(
        equalTo: iconView.trailingAnchor, constant: TiebaDesignSystem.Space.s),
      textField.trailingAnchor.constraint(equalTo: clearButton.leadingAnchor, constant: -TiebaDesignSystem.Space.xs),
      textField.centerYAnchor.constraint(equalTo: centerYAnchor),
      textField.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
      textField.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: TiebaDesignSystem.Space.s),
      textField.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -TiebaDesignSystem.Space.s),

      clearButton.trailingAnchor.constraint(equalTo: trailingAnchor),
      clearButton.centerYAnchor.constraint(equalTo: centerYAnchor),
      clearWidth,
      clearButton.heightAnchor.constraint(equalToConstant: 44),
    ])

    let tap = UITapGestureRecognizer(target: self, action: #selector(handleBoxTap))
    tap.cancelsTouchesInView = false
    addGestureRecognizer(tap)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func apply(style: TiebaSearchInputStyle) {
    backgroundColor = style.boxBackgroundColor
    layer.cornerRadius = style.cornerRadius
    layer.borderWidth = style.borderWidth
    layer.borderColor = style.borderColor?.resolvedColor(with: traitCollection).cgColor
    iconView.tintColor = style.iconColor
    textField.textColor = style.textColor
    textField.tintColor = style.tintColor
    textField.font = style.font
    textField.attributedPlaceholder = NSAttributedString(
      string: style.placeholder,
      attributes: [
        .font: style.font,
        .foregroundColor: style.placeholderColor,
      ])
    textField.accessibilityLabel = style.placeholder
    clearButton.configuration?.baseForegroundColor = style.clearColor
    updateClearButton()
  }

  func setText(_ value: String) {
    guard textField.markedTextRange == nil else { return }
    if textField.text != value { textField.text = value }
    updateClearButton()
  }

  func updateClearButton() {
    let empty = text.isEmpty
    clearButton.isHidden = empty
    clearButtonWidth?.constant = empty ? 0 : 44
  }

  @objc private func handleBoxTap() {
    guard !textField.isFirstResponder else { return }
    textField.becomeFirstResponder()
  }

  @objc private func handleEditingChanged() {
    guard textField.markedTextRange == nil else { return }
    updateClearButton()
    onTextChange?(text)
  }

  @objc private func handleClear() {
    guard textField.markedTextRange == nil else { return }
    setText("")
    onTextChange?("")
    onClear?()
  }

  func textFieldDidBeginEditing(_ textField: UITextField) {
    isEditingField = true
    updateClearButton()
    onEditingChanged?(true)
  }

  func textFieldDidEndEditing(_ textField: UITextField) {
    isEditingField = false
    updateClearButton()
    onEditingChanged?(false)
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    guard textField.markedTextRange == nil else { return false }
    onReturn?(textField.text ?? "")
    return true
  }
}
