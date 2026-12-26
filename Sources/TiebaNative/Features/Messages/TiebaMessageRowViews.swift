// 消息列表专用行：回复/提到通知行、收到的赞行，以及共用的连续列表卡面、
// 48pt 圆头像（Nuke + 首字兜底）与 44pt 可点昵称控件。
// 几何 / 配色 / 字体全部走 TiebaMessageStyle；行间发丝线由 cell 统一处理，
// 首行上圆角、末行下圆角、中间直角，拼成一整块连续主表面。
import UIKit
import Nuke
import NukeExtensions

// MARK: - 卡面基类

@MainActor
class TiebaMessageCardCell: UITableViewCell {
  let cardView = UIView()
  let hairlineView = UIView()
  let highlightOverlay = UIView()

  private var cardLeadingConstraint: NSLayoutConstraint?
  private var cardTrailingConstraint: NSLayoutConstraint?
  private(set) var columnInset: CGFloat = TiebaDesignSystem.Space.m

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    selectionStyle = .default
    selectedBackgroundView = UIView()
    selectedBackgroundView?.backgroundColor = .clear
    setUpCard()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func setUpCard() {
    cardView.translatesAutoresizingMaskIntoConstraints = false
    cardView.clipsToBounds = true
    cardView.layer.cornerCurve = .continuous
    cardView.backgroundColor = TiebaMessageStyle.cardSurface
    contentView.addSubview(cardView)

    let leading = cardView.leadingAnchor.constraint(
      equalTo: contentView.leadingAnchor, constant: columnInset)
    let trailing = cardView.trailingAnchor.constraint(
      equalTo: contentView.trailingAnchor, constant: -columnInset)
    cardLeadingConstraint = leading
    cardTrailingConstraint = trailing
    NSLayoutConstraint.activate([
      leading,
      trailing,
      cardView.topAnchor.constraint(equalTo: contentView.topAnchor),
      cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
    ])

    highlightOverlay.translatesAutoresizingMaskIntoConstraints = false
    highlightOverlay.backgroundColor = TiebaMessageStyle.hairline
    highlightOverlay.alpha = 0
    highlightOverlay.isUserInteractionEnabled = false
    cardView.addSubview(highlightOverlay)
    NSLayoutConstraint.activate([
      highlightOverlay.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
      highlightOverlay.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
      highlightOverlay.topAnchor.constraint(equalTo: cardView.topAnchor),
      highlightOverlay.bottomAnchor.constraint(equalTo: cardView.bottomAnchor),
    ])

    hairlineView.translatesAutoresizingMaskIntoConstraints = false
    hairlineView.backgroundColor = TiebaMessageStyle.hairline
    hairlineView.isUserInteractionEnabled = false
    cardView.addSubview(hairlineView)
    NSLayoutConstraint.activate([
      hairlineView.leadingAnchor.constraint(
        equalTo: cardView.leadingAnchor, constant: TiebaMessageStyle.cardPaddingH),
      hairlineView.trailingAnchor.constraint(
        equalTo: cardView.trailingAnchor, constant: -TiebaMessageStyle.cardPaddingH),
      hairlineView.bottomAnchor.constraint(equalTo: cardView.bottomAnchor),
      hairlineView.heightAnchor.constraint(equalToConstant: TiebaMessageStyle.hairlineHeight),
    ])
  }

  func applyColumnInset(_ inset: CGFloat) {
    guard abs(inset - columnInset) > 0.01 else { return }
    columnInset = inset
    cardLeadingConstraint?.constant = inset
    cardTrailingConstraint?.constant = -inset
    setNeedsLayout()
  }

