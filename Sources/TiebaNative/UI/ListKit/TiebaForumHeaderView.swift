// 吧页滚动身份区。分页就绪后，分区交给吸顶栏。
import UIKit

/// 吧页头动作（原字符串动作名的类型化）。
public enum TiebaForumHeaderAction {
  case card
  /// 吧头像：转场矩形是视图测量值，走 onAction 的 payload 字典（frameX/Y/W/H）。
  case avatar
  case follow
  case sign
  case segment(index: Int)
  case sort(sortType: Int)
  case clearClassify
  case classifyPicker
}

/// 吧页统一表面（Hero / 吸顶板块栏 / 帖子流 / 骨架共用，避免多层背景承托与灰带）。
nonisolated enum TiebaForumSurface {
  /// 唯一主背景：主题页面底（亮纯白 / 暗系统黑底 / 自定义主题底优先）。
  static var pageBackground: UIColor { TiebaChromeTheme.current.pageBackground }

  /// 统一细分割线：1 物理像素、alpha 0.10（增强对比 0.18），亮暗自适应。
  static let hairlineColor: UIColor = UIColor { traits in
    let alpha: CGFloat = traits.accessibilityContrast == .high ? 0.18 : 0.10
    let base: UIColor = traits.userInterfaceStyle == .dark ? .white : .black
    return base.resolvedColor(with: traits).withAlphaComponent(alpha)
  }

  static func hairlineThickness(displayScale: CGFloat) -> CGFloat {
    1 / max(displayScale, 1)
  }
}

enum TiebaForumHeaderMetrics {
  static var allowsAvatar: Bool {
    !TiebaPreferenceSnapshot.bool("hideMedia", default: false)
      && TiebaPreferenceSnapshot.string("imageLoadType") != "all_no"
  }
  static let compactVoiceOverThreshold: CGFloat = 0.5
  static let avatarSize: CGFloat = 68
  static let compactAvatarSize: CGFloat = 24
  static let horizontalInset: CGFloat = TiebaDesignSystem.Space.m
}

// MARK: - 紧凑导航标题（页头收起后随折叠进度显隐）

@MainActor
final class TiebaForumCompactTitleView: UIView {
  private let avatarView = TiebaForumAvatarView(
    size: TiebaForumHeaderMetrics.compactAvatarSize
  )
  private let nameLabel = UILabel()
  private var forumName = ""
  private var avatarURL = ""
  private var appliedVisibility: CGFloat = -1
  private var traitRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isOpaque = false
    avatarView.isUserInteractionEnabled = false
    nameLabel.font = Self.titleFont()
    nameLabel.textColor = .label
    nameLabel.numberOfLines = 1
    nameLabel.lineBreakMode = .byTruncatingTail
    nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    nameLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let stack = UIStackView(arrangedSubviews: [avatarView, nameLabel])
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = TiebaDesignSystem.Space.s
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
      heightAnchor.constraint(equalToConstant: 32),
      avatarView.widthAnchor.constraint(equalToConstant: TiebaForumHeaderMetrics.compactAvatarSize),
      avatarView.heightAnchor.constraint(equalToConstant: TiebaForumHeaderMetrics.compactAvatarSize),
    ])
    isAccessibilityElement = false
    accessibilityTraits = .header
    alpha = 0
    accessibilityElementsHidden = true
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (view: TiebaForumCompactTitleView, _: UITraitCollection) in
      view.refreshForContentSizeChange()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private static func titleFont() -> UIFont {
    TiebaSimpleText.cappedFont(
      size: 17,
      weight: .semibold,
      maximumPointSize: 24,
      textStyle: .headline
    )
  }

  override var intrinsicContentSize: CGSize {
    let font = Self.titleFont()
    let textWidth = ceil(((nameLabel.text ?? "") as NSString).size(withAttributes: [.font: font]).width)
    let natural = TiebaForumHeaderMetrics.compactAvatarSize
      + TiebaDesignSystem.Space.s + textWidth
    return CGSize(
      width: min(max(natural, TiebaForumHeaderMetrics.compactAvatarSize), 220),
      height: 32
    )
  }

  func update(forumName: String, avatarURL: String) {
    let name = forumName.trimmingCharacters(in: .whitespacesAndNewlines)
    let nameChanged = self.forumName != name
    let urlChanged = self.avatarURL != avatarURL
    guard nameChanged || urlChanged else { return }
    self.forumName = name
    self.avatarURL = avatarURL
    let display = name.isEmpty ? "" : "\(name)吧"
    nameLabel.text = display
    accessibilityLabel = display
    nameLabel.font = Self.titleFont()
    invalidateIntrinsicContentSize()
    superview?.setNeedsLayout()
    avatarView.configure(url: avatarURL, initial: name)
  }

  func setVisibility(_ progress: CGFloat) {
    let clamped = min(max(progress.isFinite ? progress : 0, 0), 1)
    guard clamped != appliedVisibility else { return }
    appliedVisibility = clamped
    alpha = clamped
    let hidden = clamped < TiebaForumHeaderMetrics.compactVoiceOverThreshold
    accessibilityElementsHidden = hidden
    isAccessibilityElement = !hidden
  }

  func refreshForContentSizeChange() {
    nameLabel.font = Self.titleFont()
    nameLabel.textColor = .label
    invalidateIntrinsicContentSize()
    setNeedsLayout()
    superview?.setNeedsLayout()
  }
}

