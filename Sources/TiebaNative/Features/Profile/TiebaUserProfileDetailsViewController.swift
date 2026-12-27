// 用户主页轻量资料详情 sheet：只展示真实字段（UID 复制 / IP 属地受 showIpLocation 控制 /
// 吧龄 / 性别 / 认证 / 吧内名片入口）；不改 doo 数据，所有动作回调给用户主页 VC。
import UIKit

final class TiebaUserProfileDetailsViewController: UIViewController {
  struct Model {
    let displayName: String
    let portrait: String
    let intro: String
    let uidText: String
    let ipLocation: String
    let showIp: Bool
    let tbAge: String
    let sex: Int
    let bazhuDesc: String
    let godField: String
    let forumCardSummary: String?
  }

  var onCopyUid: (() -> Void)?
  var onOpenForumCard: (() -> Void)?

  private let model: Model
  private let titleLabel = UILabel()
  private let nameLabel = UILabel()
  private let avatar = TiebaForumAvatarView(size: 76)
  private let closeButton = UIButton(type: .system)
  private let scrollView = UIScrollView()
  private let cardView = TiebaProfileCardView(surface: .primary)
  private let contentStack = UIStackView()
  private var traitRegistration: UITraitChangeRegistration?
  private var preferenceObservation: TiebaPreferenceObservation?
  private var fieldViews: [TiebaDetailFieldView] = []
  private var forumRow: TiebaProfileRowControl?