  func applyCardChrome(isFirst: Bool, isLast: Bool) {
    let mask: CACornerMask
    switch (isFirst, isLast) {
    case (true, true):
      mask = [
        .layerMinXMinYCorner, .layerMaxXMinYCorner,
        .layerMinXMaxYCorner, .layerMaxXMaxYCorner,
      ]
    case (true, false):
      mask = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
    case (false, true):
      mask = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    case (false, false):
      mask = []
    }
    if mask.isEmpty {
      cardView.layer.cornerRadius = 0
      cardView.layer.maskedCorners = []
    } else {
      cardView.layer.cornerRadius = TiebaMessageStyle.cardRadius
      cardView.layer.maskedCorners = mask
    }
    hairlineView.isHidden = isLast
  }

  func applyCardTheme() {
    cardView.backgroundColor = TiebaMessageStyle.cardSurface
    hairlineView.backgroundColor = TiebaMessageStyle.hairline
    highlightOverlay.backgroundColor = TiebaMessageStyle.hairline
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    highlightOverlay.alpha = 0
  }

  override func setHighlighted(_ highlighted: Bool, animated: Bool) {
    super.setHighlighted(highlighted, animated: false)
    let target: CGFloat = highlighted ? 1 : 0
    if animated, !TiebaReduceMotion.isEnabled, window != nil {
      TiebaAnimation.animate(
        curve: .easeOut,
        duration: TiebaAnimationDuration.microFeedback,
        options: [.beginFromCurrentState, .allowUserInteraction]
      ) {
        self.highlightOverlay.alpha = target
      }
    } else {
      highlightOverlay.alpha = target
    }
  }
}

// MARK: - 头像

@MainActor
final class TiebaMessageAvatarView: UIControl {
  private let imageView = UIImageView()
  private let initialLabel = UILabel()
  private var currentURL: URL?

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = TiebaMessageStyle.avatarFallback
    clipsToBounds = true
    isAccessibilityElement = false

    imageView.contentMode = .scaleAspectFill
    imageView.clipsToBounds = true
    imageView.isUserInteractionEnabled = false
    imageView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(imageView)

    initialLabel.textAlignment = .center
    initialLabel.textColor = TiebaMessageStyle.avatarInitial
    initialLabel.isUserInteractionEnabled = false
    initialLabel.isAccessibilityElement = false
    initialLabel.translatesAutoresizingMaskIntoConstraints = false
    addSubview(initialLabel)

    NSLayoutConstraint.activate([
      imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
      imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
      imageView.topAnchor.constraint(equalTo: topAnchor),
      imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
      initialLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
      initialLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    layer.cornerRadius = min(bounds.width, bounds.height) / 2
  }

  func configure(url: URL?, initial: String) {
    cancelRequest(for: imageView)
    imageView.image = nil
    currentURL = url
    backgroundColor = TiebaMessageStyle.avatarFallback
    let trimmed = initial.trimmingCharacters(in: .whitespacesAndNewlines)
    initialLabel.text = trimmed.isEmpty ? "吧" : String(trimmed.prefix(1)).uppercased()
    initialLabel.textColor = TiebaMessageStyle.avatarInitial
    let side = bounds.width > 0 ? bounds.width : TiebaMessageStyle.avatarSide
    initialLabel.font = Self.initialFont(side: side)
    initialLabel.isHidden = false
    guard let url else { return }
    let scale = max(traitCollection.displayScale, 1)
    loadImage(
      with: TiebaNuke.secureURL(url),
      options: TiebaNuke.options(maxPixel: TiebaMessageStyle.avatarSide * scale, mode: .fill),
      into: imageView
    ) { [weak self] result in
      guard let self, case .success = result, self.currentURL == url else { return }
      self.initialLabel.isHidden = true
    }
  }

  func resetForReuse() {
    cancelRequest(for: imageView)
    imageView.image = nil
    currentURL = nil
    initialLabel.isHidden = false
  }

  private static func initialFont(side: CGFloat) -> UIFont {
    let base = max(round(side * 0.38) * max(TiebaTypography.uiScale(), 0.1), 1)
    let maximumPointSize = max(side * 0.62, base)
    return UIFontMetrics(forTextStyle: .body).scaledFont(
      for: UIFont.systemFont(ofSize: base, weight: .semibold),
      maximumPointSize: maximumPointSize
    )
  }
}

// MARK: - 可内联点击的昵称 + 动作

/// 一句「昵称 动作」行内文本：点击昵称字形进用户主页，点其余（动作/留白）进行帖子；
/// 高度至少 44pt 满足命中区；动态字体换行时不裁切。
@MainActor
final class TiebaMessageNameControl: UIControl {
  let label = UILabel()
  var onNameTap: (() -> Void)?
  var onOtherTap: (() -> Void)?
  private var nameRange = NSRange(location: 0, length: 0)

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isAccessibilityElement = false

