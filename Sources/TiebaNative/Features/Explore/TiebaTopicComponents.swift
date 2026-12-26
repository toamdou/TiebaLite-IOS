// 话题页专用视图片段（主卡 + 页内下划线分段 + 相关吧 + 加载骨架）。
// 仅服务 TiebaTopicViewController；不动共享 FeedRow 默认行为，帖子列表仍走
// TiebaKindListContentView 的 feed 行（与动态页同一行组件/同源）。
import UIKit

struct TiebaTopicHeaderModel {
  struct Forum {
    let name: String
  }

  var topicName: String = ""
  var desc: String?
  var discussNum: Double?
  var forums: [Forum] = []

  var fingerprint: String {
    let forumNames = forums.map(\.name).joined(separator: ",")
    let discuss = discussNum.map { String(format: "%.2f", $0) } ?? "-"
    return "\(topicName)#\(desc ?? "")#\(discuss)#\(forumNames)"
  }
}

// MARK: - 话题主卡页头

/// 话题主卡（16 圆角中性表面 + 1px 细边）+ 页内下划线分段（单一真实档位「全部」）。
/// 数据字段全部来自 TiebaTopicDetail / 路由真实 topicName：
///   · 名称：22pt semibold（页面标题档）
///   · 说明：最多 3 行截断；VoiceOver 读完整原文
///   · 元信息：仅展示真实 discussNum（接口无参与人数/帖子总数/排序维度，不编造）
///   · 相关吧：真实 relate_forum，轻量中性 chip，点按仍进吧
final class TiebaTopicPageHeaderView: UIView, TiebaKindListHeaderView {
  var onAction: ((TiebaKindListHeaderAction, [String: Any]) -> Void)?

  private var model = TiebaTopicHeaderModel()
  private var palette: TiebaSimpleRowPalette = .default
  private var heightCache: (key: String, height: CGFloat)?
  private var traitRegistration: UITraitChangeRegistration?
  private var typographyObservation: TiebaPreferenceObservation?
  private var forumNames: [String] = []
  private var forumChipViews: [TiebaTopicForumChip] = []

