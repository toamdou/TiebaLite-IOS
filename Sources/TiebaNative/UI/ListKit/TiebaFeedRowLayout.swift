// 从 TiebaRowMetrics.swift 拆出（H10 千行文件拆分）：测量块 / 帧计划 / 共享布局几何。
// 纯搬运：整类型逐字搬走。
//
// 2026-12-04 二次拆分（S3 千行拆分，1017 行 → 主文件 + 4 分片，逐字搬运）：
//   · TiebaFeedRowLayout+Geometry.swift  纯几何辅助（Geometry / 文本列宽 / 基线 / 媒体高度 / 图片带 / 网格度量）
//   · TiebaFeedRowLayout+Text.swift      文本属性串（makeAttributed / 搜索高亮 / 微徽章）
//   · TiebaFeedRowLayout+Plan.swift      帧计划 plan()（测量与绘制共用同一份算术）
//   · TiebaFeedRowLayout+Color.swift     JS 主题行内配色解析 tiebaColor(from:)
// 主文件保留：测量块 / 帧计划结构、排版常量、字体组、行高组、排版缓存、geometry()/cachedTypography()。
// 唯一改动：highlightColor / microBadgeLock / microBadgeCache 三个静态存储 private→internal
// （extension 不能声明存储属性，故留在主文件，由 +Text 分片跨文件读写）。

import UIKit

/// 动态沿用创建时间。将两个创建时间展示场景纳入现有 timeType 指纹，
/// 让跨页行缓存也能区分同一帖子的不同头部，旧调用仍使用 create / last。
nonisolated enum TiebaFeedScene: String {
  case standard = "create"
  case forum
  case recommendation = "create.recommendation"
  case following = "create.following"

  var isExplore: Bool { self == .recommendation || self == .following }
  func timeType(read: Bool) -> String { read ? rawValue + ".read" : rawValue }

  static func resolve(_ input: TiebaTypedFeedRowInput) -> Self {
    for scene in [Self.recommendation, .following] {
      if input.timeType == scene.rawValue || input.timeType == scene.timeType(read: true) { return scene }
    }
    return input.forumStyle && !input.searchCard ? .forum : .standard
  }
  var avatarSize: CGFloat {
    switch self {
    case .recommendation, .following: 28
    case .forum: 30
    default: TiebaFeedRowLayout.avatarSize
    }
  }
}

// MARK: - 测量块

/// 一行的各块高度与单行文本宽度（测量一次；plan() 只用它做算术）。

nonisolated struct TiebaFeedRowBlocks {
  let isBanner: Bool
  /// 右上角「更多」钮是否存在（决定名字行可用宽度让位 menuButtonSize + gap，
  /// 与旧实现头部行里 closeButton 参与布局同几何）。
  let showsMenu: Bool
  /// issue #16 搜索卡排版：作者区拆两行（名字 / 时间·吧名），正文列与头像左对齐
  ///（不再缩进到头像右侧的文本列）。只由搜索页行字典的 `searchCard` 打开，
  /// 动态流/吧页/帖子页的行一律为 false —— 它们已按各自页面的口径对齐过。
  let searchStyle: Bool
  /// 正文列与头像左对齐（不缩进到头像右侧的文本列）—— 动态流/吧页/搜索等所有帖子卡
  /// 通用档（偏好 `cardContentFlush`，默认开）。搜索卡隐含本档（searchStyle ⇒ true）。
  let flushContent: Bool
  let headerHeight: CGFloat
  let titleHeight: CGFloat?
  let abstractHeight: CGFloat?
  let showMoreHeight: CGFloat?
  /// 阶段 0：三段多行文本在测量期排出来的**未取整**自然高（usedRect 高，与各自的
  /// frame 高同源、不额外排版）。绘制期垂直居中直接取用，不再回落「有界量高」
  ///（= 第二遍 CoreText 排版）。nil = 该段不存在（判据同 titleHeight 等）。
  let naturalTitleHeight: CGFloat?
  let naturalAbstractHeight: CGFloat?
  let naturalQuoteContentHeight: CGFloat?
  let bodyHeight: CGFloat
  let sideMediaWidth: CGFloat?
  let mediaHeight: CGFloat?
  let mediaIsStrip: Bool
  /// Issue #5：多图走网格（2 张并排 / 四宫格 / 六宫格）而不是横滑带。
  let mediaIsGrid: Bool
  /// 网格要排的格数（含被 +N 折叠的，最多 6）；非网格为 0。
  let mediaGridCells: Int
  /// 图片带每张图的显示宽（stripHeight × w/h，最多 maxImagesPerRow 张）。
  let mediaItemWidths: [CGFloat]
  let quoteHeight: CGFloat?
  let quoteForumHeight: CGFloat?
  let quoteTitleHeight: CGFloat?
  let quoteContentHeight: CGFloat?
  let chipHeight: CGFloat?
  let chipWidth: CGFloat?
  let actionHeight: CGFloat?
  let displayNameWidth: CGFloat
  /// 昵称 / 元信息实际字形墨迹盒相对基线的垂直中心（供并排时按视觉中心对齐；
  /// 没有元信息的行只用昵称，不需要计算）。计算在模型侧用实际属性串量得。
  let nameGlyphCenter: CGFloat?
  let metaGlyphCenter: CGFloat?
  let handleWidth: CGFloat?
  let timeWidth: CGFloat?
  let ipWidth: CGFloat?
  let showMoreWidth: CGFloat?
  let replyWidth: CGFloat
  let shareWidth: CGFloat
  let likeWidth: CGFloat
  let bannerHeight: CGFloat
  let bannerBadgeWidth: CGFloat

  var hasBody: Bool { titleHeight != nil || abstractHeight != nil || showMoreHeight != nil }
}