    label.numberOfLines = 0
    label.lineBreakMode = .byWordWrapping
    label.isUserInteractionEnabled = false
    label.isAccessibilityElement = false
    label.setContentCompressionResistancePriority(.required, for: .vertical)
    label.translatesAutoresizingMaskIntoConstraints = false
    addSubview(label)

    // 高度 = max(44, 文本高 + 上下各 8)；用 999 等值 + required 下限让高度唯一确定，
    // 避免无 intrinsic 的容器在自动行高里产生歧义；大字号换行时随文本自然长高。
    let fittedHeight = heightAnchor.constraint(
      equalTo: label.heightAnchor, constant: TiebaDesignSystem.Space.s * 2)
    fittedHeight.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor),
      label.trailingAnchor.constraint(equalTo: trailingAnchor),
      label.centerYAnchor.constraint(equalTo: centerYAnchor),
      fittedHeight,
      heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var firstBaselineAnchor: NSLayoutYAxisAnchor { label.firstBaselineAnchor }

  func configure(attributed: NSAttributedString, nameRange: NSRange) {
    label.attributedText = attributed
    self.nameRange = nameRange
    setNeedsLayout()
  }

  override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
    defer { super.endTracking(touch, with: event) }
    guard isEnabled, let touch else { return }
    let point = touch.location(in: self)
    guard bounds.contains(point) else { return }
    if isPointOverName(touch.location(in: label)) {
      onNameTap?()
    } else {
      onOtherTap?()
    }
  }

  /// 用与 UILabel 同几何的 TextKit 容器求点击字符：落在昵称 range 内 = 昵称。
  /// 点在文本上下留白时把坐标夹进文本容器，借最近一行字判断，保住 44pt 命中。
  private func isPointOverName(_ point: CGPoint) -> Bool {
    guard let attributed = label.attributedText, nameRange.length > 0,
      label.bounds.width > 0, label.bounds.height > 0
    else { return false }
    let clamped = CGPoint(
      x: min(max(point.x, 0), max(label.bounds.width - 0.5, 0)),
      y: min(max(point.y, 0), max(label.bounds.height - 0.5, 0))
    )
    let storage = NSTextStorage(attributedString: attributed)
    let manager = NSLayoutManager()
    let container = NSTextContainer(size: label.bounds.size)
    container.lineFragmentPadding = 0
    container.maximumNumberOfLines = 0
    container.lineBreakMode = .byWordWrapping
    storage.addLayoutManager(manager)
    manager.addTextContainer(container)
    manager.ensureLayout(for: container)
    let index = manager.characterIndex(
      for: clamped, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
    return NSLocationInRange(index, nameRange)
  }
}

// MARK: - 回复 / 提到通知行

@MainActor
final class TiebaMessageNotificationCell: TiebaMessageCardCell {
  static let reuseIdentifier = "TiebaMessageNotificationCell"

  private let unreadTintView = UIView()
  private let avatarView = TiebaMessageAvatarView()
  private let unreadDot = UIView()
  private let headerRow = UIView()
  private let nameControl = TiebaMessageNameControl()
  private let timeLabel = UILabel()
  private let bodyLabel = UILabel()
  private let quoteContainer = UIView()
  private let quoteLabel = UILabel()
  private let textStack = UIStackView()