  private let rootStack = UIStackView()
  private let cardView = UIView()
  private let cardStack = UIStackView()
  private let nameLabel = UILabel()
  private let descLabel = UILabel()
  private let metaLabel = UILabel()
  private let forumsContainer = UIStackView()
  private let forumsTitleLabel = UILabel()
  private let forumsScroll = UIScrollView()
  private let forumsRow = UIStackView()
  private var forumsHeightConstraint: NSLayoutConstraint?
  private let tabBar = TiebaUnderlineTabBar()

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isOpaque = false
    build()
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
      UITraitDisplayScale.self,
    ]) { (view: TiebaTopicPageHeaderView, _: UITraitCollection) in
      view.applyTypographyAndTheme()
      view.heightCache = nil
      view.superview?.setNeedsLayout()
    }
    typographyObservation = TiebaPreferenceChange.observe(keys: [
      TiebaTypography.uiSizeKey,
      TiebaTypography.bodySizeKey,
      TiebaTypography.followsBodyKey,
    ]) { [weak self] in
      guard let self else { return }
      self.applyTypographyAndTheme()
      self.heightCache = nil
      self.superview?.setNeedsLayout()
    }
    applyTypographyAndTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  // MARK: 接口

  func applyPalette(_ palette: TiebaSimpleRowPalette) {
    self.palette = palette
    applyColors()
  }

  func applyModel(_ model: TiebaTopicHeaderModel) {
    self.model = model
    let title = model.topicName.trimmingCharacters(in: .whitespacesAndNewlines)
    let displayName = title.isEmpty ? "话题" : title
    nameLabel.text = displayName
    nameLabel.accessibilityLabel = displayName

    let desc = model.desc?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    descLabel.text = desc
    descLabel.isHidden = desc.isEmpty
    descLabel.accessibilityLabel = desc.isEmpty ? nil : desc

    if let discuss = model.discussNum, discuss > 0, discuss.isFinite {
      metaLabel.text = "\(TiebaForumFormat.count(discuss)) 讨论"
      metaLabel.isHidden = false
    } else {
      metaLabel.text = nil
      metaLabel.isHidden = true
    }

    let names = model.forums.map(\.name).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    if names != forumNames {
      forumNames = names
      rebuildForumChips()
    }
    forumsContainer.isHidden = names.isEmpty
    applyTypographyAndTheme()
    heightCache = nil
    setNeedsLayout()
  }

  func headerHeight(forWidth width: CGFloat) -> CGFloat {
    guard width > 0 else { return 0 }
    let category = traitCollection.preferredContentSizeCategory
    let key = "\(Int(width.rounded()))|\(category.rawValue)|\(TiebaTypography.generation)|\(model.fingerprint)|\(traitCollection.displayScale)"
    if let cache = heightCache, cache.key == key { return cache.height }
    let margin = TiebaDesignSystem.Space.m
    let padding = TiebaDesignSystem.Space.m
    let textWidth = max(width - margin * 2 - padding * 2, 1)
    nameLabel.preferredMaxLayoutWidth = textWidth
    descLabel.preferredMaxLayoutWidth = textWidth
    let target = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
    let height = ceil(
      systemLayoutSizeFitting(
        target,
        withHorizontalFittingPriority: .required,
        verticalFittingPriority: .fittingSizeLevel
      ).height
    )
    heightCache = (key, height)
    return height
  }

  // MARK: 构建

  private func build() {
    rootStack.axis = .vertical
    rootStack.alignment = .fill
    rootStack.spacing = TiebaDesignSystem.Space.ms
    rootStack.isLayoutMarginsRelativeArrangement = true
    rootStack.layoutMargins = UIEdgeInsets(
      top: TiebaDesignSystem.Space.s,
      left: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.s,
      right: TiebaDesignSystem.Space.m
    )
    rootStack.insetsLayoutMarginsFromSafeArea = false
    rootStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(rootStack)
    NSLayoutConstraint.activate([
      rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
      rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
      rootStack.topAnchor.constraint(equalTo: topAnchor),
      rootStack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    cardView.layer.cornerCurve = .continuous
    cardView.translatesAutoresizingMaskIntoConstraints = false
    cardStack.axis = .vertical
    cardStack.alignment = .fill
    cardStack.spacing = TiebaDesignSystem.Space.s
    cardStack.translatesAutoresizingMaskIntoConstraints = false
    cardView.addSubview(cardStack)
    let padding = TiebaDesignSystem.Space.m
    NSLayoutConstraint.activate([
      cardStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: padding),
      cardStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -padding),
      cardStack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: padding),
      cardStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -padding),
    ])

    nameLabel.numberOfLines = 2
    nameLabel.lineBreakMode = .byTruncatingTail
    descLabel.numberOfLines = 3
    descLabel.lineBreakMode = .byTruncatingTail
    metaLabel.numberOfLines = 0
    metaLabel.lineBreakMode = .byWordWrapping
    descLabel.setContentCompressionResistancePriority(.required, for: .vertical)
    cardStack.addArrangedSubview(nameLabel)
    cardStack.addArrangedSubview(descLabel)
    cardStack.addArrangedSubview(metaLabel)

    forumsTitleLabel.text = "相关吧"
    forumsTitleLabel.numberOfLines = 0
    forumsTitleLabel.lineBreakMode = .byWordWrapping
    forumsScroll.translatesAutoresizingMaskIntoConstraints = false
    forumsScroll.showsHorizontalScrollIndicator = false
    forumsScroll.showsVerticalScrollIndicator = false
    forumsScroll.alwaysBounceHorizontal = false
    forumsScroll.alwaysBounceVertical = false
    forumsScroll.contentInsetAdjustmentBehavior = .never
    forumsScroll.backgroundColor = .clear
    forumsRow.axis = .horizontal
    forumsRow.alignment = .center
    forumsRow.spacing = TiebaDesignSystem.Space.s
    forumsRow.translatesAutoresizingMaskIntoConstraints = false
    forumsScroll.addSubview(forumsRow)
    let rowHeight = forumsScroll.heightAnchor.constraint(equalToConstant: Self.forumRowHeight())
    forumsHeightConstraint = rowHeight
    NSLayoutConstraint.activate([
      rowHeight,
      forumsRow.leadingAnchor.constraint(equalTo: forumsScroll.contentLayoutGuide.leadingAnchor),
      forumsRow.trailingAnchor.constraint(equalTo: forumsScroll.contentLayoutGuide.trailingAnchor),
      forumsRow.topAnchor.constraint(equalTo: forumsScroll.contentLayoutGuide.topAnchor),
      forumsRow.bottomAnchor.constraint(equalTo: forumsScroll.contentLayoutGuide.bottomAnchor),
      forumsRow.heightAnchor.constraint(equalTo: forumsScroll.frameLayoutGuide.heightAnchor),
    ])
    forumsContainer.axis = .vertical
    forumsContainer.alignment = .fill
    forumsContainer.spacing = TiebaDesignSystem.Space.xs
    forumsContainer.addArrangedSubview(forumsTitleLabel)
    forumsContainer.addArrangedSubview(forumsScroll)
    forumsContainer.isHidden = true
    cardStack.addArrangedSubview(forumsContainer)

    tabBar.translatesAutoresizingMaskIntoConstraints = false
    tabBar.setItems(
      [TiebaUnderlineTabItem(id: "all", title: "全部")],
      selectedId: "all"
    )
    rootStack.addArrangedSubview(cardView)
    rootStack.addArrangedSubview(tabBar)
  }

  private static func forumRowHeight() -> CGFloat {
    let font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .medium)
    return max(44, ceil(font.lineHeight) + 14)
  }

  private func rebuildForumChips() {
    for view in forumsRow.arrangedSubviews {
      forumsRow.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
    forumChipViews.removeAll()
    for name in forumNames {
      let chip = TiebaTopicForumChip(title: name)
      chip.applyTheme(palette: palette)
      chip.onTap = { [weak self] in
        TiebaSceneHaptics.fire("press")
        self?.onAction?(.topic(.forum(name: name)), [:])
      }
      forumsRow.addArrangedSubview(chip)
      forumChipViews.append(chip)
    }
  }

  private func applyColors() {
    nameLabel.textColor = palette.base.text
    descLabel.textColor = palette.base.textSecondary
    metaLabel.textColor = palette.base.textSecondary
    forumsTitleLabel.textColor = palette.base.textSecondary
    for chip in forumChipViews {
      chip.applyTheme(palette: palette)
    }
    tabBar.applyTheme()
    applyCardSurface()
  }

  private func applyCardSurface() {
    TiebaDesignSystem.Surface.applyCard(to: cardView, theme: .current, traits: traitCollection)
  }

  private func applyTypographyAndTheme() {
    let ax = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    nameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.heading, weight: .semibold)
    nameLabel.numberOfLines = ax ? 0 : 2
    nameLabel.lineBreakMode = ax ? .byWordWrapping : .byTruncatingTail
    descLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    descLabel.numberOfLines = ax ? 0 : 3
    descLabel.lineBreakMode = ax ? .byWordWrapping : .byTruncatingTail
    metaLabel.font = TiebaFont.tabular(
      TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.footnote, weight: .regular))
    forumsTitleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .semibold)
    let height = Self.forumRowHeight()
    if let forumsHeightConstraint, abs(forumsHeightConstraint.constant - height) > 0.5 {
      forumsHeightConstraint.constant = height
    }
    for chip in forumChipViews {
      chip.applyTypography()
    }
    tabBar.refreshTypography()
    applyColors()
  }
}

