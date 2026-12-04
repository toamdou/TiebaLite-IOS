// 从 TiebaPostRowMetrics.swift 拆出：帖子行帧计划（hero / context / reply 三种阅读角色）。
// 每个 role 的 frame 同时服务测量与绘制；视觉分支只改几何与容器语义，不建立第二套文本排版。

// MARK: - 帧计划（测量与绘制共用；单位 = 行坐标）

/// plan 的输入快照（模型 init 里在自身未初始化完时传递）。
import UIKit
import Nuke

//
// 2026-12-04 二次拆分（S3 千行拆分，1032 行 → 主文件 + 4 分片；逐字搬运，行为不变）：
//   · TiebaPostRowPlan+Geometry.swift  LayoutContext + 阶段 1/2/3：基础几何、标题、作者行/徽章/meta/操作组
//   · TiebaPostRowPlan+Text.swift      阶段 4/5/10：正文/屏蔽提示、父楼「展开全文」、楼中楼预览
//   · TiebaPostRowPlan+Inline.swift    阶段 6/7/8/9：图片块、视频、语音、帖内投票卡
//   · TiebaPostRowPlan+Actions.swift   阶段 12：hero→回复工具栏 + rowHeight
// 原 905 行 init 改成「init 驱动 + 按原语句顺序调用的 mutating 阶段方法」：跨阶段局部量装进
// extension 里的 LayoutContext（inout 传递，不新增实例存储），每个阶段开头从它拷成同名局部量、
// 结尾写回，阶段体逐字保留 ⇒ 排版结果与原单片 init 完全一致。
// 唯一的非搬运改动：新增 internal 的 LayoutContext 与 12 个阶段方法（跨文件 init 调用需要）。
// 卡底 + 发丝线（阶段 11）留在主文件。

struct TiebaPostRowPlanInputs {
  var containerWidth: CGFloat
  var isMain: Bool
  var post: TiebaThreadPost
  /// 帖子标题（只有主贴行用；楼中楼父卡不显示标题）。
  var titleText: NSAttributedString?
  var nameText: String
  var levelText: String?
  var levelShortText: String?
  var isLz: Bool
  var metaText: String
  var likeText: String
  var contentText: NSAttributedString?
  var subPostTexts: [NSAttributedString?]
  var showsBlockedTip: Bool
  var hairline: CGFloat
  var fontScale: Double
  var images: [TiebaThreadImage]
  var imagesHidden: Bool
  /// Issue #5：多图改网格排布（设置里的「多图网格」）。只改多图块的排布，不改单图。
  var imagesGrid: Bool
  var video: TiebaThreadVideo?
  var videoPlaceholder: TiebaPostMediaPlaceholder?
  var audio: (src: String, duration: Double)?
  var toolbar: TiebaPostToolbarModel?
  /// 楼中楼页的父楼是否已展开全文（只在 role == .context 生效）。
  var contextExpanded = false
  /// 子回复紧凑档（楼中楼页）：头像 30pt、内容列 56pt；帖子页回复仍走 36pt/64pt。
  var compactReply = false
}

struct TiebaPostRowPlan {
  /// 同一套模型/测量器承载三种不同阅读语义：帖子页 hero、固定父楼摘要、conversation 回复。
  enum Role: Equatable {
    case hero
    case context
    case reply
  }

  var role: Role = .hero
  var rowHeight: CGFloat = 0
  var cardFrame: CGRect = .zero
  var titleFrame: CGRect?
  /// 标题实际行盒（AX 下不能只用固定 titleLineHeight；字体行高更大）。
  var titleLineHeight: CGFloat = 0
  var avatarFrame: CGRect = .zero
  var nameFrame: CGRect = .zero
  /// 作者名/metadata 在 AX 下允许换行；视图按这两个上限配置 UILabel。
  var nameMaxLines: Int = 1
  var metaMaxLines: Int = 1
  var levelFrame: CGRect?
  /// 徽标实际渲染的文案（放不下头衔时退成「Lv.N」，见下方测量）。
  var levelRenderText: String?
  var lzFrame: CGRect?
  /// 回复专用楼层胶囊（主贴/父楼摘要不显示）。
  var floorFrame: CGRect?
  /// 高赞回复标记（非楼主、agreeNum 达到阅读权重阈值时出现）。
  var hotFrame: CGRect?
  var metaFrame: CGRect = .zero
  var menuFrame: CGRect = .zero
  var likeFrame: CGRect = .zero
  var likeIconFrame: CGRect = .zero
  var likeCountFrame: CGRect?
  var textFrame: CGRect?
  /// 测量期已经排好的正文 layout；展示期宽度/文本一致时直接贴，避免二次 CoreText。
  var contentLayout: TiebaTextNodeLayout?
  /// 正文 / 楼中楼的行距因子（TextNode 的 lineSpacing；见 TiebaTextLineMetrics）。测量与绘制共用这两个值。
  var contentLineSpacing: CGFloat = 0
  var subPostLineSpacing: CGFloat = 0
  /// 正文最多行数：固定父楼摘要为 0 以外的有限行，hero/回复为 0（不限）。
  var contentMaxLines: Int = 0
  var blockedTipFrame: CGRect?
  var imagesFrame: CGRect?
  var imageItemFrames: [CGRect] = []
  /// 本行多图块是否为网格（视图据此关掉横滑、按格挂图）。
  var imagesGrid = false
  var imagePlaceholderFrames: [CGRect] = []
  var videoFrame: CGRect?
  var videoPlaceholderFrame: CGRect?
  var audioFrame: CGRect?
  var subPostsFrame: CGRect?
  /// 楼中楼预览框（浅底圆角矩形；无预览时为 nil）。
  var subPostsBoxFrame: CGRect?