  var onUserTap: (() -> Void)?
  var onThreadTap: (() -> Void)?

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    isAccessibilityElement = true
    accessibilityTraits = .button
    setUpContent()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func setUpContent() {
    unreadTintView.translatesAutoresizingMaskIntoConstraints = false
    unreadTintView.isHidden = true
    unreadTintView.isUserInteractionEnabled = false
    cardView.insertSubview(unreadTintView, at: 0)
    NSLayoutConstraint.activate([
      unreadTintView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
      unreadTintView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
      unreadTintView.topAnchor.constraint(equalTo: cardView.topAnchor),
      unreadTintView.bottomAnchor.constraint(equalTo: cardView.bottomAnchor),
    ])

    avatarView.translatesAutoresizingMaskIntoConstraints = false
    avatarView.addTarget(self, action: #selector(avatarTapped), for: .touchUpInside)
    cardView.addSubview(avatarView)

    unreadDot.translatesAutoresizingMaskIntoConstraints = false
    unreadDot.isUserInteractionEnabled = false
    unreadDot.isHidden = true
    unreadDot.layer.cornerRadius = 3.5
    unreadDot.layer.cornerCurve = .circular
    cardView.addSubview(unreadDot)

    headerRow.translatesAutoresizingMaskIntoConstraints = false
    nameControl.translatesAutoresizingMaskIntoConstraints = false
    nameControl.onNameTap = { [weak self] in self?.onUserTap?() }
    nameControl.onOtherTap = { [weak self] in self?.onThreadTap?() }
    headerRow.addSubview(nameControl)

    timeLabel.translatesAutoresizingMaskIntoConstraints = false
    timeLabel.numberOfLines = 0
    timeLabel.lineBreakMode = .byCharWrapping
    timeLabel.textAlignment = .right
    timeLabel.setContentHuggingPriority(.required, for: .horizontal)
    timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    headerRow.addSubview(timeLabel)

    NSLayoutConstraint.activate([
      nameControl.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
      nameControl.topAnchor.constraint(equalTo: headerRow.topAnchor),
      nameControl.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),
      nameControl.trailingAnchor.constraint(
        equalTo: timeLabel.leadingAnchor, constant: -TiebaDesignSystem.Space.s),
      timeLabel.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
      timeLabel.firstBaselineAnchor.constraint(equalTo: nameControl.firstBaselineAnchor),
      timeLabel.topAnchor.constraint(greaterThanOrEqualTo: headerRow.topAnchor),
      timeLabel.bottomAnchor.constraint(lessThanOrEqualTo: headerRow.bottomAnchor),
    ])

    bodyLabel.numberOfLines = 2
    bodyLabel.lineBreakMode = .byTruncatingTail
    bodyLabel.setContentCompressionResistancePriority(.required, for: .vertical)

    quoteContainer.translatesAutoresizingMaskIntoConstraints = false
    quoteContainer.layer.cornerRadius = TiebaMessageStyle.quoteRadius
    quoteContainer.layer.cornerCurve = .continuous
    quoteContainer.clipsToBounds = true
    quoteLabel.translatesAutoresizingMaskIntoConstraints = false
    quoteLabel.numberOfLines = 2
    quoteLabel.lineBreakMode = .byTruncatingTail
    quoteLabel.setContentCompressionResistancePriority(.required, for: .vertical)
    quoteContainer.addSubview(quoteLabel)
    NSLayoutConstraint.activate([
      quoteLabel.leadingAnchor.constraint(
        equalTo: quoteContainer.leadingAnchor, constant: TiebaMessageStyle.quotePaddingH),
      quoteLabel.trailingAnchor.constraint(
        equalTo: quoteContainer.trailingAnchor, constant: -TiebaMessageStyle.quotePaddingH),
      quoteLabel.topAnchor.constraint(
        equalTo: quoteContainer.topAnchor, constant: TiebaMessageStyle.quotePaddingV),
      quoteLabel.bottomAnchor.constraint(
        equalTo: quoteContainer.bottomAnchor, constant: -TiebaMessageStyle.quotePaddingV),
    ])

    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaMessageStyle.blockGap
    textStack.translatesAutoresizingMaskIntoConstraints = false
    textStack.addArrangedSubview(headerRow)
    textStack.addArrangedSubview(bodyLabel)
    textStack.addArrangedSubview(quoteContainer)
    cardView.addSubview(textStack)

    NSLayoutConstraint.activate([
      avatarView.leadingAnchor.constraint(
        equalTo: cardView.leadingAnchor, constant: TiebaMessageStyle.cardPaddingH),
      avatarView.topAnchor.constraint(
        equalTo: cardView.topAnchor, constant: TiebaMessageStyle.cardPaddingV),
      avatarView.widthAnchor.constraint(equalToConstant: TiebaMessageStyle.avatarSide),
      avatarView.heightAnchor.constraint(equalToConstant: TiebaMessageStyle.avatarSide),

      textStack.leadingAnchor.constraint(
        equalTo: avatarView.trailingAnchor, constant: TiebaMessageStyle.avatarGap),
      textStack.trailingAnchor.constraint(
        equalTo: cardView.trailingAnchor, constant: -TiebaMessageStyle.cardPaddingH),
      textStack.topAnchor.constraint(
        equalTo: cardView.topAnchor, constant: TiebaMessageStyle.cardPaddingV),
      textStack.bottomAnchor.constraint(
        equalTo: cardView.bottomAnchor, constant: -TiebaMessageStyle.cardPaddingV),
      cardView.bottomAnchor.constraint(
        greaterThanOrEqualTo: avatarView.bottomAnchor, constant: TiebaMessageStyle.cardPaddingV),

      unreadDot.widthAnchor.constraint(equalToConstant: 7),
      unreadDot.heightAnchor.constraint(equalToConstant: 7),
      unreadDot.centerXAnchor.constraint(equalTo: avatarView.trailingAnchor, constant: -2),
      unreadDot.centerYAnchor.constraint(equalTo: avatarView.topAnchor, constant: 2),
    ])
  }

