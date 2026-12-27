// TiebaSettingsPreviewViews —— 设置页专用预览组件（主题实时预览 / mini 页面缩略 /
// 主题模式与色板卡片 / 图片布局缩略 / 关于页 hero）
//
// 只用中性表面、发丝线、品牌小面积点缀；无图片背景、无装饰渐变、无重阴影。
import UIKit

// MARK: - 主题实时预览

final class TiebaThemePreviewView: UIView, TiebaSettingsThemed {
  var draftPrimary: String? {
    didSet { if oldValue != draftPrimary { applySettingsAppearance() } }
  }
  private let innerCard = UIView()
  private let titleLabel = UILabel()
  private let bodyLabel = UILabel()
  private let metaLabel = UILabel()
  private let divider = TiebaSettingsHairlineView()
  private let selectedRow = UIView()
  private let selectedLabel = UILabel()
  private let selectedCheck = UIImageView()
  private let sourceLabel = UILabel()
  private let avatar = UIImageView(image: UIImage(systemName: "camera.circle.fill"))
  private let contentStack = UIStackView()

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    layer.cornerRadius = TiebaDesignSystem.Radius.card
    layer.cornerCurve = .continuous
    clipsToBounds = true

    innerCard.translatesAutoresizingMaskIntoConstraints = false
    innerCard.layer.cornerRadius = TiebaDesignSystem.Radius.card
    innerCard.layer.cornerCurve = .continuous
    sourceLabel.text = "摄影吧 · 山间来信"
    sourceLabel.font = TiebaSettingsStyle.font(14, .semibold)
    sourceLabel.numberOfLines = 0
    avatar.contentMode = .scaleAspectFit
    avatar.widthAnchor.constraint(equalToConstant: 28).isActive = true
    avatar.heightAnchor.constraint(equalToConstant: 28).isActive = true
    let source = UIStackView(arrangedSubviews: [avatar, sourceLabel])
    source.alignment = .center
    source.spacing = TiebaDesignSystem.Space.s
    titleLabel.text = "在山顶等到了一场日出"
    titleLabel.font = TiebaSettingsStyle.previewTitleFont()
    titleLabel.numberOfLines = 0
    bodyLabel.text = "六点刚过，第一束光越过山脊，整片云海都变成了金色。"
    bodyLabel.font = TiebaSettingsStyle.previewBodyFont()
    bodyLabel.numberOfLines = 0
    metaLabel.text = "12 分钟前 · 36 赞 · 8 回复"
    metaLabel.font = TiebaSettingsStyle.previewMetaFont()
    metaLabel.numberOfLines = 0