  var subPostTextFrames: [CGRect] = []
  var subPostsMoreFrame: CGRect?
  /// 楼中楼预览每行的 TextNode layout（测量期一并排好，展示期直接贴；见 apply(cachedLayout:)）。
  var subPostLayouts: [TiebaTextNodeLayout?] = []
  /// 父楼正文被 5 行上限截断时的「展开全文」命中帧；无截断/已展开为 nil。
  var contextExpandFrame: CGRect?
  /// 父楼正文是否被行数上限截断（视图据此决定是否提供展开入口）。
  var contextTextTruncated = false
  /// 楼层发丝线（reply 行底 1px；扁平档通栏 0…行宽，卡片档内缩到卡面）；hero/context 为 nil。
  var hairlineFrame: CGRect?
  var toolbarFrame: CGRect?
  var toolbarTextFrame: CGRect?
  var toolbarSeeLzFrame: CGRect?
  var toolbarSortFrame: CGRect?
  /// 工具栏左侧标题最多几行：常规字号固定单行（放不下就截断），AX 纵向布局才允许换行。
  var toolbarTextMaxLines: Int = 1

  // MARK: - 点踩（F-C）
  /// 踩按钮命中框（menu / like / disagree 依次右对齐排列）；"已踩"时图标填色。
  var disagreeFrame: CGRect = .zero
  var disagreeIconFrame: CGRect = .zero
  var disagreeCountFrame: CGRect?

  // MARK: - 帖内投票卡（F-B；只有 hero 且有 poll 时非 nil）
  /// 卡片外框（浅底圆角容器）。
  var pollCardFrame: CGRect?
  /// 题目（最多 2 行；无题时为 nil）。
  var pollTitleFrame: CGRect?
  /// 每个选项行的命中/绘制帧（顺序与 poll.options 一致）。
  var pollOptionFrames: [CGRect] = []
  /// 底部元信息（参与人数 · 截止/已结束 · tips）。
  var pollMetaFrame: CGRect?

  /// 空初始化：全部存储属性都有默认值；供下方 `init(_:)` 先把 self 初始化完，
  /// 再调用分片里的 mutating 阶段方法（避免在「属性尚未全部初始化」的 init 前段触碰 self）。
  init() {}

  /// 排版主入口：按原单片 init 的语句顺序依次调用 12 个阶段方法。
  init(_ inputs: TiebaPostRowPlanInputs) {
    self.init()
    var state = setupLayout(inputs)
    layoutTitle(inputs, &state)
    layoutHeaderActions(inputs, &state)
    layoutText(inputs, &state)
    layoutContextExpand(inputs, &state)
    layoutInlineImages(inputs, &state)
    layoutInlineVideo(inputs, &state)
    layoutInlineAudio(inputs, &state)
    layoutPollCard(inputs, &state)
    layoutSubPosts(inputs, &state)
    layoutCardFrame(inputs, &state)
    layoutToolbar(inputs, &state)
  }

  /// 阶段 11/12：卡底留白 + cardFrame + 回复发丝线（逐字搬运原件 init 原 885-921 行）。
  mutating func layoutCardFrame(_ inputs: TiebaPostRowPlanInputs, _ state: inout LayoutContext) {
    let role = state.role
    let isReply = state.isReply
    let isCardAppearance = state.isCardAppearance
    let contentX = state.contentX
    let cardW = state.cardW
    let cardTop = state.cardTop
    let heroInset = state.heroInset
    let replyInset = state.replyInset
    let y = state.y
    let cardBottomPadding: CGFloat
    switch role {
    case .hero: cardBottomPadding = 18
    case .context: cardBottomPadding = TiebaPostRowLayout.replyBottomPadding
    case .reply:
      cardBottomPadding = isCardAppearance
        ? TiebaPostRowLayout.cardPadding
        : (inputs.compactReply ? TiebaPostRowLayout.subReplyBottomPadding : TiebaPostRowLayout.replyBottomPadding)
    }
    let cardBottom = y + cardBottomPadding
    cardFrame = CGRect(
      x: role == .hero ? heroInset : (isReply && isCardAppearance ? TiebaPostRowLayout.cardMarginH : 0),
      y: cardTop,
      width: cardW,
      height: max(cardBottom - cardTop, 0)
    )

    // 楼层发丝线（ROUND2 U2）：扁平档**通栏**（0 … 行宽），卡片档内缩到卡面左右
    //（x = cardFrame.minX = cardMarginH，宽 = 卡宽）。旧版从 contentX 起画，右侧又留 16pt，
    // 楼层边界像一条正文下划线；通栏后才是「楼层之间」的分隔。父楼（context）用色阶带
    // 分层、不画；hero 也不画。
    if isReply {
      let line = inputs.hairline
      // 楼中楼页的子回复（compactReply）保持「缩进发丝线」：从 56pt 内容列起、
      // 右侧留 16pt，读完像同一段对话的续行边界；帖子页楼层则按 ROUND2 U2
      // 走通栏（扁平档）/ 卡面内缩（卡片档），是真正的「楼层之间」。
      let inset = !isCardAppearance && inputs.compactReply
      hairlineFrame = CGRect(
        x: inset ? contentX : cardFrame.minX,
        y: max(cardFrame.maxY - line, cardFrame.minY),
        width: max(
          inset ? cardFrame.maxX - contentX - TiebaPostRowLayout.replyInset : cardFrame.width,
          0
        ),
        height: line
      )
    }
  }
}
