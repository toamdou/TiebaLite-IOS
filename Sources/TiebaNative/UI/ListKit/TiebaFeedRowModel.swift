// 从 TiebaRowMetrics.swift 拆出（H10 千行文件拆分）：媒体值类型 + 行模型。
// 纯搬运：整类型逐字搬走。

// MARK: - 媒体

/// 行内一张图片（绘制 + 长按菜单的输入）。
import UIKit

public nonisolated struct TiebaFeedRowMedia: Sendable {
  /// 卡片显示档（服务端 big_pic，对 GIF 即 g=0 静态压缩档——CDN 的 sign 绑定
  /// 变换段，客户端改写一律被打回占位图，见 TiebaNuke「GIF 三档」注），已升级 https。
  public let url: URL?
  /// 动图档（服务端 src_pic，无 g 变换）：GIF 即动图字节，静图与显示档近似；
  /// HEAD 探测（判定 GIF 角标）与查看器播放用。缺省 nil = 该图无独立动图档。
  public let animatedURL: URL?
  /// 原图档（originSrc）：查看器「查看原图」与长按「保存照片/分享照片」用原图
  /// 字节（旧实现长按菜单的 full = originSrc）。旧数据缺 originSrc
  /// 时为 nil，消费方回落显示档（与旧实现的 `originSrc || src` 同语义）。
  public let originURL: URL?
  /// height/width > 2.4（旧实现 121 LONG_IMAGE_RATIO，右下角「长图」徽标）。
  public let isLong: Bool
  /// 服务端「显示查看原图按钮」（show_original_btn）：查看器长按菜单据此出现
  /// 「查看原图」。
  public let showOriginalBtn: Bool
  public let width: Double
  public let height: Double

  var hasDimensions: Bool {
    width.isFinite && height.isFinite && width > 0 && height > 0
      && (width / height).isFinite && width / height > 0
  }

  var supportsLargePreview: Bool {
    hasDimensions && !isLong && min(width, height) >= 180
  }

  /// 宽高比（w/h）。异常值（NaN / ±∞ / 非正 / 过窄/过宽）安全收敛，避免进入
  /// 高度/宽度公式后产出 NaN 或超大帧；正常图片结果与原式一致。
  var aspectRatio: CGFloat {
    guard width.isFinite, height.isFinite, width > 0, height > 0 else { return 1 }
    let ratio = CGFloat(width / height)
    guard ratio.isFinite, ratio > 0 else { return 1 }
    // 合理上界：100:1 已远超任何正常截图/长图比例，仅用于挡住脏数据。
    return min(max(ratio, 0.01), 100)
  }
}

// MARK: - 行模型

