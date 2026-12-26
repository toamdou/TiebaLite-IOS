// TiebaLite — 信息流行视图（TiebaFeedRowView）
//
// 设计（2026-09-12，与 TiebaRowMetrics 配套）：
//   - 旧实现的布局系统不查自定义视图的 intrinsicContentSize，
//     行高由上层从 TiebaRowMetrics 同步查得后显式下发；本视图只在给定 frame 内绘制。
//   - 模型从 TiebaRowMetrics.shared.feedRow(pageKey:index:) 拉取（与测量同一实例，
//     含预算好的 NSAttributedString），apply 只接收 pageKey/index 两个原始入参 ——
//     零逐行数据编组、零额外序列化。
//   - 行回收复用开启：apply()/prepareForReuse() 必须完整复位（取消在途图片任务、
//     清空 image/attributedText、横滑带归零、角标/状态复位），不能残留上一行内容。
//     例外：同一行重配（点赞/展开/主题重刷 = 身份键相同）只重贴文案与计数，
//     不取消在途图片、不归零图片带（否则每次计数变化都会全屏重发图片）。
//   - layoutSubviews 只按 model.plan 摆 frame，不跑任何 TextKit 测量。
//   - 图片走 TiebaNuke.pipeline（Referer + 内存/磁盘缓存 + 同 URL 请求合并），
//     按目标像素下采样。复用/换行用 cancelRequest(for:) 取消在途任务——任务
//     关联在视图上，取消后回调不再投递，旧图不会贴到新行。
//   - 动画只保留三处、全部短时且可打断：首屏批次入场（TiebaEntrance：190ms / 22ms
//     级联）、不感兴趣折叠（240ms，视觉高度与布局高度解耦）、点赞（heart pop + 计数
//     跳动，CASpringAnimation 承载与旧实现同参的弹簧）。全部 gate 在
//     TiebaReduceMotion（等价原 UIAccessibility.isReduceMotionEnabled）；图片仍无淡入。
//
// 交互区域（行内自管交互只有右上角菜单钮与图片长按菜单；其余区域的语义动作
// 仍由 cell 的整卡点击按 model.plan 命中后上报上层）：
//   - avatarFrame                      → 用户页
//   - cardFrame 内除下方子区域         → 进帖子（沿既有整卡动作路径）
//   - mediaFrame / mediaItemFrames[i]  → 图片查看器（带序号 i）
//   - 图片长按（UIContextMenuInteraction）→ 保存照片/分享照片（回传上层执行）；
//     点长按预览 = 进大图（onMediaOpen 外传，列表侧复用点图查看器入口）
//   - showMoreFrame                    → 长文展开（命中矩形 = 文本矩形外扩 6pt，
//                                       等价旧实现的 hitSlop；文本绘制用 showMoreTextFrame）
//   - chipFrame                        → 吧页
//   - actionButtonFrames[0/1/2]        → 回复 / 分享 / 点赞（0.45 按压透明度；
//                                        点赞另有蓄力触觉 + heart pop）
//   - 卡片右上角 26×26 menuButtonFrame  → 不感兴趣/屏蔽作者/复制标题（回传上层）
//   - 卡片长按（UIContextMenuInteraction，宿主 = 文字画布 textCanvas）→ 分享帖子 /
//     复制帖子内容 / 不感兴趣 / 屏蔽作者（四项都经 onMenuAction 回传页面执行；
//     图片格上的长按仍归图片菜单 —— 画布在命中链之外，同一行只有一套长按会成立）
//   以上 frame 均可由 model.plan 直接取得（行坐标；内部常量与旧实现对齐）。
//   图片带序号需要滚动内容坐标 → contentOffset 的换算（帧计划里没有偏移），
//   由 `mediaHit(atRowPoint:)` 提供（只读几何；列表侧点击分发用它）。
//   点是否落在菜单钮上由 `ownsInteraction(atRowPoint:)` 判定（cell 的整卡点击
//   手势据此过滤，避免"点菜单同时进帖"）。

import UIKit
import Nuke
import NukeExtensions
public final class TiebaFeedRowView: UIView, UIScrollViewDelegate {
  // MARK: - 协调者接口

