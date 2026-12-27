// TiebaLite — 通用列表的滚动头槽位（TiebaKindListHeader）
//
// 页头 = 原生 UIView，挂在 section 的 top boundary supplementary item 上（与页脚
// 同一机制）。契约：headerHeight(forWidth:) 是"测多少画多少"的唯一来源（宽度 =
// 列表全宽；顶部内白由滚动视图的 contentInset.top 承担，页头不含它）；spec.colors 覆盖色板默认，
// 页头内点击经 onAction 外传（动作 = 各页头自己的类型化 enum，见
// TiebaKindListHeaderAction），列表统一升格为 TiebaKindListEvent.headerAction。

import UIKit
import Nuke
import NukeExtensions

// MARK: - 页头动作（各实现者自己的类型化 enum）

/// 页头动作联合：三个页头各自的 enum 包一层，列表（与事件出口）只透传、不解释。
/// 动作名与领域数据（吧名 / 分段号 / 排序值 / 模式串）全在关联值里，不再有字符串
/// 动作名与未类型化取值。
public enum TiebaKindListHeaderAction {
  case topic(TiebaTopicHeaderAction)
  case forum(TiebaForumHeaderAction)
  case userProfile(TiebaUserProfileHeaderAction)
}

/// 话题页头动作（TiebaTopicHeaderView）。
public enum TiebaTopicHeaderAction {
  /// 相关吧胶囊（name = 吧名，领域数据）。
  case forum(name: String)
}

// MARK: - 页头协议（列表只依赖这三个面）

/// 页头视图契约：列表不认识具体页头（话题页头 / 以后的分组页头），只认识
/// "能自适应高度 + 能应用主题 + 能把点击外传"这三件事。
@MainActor
public protocol TiebaKindListHeaderView: UIView {
  /// 页头内交互外传。动作 = 各页头自己的类型化 enum；payload 只承载 **视图测量几何**
  /// （avatar 动作的 frameX/Y/W/H 窗口坐标转场矩形）——它随布局现算、不是领域数据，
  /// 故保留字典、按约定键取；其余语义一律进 action 关联值，列表只透传。
  var onAction: ((TiebaKindListHeaderAction, [String: Any]) -> Void)? { get set }
  /// 主题色板（缺省值来源；spec 的 colors 子字典优先）。
  func applyPalette(_ palette: TiebaSimpleRowPalette)
  /// 指定宽度下的内容高度（纯算术 + 缓存测量；不触发布局）。
  func headerHeight(forWidth width: CGFloat) -> CGFloat
}

// MARK: - 工厂

/// `header` 入参的 spec 字典 → 页头视图。spec["kind"] 决定形状：
///   · "topic" —— 话题页头（#话题# + 讨论数 + 简介 + 相关吧胶囊）
///   · "topicCentered" —— 话题数据缺失时的精简页头（居中标题）
///   · "forum" —— 吧页滚动头（吧名片 + 分段 + 排序/分类行）
/// 未知 kind → nil（= 无页头；调用方上层类型已把它限死在联合类型里）。
@MainActor
public enum TiebaKindListHeaderFactory {
  public static func make(spec: [String: Any]) -> TiebaKindListHeaderView? {
    switch TiebaSimpleRowParser.string(spec["kind"]) {
    case "topic", "topicCentered":
      return TiebaTopicHeaderView(spec: spec)
    case "forum":
      return TiebaForumHeaderView(spec: spec)
    case "userProfile":
      return TiebaUserProfileHeaderView(spec: spec)
    default:
      return nil
    }
  }
}

// MARK: - 页头宿主（集合视图补充视图）

/// boundary supplementary item 的宿主：只做"把页头铺满单元格"这一件事
///（顶部内白不在这里——它是滚动视图的 contentInset.top，页头从内容顶开始）。
final class TiebaKindListHeaderHostView: UICollectionReusableView {
  static let reuseIdentifier = "TiebaKindListHeaderHostView"
  static let elementKind = UICollectionView.elementKindSectionHeader

  private weak var content: (any TiebaKindListHeaderView)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isOpaque = false
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  func configure(content: (any TiebaKindListHeaderView)?) {
    if self.content !== content, self.content?.superview === self {
      self.content?.removeFromSuperview()
    }
    if let content, content.superview !== self {
      addSubview(content)
    }
    self.content = content
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard let content, content.superview === self else { return }
    content.frame = bounds
  }
}

