// TiebaPostRowPlan 分片 · 基础几何与作者区（S3 千行拆分：从 TiebaPostRowPlan.swift 逐字搬出，纯搬运）。
// 阶段 1：基础几何（role/头像列/内容列/cardTop/y → LayoutContext）；
// 阶段 2：标题；阶段 3：作者行 / 徽章 / meta / 操作组 / 作者行底。
// 阶段体与原单片 init 逐字一致；跨阶段局部量用 LayoutContext（inout）承载，不新增实例存储。

import UIKit

extension TiebaPostRowPlan {
  /// 原 905 行单片 init 里跨阶段共享的局部量（`role`/`y` 等）。
  /// 只在 init 排版期间存在、以 `inout` 在阶段方法间传递，不进入实例存储，
  /// 因此对 TiebaPostRowPlan 的值语义/布局结果零影响。
  struct LayoutContext {
    var role: Role
    var isReply: Bool
    var isContext: Bool
    var isAX: Bool
    var avatarSide: CGFloat
    var avatarX: CGFloat
    var replyInset: CGFloat
    var heroInset: CGFloat
    var heroPadding: CGFloat
    var cardMarginH: CGFloat
    var cardW: CGFloat
    var contentX: CGFloat
    var contentW: CGFloat
    var cardTop: CGFloat
    var y: CGFloat
    var blockGap: CGFloat
    var gap: CGFloat
  }