/// 帧计划（卡片坐标 = 行视图坐标；内容坐标仅 mediaItemFrames）。
nonisolated struct TiebaFeedRowLayoutPlan {
  let rowHeight: CGFloat
  let cardFrame: CGRect
  let avatarFrame: CGRect?
  let displayNameFrame: CGRect?
  /// 名字行尾部元信息（@昵称 + 时间）的矩形——一个 label（见 metaAttributed）。
  let metaFrame: CGRect?
  let ipFrame: CGRect?
  let titleFrame: CGRect?
  let abstractFrame: CGRect?
  /// 「显示更多」的**命中**矩形（文本矩形外扩 6pt，等价旧实现 hitSlop=6；
  /// 命中判定用这个，摆放文本用 showMoreTextFrame）。
  let showMoreFrame: CGRect?
  /// 「显示更多」文本的绘制矩形（无内缩/外扩，行高与命中同源）。
  let showMoreTextFrame: CGRect?
  /// 单图：图片 frame；多图：图片带视口 frame（贴卡片左右边）。
  let mediaFrame: CGRect?
  /// 图片带每张图的 frame（相对 scrollView 内容坐标，含 leadInset）；单图时为空。
  let mediaItemFrames: [CGRect]
  /// 图片带内容宽（含 leadInset 与间距）。
  let mediaContentWidth: CGFloat
  let quoteFrame: CGRect?
  let quoteForumFrame: CGRect?
  let quoteTitleFrame: CGRect?
  let quoteContentFrame: CGRect?
  /// 阶段 0：title / abstract / quoteContent 三段的**未取整**自然高（测量期与 frame
  /// 同源，见 TiebaFeedRowBlocks）。绘制期由此做垂直居中 ⇒ 不再跑有界量高
  ///（第二遍排版）。nil = 该段没接上，绘制期回落旧行为（结果不变，只是多一趟排版）。
  let naturalTitleHeight: CGFloat?
  let naturalAbstractHeight: CGFloat?
  let naturalQuoteContentHeight: CGFloat?
  let chipFrame: CGRect?
  let chipAvatarFrame: CGRect?
  let chipTextFrame: CGRect?
  let actionRowFrame: CGRect?
  let actionButtonFrames: [CGRect]
  let actionIconFrames: [CGRect]
  let actionLabelFrames: [CGRect]
  /// 右上角 26×26 菜单钮（旧实现 closeButton 样式）；无菜单行为 nil。
  let menuButtonFrame: CGRect?
  // 置顶横幅
  let bannerIconFrame: CGRect?
  let bannerBadgeFrame: CGRect?
  let bannerTextFrame: CGRect?
}

// MARK: - 共享布局（测量与绘制的单一几何来源）