// MARK: - 话题页头

/// 话题详情页头（旧实现 listHeader 的原生等价）：
///   · 首行：40×40 圆角方框 + number 图标（warning）+ 24/800 话题名（≤2 行）
///     + 讨论数行（flame 13 error + 13/500 tabular-nums textSecondary）；
///   · 简介：14/20 textSecondary；
///   · 相关吧：13/600 标题 + 自适应换行胶囊（20 圆头像 + 13/500 吧名，半径 12，
///     底 surfaceSecondary，最大宽 180）；
///   · 底部 hairline（divider）。整块 padding 16（Spacing.lg）。
/// 精简模式（topicCentered，旧实现 simpleHeader 分支）：仅居中 20/700 标题。
public final class TiebaTopicHeaderView: UIView, TiebaKindListHeaderView {
  // MARK: 接口

  public var onAction: ((TiebaKindListHeaderAction, [String: Any]) -> Void)?

  private var spec: [String: Any] = [:]
  private var palette: TiebaSimpleRowPalette = .default
  private var planCache: (width: CGFloat, category: UIContentSizeCategory, plan: TiebaTopicHeaderPlan)?
  /// trait 登记令牌（registerForTraitChanges 的返回值需持有）。
  private var traitRegistration: UITraitChangeRegistration?

  public init(spec: [String: Any]) {
    self.spec = spec
    super.init(frame: .zero)
    backgroundColor = .clear
    isOpaque = false
    addSubview(hairlineView)
    addSubview(iconBadgeView)
    iconBadgeView.addSubview(iconView)
    addSubview(titleLabel)
    addSubview(statIconView)
    addSubview(statLabel)
    addSubview(descLabel)
    addSubview(relateTitleLabel)
    applySpec()
    // Dynamic Type 换档：标题/统计/简介/胶囊字体与帧计划全要重算（帧是手工布局）。
    traitRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (view: TiebaTopicHeaderView, _: UITraitCollection) in
      view.planCache = nil
      view.applySpec()
      view.setNeedsLayout()
      view.superview?.setNeedsLayout()
    }
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  public func applyPalette(_ palette: TiebaSimpleRowPalette) {
    guard palette != self.palette else { return }
    self.palette = palette
    applySpec()
    setNeedsLayout()
  }

  /// 页头高度：padding + 内容（与 layoutSubviews 共用 makePlan，纯算术）。
  public func headerHeight(forWidth width: CGFloat) -> CGFloat {
    makePlan(width: width).totalHeight
  }

  // MARK: 子视图

  private let hairlineView = UIView()
  private let iconBadgeView = UIView()
  private let iconView = UIImageView()
  private let titleLabel = UILabel()
  private let statIconView = UIImageView()
  private let statLabel = UILabel()
  private let descLabel = UILabel()
  private let relateTitleLabel = UILabel()
  private var chipViews: [TiebaTopicForumChipView] = []

  // MARK: 解析 / 配置

  private func applySpec() {
    let colors = TiebaTopicHeaderColors(
      spec: spec["colors"] as? [String: Any] ?? [:],
      palette: palette
    )
    let centered = TiebaSimpleRowParser.string(spec["kind"]) == "topicCentered"
    let title = TiebaSimpleRowParser.nonEmpty(spec["title"]) ?? ""
    let desc = TiebaSimpleRowParser.nonEmpty(spec["desc"])
    let discuss = TiebaSimpleRowParser.double(spec["discuss"])
    let forums = TiebaTopicHeaderForums.parse(spec["forums"])

    // 标题
    let ax = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    titleLabel.isHidden = title.isEmpty
    titleLabel.text = title
    titleLabel.textAlignment = centered ? .center : .natural
    titleLabel.numberOfLines = centered ? (ax ? 0 : 1) : (ax ? 0 : 2)
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.font = centered
      ? TiebaSimpleText.font(size: 20, weight: .bold)
      : TiebaSimpleText.font(size: 24, weight: .heavy)
    titleLabel.textColor = colors.text

    // 讨论数行
    let showsStat = !centered && discuss != nil && (discuss ?? 0) != 0
    statIconView.isHidden = !showsStat
    statLabel.isHidden = !showsStat
    if showsStat, let discuss {
      statIconView.image = UIImage(
        systemName: "flame",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .regular)
      )
      statIconView.tintColor = colors.error
      statLabel.text = "\(TiebaForumFormat.count(discuss)) 讨论"
      statLabel.font = TiebaFont.tabular(TiebaSimpleText.font(size: 13, weight: .medium))
      statLabel.adjustsFontForContentSizeCategory = true
      statLabel.textColor = colors.textSecondary
    }