// MARK: - 吧页头视图

final class TiebaForumHeaderView: UIView, TiebaKindListHeaderView {
  var onAction: ((TiebaKindListHeaderAction, [String: Any]) -> Void)?

  private var spec: [String: Any] = [:]
  private var palette: TiebaSimpleRowPalette = .default
  private var heightCache: (width: CGFloat, category: UIContentSizeCategory, height: CGFloat)?
  private var appliedCapsuleFont: UIFont?
  private var appliedSortMenuType: Int?
  private var traitRegistration: UITraitChangeRegistration?

  private let root = UIStackView()
  private let avatar = TiebaForumAvatarView(size: TiebaForumHeaderMetrics.avatarSize)
  private let titleColumn = UIStackView()
  private let buttonRow = UIStackView()
  private let introLabel = UILabel()
  private let introToggle = UIButton(type: .system)
  private var expandedIntro = false
  var onIntroChange: (() -> Void)?
  private let membership = UIStackView()
  private let growthRow = UIStackView()
  private let levelBadge = TiebaForumTagView()
  private let rank = UILabel()
  private let points = UILabel()
  private let experience = UIProgressView(progressViewStyle: .default)
  private let artwork = TiebaIdentityBackgroundView()
  var onIdentityLayout: (() -> Void)?
  private let nameLabel = UILabel()
  private let metaLabel = UILabel()
  private let followButton = UIButton(type: .system)
  private let signButton = UIButton(type: .system)
  private let axActionStack = UIStackView()
  private let primaryTabs = TiebaForumBoardsBarView()
  private var primaryIndexes: [Int] = []
  private let contextRow = UIStackView()
  private weak var pinnedBar: TiebaForumBoardsBarView?
  private let sortButton = TiebaForumHitTargetButton(type: .system)
  private let classifyChip = TiebaForumHitTargetButton(type: .system)
  private let classifyButton = TiebaForumHitTargetButton(type: .system)
  private var hidesBoardRows = false

