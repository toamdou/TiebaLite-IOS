// 用户主页滚动头：资料主卡（16 圆角细边 / 头像 76 / 22 名字 + 认证徽章 / @handle /
// 简介 / 关注主按钮 / 资料详情入口 / 三列等宽统计）+ 页内下划线分段。
//
// 走 TiebaKindListHeaderView 契约（列表只认识"高度 + 主题 + 点击外传"三件事）；
// 点击经 onAction 外传（动作 = TiebaUserProfileHeaderAction；avatar 的测量矩形
// 走 payload 字典，见协议约定）。顶部让位由列表 contentInsetTop 承担。
import UIKit
import Nuke

/// 用户主页页头动作（原字符串动作名的类型化）。
public enum TiebaUserProfileHeaderAction {
  /// 头像：转场矩形是视图测量值，走 onAction 的 payload 字典（frameX/Y/W/H）。
  case avatar
  case follow
  case block
  case copyUid
  /// 轻量资料详情 sheet（UID / IP / 吧龄 / 性别 / 吧内名片入口）。
  case details
  case social(mode: String)
  case tab(value: String)
}

private enum ProfileHeaderMetrics {
  static let avatarSize: CGFloat = 76
  static let avatarGap: CGFloat = TiebaDesignSystem.Space.ms
  static let cardPadding: CGFloat = TiebaDesignSystem.Space.m
  static let cardToSegment: CGFloat = TiebaDesignSystem.Space.s

  /// 内容列左右内缩：唯一一层页面边距。卡片档的 16pt 外距把整张卡收进来，
  /// 卡内再留 16pt 内边距；扁平档外距 0，内边距 16pt 直接落在页面栅格上。
  static var outerInset: CGFloat {
    TiebaListAppearance.cardMarginH + cardPadding
  }
}

public final class TiebaUserProfileHeaderView: UIView, TiebaKindListHeaderView {
  public var onAction: ((TiebaKindListHeaderAction, [String: Any]) -> Void)?

  private var spec: [String: Any] = [:]
  private var palette: TiebaSimpleRowPalette = .default
  private var heightCache: (width: CGFloat, category: UIContentSizeCategory, height: CGFloat)?
  /// trait 登记令牌（registerForTraitChanges 的返回值需持有）。
  private var traitRegistration: UITraitChangeRegistration?
  /// iPad 可读宽度列（与列表 maxContentWidth 对齐，最多 700pt 宽，内容左右各留 16pt）。
  private let contentGuide = UILayoutGuide()

  /// 分段栏高度（吸顶 chrome 与自然分段同一高度，VC 阈值计算用）。
  var segmentBarHeight: CGFloat { segment.barHeight }