    selectedRow.layer.cornerRadius = TiebaDesignSystem.Radius.media
    selectedRow.layer.cornerCurve = .continuous
    selectedLabel.font = TiebaSettingsStyle.font(15, .medium)
    selectedLabel.numberOfLines = 0
    selectedLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    selectedCheck.image = UIImage(
      systemName: "checkmark",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
    )
    selectedCheck.contentMode = .center
    selectedCheck.setContentHuggingPriority(.required, for: .horizontal)
    let selectedStack = UIStackView(arrangedSubviews: [selectedLabel, selectedCheck])
    selectedStack.axis = .horizontal
    selectedStack.alignment = .center
    selectedStack.spacing = TiebaDesignSystem.Space.s
    selectedStack.translatesAutoresizingMaskIntoConstraints = false
    selectedRow.addSubview(selectedStack)
    NSLayoutConstraint.activate([
      selectedStack.leadingAnchor.constraint(
        equalTo: selectedRow.leadingAnchor, constant: TiebaDesignSystem.Space.ms),
      selectedStack.trailingAnchor.constraint(
        equalTo: selectedRow.trailingAnchor, constant: -TiebaDesignSystem.Space.ms),
      selectedStack.topAnchor.constraint(
        equalTo: selectedRow.topAnchor, constant: TiebaDesignSystem.Space.s),
      selectedStack.bottomAnchor.constraint(
        equalTo: selectedRow.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      selectedRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])

    contentStack.axis = .vertical
    contentStack.spacing = TiebaDesignSystem.Space.s
    contentStack.alignment = .fill
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    contentStack.addArrangedSubview(source)
    contentStack.addArrangedSubview(titleLabel)
    contentStack.addArrangedSubview(bodyLabel)
    contentStack.addArrangedSubview(metaLabel)
    contentStack.addArrangedSubview(divider)
    contentStack.addArrangedSubview(selectedRow)
    innerCard.addSubview(contentStack)

    addSubview(innerCard)
    NSLayoutConstraint.activate([
      innerCard.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      innerCard.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      innerCard.topAnchor.constraint(
        equalTo: topAnchor, constant: TiebaDesignSystem.Space.m),
      innerCard.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.m),

      contentStack.leadingAnchor.constraint(
        equalTo: innerCard.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      contentStack.trailingAnchor.constraint(
        equalTo: innerCard.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      contentStack.topAnchor.constraint(
        equalTo: innerCard.topAnchor, constant: TiebaDesignSystem.Space.m),
      contentStack.bottomAnchor.constraint(
        equalTo: innerCard.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
    ])

    for label in [titleLabel, bodyLabel, metaLabel, selectedLabel, sourceLabel] {
      label.isAccessibilityElement = false
    }
    selectedCheck.isAccessibilityElement = false
    isAccessibilityElement = true
    accessibilityLabel = "信息流与设置行预览"
    accessibilityTraits = .staticText

    applySettingsAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applySettingsAppearance() {
    var theme = TiebaChromeTheme.current
    let previewsDraft = TiebaThemeCatalog.currentThemeValue(dark: theme.dark) == "custom"
    if previewsDraft, let draftPrimary, let tint = TiebaFormColor.hex(draftPrimary) {
      theme.tint = tint
    }
    backgroundColor = theme.groupedBackground
    innerCard.backgroundColor = theme.surface(.primary)
    avatar.tintColor = theme.tint
    sourceLabel.textColor = theme.labelColor
    let mode = theme.dark ? "深色" : "浅色"
    let follow = TiebaPreferences.bool("followSystemDarkMode", default: true)
    selectedLabel.text = (follow ? "跟随系统 · " : "") + mode + " · " + TiebaThemeCatalog.currentThemeLabel(dark: theme.dark)
    if previewsDraft, let draftPrimary {
      selectedLabel.text = (selectedLabel.text ?? "") + " · \(draftPrimary)（未应用）"
    }
    accessibilityValue = selectedLabel.text
    titleLabel.textColor = theme.labelColor
    bodyLabel.textColor = theme.labelColor
    metaLabel.textColor = theme.metadataLabel
    divider.backgroundColor = TiebaSettingsStyle.hairline
    selectedRow.backgroundColor = theme.selectedBackground
    selectedLabel.textColor = theme.selectedForeground
    selectedCheck.tintColor = theme.selectedForeground
  }
}

// MARK: - Mini 页面缩略（浅色 / 深色 / 任意主题与强调色）

struct TiebaThemeMiniStyle: Equatable {
  let isDark: Bool
  let themeName: String
  let customPrimary: String?
}

final class TiebaMiniPagePreviewView: UIView {
  private let cardView = UIView()
  private let glyphLabel = UILabel()
  private let lineView = UILabel()
  private let accentView = UIView()
  private var currentStyle: TiebaThemeMiniStyle?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    layer.cornerRadius = TiebaDesignSystem.Radius.media
    layer.cornerCurve = .continuous
    layer.borderWidth = TiebaDesignSystem.Surface.hairline
    clipsToBounds = true
    isAccessibilityElement = false

    cardView.translatesAutoresizingMaskIntoConstraints = false
    cardView.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    cardView.layer.cornerCurve = .continuous
    addSubview(cardView)

    glyphLabel.text = "摄影吧"
    glyphLabel.font = .systemFont(ofSize: 9, weight: .semibold)
    glyphLabel.adjustsFontSizeToFitWidth = true
    glyphLabel.translatesAutoresizingMaskIntoConstraints = false
    cardView.addSubview(glyphLabel)

    lineView.text = "山顶日出"
    lineView.font = .systemFont(ofSize: 8)
    lineView.adjustsFontSizeToFitWidth = true
    lineView.translatesAutoresizingMaskIntoConstraints = false
    cardView.addSubview(lineView)

    accentView.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    accentView.layer.cornerCurve = .continuous
    accentView.translatesAutoresizingMaskIntoConstraints = false
    cardView.addSubview(accentView)

    NSLayoutConstraint.activate([
      cardView.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.xs),
      cardView.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.xs),
      cardView.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.xs),
      cardView.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.xs),

      glyphLabel.leadingAnchor.constraint(
        equalTo: cardView.leadingAnchor, constant: TiebaDesignSystem.Space.xs),
      glyphLabel.topAnchor.constraint(
        equalTo: cardView.topAnchor, constant: TiebaDesignSystem.Space.xs),

      lineView.leadingAnchor.constraint(equalTo: glyphLabel.leadingAnchor),
      lineView.topAnchor.constraint(
        equalTo: glyphLabel.bottomAnchor, constant: TiebaDesignSystem.Space.xs),
      glyphLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -4),
      lineView.trailingAnchor.constraint(equalTo: glyphLabel.trailingAnchor),