    // 简介
    descLabel.isHidden = centered || desc == nil
    descLabel.text = desc
    descLabel.numberOfLines = 0
    descLabel.lineBreakMode = .byTruncatingTail
    descLabel.adjustsFontForContentSizeCategory = true
    descLabel.font = TiebaSimpleText.font(size: 14, weight: .regular)
    descLabel.textColor = colors.textSecondary

    // 相关吧
    relateTitleLabel.isHidden = centered || forums.isEmpty
    relateTitleLabel.text = "相关吧"
    relateTitleLabel.adjustsFontForContentSizeCategory = true
    relateTitleLabel.font = TiebaSimpleText.font(size: 13, weight: .semibold)
    relateTitleLabel.textColor = colors.textSecondary

    iconBadgeView.isHidden = centered
    iconBadgeView.backgroundColor = colors.iconBadgeBackground
    iconView.image = UIImage(
      systemName: "number",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)
    )
    iconView.tintColor = colors.warning

    hairlineView.backgroundColor = colors.divider
    hairlineView.isHidden = centered

    // 胶囊视图按需增删（数量通常 0…8；上限外的直接丢弃——旧实现也是全量渲染，
    // 但页头是有限集合，不做虚拟化）。
    while chipViews.count < forums.count {
      let chip = TiebaTopicForumChipView()
      chip.addTarget(self, action: #selector(handleChipTap(_:)), for: .touchUpInside)
      wirePressFeedback(chip)
      addSubview(chip)
      chipViews.append(chip)
    }
    for (index, chip) in chipViews.enumerated() {
      guard index < forums.count else {
        chip.isHidden = true
        continue
      }
      chip.isHidden = false
      chip.configure(forum: forums[index], colors: colors)
    }
    planCache = nil
    setNeedsLayout()
  }

  @objc private func handleChipTap(_ chip: TiebaTopicForumChipView) {
    guard !chip.forumName.isEmpty, let onAction else { return }
    TiebaSceneHaptics.fire("press")
    onAction(.topic(.forum(name: chip.forumName)), [:])
  }

  // MARK: - 液态按压反馈（相关吧胶囊）

  /// 按下收窄、松手回弹（与 TiebaForumHeaderView 的药丸/分段同一范式）。
  /// 胶囊是 UIControl，反馈落在控件自身的 layer.transform 上（合成层，不改布局）；
  /// 事件面含拖出/取消，避免按压态残留。是否动画由 TiebaMotionWiring 的滚动闸门
  /// 与 TiebaLiquidAnimation 内部的 Reduce Motion 兜底共同决定。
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
      control, isPressed: true, animated: TiebaMotionWiring.allowsDecorativeMotion)
  }

  @objc private func handlePressUp(_ control: UIControl) {
    TiebaLiquidAnimation.press(
      control, isPressed: false, animated: TiebaMotionWiring.allowsDecorativeMotion)
  }

  deinit {
    // Nuke 的在途请求随视图销毁自动取消（loadImage 绑定到 imageView 的生命周期）。
  }

  // MARK: 布局

  public override func layoutSubviews() {
    super.layoutSubviews()
    let plan = makePlan(width: bounds.width)
    hairlineView.isHidden = plan.hairlineFrame == nil
    hairlineView.frame = plan.hairlineFrame ?? .zero
    iconBadgeView.frame = plan.badgeFrame
    iconBadgeView.layer.cornerRadius = TiebaTopicHeaderLayout.badgeRadius
    iconBadgeView.layer.cornerCurve = .continuous
    let iconSide = TiebaTopicHeaderLayout.statIconSize
    iconView.frame = CGRect(
      x: (iconBadgeView.bounds.width - iconSide) / 2,
      y: (iconBadgeView.bounds.height - iconSide) / 2,
      width: iconSide,
      height: iconSide
    )
    titleLabel.frame = plan.titleFrame
    statIconView.frame = plan.statIconFrame ?? .zero
    statLabel.frame = plan.statLabelFrame ?? .zero
    descLabel.frame = plan.descFrame ?? .zero
    relateTitleLabel.frame = plan.relateTitleFrame ?? .zero
    for (index, chip) in chipViews.enumerated() {
      chip.frame = index < plan.chipFrames.count ? plan.chipFrames[index] : .zero
    }
  }

  /// 尺寸计划（测量与绘制共用；纯算术 + 文本测量，不写任何视图 frame）。
  private func makePlan(width: CGFloat) -> TiebaTopicHeaderPlan {
    let category = traitCollection.preferredContentSizeCategory
    if let cache = planCache, cache.width == width, cache.category == category {
      return cache.plan
    }
    let plan = TiebaTopicHeaderLayout.plan(
      width: width,
      spec: spec,
      scale: max(traitCollection.displayScale, 1),
      unlimitedTitle: category.isAccessibilityCategory
    )
    planCache = (width, category, plan)
    return plan
  }
}