  public init(spec: [String: Any]) {
    self.spec = spec
    super.init(frame: .zero)
    backgroundColor = .clear
    isOpaque = false
    buildSubviews()
    applySpec()
    // Dynamic Type 换档：字体、统计数字排版与高度缓存全部失效重算（列表侧
    // 依赖 headerHeight(forWidth:) 的宿主会在 trait 后重问高度）。
    traitRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (view: TiebaUserProfileHeaderView, _: UITraitCollection) in
      view.heightCache = nil
      view.applySpec()
      view.invalidateIntrinsicContentSize()
      view.setNeedsLayout()
      view.superview?.setNeedsLayout()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  public func applyPalette(_ palette: TiebaSimpleRowPalette) {
    guard palette != self.palette else { return }
    self.palette = palette
    applySpec()
  }

  /// 内容列宽 = 可用宽减左右栅格，并夹到最大阅读列（700 列内同样扣掉栅格）。
  private static func contentWidth(for width: CGFloat) -> CGFloat {
    let inset = ProfileHeaderMetrics.outerInset
    let maxColumn = TiebaLayout.maxContentWidth - inset * 2
    return max(min(width - inset * 2, maxColumn), 1)
  }

  /// 高度 = 内容自适应高（Auto Layout 单次测量，按宽度 + Dynamic Type 档缓存）。
  public func headerHeight(forWidth width: CGFloat) -> CGFloat {
    let category = traitCollection.preferredContentSizeCategory
    if let cache = heightCache, cache.width == width, cache.category == category {
      return cache.height
    }
    let ax = category.isAccessibilityCategory
    nameLabel.numberOfLines = ax ? 0 : 3
    let contentWidth = Self.contentWidth(for: width)
    let textColumnWidth = max(
      contentWidth - ProfileHeaderMetrics.avatarSize - ProfileHeaderMetrics.avatarGap, 1)
    introLabel.preferredMaxLayoutWidth = textColumnWidth
    nameLabel.preferredMaxLayoutWidth = textColumnWidth
    handleLabel.preferredMaxLayoutWidth = textColumnWidth
    let target = CGSize(width: max(width, 1), height: UIView.layoutFittingCompressedSize.height)
    let size = systemLayoutSizeFitting(
      target,
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    )
    let height = ceil(size.height)
    heightCache = (width, category, height)
    return height
  }

  // MARK: - 子视图

  private let cardView = TiebaProfileCardView(surface: .primary, followsListAppearance: true)
  private let avatarView = TiebaForumAvatarView(size: ProfileHeaderMetrics.avatarSize)
  private let infoColumn = UIStackView()
  private let nameLine = UIView()
  private let nameLabel = UILabel()
  private let badgeRow = UIStackView()
  private let handleLabel = UILabel()
  private let introLabel = UILabel()
  private let followButton = TiebaProfilePressButton(type: .system)
  private let detailsControl = UIControl()
  private let detailsLabel = UILabel()
  private let detailsChevron = UIImageView()
  private let statsRow = UIStackView()
  private let followsStat = TiebaProfileStatColumn()
  private let fansStat = TiebaProfileStatColumn()
  private let agreeStat = TiebaProfileStatColumn()
  private let segmentSlot = UIView()
  let segment = TiebaProfileUnderlineSegmentedControl(items: [] as [TiebaProfileUnderlineSegmentedControl.Item])
  private let segmentHairline = TiebaProfileHairlineView()

  private var cardStack = UIStackView()
  private let sectionHairline = TiebaProfileHairlineView()

  /// 标题行（名字 + 认证徽章）：常规档横排（徽章跟在名字尾巴），AX 档徽章换到
  /// 名字下方独占一行，名字吃满标题列宽度而不是被徽章挤成逐字换行。
  private var normalNameConstraints: [NSLayoutConstraint] = []
  private var axNameConstraints: [NSLayoutConstraint] = []
  private var badgeSpacingConstraint: NSLayoutConstraint?
  private var badgeEmptyHeightConstraint: NSLayoutConstraint?
  private var usesAXNameLayout = false
  private lazy var contentOuterLeading = contentGuide.leadingAnchor.constraint(
    greaterThanOrEqualTo: leadingAnchor, constant: ProfileHeaderMetrics.outerInset)
  private lazy var contentOuterTrailing = contentGuide.trailingAnchor.constraint(
    lessThanOrEqualTo: trailingAnchor, constant: -ProfileHeaderMetrics.outerInset)
  private lazy var contentMaxWidth = contentGuide.widthAnchor.constraint(
    lessThanOrEqualToConstant:
      TiebaLayout.maxContentWidth - ProfileHeaderMetrics.outerInset * 2)
  private lazy var contentFillWidth: NSLayoutConstraint = {
    let constraint = contentGuide.widthAnchor.constraint(
      equalTo: widthAnchor, constant: -ProfileHeaderMetrics.outerInset * 2)
    constraint.priority = UILayoutPriority(999)
    return constraint
  }()

  /// 段：标签给显示、值给回传（数据 tab 名，页头不许把标签当值用）。
  private var tabs: [(label: String, value: String)] = []

  private func buildSubviews() {
    insetsLayoutMarginsFromSafeArea = false
    addLayoutGuide(contentGuide)

    // —— 资料主卡 ——
    cardView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(cardView)

    avatarView.translatesAutoresizingMaskIntoConstraints = false
    avatarView.setContentHuggingPriority(.required, for: .horizontal)
    avatarView.setContentCompressionResistancePriority(.required, for: .horizontal)
    let avatarTap = UITapGestureRecognizer(target: self, action: #selector(handleAvatarTap))
    avatarView.addGestureRecognizer(avatarTap)
    avatarView.isUserInteractionEnabled = true
    avatarView.isAccessibilityElement = true
    avatarView.accessibilityTraits = .button
    avatarView.accessibilityHint = "打开头像大图"

    nameLabel.numberOfLines = 3
    nameLabel.lineBreakMode = .byTruncatingTail
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    nameLabel.translatesAutoresizingMaskIntoConstraints = false

    badgeRow.axis = .horizontal
    badgeRow.spacing = TiebaDesignSystem.Space.s
    badgeRow.alignment = .center
    badgeRow.translatesAutoresizingMaskIntoConstraints = false
    badgeRow.setContentHuggingPriority(.required, for: .horizontal)
    badgeRow.setContentCompressionResistancePriority(.required, for: .horizontal)

    nameLine.translatesAutoresizingMaskIntoConstraints = false
    nameLine.addSubview(nameLabel)
    nameLine.addSubview(badgeRow)

    handleLabel.numberOfLines = 1
    handleLabel.lineBreakMode = .byTruncatingTail
    handleLabel.adjustsFontForContentSizeCategory = true
    handleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    introLabel.numberOfLines = 3
    introLabel.lineBreakMode = .byTruncatingTail
    introLabel.adjustsFontForContentSizeCategory = true
    introLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    infoColumn.axis = .vertical
    infoColumn.alignment = .fill
    infoColumn.spacing = TiebaDesignSystem.Space.xs
    infoColumn.translatesAutoresizingMaskIntoConstraints = false
    infoColumn.addArrangedSubview(nameLine)
    infoColumn.addArrangedSubview(handleLabel)
    infoColumn.setCustomSpacing(TiebaDesignSystem.Space.s, after: handleLabel)
    infoColumn.addArrangedSubview(introLabel)

    let topRow = UIStackView(arrangedSubviews: [avatarView, infoColumn])
    topRow.axis = .horizontal
    topRow.alignment = .top
    topRow.spacing = ProfileHeaderMetrics.avatarGap
    topRow.translatesAutoresizingMaskIntoConstraints = false

    // 关注主按钮（唯一主要操作）。
    followButton.translatesAutoresizingMaskIntoConstraints = false
    followButton.addTarget(self, action: #selector(handleFollow), for: .touchUpInside)
    followButton.heightAnchor.constraint(
      greaterThanOrEqualToConstant: TiebaProfileMetrics.minTapHeight
    ).isActive = true

    // 资料详情入口。
    detailsControl.translatesAutoresizingMaskIntoConstraints = false
    detailsControl.isAccessibilityElement = true
    detailsControl.accessibilityTraits = .button
    detailsControl.accessibilityLabel = "资料详情"
    detailsControl.addTarget(self, action: #selector(handleDetails), for: .touchUpInside)
    detailsLabel.translatesAutoresizingMaskIntoConstraints = false
    detailsLabel.text = "资料详情"
    detailsLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    detailsLabel.adjustsFontForContentSizeCategory = true
    detailsLabel.textColor = .label
    detailsLabel.numberOfLines = 1
    detailsLabel.isUserInteractionEnabled = false
    detailsChevron.translatesAutoresizingMaskIntoConstraints = false
    detailsChevron.image = UIImage(
      systemName: "chevron.right",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
    detailsChevron.tintColor = TiebaSelectionTone.tertiaryText
    detailsChevron.contentMode = .center
    detailsChevron.setContentHuggingPriority(.required, for: .horizontal)
    detailsChevron.isUserInteractionEnabled = false
    detailsControl.addSubview(detailsLabel)
    detailsControl.addSubview(detailsChevron)
    NSLayoutConstraint.activate([
      detailsControl.heightAnchor.constraint(
        greaterThanOrEqualToConstant: TiebaProfileMetrics.minTapHeight),
      detailsLabel.leadingAnchor.constraint(equalTo: detailsControl.leadingAnchor),
      detailsLabel.centerYAnchor.constraint(equalTo: detailsControl.centerYAnchor),
      detailsLabel.topAnchor.constraint(
        greaterThanOrEqualTo: detailsControl.topAnchor, constant: TiebaDesignSystem.Space.xs),
      detailsChevron.leadingAnchor.constraint(
        greaterThanOrEqualTo: detailsLabel.trailingAnchor, constant: TiebaDesignSystem.Space.s),
      detailsChevron.trailingAnchor.constraint(equalTo: detailsControl.trailingAnchor),
      detailsChevron.centerYAnchor.constraint(equalTo: detailsControl.centerYAnchor),
    ])

    statsRow.axis = .horizontal
    statsRow.alignment = .fill
    statsRow.distribution = .fillEqually
    statsRow.spacing = 0
    statsRow.translatesAutoresizingMaskIntoConstraints = false
    followsStat.addTarget(self, action: #selector(handleOpenFollows), for: .touchUpInside)
    fansStat.addTarget(self, action: #selector(handleOpenFans), for: .touchUpInside)
    for stat in [followsStat, fansStat, agreeStat] {
      statsRow.addArrangedSubview(stat)
    }

    cardStack.axis = .vertical
    cardStack.alignment = .fill
    cardStack.spacing = TiebaDesignSystem.Space.ms
    cardStack.translatesAutoresizingMaskIntoConstraints = false
    cardStack.addArrangedSubview(topRow)
    cardStack.addArrangedSubview(followButton)
    cardStack.addArrangedSubview(detailsControl)
    cardStack.addArrangedSubview(sectionHairline)
    cardStack.addArrangedSubview(statsRow)
    cardStack.setCustomSpacing(TiebaDesignSystem.Space.s, after: topRow)
    cardStack.setCustomSpacing(TiebaDesignSystem.Space.xs, after: followButton)
    cardStack.setCustomSpacing(TiebaDesignSystem.Space.xs, after: detailsControl)
    cardStack.setCustomSpacing(TiebaDesignSystem.Space.ms, after: sectionHairline)
    cardView.addSubview(cardStack)

    // —— 自然分段栏（与主卡同一左右边缘）——
    segment.translatesAutoresizingMaskIntoConstraints = false
    segmentSlot.translatesAutoresizingMaskIntoConstraints = false
    segmentHairline.translatesAutoresizingMaskIntoConstraints = false
    segmentSlot.addSubview(segment)
    segmentSlot.addSubview(segmentHairline)
    addSubview(segmentSlot)

    // 标题行：常规横排 / AX 竖排（徽章另起一行）。
    normalNameConstraints = [
      nameLabel.topAnchor.constraint(equalTo: nameLine.topAnchor),
      nameLabel.bottomAnchor.constraint(equalTo: nameLine.bottomAnchor),
      nameLabel.leadingAnchor.constraint(equalTo: nameLine.leadingAnchor),
      badgeRow.leadingAnchor.constraint(
        equalTo: nameLabel.trailingAnchor, constant: TiebaDesignSystem.Space.s),
      badgeRow.trailingAnchor.constraint(lessThanOrEqualTo: nameLine.trailingAnchor),
      badgeRow.topAnchor.constraint(greaterThanOrEqualTo: nameLine.topAnchor),
      badgeRow.bottomAnchor.constraint(lessThanOrEqualTo: nameLine.bottomAnchor),
      badgeRow.centerYAnchor.constraint(equalTo: nameLine.centerYAnchor),
      nameLine.heightAnchor.constraint(greaterThanOrEqualTo: badgeRow.heightAnchor),
    ]
    let badgeBelow = badgeRow.topAnchor.constraint(
      equalTo: nameLabel.bottomAnchor, constant: TiebaDesignSystem.Space.xs)
    badgeSpacingConstraint = badgeBelow
    let emptyBadgeHeight = badgeRow.heightAnchor.constraint(equalToConstant: 0)
    badgeEmptyHeightConstraint = emptyBadgeHeight
    axNameConstraints = [
      nameLabel.topAnchor.constraint(equalTo: nameLine.topAnchor),
      nameLabel.leadingAnchor.constraint(equalTo: nameLine.leadingAnchor),
      nameLabel.trailingAnchor.constraint(equalTo: nameLine.trailingAnchor),
      badgeBelow,
      badgeRow.leadingAnchor.constraint(equalTo: nameLine.leadingAnchor),
      badgeRow.trailingAnchor.constraint(lessThanOrEqualTo: nameLine.trailingAnchor),
      badgeRow.bottomAnchor.constraint(equalTo: nameLine.bottomAnchor),
    ]
    NSLayoutConstraint.activate(normalNameConstraints)

    NSLayoutConstraint.activate([
      contentGuide.centerXAnchor.constraint(equalTo: centerXAnchor),
      contentGuide.topAnchor.constraint(equalTo: topAnchor),
      contentGuide.bottomAnchor.constraint(equalTo: bottomAnchor),
      contentOuterLeading,
      contentOuterTrailing,
      contentMaxWidth,
      contentFillWidth,

      // 卡片围绕内容列向外扩一层 cardPadding：扁平档外距 0（卡=页面底），
      // 卡片档外距 16；卡内 padding 与内容列对齐，不再叠出 32pt。
      cardView.topAnchor.constraint(equalTo: topAnchor),
      cardView.leadingAnchor.constraint(
        equalTo: contentGuide.leadingAnchor, constant: -ProfileHeaderMetrics.cardPadding),
      cardView.trailingAnchor.constraint(
        equalTo: contentGuide.trailingAnchor, constant: ProfileHeaderMetrics.cardPadding),

      cardStack.leadingAnchor.constraint(equalTo: contentGuide.leadingAnchor),
      cardStack.trailingAnchor.constraint(equalTo: contentGuide.trailingAnchor),
      cardStack.topAnchor.constraint(
        equalTo: cardView.topAnchor, constant: ProfileHeaderMetrics.cardPadding),
      cardStack.bottomAnchor.constraint(
        equalTo: cardView.bottomAnchor, constant: -ProfileHeaderMetrics.cardPadding),

      statsRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 56),

      segmentSlot.topAnchor.constraint(
        equalTo: cardView.bottomAnchor, constant: ProfileHeaderMetrics.cardToSegment),
      segmentSlot.leadingAnchor.constraint(equalTo: contentGuide.leadingAnchor),
      segmentSlot.trailingAnchor.constraint(equalTo: contentGuide.trailingAnchor),
      segmentSlot.bottomAnchor.constraint(equalTo: bottomAnchor),
      segmentSlot.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),

      segment.leadingAnchor.constraint(equalTo: segmentSlot.leadingAnchor),
      segment.trailingAnchor.constraint(equalTo: segmentSlot.trailingAnchor),
      segment.topAnchor.constraint(equalTo: segmentSlot.topAnchor),
      segment.bottomAnchor.constraint(equalTo: segmentSlot.bottomAnchor),

      segmentHairline.leadingAnchor.constraint(equalTo: segmentSlot.leadingAnchor),
      segmentHairline.trailingAnchor.constraint(equalTo: segmentSlot.trailingAnchor),
      segmentHairline.bottomAnchor.constraint(equalTo: segmentSlot.bottomAnchor),
    ])
    segment.onSelect = { [weak self] index in
      guard let self, self.tabs.indices.contains(index) else { return }
      TiebaSceneHaptics.fire("segment")
      self.onAction?(.userProfile(.tab(value: self.tabs[index].value)), [:])
    }
  }

  // MARK: - 数据

  /// 原地更新 spec（用户主页切 tab 时只换选中段/统计，不再销毁重建整个页头）。
  func updateSpec(_ newSpec: [String: Any]) {
    guard !TiebaKindListContentView.specEquals(spec, newSpec) else { return }
    spec = newSpec
    applySpec()
  }

  private func updateGridMetrics() {
    let inset = ProfileHeaderMetrics.outerInset
    contentOuterLeading.constant = inset
    contentOuterTrailing.constant = -inset
    contentMaxWidth.constant = TiebaLayout.maxContentWidth - inset * 2
    contentFillWidth.constant = -inset * 2
  }

  private func applySpec() {
    let ax = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    if ax != usesAXNameLayout {
      usesAXNameLayout = ax
      NSLayoutConstraint.deactivate(ax ? normalNameConstraints : axNameConstraints)
      NSLayoutConstraint.activate(ax ? axNameConstraints : normalNameConstraints)
    }
    let theme = TiebaChromeTheme.current
    let text = theme.labelColor
    let secondary = TiebaSelectionTone.secondaryText
    let tertiary = TiebaSelectionTone.tertiaryText

    updateGridMetrics()
    cardView.applyTheme()
    sectionHairline.applyTheme()
    segmentHairline.applyTheme()

    let name = TiebaSimpleRowParser.nonEmpty(spec["name"]) ?? ""
    let nameShow = TiebaSimpleRowParser.nonEmpty(spec["nameShow"]) ?? name
    let portrait = TiebaSimpleRowParser.string(spec["portrait"]) ?? ""
    let intro = TiebaSimpleRowParser.nonEmpty(spec["intro"]) ?? "这个人很懒，什么都没留下"
    let uidText = TiebaSimpleRowParser.string(spec["uidText"]) ?? ""
    let tbAge = TiebaSimpleRowParser.nonEmpty(spec["tbAge"]) ?? ""
    let sex = TiebaNumericSafety.int(spec["sex"])
    let showsIp = (spec["showIp"] as? Bool) ?? true
    let ip = showsIp ? (TiebaSimpleRowParser.nonEmpty(spec["ip"]) ?? "") : ""
    let isOwn = (spec["own"] as? Bool) ?? false
    let isFollowing = (spec["following"] as? Bool) ?? false
    let isBlocked = (spec["blocked"] as? Bool) ?? false

    let displayName = nameShow.isEmpty ? "用户" : nameShow
    nameLabel.text = displayName
    nameLabel.font = TiebaSimpleText.font(size: 26, weight: .semibold)
    nameLabel.accessibilityTraits.insert(.header)
    nameLabel.numberOfLines = ax ? 0 : 3
    nameLabel.lineBreakMode = ax ? .byWordWrapping : .byTruncatingTail
    nameLabel.textColor = text
    avatarView.accessibilityLabel = "查看\(displayName)的头像"
    avatarView.configure(
      url: portrait.isEmpty ? "" : TiebaSimpleRowParser.avatarURL(portrait)?.absoluteString ?? portrait,
      initial: displayName.isEmpty ? "?" : String(displayName.prefix(2))
    )

    handleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    if !name.isEmpty {
      handleLabel.text = "@\(name)"
    } else if !uidText.isEmpty {
      handleLabel.text = "贴吧UID：\(uidText)"
    } else {
      handleLabel.text = nil
    }
    handleLabel.numberOfLines = ax ? 0 : 1
    handleLabel.lineBreakMode = ax ? .byWordWrapping : .byTruncatingTail
    handleLabel.textColor = tertiary
    handleLabel.isHidden = handleLabel.text == nil

    badgeRow.axis = ax ? .vertical : .horizontal
    badgeRow.alignment = ax ? .leading : .center
    applyBadges(tint: theme.tint)

    introLabel.text = intro
    introLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    introLabel.numberOfLines = ax ? 0 : 3
    introLabel.lineBreakMode = ax ? .byWordWrapping : .byTruncatingTail
    introLabel.textColor = secondary

    detailsLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    detailsLabel.textColor = text
    detailsChevron.tintColor = tertiary

    // 关注主按钮：未关注 = 品牌填充；已关注 = 中性描边；本人主页不出现。
    let showsFollow = !isOwn
    followButton.isHidden = !showsFollow
    if showsFollow {
      TiebaProfileButtons.configure(
        followButton,
        title: isFollowing ? "已关注" : "关注",
        systemImage: nil,
        style: isFollowing ? .secondary : .primary,
        theme: theme
      )
      followButton.accessibilityLabel = isFollowing ? "已关注，点按取消关注" : "关注该用户"
      followButton.accessibilityValue = isFollowing ? "已关注" : "未关注"
    }
    // 拉黑状态保留在 spec 中（详情 sheet / 更多菜单读取 isBlocked 状态），页头不再放拉黑按钮。
    _ = isBlocked

    let labels = (spec["tabs"] as? [String]) ?? []
    let values = (spec["tabValues"] as? [String]) ?? []
    let newTabs = zip(labels, values).map { (label: $0.0, value: $0.1) }
    tabs = newTabs
    let items = newTabs.map { TiebaProfileUnderlineSegmentedControl.Item(title: $0.label, value: $0.value) }
    let activeValue = TiebaSimpleRowParser.nonEmpty(spec["tabValue"])
    segment.setItems(items, selectedValue: activeValue, animated: false)
    segment.applyTheme()
    segment.isHidden = items.isEmpty
    segmentHairline.isHidden = items.isEmpty

    // 统计三列（单色系）：等宽、值 17 semibold 等宽数字、标签 12 弱文字。
    followsStat.configure(
      value: TiebaSimpleRowParser.double(spec["concernNum"]) ?? 0,
      title: "关注",
      valueColor: text,
      titleColor: tertiary,
      interactive: true
    )
    fansStat.configure(
      value: TiebaSimpleRowParser.double(spec["fansNum"]) ?? 0,
      title: "粉丝",
      valueColor: text,
      titleColor: tertiary,
      interactive: true
    )
    agreeStat.configure(
      value: TiebaSimpleRowParser.double(spec["agreeNum"]) ?? 0,
      title: "获赞",
      valueColor: text,
      titleColor: tertiary,
      interactive: false
    )

    // 详情入口摘要（仅用于无障碍提示；视觉保持克制单行）。
    var detailParts: [String] = []
    if !uidText.isEmpty { detailParts.append("UID \(uidText)") }
    if !ip.isEmpty { detailParts.append("IP \(ip)") }
    if !tbAge.isEmpty { detailParts.append("吧龄 \(tbAge)年") }
    if sex == 1 { detailParts.append("男") } else if sex == 2 { detailParts.append("女") }
    detailsControl.accessibilityValue = detailParts.isEmpty ? nil : detailParts.joined(separator: "，")

    heightCache = nil
    setNeedsLayout()
  }

  private func applyBadges(tint: UIColor) {
    let bazhu = TiebaSimpleRowParser.nonEmpty(spec["bazhuDesc"])
    let god = TiebaSimpleRowParser.nonEmpty(spec["godField"])
    for view in badgeRow.arrangedSubviews {
      badgeRow.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
    if let bazhu {
      badgeRow.addArrangedSubview(TiebaProfileBadgeView(icon: "checkmark.seal.fill", text: bazhu, tint: tint))
    }
    if let god {
      badgeRow.addArrangedSubview(TiebaProfileBadgeView(icon: "rosette", text: god, tint: tint))
    }
    let hasBadges = !badgeRow.arrangedSubviews.isEmpty
    badgeRow.isHidden = !hasBadges
    badgeSpacingConstraint?.constant = hasBadges ? TiebaDesignSystem.Space.xs : 0
    badgeEmptyHeightConstraint?.isActive = usesAXNameLayout && !hasBadges
  }

  // MARK: - 事件

  @objc private func handleAvatarTap() {
    TiebaSceneHaptics.fire("press")
    onAction?(.userProfile(.avatar), avatarPayload())
  }

  /// 头像窗口矩形（原生查看器转场起点）：视图测量值 → payload 字典。
  private func avatarPayload() -> [String: Any] {
    let frame = avatarView.convert(avatarView.bounds, to: nil)
    var payload: [String: Any] = [
      "frameX": frame.minX, "frameY": frame.minY,
      "frameW": frame.width, "frameH": frame.height,
    ]
    if let image = avatarView.displayedImage { payload["sourceImage"] = image }
    return payload
  }

  @objc private func handleFollow() {
    TiebaSceneHaptics.fire("press")
    onAction?(.userProfile(.follow), [:])
  }

  @objc private func handleDetails() {
    TiebaSceneHaptics.fire("press")
    onAction?(.userProfile(.details), [:])
  }

  @objc private func handleOpenFollows() {
    TiebaSceneHaptics.fire("press")
    onAction?(.userProfile(.social(mode: "follows")), [:])
  }

  @objc private func handleOpenFans() {
    TiebaSceneHaptics.fire("press")
    onAction?(.userProfile(.social(mode: "fans")), [:])
  }
}

// MARK: - 小件

/// 统计列：值 17 semibold 等宽数字 + 标签 12 弱文字（竖排，整列可点 48pt+）。
private final class TiebaProfileStatColumn: UIControl {
  private let valueLabel = UILabel()
  private let titleLabel = UILabel()
  private let stack = UIStackView()
  private var interactive = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear
    valueLabel.textAlignment = .center
    valueLabel.adjustsFontForContentSizeCategory = true
    valueLabel.numberOfLines = 0
    valueLabel.lineBreakMode = .byCharWrapping
    valueLabel.setContentCompressionResistancePriority(.required, for: .vertical)
    titleLabel.textAlignment = .center
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = TiebaDesignSystem.Space.xs
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.isUserInteractionEnabled = false
    stack.addArrangedSubview(valueLabel)
    stack.addArrangedSubview(titleLabel)
    addSubview(stack)
    NSLayoutConstraint.activate([
      heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.xs),
      stack.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.xs),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(
    value: Double,
    title: String,
    valueColor: UIColor,
    titleColor: UIColor,
    interactive: Bool
  ) {
    self.interactive = interactive
    let formatted = TiebaForumFormat.count(value)
    valueLabel.text = formatted
    let base = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold)
    valueLabel.font = TiebaFont.tabular(base)
    valueLabel.textColor = valueColor
    titleLabel.text = title
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular)
    titleLabel.textColor = titleColor
    isUserInteractionEnabled = interactive
    isAccessibilityElement = true
    accessibilityLabel = title
    accessibilityValue = formatted
    accessibilityTraits = interactive ? .button : .staticText
  }

  override var isHighlighted: Bool {
    didSet {
      guard interactive, oldValue != isHighlighted else { return }
      alpha = isHighlighted ? 0.55 : 1
    }
  }
}

/// 认证徽章（图标 + 文案，底 = 主色 12%，6 圆角）。
private final class TiebaProfileBadgeView: UIView {
  init(icon: String, text: String, tint: UIColor) {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    let iconView = UIImageView(
      image: UIImage(
        systemName: icon,
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .regular)
      )
    )
    iconView.tintColor = tint
    iconView.setContentHuggingPriority(.required, for: .horizontal)
    let label = UILabel()
    label.text = text
    label.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.caption, weight: .semibold)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = tint
    label.numberOfLines = 0
    label.lineBreakMode = .byWordWrapping
    let stack = UIStackView(arrangedSubviews: [iconView, label])
    stack.axis = .horizontal
    stack.spacing = TiebaDesignSystem.Space.xs
    stack.alignment = .center
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.s),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.s),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.xs),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
    ])
    backgroundColor = tint.withAlphaComponent(0.12)
    layer.cornerRadius = TiebaDesignSystem.Radius.micro
    layer.cornerCurve = .continuous
    clipsToBounds = true
    setContentHuggingPriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .horizontal)
    isAccessibilityElement = true
    accessibilityLabel = text
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