      accentView.trailingAnchor.constraint(
        equalTo: cardView.trailingAnchor, constant: -TiebaDesignSystem.Space.xs),
      accentView.bottomAnchor.constraint(
        equalTo: cardView.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
      accentView.widthAnchor.constraint(equalTo: cardView.widthAnchor, multiplier: 0.42),
      accentView.heightAnchor.constraint(equalToConstant: 8),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func apply(_ style: TiebaThemeMiniStyle) {
    currentStyle = style
    let backgroundHex = TiebaThemePalette.background(
      themeName: style.themeName, isDark: style.isDark) ?? (style.isDark ? "#000000" : "#FFFFFF")
    let background = TiebaFormColor.hex(backgroundHex) ?? (style.isDark ? .black : .white)
    let accentHex = TiebaThemePalette.accent(
      themeName: style.themeName,
      customPrimary: style.customPrimary,
      isDark: style.isDark
    )
    let accent = TiebaFormColor.hex(accentHex) ?? TiebaSettingsStyle.brand
    backgroundColor = background
    cardView.backgroundColor = style.isDark
      ? Self.blend(background, toward: .white, amount: 0.12)
      : .white
    glyphLabel.textColor = style.isDark
      ? UIColor(red: 0.95, green: 0.95, blue: 0.96, alpha: 1)
      : UIColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1)
    lineView.textColor = style.isDark ? UIColor(white: 0.8, alpha: 1) : .darkGray
    accentView.backgroundColor = accent
    layer.borderColor = TiebaSettingsStyle.cardBorder
      .resolvedColor(with: traitCollection).cgColor
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    if let style = currentStyle {
      apply(style)
    }
  }

  private static func blend(_ base: UIColor, toward overlay: UIColor, amount: CGFloat) -> UIColor {
    var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
    var or: CGFloat = 0, og: CGFloat = 0, ob: CGFloat = 0, oa: CGFloat = 0
    guard base.getRed(&br, green: &bg, blue: &bb, alpha: &ba),
      overlay.getRed(&or, green: &og, blue: &ob, alpha: &oa)
    else { return base }
    let t = min(max(amount, 0), 1)
    return UIColor(
      red: br + (or - br) * t,
      green: bg + (og - bg) * t,
      blue: bb + (ob - bb) * t,
      alpha: ba
    )
  }
}

final class TiebaSplitMiniPreviewView: UIView {
  private let left = TiebaMiniPagePreviewView()
  private let right = TiebaMiniPagePreviewView()
  private let stack = UIStackView()

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    stack.axis = .horizontal
    stack.spacing = 2
    stack.distribution = .fillEqually
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(left)
    stack.addArrangedSubview(right)
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    isAccessibilityElement = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func apply(light: TiebaThemeMiniStyle, dark: TiebaThemeMiniStyle) {
    left.apply(light)
    right.apply(dark)
  }
}

// MARK: - 主题模式卡（浅色 / 深色 / 跟随系统）

final class TiebaThemeModeCard: UIControl, TiebaSettingsThemed {
  enum Mode {
    case light
    case dark
    case system
  }

  let mode: Mode
  private let titleLabel = UILabel()
  private let checkmarkView = UIImageView()
  private let previewContainer = UIView()
  private let singlePreview = TiebaMiniPagePreviewView()
  private let splitPreview = TiebaSplitMiniPreviewView()
  private let bottomRow = UIStackView()
  private let rootStack = UIStackView()
  private var chosen = false

  var onTap: (() -> Void)?