  init(model: Model) {
    self.model = model
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .pageSheet
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    buildSubviews()
    applyTheme()
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self,
    ]) { (controller: TiebaUserProfileDetailsViewController, _: UITraitCollection) in
      controller.applyTheme()
    }
    preferenceObservation = TiebaPreferenceChange.observe(key: nil) { [weak self] in
      self?.refreshPortrait()
      self?.applyTheme()
    }
  }

  private func buildSubviews() {
    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.text = "资料详情"
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.titleLarge, weight: .semibold)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 0
    titleLabel.accessibilityTraits = .header

    let displayName = model.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    nameLabel.translatesAutoresizingMaskIntoConstraints = false
    nameLabel.text = displayName
    nameLabel.font = TiebaSimpleText.font(
      size: 26, weight: .semibold)
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.accessibilityTraits = .header
    nameLabel.numberOfLines = 0
    nameLabel.isHidden = displayName.isEmpty

    closeButton.translatesAutoresizingMaskIntoConstraints = false
    closeButton.setImage(
      UIImage(
        systemName: "xmark",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)),
      for: .normal)
    closeButton.tintColor = TiebaSelectionTone.secondaryText
    closeButton.accessibilityLabel = "关闭"
    closeButton.addTarget(self, action: #selector(handleClose), for: .touchUpInside)
    closeButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
    closeButton.widthAnchor.constraint(equalToConstant: 44).isActive = true

    let headerText = UIStackView(arrangedSubviews: [titleLabel])
    headerText.axis = .vertical
    headerText.alignment = .leading
    headerText.spacing = TiebaDesignSystem.Space.xxs
    headerText.translatesAutoresizingMaskIntoConstraints = false

    let header = UIView()
    header.translatesAutoresizingMaskIntoConstraints = false
    header.addSubview(headerText)
    header.addSubview(closeButton)
    view.addSubview(header)

    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.alwaysBounceVertical = true
    scrollView.showsVerticalScrollIndicator = true
    view.addSubview(scrollView)

    contentStack.axis = .vertical
    contentStack.alignment = .fill
    contentStack.spacing = 12
    contentStack.isLayoutMarginsRelativeArrangement = true
    contentStack.directionalLayoutMargins = .init(top: 0, leading: 16, bottom: 0, trailing: 16)
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    contentStack.addArrangedSubview(cardView)
    scrollView.addSubview(contentStack)

    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      header.heightAnchor.constraint(greaterThanOrEqualToConstant: 56),

      headerText.leadingAnchor.constraint(
        equalTo: header.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      headerText.topAnchor.constraint(equalTo: header.topAnchor, constant: TiebaDesignSystem.Space.s),
      headerText.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      headerText.trailingAnchor.constraint(
        lessThanOrEqualTo: closeButton.leadingAnchor, constant: -TiebaDesignSystem.Space.s),
      closeButton.trailingAnchor.constraint(
        equalTo: header.trailingAnchor, constant: -TiebaDesignSystem.Space.s),
      closeButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),

      scrollView.topAnchor.constraint(equalTo: header.bottomAnchor),
      scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
      contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
      contentStack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor),
      contentStack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor),
    ])

    buildCardContent()
    scrollView.contentInset.bottom = TiebaDesignSystem.Space.l
  }

  private func buildCardContent() {
    let stack = UIStackView()
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 0
    stack.translatesAutoresizingMaskIntoConstraints = false
    cardView.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
      stack.topAnchor.constraint(
        equalTo: cardView.topAnchor, constant: TiebaDesignSystem.Space.s),
      stack.bottomAnchor.constraint(
        equalTo: cardView.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
    ])

    let identity = TiebaProfileCardView(surface: .primary)
    let row = UIStackView(arrangedSubviews: [avatar, nameLabel])
    row.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
    row.spacing = 12
    row.alignment = .center
    row.translatesAutoresizingMaskIntoConstraints = false
    identity.addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: identity.leadingAnchor, constant: 16),
      row.trailingAnchor.constraint(equalTo: identity.trailingAnchor, constant: -16),
      row.topAnchor.constraint(equalTo: identity.topAnchor, constant: 12),
      row.bottomAnchor.constraint(equalTo: identity.bottomAnchor, constant: -12),
    ])
    contentStack.insertArrangedSubview(identity, at: 0)
    identity.installIdentityBackground(for: avatar)
    refreshPortrait()
    var rows: [UIView] = []
    let intro = model.intro.trimmingCharacters(in: .whitespacesAndNewlines)
    if !intro.isEmpty {
      let field = TiebaDetailFieldView(title: "简介", value: intro)
      rows.append(field)
      fieldViews.append(field)
    }
    let uidText = model.uidText.trimmingCharacters(in: .whitespacesAndNewlines)
    if !uidText.isEmpty {
      let row = TiebaDetailFieldView(
        title: "贴吧 UID",
        value: uidText,
        actionTitle: "复制",
        valueColor: .label
      )
      row.onTap = { [weak self] in self?.onCopyUid?() }
      row.accessibilityLabel = "复制贴吧 UID \(uidText)"
      row.accessibilityTraits = .button
      rows.append(row)
      fieldViews.append(row)
    }
    let ip = model.ipLocation.trimmingCharacters(in: .whitespacesAndNewlines)
    if model.showIp, !ip.isEmpty {
      let row = TiebaDetailFieldView(title: "IP 属地", value: ip)
      rows.append(row)
      fieldViews.append(row)
    }
    switch model.sex {
    case 1:
      let row = TiebaDetailFieldView(title: "性别", value: "男")
      rows.append(row)
      fieldViews.append(row)
    case 2:
      let row = TiebaDetailFieldView(title: "性别", value: "女")
      rows.append(row)
      fieldViews.append(row)
    default:
      break
    }
    let basicCount = rows.count
    let tbAge = model.tbAge.trimmingCharacters(in: .whitespacesAndNewlines)
    if !tbAge.isEmpty {
      let row = TiebaDetailFieldView(title: "吧龄", value: "\(tbAge)年")
      rows.append(row)
      fieldViews.append(row)
    }
    let badgeParts = [model.bazhuDesc, model.godField]
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    if !badgeParts.isEmpty {
      let row = TiebaDetailFieldView(title: "认证", value: badgeParts.joined(separator: " · "))
      rows.append(row)
      fieldViews.append(row)
    }

    func addHeading(_ text: String) {
      let label = UILabel()
      label.text = text
      label.font = TiebaSimpleText.font(size: 14, weight: .semibold)
      label.adjustsFontForContentSizeCategory = true
      label.textColor = .secondaryLabel
      label.accessibilityTraits = .header
      let holder = UIStackView(arrangedSubviews: [label])
      holder.isLayoutMarginsRelativeArrangement = true
      holder.directionalLayoutMargins = .init(top: 12, leading: 16, bottom: 4, trailing: 16)
      stack.addArrangedSubview(holder)
    }
    if basicCount > 0 { addHeading("基本信息") }
    for (index, row) in rows.enumerated() {
      if index == basicCount { addHeading("社区信息") }
      stack.addArrangedSubview(row)
      if index < rows.count - 1 || model.forumCardSummary != nil {
        let line = TiebaProfileHairlineView()
        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(line)
        NSLayoutConstraint.activate([
          line.leadingAnchor.constraint(
            equalTo: wrapper.leadingAnchor, constant: TiebaDesignSystem.Space.m),
          line.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
          line.topAnchor.constraint(equalTo: wrapper.topAnchor),
          line.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
        ])
        stack.addArrangedSubview(wrapper)
      }
    }

    if model.forumCardSummary != nil {
      if rows.count == basicCount { addHeading("社区信息") }
      let row = TiebaProfileRowControl()
      row.configure(
        title: "吧内名片",
        subtitle: model.forumCardSummary ?? "查看在本吧的等级与头衔",
        icon: .forumCard,
        showsChevron: true,
        showsSeparator: false
      )
      row.onTap = { [weak self] in self?.onOpenForumCard?() }
      stack.addArrangedSubview(row)
      forumRow = row
    }

    if rows.isEmpty && model.forumCardSummary == nil {
      let empty = UILabel()
      empty.text = "暂无更多资料"
      empty.font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.body, weight: .regular)
      empty.adjustsFontForContentSizeCategory = true
      empty.textColor = TiebaSelectionTone.secondaryText
      empty.numberOfLines = 0
      empty.textAlignment = .center
      empty.translatesAutoresizingMaskIntoConstraints = false
      let holder = UIView()
      holder.addSubview(empty)
      NSLayoutConstraint.activate([
        holder.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
        empty.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
        empty.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
        empty.leadingAnchor.constraint(
          greaterThanOrEqualTo: holder.leadingAnchor, constant: TiebaDesignSystem.Space.m),
        empty.trailingAnchor.constraint(
          lessThanOrEqualTo: holder.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      ])
      stack.addArrangedSubview(holder)
    }
  }

  private func refreshPortrait() {
    let url = TiebaProfileCardView.allowsPortrait ? TiebaSimpleRowParser.avatarURL(model.portrait) : nil
    avatar.configure(url: url?.absoluteString ?? "", initial: String(model.displayName.prefix(1)))
  }

  func applyTheme() {
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    cardView.applyTheme()
    titleLabel.textColor = TiebaChromeTheme.current.labelColor
    nameLabel.textColor = .label
    closeButton.tintColor = TiebaSelectionTone.secondaryText
    for field in fieldViews { field.applyTheme() }
    forumRow?.applyTheme()
  }

  @objc private func handleClose() {
    TiebaSceneHaptics.fire("press")
    dismiss(animated: true)
  }
}