// MARK: - 相关吧轻量 chip

final class TiebaTopicForumChip: UIControl {
  var onTap: (() -> Void)?

  private let titleLabel = UILabel()
  private let titleText: String
  private var currentFont: UIFont = TiebaSimpleText.font(
    size: TiebaDesignSystem.Typography.footnote, weight: .medium)

  init(title: String) {
    titleText = title
    super.init(frame: .zero)
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityLabel = title.hasSuffix("吧") ? "进入\(title)" : "进入\(title)吧"
    layer.cornerCurve = .continuous
    layer.cornerRadius = TiebaDesignSystem.Radius.micro
    backgroundColor = .tertiarySystemFill
    titleLabel.text = title
    titleLabel.textAlignment = .center
    titleLabel.numberOfLines = 1
    titleLabel.lineBreakMode = .byClipping
    titleLabel.isUserInteractionEnabled = false
    addSubview(titleLabel)
    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    applyTypography()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme(palette: TiebaSimpleRowPalette) {
    backgroundColor = .tertiarySystemFill
    titleLabel.textColor = palette.base.text
    invalidateIntrinsicContentSize()
  }

  func applyTypography() {
    currentFont = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .medium)
    titleLabel.font = currentFont
    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  override var intrinsicContentSize: CGSize {
    let textWidth = ceil((titleText as NSString).size(withAttributes: [.font: currentFont]).width)
    return CGSize(
      width: max(48, textWidth + TiebaDesignSystem.Space.m + TiebaDesignSystem.Space.s),
      height: max(32, ceil(currentFont.lineHeight) + TiebaDesignSystem.Space.s)
    )
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    titleLabel.frame = bounds.insetBy(dx: TiebaDesignSystem.Space.s, dy: 0)
  }

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    let dy = max((44 - bounds.height) / 2, 0)
    let dx = max((44 - bounds.width) / 2, 0)
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }

  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      alpha = isHighlighted ? 0.6 : 1
    }
  }

  @objc private func handleTap() {
    onTap?()
  }
}