  init(mode: Mode, title: String) {
    self.mode = mode
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    layer.cornerRadius = TiebaDesignSystem.Radius.media
    layer.cornerCurve = .continuous
    layer.borderWidth = TiebaDesignSystem.Surface.hairline
    clipsToBounds = true

    titleLabel.text = title
    titleLabel.font = TiebaSettingsStyle.font(15, .medium)
    titleLabel.numberOfLines = 0
    titleLabel.textAlignment = .center
    titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

    checkmarkView.image = UIImage(
      systemName: "checkmark",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
    )
    checkmarkView.contentMode = .center
    checkmarkView.setContentHuggingPriority(.required, for: .horizontal)
    checkmarkView.setContentCompressionResistancePriority(.required, for: .horizontal)
    checkmarkView.isAccessibilityElement = false
    checkmarkView.isHidden = true

    previewContainer.translatesAutoresizingMaskIntoConstraints = false
    previewContainer.clipsToBounds = true
    previewContainer.addSubview(singlePreview)
    previewContainer.addSubview(splitPreview)
    NSLayoutConstraint.activate([
      previewContainer.heightAnchor.constraint(equalToConstant: 58),
      singlePreview.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor),
      singlePreview.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor),
      singlePreview.topAnchor.constraint(equalTo: previewContainer.topAnchor),
      singlePreview.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor),
      splitPreview.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor),
      splitPreview.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor),
      splitPreview.topAnchor.constraint(equalTo: previewContainer.topAnchor),
      splitPreview.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor),
    ])
    switch mode {
    case .system:
      singlePreview.isHidden = true
    case .light, .dark:
      splitPreview.isHidden = true
    }

    bottomRow.axis = .horizontal
    bottomRow.spacing = TiebaDesignSystem.Space.xs
    bottomRow.alignment = .center
    bottomRow.distribution = .fill
    let spacer = UIView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    bottomRow.addArrangedSubview(titleLabel)
    bottomRow.addArrangedSubview(spacer)
    bottomRow.addArrangedSubview(checkmarkView)

    rootStack.axis = .vertical
    rootStack.spacing = TiebaDesignSystem.Space.s
    rootStack.alignment = .fill
    rootStack.addArrangedSubview(previewContainer)
    rootStack.addArrangedSubview(bottomRow)
    rootStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(rootStack)
    NSLayoutConstraint.activate([
      rootStack.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.s),
      rootStack.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.s),
      rootStack.topAnchor.constraint(
        equalTo: topAnchor, constant: TiebaDesignSystem.Space.s),
      rootStack.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])

    titleLabel.isAccessibilityElement = false
    isAccessibilityElement = true
    accessibilityLabel = title
    switch mode {
    case .light:
      accessibilityHint = "固定使用浅色外观"
    case .dark:
      accessibilityHint = "固定使用深色外观"
    case .system:
      accessibilityHint = "随系统外观自动切换"
    }
    accessibilityTraits = .button

    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    applySettingsAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configurePreview(light: TiebaThemeMiniStyle, dark: TiebaThemeMiniStyle) {
    switch mode {
    case .light:
      singlePreview.apply(light)
    case .dark:
      singlePreview.apply(dark)
    case .system:
      splitPreview.apply(light: light, dark: dark)
    }
  }

  func setSelected(_ selected: Bool, animated: Bool) {
    guard chosen != selected else { return }
    chosen = selected
    if selected {
      checkmarkView.isHidden = false
      checkmarkView.alpha = 0
    }
    updateSelectionAppearance()
    updateAccessibility()
    if animated && !TiebaReduceMotion.isEnabled {
      TiebaSettingsMotion.animate({
        self.checkmarkView.alpha = selected ? 1 : 0
        self.applySettingsAppearance()
      }, completion: { _ in
        if !self.chosen { self.checkmarkView.isHidden = true }
      })
    } else {
      checkmarkView.alpha = selected ? 1 : 0
      checkmarkView.isHidden = !selected
    }
  }

  private func updateSelectionAppearance() {
    layer.borderWidth = chosen ? 1 : TiebaDesignSystem.Surface.hairline
    layer.borderColor = (chosen ? TiebaSettingsStyle.brand : TiebaSettingsStyle.cardBorder)
      .resolvedColor(with: traitCollection).cgColor
    checkmarkView.tintColor = TiebaSettingsStyle.selectedForeground
  }

  private func updateAccessibility() {
    accessibilityValue = chosen ? "已选中" : nil
    accessibilityTraits = chosen ? [.button, .selected] : .button
  }

  @objc private func handleTap() {
    onTap?()
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01, self.point(inside: point, with: event)
    else { return nil }
    return self
  }

  override var isHighlighted: Bool {
    didSet {
      backgroundColor = isHighlighted ? TiebaSettingsStyle.pressedFill : TiebaSettingsStyle.cardBackground
    }
  }

  func applySettingsAppearance() {
    backgroundColor = isHighlighted ? TiebaSettingsStyle.pressedFill : TiebaSettingsStyle.cardBackground
    titleLabel.textColor = TiebaSettingsStyle.label
    updateSelectionAppearance()
  }
}

// MARK: - 主题色板卡（浅色 / 深色色板网格）

final class TiebaThemePaletteCard: UIControl, TiebaSettingsThemed {
  private let preview = TiebaMiniPagePreviewView()
  private let titleLabel = UILabel()
  private let checkmarkView = UIImageView()
  private let bottomRow = UIStackView()
  private let rootStack = UIStackView()
  private let styleScope: String
  private var chosen = false

  var onTap: (() -> Void)?