  /// 阶段 1/12：基础几何（原单片 init 前段，逐字搬运原件 init 原 128-228 行）。
  /// 顺带完成 role / contentMaxLines / 两个 lineSpacing 的实例赋值，其余跨阶段量装进 LayoutContext。
  mutating func setupLayout(_ inputs: TiebaPostRowPlanInputs) -> LayoutContext {
    let width = inputs.containerWidth
    let role: Role = inputs.isMain
      ? (inputs.toolbar == nil ? .context : .hero)
      : .reply
    self.role = role
    let isReply = role == .reply
    let isContext = role == .context
    // 测量可能在后台队列：不读 UIApplication；只用**系统** Dynamic Type 倍率判断是否
    // 进入 accessibility 级大字号（AX1 起 15pt≈25pt；不能乘应用内正文滑杆倍率，否则
    // 普通用户把正文调到 23pt 就被误切进 AX 堆叠布局）。
    let isAX = TiebaSimpleText.scaledFont(size: 15, weight: .semibold, scale: 1).pointSize >= 20
    // 上下文（楼中楼页的父楼）与回复同尺：40pt 主贴头像会让父楼的昵称/正文
    // 比下面的楼中楼整体右移 18pt，两段内容对不齐。
    // 楼中楼页的子回复再收一档（30pt 头像 / 56pt 内容列）：与父楼 36pt 形成主次差，
    // 单屏能多装 25% 子回复。帖子页回复仍走 36pt（compactReply = false）。
    let avatarSide: CGFloat
    if inputs.isMain {
      avatarSide = role == .context
        ? TiebaPostRowLayout.avatarSide
        : TiebaPostRowLayout.avatarSideMain
    } else {
      avatarSide = inputs.compactReply
        ? TiebaPostRowLayout.subReplyAvatarSide
        : TiebaPostRowLayout.avatarSide
    }
    // 帖子详情 / 楼中楼：iPhone 16pt 页面边距、16 圆角主卡；iPad 行宽已收窄到 700 居中列
    // （列表 horizontalInset），卡片左右边距归 0，避免 16+16 双重边距压窄内容列。
    let cardMarginH = TiebaThreadReadingStyle.cardMarginH(forRowWidth: width)
    let cardPadding = TiebaPostRowLayout.cardPadding
    let replyInset = cardMarginH + cardPadding
    let heroInset = cardMarginH
    let heroPadding = cardPadding
    let cardW = max(width - cardMarginH * 2, 0)
    let cardContentRight = heroInset + cardW - cardPadding
    let contentX: CGFloat
    let contentW: CGFloat
    switch role {
    case .hero:
      // 主贴内容列 = 卡内 16 内边距（取消旧的 40pt 大头像列，聚焦元信息/标题/正文）。
      contentX = heroInset + heroPadding
      contentW = max(cardContentRight - contentX, 0)
    case .context:
      // 父楼：头像列与内容列同回复行同源（头像 36 / 间距 12）。
      contentX = replyInset + avatarSide + TiebaPostRowLayout.avatarGap
      contentW = max(cardContentRight - contentX, 0)
    case .reply:
      // 回复：连续背景行；头像列固定在内容卡内缘，正文/媒体共用 body 列。
      // 楼中楼子回复（compactReply）头像 30pt、gap 8pt、整体做 8pt 小缩进；
      // 父楼 contentX = replyInset + 48，子回复 contentX = replyInset + 8 + 30 + 8 = +46，文字近乎对齐。
      let gap = inputs.compactReply
        ? TiebaPostRowLayout.subReplyAvatarGap
        : TiebaPostRowLayout.avatarGap
      contentX = replyInset + (inputs.compactReply ? TiebaPostRowLayout.subReplyIndent : 0)
        + avatarSide + gap
      contentW = max(cardContentRight - contentX, 0)
    }
    let avatarX: CGFloat
    switch role {
    case .hero:
      avatarX = contentX
    case .context:
      avatarX = replyInset
    case .reply:
      avatarX = replyInset + (inputs.compactReply ? TiebaPostRowLayout.subReplyIndent : 0)
    }
    // 父楼摘要默认最多 5 行（旧版 2 行把长父楼永远截死）；点「展开全文」后原地不限行。
    // hero / 回复仍不限行。
    contentMaxLines = isContext ? (inputs.contextExpanded ? 0 : 5) : 0
    // 正文/楼中楼的行距因子：TextNode 不读段落样式的 minimumLineHeight，只能按「基准字体 + 目标行高」反推
    //（唯一换算在 TiebaTextLineMetrics）。字体与目标行高都走 TiebaPostRowLayout.bodyFont/bodyLineHeight：
    // 应用内字号倍率 × 系统 Dynamic Type，与 TiebaPostRowText 的渲染同源。
    let textScale = CGFloat(inputs.fontScale)
    contentLineSpacing = TiebaTextLineMetrics.lineSpacingFactor(
      for: TiebaPostRowLayout.bodyFont(scale: textScale, isSubPost: false),
      targetLineHeight: TiebaPostRowLayout.bodyLineHeight(scale: textScale, isSubPost: false)
    )
    subPostLineSpacing = TiebaTextLineMetrics.lineSpacingFactor(
      for: TiebaPostRowLayout.bodyFont(scale: textScale, isSubPost: true),
      targetLineHeight: TiebaPostRowLayout.bodyLineHeight(scale: textScale, isSubPost: true)
    )

    // 主卡上下各留 6pt ⇒ 相邻主卡/主卡与回复之间净距 12pt；回复为连续行（无上下外边距），
    // 由自身 12pt 内白 + 发丝线形成节奏。
    let cardTop = role == .reply ? 0 : TiebaPostRowLayout.cardMarginV
    let topPadding: CGFloat
    switch role {
    case .hero:
      topPadding = cardPadding
    case .context:
      topPadding = TiebaPostRowLayout.replyTopPadding
    case .reply:
      // 楼中楼页子回复紧凑档：上下各 4pt，与父楼 12pt 形成主次差。
      topPadding = inputs.compactReply
        ? TiebaPostRowLayout.subReplyTopPadding
        : TiebaPostRowLayout.replyTopPadding
    }
    let y = cardTop + topPadding
    return LayoutContext(
      role: role,
      isReply: isReply,
      isContext: isContext,
      isAX: isAX,
      avatarSide: avatarSide,
      avatarX: avatarX,
      replyInset: replyInset,
      heroInset: heroInset,
      heroPadding: heroPadding,
      cardMarginH: cardMarginH,
      cardW: cardW,
      contentX: contentX,
      contentW: contentW,
      cardTop: cardTop,
      y: y,
      blockGap: 0,
      gap: 0
    )
  }

  /// 主贴元信息行（吧名 · 作者 · 时间）：位于标题之上、11–13pt 弱信息层级；
  /// 作者点击能力由行视图的 heroMetaControl 接管（复用 .avatar 事件）。
  mutating func layoutHeroMeta(_ inputs: TiebaPostRowPlanInputs, _ state: inout LayoutContext) {
    guard state.role == .hero else { return }
    let attributed = TiebaPostRowLayout.heroMetaAttributed(
      forumName: inputs.forumName,
      nameText: inputs.nameText,
      metaText: inputs.metaText,
      nameColor: .label,
      metaColor: .secondaryLabel,
      maxWidth: state.contentW
    )
    guard attributed.length > 0, state.contentW > 0 else { return }
    let maxLines = state.isAX ? 0 : 2
    heroMetaMaxLines = maxLines
    let measured = TiebaSimpleText.measureHeight(
      attributed,
      width: state.contentW,
      maxLines: maxLines
    )
    let height = max(measured, TiebaPostRowLayout.heroMetaLineHeight())
    heroMetaFrame = CGRect(
      x: state.contentX,
      y: state.y,
      width: state.contentW,
      height: height
    )
    state.y = heroMetaFrame?.maxY ?? state.y
    state.gap = TiebaDesignSystem.Space.s
  }

