// 从 TiebaRowMetrics.swift 拆出（H10 千行文件拆分）：测量块 / 帧计划 / 共享布局几何。
// 纯搬运：整类型逐字搬走。

// MARK: - 测量块

/// 一行的各块高度与单行文本宽度（测量一次；plan() 只用它做算术）。
import UIKit

nonisolated struct TiebaFeedRowBlocks {
  let isBanner: Bool
  /// 右上角「更多」钮是否存在（决定名字行可用宽度让位 menuButtonSize + gap，
  /// 与 TweetCard headerRow 里 closeButton 参与 flex 布局同几何）。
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
  /// 「显示更多」的**命中**矩形（文本矩形外扩 6pt，等价 TweetCard 的 hitSlop=6；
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
  /// 右上角 26×26 菜单钮（TweetCard styles.closeButton）；无菜单行为 nil。
  let menuButtonFrame: CGRect?
  // 置顶横幅
  let bannerIconFrame: CGRect?
  let bannerBadgeFrame: CGRect?
  let bannerTextFrame: CGRect?
}

// MARK: - 共享布局（测量与绘制的单一几何来源）

/// 与 TweetCard.tsx / MediaPager.tsx 常量逐一对齐；测量与绘制都必须经这里取
/// 几何，禁止在行视图里另算一套（文本列宽不一致是"截断/超高"类 bug 的根源）。
nonisolated enum TiebaFeedRowLayout {
  // TweetCard.tsx 常量
  /// 左右边距 16：与首页关注吧网格（sectionInset 16）、最近访问条一致，
  /// 也是系统 inset 列表的标准档。原 10 与页面其余部分对不齐（2026-09-19）。
  // 设计风格统一从这里出：扁平档 = 内容通栏 + 行底 hairline；卡片档 = 白卡浮在
  // 中性页面底上。禁止在行视图里另写一套边距（测量/绘制必须同源）。
  static var cardMarginH: CGFloat { TiebaListAppearance.isFlat ? 0 : 16 }
  /// 帖间距：扁平档上下各 6pt ⇒ 相邻两帖之间 12pt 呼吸 + 1px 发际线（style.txt §信息流）。
  static var cardMarginV: CGFloat { TiebaListAppearance.isFlat ? 6 : 4 }
  static var cardPaddingX: CGFloat { TiebaListAppearance.isFlat ? 16 : 12 }
  static var cardPaddingTop: CGFloat { TiebaListAppearance.isFlat ? 12 : 12 }
  static var cardPaddingBottom: CGFloat { TiebaListAppearance.isFlat ? 10 : 8 }
  /// 行卡面圆角：扁平档没有卡面，自然为 0；卡片档跟随设计令牌（文档：16pt）。
  static var cardRadius: CGFloat { TiebaListAppearance.isFlat ? 0 : TiebaDesignSystem.Radius.card }
  /// 扁平档在行底画 1 物理像素 hairline；卡片档靠间距分隔，不画。
  static var drawsRowHairline: Bool { TiebaListAppearance.isFlat }
  /// 发际线左右缩进：扁平档 1px 分隔线从卡片内边距（16pt）起画，不顶到屏幕边。
  static let rowHairlineInset: CGFloat = 16

  // ── 媒体圆角（style.txt：图片/视频 10pt 圆角；卡片档必须与卡面同心）──
  /// 媒体统一圆角常量（A 队列表预取/下采样也引用这一处，避免两套数字）。
  static let mediaCornerRadius: CGFloat = 10
  /// 卡片档内图圆角：外圆角 − 卡内边距（同心圆）；扁平档没有外卡面，直接 10。
  static var cardMediaCornerRadius: CGFloat {
    TiebaListAppearance.isFlat
      ? mediaCornerRadius
      : TiebaDesignSystem.concentric(TiebaDesignSystem.Radius.card, inset: cardPaddingX)
  }

  // ── 头部（紧凑单行：24pt 头像 + 13.5pt 昵称 + 12pt 等宽元信息）──
  static let avatarSize: CGFloat = 24
  static let avatarCornerRadius: CGFloat = 12
  static let avatarGap: CGFloat = 8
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
  /// 标题 / 摘要默认行数上限（style.txt：标题最多 2 行、摘要 2–3 行）。
  static let titleMaxLines = 2
  static let abstractMaxLines = 3
  /// 折叠候选的字数阈值（weightedTextLength：CJK 记 1、其余记 0.5）= 上游 TweetCard 原值，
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
  /// 操作栏顶部间距（对齐 TweetCard 的 actionRow.marginTop = 2）。
  static let actionRowTopGap: CGFloat = 2
  static let quotePadding: CGFloat = 10
  static let quoteGap: CGFloat = 3
  static let chipPadding: CGFloat = 4
  static let chipAvatarSize: CGFloat = 20
  static let chipGap: CGFloat = 8
  static let headerTextGap: CGFloat = 4
  /// 昵称与元信息之间的统一分隔（style.txt：`· 5小时前 · 广东`）。
  static let metaSeparator = " · "
  /// 精 / 置顶微徽章（位图内绘：4pt 微圆角实底，随字号档取行高）。
  static let microBadgeCornerRadius: CGFloat = 4
  static let microBadgePaddingH: CGFloat = 5
  static let microBadgeTextGap: CGFloat = 3
  static let microBadgeImageScale: CGFloat = 3
  /// 右上角菜单钮（TweetCard styles.closeButton width/height 26）。
  static let menuButtonSize: CGFloat = 26
  static let bannerPaddingH: CGFloat = 16
  static let bannerPaddingV: CGFloat = 11
  static let bannerIconSize: CGFloat = 15
  static let bannerGap: CGFloat = 8
  // MediaPager.tsx 常量
  static let mediaHeightMax: CGFloat = 420
  static let mediaFallbackHeight: CGFloat = 240
  static let stripHeightMin: CGFloat = 160
  static let stripHeightMax: CGFloat = 300
  static let stripGap: CGFloat = 4
  static let longImageRatio: CGFloat = 2.4
  static let maxImagesPerRow = 9

  /// Dynamic Type 字体组（UIFontMetrics 跟随系统内容尺寸档；fontScale 为
  /// 应用内阅读字号倍率，RN 侧以 fontSize×fontScale 消费）。
  struct Fonts {
    let displayName: UIFont
    let handle: UIFont
    let time: UIFont
    let ip: UIFont
    let title: UIFont
    let abstract: UIFont
    let showMore: UIFont
    let quoteForum: UIFont
    let quoteTitle: UIFont
    let quoteContent: UIFont
    let chipText: UIFont
    let actionText: UIFont
    let bannerText: UIFont
    let badge: UIFont

    init(fontScale: CGFloat) {
      // 字阶（style.txt 信息流）：昵称 13.5 medium、标题 16 semibold/22、摘要 14.5/20、
      // 作者 13.5、元信息 12 等宽数字。原 17/15 的排版在通栏密度下太松。
      displayName = Self.scaled(size: 13.5, weight: .medium, style: .subheadline, scale: fontScale)
      handle = Self.scaled(size: 12, weight: .regular, style: .footnote, scale: fontScale)
      // 时间 / 吧名 / IP / 计数：等宽数字，滚动时数字宽度恒定不抖。
      time = Self.scaledMonospacedDigit(size: 12, weight: .regular, style: .footnote, scale: fontScale)
      ip = Self.scaledMonospacedDigit(size: 12, weight: .regular, style: .footnote, scale: fontScale)
      title = Self.scaled(size: 16, weight: .semibold, style: .headline, scale: fontScale)
      abstract = Self.scaled(size: 14.5, weight: .regular, style: .subheadline, scale: fontScale)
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

    init(fontScale: CGFloat) {
      subhead = Self.scaled(18, style: .subheadline, scale: fontScale)
      title = Self.scaled(22, style: .headline, scale: fontScale)
      abstract = Self.scaled(20, style: .subheadline, scale: fontScale)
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

  /// 一行绘制所需的全部几何。测量与绘制各自调用一次，结果必须完全一致
  ///（同一容器宽度 + 同一 fontScale → 纯函数）。
  struct Geometry {
    let containerWidth: CGFloat
    let cardWidth: CGFloat
    /// 卡片内容区宽（cardWidth - 左右 padding）。
    let contentWidth: CGFloat
    /// 文本列宽 W_c（= 内容区宽 - 头像缩进）：标题/摘要/引用/单图/图片带宽的单一来源。
    let textColumnWidth: CGFloat
    /// 图片带视口宽（= 卡片盒宽，贴卡片左右边）。
    let stripViewportWidth: CGFloat
    /// 图片带内容左内边距（首图对齐文本列）。
    let stripLeadInset: CGFloat
    let fontScale: CGFloat
    let fonts: Fonts
    let lineHeights: LineHeights
  }

  // ── 排版缓存 ──
  // 每个行模型 init 都经 geometry() 重建 Fonts(14 属性)+LineHeights(9 属性)，
  // 每次 scaledFont/scaledValue 都是一次 UIFontMetrics descriptor 匹配；而
  // fontScale 取值域极小（偏好 0.8–2.0，通常恒 1）——一页 20 行 ≈ 280 次重复
  // 解析。按 fontScale 缓存，系统字号档变化整体失效（UIFont 不可变、CGFloat
  // 值线程安全；测量在后台队列，访问走锁）。
  private static let typographyLock = NSLock()
  nonisolated(unsafe) private static var fontsCache: [CGFloat: Fonts] = [:]
  nonisolated(unsafe) private static var lineHeightsCache: [CGFloat: LineHeights] = [:]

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

  static func geometry(containerWidth: CGFloat, fontScale: CGFloat) -> Geometry {
    _ = typographyCacheReset
    let width = max(containerWidth, 0)
    let cardWidth = max(width - cardMarginH * 2, 0)
    let contentWidth = max(cardWidth - cardPaddingX * 2, 0)
    let textColumnWidth = max(contentWidth - contentIndent, 0)
    let typography = cachedTypography(fontScale: fontScale)
    return Geometry(
      containerWidth: width,
      cardWidth: cardWidth,
      contentWidth: contentWidth,
      textColumnWidth: textColumnWidth,
      stripViewportWidth: cardWidth,
      stripLeadInset: cardPaddingX + contentIndent,
      fontScale: fontScale,
      fonts: typography.fonts,
      lineHeights: typography.lineHeights
    )
  }

  private static func cachedTypography(fontScale: CGFloat) -> (fonts: Fonts, lineHeights: LineHeights) {
    typographyLock.withLock {
      let fonts: Fonts
      if let cached = fontsCache[fontScale] {
        fonts = cached
      } else {
        fonts = Fonts(fontScale: fontScale)
        fontsCache[fontScale] = fonts
      }
      let lineHeights: LineHeights
      if let cached = lineHeightsCache[fontScale] {
        lineHeights = cached
      } else {
        lineHeights = LineHeights(fontScale: fontScale)
        lineHeightsCache[fontScale] = lineHeights
      }
      return (fonts, lineHeights)
    }
  }

  /// 文本可用宽度（唯一的宽度换算入口）。
  static func textColumnWidth(containerWidth: CGFloat) -> CGFloat {
    max(max(containerWidth - cardMarginH * 2, 0) - cardPaddingX * 2 - contentIndent, 0)
  }

  /// 固定行高 + 顶部对齐绘制时，单行文本的**基线**相对框顶的偏移。
  ///
  /// CoreText 把字形在行盒里垂直居中（行盒高 = lineHeight）：基线位置 =
  /// 居中留白 + ascent。不同字号的 ascent/descent 不同，同框高下基线会差 1–2pt，
  /// 于是「名字 17pt + 元信息 13pt」并排时元信息看起来偏高、不居中（issue #16 反馈
  /// 「发帖于这行字没有与发帖人的名字中线居中对齐」）。让元信息按基线差值下移即可。
  static func baselineOffsetFromTop(font: UIFont, lineHeight: CGFloat) -> CGFloat {
    let glyphHeight = font.ascender - font.descender
    return max((lineHeight - glyphHeight) / 2, 0) + font.ascender
  }

  /// 单图高度：round(clamp(W_c × h/w, 1, 520))（MediaPager heightOf）。
  static func singleMediaHeight(for media: TiebaFeedRowMedia, columnWidth: CGFloat) -> CGFloat {
    let ratio = media.height > 0 && media.width > 0 ? CGFloat(media.height / media.width) : 1
    let width = columnWidth > 0 ? columnWidth : 300
    return (min(max(width * max(ratio, 0.01), 1), mediaHeightMax)).rounded()
  }

  /// 多图带行高：round(clamp(min(W_c / rᵢ), 160, 340))（MultiImageStrip）。
  static func stripHeight(for media: [TiebaFeedRowMedia], columnWidth: CGFloat) -> CGFloat {
    let width = columnWidth > 0 ? columnWidth : 300
    let natural = media.map { width / max($0.aspectRatio, 0.01) }
    let base = natural.min() ?? mediaFallbackHeight
    return min(max(base, stripHeightMin), stripHeightMax).rounded()
  }

  /// Issue #5 网格几何（动态页/吧页/帖子页同一套口径，见 TiebaPostRowPlan 的网格分支）：
  /// 2 张并排 / 3–4 张四宫格 / 5 张以上六宫格，最多排 6 格，第 6 格挂 +N。
  /// 格子恒为正方形：九宫格类排布的阅读预期是等大方块，按各图自身比例会排成锯齿。
  ///
  /// 高度与每格 frame 必须由**同一个函数**算出来（测量在后台、布局在主线程），
  /// 各算各的就会出现「行高比内容矮 1pt」这类只在特定宽度复现的裂缝。
  static func gridMetrics(
    forCount count: Int,
    columnWidth: CGFloat
  ) -> (columns: Int, rows: Int, side: CGFloat, height: CGFloat) {
    let cells = min(max(count, 1), TiebaPostRowLayout.gridMaxCells)
    let columns = cells <= 2 ? cells : (cells <= 4 ? 2 : 3)
    let rows = (cells + columns - 1) / columns
    let spacing = TiebaPostRowLayout.gridSpacing
    let width = columnWidth > 0 ? columnWidth : 300
    let side = max((width - CGFloat(columns - 1) * spacing) / CGFloat(columns), 1)
    let height = max(CGFloat(rows) * side + CGFloat(max(rows - 1, 0)) * spacing, 1)
    return (columns, rows, side, height)
  }

  /// 段落属性串（正文/摘要/引用/名字/时间…全行走这一个入口）。
  ///
  /// ⚠️ **段落的 lineBreakMode 必须是 .byWordWrapping，不能写 .byTruncatingTail**
  ///（2026-10-06 用户报「正文过长只以 ... 隐藏、没有加载更多按钮、标题与图片之间大片空白」）：
  /// 段落的截断档会盖住容器的 maximumNumberOfLines（TextKit 实测）——整段排版**直接塌成
  /// 一行**，usedRect 也只报一行。于是：
  ///   · 截断判据（TiebaRowText.measure 的 truncated）永远为假 ⇒ 折叠/展开永不触发、
  ///     「加载更多」永远不出现（用户报的第一句）；
  ///   · 行高按 1 行算、绘制也只画 1 行 +「…」，而模型可能已按多行预留了高度 ⇒ 预留而没画的
  ///     那几行就是用户看到的空白（用户报的第二句）。
  /// 截断职责只在两处，别再往段落里塞：测量期 = 容器的 lineBreakMode / maximumNumberOfLines
  ///（TiebaRowText.measure），绘制期 = .truncatesLastVisibleLine（TiebaFeedGraphics.draw）。
  static func makeAttributed(
    text: String,
    font: UIFont,
    color: UIColor,
    lineHeight: CGFloat
  ) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = lineHeight
    paragraph.maximumLineHeight = lineHeight
    paragraph.lineBreakMode = .byWordWrapping
    return NSAttributedString(
      string: text,
      attributes: [
        .font: font,
        .foregroundColor: color,
        .paragraphStyle: paragraph,
      ]
    )
  }

  // MARK: - 微徽章（精 / 置顶：位图内绘 4pt 微圆角实底）

  /// 徽章位图缓存（键 = 文案 + 解析后颜色 + 字号/行高）。测量在后台、绘制在主线程，
  /// 因此用锁保护；位图与属性串都不可变，取用安全。
  private static let microBadgeLock = NSLock()
  nonisolated(unsafe) private static var microBadgeCache: [String: NSAttributedString] = [:]

  /// 「精品」等文字徽章：先烘成 4pt 微圆角实底位图，再作为 NSTextAttachment 塞进
  /// 属性串——画布（TiebaFeedGraphics 的 `attributed.draw`）按普通字形绘制，不新增
  /// 视图、不触发离屏阴影，TiebaFeedBitmapBaker 零改动（style.txt 第 8 条）。
  ///
  /// 宽高只由文案/字号/行高决定、与颜色无关：测量期用占位色定宽，绘制期按当前色板
  /// 取同尺寸徽章 ⇒ 换主题不改变排版（只是重取一张位图）。
  static func microBadge(
    text: String,
    color: UIColor,
    font: UIFont,
    lineHeight: CGFloat
  ) -> NSAttributedString {
    let resolved = color.resolvedColor(with: UITraitCollection.current)
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var alpha: CGFloat = 0
    _ = resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    // 徽章高 = 行高 − 6（贴住文字行盒、不撑破行高）；文字 11pt semibold 白色。
    let badgeHeight = max(lineHeight - 6, 12)
    let badgeFont = UIFont.systemFont(ofSize: min(max(badgeHeight - 5, 9), 11), weight: .semibold)
    let textWidth = ceil(TiebaRowText.singleLineWidth(text, font: badgeFont))
    let badgeWidth = ceil(textWidth + microBadgePaddingH * 2)
    let key = "\(text)|\(badgeWidth)x\(badgeHeight)|\(UInt32(red * 255))-\(UInt32(green * 255))-\(UInt32(blue * 255))-\(UInt32(alpha * 255))"

    return microBadgeLock.withLock {
      if let cached = microBadgeCache[key] { return cached }
      let format = UIGraphicsImageRendererFormat()
      format.opaque = false
      format.scale = microBadgeImageScale
      let renderer = UIGraphicsImageRenderer(
        size: CGSize(width: badgeWidth, height: badgeHeight),
        format: format
      )
      let image = renderer.image { context in
        let rect = CGRect(x: 0, y: 0, width: badgeWidth, height: badgeHeight)
        let path = UIBezierPath(roundedRect: rect, cornerRadius: microBadgeCornerRadius)
        resolved.setFill()
        context.cgContext.addPath(path.cgPath)
        context.cgContext.fillPath()
        let attributed = NSAttributedString(
          string: text,
          attributes: [
            .font: badgeFont,
            .foregroundColor: UIColor.white,
          ]
        )
        let textSize = attributed.size()
        attributed.draw(
          at: CGPoint(
            x: (badgeWidth - textSize.width) / 2,
            y: (badgeHeight - textSize.height) / 2
          )
        )
      }
      let attachment = NSTextAttachment()
      attachment.image = image
      // 以行盒基线为基准微调：capHeight 居中口径（徽章放低一点，与 16pt 标题
      // 的 x-height 居中，而不是贴着行盒顶）。
      attachment.bounds = CGRect(
        x: 0,
        y: (font.capHeight - badgeHeight) / 2,
        width: badgeWidth,
        height: badgeHeight
      )
      let attributed = NSAttributedString(attachment: attachment)
      microBadgeCache[key] = attributed
      if microBadgeCache.count > 64 { microBadgeCache.removeAll() }
      return attributed
    }
  }

  /// 帧计划（纯算术）。测量期用它算总高，绘制期用它摆子视图 —— 同一函数，
  /// 保证"测多少、画多少"。
  static func plan(blocks: TiebaFeedRowBlocks, geometry: Geometry) -> TiebaFeedRowLayoutPlan {
    let cardX = cardMarginH
    let cardY = cardMarginV
    let innerX = cardX + cardPaddingX
    // 正文列与头像左对齐（不缩进），宽度取整内容宽度；issue #16 搜索卡起头，
    // 之后推广到所有帖子卡（行字典 `flushContent` + 偏好 `cardContentFlush`）。
    // 关闭该档或未标记的行保持「正文列缩进到头像右侧」的既有排版。
    let contentX = blocks.flushContent ? innerX : innerX + contentIndent
    let contentW = blocks.flushContent ? geometry.contentWidth : geometry.textColumnWidth
    let cardW = geometry.cardWidth

    if blocks.isBanner {
      let height = blocks.bannerHeight
      // TopBanner.marginVertical = 2（与卡片行不同，勿共用 cardMarginV）。
      let frame = CGRect(x: 0, y: 2, width: geometry.containerWidth, height: height)
      let midY = frame.midY
      let iconX = bannerPaddingH
      let iconFrame = CGRect(
        x: iconX,
        y: midY - bannerIconSize / 2,
        width: bannerIconSize,
        height: bannerIconSize
      )
      let badgeWidth = blocks.bannerBadgeWidth
      let badgeHeight = geometry.lineHeights.quoteForum + 4
      let badgeFrame = CGRect(
        x: iconFrame.maxX + bannerGap,
        y: midY - badgeHeight / 2,
        width: badgeWidth,
        height: badgeHeight
      )
      let textX = badgeFrame.maxX + bannerGap
      let textFrame = CGRect(
        x: textX,
        y: frame.minY,
        width: max(frame.maxX - bannerPaddingH - textX, 0),
        height: height
      )
      return TiebaFeedRowLayoutPlan(
        rowHeight: height + 4,
        cardFrame: frame,
        avatarFrame: nil,
        displayNameFrame: nil,
        metaFrame: nil,
        ipFrame: nil,
        titleFrame: nil,
        abstractFrame: nil,
        showMoreFrame: nil,
        showMoreTextFrame: nil,
        mediaFrame: nil,
        mediaItemFrames: [],
        mediaContentWidth: 0,
        quoteFrame: nil,
        quoteForumFrame: nil,
        quoteTitleFrame: nil,
        quoteContentFrame: nil,
        naturalTitleHeight: nil,
        naturalAbstractHeight: nil,
        naturalQuoteContentHeight: nil,
        chipFrame: nil,
        chipAvatarFrame: nil,
        chipTextFrame: nil,
        actionRowFrame: nil,
        actionButtonFrames: [],
        actionIconFrames: [],
        actionLabelFrames: [],
        menuButtonFrame: nil,
        bannerIconFrame: iconFrame,
        bannerBadgeFrame: badgeFrame,
        bannerTextFrame: textFrame
      )
    }

    // ── 头部 ──
    let headerTop = cardY + cardPaddingTop
    let nameRowHeight = geometry.lineHeights.subhead
    // AX1+：名字与时间/句柄拆成上下两行，避免把「发帖于…」挤成省略号。
    // issue #16：搜索卡恒走两行头部（名字 / 时间·吧名），与 AX 分支同一套几何。
    let stacksHeaderForAccessibility = blocks.searchStyle
      || geometry.fonts.displayName.pointSize >= 28
    let hasMeta = blocks.handleWidth != nil || blocks.timeWidth != nil
    let ipHeight = geometry.fonts.ip.lineHeight
    let stackedContentHeight = nameRowHeight
      + (stacksHeaderForAccessibility && hasMeta ? 1 + nameRowHeight : 0)
      + (blocks.ipWidth == nil ? 0 : 1 + ipHeight)
    let headerHeight = stacksHeaderForAccessibility
      ? max(TiebaFeedRowLayout.avatarSize, stackedContentHeight)
      : blocks.headerHeight
    let avatarFrame = CGRect(x: innerX, y: headerTop, width: avatarSize, height: avatarSize)
    let nameContentHeight = nameRowHeight + (blocks.ipWidth == nil ? 0 : 1 + ipHeight)
    let nameTop = stacksHeaderForAccessibility
      ? headerTop
      : headerTop + max((headerHeight - nameContentHeight) / 2, 0)
    // 右上角「更多」钮在 headerRow 里参与 flex 布局（26pt +
    // headerRow gap 10），名字行可用宽度必须让位，否则长名会压到按钮下面。
    let menuButtonFrame: CGRect? = blocks.showsMenu
      ? CGRect(
          x: innerX + geometry.contentWidth - menuButtonSize,
          y: headerTop,
          width: menuButtonSize,
          height: menuButtonSize
        )
      : nil
    // 名字列左界：普通行 = 正文列（已含头像缩进）；搜索卡正文列贴着头像左边，
    // 名字/元信息仍要让开头像 + 间距，否则会和头像重叠。
    let nameX = blocks.flushContent ? innerX + contentIndent : contentX
    let nameRowWidth = max(contentW - (nameX - contentX), 0)
    let availableNameWidth = max(
      nameRowWidth - (blocks.showsMenu ? menuButtonSize + headerTextGap : 0),
      0
    )

    let displayNameWidth = min(blocks.displayNameWidth, availableNameWidth)
    let displayNameFrame = CGRect(x: nameX, y: nameTop, width: displayNameWidth, height: nameRowHeight)
    // 名字行的硬右界 = nameX + availableNameWidth（让位 × 钮后与 RN 的
    // nameCol 宽一致）；handle/time 依次排在 displayName 之后、超宽即截断。
    let nameRowRight = nameX + availableNameWidth
    var nameCursor = displayNameFrame.maxX
    // 元信息（@昵称 + 时间）是**一个** label：宽度 = 两段自然宽 + 段间 4pt（段间空隙
    // 由模型侧烘进 kern，见 metaAttributed）。只有一段时不含段间空隙。
    var metaFrame: CGRect?
    let handleWidth = blocks.handleWidth ?? 0
    let timeWidth = blocks.timeWidth ?? 0
    if hasMeta {
      if stacksHeaderForAccessibility {
        metaFrame = CGRect(
          x: nameX,
          y: displayNameFrame.maxY + 1,
          width: nameRowWidth,
          height: nameRowHeight
        )
        nameCursor = nameX
      } else {
        let x = nameCursor + headerTextGap
        let gapBetween = (blocks.handleWidth != nil && blocks.timeWidth != nil) ? headerTextGap : 0
        let width = max(min(handleWidth + gapBetween + timeWidth, nameRowRight - x), 0)
        // 名字（17pt）与元信息（13pt）同框高并排：字号不同 ⇒ 基线差约 1.5pt，
        // 元信息要按基线差值下移，否则「发帖于…」看起来比名字高、中线不齐。
        let metaBaselineShift = max(
          TiebaFeedRowLayout.baselineOffsetFromTop(
            font: geometry.fonts.displayName, lineHeight: nameRowHeight
          ) - TiebaFeedRowLayout.baselineOffsetFromTop(
            font: geometry.fonts.time, lineHeight: nameRowHeight
          ),
          0
        )
        metaFrame = CGRect(
          x: x, y: nameTop + metaBaselineShift, width: width, height: nameRowHeight
        )
        nameCursor = x + width
      }
    }
    var ipFrame: CGRect?
    if blocks.ipWidth != nil {
      let y: CGFloat
      if stacksHeaderForAccessibility, let metaFrame {
        y = metaFrame.maxY + 1
      } else {
        y = nameTop + nameRowHeight + 1
      }
      ipFrame = CGRect(x: nameX, y: y, width: nameRowWidth, height: ipHeight)
    }

    // ── 内容列（顺序与 TweetCard contentCol 子节点一致：正文 → 媒体 → 引用 → chip → 操作栏）──
    // 两行头部（AX 放大字号 / 搜索卡）时，名字行与元信息行实际只排到
    // stackedContentHeight，而 headerHeight 取 max(avatarSize, …) 可能比它高：
    // 直接按 headerHeight 落正文会让标题压到「发帖于…」行上（issue #16 反馈
    // 「完全没有间隔」）。显式从头部实际排布高度之下起排；单行头部保持原公式。
    // 正文列贴着头像左边（flushContent）时，头像底边正好在正文列上方：不能再用
    // 单行头部的 -6pt 上提（那是给"缩进到名字列"的正文用的视觉对齐，flush 之后
    // 标题会顶到头像底边上，issue #16 反馈"标题完全贴着头像下边缘"）。flush 行
    // 统一按「头部实际高度与头像底边取大 + 12pt」起排。
    let flushContentTopGap = TiebaFeedRowLayout.flushContentTopGap
    var cursor: CGFloat
    if blocks.flushContent {
      let headerBottom = headerTop + max(headerHeight, TiebaFeedRowLayout.avatarSize, stackedContentHeight)
      cursor = headerBottom + flushContentTopGap
    } else if stacksHeaderForAccessibility {
      cursor = headerTop + stackedContentHeight + 8
    } else {
      cursor = headerTop + headerHeight + contentColumnTopOffset
    }
    var placedAny = false
    func nextChildY() -> CGFloat {
      if placedAny { cursor += contentColumnGap }
      placedAny = true
      return cursor
    }

    var titleFrame: CGRect?
    var abstractFrame: CGRect?
    var showMoreFrame: CGRect?
    var showMoreTextFrame: CGRect?
    if blocks.hasBody {
      var bodyY = nextChildY()
      if let titleHeight = blocks.titleHeight {
        titleFrame = CGRect(x: contentX, y: bodyY, width: contentW, height: titleHeight)
        bodyY += titleHeight
      }
      if let abstractHeight = blocks.abstractHeight {
        abstractFrame = CGRect(x: contentX, y: bodyY + 4, width: contentW, height: abstractHeight)
        bodyY += 4 + abstractHeight
      }
      if let showMoreHeight = blocks.showMoreHeight {
        let width = min(blocks.showMoreWidth ?? contentW, contentW)
        // 文本矩形 + 命中外扩（RN showMore 的 hitSlop=6）：命中框不得越出文本
        // 上下相邻块（上为摘要、下为 chip/操作栏，两侧各 6pt 的既有间距），
        // 故外扩 6 后按卡片左右界裁剪。
        let textFrame = CGRect(x: contentX, y: bodyY + 2, width: width, height: showMoreHeight)
        showMoreTextFrame = textFrame
        let slop: CGFloat = 6
        let clip = CGRect(
          x: innerX, y: textFrame.minY - slop,
          width: geometry.contentWidth, height: textFrame.height + slop * 2
        )
        showMoreFrame = textFrame.insetBy(dx: -slop, dy: -slop).intersection(clip)
        bodyY += 2 + showMoreHeight
      }
      cursor += blocks.bodyHeight
    }

    var mediaFrame: CGRect?
    var mediaItemFrames: [CGRect] = []
    var mediaContentWidth: CGFloat = 0
    if let mediaHeight = blocks.mediaHeight {
      let y = nextChildY()
      if blocks.mediaIsGrid {
        // Issue #5 网格：整块收进正文列（与单图同左界），格子在块内坐标里排。
        // 高度与格子尺寸都由 gridMetrics 算，和模型测量同源。
        let metrics = TiebaFeedRowLayout.gridMetrics(
          forCount: blocks.mediaGridCells,
          columnWidth: contentW
        )
        mediaFrame = CGRect(x: contentX, y: y, width: contentW, height: mediaHeight)
        let spacing = TiebaPostRowLayout.gridSpacing
        for index in 0..<blocks.mediaGridCells {
          mediaItemFrames.append(
            CGRect(
              x: CGFloat(index % metrics.columns) * (metrics.side + spacing),
              y: CGFloat(index / metrics.columns) * (metrics.side + spacing),
              width: metrics.side,
              height: metrics.side
            )
          )
        }
        mediaContentWidth = contentW
      } else if blocks.mediaIsStrip {
        // 多图带：视口贴卡片左右边（可滑入头像列空白区，卡片 overflow 裁切）；
        // 内容左内边距 = leadInset，首图与文本列左界对齐（搜索卡正文列贴头像边
        // ⇒ 首图也从卡片内边距起）。
        mediaFrame = CGRect(x: cardX, y: y, width: cardW, height: mediaHeight)
        var x = blocks.flushContent ? cardPaddingX : geometry.stripLeadInset
        for itemWidth in blocks.mediaItemWidths {
          mediaItemFrames.append(CGRect(x: x, y: 0, width: itemWidth, height: mediaHeight))
          x += itemWidth + stripGap
        }
        mediaContentWidth = mediaItemFrames.isEmpty
          ? 0
          : x - stripGap // 末图后无间距
      } else {
        // 单图 / 视频 poster 与正文左边界对齐，宽度也收进正文列；
        // 不再横跨头像列，避免图片和正文像两套无关的栅格。
        mediaFrame = CGRect(x: contentX, y: y, width: contentW, height: mediaHeight)
      }
      cursor += mediaHeight
    }

    var quoteFrame: CGRect?
    var quoteForumFrame: CGRect?
    var quoteTitleFrame: CGRect?
    var quoteContentFrame: CGRect?
    if let quoteHeight = blocks.quoteHeight {
      let y = nextChildY()
      quoteFrame = CGRect(x: contentX, y: y, width: contentW, height: quoteHeight)
      let innerWidth = max(contentW - quotePadding * 2, 0)
      var lineY = y + quotePadding
      if blocks.quoteForumHeight != nil {
        quoteForumFrame = CGRect(
          x: contentX + quotePadding,
          y: lineY,
          width: innerWidth,
          height: geometry.lineHeights.quoteForum
        )
        lineY += geometry.lineHeights.quoteForum + quoteGap
      }
      if blocks.quoteTitleHeight != nil {
        quoteTitleFrame = CGRect(
          x: contentX + quotePadding,
          y: lineY,
          width: innerWidth,
          height: geometry.lineHeights.quoteTitle
        )
        lineY += geometry.lineHeights.quoteTitle + quoteGap
      }
      if let contentHeight = blocks.quoteContentHeight {
        quoteContentFrame = CGRect(
          x: contentX + quotePadding,
          y: lineY,
          width: innerWidth,
          height: contentHeight
        )
      }
      cursor += quoteHeight
    }

    var chipFrame: CGRect?
    var chipAvatarFrame: CGRect?
    var chipTextFrame: CGRect?
    if let chipHeight = blocks.chipHeight, let chipWidth = blocks.chipWidth {
      let y = nextChildY()
      chipFrame = CGRect(x: contentX, y: y, width: chipWidth, height: chipHeight)
      let avatarY = y + (chipHeight - chipAvatarSize) / 2
      chipAvatarFrame = CGRect(x: contentX + chipPadding, y: avatarY, width: chipAvatarSize, height: chipAvatarSize)
      chipTextFrame = CGRect(
        x: chipAvatarFrame!.maxX + chipGap,
        y: y + (chipHeight - geometry.lineHeights.chipText) / 2,
        width: max(chipWidth - chipPadding * 2 - chipAvatarSize - chipGap - 4, 0) + 4,
        height: geometry.lineHeights.chipText
      )
      cursor += chipHeight
    }

    var actionRowFrame: CGRect?
    var actionButtonFrames: [CGRect] = []
    var actionIconFrames: [CGRect] = []
    var actionLabelFrames: [CGRect] = []
    if let actionHeight = blocks.actionHeight {
      // 视觉 28pt（style.txt：底栏从 ~40pt 压到 28pt 视觉高），热区仍抬到 44pt：
      // 热区上下各外扩，压进帖底留白（行高按视觉高结算，44pt 触摸区不撑高行）。
      let hitHeight = max(actionHeight, 44)
      let visualTop = nextChildY() + actionRowTopGap
      let hitTop = visualTop - (hitHeight - actionHeight) / 2
      actionRowFrame = CGRect(x: contentX, y: hitTop, width: contentW, height: hitHeight)
      let textWidths = [blocks.replyWidth, blocks.shareWidth, blocks.likeWidth]
      func pairWidth(_ index: Int) -> CGFloat {
        actionIconSize + actionIconGap + textWidths[index]
      }
      // 帧数组顺序保持 [回复, 分享, 点赞]（列表侧按序号分发命中，不能重排）；
      // 视觉位置按 style.txt：评论/点赞靠左成组（组间 24pt），分享收到右端。
      let replyX = contentX
      let likeX = replyX + pairWidth(0) + actionGroupGap
      let shareX = max(contentX + contentW - pairWidth(1), likeX + pairWidth(2) + actionGroupGap)
      let xs = [replyX, shareX, likeX]
      for i in 0..<3 {
        let iconX = xs[i]
        actionButtonFrames.append(CGRect(
          x: iconX,
          y: hitTop,
          width: max(pairWidth(i), 1),
          height: hitHeight
        ))
        actionIconFrames.append(CGRect(
          x: iconX,
          y: visualTop + (actionHeight - actionIconSize) / 2,
          width: actionIconSize,
          height: actionIconSize
        ))
        actionLabelFrames.append(CGRect(
          x: iconX + actionIconSize + actionIconGap,
          y: visualTop,
          width: textWidths[i],
          height: actionHeight
        ))
      }
      cursor += actionHeight + actionRowTopGap
    }

    let cardHeight = cursor + cardPaddingBottom - cardY
    return TiebaFeedRowLayoutPlan(
      rowHeight: cardHeight + cardMarginV * 2,
      cardFrame: CGRect(x: cardX, y: cardY, width: cardW, height: cardHeight),
      avatarFrame: avatarFrame,
      displayNameFrame: displayNameFrame,
      metaFrame: metaFrame,
      ipFrame: ipFrame,
      titleFrame: titleFrame,
      abstractFrame: abstractFrame,
      showMoreFrame: showMoreFrame,
      showMoreTextFrame: showMoreTextFrame,
      mediaFrame: mediaFrame,
      mediaItemFrames: mediaItemFrames,
      mediaContentWidth: mediaContentWidth,
      quoteFrame: quoteFrame,
      quoteForumFrame: quoteForumFrame,
      quoteTitleFrame: quoteTitleFrame,
      quoteContentFrame: quoteContentFrame,
      naturalTitleHeight: blocks.naturalTitleHeight,
      naturalAbstractHeight: blocks.naturalAbstractHeight,
      naturalQuoteContentHeight: blocks.naturalQuoteContentHeight,
      chipFrame: chipFrame,
      chipAvatarFrame: chipAvatarFrame,
      chipTextFrame: chipTextFrame,
      actionRowFrame: actionRowFrame,
      actionButtonFrames: actionButtonFrames,
      actionIconFrames: actionIconFrames,
      actionLabelFrames: actionLabelFrames,
      menuButtonFrame: menuButtonFrame,
      bannerIconFrame: nil,
      bannerBadgeFrame: nil,
      bannerTextFrame: nil
    )
  }
}

// MARK: - 行内配色（JS 主题下发）

/// JS 颜色串（'#RRGGBB' / '#RRGGBBAA' / 'rgb()' / 'rgba()'，即 colors.ts 的
/// 全部字面形态）→ UIColor。解析失败返回 nil（调用方保留既有默认值）。
public nonisolated func tiebaColor(from raw: String) -> UIColor? {
  let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  if value.hasPrefix("#") {
    var hex = String(value.dropFirst())
    if hex.count == 3 {
      hex = hex.map { "\($0)\($0)" }.joined()
    }
    guard hex.count == 6 || hex.count == 8, let number = UInt64(hex, radix: 16) else {
      return nil
    }
    let hasAlpha = hex.count == 8
    let r = CGFloat((number >> (hasAlpha ? 24 : 16)) & 0xFF) / 255
    let g = CGFloat((number >> (hasAlpha ? 16 : 8)) & 0xFF) / 255
    let b = CGFloat((number >> (hasAlpha ? 8 : 0)) & 0xFF) / 255
    let a = hasAlpha ? CGFloat(number & 0xFF) / 255 : 1
    return UIColor(red: r, green: g, blue: b, alpha: a)
  }
  guard value.hasPrefix("rgb") else { return nil }
  guard let open = value.firstIndex(of: "("), let close = value.lastIndex(of: ")") else {
    return nil
  }
  let parts = value[value.index(after: open)..<close]
    .split(separator: ",")
    .map { $0.trimmingCharacters(in: .whitespaces) }
  guard parts.count == 3 || parts.count == 4 else { return nil }
  func channel(_ text: String) -> CGFloat? {
    guard let number = Double(text) else { return nil }
    return CGFloat(min(max(number, 0), 255)) / 255
  }
  guard let r = channel(parts[0]), let g = channel(parts[1]), let b = channel(parts[2]) else {
    return nil
  }
  let a = parts.count == 4 ? CGFloat(Double(parts[3]) ?? 1) : 1
  return UIColor(red: r, green: g, blue: b, alpha: min(max(a, 0), 1))
}

/// 行视图的语义色。默认值 = 应用默认亮/暗语义色板（与 TiebaFeedRowView 原
/// 静态常量逐一相同，跟随系统外观）；JS 经 TiebaListView 的 themeColors prop
/// 下发实际主题（colors.ts 的 SemanticColors 子集），非默认主题的主色派生
/// token（primary/chip/onChip）由此真正生效——此前行内恒用默认蓝色。