/// 与旧卡片的常量逐一对齐；测量与绘制都必须经这里取
/// 几何，禁止在行视图里另算一套（文本列宽不一致是"截断/超高"类 bug 的根源）。
nonisolated enum TiebaFeedRowLayout {
  // 卡片常量
  /// 左右边距 16：与首页关注吧网格（sectionInset 16）、最近访问条一致，
  /// 也是系统 inset 列表的标准档。原 10 与页面其余部分对不齐（2026-09-19）。
  // 设计风格统一从这里出：扁平档 = 内容通栏 + 行底 hairline；卡片档 = 白卡浮在
  // 中性页面底上。禁止在行视图里另写一套边距（测量/绘制必须同源）。
  static var cardMarginH: CGFloat { TiebaListAppearance.isFlat ? 0 : TiebaDesignSystem.Space.m }
  /// 帖间距：扁平档上下各 6pt ⇒ 相邻两帖之间 12pt 呼吸 + 1px 发际线（style.txt §信息流）。
  static var cardMarginV: CGFloat { TiebaListAppearance.isFlat ? 6 : TiebaDesignSystem.Space.xs }
  static var cardPaddingX: CGFloat {
    TiebaListAppearance.isFlat ? TiebaDesignSystem.Space.m : TiebaDesignSystem.Space.ms
  }
  static var cardPaddingTop: CGFloat { TiebaDesignSystem.Space.ms }
  static var cardPaddingBottom: CGFloat {
    TiebaListAppearance.isFlat ? 10 : TiebaDesignSystem.Space.s
  }
  /// 行卡面圆角：扁平档没有卡面，自然为 0；卡片档跟随设计令牌（文档：16pt）。
  static var cardRadius: CGFloat { TiebaListAppearance.isFlat ? 0 : TiebaDesignSystem.Radius.card }
  /// 扁平档在行底画 1 物理像素 hairline；卡片档靠间距分隔，不画。
  static var drawsRowHairline: Bool { TiebaListAppearance.isFlat }

  // ── 媒体圆角（style.txt：图片/视频 10pt 圆角；卡片档必须与卡面同心）──
  /// 媒体统一圆角常量（A 队列表预取/下采样也引用这一处，避免两套数字）。
  /// 2026-12 规范：图片/内嵌媒体固定 media 档 10pt，不再按卡面做同心推导。
  static let mediaCornerRadius: CGFloat = TiebaDesignSystem.Radius.media
  /// 卡片档内图圆角：与媒体圆角同一 token（10pt）。
  static var cardMediaCornerRadius: CGFloat { TiebaDesignSystem.Radius.media }

  // ── 头部（单行：36pt 头像 + 15.5pt 昵称 + 12pt 等宽元信息）──
  // 用户反馈（2026-12-07）「动态页吧头像和吧名太小，要贴吧应有尺寸」：24→36、13.5→15.5。
  static let avatarSize: CGFloat = 36
  static let avatarCornerRadius: CGFloat = avatarSize / 2
  static let avatarGap: CGFloat = TiebaDesignSystem.Space.s
  static let contentIndent: CGFloat = avatarSize + avatarGap // 32
  /// 帖内块间距（style.txt：帖内 4–6pt）。
  static let contentColumnGap: CGFloat = 5
  /// 缩进档正文列从头部之下的起排偏移（flush 档改用 flushContentTopGap）。
  static let contentColumnTopOffset: CGFloat = 0
  /// 通栏（flush）卡片的正文列上间距：头部（12 + 24）之下再留 8pt。
  static let flushContentTopGap: CGFloat = 8
  /// 折叠前先显示的行数（标题最多 2 行 + 摘要其余行 = 2 + 3）。
  /// 上调过一轮（6 → 10 → 5）：原值是 6（摘要 4 行），但用户报「显示字数太少」的真实原因是
  /// 段落截断档把正文塌成一行（见 makeAttributed）；修好之后按用户口径「摘要顶多两三行」定在
  /// 5 = 标题 2 + **摘要 3**，折叠态仍是紧凑一张卡，点「加载更多」原地展开全文。
  static let collapseLines = 5
  /// 标题默认行数上限（style.txt：标题最多 2 行）。
  static let titleMaxLines = 2
  /// 折叠候选的字数阈值（weightedTextLength：CJK 记 1、其余记 0.5）= 旧实现原值，
  /// 不再跟着行数上下调：它的唯一作用是「这么长的正文才值得折」，而 5 行 ≈ 95 字 < 120
  /// ⇒ 超过 5 行的帖子必然同时过阈值，按钮不会白长；比 5 行短的帖子本来就整段显示。
  static let longTextWeightedChars: CGFloat = 120
  static let topTitleMax = 28
  // ── 底栏（视觉 28pt，热区仍 ≥44pt；左对齐紧凑数字组，分享收右侧）──
  static let actionRowMinHeight: CGFloat = 28
  static let actionIconSize: CGFloat = 15
  static let actionIconGap: CGFloat = 4
  /// 评论 / 点赞两个数字组之间的间距（style.txt：间距 24pt）。
  static let actionGroupGap: CGFloat = 24
  /// 操作栏顶部间距（对齐旧实现的 actionRow.marginTop = 2）。
  static let actionRowTopGap: CGFloat = 2
  static let quotePadding: CGFloat = 10
  static let quoteGap: CGFloat = 3
  static let chipPadding: CGFloat = 4
  static let chipAvatarSize: CGFloat = 20
  static let chipGap: CGFloat = 8
  static let headerTextGap: CGFloat = 4
  /// 昵称与元信息之间的统一分隔（style.txt：`· 5小时前 · 广东`）。
  static let metaSeparator = " · "
  /// 精 / 置顶微徽章（位图内绘：小控件圆角 6pt，随字号档取行高）。
  static let microBadgeCornerRadius: CGFloat = TiebaDesignSystem.Radius.micro
  static let microBadgePaddingH: CGFloat = 5
  static let microBadgeImageScale: CGFloat = 3
  /// 右上角菜单钮（旧实现 closeButton 宽高 26）。
  static let menuButtonSize: CGFloat = 26
  static let bannerPaddingH: CGFloat = 16
  static let bannerPaddingV: CGFloat = 11
  static let bannerIconSize: CGFloat = 15
  static let bannerGap: CGFloat = 8
  // 媒体横滑常量
  static let mediaHeightMax: CGFloat = 420
  static let mediaFallbackHeight: CGFloat = 240
  static let stripHeightMin: CGFloat = 112
  static let stripHeightMax: CGFloat = 148
  static let stripGap: CGFloat = 4
  static let sideLength: CGFloat = 92
  static let sideGap: CGFloat = 12
  static let maxImagesPerRow = 9

  /// Dynamic Type 字体组（UIFontMetrics 跟随系统内容尺寸档；fontScale 为
  /// 应用内阅读字号倍率，按 fontSize×fontScale 消费）。
  struct Fonts {
    let displayName: UIFont
    let handle: UIFont
    let time: UIFont
    let ip: UIFont
    let title: UIFont
    let readTitle: UIFont
    let abstract: UIFont
    let showMore: UIFont
    let quoteForum: UIFont
    let quoteTitle: UIFont
    let quoteContent: UIFont
    let chipText: UIFont
    let actionText: UIFont
    let bannerText: UIFont
    let badge: UIFont

    init(fontScale: CGFloat, forumStyle: Bool = false, scene: TiebaFeedScene = .standard) {
      displayName = Self.scaled(size: scene.isExplore ? 17 : 15.5,
        weight: scene.isExplore ? .semibold : .medium, style: .subheadline, scale: fontScale)
      handle = Self.scaled(size: 12, weight: .regular, style: .footnote, scale: fontScale)
      // 时间 / 吧名 / IP / 计数：等宽数字，滚动时数字宽度恒定不抖。
      time = Self.scaledMonospacedDigit(size: 12, weight: .regular, style: .footnote, scale: fontScale)
      ip = Self.scaledMonospacedDigit(size: 12, weight: .regular, style: .footnote, scale: fontScale)
      title = Self.scaled(size: scene.isExplore ? 18 : 17, weight: .semibold, style: .headline, scale: fontScale)
      readTitle = scene.isExplore ? Self.scaled(size: 18, weight: .regular, style: .headline, scale: fontScale) : title
      // 吧页连续阅读流：正文 15.5（规范 15–16），仅 forumStyle 生效。
      abstract = Self.scaled(
        size: scene.isExplore ? 16 : (forumStyle ? 15 : 14.5),
        weight: .regular,
        style: .subheadline,
        scale: fontScale
      )
      showMore = Self.scaled(size: 14, weight: .semibold, style: .subheadline, scale: fontScale)
      quoteForum = Self.scaled(size: 12, weight: .semibold, style: .footnote, scale: fontScale)
      quoteTitle = Self.scaled(size: 14, weight: .semibold, style: .subheadline, scale: fontScale)
      quoteContent = Self.scaled(size: 14, weight: .regular, style: .subheadline, scale: fontScale)
      chipText = Self.scaled(size: 13, weight: .regular, style: .footnote, scale: fontScale)
      actionText = Self.scaledMonospacedDigit(size: 12.5, weight: .medium, style: .footnote, scale: fontScale)
      bannerText = Self.scaled(size: 13, weight: .medium, style: .footnote, scale: fontScale)
      badge = Self.scaled(size: 11, weight: .semibold, style: .caption2, scale: fontScale)
    }

    private static func scaled(
      size: CGFloat,
      weight: UIFont.Weight,
      style: UIFont.TextStyle,
      scale: CGFloat
    ) -> UIFont {
      let base = UIFont.systemFont(ofSize: size * max(scale, 0.1), weight: weight)
      return UIFontMetrics(forTextStyle: style).scaledFont(for: base)
    }

    /// 等宽数字档（时间/吧名/IP/计数）。C 队尚未提供 `TiebaFont.monospacedDigit`
    /// 便捷入口，这里按同一套 UIFontMetrics 口径局部实现（报告已列为跨域建议）。
    private static func scaledMonospacedDigit(
      size: CGFloat,
      weight: UIFont.Weight,
      style: UIFont.TextStyle,
      scale: CGFloat
    ) -> UIFont {
      let base = UIFont.monospacedDigitSystemFont(ofSize: size * max(scale, 0.1), weight: weight)
      return UIFontMetrics(forTextStyle: style).scaledFont(for: base)
    }
  }

  /// 与 typographyStyles 的显式 lineHeight 对齐（×fontScale 后过 UIFontMetrics）。
  struct LineHeights {
    let subhead: CGFloat
    let title: CGFloat
    let abstract: CGFloat
    let quoteForum: CGFloat
    let quoteTitle: CGFloat
    let quoteContent: CGFloat
    let chipText: CGFloat
    let actionText: CGFloat
    let bannerText: CGFloat

    init(fontScale: CGFloat, forumStyle: Bool = false, scene: TiebaFeedScene = .standard) {
      subhead = Self.scaled(scene.isExplore ? 20 : 18, style: .subheadline, scale: fontScale)
      title = Self.scaled(scene.isExplore ? 26 : 25, style: .headline, scale: fontScale)
      abstract = Self.scaled(scene.isExplore ? 23 : (forumStyle ? 22 : 20.5), style: .subheadline, scale: fontScale)
      quoteForum = Self.scaled(17, style: .footnote, scale: fontScale)
      quoteTitle = Self.scaled(20, style: .subheadline, scale: fontScale)
      quoteContent = Self.scaled(20, style: .subheadline, scale: fontScale)
      chipText = Self.scaled(18, style: .footnote, scale: fontScale)
      actionText = Self.scaled(17, style: .footnote, scale: fontScale)
      bannerText = Self.scaled(18, style: .footnote, scale: fontScale)
    }

    private static func scaled(_ height: CGFloat, style: UIFont.TextStyle, scale: CGFloat) -> CGFloat {
      ceil(UIFontMetrics(forTextStyle: style).scaledValue(for: height * max(scale, 0.1)))
    }
  }

  // ── 排版缓存 ──
  // 每个行模型 init 都经 geometry() 重建 Fonts(14 属性)+LineHeights(9 属性)，
  // 每次 scaledFont/scaledValue 都是一次 UIFontMetrics descriptor 匹配；而
  // fontScale 取值域极小（偏好 0.8–2.0，通常恒 1）——一页 20 行 ≈ 280 次重复
  // 解析。按 fontScale 缓存，系统字号档变化整体失效（UIFont 不可变、CGFloat
  // 值线程安全；测量在后台队列，访问走锁）。
  private struct TypographyKey: Hashable {
    let fontScale: CGFloat
    let forumStyle: Bool
    let scene: TiebaFeedScene
  }

  private static let typographyLock = NSLock()
  nonisolated(unsafe) private static var fontsCache: [TypographyKey: Fonts] = [:]
  nonisolated(unsafe) private static var lineHeightsCache: [TypographyKey: LineHeights] = [:]

  private static let typographyCacheReset: Void = {
    NotificationCenter.default.addObserver(
      forName: UIContentSizeCategory.didChangeNotification,
      object: nil,
      queue: .main
    ) { _ in
      typographyLock.withLock {
        fontsCache.removeAll()
        lineHeightsCache.removeAll()
      }
    }
    return ()
  }()

  static func geometry(
    containerWidth: CGFloat,
    fontScale: CGFloat,
    forumStyle: Bool = false,
    scene: TiebaFeedScene = .standard
  ) -> Geometry {
    _ = typographyCacheReset
    let width = max(containerWidth, 0)
    // 吧页连续流：固定页面边距 16 + 无卡面 padding + 帖间上下 8（相邻行 16pt）
    // + 底部 1px hairline + 操作栏 44 高 / 图标 18；其余页面逐值沿用既有全局常量。
    let marginH: CGFloat = forumStyle ? TiebaDesignSystem.Space.m : cardMarginH
    let marginV: CGFloat = forumStyle ? TiebaDesignSystem.Space.s : cardMarginV
    let paddingX: CGFloat = forumStyle ? 0 : cardPaddingX
    let paddingTop: CGFloat = scene.isExplore ? 16 : (forumStyle ? 14 : cardPaddingTop)
    let paddingBottom: CGFloat = scene.isExplore ? 14 : (forumStyle ? 12 : cardPaddingBottom)
    let radius: CGFloat = forumStyle ? 0 : cardRadius
    let hairline = forumStyle ? true : drawsRowHairline
    let cardWidth = max(width - marginH * 2, 0)
    let contentWidth = max(cardWidth - paddingX * 2, 0)
    let contentIndent = scene.avatarSize + avatarGap
    let textColumnWidth = max(contentWidth - contentIndent, 0)
    let typography = cachedTypography(fontScale: fontScale, forumStyle: forumStyle, scene: scene)
    return Geometry(
      containerWidth: width,
      cardWidth: cardWidth,
      contentWidth: contentWidth,
      textColumnWidth: textColumnWidth,
      stripViewportWidth: cardWidth,
      stripLeadInset: paddingX + contentIndent,
      fontScale: fontScale,
      fonts: typography.fonts,
      lineHeights: typography.lineHeights,
      forumStyle: forumStyle,
      scene: scene,
      cardMarginH: marginH,
      cardMarginV: marginV,
      cardPaddingX: paddingX,
      cardPaddingTop: paddingTop,
      cardPaddingBottom: paddingBottom,
      cardRadius: radius,
      drawsRowHairline: hairline,
      paragraphGap: scene.isExplore ? 5 : 4,
      showMoreGap: forumStyle ? TiebaDesignSystem.Space.xs : 2,
      contentColumnGap: 8,
      flushContentTopGap: scene.isExplore ? 10 : Self.flushContentTopGap,
      actionRowMinHeight: 44,
      actionIconSize: forumStyle ? 18 : Self.actionIconSize,
      actionRowTopGap: 0,
      actionGroupGap: forumStyle ? TiebaDesignSystem.Space.m : Self.actionGroupGap
    )
  }

  private static func cachedTypography(
    fontScale: CGFloat,
    forumStyle: Bool,
    scene: TiebaFeedScene
  ) -> (fonts: Fonts, lineHeights: LineHeights) {
    let key = TypographyKey(fontScale: fontScale, forumStyle: forumStyle, scene: scene)
    return typographyLock.withLock {
      let fonts: Fonts
      if let cached = fontsCache[key] {
        fonts = cached
      } else {
        fonts = Fonts(fontScale: fontScale, forumStyle: forumStyle, scene: scene)
        fontsCache[key] = fonts
      }
      let lineHeights: LineHeights
      if let cached = lineHeightsCache[key] {
        lineHeights = cached
      } else {
        lineHeights = LineHeights(fontScale: fontScale, forumStyle: forumStyle, scene: scene)
        lineHeightsCache[key] = lineHeights
      }
      return (fonts, lineHeights)
    }
  }

  // ── 跨文件分片共享的静态存储 ──
  // extension 不能声明存储属性（含 static stored），故以下静态量留在主文件，
  // 由 +Text 分片跨文件读写（因此 private → internal，仅放宽必需）。

  /// 高亮色：跟随主题强调色（`TiebaChromeTheme.current.tint`）——不硬编码任何 RGB。
  /// 用动态色（解析推迟到画布 bake 时），换肤/深浅档变化由 TiebaFeedRowView 的
  /// refreshDynamicLayerColors() 失效画布缓存后自动重烘，无需重建模型。
  static let highlightColor = UIColor { _ in
    TiebaChromeTheme.current.tint
  }

  /// 徽章位图缓存（键 = 文案 + 解析后颜色 + 字号/行高）。测量在后台、绘制在主线程，
  /// 因此用锁保护；位图与属性串都不可变，取用安全。
  static let microBadgeLock = NSLock()
  nonisolated(unsafe) static var microBadgeCache: [String: NSAttributedString] = [:]

}