  init(title: String, isDarkPalette: Bool) {
    self.styleScope = isDarkPalette ? "深色主题" : "浅色主题"
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    layer.cornerRadius = TiebaDesignSystem.Radius.media
    layer.cornerCurve = .continuous
    layer.borderWidth = TiebaDesignSystem.Surface.hairline
    clipsToBounds = true

    titleLabel.text = title
    titleLabel.font = TiebaSettingsStyle.font(14, .medium)
    titleLabel.numberOfLines = 0
    titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

    checkmarkView.image = UIImage(
      systemName: "checkmark",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
    )
    checkmarkView.contentMode = .center
    checkmarkView.setContentHuggingPriority(.required, for: .horizontal)
    checkmarkView.setContentCompressionResistancePriority(.required, for: .horizontal)
    checkmarkView.isAccessibilityElement = false
    checkmarkView.isHidden = true

    bottomRow.axis = .horizontal
    bottomRow.spacing = TiebaDesignSystem.Space.xs
    bottomRow.alignment = .center
    let spacer = UIView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    bottomRow.addArrangedSubview(titleLabel)
    bottomRow.addArrangedSubview(spacer)
    bottomRow.addArrangedSubview(checkmarkView)

    rootStack.axis = .vertical
    rootStack.spacing = TiebaDesignSystem.Space.s
    rootStack.alignment = .fill
    rootStack.addArrangedSubview(preview)
    rootStack.addArrangedSubview(bottomRow)
    rootStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(rootStack)
    NSLayoutConstraint.activate([
      rootStack.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.s),
      rootStack.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.s),
      rootStack.topAnchor.constraint(
        equalTo: topAnchor, constant: TiebaDesignSystem.Space.s),
      rootStack.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      preview.heightAnchor.constraint(equalToConstant: 58),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])

    titleLabel.isAccessibilityElement = false
    isAccessibilityElement = true
    accessibilityLabel = "\(title)，\(styleScope)"
    accessibilityTraits = .button

    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    applySettingsAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func apply(_ style: TiebaThemeMiniStyle) {
    preview.apply(style)
  }

  func setSelected(_ selected: Bool, animated: Bool) {
    guard chosen != selected else { return }
    chosen = selected
    if selected {
      checkmarkView.isHidden = false
      checkmarkView.alpha = 0
    }
    updateSelectionAppearance()
    accessibilityValue = chosen ? "已选中" : nil
    accessibilityTraits = chosen ? [.button, .selected] : .button
    if animated && !TiebaReduceMotion.isEnabled {
      TiebaSettingsMotion.animate({
        self.checkmarkView.alpha = selected ? 1 : 0
        self.updateSelectionAppearance()
      }, completion: { _ in
        if !self.chosen { self.checkmarkView.isHidden = true }
      })
    } else {
      checkmarkView.alpha = selected ? 1 : 0
      checkmarkView.isHidden = !selected
    }
  }

  private func updateSelectionAppearance() {
    layer.borderWidth = chosen ? 1 : TiebaDesignSystem.Surface.hairline
    layer.borderColor = (chosen ? TiebaSettingsStyle.brand : TiebaSettingsStyle.cardBorder)
      .resolvedColor(with: traitCollection).cgColor
    checkmarkView.tintColor = TiebaSettingsStyle.selectedForeground
  }

  @objc private func handleTap() {
    onTap?()
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01, self.point(inside: point, with: event)
    else { return nil }
    return self
  }

  override var isHighlighted: Bool {
    didSet {
      backgroundColor = isHighlighted ? TiebaSettingsStyle.pressedFill : TiebaSettingsStyle.cardBackground
    }
  }

  func applySettingsAppearance() {
    backgroundColor = isHighlighted ? TiebaSettingsStyle.pressedFill : TiebaSettingsStyle.cardBackground
    titleLabel.textColor = TiebaSettingsStyle.label
    updateSelectionAppearance()
  }
}

final class TiebaThemePaletteGridView: UIView, TiebaSettingsThemed {
  private let rootStack = UIStackView()
  private var cards: [String: TiebaThemePaletteCard] = [:]
  private let isDarkPalette: Bool

  var onSelect: ((String) -> Void)?