  func configure(
    item: TiebaMessageItem,
    category: TiebaMessageTab,
    isFirst: Bool,
    isLast: Bool,
    columnInset: CGFloat
  ) {
    applyColumnInset(columnInset)
    applyCardChrome(isFirst: isFirst, isLast: isLast)
    applyCardTheme()

    let unread = !item.isRead
    let displayName = item.fromUserName.isEmpty ? "贴吧用户" : item.fromUserName
    let action = category == .at ? "提到了你" : "回复了你"
    let nameFont = TiebaMessageStyle.nameFont(unread: unread)
    let actionFont = TiebaMessageStyle.actionFont
    let nameColor = unread
      ? TiebaMessageStyle.textPrimary
      : TiebaMessageStyle.textReadPrimary
    let actionColor = unread
      ? TiebaMessageStyle.textEmphasized
      : TiebaMessageStyle.textSecondary

    let attributed = NSMutableAttributedString()
    attributed.append(
      NSAttributedString(
        string: displayName,
        attributes: [.font: nameFont, .foregroundColor: nameColor]
      )
    )
    let nameRange = NSRange(location: 0, length: attributed.length)
    attributed.append(NSAttributedString(string: " ", attributes: [.font: actionFont]))
    attributed.append(
      NSAttributedString(
        string: action,
        attributes: [.font: actionFont, .foregroundColor: actionColor]
      )
    )
    nameControl.configure(attributed: attributed, nameRange: nameRange)

    let time = TiebaTimeText.label(ms: item.createTime)
    timeLabel.text = time
    timeLabel.font = TiebaMessageStyle.timeFont
    timeLabel.textColor = TiebaMessageStyle.textTertiary
    timeLabel.isHidden = time.isEmpty

    let displayContent = item.content.isEmpty ? "…" : item.content
    bodyLabel.text = displayContent
    bodyLabel.font = TiebaMessageStyle.bodyFont
    bodyLabel.textColor = unread
      ? TiebaMessageStyle.textEmphasized
      : TiebaMessageStyle.textSecondary

    if item.threadTitle.isEmpty {
      quoteContainer.isHidden = true
      quoteLabel.text = nil
    } else {
      quoteContainer.isHidden = false
      quoteContainer.backgroundColor = TiebaMessageStyle.nestedSurface
      quoteLabel.text = "原帖：\(item.threadTitle)"
      quoteLabel.font = TiebaMessageStyle.quoteFont
      quoteLabel.textColor = TiebaMessageStyle.textSecondary
    }

    unreadTintView.isHidden = !unread
    unreadTintView.backgroundColor = TiebaMessageStyle.unreadRowTint
    unreadDot.isHidden = !unread
    unreadDot.backgroundColor = TiebaMessageStyle.accent

    avatarView.configure(
      url: TiebaSimpleRowParser.avatarURL(item.fromUserPortrait),
      initial: String(displayName.prefix(1))
    )
    updateAccessibility(item: item, action: action, displayName: displayName, displayContent: displayContent, time: time)
  }

