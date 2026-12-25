// 吧页滚动头（旧实现页头双组件的原生等价）：
// 吧名片卡片 + 热门/最新/精品分段 + 最新排序行 / 精品分类行，整体挂在列表的
// top boundary 上随列表滚动。交互经 onAction 外传（动作 = TiebaForumHeaderAction，
// 列表发 headerAction 事件；avatar 的测量矩形走 payload，见协议约定）。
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

/// 吧页头几何常量（style.txt：44 圆角 12 吧徽、20pt 吧名、16pt 栅格、30pt 按钮视觉高）。
enum TiebaForumHeaderMetrics {
  static let avatarSize: CGFloat = 44
  static let horizontalInset: CGFloat = 16
  /// 与吸顶板块栏同宽同边距：左右各 12pt（宽屏同列居中）。
  static let cardInset: CGFloat = 12
  /// 与默认板块栏胶囊（46pt 高）一致的圆角半径。
  static let cardCornerRadius: CGFloat = 23
  /// 关注/签到按钮视觉高（命中区由 TiebaForumHeaderActionButton 外扩到 44）。
  static let actionButtonHeight: CGFloat = 30
}

/// 页头动作按钮：视觉 30pt、命中区外扩到 44pt（style.txt：视觉高 30、hitTest 44）。
/// point(inside:) 只影响命中判定，不改变 frame/布局，栈里仍是 30pt 的视觉行。
private final class TiebaForumHeaderActionButton: UIButton {
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    let dy = max((44 - bounds.height) / 2, 0)
    let dx = max((44 - bounds.width) / 2, 0) * 0.3
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }
}

final class TiebaForumHeaderView: UIView, TiebaKindListHeaderView {
  var onAction: ((TiebaKindListHeaderAction, [String: Any]) -> Void)?

  private var spec: [String: Any] = [:]
  private var palette: TiebaSimpleRowPalette = .default
  private var heightCache: (width: CGFloat, category: UIContentSizeCategory, height: CGFloat)?
  /// 已写入按钮配置的胶囊字体（Dynamic Type/界面字号不变时不重写 5 个按钮配置）。
  private var appliedCapsuleFont: UIFont?
  /// 排序菜单只依赖 sortType：相同值复用同一个 UIMenu，避免每次 updateHeader 重建。
  private var appliedSortMenuType: Int?
  /// 上次写入的卡片 bounds（阴影路径只随尺寸重算，滚动/主题刷新不重建）。
  private var shadowPathBounds: CGRect = .zero
  /// trait 登记令牌（registerForTraitChanges 的返回值需持有）。
  private var traitRegistration: UITraitChangeRegistration?

  // 吧名片（头像 + 标题列 + 关注/签到按钮行 = 与用户主页共用的行几何）
  private let root = UIStackView()
  private let card = UIView()
  /// 吧头顶部极克制漫射氛围光（单层静态 CAGradientLayer，零实时模糊耗电）。
  private let ambientGlowLayer = CAGradientLayer()
  private let cardStack = UIStackView()
  private let headerRow = TiebaAvatarHeaderRow(
    avatarSize: TiebaForumHeaderMetrics.avatarSize,
    avatarSpacing: 10,
    columnSpacing: 12,
    titleSpacing: 2
  )
  /// 页头底部 1px 发际线（通栏；flat 档分隔头部与列表，不再用卡片阴影分层）。
  private let hairline = UIView()
  private let nameLabel = UILabel()
  private let levelBadge = TiebaMemberBadgeLabel()
  private let metaLabel = UILabel()
  private let metaRow = UIStackView()
  private let followButton = TiebaForumHeaderActionButton(type: .system)
  private let followedChip = TiebaForumHeaderActionButton(type: .system)
  private let signButton = TiebaForumHeaderActionButton(type: .system)
  private let signedChip = TiebaForumHeaderActionButton(type: .system)
  private let levelRow = UIStackView()
  private let levelTrack = UIView()
  private let levelFill = UIView()
  private let levelLabel = UILabel()
  private let introLabel = UILabel()
  private let introWrap = UIView()
  // 分段 + 排序/分类行
  /// 分段 = 原生 UISegmentedControl：系统材质/圆角/命中/无障碍全部交给 UIKit，
  /// 不再自绘指示器、透明轨道或 44pt 命中层。选中项由 spec["tab"] 驱动，
  /// 用户切换走 valueChanged → onAction(.forum(.segment))。
  private let segment = UISegmentedControl(items: ["热门", "最新", "精品"])
  /// 分段行容器：只负责 44pt 行高与 16pt 通栏栅格，视觉完全由系统控件承担。
  private let segmentRow = UIView()
  private let axActionStack = UIStackView()
  private let sortRow = UIStackView()
  private let sortSpacer = UIView()
  private let sortButton = UIButton(type: .system)
  private let classifyRow = UIStackView()
  private let classifyChip = UIButton(type: .system)
  private let classifyButton = UIButton(type: .system)
  private let classifySpacer = UIView()
  /// 进度条填充宽约束（按比例；数据变化时重建）。
  private var levelFillWidth: NSLayoutConstraint?
  private var axMetaWidthConstraint: NSLayoutConstraint?
  /// 分段控件与分段行最小高度（AX 档随字号行高增长，避免标题被系统 32pt 固有高裁切）。
  private var segmentHeightConstraint: NSLayoutConstraint?
  private var segmentRowHeightConstraint: NSLayoutConstraint?