  init(
    items: [(value: String, label: String)],
    selected: String,
    isDarkPalette: Bool,
    customPrimary: String?,
    columns: Int = 2
  ) {
    self.isDarkPalette = isDarkPalette
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false

    rootStack.axis = .vertical
    rootStack.spacing = TiebaDesignSystem.Space.s
    rootStack.alignment = .fill
    rootStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(rootStack)
    NSLayoutConstraint.activate([
      rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
      rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
      rootStack.topAnchor.constraint(equalTo: topAnchor),
      rootStack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    let count = max(columns, 1)
    var index = 0
    while index < items.count {
      let rowStack = UIStackView()
      rowStack.axis = .horizontal
      rowStack.spacing = TiebaDesignSystem.Space.s
      rowStack.alignment = .fill
      rowStack.distribution = .fillEqually
      var added = 0
      while added < count {
        if index < items.count {
          let item = items[index]
          let card = TiebaThemePaletteCard(title: item.label, isDarkPalette: isDarkPalette)
          card.onTap = { [weak self] in self?.onSelect?(item.value) }
          let style = TiebaThemeMiniStyle(
            isDark: isDarkPalette, themeName: item.value, customPrimary: customPrimary)
          card.apply(style)
          card.applySettingsAppearance()
          card.setSelected(item.value == selected, animated: false)
          cards[item.value] = card
          rowStack.addArrangedSubview(card)
          index += 1
        } else {
          let spacer = UIView()
          rowStack.addArrangedSubview(spacer)
        }
        added += 1
      }
      rootStack.addArrangedSubview(rowStack)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func setSelected(_ value: String, animated: Bool) {
    for (key, card) in cards {
      card.setSelected(key == value, animated: animated)
    }
  }

  func updateCustomPrimary(_ customPrimary: String?) {
    for (key, card) in cards {
      let style = TiebaThemeMiniStyle(
        isDark: isDarkPalette, themeName: key, customPrimary: customPrimary)
      card.apply(style)
    }
  }

  func applySettingsAppearance() {
    for card in cards.values { card.applySettingsAppearance() }
  }
}

// MARK: - 图片布局缩略（横排 / 网格；10 圆角预览块）

enum TiebaImageLayoutKind {
  case strip
  case grid
}

final class TiebaImageLayoutThumbnailView: UIView, TiebaSettingsThemed {
  private static let samples: [(String, UIColor)] = [
    ("sun.max.fill", .systemOrange), ("mountain.2.fill", .systemIndigo),
    ("water.waves", .systemBlue), ("leaf.fill", .systemGreen),
    ("cloud.fill", .systemCyan), ("moon.stars.fill", .systemPurple),
  ]

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    layer.cornerRadius = TiebaDesignSystem.Radius.media
    layer.cornerCurve = .continuous
    layer.borderWidth = TiebaDesignSystem.Surface.hairline
    layer.borderColor = TiebaSettingsStyle.cardBorder.resolvedColor(with: .current).cgColor
    clipsToBounds = true
    isAccessibilityElement = false
    applySettingsAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func apply(kind: TiebaImageLayoutKind) {
    subviews.forEach { $0.removeFromSuperview() }
    switch kind {
    case .strip:
      let stack = UIStackView()
      stack.axis = .horizontal
      stack.spacing = 4
      stack.distribution = .fillEqually
      stack.translatesAutoresizingMaskIntoConstraints = false
      for sample in Self.samples {
        stack.addArrangedSubview(Self.makeCell(sample))
      }
      addSubview(stack)
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(
          equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.s),
        // 与列表横排一样，露出下一张图片的一部分。
        stack.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 1.65),
        stack.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.s),
        stack.bottomAnchor.constraint(
          equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      ])
    case .grid:
      let row1 = UIStackView()
      let row2 = UIStackView()
      for row in [row1, row2] {
        row.axis = .horizontal
        row.spacing = 4
        row.distribution = .fillEqually
      }
      for (index, sample) in Self.samples.enumerated() {
        (index < 3 ? row1 : row2).addArrangedSubview(Self.makeCell(sample))
      }
      let stack = UIStackView(arrangedSubviews: [row1, row2])
      stack.axis = .vertical
      stack.spacing = 4
      stack.distribution = .fillEqually
      stack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(stack)
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(
          equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.s),
        stack.trailingAnchor.constraint(
          equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.s),
        stack.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.s),
        stack.bottomAnchor.constraint(
          equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      ])
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    layer.borderColor = TiebaSettingsStyle.cardBorder
      .resolvedColor(with: traitCollection).cgColor
  }

  func applySettingsAppearance() {
    backgroundColor = TiebaSettingsStyle.insetBackground
    layer.borderColor = TiebaSettingsStyle.cardBorder
      .resolvedColor(with: traitCollection).cgColor
  }