// MARK: - 相关吧胶囊

private final class TiebaTopicForumChipView: UIControl {
  private let avatarView = UIImageView()
  /// 占位块 = 微光遮罩视图：微光贴着「圆 + person 图标」的轮廓走，而不是叠一条亮带
  ///（亮带盖不到 SF Symbol，裁进圆形又得 masksToBounds，见 UI/Components/TiebaShimmerMaskView）。
  private let placeholderView = TiebaShimmerMaskView(baseAlpha: 0.55, duration: 1.5)
  private let placeholderIcon = UIImageView()
  private let nameLabel = UILabel()

  private(set) var forumName = ""

  // 上次真正写入的配置：页头因等级/签到/排序等业务态刷新而反复 applySpec 时，
  // 胶囊名字/头像/配色通常完全没变，直接早退，既不重建占位也不重拉头像。
  private var hasConfigured = false
  private var configuredAvatarURL: URL?
  private var configuredSurface: UIColor?
  private var configuredTextColor: UIColor?
  private var configuredChipColor: UIColor?

  override init(frame: CGRect) {
    super.init(frame: frame)
    layer.cornerRadius = TiebaDesignSystem.Radius.media
    layer.cornerCurve = .continuous
    clipsToBounds = true

    // 占位块在下、头像图在上：图未到时露出占位（旧实现的头像兜底图标），
    // 图命中即盖住——不需要加载回调，也不存"失败"状态。
    placeholderView.contentView.clipsToBounds = true
    placeholderIcon.contentMode = .scaleAspectFit
    placeholderView.contentView.addSubview(placeholderIcon)
    addSubview(placeholderView)
    avatarView.clipsToBounds = true
    avatarView.contentMode = .scaleAspectFill
    addSubview(avatarView)
    nameLabel.numberOfLines = 1
    nameLabel.lineBreakMode = .byTruncatingTail
    nameLabel.adjustsFontForContentSizeCategory = true
    addSubview(nameLabel)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  func configure(forum: (name: String, avatar: URL?), colors: TiebaTopicHeaderColors) {
    let securedAvatar = forum.avatar.map { TiebaNuke.secureURL($0) }
    if hasConfigured,
      forumName == forum.name,
      configuredAvatarURL == securedAvatar,
      configuredSurface?.isEqual(colors.surfaceSecondary) == true,
      configuredTextColor?.isEqual(colors.text) == true,
      configuredChipColor?.isEqual(colors.chip) == true
    {
      return
    }
    let avatarChanged = !hasConfigured || configuredAvatarURL != securedAvatar
    hasConfigured = true
    configuredAvatarURL = securedAvatar
    configuredSurface = colors.surfaceSecondary
    configuredTextColor = colors.text
    configuredChipColor = colors.chip
    forumName = forum.name
    backgroundColor = colors.surfaceSecondary
    nameLabel.text = forum.name
    nameLabel.font = TiebaSimpleText.font(size: 13, weight: .medium)
    nameLabel.textColor = colors.text
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityLabel = "\(forum.name)吧"

    placeholderView.contentView.backgroundColor = colors.chip
    placeholderIcon.image = UIImage(
      systemName: "person.2.fill",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .regular)
    )
    placeholderIcon.tintColor = colors.textDisabled
    if avatarChanged {
      // 换头像/清头像先取消在途请求：否则旧请求跑完会把旧图写进隐藏或已换名的头像位。
      cancelRequest(for: avatarView)
      avatarView.image = nil
      avatarView.isHidden = securedAvatar == nil
      // 有头像要加载才扫；没有头像 URL 时占位是**静态兜底图标**（不是加载中），不扫。
      placeholderView.isSuspended = securedAvatar == nil
      if let url = securedAvatar {
        let scale = max(traitCollection.displayScale, 1)
        let side = TiebaTopicHeaderLayout.chipAvatar
        var options = ImageLoadingOptions()
        options.pipeline = TiebaNuke.pipeline
        options.transition = nil
        options.isProgressiveRenderingEnabled = false
        options.processors = [
          TiebaNuke.resizeProcessor(
            targetPixelSize: CGSize(width: side * scale, height: side * scale)),
        ]
        // 图落地即停微光（占位已被盖住，不停就是白烧帧）。
        loadImage(with: url, options: options, into: avatarView) { [weak self] _ in
          self?.placeholderView.isSuspended = true
        }
      }
    }
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let side = TiebaTopicHeaderLayout.chipAvatar
    let y = (bounds.height - side) / 2
    avatarView.frame = CGRect(
      x: TiebaTopicHeaderLayout.chipPaddingH,
      y: y,
      width: side,
      height: side
    )
    avatarView.layer.cornerRadius = side / 2
    placeholderView.frame = avatarView.frame
    placeholderView.contentView.layer.cornerRadius = side / 2
    placeholderIcon.frame = CGRect(x: 3, y: 3, width: side - 6, height: side - 6)
    let textX = TiebaTopicHeaderLayout.chipPaddingH + side + TiebaTopicHeaderLayout.chipGap
    nameLabel.frame = CGRect(
      x: textX,
      y: 0,
      width: max(bounds.width - textX - TiebaTopicHeaderLayout.chipPaddingH, 0),
      height: bounds.height
    )
  }
}