/// 单行信息流的完整绘制输入。不可变（init 后无写入口），故可安全跨线程共享，
/// 以 @unchecked Sendable 声明（含 NSAttributedString 缓存字段）。
public nonisolated final class TiebaFeedRowModel: @unchecked Sendable {
  // ── 身份与布局输入 ──
  public let pageKey: String
  public let index: Int
  // [R4-3] 原 `fingerprint: UInt64` 字段已删除：消费方为零（复用判据与差量走 TiebaRowDiff.Entry，缓存键用 Entry.Identity）。
  // 同源的 TiebaRowFingerprint 整个文件已删除（生产调用点为 0，见 TiebaRowDiff 文件头）。
  /// 帖子 id（上层下发）：行复用时区分"同一帖重配"与"换了另一帖"——计数跳动
  /// 只在同一帖的计数变化时播（对齐旧实现的组件复用语义）。
  public let threadId: String
  /// 测量所用容器宽度（= 上层给行的显式宽度）。
  public let containerWidth: CGFloat
  /// 正文/媒体列的实际可用宽度（flush 档 = 整内容宽度，旧排版 = 头像右侧文本列宽）。
  /// 图片预取/展示的 fit 尺寸必须与它同源，否则缓存键不同、预取白做（见 TiebaKindListView 预取）。
  public let bodyColumnWidth: CGFloat
  /// 应用内**正文级**字号倍率（设置→个性化→阅读字号→正文字号；缺省 1，
  /// 仅参与截断启发式，不参与字号）。
  public let fontScale: CGFloat
  /// 整行高度（含卡片外 10pt 左右 / 4pt 上下边距）——上层直接把它设为行高。
  public let measuredHeight: CGFloat

  // ── 头部（旧实现 328-386）──
  public let avatarURL: URL?
  public let avatarInitial: String
  public let displayName: String
  /// 「发帖于 3小时前」/「回复于 …」（上层可用 timeText 键预解析；否则原生算）。
  /// （「@原始用户名」不再单列：它与时间合成 metaAttributed，见下。）
  public let timeText: String?
  /// 「IP属地：xx」（设置 showIpLocation 默认开）。
  public let ipText: String?
  /// 名字行尾部的元信息 =「@昵称 + 时间」合成**一个** attributed（两段同为 15pt
  /// regular）：合成后每张卡少一个 label、少一次文本布局。两段之间的 4pt 空隙烘进
  /// 前一段最后一个字符的 kern（= 旧实现 nameRow 的 gap），所以位置与"两个 label 各占
  /// 一段"逐像素一致；单行尾部截断。
  public let metaAttributed: NSAttributedString?

  // ── 正文（旧实现 407-450）──
  public let titleText: String
  /// 标题前缀（精品 →「精品 」）。颜色不写进测量期的串：绘制期按
  /// palette.warning 补（换主题即变，与 primary/liked 同机制）。
  public let titlePrefix: String?
  /// 精品徽章文案（"精"）：非 nil 时绘制期用位图内嵌的 4pt 微圆角实底徽章重建标题串
  ///（模型里那份 titleAttributed 是测量用占位，颜色/主题无关，见 makeRuns）。
  public let titleBadgeText: String?
  public let abstractText: String
  /// 搜索关键词（行字典 `highlightQuery`）：非空时标题/摘要的命中处只改前景色
  ///（不区分大小写；不改字体/行高 ⇒ 测量宽度不变，见 TiebaFeedRowLayout.highlighted）。
  /// 未带该键的行完全走原路径。
  let highlightQuery: String
  /// 长文截断判据（旧实现 221 weightedTextLength > 120/fontScale）。
  public let isCollapsible: Bool
  public let showMoreText: String
  public let expanded: Bool
  /// 截断时标题 2 行；展开/不截断为 0（无上限）。
  public let titleLineLimit: Int
  /// 截断时摘要 4 行（COLLAPSE_LINES - 2）。
  public let abstractLineLimit: Int

  // ── 媒体（旧实现）──
  public let media: [TiebaFeedRowMedia]
  public let videoPosterURL: URL?
  /// 单图/视频 poster 高度（测量时按宽高比钳制算好；含 1…520 与 260 兜底）。
  public let singleMediaHeight: CGFloat?
  /// 多图带的统一行高（160…340 钳制），仅多图时有值。
  public let stripHeight: CGFloat?
  public let mediaIsStrip: Bool
  /// Issue #5：多图网格（2 张并排 / 四宫格 / 六宫格），与横滑带互斥。
  public let mediaIsGrid: Bool
  public let showsVideoPoster: Bool
  public let showsMedia: Bool
  /// 禁止行内自动加载，保留查看器所需的原始图序和地址。
  public let disableImages: Bool

  // ── 转发引用帖（旧实现 470-488）──
  public let quoteForumText: String?
  public let quoteTitleText: String?
  public let quoteContentText: String?
  /// 引用卡可跳转的原帖 thread id（proto OriginThreadInfo.tid；缺失 = 点击退回整卡）。
  public let quoteThreadId: String?

  // ── 吧名徽章（旧实现同形）──
  public let showsForumChip: Bool
  /// 动态页「吧身份」卡：作者区显示的是吧头像+吧名，头像与名字都该进吧（不是用户主页）。
  public let isForumIdentity: Bool
  let metaAuthor: String
  let metaAuthorWidth: CGFloat
  var metaAuthorFrame: CGRect? {
    guard hasAuthorLink, metaAuthorWidth > 0, var frame = plan.metaFrame, frame.width > 0 else { return nil }
    frame.size.width = min(frame.width, metaAuthorWidth)
    return frame
  }
  public let hasAuthorLink: Bool
  public let forumName: String
  public let forumAvatarURL: URL?
  public let forumChipInitial: String

  // ── 操作栏（旧实现 505-541）──
  public let showsActions: Bool
  public let replyText: String
  public let shareText: String
  public let likeText: String
  public let isLiked: Bool
  /// 原始点赞数（zanNum）：计数跳动的判据（旧实现 numPop 比较的是 count 数值，
  /// 文案格式化后 1.0万→1.0万 的等值档位也要跳，故不能只比文案）。
  public let likeCount: Double

  // ── 置顶横幅（旧实现 TopBanner；isTop 行整行走横幅）──
  public let isTopBanner: Bool
  public let bannerText: String
  /// 吧页连续流样式 / 置顶区轻量标识（默认 false）。
  let isForumStyle: Bool
  let isForumPinned: Bool

  // ── 交互开关（上层下发，原生不猜业务场景）──
  /// 右上角「更多」菜单项（屏蔽/举报）：旧实现 closeMenuOptions 的取值子集
  /// （dislike / block / copy-title）。空数组 = 该行不绘制菜单钮（与
  /// 旧实现未传 onMenuAction 时一致）；缺 key 同样为空。
  public let menuOptions: [String]
  /// 图片长按菜单（旧实现 imageContextMenu）：保存照片 / 分享照片。
  public let showsImageContextMenu: Bool
  /// 卡片长按菜单（本仓新增）：分享帖子 / 复制帖子内容 / 不感兴趣 / 屏蔽作者。
  /// **默认关**（与 imageContextMenu 缺省开不同）：四个动作全由页面侧执行，没接线的
  /// 页面挂上就是死按钮——所以只认显式下发的 cardContextMenu（动态流/吧页各一处）。
  public let showsCardContextMenu: Bool

  // ── 绘制缓存（internal：仅同模块的 TiebaFeedRowView 消费）──
  let geometry: TiebaFeedRowLayout.Geometry
  let blocks: TiebaFeedRowBlocks
  /// 帧计划：测量期算一次（纯算术，模型不可变；布局期不再重算）。
  let plan: TiebaFeedRowLayoutPlan
  let titleAttributed: NSAttributedString?
  let abstractAttributed: NSAttributedString?
  let quoteForumAttributed: NSAttributedString?
  let quoteTitleAttributed: NSAttributedString?
  let quoteContentAttributed: NSAttributedString?
  let bannerAttributed: NSAttributedString?

  init(
    pageKey: String,
    index: Int,
    threadId: String,
    containerWidth: CGFloat,
    bodyColumnWidth: CGFloat,
    fontScale: CGFloat,
    avatarURL: URL?,
    avatarInitial: String,
    displayName: String,
    timeText: String?,
    ipText: String?,
    metaAttributed: NSAttributedString?,
    titleText: String,
    titlePrefix: String?,
    titleBadgeText: String?,
    abstractText: String,
    highlightQuery: String,
    isCollapsible: Bool,
    showMoreText: String,
    expanded: Bool,
    titleLineLimit: Int,
    abstractLineLimit: Int,
    media: [TiebaFeedRowMedia],
    videoPosterURL: URL?,
    singleMediaHeight: CGFloat?,
    stripHeight: CGFloat?,
    mediaIsStrip: Bool,
    mediaIsGrid: Bool,
    showsVideoPoster: Bool,
    showsMedia: Bool,
    disableImages: Bool,
    quoteForumText: String?,
    quoteTitleText: String?,
    quoteContentText: String?,
    quoteThreadId: String?,
    showsForumChip: Bool,
    isForumIdentity: Bool,
    metaAuthor: String = "",
    metaAuthorWidth: CGFloat = 0,
    hasAuthorLink: Bool = false,
    forumName: String,
    forumAvatarURL: URL?,
    forumChipInitial: String,
    showsActions: Bool,
    replyText: String,
    shareText: String,
    likeText: String,
    isLiked: Bool,
    likeCount: Double,
    isTopBanner: Bool,
    bannerText: String,
    isForumStyle: Bool,
    isForumPinned: Bool,
    menuOptions: [String],
    showsImageContextMenu: Bool,
    showsCardContextMenu: Bool,
    geometry: TiebaFeedRowLayout.Geometry,
    blocks: TiebaFeedRowBlocks,
    plan: TiebaFeedRowLayoutPlan,
    titleAttributed: NSAttributedString?,
    abstractAttributed: NSAttributedString?,
    quoteForumAttributed: NSAttributedString?,
    quoteTitleAttributed: NSAttributedString?,
    quoteContentAttributed: NSAttributedString?,
    bannerAttributed: NSAttributedString?
  ) {
    self.pageKey = pageKey
    self.index = index
    self.threadId = threadId
    self.containerWidth = containerWidth
    self.bodyColumnWidth = bodyColumnWidth
    self.fontScale = fontScale
    self.measuredHeight = plan.rowHeight
    self.avatarURL = avatarURL
    self.avatarInitial = avatarInitial
    self.displayName = displayName
    self.timeText = timeText
    self.ipText = ipText
    self.metaAttributed = metaAttributed
    self.titleText = titleText
    self.titlePrefix = titlePrefix
    self.titleBadgeText = titleBadgeText
    self.abstractText = abstractText
    self.highlightQuery = highlightQuery
    self.isCollapsible = isCollapsible
    self.showMoreText = showMoreText
    self.expanded = expanded
    self.titleLineLimit = titleLineLimit
    self.abstractLineLimit = abstractLineLimit
    self.media = media
    self.videoPosterURL = videoPosterURL
    self.singleMediaHeight = singleMediaHeight
    self.stripHeight = stripHeight
    self.mediaIsStrip = mediaIsStrip
    self.mediaIsGrid = mediaIsGrid
    self.showsVideoPoster = showsVideoPoster
    self.showsMedia = showsMedia
    self.disableImages = disableImages
    self.quoteForumText = quoteForumText
    self.quoteTitleText = quoteTitleText
    self.quoteContentText = quoteContentText
    self.quoteThreadId = quoteThreadId
    self.showsForumChip = showsForumChip
    self.isForumIdentity = isForumIdentity
    self.metaAuthor = metaAuthor
    self.metaAuthorWidth = metaAuthorWidth
    self.hasAuthorLink = hasAuthorLink
    self.forumName = forumName
    self.forumAvatarURL = forumAvatarURL
    self.forumChipInitial = forumChipInitial
    self.showsActions = showsActions
    self.replyText = replyText
    self.shareText = shareText
    self.likeText = likeText
    self.isLiked = isLiked
    self.likeCount = likeCount
    self.isTopBanner = isTopBanner
    self.bannerText = bannerText
    self.isForumStyle = isForumStyle
    self.isForumPinned = isForumPinned
    self.menuOptions = menuOptions
    self.showsImageContextMenu = showsImageContextMenu
    self.showsCardContextMenu = showsCardContextMenu
    self.geometry = geometry
    self.blocks = blocks
    self.plan = plan
    self.titleAttributed = titleAttributed
    self.abstractAttributed = abstractAttributed
    self.quoteForumAttributed = quoteForumAttributed
    self.quoteTitleAttributed = quoteTitleAttributed
    self.quoteContentAttributed = quoteContentAttributed
    self.bannerAttributed = bannerAttributed
  }
}