  init(spec: [String: Any]) {
    self.spec = spec
    super.init(frame: .zero)
    // 页头是滚动内容：底色交给页面视图，自身保持透明，滚动时内容才能从系统边缘效果下穿过。
    backgroundColor = .clear
    clipsToBounds = false
    build()
    applySpec()
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (view: TiebaForumHeaderView, _: UITraitCollection) in
      TiebaTypography.invalidateForSystemContentSizeCategoryChange()
      view.backgroundColor = .clear
      view.applySpec()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyPalette(_ palette: TiebaSimpleRowPalette) {
    artwork.surface = TiebaForumSurface.pageBackground
    guard palette != self.palette else {
      backgroundColor = .clear
      return
    }
    self.palette = palette
    applySpec()
  }

  /// 数据落地只更新字段，不换视图（关注/签到后重建会把展开中的菜单顶掉）。
  func update(spec: [String: Any]) {
    self.spec = spec
    applySpec()
  }

  private static func contentWidth(forHeaderWidth width: CGFloat) -> CGFloat {
    max(width - TiebaForumHeaderMetrics.horizontalInset * 2, 1)
  }

  func headerHeight(forWidth width: CGFloat) -> CGFloat {
    let category = traitCollection.preferredContentSizeCategory
    if let cache = heightCache, cache.width == width, cache.category == category {
      return cache.height
    }
    let contentWidth = Self.contentWidth(forHeaderWidth: width)
    let introHeight = (introLabel.text as NSString?)?.boundingRect(
      with: CGSize(width: contentWidth, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: introLabel.font as Any], context: nil).height ?? 0
    introToggle.isHidden = introLabel.isHidden || introHeight <= ceil(introLabel.font.lineHeight * 2)
    let rankWidth = TiebaSimpleText.singleLineWidth(rank.text ?? "", font: rank.font)
    let scoreWidth = TiebaSimpleText.singleLineWidth(points.text ?? "", font: points.font)
    let badgeWidth = levelBadge.isHidden ? 0 : levelBadge.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width
    let requiredWidth = rankWidth + scoreWidth + badgeWidth + 20
    let stacked = category.isAccessibilityCategory || requiredWidth > contentWidth
    growthRow.axis = stacked ? .vertical : .horizontal
    growthRow.alignment = stacked ? .leading : .center
    growthRow.spacing = stacked ? 4 : 10
    for label in [nameLabel, metaLabel, introLabel, points, rank] {
      label.preferredMaxLayoutWidth = contentWidth
    }
    let target = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
    let height = ceil(
      systemLayoutSizeFitting(
        target,
        withHorizontalFittingPriority: .required,
        verticalFittingPriority: .fittingSizeLevel
      ).height
    )
    heightCache = (width, category, height)
    return height
  }

  // MARK: - 构建

  private func build() {
    // 同一张已解码的吧标提供页首色彩，无额外网络请求。
    addSubview(artwork)
    artwork.bind(to: avatar)
    titleColumn.axis = .vertical
    titleColumn.spacing = 4
    introLabel.textColor = .secondaryLabel
    titleColumn.addArrangedSubview(nameLabel)
    titleColumn.addArrangedSubview(metaLabel)
    titleColumn.addArrangedSubview(introLabel)
    root.axis = .vertical
    root.spacing = TiebaDesignSystem.Space.s
    root.alignment = .fill
    root.isLayoutMarginsRelativeArrangement = true
    root.layoutMargins = UIEdgeInsets(
      top: 12,
      left: TiebaForumHeaderMetrics.horizontalInset,
      bottom: 0,
      right: TiebaForumHeaderMetrics.horizontalInset
    )
    root.insetsLayoutMarginsFromSafeArea = false
    root.translatesAutoresizingMaskIntoConstraints = false
    addSubview(root)
    NSLayoutConstraint.activate([
      root.leadingAnchor.constraint(equalTo: leadingAnchor),
      root.trailingAnchor.constraint(equalTo: trailingAnchor),
      root.topAnchor.constraint(equalTo: topAnchor),
      root.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    // 吧名 + 元信息
    avatar.isUserInteractionEnabled = true
    avatar.isAccessibilityElement = true
    avatar.accessibilityTraits = .button
    avatar.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleAvatarTap)))
    avatar.setContentHuggingPriority(.required, for: .horizontal)
    avatar.setContentCompressionResistancePriority(.required, for: .horizontal)
    titleColumn.isUserInteractionEnabled = true
    titleColumn.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleCardTap)))
    titleColumn.isAccessibilityElement = true
    titleColumn.accessibilityTraits = [.header, .button]
    titleColumn.accessibilityHint = "查看吧详情"
    nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    configureCapsuleButton(followButton)
    configureCapsuleButton(signButton)
    followButton.addAction(
      UIAction { [weak self] _ in self?.onAction?(.forum(.follow), [:]) },
      for: .touchUpInside
    )
    signButton.addAction(
      UIAction { [weak self] _ in self?.onAction?(.forum(.sign), [:]) },
      for: .touchUpInside
    )
    buttonRow.spacing = TiebaDesignSystem.Space.s
    for button in [followButton, signButton] {
      let minimumHeight = button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
      minimumHeight.priority = UILayoutPriority(999)
      minimumHeight.isActive = true
      button.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
      buttonRow.addArrangedSubview(button)
    }
    let identity = UIStackView(arrangedSubviews: [avatar, UIView(), buttonRow])
    identity.alignment = .center
    identity.spacing = 12
    root.addArrangedSubview(identity)
    root.addArrangedSubview(titleColumn)
    introToggle.contentHorizontalAlignment = .leading
    introToggle.titleLabel?.adjustsFontForContentSizeCategory = true
    introToggle.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
    let introHeight = introToggle.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
    introHeight.priority = .defaultHigh
    introHeight.isActive = true
    introToggle.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      self.expandedIntro.toggle()
      self.heightCache = nil
      self.onIntroChange?()
      UIAccessibility.post(notification: .layoutChanged, argument: self.introToggle)
    }, for: .touchUpInside)
    root.addArrangedSubview(introToggle)
    membership.axis = .vertical
    membership.spacing = 6
    membership.isAccessibilityElement = true
    rank.numberOfLines = 0
    rank.textColor = .label
    levelBadge.kind = .level
    points.numberOfLines = 0
    points.textColor = .label
    points.setContentHuggingPriority(.required, for: .horizontal)
    let identityText = UIStackView(arrangedSubviews: [levelBadge, rank])
    let flexibleSpace = UIView()
    flexibleSpace.setContentHuggingPriority(.defaultLow, for: .horizontal)
    identityText.addArrangedSubview(flexibleSpace)
    identityText.setCustomSpacing(0, after: rank)
    identityText.alignment = .center
    identityText.spacing = 6
    levelBadge.setContentHuggingPriority(.required, for: .horizontal)
    growthRow.addArrangedSubview(identityText)
    growthRow.addArrangedSubview(points)
    membership.addArrangedSubview(growthRow)
    let thickness = experience.heightAnchor.constraint(equalToConstant: 5)
    thickness.priority = UILayoutPriority(999)
    thickness.isActive = true
    membership.addArrangedSubview(experience)
    root.addArrangedSubview(membership)

    axActionStack.axis = .vertical
    axActionStack.alignment = .fill
    axActionStack.isHidden = true
    root.addArrangedSubview(axActionStack)

    configureContextButtons()
    primaryTabs.onSelect = { [weak self] index in
      guard let self, self.primaryIndexes.indices.contains(index) else { return }
      self.onAction?(.forum(.segment(index: self.primaryIndexes[index])), [:])
    }
    root.addArrangedSubview(primaryTabs)
    contextRow.axis = .horizontal
    contextRow.alignment = .center
    contextRow.spacing = 2
    contextRow.setContentHuggingPriority(.required, for: .horizontal)
    contextRow.setContentCompressionResistancePriority(.required, for: .horizontal)
    contextRow.addArrangedSubview(sortButton)
    contextRow.addArrangedSubview(classifyChip)
    contextRow.addArrangedSubview(classifyButton)
    contextRow.distribution = .equalSpacing
    root.addArrangedSubview(contextRow)

    for control in [followButton, signButton] {
      wirePressFeedback(control)
    }
  }

  private func configureCapsuleButton(_ button: UIButton) {
    var config = UIButton.Configuration.filled()
    config.cornerStyle = .capsule
    config.background.backgroundInsets = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)
    config.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var out = incoming
      out.font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.footnote, weight: .semibold
      )
      return out
    }
    config.titleLineBreakMode = .byTruncatingTail
    button.configuration = config
  }

  /// 分页时把当前板块的操作移至吸顶栏，切换排序和分类不会改变滚动头高度。
  func attachBoardControls(to bar: TiebaForumBoardsBarView) {
    pinnedBar = bar
    root.removeArrangedSubview(contextRow)
    contextRow.removeFromSuperview()
    contextRow.distribution = .fill
    contextRow.spacing = 0
    classifyChip.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    for button in [sortButton, classifyButton] {
      let width = button.widthAnchor.constraint(equalToConstant: 44)
      width.priority = UILayoutPriority(999)
      width.isActive = true
    }
    sortButton.contentHorizontalAlignment = .center
    classifyButton.contentHorizontalAlignment = .center
    bar.attachAccessory(contextRow)
    applyContextControlsSpec(tab: TiebaNumericSafety.int(spec["tab"]))
    heightCache = nil
  }

  private func configureContextButtons() {
    var sortConfig = UIButton.Configuration.plain()
    sortConfig.image = UIImage(systemName: "arrow.up.arrow.down")
    sortConfig.imagePadding = TiebaDesignSystem.Space.xs
    sortConfig.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4)
    sortConfig.titleLineBreakMode = .byTruncatingTail
    sortConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var out = incoming
      out.font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.footnote, weight: .medium
      )
      return out
    }
    sortButton.configuration = sortConfig
    sortButton.contentHorizontalAlignment = .leading
    sortButton.showsMenuAsPrimaryAction = true
    sortButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

    var chipConfig = UIButton.Configuration.plain()
    chipConfig.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
    chipConfig.imagePlacement = .trailing
    chipConfig.imagePadding = TiebaDesignSystem.Space.xs
    chipConfig.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4)
    chipConfig.titleLineBreakMode = .byTruncatingTail
    chipConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var out = incoming
      out.font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.footnote, weight: .semibold
      )
      return out
    }
    classifyChip.configuration = chipConfig
    classifyChip.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    classifyChip.widthAnchor.constraint(lessThanOrEqualToConstant: 140).isActive = true
    classifyChip.addAction(
      UIAction { [weak self] _ in
        TiebaSceneHaptics.fire("press")
        self?.onAction?(.forum(.clearClassify), [:])
      }, for: .touchUpInside
    )

    var classifyConfig = UIButton.Configuration.plain()
    classifyConfig.image = UIImage(systemName: "line.3.horizontal.decrease.circle")
    classifyConfig.imagePadding = TiebaDesignSystem.Space.xs
    classifyConfig.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4)
    classifyConfig.titleLineBreakMode = .byTruncatingTail
    classifyConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var out = incoming
      out.font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.footnote, weight: .medium
      )
      return out
    }
    classifyButton.configuration = classifyConfig
    classifyButton.contentHorizontalAlignment = .leading
    classifyButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    classifyButton.addAction(
      UIAction { [weak self] _ in
        TiebaSceneHaptics.fire("sheet-present")
        self?.onAction?(.forum(.classifyPicker), [:])
      }, for: .touchUpInside
    )
  }

  // MARK: - spec → 视图

  private func applySpec() {
    applyAccessibleLayout()
    let cardSpec = spec["card"] as? [String: Any] ?? [:]
    let tab = TiebaNumericSafety.int(spec["tab"])
    let loggedIn = TiebaSimpleRowParser.bool(spec["loggedIn"]) == true
    let isLike = loggedIn && TiebaSimpleRowParser.bool(cardSpec["isLike"]) == true
    let isSigned = TiebaSimpleRowParser.bool(cardSpec["isSignIn"]) ?? false
    let contSignNum = TiebaNumericSafety.int(cardSpec["contSignNum"])
    hidesBoardRows = TiebaSimpleRowParser.bool(spec["hideBoardRows"]) ?? false

    backgroundColor = .clear
    applyRootMargins()

    let forumName = TiebaSimpleRowParser.nonEmpty(cardSpec["name"])
      ?? TiebaSimpleRowParser.string(spec["forumName"])
      ?? ""
    nameLabel.text = forumName.isEmpty ? "" : "\(forumName)吧"
    nameLabel.textColor = palette.base.text
    avatar.accessibilityLabel = "查看\(forumName)吧头像"
    metaLabel.textColor = TiebaAccessibleColors.metadata
    metaLabel.text =
      "关注 \(TiebaForumFormat.count(TiebaNumericSafety.int(cardSpec["memberCount"]))) · 帖子 \(TiebaForumFormat.count(TiebaNumericSafety.int(cardSpec["threadCount"])))"
    let url = TiebaForumHeaderMetrics.allowsAvatar ? (TiebaSimpleRowParser.string(cardSpec["avatar"]) ?? "") : ""
    avatar.configure(url: url, initial: forumName)
    avatar.isUserInteractionEnabled = !url.isEmpty
    avatar.isAccessibilityElement = !url.isEmpty

    metaLabel.isHidden = cardSpec.isEmpty
    let intro = TiebaSimpleRowParser.nonEmpty(cardSpec["intro"])
    if intro != introLabel.text { expandedIntro = false }
    introLabel.text = intro
    introLabel.numberOfLines = expandedIntro ? 0 : 2
    introToggle.setTitle(expandedIntro ? "收起简介" : "展开简介", for: .normal)
    introLabel.isHidden = intro == nil || intro == forumName || intro == nameLabel.text
    let members = TiebaNumericSafety.int(cardSpec["memberCount"])
    let threads = TiebaNumericSafety.int(cardSpec["threadCount"])
    let spokenCounts = "关注 \(members) 人，帖子 \(threads) 篇"
    titleColumn.accessibilityLabel = [nameLabel.text, metaLabel.isHidden ? nil : spokenCounts,
      introLabel.isHidden ? nil : intro]
      .compactMap { $0 }.joined(separator: "，")
    let level = TiebaNumericSafety.int(cardSpec["levelId"])
    let score = cardSpec["curScore"] as? Int
    let goal = TiebaNumericSafety.int(cardSpec["levelupScore"])
    let levelName = TiebaSimpleRowParser.nonEmpty(cardSpec["levelName"])
    levelBadge.text = level > 0 ? "Lv.\(level)" : nil
    rank.text = levelName == levelBadge.text ? nil : levelName
    rank.isHidden = rank.text == nil
    rank.font = TiebaFont.tabular(TiebaSimpleText.font(size: 13, weight: .medium))
    levelBadge.setFont(rank.font)
    points.font = rank.font
    let validScore = score.flatMap { goal > 0 && $0 >= 0 && $0 <= goal ? $0 : nil }
    points.text = validScore.map { "经验 \($0) / \(goal)" }
    points.isHidden = validScore == nil
    membership.isHidden = !isLike || (level <= 0 && levelName == nil && validScore == nil)
    membership.accessibilityLabel = [levelBadge.text, rank.text, points.text].compactMap { $0 }.joined(separator: "，")
    experience.isHidden = validScore == nil
    experience.progressTintColor = palette.base.primary
    experience.progress = validScore.map { min(Float($0) / Float(goal), 1) } ?? 0
    let pending = loggedIn && (cardSpec.isEmpty || spec["membershipPending"] as? Bool == true)
    let following = spec["following"] as? Bool == true
    followButton.isHidden = isLike || pending
    followButton.isEnabled = !following
    signButton.isHidden = !isLike || pending
    var followConfig = followButton.configuration
    followConfig?.title = "关注"
    followConfig?.image = UIImage(
      systemName: "plus",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)
    )
    followConfig?.imagePadding = 4
    followConfig?.baseBackgroundColor = palette.base.primary
    followConfig?.baseForegroundColor = TiebaChromeTheme.onTint(for: palette.base.primary)
    followButton.configuration = followConfig
    followButton.accessibilityLabel = "关注\(forumName)吧"
    var signConfig = isSigned ? UIButton.Configuration.tinted() : .filled()
    signConfig.cornerStyle = .capsule
    signConfig.background.backgroundInsets = followConfig?.background.backgroundInsets ?? .zero
    signConfig.contentInsets = followConfig?.contentInsets ?? .zero
    signConfig.titleTextAttributesTransformer = followConfig?.titleTextAttributesTransformer
    let signing = !isSigned && spec["signing"] as? Bool == true
    let verify = spec["verifySign"] as? Bool == true
    signConfig.showsActivityIndicator = signing || following
    signConfig.title = isSigned ? (contSignNum > 0 ? "已签到 · 连续\(contSignNum)天" : "已签到") : (signing ? "签到中" : (verify ? "核对签到" : "签到"))
    signConfig.image = UIImage(systemName: isSigned ? "checkmark.circle.fill" : "calendar")
    signConfig.imagePadding = 5
    signConfig.baseBackgroundColor = palette.base.primary
    signConfig.baseForegroundColor = isSigned ? palette.base.primary : TiebaChromeTheme.onTint(for: palette.base.primary)
    signButton.configuration = signConfig
    signButton.isUserInteractionEnabled = !isSigned && !signing && !following
    signButton.isEnabled = !signing && !following
    signButton.accessibilityTraits = isSigned ? .staticText : .button
    signButton.accessibilityLabel = signConfig.title

    applyPrimaryTabsSpec(tab: tab)
    applyContextControlsSpec(tab: tab)
    applyRootMargins()
  }

  private func applyPrimaryTabsSpec(tab: Int) {
    let rawTitles = (spec["primaryTitles"] as? [Any])?.compactMap {
      TiebaSimpleRowParser.string($0)
    } ?? []
    let rawIndexes = (spec["primaryBoardIndexes"] as? [Any])?.map {
      TiebaNumericSafety.int($0)
    } ?? []
    let titles: [String]
    let indexes: [Int]
    if rawTitles.isEmpty {
      // 兼容旧 spec（未带 primaryTitles）：固定三档回退语义
      titles = ["热门", "最新", "精品"]
      indexes = [0, 1, 2]
    } else {
      titles = rawTitles
      indexes = rawIndexes.count == rawTitles.count ? rawIndexes : Array(0..<rawTitles.count)
    }
    let hidePrimaryTabs = TiebaSimpleRowParser.bool(spec["hidePrimaryTabs"]) ?? false
    primaryTabs.isHidden = titles.isEmpty || hidesBoardRows || hidePrimaryTabs
    guard !primaryTabs.isHidden else { return }
    primaryIndexes = indexes
    primaryTabs.applyColors(chip: .clear, onChip: TiebaChromeTheme.current.unselectedControl, accent: palette.base.primary)
    primaryTabs.setBoards(titles)
    if let index = indexes.firstIndex(of: tab) { primaryTabs.setSelected(index, animated: false) }
  }

  private func applyContextControlsSpec(tab: Int) {
    let showSort = TiebaSimpleRowParser.bool(spec["showSortControl"]) ?? (tab == 1)
    let showClassify = TiebaSimpleRowParser.bool(spec["showClassifyControl"]) ?? (tab == 2)
    let hasClassifies = TiebaSimpleRowParser.bool(spec["hasClassifies"]) ?? false
    let classifyLabel = TiebaSimpleRowParser.nonEmpty(spec["classifyLabel"]) ?? ""

    sortButton.isHidden = !showSort
    if showSort {
      let sortType = TiebaNumericSafety.int(spec["sortType"])
      var config = sortButton.configuration
      config?.title = pinnedBar == nil ? (sortType == 1 ? "按发帖时间" : "按回复时间") : nil
      config?.baseForegroundColor = TiebaAccessibleColors.metadata
      sortButton.configuration = config
      sortButton.accessibilityLabel = "帖子排序"
      sortButton.accessibilityValue = sortType == 1 ? "按发帖时间" : "按回复时间"
      sortButton.accessibilityHint = "打开排序菜单"
      if appliedSortMenuType != sortType {
        appliedSortMenuType = sortType
        sortButton.menu = UIMenu(children: [
          sortAction(title: "按回复时间", value: 0, selected: sortType == 0),
          sortAction(title: "按发帖时间", value: 1, selected: sortType == 1),
        ])
      }
    }

    classifyChip.isHidden = !showClassify || classifyLabel.isEmpty
    if showClassify {
      var chipConfig = classifyChip.configuration
      chipConfig?.title = classifyLabel
      chipConfig?.baseForegroundColor = palette.base.primary
      classifyChip.configuration = chipConfig
      classifyChip.accessibilityLabel = classifyLabel.isEmpty ? nil : "清除分类：\(classifyLabel)"
    }

    let showsClassifyButton = showClassify && hasClassifies
    classifyButton.isHidden = !showsClassifyButton
    if showClassify {
      var config = classifyButton.configuration
      config?.title = pinnedBar == nil ? "分类" : nil
      config?.baseForegroundColor = classifyLabel.isEmpty ? TiebaAccessibleColors.metadata : palette.base.primary
      classifyButton.configuration = config
      classifyButton.accessibilityLabel = "选择分类"
      classifyButton.accessibilityValue = classifyLabel.isEmpty ? nil : classifyLabel
    }
    let showsContextRow = showSort || !classifyChip.isHidden || showsClassifyButton
    contextRow.isHidden = !showsContextRow
    pinnedBar?.setNeedsLayout()
    applyRootMargins()
  }

  private func applyRootMargins() {
    root.layoutMargins = UIEdgeInsets(
      top: 12,
      left: TiebaForumHeaderMetrics.horizontalInset,
      bottom: primaryTabs.isHidden && (pinnedBar != nil || contextRow.isHidden) ? 12 : 0,
      right: TiebaForumHeaderMetrics.horizontalInset
    )
  }

  private func applyAccessibleLayout() {
    let ax = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    nameLabel.font = TiebaSimpleText.font(size: 28, weight: .bold)
    introLabel.font = TiebaSimpleText.font(size: 14, weight: .regular)
    introLabel.numberOfLines = expandedIntro ? 0 : 2
    metaLabel.font = TiebaFont.tabular(TiebaSimpleText.font(size: 13, weight: .regular))
    nameLabel.numberOfLines = ax ? 0 : 2
    nameLabel.lineBreakMode = ax ? .byWordWrapping : .byTruncatingTail
    metaLabel.numberOfLines = ax ? 0 : 2
    buttonRow.isHidden = ax
    axActionStack.isHidden = ax == false
    let targetStack = ax ? axActionStack : buttonRow
    for button in [followButton, signButton] {
      if button.superview !== targetStack {
        button.removeFromSuperview()
        targetStack.addArrangedSubview(button)
      }
    }

    let capsuleFont = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .semibold
    )
    if appliedCapsuleFont != capsuleFont {
      appliedCapsuleFont = capsuleFont
      let transformer = UIConfigurationTextAttributesTransformer { incoming in
        var out = incoming
        out.font = capsuleFont
        return out
      }
      for button in [followButton, signButton] {
        button.configuration?.titleTextAttributesTransformer = transformer
      }
    }
    primaryTabs.refreshForContentSizeChange()
    heightCache = nil
    invalidateIntrinsicContentSize()
    setNeedsLayout()
    superview?.setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    onIdentityLayout?()
  }

  func updateIdentity(in page: UIView) -> CGFloat {
    let origin = convert(CGPoint.zero, to: page)
    let top = page.bounds.minY + page.safeAreaInsets.top
    // 只淡出经验条，保留布局占位，避免滚动时改变页头测量高度。
    let clearance = experience.convert(experience.bounds, to: page).minY - top
    let progressAlpha = min(max(clearance / 12, 0), 1)
    if experience.alpha != progressAlpha { experience.alpha = progressAlpha }
    let bleed = max(page.safeAreaInsets.top, origin.y - page.bounds.minY, 0)
    let bottom = nameLabel.convert(nameLabel.bounds, to: self).maxY
    artwork.frame = CGRect(x: page.bounds.minX - origin.x, y: -bleed, width: page.bounds.width,
      height: bleed + bottom)
    // 下拉只扩展构图，不按回弹的每一帧生成静态图。
    artwork.referenceHeight = page.safeAreaInsets.top + bottom
    let lineHeight = min(nameLabel.font.lineHeight, nameLabel.bounds.height)
    let visible = origin.y + bottom - top
    let reveal = lineHeight > 0 ? min(max(1 - visible / (lineHeight * 0.5), 0), 1) : 0
    let compact = reveal >= TiebaForumHeaderMetrics.compactVoiceOverThreshold
    if titleColumn.isAccessibilityElement == compact {
      titleColumn.isAccessibilityElement = !compact
      titleColumn.accessibilityElementsHidden = compact
    }
    return reveal
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    applyAccessibleLayout()
  }

  // MARK: - 排序菜单 / 按压反馈

  private func sortAction(title: String, value: Int, selected: Bool) -> UIAction {
    UIAction(title: title, state: selected ? .on : .off) { [weak self] _ in
      TiebaSceneHaptics.fire("toggle")
      self?.onAction?(.forum(.sort(sortType: value)), [:])
    }
  }

  private func wirePressFeedback(_ control: UIControl) {
    for event in [UIControl.Event.touchDown, .touchDragEnter] {
      control.addTarget(self, action: #selector(handlePressDown(_:)), for: event)
    }
    for event in [
      UIControl.Event.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit,
      .primaryActionTriggered,
    ] {
      control.addTarget(self, action: #selector(handlePressUp(_:)), for: event)
    }
  }

  @objc private func handlePressDown(_ control: UIControl) {
    TiebaLiquidAnimation.press(
      control, isPressed: true, animated: TiebaMotionWiring.isPressFeedbackAnimated)
  }

  @objc private func handlePressUp(_ control: UIControl) {
    TiebaLiquidAnimation.press(
      control, isPressed: false, animated: TiebaMotionWiring.isPressFeedbackAnimated)
  }

  @objc private func handleAvatarTap() {
    let frame = avatar.convert(avatar.bounds, to: nil)
    var payload: [String: Any] = [
      "frameX": Double(frame.minX),
      "frameY": Double(frame.minY),
      "frameW": Double(frame.width),
      "frameH": Double(frame.height),
    ]
    if let image = avatar.displayedImage { payload["sourceImage"] = image }
    onAction?(.forum(.avatar), payload)
  }

  @objc private func handleCardTap() {
    onAction?(.forum(.card), [:])
  }
}