  /// 页键（一页一次 prepareFeedRows 的 pageKey）。
  public var pageKey: String = "" {
    didSet {
      guard pageKey != oldValue else { return }
      applyIfConfigured()
    }
  }

  /// 页内行下标。
  public var rowIndex: Int = -1 {
    didSet {
      guard rowIndex != oldValue else { return }
      applyIfConfigured()
    }
  }

  /// 赋值 (pageKey, index)：优先消费列表侧已按内容身份 O(1) 取好的模型，
  /// 跳过 TiebaRowMetrics.pages 的线性扫描与二次加锁；未传入时回落旧查询。
  public func apply(pageKey: String, index: Int, preloadedModel: TiebaFeedRowModel? = nil) {
    applying = true
    self.pageKey = pageKey
    self.rowIndex = index
    applying = false
    loadModel(pageKey: pageKey, index: index, preloadedModel: preloadedModel)
  }

  /// 右上角「更多」菜单选中项（dislike / block / copy-title）：业务动作全在上层
  /// （不感兴趣面板 / 屏蔽作者 / 复制标题，见业务层的 rowMenuAction）。
  public var onMenuAction: ((String) -> Void)?

  /// 图片长按菜单选中项（媒体序号, save-image / share-image）：保存/分享与
  /// 水印都在上层现有链路执行（与旧实现同款），原生只出菜单。
  public var onMediaMenuAction: ((Int, String) -> Void)?

  /// 图片长按「点预览进大图」（媒体序号）：列表侧复用它走点图同款查看器入口
  ///（几何 = 该格当前窗口矩形，由列表按格现算；行视图不提供几何）。
  public var onMediaOpen: ((Int) -> Void)?

  /// 主题色板（TiebaListView 的 themeColors prop 下发；默认=默认亮/暗主题）。
  /// 只影响绘制，不参与测量：换主题无需整页重测。
  public var palette: TiebaFeedRowPalette = .default {
    didSet {
      guard palette != oldValue else { return }
      avatarInitialLabel.textColor = Self.contrastTextColor(for: palette.avatarFallback)
      applyPalette()
    }
  }

  /// 行内容面底色：吧页连续流（forumStyle）统一走 TiebaForumSurface，其余页面保持原外观档口径。
  nonisolated static func surfaceBackground(forumStyle: Bool) -> UIColor {
    forumStyle ? TiebaForumSurface.pageBackground : TiebaListAppearance.pageBackground
  }

  /// [Alpha 混合] 按当前外观档重设行/卡面的不透明声明与行底色（幂等，只改绘制不触发测量）。
  func applyFlatSurface() {
    // 吧页连续流恒为「无卡面阅读面」：由行模型 forumStyle 隔离，不影响其他页面外观档。
    let forumStyle = model?.isForumStyle == true
    let flat = TiebaListAppearance.isFlat || forumStyle
    let pageBackground = Self.surfaceBackground(forumStyle: forumStyle)
    isOpaque = flat
    backgroundColor = flat ? pageBackground : .clear
    // 扁平档卡面 = 行内容面，整块不透明；卡片档卡面有圆角，圆角外必须透页底。
    cardView.isOpaque = flat
    // 卡片档卡面由 updateFeedSurfaceAppearance 的材质缓存负责，这里不覆盖。
    if flat {
      cardView.backgroundColor = pageBackground
    }
  }

  /// 外观档（卡片 ↔ 扁平）/主题切换后由列表容器对在屏行调用：行实例会被重配复用，
  /// isOpaque / 行底色不会随配置自动回退，必须显式重刷（复用路径在
  /// prepareForReuse 里也会刷）。
  func refreshFlatSurface() {
    applyFlatSurface()
    invalidateFeedSurfaceCache()
    placedToken = nil
    setNeedsLayout()
  }

  /// VoiceOver 开关后按新停靠点重建行的无障碍布局（此前由每行自己的通知实现，
  /// 现由列表容器集中分发；语义行为不变）。
  func refreshAccessibilityLayoutForVoiceOverChange() {
    placedToken = nil
    setNeedsLayout()
  }