  /// 阶段 2/12：标题（仅主贴卡；最多 3 行，贴吧 20–22pt 独立标题档）。
  mutating func layoutTitle(_ inputs: TiebaPostRowPlanInputs, _ state: inout LayoutContext) {
    let role = state.role
    let contentX = state.contentX
    let contentW = state.contentW
    var y = state.y
    // ── 标题（仅主贴卡）──
    // 位于元信息行下方（与元信息保持 4pt 呼吸），标题下 16pt 直接正文。
    if inputs.isMain, let title = inputs.titleText, title.length > 0 {
      let metaGap = state.gap
      if metaGap > 0 {
        y += metaGap
        state.gap = 0
      }
      let titleFont = TiebaPostRowLayout.titleFont
      // 标题字号独立于正文；AX 下字体 lineHeight 可能远大于默认 28pt 行盒。
      // 用同一份动态行高测量 + 绘制，避免 AX5 多行标题互相压。
      let titleLineHeight = max(
        TiebaPostRowLayout.titleLineHeight,
        ceil(titleFont.lineHeight)
      )
      self.titleLineHeight = titleLineHeight
      let measuredTitle = TiebaSimpleText.makeAttributed(
        text: title.string,
        font: titleFont,
        lineHeight: titleLineHeight,
        truncating: false
      )
      let height = TiebaSimpleText.measureHeight(
        measuredTitle,
        width: contentW,
        maxLines: TiebaPostRowLayout.titleLineLimit
      )
      titleFrame = CGRect(x: contentX, y: y, width: contentW, height: height)
      if role == .hero {
        y += height
        // 标题 → 正文（或首块内容）留 16pt，让主贴标题/正文成组但不过挤。
        state.gap = TiebaDesignSystem.Space.m
      } else {
        y += height + TiebaPostRowLayout.authorBottom
      }
    }
    state.y = y
  }