// MARK: - 尺寸计划（测量与绘制的单一来源）

/// 话题页头的帧计划（坐标 = 页头视图坐标；高度含底部 hairline，与旧实现的
/// border-box 一致）。
struct TiebaTopicHeaderPlan {
  var totalHeight: CGFloat = 0
  var badgeFrame: CGRect = .zero
  var titleFrame: CGRect = .zero
  var statIconFrame: CGRect?
  var statLabelFrame: CGRect?
  var descFrame: CGRect?
  var relateTitleFrame: CGRect?
  var chipFrames: [CGRect] = []
  var hairlineFrame: CGRect?
}

/// 页头几何常量（旧实现样式表的逐项对应）。
@MainActor
enum TiebaTopicHeaderLayout {
  static let padding: CGFloat = 16 // Spacing.lg
  static let badgeSize: CGFloat = 40
  static let badgeRadius: CGFloat = TiebaDesignSystem.Radius.media // 原 RadiusStyle.input(12)，归一到 token
  static let badgeGap: CGFloat = 12 // Spacing.md
  static let titleToStatGap: CGFloat = 5
  static let statIconSize: CGFloat = 13
  static let statIconGap: CGFloat = 4
  static let headerRowBottom: CGFloat = 8 // Spacing.sm
  static let descMarginTop: CGFloat = 8
  static let descLineHeight: CGFloat = 20
  static let relateMarginTop: CGFloat = 12 // Spacing.md
  static let relateTitleBottom: CGFloat = 8 // Spacing.sm
  static let relateGap: CGFloat = 8 // Spacing.sm（行/列间距同值）
  static let chipPaddingH: CGFloat = 10
  static let chipPaddingV: CGFloat = 6
  static let chipGap: CGFloat = 6
  static let chipAvatar: CGFloat = 20
  static let chipMaxWidth: CGFloat = 180