  /// 行回收复用换行前的复位（协调者可在回收钩子显式调用；apply 内部也会调）。
  public func prepareForReuse() {
    // 复用行可能跨越了外观档切换：先按当前档刷不透明声明。
    applyFlatSurface()
    applying = true
    pageKey = ""
    rowIndex = -1
    applying = false
    model = nil
    syncCardMenuInteraction()
    placedToken = nil
    resetAnimations()
    resetContent()
    accessibilityLabel = nil
    accessibilityElements = nil
    setNeedsLayout()
  }

  // MARK: - 状态

  var model: TiebaFeedRowModel?
  /// 避免 prepareForReuse() 与紧随其后的 loadModel() 连续两次执行 resetContent()。
  var isContentResetClean = true
  /// 折叠退场的视觉高度（TiebaApparentHeight：布局高度不动，只收视觉高度）。
  var collapseState = TiebaApparentHeight(layoutHeight: 0)
  var collapseAnimator: UIViewPropertyAnimator?
  /// 折叠动画代次：每次开始/复位都自增。旧 animator 的迟到 completion 凭它作废，
  /// 避免复用后旧回调去改 diffable 数据或清掉新一轮折叠的 animator。
  var collapseGeneration: UInt64 = 0
  /// 折叠在途：layoutSubviews 期间不重排内容（内容保持完整高度，被裁剪掉下半部分）。
  var isCollapsing = false
  /// 上次摆 frame 的输入指纹（模型身份 + 尺寸）：相同就不必再摆一遍（见 layoutSubviews）。
  struct PlacedToken: Equatable {
    let model: ObjectIdentifier
    let size: CGSize
    /// 位图按显示缩放烘焙：缩放档变了必须重摆一次（否则会留着低档的模糊位图）。
    /// 帧计划本身与缩放无关，这里带上它只为驱动画布重烘。
    let scale: CGFloat
  }
  var placedToken: PlacedToken?
  var applying = false
  var stripItems: [TiebaFeedRowMediaItemView] = []
  var stripFrames: [CGRect] = []
  var stripActiveIndex = 0
  var stripTotalCount = 0
  /// 图片带里**已经发过图片请求**的下标（懒加载记账，见 extendStripLoadWindow）。
  /// 只有换行（换帖/换宽度）才清空——同行重配要保持已加载的那几张不回退。
  var stripLoadedIndexes: Set<Int> = []
  /// 外观档变化登记（registerForTraitChanges，iOS 17 起；traitCollectionDidChange 已废弃）。
  private var styleRegistration: UITraitChangeRegistration?
  /// 已配置的 (pageKey#index)：主题重刷走 configure 但不能重置图片带滚动位置。
  var configuredIdentity: String?
  /// 已发起加载的作者/吧头像 URL：同行重配时相同 URL 不重发（避免闪），但补齐后
  /// 从 nil/旧值变为新 URL 必须重新加载（个人主页吧头像异步回填依赖这条）。
  var loadedAvatarURL: URL?
  var loadedChipAvatarURL: URL?
  /// 上次绘制的点赞数/帖子 id：同一帖计数变化时播跳动（旧实现 numPop 的判据）。
  var displayedLikeCount: Double?
  var lastRenderedThreadId: String?
  /// 点赞 pop 的动画载体（图标 / 计数各自的 CALayer，与旧实现的两层动画视图同构）。
  var likeIconPopLayer: CALayer?
  var likeCountPopLayer: CALayer?
  /// 点赞蓄力触觉的延迟令牌：按压后 ~0.12s 才启动连续震（滑过按钮不震）；
  /// 抬手/滚动取消/行复用都自增作废在途任务。
  var likeChargeToken = 0
  static let likeChargeDelay: TimeInterval = 0.12

  /// 卡片长按菜单的交互实例（开关见 syncCardMenuInteraction）。
  var cardMenuInteraction: UIContextMenuInteraction?

  // MARK: - 子视图