  private var avatar: TiebaForumAvatarView { headerRow.avatarView }
  private var titleColumn: UIStackView { headerRow.titleColumn }
  private var buttonRow: UIStackView { headerRow.actionRow }

  init(spec: [String: Any]) {
    self.spec = spec
    super.init(frame: .zero)
    backgroundColor = .clear
    isOpaque = false
    build()
    applySpec()
    // Dynamic Type 换档 / 深浅 / 增强对比度：重算字体、布局与随 trait 取色的层。
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (view: TiebaForumHeaderView, _: UITraitCollection) in
      view.applySpec()
      view.invalidateIntrinsicContentSize()
      view.superview?.setNeedsLayout()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyPalette(_ palette: TiebaSimpleRowPalette) {
    guard palette != self.palette else { return }
    self.palette = palette
    applySpec()
  }

  /// 数据落地只更新字段，不换视图（关注/签到后重建会让展开中的菜单被顶掉，
  /// 也白白重跑一次 systemLayoutSizeFitting）。
  func update(spec: [String: Any]) {
    self.spec = spec
    applySpec()
  }

  /// 卡片内文本可用宽 = 页头宽 − 卡片左右外边距 12pt → 卡片内 16pt 内边距。
  private static func textWidth(forHeaderWidth width: CGFloat) -> CGFloat {
    max(
      width
        - TiebaForumHeaderMetrics.cardInset * 2
        - TiebaForumHeaderMetrics.horizontalInset * 2,
      1
    )
  }

  /// 页头高 = 该宽度下的自适应内容高（缓存；宽度或 Dynamic Type 档变化即失效）。
  func headerHeight(forWidth width: CGFloat) -> CGFloat {
    let category = traitCollection.preferredContentSizeCategory
    if let cache = heightCache, cache.width == width, cache.category == category {
      return cache.height
    }
    // 多行标签先钉换行宽度再拟合：拟合趟与最终布局趟的换行宽度不一致时会差一整行
    //（全仓不设 preferredMaxLayoutWidth 时这是默认状态），而宿主会把差额当空白
    // 分给页头里的某一行（用户 2026-09-17 报"按钮/进度条上下很多空白"）。
    introLabel.preferredMaxLayoutWidth = Self.textWidth(forHeaderWidth: width)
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
    root.axis = .vertical
    root.spacing = 0
    root.isLayoutMarginsRelativeArrangement = true
    // 与吸顶板块栏同宽同边距的悬浮圆角卡片（左右 12pt、圆角 23pt、同款柔和阴影），
    // 避免吧名背景通栏直角、下方板块栏却是内缩胶囊的割裂感。
    root.layoutMargins = UIEdgeInsets(
      top: 8,
      left: TiebaForumHeaderMetrics.cardInset,
      bottom: 8,
      right: TiebaForumHeaderMetrics.cardInset
    )
    // 关键：页头挂在全屏列表顶部，"安全区顶部"那段空白由 contentInset.top 承担。
    // 不关这个开关，栈的 layoutMargins.top(0) 会被自动抬进安全区（实测 +59pt），
    // 测量趟与布局趟拿到的安全区不同就出现幻影高度差——差额被 .fill 栈分给某一行，
    // 表现成"排序按钮/等级进度条上下多出一片空白"（用户 2026-09-18 报）。
    root.insetsLayoutMarginsFromSafeArea = false
    root.translatesAutoresizingMaskIntoConstraints = false
    addSubview(root)
    NSLayoutConstraint.activate([
      root.leadingAnchor.constraint(equalTo: leadingAnchor),
      root.trailingAnchor.constraint(equalTo: trailingAnchor),
      root.topAnchor.constraint(equalTo: topAnchor),
      root.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    // ── 吧名片：内缩悬浮圆角卡片（与板块栏同圆角/同边距/同阴影语言） ──
    card.backgroundColor = TiebaAccessibleColors.elevatedSurface
    card.layer.cornerRadius = TiebaForumHeaderMetrics.cardCornerRadius
    card.layer.cornerCurve = .continuous
    card.layer.masksToBounds = false
    ambientGlowLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
    ambientGlowLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
    ambientGlowLayer.cornerRadius = TiebaForumHeaderMetrics.cardCornerRadius
    ambientGlowLayer.cornerCurve = .continuous
    ambientGlowLayer.masksToBounds = true
    card.layer.insertSublayer(ambientGlowLayer, at: 0)
    cardStack.axis = .vertical
    cardStack.spacing = 0
    cardStack.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(cardStack)
    NSLayoutConstraint.activate([
      cardStack.leadingAnchor.constraint(
        equalTo: card.leadingAnchor,
        constant: TiebaForumHeaderMetrics.horizontalInset
      ),
      cardStack.trailingAnchor.constraint(
        equalTo: card.trailingAnchor,
        constant: -TiebaForumHeaderMetrics.horizontalInset
      ),
      cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
      cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
    ])
    root.addArrangedSubview(card)
    root.setCustomSpacing(8, after: card)

    // 圆角悬浮卡片已有阴影分层，不再叠加通栏发际线（通栏线会切出直角割裂圆角）。
    hairline.isUserInteractionEnabled = false
    hairline.isHidden = true
    hairline.backgroundColor = palette.base.separator
    addSubview(hairline)

    avatar.isUserInteractionEnabled = true
    avatar.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleAvatarTap)))
    avatar.setContentHuggingPriority(.required, for: .horizontal)
    avatar.setContentCompressionResistancePriority(.required, for: .horizontal)

    titleColumn.isUserInteractionEnabled = true
    titleColumn.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleCardTap)))
    nameLabel.font = TiebaSimpleText.font(size: 20, weight: .bold)
    nameLabel.numberOfLines = 1
    nameLabel.lineBreakMode = .byTruncatingTail
    metaLabel.font = TiebaSimpleText.font(size: 13, weight: .medium)
    metaLabel.numberOfLines = 1
    metaLabel.lineBreakMode = .byTruncatingTail
    levelBadge.font = TiebaSimpleText.font(size: 11, weight: .heavy)
    levelBadge.contentInsets = UIEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)
    levelBadge.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    levelBadge.layer.cornerCurve = .continuous
    levelBadge.clipsToBounds = true
    levelBadge.setContentHuggingPriority(.required, for: .horizontal)
    levelBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
    metaRow.addArrangedSubview(levelBadge)
    metaRow.addArrangedSubview(metaLabel)
    metaRow.axis = .horizontal
    metaRow.spacing = 6
    metaRow.alignment = .center
    titleColumn.addArrangedSubview(nameLabel)
    titleColumn.addArrangedSubview(metaRow)

    configureCapsuleButton(followButton, style: .prominent)
    configureCapsuleButton(followedChip, style: .quiet)
    configureCapsuleButton(signButton, style: .quiet)
    configureCapsuleButton(signedChip, style: .quiet)
    // 「已关注」可点 = 取消关注（走同一个 .follow 动作，页面按 card.isLike 分派；
    // 用户报的"点已关注无法取消关注"就是这里原先被禁用且没挂 action）。
    // 「已签到」保持不可点：签到是单向的，没有可撤销的动作。
    signedChip.isUserInteractionEnabled = false
    followButton.addAction(
      UIAction { [weak self] _ in self?.onAction?(.forum(.follow), [:]) },
      for: .touchUpInside
    )
    followedChip.addAction(
      UIAction { [weak self] _ in self?.onAction?(.forum(.follow), [:]) },
      for: .touchUpInside
    )
    signButton.addAction(
      UIAction { [weak self] _ in self?.onAction?(.forum(.sign), [:]) },
      for: .touchUpInside
    )
    for button in [followButton, followedChip, signButton, signedChip] {
      button.heightAnchor.constraint(
        greaterThanOrEqualToConstant: TiebaForumHeaderMetrics.actionButtonHeight
      ).isActive = true
      buttonRow.addArrangedSubview(button)
    }

    cardStack.addArrangedSubview(headerRow)
    axActionStack.axis = .vertical
    axActionStack.alignment = .fill
    axActionStack.spacing = 8
    axActionStack.isHidden = true
    cardStack.addArrangedSubview(axActionStack)
    cardStack.setCustomSpacing(6, after: headerRow)
    cardStack.setCustomSpacing(8, after: axActionStack)

    // 等级进度：4pt 极简胶囊条（圆角 2pt，levelFill 严格在轨道内不再开容器离屏裁切）。
    levelTrack.layer.cornerRadius = 2.5
    levelTrack.layer.cornerCurve = .continuous
    levelTrack.clipsToBounds = false
    levelFill.layer.cornerRadius = 2.5
    levelFill.layer.cornerCurve = .continuous
    // 等宽数字：先走 TiebaSimpleText（应用内界面字号×Dynamic Type），再换 tabular。
    levelLabel.font = TiebaFont.tabular(TiebaSimpleText.font(size: 11, weight: .semibold))
    levelLabel.adjustsFontForContentSizeCategory = true
    levelLabel.setContentHuggingPriority(.required, for: .horizontal)
    levelLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    levelFill.translatesAutoresizingMaskIntoConstraints = false
    levelTrack.addSubview(levelFill)
    NSLayoutConstraint.activate([
      levelTrack.heightAnchor.constraint(equalToConstant: 5),
      levelFill.heightAnchor.constraint(equalToConstant: 5),
      levelFill.leadingAnchor.constraint(equalTo: levelTrack.leadingAnchor),
      levelFill.topAnchor.constraint(equalTo: levelTrack.topAnchor),
    ])
    levelRow.axis = .horizontal
    levelRow.spacing = 10
    levelRow.alignment = .center
    levelRow.addArrangedSubview(levelTrack)
    levelRow.addArrangedSubview(levelLabel)
    levelRow.isLayoutMarginsRelativeArrangement = true
    levelRow.layoutMargins = UIEdgeInsets(top: 6, left: 0, bottom: 0, right: 0)
    levelRow.insetsLayoutMarginsFromSafeArea = false
    cardStack.addArrangedSubview(levelRow)

    introLabel.font = TiebaSimpleText.font(size: 13, weight: .regular)
    introLabel.numberOfLines = 1
    introLabel.lineBreakMode = .byTruncatingTail
    introLabel.translatesAutoresizingMaskIntoConstraints = false
    introWrap.addSubview(introLabel)
    NSLayoutConstraint.activate([
      introLabel.leadingAnchor.constraint(equalTo: introWrap.leadingAnchor),
      introLabel.trailingAnchor.constraint(equalTo: introWrap.trailingAnchor),
      introLabel.topAnchor.constraint(equalTo: introWrap.topAnchor, constant: 6),
      introLabel.bottomAnchor.constraint(equalTo: introWrap.bottomAnchor),
    ])
    cardStack.addArrangedSubview(introWrap)

    // ── 分段（原生 UISegmentedControl）──
    segment.selectedSegmentIndex = 0
    // 无障碍：分段控件自身可访问，补一句领域标签，VoiceOver 读「帖子分类，热门」。
    segment.accessibilityLabel = "帖子分类"
    segment.addTarget(self, action: #selector(handleSegmentChanged), for: .valueChanged)
    // 系统控件自带材质/圆角/命中区/无障碍；行容器只撑 44pt 行高与 16pt 通栏栅格。
    segment.translatesAutoresizingMaskIntoConstraints = false
    segmentRow.translatesAutoresizingMaskIntoConstraints = false
    segmentRow.addSubview(segment)
    let segmentMinHeight = segment.heightAnchor.constraint(greaterThanOrEqualToConstant: 32)
    segmentHeightConstraint = segmentMinHeight
    let segmentRowMinHeight = segmentRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
    segmentRowHeightConstraint = segmentRowMinHeight
    NSLayoutConstraint.activate([
      segment.leadingAnchor.constraint(equalTo: segmentRow.leadingAnchor, constant: 16),
      segment.trailingAnchor.constraint(equalTo: segmentRow.trailingAnchor, constant: -16),
      segment.centerYAnchor.constraint(equalTo: segmentRow.centerYAnchor),
      segmentMinHeight,
      segmentRowMinHeight,
    ])
    root.addArrangedSubview(segmentRow)
    root.setCustomSpacing(4, after: segmentRow)

    // ── 排序行（最新 tab；UIMenu 走系统菜单）──
    var sortConfig = UIButton.Configuration.plain()
    sortConfig.image = UIImage(systemName: "arrow.up.arrow.down")
    sortConfig.imagePadding = 6
    sortConfig.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0)
    // 标题恒单行（SDK：非 WordWrapping/CharWrapping 的模式会把标题限制成单行）。
    // 万一真被挤到放不下，宁可截断也不换行——「按回/复时间」两行是错的样子。
    sortConfig.titleLineBreakMode = .byTruncatingTail
    sortButton.configuration = sortConfig
    sortButton.contentHorizontalAlignment = .leading
    sortButton.showsMenuAsPrimaryAction = true
    sortButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    sortRow.axis = .horizontal
    sortRow.alignment = .center
    sortSpacer.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
    sortSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    sortRow.addArrangedSubview(sortButton)
    sortRow.addArrangedSubview(sortSpacer)
    root.addArrangedSubview(sortRow)
    root.setCustomSpacing(2, after: sortRow)

    // ── 分类行（精品 tab）──
    classifyChip.addAction(UIAction { [weak self] _ in
      TiebaSceneHaptics.fire("press")
      self?.onAction?(.forum(.clearClassify), [:])
    }, for: .touchUpInside)
    var classifyConfig = UIButton.Configuration.plain()
    classifyConfig.image = UIImage(systemName: "line.3.horizontal.decrease.circle")
    classifyConfig.imagePadding = 4
    classifyConfig.cornerStyle = .capsule
    classifyConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var out = incoming
      out.font = TiebaSimpleText.font(size: 13, weight: .medium)
      return out
    }
    classifyButton.configuration = classifyConfig
    classifyButton.contentHorizontalAlignment = .leading
    classifyButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    classifyChip.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    classifyButton.addAction(UIAction { [weak self] _ in
      TiebaSceneHaptics.fire("sheet-present")
      self?.onAction?(.forum(.classifyPicker), [:])
    }, for: .touchUpInside)
    classifyRow.axis = .horizontal
    classifyRow.alignment = .center
    classifySpacer.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
    classifySpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    classifyRow.addArrangedSubview(classifyChip)
    classifyRow.addArrangedSubview(classifySpacer)
    classifyRow.addArrangedSubview(classifyButton)
    root.addArrangedSubview(classifyRow)

    // 液态按压反馈：药丸（关注/已关注/签到/分类）与分段在按下瞬间轻微收窄、松手回弹，
    // 与动态流卡片/帖子行同一套（TiebaLiquidAnimation.press）；滚动惯性中不动
    // （TiebaMotionWiring.isPressFeedbackAnimated 统一闸门）。
    for control in [
      followButton, followedChip, signButton, signedChip,
      classifyChip, classifyButton, sortButton, segment,
    ] {
      wirePressFeedback(control)
    }

    // 兜底吸收器：万一单元格高比内容自然高多出一点（测量口径/缓存不同步），
    // 这点高度落在这里（hugging 1 < 各行的 250），不会被栈分给排序行/等级行——
    // 那两行是 center 对齐的单子控件行，一被拉伸就是"控件上下对称的空白"。
    let tailSpacer = UIView()
    tailSpacer.setContentHuggingPriority(UILayoutPriority(1), for: .vertical)
    root.addArrangedSubview(tailSpacer)
  }

  /// 行内撑开用（横向 stack 里吸收剩余宽度的空视图）。
  /// 横向吸收器：把行的富余宽度全吃掉，让前面的控件保持自然宽。hugging 压到 1
  /// （同下方 tailSpacer 的纵向口径）——默认 .defaultLow(250) 与 UIButton 自身的
  /// hugging 同值，栈的分配就成了并列优先级的模糊局，按钮可能被压窄；而
  /// UIButton.Configuration 的 titleLineBreakMode 默认是 WordWrapping（SDK 原文：
  /// "WordWrapping and CharWrapping both allow for multi-line text"）⇒ 一被压窄
  /// 就换行，中文就是"按回 / 复时间"（用户 2026-09-18 报）。
  private enum CapsuleStyle {
    case prominent
    case tinted
    case quiet
  }

  private func configureCapsuleButton(_ button: UIButton, style: CapsuleStyle) {
    var config: UIButton.Configuration
    if #available(iOS 26.0, *) {
      switch style {
      case .prominent: config = .prominentGlass()
      case .tinted: config = .glass()
      case .quiet: config = .glass()
      }
    } else {
      switch style {
      case .prominent: config = .filled()
      case .tinted: config = .tinted()
      case .quiet: config = .gray()
      }
    }
    config.cornerStyle = .capsule
    // 视觉高 30：文字行高约 18 + 上下 5 → 28~30；命中区由子类外扩到 44。
    config.contentInsets = NSDirectionalEdgeInsets(
      top: 5, leading: style == .quiet ? 10 : 14, bottom: 5, trailing: style == .quiet ? 10 : 14
    )
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var out = incoming
      out.font = TiebaSimpleText.font(size: 13, weight: .semibold)
      return out
    }
    config.titleLineBreakMode = .byTruncatingTail
    button.configuration = config
  }

  // MARK: - spec → 视图

  private func applySpec() {
    applyAccessibleLayout()
    let cardSpec = spec["card"] as? [String: Any] ?? [:]
    let tab = Int(TiebaSimpleRowParser.double(spec["tab"]) ?? 0)
    let loggedIn = TiebaSimpleRowParser.bool(spec["loggedIn"]) ?? false
    let isLike = TiebaSimpleRowParser.bool(cardSpec["isLike"]) ?? false
    let isSigned = TiebaSimpleRowParser.bool(cardSpec["isSignIn"]) ?? false
    let contSignNum = Int(TiebaSimpleRowParser.double(cardSpec["contSignNum"]) ?? 0)
    let levelId = Int(TiebaSimpleRowParser.double(cardSpec["levelId"]) ?? 0)
    let curScore = Int(TiebaSimpleRowParser.double(cardSpec["curScore"]) ?? 0)
    let levelupScore = Int(TiebaSimpleRowParser.double(cardSpec["levelupScore"]) ?? 0)
    // F-A：服务端下发板块生效时，分段/排序/分类三行由吸顶板块栏接管，
    // 页头只留吧名片（JXPagingView 的 pin section header 承载板块胶囊）。
    let hidesBoardRows = TiebaSimpleRowParser.bool(spec["hideBoardRows"]) ?? false

    // 悬浮圆角卡片：底色/圆角/描边/阴影与吸顶板块栏保持同一套悬浮语言。
    card.backgroundColor = TiebaAccessibleColors.elevatedSurface
    card.layer.cornerRadius = TiebaForumHeaderMetrics.cardCornerRadius
    card.layer.cornerCurve = .continuous
    card.layer.masksToBounds = false
    let dark = traitCollection.userInterfaceStyle == .dark
    let scale = max(traitCollection.displayScale, 1)
    card.layer.borderWidth = 1 / scale
    card.layer.borderColor = (
      dark
        ? UIColor.white.withAlphaComponent(0.10)
        : UIColor.black.withAlphaComponent(0.055)
    ).cgColor
    card.layer.shadowColor = UIColor.black.cgColor
    card.layer.shadowOpacity = dark ? 0.34 : 0.09
    card.layer.shadowRadius = 14
    card.layer.shadowOffset = CGSize(width: 0, height: 4)
    let glowAlpha: CGFloat = dark ? 0.09 : 0.055
    ambientGlowLayer.colors = [
      palette.base.primary.withAlphaComponent(glowAlpha).cgColor,
      palette.base.primary.withAlphaComponent(0.0).cgColor,
    ]
    ambientGlowLayer.cornerRadius = TiebaForumHeaderMetrics.cardCornerRadius
    ambientGlowLayer.cornerCurve = .continuous
    ambientGlowLayer.masksToBounds = true
    ambientGlowLayer.frame = CGRect(
      x: 0,
      y: 0,
      width: card.bounds.width,
      height: min(card.bounds.height, 96)
    )
    hairline.backgroundColor = palette.base.separator
    let forumName = TiebaSimpleRowParser.nonEmpty(cardSpec["name"])
      ?? TiebaSimpleRowParser.string(spec["forumName"])
      ?? ""
    nameLabel.text = forumName.isEmpty ? "" : "\(forumName)吧"
    nameLabel.textColor = palette.base.text
    avatar.accessibilityLabel = "查看\(forumName)吧头像"
    // 分段 = 原生 UISegmentedControl：外观/选中态交给系统（跟随 tint 与深浅色），
    // 不再清背景图、不再自绘 tint 胶囊或指示器。
    metaLabel.textColor = TiebaAccessibleColors.metadata
    metaLabel.text = "会员 \(TiebaForumFormat.count(Int(TiebaSimpleRowParser.double(cardSpec["memberCount"]) ?? 0))) · 帖子 \(TiebaForumFormat.count(Int(TiebaSimpleRowParser.double(cardSpec["threadCount"]) ?? 0)))"
    avatar.configure(url: TiebaSimpleRowParser.string(cardSpec["avatar"]) ?? "", initial: forumName)

    // 等级徽标：登录 + 已关注 + 有等级才显示（旧页 showLevel 判据）
    let levelColor = levelId > 0 ? TiebaPostRowLayout.levelColor(levelId) : nil
    let showsLevel = loggedIn && isLike && levelColor != nil
    levelBadge.isHidden = !showsLevel
    if let levelColor, showsLevel {
      levelBadge.text = "Lv.\(levelId)"
      // 等级色只做小面积 tint 底；文字走 label，保证小字 4.5:1。
      let badgeAlpha: CGFloat = traitCollection.accessibilityContrast == .high ? 0.28 : 0.16
      levelBadge.textColor = palette.base.text
      levelBadge.backgroundColor = levelColor.withAlphaComponent(badgeAlpha)
    }

    // 关注 / 已关注 + 签到 / 已签到
    followButton.isHidden = isLike
    followedChip.isHidden = !isLike
    signButton.isHidden = !isLike || isSigned
    signedChip.isHidden = !isLike || !isSigned
    var followConfig = followButton.configuration
    followConfig?.title = "关注"
    followConfig?.image = UIImage(
      systemName: "plus",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)
    )
    followConfig?.imagePadding = 4
    // 主操作跟随 Tieba 品牌色；前景色由相对亮度决定（浅 tint 上白字对比不足时切近黑），
    // 页面大面积仍是系统白，不铺蓝灰。
    followConfig?.baseBackgroundColor = palette.base.primary
    followConfig?.baseForegroundColor = TiebaChromeTheme.onTint(for: palette.base.primary)
    followButton.configuration = followConfig
    followButton.accessibilityLabel = "关注\(forumName)吧"
    var followedConfig = followedChip.configuration
    followedConfig?.title = "已关注"
    followedConfig?.baseBackgroundColor = palette.base.primary.withAlphaComponent(0.12)
    followedConfig?.baseForegroundColor = TiebaAccessibleColors.metadata
    followedChip.configuration = followedConfig
    followedChip.accessibilityLabel = "取消关注\(forumName)吧"
    var signConfig = signButton.configuration
    signConfig?.title = "签到"
    // 关注是唯一主操作；签到用中性次级底，不再叠一块蓝色 tint。
    signConfig?.baseBackgroundColor = palette.base.primary.withAlphaComponent(0.10)
    signConfig?.baseForegroundColor = TiebaAccessibleColors.metadata
    signButton.configuration = signConfig
    signButton.accessibilityLabel = "签到"
    var signedConfig = signedChip.configuration
    signedConfig?.title = contSignNum > 0 ? "已签到 \(contSignNum)天" : "已签到"
    signedConfig?.baseBackgroundColor = palette.base.primary.withAlphaComponent(0.10)
    signedConfig?.baseForegroundColor = TiebaAccessibleColors.metadata
    signedChip.configuration = signedConfig
    signedChip.accessibilityLabel = "已签到"
    signedChip.accessibilityValue = contSignNum > 0 ? "连续\(contSignNum)天" : nil

    levelRow.isHidden = !showsLevel
    if showsLevel {
      let hasProgress = levelupScore > 0
      levelTrack.isHidden = !hasProgress
      levelLabel.text = hasProgress
        ? "\(min(curScore, levelupScore))/\(levelupScore)"
        : "经验 \(curScore)"
      levelLabel.textColor = TiebaAccessibleColors.metadata
      levelTrack.backgroundColor = palette.surfaceSecondary
      levelFillWidth?.isActive = false
      levelFillWidth = levelFill.widthAnchor.constraint(
        equalTo: levelTrack.widthAnchor,
        multiplier: hasProgress
          ? min(max(Double(curScore) / Double(levelupScore), 0.0001), 1)
          : 0.0001
      )
      levelFillWidth?.isActive = true
      levelFill.backgroundColor = levelColor
    }

    let intro = TiebaSimpleRowParser.string(cardSpec["intro"]) ?? ""
    introWrap.isHidden = intro.isEmpty
    introLabel.text = intro
    introLabel.textColor = TiebaAccessibleColors.metadata

    // 数据驱动（刷新/切排序都会带 tab 回来）：直接同步系统控件选中项（不触发回调）。
    let selectedTab = max(0, min(tab, segment.numberOfSegments - 1))
    segment.selectedSegmentIndex = selectedTab
    segmentRow.isHidden = hidesBoardRows
    sortRow.isHidden = hidesBoardRows || tab != 1
    classifyRow.isHidden = hidesBoardRows || tab != 2
    if tab == 1 {
      let sortType = Int(TiebaSimpleRowParser.double(spec["sortType"]) ?? 0)
      var config = sortButton.configuration
      config?.title = sortType == 1 ? "按发帖时间" : "按回复时间"
      config?.baseForegroundColor = palette.base.text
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
    if tab == 2 {
      let label = TiebaSimpleRowParser.nonEmpty(spec["classifyLabel"]) ?? ""
      var chipConfig = UIButton.Configuration.gray()
      chipConfig.title = label
      chipConfig.image = UIImage(systemName: "xmark")
      chipConfig.imagePlacement = .trailing
      chipConfig.imagePadding = 6
      chipConfig.cornerStyle = .capsule
      chipConfig.buttonSize = .small
      // 同排序按钮：分类名也不许换行（默认 WordWrapping，被挤就折行）。
      chipConfig.titleLineBreakMode = .byTruncatingTail
      chipConfig.baseForegroundColor = palette.base.text
      chipConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
        var out = incoming
        out.font = TiebaSimpleText.font(size: 13, weight: .semibold)
        return out
      }
      classifyChip.configuration = chipConfig
      classifyChip.isHidden = label.isEmpty
      classifyChip.accessibilityLabel = label.isEmpty ? nil : "清除分类"
      classifyButton.isHidden = !(TiebaSimpleRowParser.bool(spec["hasClassifies"]) ?? false)
      classifyButton.accessibilityLabel = "选择分类"
      var config = classifyButton.configuration
      config?.title = "分类"
      config?.baseForegroundColor = palette.base.text
      classifyButton.configuration = config
    }
    // applyAccessibleLayout() 开头已清 heightCache/失效尺寸与布局，此处不重复触发。
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    // 氛围光宽度跟随卡片实际尺寸：init 里 applySpec 时 bounds 还是零，
    // 旋转 / 分屏改宽也不会重新 applySpec，不在这里更新就会停在 0 或旧宽度。
    if card.bounds.width > 1, card.bounds != shadowPathBounds {
      shadowPathBounds = card.bounds
      ambientGlowLayer.frame = CGRect(
        x: 0,
        y: 0,
        width: card.bounds.width,
        height: min(card.bounds.height, 96)
      )
      card.layer.shadowPath = UIBezierPath(
        roundedRect: card.bounds,
        cornerRadius: TiebaForumHeaderMetrics.cardCornerRadius
      ).cgPath
    }
    // 旧通栏发际线已停用（保持隐藏，不参与布局/绘制）。
    hairline.frame = .zero
  }

  private func applyAccessibleLayout() {
    let ax = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    nameLabel.font = TiebaSimpleText.font(size: 20, weight: .bold)
    metaLabel.font = TiebaSimpleText.font(size: 13, weight: .medium)
    introLabel.font = TiebaSimpleText.font(size: 13, weight: .regular)
    levelBadge.font = TiebaSimpleText.font(size: 11, weight: .heavy)
    levelLabel.font = TiebaFont.tabular(TiebaSimpleText.font(size: 11, weight: .semibold))
    nameLabel.numberOfLines = ax ? 0 : 1
    metaLabel.numberOfLines = ax ? 0 : 1
    introLabel.numberOfLines = ax ? 0 : 1
    nameLabel.lineBreakMode = ax ? .byWordWrapping : .byTruncatingTail
    metaLabel.lineBreakMode = ax ? .byWordWrapping : .byTruncatingTail
    introLabel.lineBreakMode = ax ? .byWordWrapping : .byTruncatingTail
    metaRow.axis = ax ? .vertical : .horizontal
    metaRow.alignment = ax ? .leading : .center
    metaRow.spacing = ax ? 4 : 6
    if axMetaWidthConstraint == nil {
      axMetaWidthConstraint = metaLabel.widthAnchor.constraint(equalTo: titleColumn.widthAnchor)
    }
    axMetaWidthConstraint?.isActive = ax
    levelRow.axis = ax ? .vertical : .horizontal
    levelRow.alignment = ax ? .fill : .center
    levelRow.spacing = ax ? 4 : 10
    sortRow.axis = ax ? .vertical : .horizontal
    sortRow.alignment = ax ? .fill : .center
    sortSpacer.isHidden = ax
    classifyRow.axis = ax ? .vertical : .horizontal
    classifyRow.alignment = ax ? .fill : .center
    classifySpacer.isHidden = ax
    buttonRow.isHidden = ax
    axActionStack.isHidden = ax == false
    let targetStack = ax ? axActionStack : buttonRow
    for button in [followButton, followedChip, signButton, signedChip] {
      if button.superview !== targetStack {
        button.removeFromSuperview()
        targetStack.addArrangedSubview(button)
      }
    }
    // 胶囊按钮标题字体随 Dynamic Type / 界面字号刷新（transformer 写进现有配置）；
    // 字体相同就不重写 5 个按钮配置（每次写都会触发布局/配置解析）。
    let capsuleFont = TiebaSimpleText.font(size: 13, weight: .semibold)
    if appliedCapsuleFont != capsuleFont {
      appliedCapsuleFont = capsuleFont
      let capsuleTransformer = UIConfigurationTextAttributesTransformer { incoming in
        var out = incoming
        out.font = capsuleFont
        return out
      }
      for button in [followButton, followedChip, signButton, signedChip, classifyButton] {
        button.configuration?.titleTextAttributesTransformer = capsuleTransformer
      }
    }
    // 分段控件本身即可访问（UISegmentedControl 原生支持 VoiceOver），
    // 这里刷新随 Dynamic Type 缩放的标题字体，并把控件/行最小高一起按行高抬高
    // （系统固有高固定 32pt；只放大字体不抬高度会在 AX 档把标题上下裁掉）。
    let segmentFont = TiebaSimpleText.uiFont(style: .footnote, weight: .medium)
    segment.setTitleTextAttributes([.font: segmentFont], for: .normal)
    segment.setTitleTextAttributes([.font: segmentFont], for: .selected)
    let segmentMinHeight = max(32, ceil(segmentFont.lineHeight) + 16)
    segmentHeightConstraint?.constant = segmentMinHeight
    segmentRowHeightConstraint?.constant = max(44, segmentMinHeight + 12)
    heightCache = nil
    invalidateIntrinsicContentSize()
    setNeedsLayout()
    superview?.setNeedsLayout()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    applyAccessibleLayout()
  }

  // MARK: - 液态按压反馈（药丸 / 分段）

  /// 按下收窄、松手回弹。药丸是实心胶囊、分段是系统控件，反馈直接落在控件自身；
  /// 事件面与帖子行动作按钮一致（含拖出/取消，避免按压态残留）。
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

  /// 原生分段回调：用户切换选中项 → 上抛给页面（切 tab / 加载逻辑仍在 VC）。
  @objc private func handleSegmentChanged() {
    let index = segment.selectedSegmentIndex
    guard index >= 0, index < segment.numberOfSegments else { return }
    TiebaSceneHaptics.fire("toggle")
    onAction?(.forum(.segment(index: index)), [:])
  }

  private func sortAction(title: String, value: Int, selected: Bool) -> UIAction {
    UIAction(title: title, state: selected ? .on : .off) { [weak self] _ in
      TiebaSceneHaptics.fire("toggle")
      self?.onAction?(.forum(.sort(sortType: value)), [:])
    }
  }

  @objc private func handleAvatarTap() {
    // 源图窗口矩形给查看器转场（原 frameFromPressEvent 同用途）：视图测量值，
    // 走 payload 字典（协议约定的唯一字典通路）；顺带带已加载头像位图，
    // 与圆形圆角（frame.width/2）一起免掉查看器的全窗扫描。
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
