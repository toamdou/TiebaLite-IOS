// 用户主页滚动头（旧实现 ProfileHeader + 页内分段栏）：
// 64 头像 + 名字/认证徽章 + @handle、关注/拉黑、简介、Meta 行（性别/UID 复制/
// IP/吧龄）、统计行（关注/粉丝可点）、贴子·回复·关注的吧分段。
//
// 走 TiebaKindListHeaderView 契约（列表只认识"高度 + 主题 + 点击外传"三件事）；
// 点击经 onAction 外传（动作 = TiebaUserProfileHeaderAction；avatar 的测量矩形
// 走 payload 字典，见协议约定）。
// 顶部让位由列表的 contentInsetTop 承担，本视图不含状态栏/导航栏留白。
import UIKit
import Nuke

/// 用户主页页头动作（原字符串动作名的类型化）。
public enum TiebaUserProfileHeaderAction {
  /// 头像：转场矩形是视图测量值，走 onAction 的 payload 字典（frameX/Y/W/H）。
  case avatar
  case follow
  case block
  case copyUid
  case social(mode: String)
  case tab(value: String)
}

private enum ProfileHeaderMetrics {
  static let paddingH: CGFloat = 16
  static let paddingBottom: CGFloat = 12
  static let avatarSize: CGFloat = 64
  static let segmentPadH: CGFloat = 10
  static let segmentPadV: CGFloat = 12
  static let segmentMinHeight: CGFloat = 48
}

public final class TiebaUserProfileHeaderView: UIView, TiebaKindListHeaderView {
  public var onAction: ((TiebaKindListHeaderAction, [String: Any]) -> Void)?

  private var spec: [String: Any] = [:]
  private var palette: TiebaSimpleRowPalette = .default
  private var heightCache: (width: CGFloat, category: UIContentSizeCategory, height: CGFloat)?
  /// trait 登记令牌（registerForTraitChanges 的返回值需持有）。
  private var traitRegistration: UITraitChangeRegistration?
  /// iPad 可读宽度列（与列表 maxContentWidth 对齐，最多 700pt 宽，内容左右各留 paddingH）。
  private let contentGuide = UILayoutGuide()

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

  /// 列宽 = 全宽减去左右 16pt，并夹到可读宽度上限内（与 Auto Layout 的 contentGuide 同源）。
  private static func contentWidth(for width: CGFloat) -> CGFloat {
    let maxColumn = TiebaLayout.maxContentWidth - ProfileHeaderMetrics.paddingH * 2
    return max(min(width - ProfileHeaderMetrics.paddingH * 2, maxColumn), 1)
  }