  private func updateAccessibility(
    item: TiebaMessageItem,
    action: String,
    displayName: String,
    displayContent: String,
    time: String
  ) {
    var parts: [String] = []
    if !item.isRead { parts.append("未读") }
    parts.append("\(displayName) \(action)")
    parts.append(displayContent)
    if !item.threadTitle.isEmpty {
      parts.append("原帖：\(item.threadTitle)")
    }
    if !time.isEmpty { parts.append(time) }
    accessibilityLabel = parts.joined(separator: "，")
    if item.fromUserId.isEmpty {
      accessibilityCustomActions = nil
    } else {
      accessibilityCustomActions = [
        UIAccessibilityCustomAction(name: "查看用户主页") { [weak self] _ in
          guard let self, let tap = self.onUserTap else { return false }
          tap()
          return true
        }
      ]
    }
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    avatarView.resetForReuse()
    onUserTap = nil
    onThreadTap = nil
    accessibilityCustomActions = nil
    accessibilityLabel = nil
    unreadTintView.isHidden = true
    unreadDot.isHidden = true
    timeLabel.text = nil
    bodyLabel.text = nil
    quoteLabel.text = nil
    quoteContainer.isHidden = true
  }

  @objc private func avatarTapped() {
    onUserTap?()
  }

  override func accessibilityActivate() -> Bool {
    guard let tap = onThreadTap else { return false }
    tap()
    return true
  }
}

// MARK: - 收到的赞行

@MainActor
final class TiebaMessageAgreeCell: TiebaMessageCardCell {
  static let reuseIdentifier = "TiebaMessageAgreeCell"

  private let avatarView = TiebaMessageAvatarView()
  private let headerLabel = UILabel()
  private let quoteContainer = UIView()
  private let quoteLabel = UILabel()
  private let metaLabel = UILabel()
  private let textStack = UIStackView()