  private static func makeCell(_ sample: (String, UIColor)) -> UIView {
    let view = UIImageView(image: UIImage(systemName: sample.0))
    view.contentMode = .center
    view.preferredSymbolConfiguration = .init(pointSize: 14, weight: .medium)
    view.tintColor = sample.1
    view.clipsToBounds = true
    view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    view.translatesAutoresizingMaskIntoConstraints = false
    view.backgroundColor = sample.1.withAlphaComponent(0.18)
    view.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    view.layer.cornerCurve = .continuous
    return view
  }
}

// MARK: - 图片布局卡片（横排 / 网格；10 圆角缩略预览 + 选中态）

final class TiebaImageLayoutOptionCard: UIControl, TiebaSettingsThemed {
  let isGrid: Bool
  private let preview = TiebaImageLayoutThumbnailView()
  private let titleLabel = UILabel()
  private let detailLabel = UILabel()
  private let checkmarkView = UIImageView()
  private let titleRow = UIStackView()
  private let stack = UIStackView()
  private var chosen = false

  var onTap: (() -> Void)?

  init(isGrid: Bool, title: String, detail: String) {
    self.isGrid = isGrid
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    layer.cornerRadius = TiebaDesignSystem.Radius.media
    layer.cornerCurve = .continuous
    layer.borderWidth = TiebaDesignSystem.Surface.hairline
    clipsToBounds = true

    preview.translatesAutoresizingMaskIntoConstraints = false
    preview.apply(kind: isGrid ? .grid : .strip)
    preview.heightAnchor.constraint(equalToConstant: 84).isActive = true

    titleLabel.text = title
    titleLabel.font = TiebaSettingsStyle.font(14, .medium)
    titleLabel.numberOfLines = 0
    titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

    checkmarkView.image = UIImage(
      systemName: "checkmark",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
    )
    checkmarkView.contentMode = .center
    checkmarkView.setContentHuggingPriority(.required, for: .horizontal)
    checkmarkView.setContentCompressionResistancePriority(.required, for: .horizontal)
    checkmarkView.isAccessibilityElement = false
    checkmarkView.isHidden = true

    detailLabel.text = detail
    detailLabel.font = TiebaSettingsStyle.captionFont()
    detailLabel.numberOfLines = 0
    detailLabel.textColor = TiebaSettingsStyle.metadata

    titleRow.axis = .horizontal
    titleRow.spacing = TiebaDesignSystem.Space.xs
    titleRow.alignment = .center
    let spacer = UIView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    titleRow.addArrangedSubview(titleLabel)
    titleRow.addArrangedSubview(spacer)
    titleRow.addArrangedSubview(checkmarkView)

    stack.axis = .vertical
    stack.spacing = TiebaDesignSystem.Space.xs
    stack.alignment = .fill
    stack.addArrangedSubview(preview)
    stack.addArrangedSubview(titleRow)
    stack.addArrangedSubview(detailLabel)
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.s),
      stack.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.s),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.m),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.m),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])

    titleLabel.isAccessibilityElement = false
    detailLabel.isAccessibilityElement = false
    isAccessibilityElement = true
    accessibilityLabel = "\(title)：\(detail)"
    accessibilityTraits = .button

    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    applySettingsAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func setSelected(_ selected: Bool, animated: Bool) {
    guard chosen != selected else { return }
    chosen = selected
    if selected {
      checkmarkView.isHidden = false
      checkmarkView.alpha = 0
    }
    updateSelectionAppearance()
    accessibilityValue = chosen ? "已选中" : nil
    accessibilityTraits = chosen ? [.button, .selected] : .button
    if animated && !TiebaReduceMotion.isEnabled {
      TiebaSettingsMotion.animate({
        self.checkmarkView.alpha = selected ? 1 : 0
        self.updateSelectionAppearance()
      }, completion: { _ in
        if !self.chosen { self.checkmarkView.isHidden = true }
      })
    } else {
      checkmarkView.alpha = selected ? 1 : 0
      checkmarkView.isHidden = !selected
    }
  }

  private func updateSelectionAppearance() {
    backgroundColor = chosen
      ? TiebaSettingsStyle.selectedBackground
      : (isHighlighted ? TiebaSettingsStyle.pressedFill : TiebaSettingsStyle.cardBackground)
    layer.borderWidth = chosen ? 1 : TiebaDesignSystem.Surface.hairline
    layer.borderColor = (chosen ? TiebaSettingsStyle.brand : TiebaSettingsStyle.cardBorder)
      .resolvedColor(with: traitCollection).cgColor
    checkmarkView.tintColor = TiebaSettingsStyle.selectedForeground
  }

  @objc private func handleTap() {
    onTap?()
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01, self.point(inside: point, with: event)
    else { return nil }
    return self
  }

  override var isHighlighted: Bool {
    didSet {
      guard !chosen else { return }
      backgroundColor = isHighlighted
        ? TiebaSettingsStyle.pressedFill
        : TiebaSettingsStyle.cardBackground
    }
  }

  func applySettingsAppearance() {
    titleLabel.textColor = TiebaSettingsStyle.label
    detailLabel.textColor = TiebaSettingsStyle.metadata
    preview.applySettingsAppearance()
    updateSelectionAppearance()
  }
}