  let cardView = UIView()
  let rowHairline = UIView()
  /// 卡内静态文字合画到这一张画布（见 TiebaFeedRowTextCanvas）。
  let textCanvas = TiebaFeedRowTextCanvas()
  /// 本轮要画的 9 段静态文字（configure 时按模型+色板生成，layout 时交给画布）。
  var runs: [TiebaFeedRowTextCanvas.Run] = []
  let avatarContainer = UIView()
  let avatarInitialLabel = UILabel()
  let avatarView = UIImageView()
  /// 右上角 26×26 更多钮（ellipsis + textTertiary，与帖子页同形）。
  let menuButton = TiebaFeedRowMenuButton(frame: .zero)
  let singleMediaView = TiebaFeedRowMediaItemView()
  let stripScrollView = UIScrollView()
  let stripCountLabel = UILabel()
  let quoteCard = UIView()
  let chipView = UIView()
  let chipAvatarView = UIImageView()
  let chipInitialLabel = UILabel()
  let chipLabel = UILabel()
  var actionItems: [TiebaFeedRowActionView] = []
  let bannerView = UIView()
  let bannerHairline = UIView()
  let bannerIconView = UIImageView()
  let bannerBadgeLabel = UILabel()
  let bannerTextLabel = UILabel()

  // MARK: - 初始化