// MARK: - 话题页加载骨架头

/// 与最终主卡 + 分段结构同形的骨架页头（主卡 bones + 48pt 分段占位）。
/// 不闪动/无无限动画；Reduce Motion 或低电量下天然静止。
final class TiebaTopicHeaderSkeletonView: UIView, TiebaKindListHeaderView {
  var onAction: ((TiebaKindListHeaderAction, [String: Any]) -> Void)?

  private let rootStack = UIStackView()
  private let cardView = UIView()
  private let cardStack = UIStackView()
  private let tabContainer = UIView()
  private var tabHeightConstraint: NSLayoutConstraint?
  private var heightCache: (key: String, height: CGFloat)?
  private var traitRegistration: UITraitChangeRegistration?
  private var typographyObservation: TiebaPreferenceObservation?

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isOpaque = false
    isAccessibilityElement = true
    accessibilityLabel = "正在加载话题"
    accessibilityTraits = .updatesFrequently
    build()
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
      UITraitDisplayScale.self,
    ]) { (view: TiebaTopicHeaderSkeletonView, _: UITraitCollection) in
      view.refreshMetrics()
    }
    typographyObservation = TiebaPreferenceChange.observe(keys: [
      TiebaTypography.uiSizeKey,
      TiebaTypography.bodySizeKey,
      TiebaTypography.followsBodyKey,
    ]) { [weak self] in
      self?.refreshMetrics()
    }
    applyPalette(.default)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyPalette(_ palette: TiebaSimpleRowPalette) {
    _ = palette
    TiebaDesignSystem.Surface.applyCard(to: cardView, theme: .current, traits: traitCollection)
    for bone in boneViews {
      bone.backgroundColor = Self.boneColor
    }
  }

  /// 字号/主题/对比度变化：同步分段高度与卡片细边，并清掉旧高度缓存。
  private func refreshMetrics() {
    let tabHeight = max(48, ceil(TiebaUnderlineTabBar.barHeight(for: traitCollection)))
    if let tabHeightConstraint, abs(tabHeightConstraint.constant - tabHeight) > 0.5 {
      tabHeightConstraint.constant = tabHeight
    }
    applyPalette(.default)
    heightCache = nil
    setNeedsLayout()
    superview?.setNeedsLayout()
  }

  func headerHeight(forWidth width: CGFloat) -> CGFloat {
    guard width > 0 else { return 0 }
    let contrast = traitCollection.accessibilityContrast == .high ? "high" : "normal"
    let key = "\(Int(width.rounded()))|\(traitCollection.preferredContentSizeCategory.rawValue)"
      + "|\(TiebaTypography.generation)|\(contrast)"
    if let cache = heightCache, cache.key == key { return cache.height }
    let target = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
    let height = ceil(
      systemLayoutSizeFitting(
        target,
        withHorizontalFittingPriority: .required,
        verticalFittingPriority: .fittingSizeLevel
      ).height
    )
    heightCache = (key, height)
    return height
  }

  private static let boneColor = UIColor.systemGray5
  private var boneViews: [UIView] = []

  private func makeBone(height: CGFloat) -> UIView {
    let view = UIView()
    view.translatesAutoresizingMaskIntoConstraints = false
    view.backgroundColor = Self.boneColor
    view.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    view.layer.cornerCurve = .continuous
    heightAnchorBones.append(view.heightAnchor.constraint(equalToConstant: height))
    boneViews.append(view)
    return view
  }

  private var heightAnchorBones: [NSLayoutConstraint] = []

  private func build() {
    rootStack.axis = .vertical
    rootStack.alignment = .fill
    rootStack.spacing = TiebaDesignSystem.Space.ms
    rootStack.isLayoutMarginsRelativeArrangement = true
    rootStack.layoutMargins = UIEdgeInsets(
      top: TiebaDesignSystem.Space.s,
      left: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.s,
      right: TiebaDesignSystem.Space.m
    )
    rootStack.insetsLayoutMarginsFromSafeArea = false
    rootStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(rootStack)
    NSLayoutConstraint.activate([
      rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
      rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
      rootStack.topAnchor.constraint(equalTo: topAnchor),
      rootStack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    cardView.translatesAutoresizingMaskIntoConstraints = false
    cardView.layer.cornerCurve = .continuous
    cardStack.axis = .vertical
    cardStack.alignment = .fill
    cardStack.spacing = TiebaDesignSystem.Space.s
    cardStack.translatesAutoresizingMaskIntoConstraints = false
    cardView.addSubview(cardStack)
    let padding = TiebaDesignSystem.Space.m
    NSLayoutConstraint.activate([
      cardStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: padding),
      cardStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -padding),
      cardStack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: padding),
      cardStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -padding),
    ])

    let nameBone = makeBone(height: 26)
    cardStack.addArrangedSubview(wrapSkeletonLine(nameBone, ratio: 0.56))

    for ratio in [CGFloat(1.0), 0.92, 0.68] {
      let line = makeBone(height: 12)
      cardStack.addArrangedSubview(wrapSkeletonLine(line, ratio: ratio))
    }
    let metaBone = makeBone(height: 12)
    cardStack.addArrangedSubview(wrapSkeletonLine(metaBone, ratio: 0.28))

    tabContainer.translatesAutoresizingMaskIntoConstraints = false
    let tabBone = makeBone(height: 14)
    let underlineBone = makeBone(height: 3)
    tabContainer.addSubview(tabBone)
    tabContainer.addSubview(underlineBone)
    let tabHeight = tabContainer.heightAnchor.constraint(
      equalToConstant: max(48, ceil(TiebaUnderlineTabBar.barHeight(for: traitCollection))))
    tabHeightConstraint = tabHeight
    NSLayoutConstraint.activate([
      tabHeight,
      // 与真实下划线分段对齐：首个「全部」文字随分段栏 16pt 内边距，指示线居中于文字下方。
      tabBone.leadingAnchor.constraint(equalTo: tabContainer.leadingAnchor, constant: 16),
      tabBone.centerYAnchor.constraint(equalTo: tabContainer.centerYAnchor),
      tabBone.widthAnchor.constraint(equalToConstant: 32),
      underlineBone.leadingAnchor.constraint(equalTo: tabContainer.leadingAnchor, constant: 20),
      underlineBone.bottomAnchor.constraint(equalTo: tabContainer.bottomAnchor, constant: -5),
      underlineBone.widthAnchor.constraint(equalToConstant: 24),
    ])
    rootStack.addArrangedSubview(cardView)
    rootStack.addArrangedSubview(tabContainer)
    NSLayoutConstraint.activate(heightAnchorBones)
  }

  private func wrapSkeletonLine(_ bone: UIView, ratio: CGFloat) -> UIView {
    let wrapper = UIView()
    wrapper.translatesAutoresizingMaskIntoConstraints = false
    wrapper.addSubview(bone)
    NSLayoutConstraint.activate([
      bone.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
      bone.topAnchor.constraint(equalTo: wrapper.topAnchor),
      bone.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
      bone.widthAnchor.constraint(equalTo: wrapper.widthAnchor, multiplier: ratio),
    ])
    return wrapper
  }
}