  /// 阶段 3/12：作者行 / 徽章 / meta / 操作组 / 作者行底（回复/父楼；hero 头部已由
  /// layoutHeroMeta + layoutTitle 接管，不再渲染大头像列）。
  mutating func layoutHeaderActions(_ inputs: TiebaPostRowPlanInputs, _ state: inout LayoutContext) {
    let role = state.role
    guard role != .hero else { return }
    let isReply = state.isReply
    let isContext = state.isContext
    let isAX = state.isAX
    let avatarSide = state.avatarSide
    let avatarX = state.avatarX
    let contentX = state.contentX
    let contentW = state.contentW
    var y = state.y
    // ── 作者行 / 元信息 / 操作 ──
    // AX 下不再把 name / badges / meta / actions 硬塞进同一横排：
    // name 可两行 → badges 换行 → meta 可两行 → action 行（44pt 命中框）最后落下。
    // 非 AX 保留紧凑横排；任何 badge 放不下就整体下移一行，不再消失或压在昵称上。
    avatarFrame = CGRect(x: avatarX, y: y, width: avatarSide, height: avatarSide)
    let nameFont = inputs.isMain ? TiebaPostRowLayout.nameFontMain : TiebaPostRowLayout.nameFont
    let nameX = (isReply || isContext)
      ? contentX
      : contentX + avatarSide + TiebaPostRowLayout.avatarGap

    let actionFont = TiebaPostRowLayout.actionFont
    // 计数标签实际用等宽数字字体绘制（见 TiebaPostRowView+Layout）：测量必须用同一
    // 字体，否则「1.1k」这类数字串按比例字体量出的宽度偏窄，UILabel 会被截成「1.…」。
    let actionCountFont = TiebaFont.tabular(actionFont)
    let likeText = inputs.likeText
    let likeIconSide: CGFloat = 18
    let likeGap: CGFloat = 4
    let likeTextWidth = likeText.isEmpty
      ? 0
      : TiebaSimpleText.singleLineWidth(likeText, font: actionCountFont) + 4
    let actionHitHeight = max(44, ceil(actionFont.lineHeight) + 8)
    let menuSide = actionHitHeight
    let likeWidth = max(
      likeIconSide + (likeTextWidth > 0 ? likeGap + likeTextWidth : 0),
      44
    )
    // 用户要求：主贴（hero）右侧的「⋯更多 / 点赞 / 点踩」全部删除；回复与楼中楼
    // 只保留点赞，且点赞贴内容列最右；点踩在整个应用移除入口。
    let showsMenu = role != .hero && isReply == false && isContext == false
    let showsLike = role != .hero
    let actionsWidth = (showsMenu ? menuSide + TiebaPostRowLayout.actionGap : 0)
      + (showsLike ? likeWidth : 0)
    // 操作组统一贴内容列右缘（卡片内右内边距 16），不再外扩到屏幕边。
    let actionAnchorRight = contentX + contentW
    let actionsRight = contentX + contentW
    let fullNameMaxWidth = max(actionsRight - nameX, 0)
    let inlineNameMaxWidth = max(
      actionsRight - actionsWidth - TiebaPostRowLayout.levelGap - nameX,
      0
    )
    let stackedActions = isAX
    let nameLayoutMaxWidth = stackedActions ? fullNameMaxWidth : inlineNameMaxWidth
    let nameNaturalWidth = TiebaSimpleText.singleLineWidth(inputs.nameText, font: nameFont)
    let nameLineHeight = ceil(nameFont.lineHeight)
    nameMaxLines = isAX ? 0 : 2
    let nameHeight: CGFloat
    let nameFrameWidth: CGFloat
    if isAX {
      // AX 昵称不限行：按真实宽度测高，避免 2 行 cap 再次裁切。
      nameFrameWidth = nameLayoutMaxWidth
      let attributed = TiebaSimpleText.makeAttributed(
        text: inputs.nameText,
        font: nameFont,
        lineHeight: nameLineHeight,
        truncating: false
      )
      let measured = TiebaSimpleText.measureHeight(
        attributed,
        width: max(nameFrameWidth, 1),
        maxLines: 0
      )
      nameHeight = max(measured, nameLineHeight)
    } else {
      nameFrameWidth = min(nameNaturalWidth, nameLayoutMaxWidth)
      let lines = nameNaturalWidth > nameLayoutMaxWidth && nameLayoutMaxWidth > 0
        ? 2
        : 1
      nameHeight = nameLineHeight * CGFloat(lines)
    }
    nameFrame = CGRect(
      x: nameX,
      y: y + TiebaDesignSystem.Space.xxs,
      width: max(nameFrameWidth, 0),
      height: nameHeight
    )

    let badgeGap = TiebaPostRowLayout.levelGap
    let maxBadgeWidth = max(fullNameMaxWidth, 44)
    var badgeSpecs: [(kind: String, text: String, width: CGFloat, height: CGFloat)] = []
    if let levelText = inputs.levelText {
      // 头衔先试全串；超过整行可用宽才退成 Lv.N。badge 高度随 Dynamic Type 长。
      var text = levelText
      let font = TiebaPostRowLayout.badgeFont
      var width = TiebaSimpleText.singleLineWidth(text, font: font) + 12
      if width > maxBadgeWidth, let short = inputs.levelShortText {
        let shortWidth = TiebaSimpleText.singleLineWidth(short, font: font) + 12
        if shortWidth <= maxBadgeWidth {
          text = short
          width = shortWidth
        }
      }
      width = min(width, maxBadgeWidth)
      let height = max(18, ceil(font.lineHeight) + 6)
      badgeSpecs.append(("level", text, width, height))
      levelRenderText = text
    }
    if inputs.isLz {
      let font = TiebaPostRowLayout.lzFont
      let text = "楼主"
      badgeSpecs.append((
        "lz",
        text,
        min(TiebaSimpleText.singleLineWidth(text, font: font) + 12, maxBadgeWidth),
        max(18, ceil(font.lineHeight) + 6)
      ))
    }
    if isReply, inputs.isLz == false, inputs.post.agreeNum >= 20 {
      let font = TiebaPostRowLayout.lzFont
      let text = "高赞"
      badgeSpecs.append((
        "hot",
        text,
        min(TiebaSimpleText.singleLineWidth(text, font: font) + 12, maxBadgeWidth),
        max(18, ceil(font.lineHeight) + 6)
      ))
    }
    // E4：楼层从灰底胶囊改成纯文本「#3」（等宽数字 12pt / tertiaryLabel）：
    // badge 宽度不再预留两侧胶囊内边距，高度按文本行高，视觉上就是一段信息文本。
    let floorText = inputs.post.floor > 0 ? "#\(inputs.post.floor)" : ""
    if isReply, inputs.post.floor > 0, isAX {
      let font = TiebaPostRowLayout.floorFont
      badgeSpecs.append((
        "floor",
        floorText,
        min(TiebaSimpleText.singleLineWidth(floorText, font: font) + 4, maxBadgeWidth),
        max(16, ceil(font.lineHeight))
      ))
    }

    let inlineBadgeRight = actionAnchorRight - (stackedActions ? 0 : actionsWidth) - 4
    let inlineBadgeStart = nameFrame.maxX + badgeGap
    let totalBadgeWidth = badgeSpecs.reduce(CGFloat(0)) { $0 + $1.width }
      + CGFloat(max(badgeSpecs.count - 1, 0)) * badgeGap
    let badgesInline = stackedActions == false
      && badgeSpecs.isEmpty == false
      && inlineBadgeStart + totalBadgeWidth <= inlineBadgeRight
    var badgeBottom = nameFrame.maxY
    if badgesInline {
      var badgeX = inlineBadgeStart
      for spec in badgeSpecs {
        let frame = CGRect(
          x: badgeX,
          y: y + 2 + max((nameFrame.height - spec.height) / 2, 0),
          width: spec.width,
          height: spec.height
        )
        switch spec.kind {
        case "level": levelFrame = frame
        case "lz": lzFrame = frame
        case "hot": hotFrame = frame
        case "floor": floorFrame = frame
        default: break
        }
        badgeBottom = max(badgeBottom, frame.maxY)
        badgeX += spec.width + badgeGap
      }
    } else if badgeSpecs.isEmpty == false {
      // 回退行也只占 name 可用的列（未堆叠 actions 时给右侧操作组留位）。
      let badgeRowRight = stackedActions ? actionsRight : inlineBadgeRight
      var badgeX = nameX
      var badgeRowY = nameFrame.maxY + TiebaDesignSystem.Space.s
      var rowHeight: CGFloat = 0
      for spec in badgeSpecs {
        let width = min(spec.width, max(badgeRowRight - nameX, 0))
        if badgeX > nameX, badgeX + width > badgeRowRight {
          badgeRowY += rowHeight + 4
          badgeX = nameX
          rowHeight = 0
        }
        let frame = CGRect(x: badgeX, y: badgeRowY, width: width, height: spec.height)
        switch spec.kind {
        case "level": levelFrame = frame
        case "lz": lzFrame = frame
        case "hot": hotFrame = frame
        case "floor": floorFrame = frame
        default: break
        }
        rowHeight = max(rowHeight, spec.height)
        badgeX += width + badgeGap
      }
      badgeBottom = badgeRowY + rowHeight
    }

    // meta 文本（回复在非 AX 时仍把 floor 放在 meta 行首；AX 时 floor 已进入 badge 行）。
    var metaString = inputs.metaText
    if isReply, inputs.post.floor > 0 {
      let token = "\(inputs.post.floor)楼"
      metaString = metaString
        .replacingOccurrences(of: " · \(token)", with: "")
        .replacingOccurrences(of: "\(token) · ", with: "")
      if metaString == token { metaString = "" }
    }
    let metaFont = TiebaPostRowLayout.metaFont
    let metaLineHeight = ceil(metaFont.lineHeight)
    let maxMetaLines = isAX ? 0 : 2
    metaMaxLines = maxMetaLines
    let metaStartY = max(
      nameFrame.maxY + TiebaPostRowLayout.nameRowGap,
      badgeBottom + TiebaDesignSystem.Space.xs
    )
    var metaX = nameX
    // meta 独占作者行**下方**一行，操作组（菜单/点赞）只压在作者行右侧，不会伸到这一行，
    // 所以这里能用整列宽度。上一版按 inlineNameMaxWidth 让位 actionsWidth：时间一旦从
    // 「3天前」退化成年月日（或用户选绝对时间），「 · IP属地：xx」就被挤到单行末尾截断，
    // 用户看到的是 IP 属地整块消失（有人反馈「时间变年月日会把 IP 的 UI 挤掉」）。
    var metaWidth = fullNameMaxWidth
    var floorHeight: CGFloat = 0
    if isReply, inputs.post.floor > 0, isAX == false {
      // 楼层号与 meta 同行，纯文本不画底：只在文本宽度外留 4pt 间距。
      let floorFont = TiebaPostRowLayout.floorFont
      let floorW = min(
        TiebaSimpleText.singleLineWidth(floorText, font: floorFont) + TiebaDesignSystem.Space.xs,
        max(metaWidth, 0)
      )
      floorHeight = max(ceil(floorFont.lineHeight), metaLineHeight)
      floorFrame = CGRect(x: metaX, y: metaStartY, width: floorW, height: floorHeight)
      metaX += floorW + TiebaDesignSystem.Space.xs
      metaWidth = max(metaWidth - floorW - TiebaDesignSystem.Space.xs, 0)
    }
    var metaHeight: CGFloat = 0
    if metaString.isEmpty == false, metaWidth > 0 {
      // meta 允许换行（非 AX 上限 2 行）：makeAttributed(truncating: true) 的段落样式
      // 是 byTruncatingTail，TextKit 在这种情况下**只排一行**（实测 maxLines=2 也返回
      // 1 行高），而 UILabel 拿纯文本 + numberOfLines=2 会换成两行 ⇒ 量出来 1 行、
      // 画出来 2 行，第二行（IP 属地）落到行高之外被裁掉。这里必须按「换行」量高，
      // 与 UILabel 的实际换行口径一致，量多少画多少。
      let attributed = TiebaSimpleText.makeAttributed(
        text: metaString,
        font: metaFont,
        lineHeight: metaLineHeight,
        truncating: false
      )
      metaHeight = TiebaSimpleText.measureHeight(
        attributed,
        width: metaWidth,
        maxLines: metaMaxLines
      )
    }
    metaFrame = CGRect(
      x: metaX,
      y: metaStartY,
      width: max(metaWidth, 0),
      height: max(metaHeight, floorHeight)
    )

    // 操作组：主贴不显示任何操作；回复只留点赞且贴最右（不再有 ⋯/踩 排队占位）。
    let actionY = stackedActions
      ? metaFrame.maxY + 8
      : max(y + nameFrame.height / 2 - actionHitHeight / 2, 0)
    let actionsX = actionAnchorRight - actionsWidth
    if showsMenu {
      menuFrame = CGRect(
        x: actionsX,
        y: actionY,
        width: menuSide,
        height: actionHitHeight
      )
    } else {
      menuFrame = .zero
    }
    if showsLike {
      let likeX = showsMenu
        ? actionsX + menuSide + TiebaPostRowLayout.actionGap
        : actionAnchorRight - likeWidth
      likeFrame = CGRect(
        x: likeX,
        y: actionY,
        width: likeWidth,
        height: actionHitHeight
      )
      let likeContentWidth = likeIconSide + (likeTextWidth > 0 ? likeGap + likeTextWidth : 0)
      // 回复行的点赞内容贴帧右缘（帧本身已外扩到屏幕右缘附近），不再居中，
      // 否则 44pt 命中区把图标又推回屏内 13pt（用户：楼中楼页点赞离右边太远）。
      let likeContentX = role == .reply
        ? likeFrame.maxX - likeContentWidth
        : likeFrame.minX + (likeWidth - likeContentWidth) / 2
      likeIconFrame = CGRect(
        x: likeContentX,
        y: actionY + (actionHitHeight - likeIconSide) / 2,
        width: likeIconSide,
        height: likeIconSide
      )
      if likeText.isEmpty == false {
        let likeLabelHeight = ceil(actionFont.lineHeight)
        likeCountFrame = CGRect(
          x: likeIconFrame.maxX + likeGap,
          y: actionY + (actionHitHeight - likeLabelHeight) / 2,
          width: max(likeTextWidth, 0),
          height: likeLabelHeight
        )
      } else {
        likeCountFrame = nil
      }
    } else {
      likeFrame = .zero
      likeIconFrame = .zero
      likeCountFrame = nil
    }
    // 点踩按钮已从 UI 移除（全应用）：帧归零，视图层据此隐藏控件。
    disagreeFrame = .zero
    disagreeIconFrame = .zero
    disagreeCountFrame = nil

    let actionsBottom = (showsMenu || showsLike) ? actionY + actionHitHeight : 0
    let authorBottom = max(
      max(avatarFrame.maxY, metaFrame.maxY),
      max(badgeBottom, actionsBottom)
    )
    y = authorBottom + (role == .hero ? TiebaDesignSystem.Space.ms : TiebaPostRowLayout.authorBottom)
    state.y = y
  }
}