  /// scale = 调用视图 trait 的 displayScale（hairline 用；UIScreen.main 自 iOS 26 废弃）。
  /// unlimitedTitle = 辅助功能字号档（标题不再限 1/2 行，避免被截断）。
  static func plan(
    width: CGFloat,
    spec: [String: Any],
    scale: CGFloat,
    unlimitedTitle: Bool = false
  ) -> TiebaTopicHeaderPlan {
    var plan = TiebaTopicHeaderPlan()
    let centered = TiebaSimpleRowParser.string(spec["kind"]) == "topicCentered"
    let title = TiebaSimpleRowParser.nonEmpty(spec["title"]) ?? ""
    let contentWidth = max(width - padding * 2, 0)
    let hairline = 1 / max(scale, 1)

    if centered {
      // 精简页头：padding + 居中标题（20/700）+ padding（原 simpleHeader 分支）。
      let attributed = attributed(text: title, size: 20, weight: .bold, lineHeight: nil)
      var y = padding
      if let attributed {
        let height = TiebaSimpleText.measureHeight(
          attributed, width: contentWidth, maxLines: unlimitedTitle ? 0 : 1)
        plan.titleFrame = CGRect(x: padding, y: y, width: contentWidth, height: height)
        y += height
      }
      plan.hairlineFrame = nil
      plan.totalHeight = y + padding
      return plan
    }

    var y = padding
    // ── 首行：徽章 + 标题列 ──
    let titleWidth = max(contentWidth - badgeSize - badgeGap, 0)
    let titleHeight = attributed(text: title, size: 24, weight: .heavy, lineHeight: nil)
      .map {
        TiebaSimpleText.measureHeight(
          $0, width: titleWidth, maxLines: unlimitedTitle ? 0 : 2)
      } ?? 0
    let discuss = TiebaSimpleRowParser.double(spec["discuss"])
    let showsStat = discuss != nil && (discuss ?? 0) != 0
    let statFont = TiebaFont.tabular(TiebaSimpleText.font(size: 13, weight: .medium))
    let statLabelHeight: CGFloat = showsStat ? ceil(statFont.lineHeight) : 0
    let statRowHeight = showsStat ? max(statIconSize, statLabelHeight) : 0
    let colHeight = titleHeight + (showsStat ? titleToStatGap + statRowHeight : 0)
    let rowHeight = max(badgeSize, colHeight)
    plan.badgeFrame = CGRect(x: padding, y: y, width: badgeSize, height: badgeSize)
    let colX = padding + badgeSize + badgeGap
    plan.titleFrame = CGRect(x: colX, y: y, width: titleWidth, height: titleHeight)
    if showsStat {
      let statTop = y + titleHeight + titleToStatGap
      plan.statIconFrame = CGRect(
        x: colX,
        y: statTop + (statRowHeight - statIconSize) / 2,
        width: statIconSize,
        height: statIconSize
      )
      plan.statLabelFrame = CGRect(
        x: colX + statIconSize + statIconGap,
        y: statTop + (statRowHeight - statLabelHeight) / 2,
        width: max(titleWidth - statIconSize - statIconGap, 0),
        height: statLabelHeight
      )
    }
    y += rowHeight + headerRowBottom

    // ── 简介 ──
    if let desc = TiebaSimpleRowParser.nonEmpty(spec["desc"]) {
      let descHeight = attributed(text: desc, size: 14, weight: .regular, lineHeight: descLineHeight)
        .map { TiebaSimpleText.measureHeight($0, width: contentWidth, maxLines: 0) } ?? 0
      y += descMarginTop
      plan.descFrame = CGRect(x: padding, y: y, width: contentWidth, height: descHeight)
      y += descHeight
    }

    // ── 相关吧 ──
    let forums = TiebaTopicHeaderForums.parse(spec["forums"])
    if !forums.isEmpty {
      let relateTitleHeight = ceil(TiebaSimpleText.font(size: 13, weight: .semibold).lineHeight)
      y += relateMarginTop
      plan.relateTitleFrame = CGRect(
        x: padding,
        y: y,
        width: contentWidth,
        height: relateTitleHeight
      )
      y += relateTitleHeight + relateTitleBottom
      let chipHeight = chipPaddingV * 2
        + max(chipAvatar, ceil(TiebaSimpleText.font(size: 13, weight: .medium).lineHeight))
      let chipFont = TiebaSimpleText.font(size: 13, weight: .medium)
      var x = padding
      for forum in forums {
        let textWidth = TiebaSimpleText.singleLineWidth(forum.name, font: chipFont)
        let naturalWidth = chipPaddingH * 2 + chipAvatar + chipGap + textWidth
        let chipWidth = min(naturalWidth, chipMaxWidth)
        // 换行判定与旧实现 flexWrap + gap 同几何：放不下就另起一行（首个不换）。
        if x > padding, x + chipWidth > padding + contentWidth {
          x = padding
          y += chipHeight + relateGap
        }
        plan.chipFrames.append(CGRect(x: x, y: y, width: chipWidth, height: chipHeight))
        x += chipWidth + relateGap
      }
      y += chipHeight
    }

    y += padding
    // 旧实现的 borderBottomWidth 计入盒高（border-box）；页头高含这根 hairline。
    plan.hairlineFrame = CGRect(x: 0, y: max(y - hairline, 0), width: width, height: hairline)
    plan.totalHeight = y
    return plan
  }