  var onAvatarTap: (() -> Void)?
  var onThreadTap: (() -> Void)?

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    isAccessibilityElement = true
    accessibilityTraits = .button
    setUpContent()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func setUpContent() {
    avatarView.translatesAutoresizingMaskIntoConstraints = false
    avatarView.addTarget(self, action: #selector(avatarTapped), for: .touchUpInside)
    cardView.addSubview(avatarView)

    headerLabel.numberOfLines = 0
    headerLabel.lineBreakMode = .byWordWrapping
    headerLabel.setContentCompressionResistancePriority(.required, for: .vertical)

    quoteContainer.translatesAutoresizingMaskIntoConstraints = false
    quoteContainer.layer.cornerRadius = TiebaMessageStyle.quoteRadius
    quoteContainer.layer.cornerCurve = .continuous
    quoteContainer.clipsToBounds = true
    quoteLabel.translatesAutoresizingMaskIntoConstraints = false
    quoteLabel.numberOfLines = 2
    quoteLabel.lineBreakMode = .byTruncatingTail
    quoteLabel.setContentCompressionResistancePriority(.required, for: .vertical)
    quoteContainer.addSubview(quoteLabel)
    NSLayoutConstraint.activate([
      quoteLabel.leadingAnchor.constraint(
        equalTo: quoteContainer.leadingAnchor, constant: TiebaMessageStyle.quotePaddingH),
      quoteLabel.trailingAnchor.constraint(
        equalTo: quoteContainer.trailingAnchor, constant: -TiebaMessageStyle.quotePaddingH),
      quoteLabel.topAnchor.constraint(
        equalTo: quoteContainer.topAnchor, constant: TiebaMessageStyle.quotePaddingV),
      quoteLabel.bottomAnchor.constraint(
        equalTo: quoteContainer.bottomAnchor, constant: -TiebaMessageStyle.quotePaddingV),
    ])

    metaLabel.numberOfLines = 0
    metaLabel.lineBreakMode = .byWordWrapping
    metaLabel.setContentCompressionResistancePriority(.required, for: .vertical)

    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaMessageStyle.blockGap
    textStack.translatesAutoresizingMaskIntoConstraints = false
    textStack.addArrangedSubview(headerLabel)
    textStack.addArrangedSubview(quoteContainer)
    textStack.addArrangedSubview(metaLabel)
    cardView.addSubview(textStack)

    NSLayoutConstraint.activate([
      avatarView.leadingAnchor.constraint(
        equalTo: cardView.leadingAnchor, constant: TiebaMessageStyle.cardPaddingH),
      avatarView.topAnchor.constraint(
        equalTo: cardView.topAnchor, constant: TiebaMessageStyle.cardPaddingV),
      avatarView.widthAnchor.constraint(equalToConstant: TiebaMessageStyle.avatarSide),
      avatarView.heightAnchor.constraint(equalToConstant: TiebaMessageStyle.avatarSide),

      textStack.leadingAnchor.constraint(
        equalTo: avatarView.trailingAnchor, constant: TiebaMessageStyle.avatarGap),
      textStack.trailingAnchor.constraint(
        equalTo: cardView.trailingAnchor, constant: -TiebaMessageStyle.cardPaddingH),
      textStack.topAnchor.constraint(
        equalTo: cardView.topAnchor, constant: TiebaMessageStyle.cardPaddingV),
      textStack.bottomAnchor.constraint(
        equalTo: cardView.bottomAnchor, constant: -TiebaMessageStyle.cardPaddingV),
      cardView.bottomAnchor.constraint(
        greaterThanOrEqualTo: avatarView.bottomAnchor, constant: TiebaMessageStyle.cardPaddingV),
    ])
  }

  func configure(
    item: TiebaMessageExtraAPI.AgreeItem,
    isFirst: Bool,
    isLast: Bool,
    columnInset: CGFloat
  ) {
    applyColumnInset(columnInset)
    applyCardChrome(isFirst: isFirst, isLast: isLast)
    applyCardTheme()

    let displayName = item.displayName
    let action = "赞了你的\(item.objectType.title)"
    let nameFont = TiebaMessageStyle.nameFont(unread: false)
    let actionFont = TiebaMessageStyle.actionFont
    let attributed = NSMutableAttributedString()
    attributed.append(
      NSAttributedString(
        string: displayName,
        attributes: [.font: nameFont, .foregroundColor: TiebaMessageStyle.textPrimary]
      )
    )
    attributed.append(NSAttributedString(string: " ", attributes: [.font: actionFont]))
    if let icon = Self.likeIcon(fontSize: actionFont.pointSize) {
      let attachment = NSTextAttachment(image: icon)
      let size = icon.size
      attachment.bounds = CGRect(
        x: 0,
        y: (actionFont.capHeight - size.height) / 2,
        width: size.width,
        height: size.height
      )
      attributed.append(NSAttributedString(attachment: attachment))
      attributed.append(NSAttributedString(string: " ", attributes: [.font: actionFont]))
    }
    attributed.append(
      NSAttributedString(
        string: action,
        attributes: [.font: actionFont, .foregroundColor: TiebaMessageStyle.textSecondary]
      )
    )
    headerLabel.attributedText = attributed

    let displayContent = item.postText.isEmpty ? item.threadTitle : item.postText
    let quoteContent = displayContent.isEmpty ? "…" : displayContent
    quoteContainer.backgroundColor = TiebaMessageStyle.nestedSurface
    quoteLabel.text = "“\(quoteContent)”"
    quoteLabel.font = TiebaMessageStyle.quoteFont
    quoteLabel.textColor = TiebaMessageStyle.textPrimary

    let metaText = Self.metaText(for: item)
    metaLabel.text = metaText
    metaLabel.font = TiebaMessageStyle.metaFont
    metaLabel.textColor = TiebaMessageStyle.textTertiary

    avatarView.configure(
      url: item.avatarURL,
      initial: String(displayName.prefix(1))
    )
    updateAccessibility(item: item, displayName: displayName, displayContent: quoteContent, metaText: metaText)
  }

  private func updateAccessibility(
    item: TiebaMessageExtraAPI.AgreeItem,
    displayName: String,
    displayContent: String,
    metaText: String
  ) {
    accessibilityLabel =
      "\(displayName)，赞了你的\(item.objectType.title)，\(displayContent)，\(metaText)"
    if item.userUid.isEmpty {
      accessibilityCustomActions = nil
    } else {
      accessibilityCustomActions = [
        UIAccessibilityCustomAction(name: "查看用户") { [weak self] _ in
          guard let self, let tap = self.onAvatarTap else { return false }
          tap()
          return true
        }
      ]
    }
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    avatarView.resetForReuse()
    onAvatarTap = nil
    onThreadTap = nil
    accessibilityCustomActions = nil
    accessibilityLabel = nil
    headerLabel.attributedText = nil
    quoteLabel.text = nil
    metaLabel.text = nil
  }

  @objc private func avatarTapped() {
    onAvatarTap?()
  }

  override func accessibilityActivate() -> Bool {
    guard let tap = onThreadTap else { return false }
    tap()
    return true
  }

  private static func likeIcon(fontSize: CGFloat) -> UIImage? {
    let pointSize = max(12, round(fontSize * 0.8))
    let configuration = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
    return UIImage(systemName: "hand.thumbsup.fill", withConfiguration: configuration)?
      .withTintColor(TiebaMessageStyle.accent, renderingMode: .alwaysOriginal)
  }

  /// 现有 subtitle 拼接逻辑原样保留，末尾追加时间（metaFont 为等宽数字）。
  private static func metaText(for item: TiebaMessageExtraAPI.AgreeItem) -> String {
    let hasPostText = !item.postText.isEmpty
    let subtitle: String
    if hasPostText, !item.threadTitle.isEmpty, !item.forumName.isEmpty {
      subtitle = "【\(item.objectType.title)】\(item.forumName)吧 · \(item.threadTitle)"
    } else if hasPostText, !item.threadTitle.isEmpty {
      subtitle = "【\(item.objectType.title)】\(item.threadTitle)"
    } else if !item.forumName.isEmpty {
      subtitle = "【\(item.objectType.title)】\(item.forumName)吧"
    } else {
      subtitle = "【\(item.objectType.title)】"
    }
    let time = TiebaTimeText.label(ms: item.createTime.timeIntervalSince1970 * 1000)
    return time.isEmpty ? subtitle : "\(subtitle) · \(time)"
  }
}