  public override init(frame: CGRect) {
    super.init(frame: frame)
    // [Alpha 混合] 扁平档行内容面本身就是不透明的系统底，显式声明不透明让
    // Core Animation 跳过整层的 alpha 混合；卡片档必须保持透明——卡圆角外的
    // 页底要透出来（改档时整表重配走的是同一个行实例，档位由列表容器统一重刷，
    // 见 TiebaKindListContentView 的外观订阅）。
    applyFlatSurface()
    clipsToBounds = true
    // VoiceOver：本行是 semantic container；正文/标题/操作分别成为停靠点。
    // 开关 VoiceOver 会让停靠点拆分方式变化。该通知此前每行挂一条（可见 +
    // 预取行各自注册、各自承担一次主队列回调），改由列表容器统一监听后通知
    // 在屏行（见 TiebaKindListContentView 的 voiceOverStatusObserver）。
    isAccessibilityElement = false
    accessibilityContainerType = .semanticGroup

    // 卡片容器：扁平档直接是行内容面，不再画灰白卡。
    cardView.backgroundColor =
      TiebaListAppearance.isFlat ? TiebaListAppearance.pageBackground : palette.card
    cardView.layer.cornerRadius = TiebaFeedRowLayout.cardRadius
    cardView.layer.cornerCurve = .continuous
    cardView.layer.borderWidth = 0
    cardView.layer.borderColor = palette.borderCard.cgColor
    // 卡面子视图都在 bounds 内，圆角只交给背景 layer；不再让整张卡进入离屏 mask。
    cardView.clipsToBounds = false
    cardView.isHidden = true
    cardView.isAccessibilityElement = false
    addSubview(cardView)

    // 头部：容器不开启 cornerRadius + clipsToBounds（避免每行头像触发一次离屏渲染），
    // 圆形裁切直接落在两个叶子视图（avatarInitialLabel / avatarView）上，走 GPU 单趟快路径。
    avatarContainer.backgroundColor = .clear
    avatarContainer.clipsToBounds = false
    avatarInitialLabel.backgroundColor = palette.avatarFallback
    avatarInitialLabel.layer.masksToBounds = true
    avatarInitialLabel.textAlignment = .center
    avatarInitialLabel.textColor = Self.contrastTextColor(for: palette.avatarFallback)
    avatarContainer.addSubview(avatarInitialLabel)
    // 图片层必须真的挂上：首字色块在下、头像图在上（图片命中即盖住首字）。
    // 这一行在"9 个 UILabel 改直接绘制"那轮被误删 ⇒ 头像永远是首字色块、图片不显示。
    avatarView.contentMode = .scaleAspectFill
    avatarView.layer.masksToBounds = true
    avatarContainer.addSubview(avatarView)
    // 转发引用帖：卡片本体（底 + 描边）最先挂，让引用文字压在上面。
    quoteCard.isHidden = true
    quoteCard.layer.cornerRadius = TiebaDesignSystem.Radius.media
    quoteCard.layer.cornerCurve = .continuous
    quoteCard.backgroundColor = .tertiarySystemFill
    quoteCard.layer.borderWidth = 0
    quoteCard.layer.borderColor = UIColor.clear.cgColor
    cardView.addSubview(quoteCard)
    // 文字画布位于引用卡之上、头像/菜单钮/图片/徽章/操作栏之下：
    // 这样无引用卡的 95%+ 帖子可直接走不透明 RGBX 位图（零 GPU Alpha 混合），绝不遮挡头像与菜单钮。
    cardView.addSubview(textCanvas)
    cardView.addSubview(avatarContainer)

    // 右上角菜单钮（与帖子页同形的「更多」）：26×26 槽位、ellipsis、textTertiary；
    // 无菜单项的行（menuOptions 空）保持隐藏。
    menuButton.isHidden = true
    menuButton.isAccessibilityElement = false
    menuButton.configure(tint: palette.textTertiary)
    menuButton.addTarget(self, action: #selector(handleMenuButtonTap), for: .touchUpInside)
    cardView.addSubview(menuButton)

    // 媒体
    singleMediaView.isHidden = true
    cardView.addSubview(singleMediaView)
    stripScrollView.isHidden = true
    stripScrollView.showsHorizontalScrollIndicator = false
    stripScrollView.isDirectionalLockEnabled = true
    stripScrollView.decelerationRate = TiebaMotionSpec.Scroll.systemDecelerationRate
    stripScrollView.backgroundColor = .clear
    stripScrollView.contentInsetAdjustmentBehavior = .never
    stripScrollView.delegate = self
    cardView.addSubview(stripScrollView)
    stripCountLabel.textColor = .white
    stripCountLabel.textAlignment = .center
    stripCountLabel.backgroundColor = tiebaBadgeBackground
    stripCountLabel.layer.cornerRadius = TiebaDesignSystem.Radius.media
    stripCountLabel.layer.cornerCurve = .continuous
    stripCountLabel.clipsToBounds = true
    stripCountLabel.isHidden = true
    cardView.addSubview(stripCountLabel)

    // 吧名徽章：子视图（吧头像/首字/吧名）全部严格落在药丸内缩范围内，
    // 容器不再开 clipsToBounds（避免动态页每张信息流卡片的吧徽章触发一趟 GPU 离屏渲染）。
    chipView.isHidden = true
    chipView.backgroundColor = palette.chip
    // 药丸型（用户口径）：正圆端头 = circular 曲线 + 半径=半高（在 layout 里随
    // 实际高度落定）。continuous 曲线在半径超半高时叠成"橄榄型"，已否。
    chipView.layer.cornerCurve = .circular
    chipView.clipsToBounds = false
    chipAvatarView.contentMode = .scaleAspectFill
    chipAvatarView.clipsToBounds = true
    chipInitialLabel.textAlignment = .center
    chipInitialLabel.textColor = palette.onChip
    chipInitialLabel.backgroundColor = palette.card
    chipInitialLabel.layer.masksToBounds = true
    chipView.addSubview(chipInitialLabel)
    chipView.addSubview(chipAvatarView)
    chipLabel.isHidden = true
    chipLabel.lineBreakMode = .byTruncatingTail
    chipLabel.numberOfLines = 1
    cardView.addSubview(chipView)
    chipView.addSubview(chipLabel)

    // 操作栏：UIControl 跟踪（回复/分享/点赞）。触底 0.45 透明度、抬手/取消
    // 复位；点赞额外承担蓄力触觉（延迟启动）与弹簧 pop。UIControl tracking 不
    // 吞 touch（cell 整卡点击照常收到），滚动手势开始时会以 touchCancel 收尾。
    for _ in 0..<3 {
      let item = TiebaFeedRowActionView()
      item.isHidden = true
      item.isAccessibilityElement = false
      actionItems.append(item)
      cardView.addSubview(item)
      item.addTarget(self, action: #selector(handleActionTouchDown(_:)), for: .touchDown)
      item.addTarget(
        self,
        action: #selector(handleActionTouchEnd(_:)),
        for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
      )
    }

    // 置顶横幅
    bannerView.isHidden = true
    bannerView.accessibilityElementsHidden = true
    bannerHairline.backgroundColor = palette.borderCard
    bannerView.addSubview(bannerHairline)
    bannerIconView.image = UIImage(
      systemName: "megaphone.fill",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)
    )
    bannerIconView.tintColor = palette.primary
    bannerIconView.contentMode = .scaleAspectFit
    bannerView.addSubview(bannerIconView)
    bannerBadgeLabel.text = "置顶"
    bannerBadgeLabel.textColor = palette.primary
    bannerBadgeLabel.textAlignment = .center
    bannerBadgeLabel.backgroundColor = palette.primary.withAlphaComponent(0.1)
    bannerBadgeLabel.layer.cornerRadius = TiebaFeedRowLayout.microBadgeCornerRadius
    bannerBadgeLabel.layer.cornerCurve = .continuous
    bannerBadgeLabel.clipsToBounds = true
    bannerView.addSubview(bannerBadgeLabel)
    bannerTextLabel.textColor = palette.text
    bannerTextLabel.lineBreakMode = .byWordWrapping
    bannerTextLabel.numberOfLines = 0
    bannerView.addSubview(bannerTextLabel)
    addSubview(bannerView)

    applyScaledRowFonts()

    // 扁平档行底 hairline：1 物理像素，压在卡片/横幅之上；卡片档完全隐藏。
    rowHairline.isUserInteractionEnabled = false
    rowHairline.backgroundColor = palette.separator
    rowHairline.isHidden = true
    addSubview(rowHairline)

    // 动态色转 CGColor 后不随外观走：系统级 trait 登记只在外观档真变时回调，
    // 不再每次 layoutSubviews 比对（traitCollectionDidChange 自 iOS 17 废弃）。
    styleRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
      UITraitPreferredContentSizeCategory.self,
    ]) { (view: TiebaFeedRowView, _) in
      view.refreshDynamicLayerColors()
      view.updateAccessibilityElements()
      view.applyScaledRowFonts()
    }
  }

  /// 行内固定尺寸小字的缩放字体（Dynamic Type + 应用字号倍率）。
  /// 固定容器用 maximumPointSize 钳在可容纳字号内，避免大字号档撑破头像/角标 frame；
  /// 横幅两段与模型 geometry.fonts 同源（bodyScale + 同字标），保证与测量一致。
  func applyScaledRowFonts() {
    avatarInitialLabel.font = Self.scaledRowFont(
      size: 44 * 0.38,
      weight: .semibold,
      style: .body,
      maximumPointSize: TiebaFeedRowLayout.avatarSize * 0.62
    )
    stripCountLabel.font = Self.scaledRowFont(
      size: 11,
      weight: .semibold,
      style: .caption2,
      maximumPointSize: 16,
      monospacedDigit: true
    )
    chipInitialLabel.font = Self.scaledRowFont(
      size: 20 * 0.38,
      weight: .semibold,
      style: .caption2,
      maximumPointSize: TiebaFeedRowLayout.chipAvatarSize * 0.6
    )
    bannerBadgeLabel.font = TiebaSimpleText.scaledFont(
      size: 11,
      weight: .semibold,
      scale: TiebaTypography.bodyScale()
    )
    bannerTextLabel.font = TiebaSimpleText.scaledFont(
      size: 13,
      weight: .medium,
      scale: TiebaTypography.bodyScale()
    )
  }

  private static func scaledRowFont(
    size: CGFloat,
    weight: UIFont.Weight,
    style: UIFont.TextStyle,
    maximumPointSize: CGFloat,
    monospacedDigit: Bool = false
  ) -> UIFont {
    let appScaledSize = max(size * max(TiebaTypography.uiScale(), 0.1), 1)
    let base = monospacedDigit
      ? UIFont.monospacedDigitSystemFont(ofSize: appScaledSize, weight: weight)
      : UIFont.systemFont(ofSize: appScaledSize, weight: weight)
    return UIFontMetrics(forTextStyle: style).scaledFont(
      for: base,
      maximumPointSize: max(maximumPointSize, appScaledSize)
    )
  }

  /// 头像首字色：按主题下发的 avatarFallback 相对亮度选深/浅字。
  /// 默认浅灰底不再配白字（对比度不足），深色/彩色底仍保持白字。
  private static func contrastTextColor(for background: UIColor) -> UIColor {
    UIColor { traits in
      let resolved = background.resolvedColor(with: traits)
      var red: CGFloat = 0
      var green: CGFloat = 0
      var blue: CGFloat = 0
      var alpha: CGFloat = 0
      guard resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
        return UIColor.label
      }
      let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
      return luminance > 0.55
        ? UIColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1)
        : .white
    }
  }

  public required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }
}