  /// 测量用 attributed（TiebaSimpleText：UIFontMetrics 缩放 + 旧实现显式 lineHeight
  /// 语义；颜色不参与测量，绘制期由 label 自带）。
  private static func attributed(
    text: String,
    size: CGFloat,
    weight: UIFont.Weight,
    lineHeight: Double?
  ) -> NSAttributedString? {
    guard !text.isEmpty else { return nil }
    let font = TiebaSimpleText.font(size: size, weight: weight)
    return TiebaSimpleText.makeAttributed(
      text: text,
      font: font,
      lineHeight: TiebaSimpleText.lineHeight(
        lineHeight, font: font, scale: TiebaTypography.uiScale(),
        textStyle: TiebaSimpleText.textStyle(for: size))
    )
  }
}

// MARK: - 主题色（spec.colors 优先，缺键回落色板默认）

struct TiebaTopicHeaderColors {
  let text: UIColor
  let textSecondary: UIColor
  let textDisabled: UIColor
  let divider: UIColor
  let warning: UIColor
  let error: UIColor
  let chip: UIColor
  let surfaceSecondary: UIColor
  let primary: UIColor

  init(spec: [String: Any], palette: TiebaSimpleRowPalette) {
    func color(_ key: String, _ fallback: UIColor) -> UIColor {
      guard let raw = spec[key] as? String, let parsed = tiebaColor(from: raw) else {
        return fallback
      }
      return parsed
    }
    text = color("text", palette.base.text)
    textSecondary = color("textSecondary", palette.base.textSecondary)
    textDisabled = color("textDisabled", palette.textDisabled)
    divider = color("divider", palette.divider)
    warning = color("warning", palette.base.warning)
    // error 不在 TiebaFeedRowPalette/TiebaSimpleRowPalette 里（两套色板都没有
    // 用到它）；旧色板的 error = #FF3B30 / #FF453A ≈ systemRed，缺失时用
    // 系统红兜底（上层恒下发 colors.error，兜底只对旧宿主生效）。
    error = color("error", .systemRed)
    chip = color("chip", palette.base.chip)
    surfaceSecondary = color("surfaceSecondary", palette.surfaceSecondary)
    primary = color("primary", palette.base.primary)
  }

  /// 徽章底：旧实现的 isNight 两档（rgba(255,159,10,0.16) / rgba(255,149,0,0.12)）。
  var iconBadgeBackground: UIColor {
    UIColor { traits in
      let night = traits.userInterfaceStyle == .dark
      return UIColor(
        red: 1,
        green: night ? 159 / 255 : 149 / 255,
        blue: night ? 10 / 255 : 0,
        alpha: night ? 0.16 : 0.12
      )
    }
  }
}

// MARK: - 相关吧解析（TiebaSimpleRowParser 没有的列表形状）

/// spec.forums = [{ name, avatar? }]（avatar 为完整 URL 或空串）。取值一律直调
/// TiebaSimpleRowParser（全仓唯一字典解析），本处只保留列表结构。
nonisolated enum TiebaTopicHeaderForums {
  static func parse(_ value: Any?) -> [(name: String, avatar: URL?)] {
    guard let list = value as? [Any] else { return [] }
    var result: [(name: String, avatar: URL?)] = []
    for element in list {
      guard let item = element as? [String: Any] else { continue }
      guard let name = TiebaSimpleRowParser.nonEmpty(item["name"]) else { continue }
      let avatar = TiebaSimpleRowParser.nonEmpty(item["avatar"]).flatMap(TiebaSimpleRowParser.avatarURL)
      result.append((name, avatar))
    }
    return result
  }
}