  /// 高度 = 内容自适应高（Auto Layout 单次测量，按宽度 + Dynamic Type 档缓存）。
  public func headerHeight(forWidth width: CGFloat) -> CGFloat {
    let category = traitCollection.preferredContentSizeCategory
    if let cache = heightCache, cache.width == width, cache.category == category {
      return cache.height
    }
    // 多行简介先钉换行宽度：拟合趟与最终布局趟宽度不一致会差一整行，而宿主会把
    // 差额当空白分给页头里的某一行（与 TiebaForumHeaderView 同款处理）。
    introLabel.preferredMaxLayoutWidth = Self.contentWidth(for: width)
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

  private let headerRow = TiebaAvatarHeaderRow(
    avatarSize: ProfileHeaderMetrics.avatarSize,
    avatarSpacing: 14,
    columnSpacing: 8
  )
  private let nameLabel = UILabel()
  private let handleLabel = UILabel()
  private let badgeRow = UIStackView()
  private let followButton = TiebaProfileActionButton()
  private let blockButton = TiebaProfileActionButton()
  /// 关注/拉黑独立成行放在标题列下方：原来和头像、名字挤在同一行，关注+拉黑两个
  /// 胶囊会吃掉近一半宽度，带认证徽章的名字只剩两三个字（用户实证截成“贴...”）。
  private let actionStack = UIStackView()
  private let introLabel = UILabel()
  private let metaRow = UIStackView()
  private let genderItem = TiebaProfileMetaItem()
  private let uidItem = TiebaProfileMetaItem()
  private let ipItem = TiebaProfileMetaItem()
  private let ageItem = TiebaProfileMetaItem()
  private let statsRow = UIStackView()
  /// 关注/粉丝/获赞：值走会滚数字的 TiebaAnimatedCountLabel（见 UI/Nodes/），
  /// 原来是 TiebaStatColumnView 的静态 UILabel —— 数字变化时是硬跳。
  private let followsStat = TiebaProfileStatView()
  private let fansStat = TiebaProfileStatView()
  private let agreeStat = TiebaProfileStatView()
  private let segment = UISegmentedControl()
  /// 标题行（名字 + 认证徽章）：常规档横排（徽章跟在名字尾巴），AX 档徽章换到
  /// 名字下方独占一行，名字吃满标题列宽度而不是被徽章挤成逐字换行。
  private var normalNameConstraints: [NSLayoutConstraint] = []
  private var axNameConstraints: [NSLayoutConstraint] = []
  private var badgeSpacingConstraint: NSLayoutConstraint?
  private var badgeEmptyHeightConstraint: NSLayoutConstraint?
  private var usesAXNameLayout = false
  /// 分段条最小高度（跟随标题字体行高；系统固有高 32pt 在 AX 档会裁字）。
  private var segmentMinHeightConstraint: NSLayoutConstraint?

  /// 段：标签给显示、值给回传（数据 tab 名，页头不许把标签当值用）。
  private var tabs: [(label: String, value: String)] = []
  /// 当前分段标题（判重：重装分段会重置选中态）。
  private var segmentTitles: [String] = []

  private func buildSubviews() {
    let titleRow = headerRow
    let titleColumn = headerRow.titleColumn
    let actionRow = headerRow.actionRow

    let nameLine = UIView()
    nameLabel.numberOfLines = 1
    nameLabel.lineBreakMode = .byTruncatingTail
    nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    nameLabel.adjustsFontForContentSizeCategory = true
    badgeRow.axis = .horizontal
    badgeRow.spacing = 8
    badgeRow.alignment = .center

    handleLabel.numberOfLines = 1
    handleLabel.lineBreakMode = .byTruncatingTail
    handleLabel.adjustsFontForContentSizeCategory = true

    titleColumn.addArrangedSubview(nameLine)
    titleColumn.addArrangedSubview(handleLabel)
    titleColumn.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    actionRow.axis = .horizontal
    actionRow.spacing = 6
    actionRow.alignment = .center
    followButton.addTarget(self, action: #selector(handleFollow), for: .touchUpInside)
    blockButton.addTarget(self, action: #selector(handleBlock), for: .touchUpInside)
    actionRow.addArrangedSubview(followButton)
    actionRow.addArrangedSubview(blockButton)
    actionRow.setContentHuggingPriority(.required, for: .horizontal)
    actionRow.setContentCompressionResistancePriority(.required, for: .horizontal)

    // 把按钮从共享的“头像+标题列+按钮列”横排里摘出来，改挂到标题列下方独立一行。
    actionRow.removeFromSuperview()
    actionStack.axis = .vertical
    actionStack.alignment = .leading
    actionStack.spacing = 0
    actionStack.isLayoutMarginsRelativeArrangement = true
    actionStack.directionalLayoutMargins = .init(top: 0, leading: 0, bottom: 0, trailing: 0)
    actionStack.addArrangedSubview(actionRow)

    introLabel.numberOfLines = 3
    introLabel.lineBreakMode = .byTruncatingTail
    introLabel.adjustsFontForContentSizeCategory = true

    metaRow.axis = .horizontal
    metaRow.spacing = 14
    metaRow.alignment = .center
    uidItem.addTarget(self, action: #selector(handleCopyUid), for: .touchUpInside)
    for item in [genderItem, uidItem, ipItem, ageItem] { metaRow.addArrangedSubview(item) }

    statsRow.axis = .horizontal
    statsRow.spacing = 20
    statsRow.alignment = .center
    followsStat.addTarget(self, action: #selector(handleOpenFollows), for: .touchUpInside)
    fansStat.addTarget(self, action: #selector(handleOpenFans), for: .touchUpInside)
    for stat in [followsStat, fansStat, agreeStat] { statsRow.addArrangedSubview(stat) }

    segment.addTarget(self, action: #selector(handleSegmentChange), for: .valueChanged)
    segment.selectedSegmentIndex = 0

    let segmentSlot = UIView()
    segmentSlot.addSubview(segment)
    segment.translatesAutoresizingMaskIntoConstraints = false

    // 页头在全屏列表顶部：顶部留白由 contentInset.top 承担。这些行是绝对约束到
    // self 锚点的，自身不参与安全区边距，但显式关掉免得将来改成边距式布局时复发
    //（与 TiebaForumHeaderView 同款根因，2026-09-18）。
    insetsLayoutMarginsFromSafeArea = false
    for subview in [titleRow, actionStack, introLabel, metaRow, statsRow, segmentSlot] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      addSubview(subview)
      subview.setContentHuggingPriority(.required, for: .vertical)
    }
    nameLabel.translatesAutoresizingMaskIntoConstraints = false
    badgeRow.translatesAutoresizingMaskIntoConstraints = false
    nameLine.addSubview(nameLabel)
    nameLine.addSubview(badgeRow)
    let emptyBadgeHeight = badgeRow.heightAnchor.constraint(equalToConstant: 0)
    badgeEmptyHeightConstraint = emptyBadgeHeight

    let pad = ProfileHeaderMetrics.paddingH
    // iPad 可读宽度：内容列（标题/简介/资料/统计/分段）最多 maxContentWidth - 2*pad，
    // 居中；窄屏（iPhone / Split View）由 999 优先级的 widthFill 撑满原布局。
    addLayoutGuide(contentGuide)
    let guideFill = contentGuide.widthAnchor.constraint(equalTo: widthAnchor, constant: -pad * 2)
    guideFill.priority = UILayoutPriority(999)
    let nameWidth = nameLine.widthAnchor.constraint(equalTo: titleColumn.widthAnchor)
    let nameLeading = nameLabel.leadingAnchor.constraint(equalTo: nameLine.leadingAnchor)
    let nameTop = nameLabel.topAnchor.constraint(equalTo: nameLine.topAnchor)
    let badgeTrailing = badgeRow.trailingAnchor.constraint(lessThanOrEqualTo: nameLine.trailingAnchor)
    let badgeTopAX = badgeRow.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 6)
    badgeSpacingConstraint = badgeTopAX
    // 常规档：名字与徽章同一横行（徽章跟在名字尾巴）。
    normalNameConstraints = [
      nameLabel.bottomAnchor.constraint(equalTo: nameLine.bottomAnchor),
      badgeRow.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 8),
      badgeRow.topAnchor.constraint(equalTo: nameLine.topAnchor),
      badgeRow.bottomAnchor.constraint(equalTo: nameLine.bottomAnchor),
      nameLine.heightAnchor.constraint(greaterThanOrEqualTo: badgeRow.heightAnchor),
    ]
    // AX 档：名字独占整行，徽章另起一行挂在名字下方。
    axNameConstraints = [
      nameLabel.trailingAnchor.constraint(equalTo: nameLine.trailingAnchor),
      badgeTopAX,
      badgeRow.leadingAnchor.constraint(equalTo: nameLine.leadingAnchor),
      badgeRow.bottomAnchor.constraint(equalTo: nameLine.bottomAnchor),
    ]
    let segmentHeight = segment.heightAnchor.constraint(greaterThanOrEqualToConstant: 32)
    segmentMinHeightConstraint = segmentHeight
    NSLayoutConstraint.activate([
      contentGuide.centerXAnchor.constraint(equalTo: centerXAnchor),
      contentGuide.topAnchor.constraint(equalTo: topAnchor),
      contentGuide.bottomAnchor.constraint(equalTo: bottomAnchor),
      contentGuide.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - pad * 2
      ),
      contentGuide.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: pad),
      contentGuide.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -pad),
      guideFill,

      titleRow.topAnchor.constraint(equalTo: topAnchor),
      titleRow.leadingAnchor.constraint(equalTo: contentGuide.leadingAnchor),
      titleRow.trailingAnchor.constraint(equalTo: contentGuide.trailingAnchor),

      nameWidth,
      nameLeading,
      // 行高必须由名字与徽章**共同**决定：原来只挂 centerY，徽章（比 22pt 名字矮）
      // 单独定行高 → 名字上下溢出，底端压到下一行的 @handle（用户实证重合）。
      nameTop,
      badgeTrailing,

      actionStack.topAnchor.constraint(equalTo: titleRow.bottomAnchor),
      actionStack.leadingAnchor.constraint(equalTo: titleRow.leadingAnchor),
      actionStack.trailingAnchor.constraint(lessThanOrEqualTo: contentGuide.trailingAnchor),

      introLabel.topAnchor.constraint(equalTo: actionStack.bottomAnchor, constant: 14),
      introLabel.leadingAnchor.constraint(equalTo: titleRow.leadingAnchor),
      introLabel.trailingAnchor.constraint(equalTo: titleRow.trailingAnchor),

      metaRow.topAnchor.constraint(equalTo: introLabel.bottomAnchor, constant: 10),
      metaRow.leadingAnchor.constraint(equalTo: titleRow.leadingAnchor),
      metaRow.trailingAnchor.constraint(lessThanOrEqualTo: titleRow.trailingAnchor),

      statsRow.topAnchor.constraint(equalTo: metaRow.bottomAnchor, constant: 14),
      statsRow.leadingAnchor.constraint(equalTo: titleRow.leadingAnchor),
      statsRow.trailingAnchor.constraint(lessThanOrEqualTo: titleRow.trailingAnchor),

      segmentSlot.topAnchor.constraint(equalTo: statsRow.bottomAnchor),
      segmentSlot.leadingAnchor.constraint(equalTo: contentGuide.leadingAnchor),
      segmentSlot.trailingAnchor.constraint(equalTo: contentGuide.trailingAnchor),
      segmentSlot.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -ProfileHeaderMetrics.paddingBottom
      ),
      segmentSlot.heightAnchor.constraint(
        greaterThanOrEqualToConstant: ProfileHeaderMetrics.segmentMinHeight
      ),
      segment.leadingAnchor.constraint(
        equalTo: segmentSlot.leadingAnchor, constant: ProfileHeaderMetrics.segmentPadH
      ),
      segment.trailingAnchor.constraint(
        equalTo: segmentSlot.trailingAnchor, constant: -ProfileHeaderMetrics.segmentPadH
      ),
      segment.topAnchor.constraint(
        equalTo: segmentSlot.topAnchor, constant: ProfileHeaderMetrics.segmentPadV
      ),
      segment.bottomAnchor.constraint(
        equalTo: segmentSlot.bottomAnchor, constant: -ProfileHeaderMetrics.segmentPadV
      ),
      segmentHeight,
    ])
    NSLayoutConstraint.activate(normalNameConstraints)

    let tap = UITapGestureRecognizer(target: self, action: #selector(handleAvatarTap))
    headerRow.avatarView.addGestureRecognizer(tap)
    headerRow.avatarView.isUserInteractionEnabled = true
    headerRow.avatarView.isAccessibilityElement = true
    headerRow.avatarView.accessibilityTraits = .button
    headerRow.avatarView.accessibilityLabel = "查看头像"
    headerRow.avatarView.accessibilityHint = "打开头像大图"
  }

  // MARK: - 数据

  /// 原地更新 spec（用户主页切 tab 时只换选中段/统计，不再销毁重建整个页头）。
  func updateSpec(_ newSpec: [String: Any]) {
    guard !TiebaKindListContentView.specEquals(spec, newSpec) else { return }
    spec = newSpec
    applySpec()
  }

  private func applySpec() {
    let text = palette.base.text
    let secondary = palette.base.textSecondary
    let tertiary = palette.base.textTertiary
    let tint = palette.base.primary
    let ax = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    if ax != usesAXNameLayout {
      usesAXNameLayout = ax
      NSLayoutConstraint.deactivate(ax ? normalNameConstraints : axNameConstraints)
      NSLayoutConstraint.activate(ax ? axNameConstraints : normalNameConstraints)
    }
    let segmentFont = TiebaSimpleText.uiFont(style: .footnote, weight: .medium)
    let segmentAttributes: [NSAttributedString.Key: Any] = [.font: segmentFont]
    segment.setTitleTextAttributes(segmentAttributes, for: .normal)
    segment.setTitleTextAttributes(segmentAttributes, for: .selected)
    segmentMinHeightConstraint?.constant = max(32, ceil(segmentFont.lineHeight) + 16)

    let name = TiebaSimpleRowParser.nonEmpty(spec["name"]) ?? ""
    let nameShow = TiebaSimpleRowParser.nonEmpty(spec["nameShow"]) ?? name
    let portrait = TiebaSimpleRowParser.string(spec["portrait"]) ?? ""
    let intro = TiebaSimpleRowParser.nonEmpty(spec["intro"]) ?? "这个人很懒，什么都没留下"
    let uidText = TiebaSimpleRowParser.string(spec["uidText"]) ?? ""
    let ip = TiebaSimpleRowParser.nonEmpty(spec["ip"]) ?? ""
    let tbAge = TiebaSimpleRowParser.nonEmpty(spec["tbAge"]) ?? ""
    let sex = Int(TiebaSimpleRowParser.double(spec["sex"]) ?? 0)
    let showsIp = (spec["showIp"] as? Bool) ?? true
    let isOwn = (spec["own"] as? Bool) ?? false
    let isLoggedIn = (spec["loggedIn"] as? Bool) ?? false
    let isFollowing = (spec["following"] as? Bool) ?? false
    let isBlocked = (spec["blocked"] as? Bool) ?? false

    nameLabel.text = nameShow.isEmpty ? "用户" : nameShow
    nameLabel.font = TiebaSimpleText.font(size: 22, weight: .heavy)
    nameLabel.numberOfLines = ax ? 0 : 2
    nameLabel.lineBreakMode = ax ? .byWordWrapping : .byTruncatingTail
    nameLabel.textColor = text
    headerRow.avatarView.accessibilityLabel = "查看\(nameShow.isEmpty ? "用户" : nameShow)的头像"
    handleLabel.text = name.isEmpty ? "贴吧UID：\(uidText)" : "@\(name)"
    handleLabel.font = TiebaSimpleText.font(size: 15, weight: .regular)
    handleLabel.numberOfLines = ax ? 0 : 1
    handleLabel.lineBreakMode = ax ? .byWordWrapping : .byTruncatingTail
    handleLabel.textColor = tertiary
    metaRow.axis = ax ? .vertical : .horizontal
    metaRow.alignment = ax ? .leading : .center
    metaRow.spacing = ax ? 4 : 14
    statsRow.axis = ax ? .vertical : .horizontal
    statsRow.alignment = ax ? .leading : .center
    statsRow.spacing = ax ? 12 : 20

    applyBadges(tint: tint)
    applyMeta(
      sex: sex, uidText: uidText, ip: showsIp ? ip : "", tbAge: tbAge,
      text: secondary, tertiary: tertiary, tint: tint
    )

    introLabel.text = intro
    introLabel.font = TiebaSimpleText.font(size: 15, weight: .regular)
    introLabel.numberOfLines = ax ? 0 : 3
    introLabel.textColor = secondary

    let showActions = isLoggedIn && !isOwn
    headerRow.actionRow.isHidden = !showActions
    actionStack.directionalLayoutMargins = .init(
      top: showActions ? 10 : 0, leading: 0, bottom: 0, trailing: 0
    )
    if showActions {
      followButton.configure(
        title: isFollowing ? "已关注" : "关注",
        systemImage: isFollowing ? "person.badge.minus" : "person.badge.plus",
        prominent: !isFollowing,
        tint: tint
      )
      blockButton.configure(
        title: isBlocked ? "已拉黑" : "拉黑",
        systemImage: "nosign",
        prominent: false,
        tint: tint
      )
    }

    // 传原始数值而不是格式化后的字符串：滚动方向要按大小判，格式化（万/k）后判不出来。
    followsStat.configure(
      value: TiebaSimpleRowParser.double(spec["concernNum"]) ?? 0,
      label: "关注", valueColor: text, labelColor: tertiary, animated: true
    )
    fansStat.configure(
      value: TiebaSimpleRowParser.double(spec["fansNum"]) ?? 0,
      label: "粉丝", valueColor: text, labelColor: tertiary, animated: true
    )
    agreeStat.configure(
      value: TiebaSimpleRowParser.double(spec["agreeNum"]) ?? 0,
      label: "获赞", valueColor: text, labelColor: tertiary, animated: true
    )

    // 分段：标签/值成对，选中项按 value 反查（下标会随过滤错位；标签与值不同名）。
    let labels = (spec["tabs"] as? [String]) ?? []
    let values = (spec["tabValues"] as? [String]) ?? []
    tabs = zip(labels, values).map { (label: $0.0, value: $0.1) }
    if tabs.map(\.label) != segmentTitles {
      segmentTitles = tabs.map(\.label)
      segment.removeAllSegments()
      for (index, tab) in tabs.enumerated() {
        segment.insertSegment(withTitle: tab.label, at: index, animated: false)
      }
    }
    if let value = TiebaSimpleRowParser.nonEmpty(spec["tabValue"]),
      let index = tabs.firstIndex(where: { $0.value == value }) {
      segment.selectedSegmentIndex = index
    }

    headerRow.avatarView.configure(
      url: portrait.isEmpty ? "" : TiebaSimpleRowParser.avatarURL(portrait)?.absoluteString ?? portrait,
      initial: nameShow.isEmpty ? "?" : String(nameShow.prefix(2))
    )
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
    badgeSpacingConstraint?.constant = hasBadges ? 6 : 0
    badgeEmptyHeightConstraint?.isActive = usesAXNameLayout && !hasBadges
  }

  private func applyMeta(
    sex: Int,
    uidText: String,
    ip: String,
    tbAge: String,
    text: UIColor,
    tertiary: UIColor,
    tint: UIColor
  ) {
    // 性别文案/配色（旧页：男 = tint，女 = danger，其余不显示）。
    switch sex {
    case 1:
      genderItem.configure(icon: "person.fill", text: "男", color: tint)
      genderItem.isHidden = false
    case 2:
      genderItem.configure(icon: "person.fill", text: "女", color: .systemPink)
      genderItem.isHidden = false
    default:
      genderItem.isHidden = true
    }
    if uidText.isEmpty {
      uidItem.isHidden = true
    } else {
      uidItem.configure(icon: "doc.on.doc", text: "UID \(uidText)", color: tertiary)
      uidItem.isHidden = false
      uidItem.accessibilityLabel = "复制贴吧UID \(uidText)"
    }
    ipItem.isHidden = ip.isEmpty
    if !ip.isEmpty { ipItem.configure(icon: "location.fill", text: "IP \(ip)", color: tertiary) }
    ageItem.isHidden = tbAge.isEmpty
    if !tbAge.isEmpty { ageItem.configure(icon: "hourglass", text: "\(tbAge)年吧龄", color: tertiary) }
  }

  // MARK: - 事件

  @objc private func handleAvatarTap() {
    TiebaSceneHaptics.fire("press")
    onAction?(.userProfile(.avatar), avatarPayload())
  }

  /// 头像窗口矩形（原生查看器转场起点；64pt 方图）：视图测量值 → payload 字典。
  private func avatarPayload() -> [String: Any] {
    let avatar = headerRow.avatarView
    let frame = avatar.convert(avatar.bounds, to: nil)
    var payload: [String: Any] = [
      "frameX": frame.minX, "frameY": frame.minY,
      "frameW": frame.width, "frameH": frame.height,
    ]
    if let image = avatar.displayedImage { payload["sourceImage"] = image }
    return payload
  }

  @objc private func handleFollow() {
    TiebaSceneHaptics.fire("press")
    onAction?(.userProfile(.follow), [:])
  }
  @objc private func handleBlock() {
    TiebaSceneHaptics.fire("destructive")
    onAction?(.userProfile(.block), [:])
  }
  @objc private func handleCopyUid() {
    TiebaSceneHaptics.fire("press")
    onAction?(.userProfile(.copyUid), [:])
  }
  @objc private func handleOpenFollows() {
    TiebaSceneHaptics.fire("press")
    onAction?(.userProfile(.social(mode: "follows")), [:])
  }
  @objc private func handleOpenFans() {
    TiebaSceneHaptics.fire("press")
    onAction?(.userProfile(.social(mode: "fans")), [:])
  }

  @objc private func handleSegmentChange() {
    TiebaSceneHaptics.fire("segment")
    let index = segment.selectedSegmentIndex
    guard index >= 0, index < tabs.count else { return }
    onAction?(.userProfile(.tab(value: tabs[index].value)), [:])
  }
}

// MARK: - 小件

/// 统计列：值 + 标签（关注 / 粉丝 / 获赞）。
/// 值走 UI/Nodes/TiebaAnimatedCountLabel（数字变化时旧数字飞出去、新数字滚进来），
/// 标签仍是静态 UILabel。排布与原 TiebaStatColumnView(.horizontal) 一致：
/// 值在左标签在右、间距 4、**基线对齐**（不是垂直居中，1pt 的差在 16/13 两种字号间看得出来）。
private final class TiebaProfileStatView: UIControl {
  private static let spacing: CGFloat = 4