// MARK: - 字段行

private final class TiebaDetailFieldView: UIControl {
  private let titleLabel = UILabel()
  private let valueLabel = UILabel()
  private let actionLabel = UILabel()
  private let stack = UIStackView()
  private let actionTitle: String?
  var onTap: (() -> Void)?

  init(title: String, value: String, actionTitle: String? = nil, valueColor: UIColor = .label) {
    self.actionTitle = actionTitle
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear

    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.text = title
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = TiebaSelectionTone.secondaryText
    titleLabel.numberOfLines = 0
    titleLabel.setContentHuggingPriority(.required, for: .horizontal)
    titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    valueLabel.translatesAutoresizingMaskIntoConstraints = false
    valueLabel.text = value
    valueLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    valueLabel.adjustsFontForContentSizeCategory = true
    valueLabel.textColor = valueColor
    valueLabel.numberOfLines = 0
    valueLabel.textAlignment = .right
    valueLabel.lineBreakMode = .byWordWrapping
    valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    actionLabel.translatesAutoresizingMaskIntoConstraints = false
    actionLabel.text = actionTitle
    actionLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.action, weight: .semibold)
    actionLabel.adjustsFontForContentSizeCategory = true
    actionLabel.textColor = TiebaChromeTheme.current.tintForeground(
      on: TiebaChromeTheme.current.surface(.primary))
    actionLabel.numberOfLines = 1
    actionLabel.setContentHuggingPriority(.required, for: .horizontal)
    actionLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    actionLabel.isHidden = actionTitle == nil

    let vertical = traitCollection.preferredContentSizeCategory.isAccessibilityCategory || title == "简介"
    stack.axis = vertical ? .vertical : .horizontal
    stack.alignment = vertical ? .leading : .center
    valueLabel.textAlignment = vertical ? .left : .right
    stack.spacing = TiebaDesignSystem.Space.ms
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.isUserInteractionEnabled = false
    stack.addArrangedSubview(titleLabel)
    stack.addArrangedSubview(valueLabel)
    stack.addArrangedSubview(actionLabel)
    addSubview(stack)
    NSLayoutConstraint.activate([
      heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
      stack.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      stack.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      stack.topAnchor.constraint(
        greaterThanOrEqualTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      stack.bottomAnchor.constraint(
        lessThanOrEqualTo: bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    isAccessibilityElement = true
    if actionTitle == nil {
      accessibilityLabel = "\(title)，\(value)"
      accessibilityTraits = .staticText
    }
    if actionTitle != nil {
      addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isHighlighted: Bool {
    didSet {
      guard onTap != nil, oldValue != isHighlighted else { return }
      backgroundColor = isHighlighted ? TiebaChromeTheme.current.surface(.secondary) : .clear
    }
  }

  func applyTheme() {
    titleLabel.textColor = TiebaSelectionTone.secondaryText
    actionLabel.textColor = TiebaChromeTheme.current.tintForeground(
      on: TiebaChromeTheme.current.surface(.primary))
  }

  @objc private func handleTap() {
    TiebaSceneHaptics.fire("press")
    onTap?()
  }
}