final class TiebaImageLayoutSelectorView: UIView, TiebaSettingsThemed {
  private let stripCard = TiebaImageLayoutOptionCard(
    isGrid: false,
    title: "横排",
    detail: "单行横向排列，可左右滑动查看全部图片"
  )
  private let gridCard = TiebaImageLayoutOptionCard(
    isGrid: true,
    title: "网格",
    detail: "两张并排、三到四张四宫格、五张以上六宫格；超过 6 张时第 6 格显示 +N"
  )
  private let cardsStack = UIStackView()
  private var lastAccessibilityLayout: Bool?

  var onSelect: ((Bool) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    stripCard.onTap = { [weak self] in self?.onSelect?(false) }
    gridCard.onTap = { [weak self] in self?.onSelect?(true) }
    cardsStack.axis = .horizontal
    cardsStack.spacing = TiebaDesignSystem.Space.s
    cardsStack.alignment = .fill
    cardsStack.distribution = .fillEqually
    cardsStack.translatesAutoresizingMaskIntoConstraints = false
    cardsStack.addArrangedSubview(stripCard)
    cardsStack.addArrangedSubview(gridCard)
    addSubview(cardsStack)
    NSLayoutConstraint.activate([
      cardsStack.leadingAnchor.constraint(equalTo: leadingAnchor),
      cardsStack.trailingAnchor.constraint(equalTo: trailingAnchor),
      cardsStack.topAnchor.constraint(equalTo: topAnchor),
      cardsStack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    updateResponsiveLayout()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func setSelected(grid: Bool, animated: Bool) {
    stripCard.setSelected(!grid, animated: animated)
    gridCard.setSelected(grid, animated: animated)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    updateResponsiveLayout()
  }

  private func updateResponsiveLayout() {
    let isAX = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    guard lastAccessibilityLayout != isAX else { return }
    lastAccessibilityLayout = isAX
    cardsStack.axis = isAX ? .vertical : .horizontal
    cardsStack.distribution = isAX ? .fill : .fillEqually
  }

  func applySettingsAppearance() {
    stripCard.applySettingsAppearance()
    gridCard.applySettingsAppearance()
  }
}

// MARK: - 关于页 Hero（单一 App 图标 + 应用名；无装饰背景）

final class TiebaSettingsHeroView: UIView, TiebaSettingsThemed {
  private let iconView = UIImageView()
  private let titleLabel = UILabel()
  private let stack = UIStackView()
  private static var aboutIcon: UIImage?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false

    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.contentMode = .scaleAspectFill
    iconView.clipsToBounds = true
    iconView.layer.cornerRadius = TiebaDesignSystem.Radius.card
    iconView.layer.cornerCurve = .continuous
    iconView.isAccessibilityElement = false
    if let image = Self.loadAboutIcon() {
      iconView.image = image
    } else {
      iconView.isHidden = true
    }

    titleLabel.text = "贴吧Lite"
    titleLabel.font = TiebaSettingsStyle.heroTitleFont()
    titleLabel.textAlignment = .center
    titleLabel.numberOfLines = 0
    titleLabel.textColor = TiebaSettingsStyle.label
    titleLabel.isAccessibilityElement = true
    titleLabel.accessibilityTraits = .header

    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = TiebaDesignSystem.Space.ms
    stack.addArrangedSubview(iconView)
    stack.addArrangedSubview(titleLabel)
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)

    NSLayoutConstraint.activate([
      iconView.widthAnchor.constraint(equalToConstant: 76),
      iconView.heightAnchor.constraint(equalToConstant: 76),
      stack.centerXAnchor.constraint(equalTo: centerXAnchor),
      stack.leadingAnchor.constraint(
        greaterThanOrEqualTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      stack.trailingAnchor.constraint(
        lessThanOrEqualTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.l),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.l),
    ])
    isAccessibilityElement = false
    applySettingsAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private static func loadAboutIcon() -> UIImage? {
    if let cached = aboutIcon { return cached }
    let path = Bundle.main.bundlePath + "/AboutIcon.png"
    guard let image = UIImage(contentsOfFile: path) else { return nil }
    aboutIcon = image
    return image
  }

  func applySettingsAppearance() {
    titleLabel.textColor = TiebaSettingsStyle.label
  }
}