  private let countLabel = TiebaAnimatedCountLabel(frame: .zero)
  private let titleLabel = UILabel()
  /// 随 Dynamic Type 档刷新（configure 里重算并写回 titleLabel）。
  private var valueFont = TiebaFont.tabular(TiebaSimpleText.font(size: 16, weight: .bold))
  private var titleFont = TiebaSimpleText.font(size: 13, weight: .medium)
  private var valueSize = CGSize.zero

  override init(frame: CGRect) {
    super.init(frame: frame)
    // 值在左、标签在右 ⇒ 值的右缘是稳定参照：数字变宽向左长，标签不被数字动画顶着走
    //（移植自上游 AnimatedCounterComponent.swift:241-248 的 anchorPoint 分支）。
    countLabel.alignment = .trailing
    titleLabel.font = titleFont
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.numberOfLines = 1
    addSubview(countLabel)
    addSubview(titleLabel)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// value 是**原始数值**（不是格式化后的字符串）：滚动方向要按大小判。
  /// 同一个数值重复下发不会播动画 —— 段没变，countLabel 自己就不动。
  func configure(value: Double, label: String, valueColor: UIColor, labelColor: UIColor, animated: Bool) {
    // 字体按当前 Dynamic Type / 界面字号现算：页头 trait 变化后 applySpec 会重调。
    valueFont = TiebaFont.tabular(TiebaSimpleText.font(size: 16, weight: .bold))
    titleFont = TiebaSimpleText.font(size: 13, weight: .medium)
    titleLabel.font = titleFont
    titleLabel.text = label
    titleLabel.textColor = labelColor

    let formatted = TiebaForumFormat.count(value)
    let attributes: [NSAttributedString.Key: Any] = [
      .font: valueFont,
      .foregroundColor: valueColor,
    ]
    // 整串格式化结果按字符切段（"1.2万" 里只有数字位会滚，"万" 是固定段）。
    let segments: [TiebaAnimatedCountLabel.Segment] = [
      .number(Int(exactly: value.rounded()) ?? 0, NSAttributedString(string: formatted, attributes: attributes))
    ]
    let layout = countLabel.update(
      size: CGSize(width: 260, height: ceil(valueFont.lineHeight)),
      segments: segments,
      transition: animated ? .animated(duration: 0.2) : .immediate
    )
    valueSize = CGSize(
      width: ceil(layout.size.width),
      height: max(ceil(layout.size.height), ceil(valueFont.lineHeight))
    )
    isAccessibilityElement = true
    accessibilityTraits = allTargets.isEmpty ? .staticText : .button
    accessibilityLabel = label
    accessibilityValue = formatted
    setNeedsLayout()
    invalidateIntrinsicContentSize()
  }

  override var intrinsicContentSize: CGSize {
    return CGSize(
      width: valueSize.width + Self.spacing + titleLabel.intrinsicContentSize.width,
      height: max(valueSize.height, ceil(titleFont.lineHeight))
    )
  }

  override func layoutSubviews() {
    super.layoutSubviews()

    // 值整体居中（两行高不一致时上下各让一半），标签按基线对齐到值的基线上。
    countLabel.frame = CGRect(
      x: 0, y: (bounds.height - valueSize.height) / 2,
      width: valueSize.width, height: valueSize.height
    )
    let titleSize = titleLabel.intrinsicContentSize
    let baseline = countLabel.frame.minY + valueFont.ascender
    titleLabel.frame = CGRect(
      x: valueSize.width + Self.spacing, y: baseline - titleFont.ascender,
      width: titleSize.width, height: ceil(titleFont.lineHeight)
    )
  }
}

/// 认证徽章（图标 + 文案，底 = 主色 12%）。
private final class TiebaProfileBadgeView: UIView {
  init(icon: String, text: String, tint: UIColor) {
    super.init(frame: .zero)
    let iconView = UIImageView(
      image: UIImage(
        systemName: icon,
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .regular)
      )
    )
    iconView.tintColor = tint
    let label = UILabel()
    label.text = text
    label.font = TiebaSimpleText.font(size: 11, weight: .semibold)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = tint
    label.numberOfLines = 1
    let stack = UIStackView(arrangedSubviews: [iconView, label])
    stack.axis = .horizontal
    stack.spacing = 4
    stack.alignment = .center
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 3),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
    ])
    backgroundColor = tint.withAlphaComponent(0.12)
    layer.cornerRadius = TiebaDesignSystem.Radius.micro
    layer.cornerCurve = .continuous
    clipsToBounds = true
    isAccessibilityElement = true
    accessibilityLabel = text
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Meta 行的一项（图标 + 13/500 文案）；UID 项可点（复制）。
private final class TiebaProfileMetaItem: UIControl {
  private let iconView = UIImageView()
  private let label = UILabel()

  override init(frame: CGRect) {
    super.init(frame: frame)
    iconView.contentMode = .scaleAspectFit
    label.numberOfLines = 1
    label.lineBreakMode = .byTruncatingTail
    label.adjustsFontForContentSizeCategory = true
    let stack = UIStackView(arrangedSubviews: [iconView, label])
    stack.axis = .horizontal
    stack.spacing = 4
    stack.alignment = .center
    stack.isUserInteractionEnabled = false
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(icon: String, text: String, color: UIColor) {
    iconView.image = UIImage(
      systemName: icon,
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .regular)
    )
    iconView.tintColor = color
    label.text = text
    label.font = TiebaSimpleText.font(size: 13, weight: .medium)
    label.textColor = color
    isAccessibilityElement = true
    accessibilityTraits = allTargets.isEmpty ? .staticText : .button
    accessibilityLabel = text
  }

  /// 复制 UID 的命中区外扩到 44pt（视觉仍是 13pt 小字行，不改布局）。
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard isUserInteractionEnabled, !allTargets.isEmpty, !isHidden, alpha > 0.01 else {
      return false
    }
    let dy = max((44 - bounds.height) / 2, 0)
    return bounds.insetBy(dx: -4, dy: -dy).contains(point)
  }
}

/// 关注 / 拉黑按钮（小尺寸胶囊；关注=Filled、已关注=Gray、拉黑=Gray）。
private final class TiebaProfileActionButton: UIButton {
  func configure(title: String, systemImage: String, prominent: Bool, tint: UIColor) {
    var config = prominent
      ? UIButton.Configuration.filled()
      : UIButton.Configuration.gray()
    config.title = title
    config.image = UIImage(
      systemName: systemImage,
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
    )
    config.imagePadding = 4
    config.buttonSize = .small
    config.cornerStyle = .capsule
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var out = incoming
      out.font = TiebaSimpleText.font(size: 13, weight: .semibold)
      return out
    }
    if prominent {
      config.baseBackgroundColor = tint
      config.baseForegroundColor = TiebaChromeTheme.onTint(for: tint)
    }
    configuration = config
    accessibilityLabel = title
  }

  /// 视觉高约 28pt（small 胶囊）：命中区上下外扩到 44pt，左右只小幅外扩
  /// （相邻按钮间距 6pt，避免互相抢触摸）。
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return false }
    let dx = min(max((44 - bounds.width) / 2, 0), 3)
    let dy = max((44 - bounds.height) / 2, 0)
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }
}
