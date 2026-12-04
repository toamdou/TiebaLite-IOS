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
    var isCardAppearance: Bool
    var avatarSide: CGFloat
    var avatarX: CGFloat
    var replyInset: CGFloat
    var heroInset: CGFloat
    var heroPadding: CGFloat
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
    // 测量可能在后台队列：不读 UIApplication；用行字体实际 pointSize 判断是否进入
    // accessibility 级大字号（AX1 起 nameFont≈25pt；常规极大档仍 <20pt 左右）。
    let isAX = TiebaPostRowLayout.nameFont.pointSize >= 20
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
    // 卡片档下回复也是一张独立白卡；扁平档保留通栏行 + 更大底部留白。
    // 帖子页内部固定扁平：动态页可以用卡片，但楼层/楼中楼不再卡片化。
    let isCardAppearance = false
    // 扁平档的边距常量下沉到 TiebaPostRowLayout：骨架屏与已知主贴占位卡要读同一份，
    // 各写各的就会在首包落地时横移（用户实证"卡片突然变扁平"）。
    let replyInset: CGFloat = isCardAppearance ? TiebaPostRowLayout.cardMarginH : TiebaPostRowLayout.replyInset
    // 帖子页内部固定扁平：主贴不再做悬浮卡面，正文和媒体统一从 16pt 页边距起排。
    let heroInset: CGFloat = 0
    let heroPadding: CGFloat = 16
    let cardW: CGFloat
    let contentX: CGFloat
    let contentW: CGFloat
    switch role {
    case .hero:
      cardW = width
      contentX = heroPadding
      contentW = max(cardW - heroPadding * 2, 0)
    case .context:
      // 上下文与回复共用同一条内容列（头像 16pt、正文 64pt）：父楼和楼中楼列表
      // 是同一段阅读流，左边不对齐看起来就像父楼整块右偏。
      cardW = width
      contentX = replyInset + avatarSide + 12
      contentW = max(width - replyInset - contentX, 0)
    case .reply:
      // 回复：头像列固定在左，作者/正文/媒体共用 body 列。
      if isCardAppearance {
        let pad = TiebaPostRowLayout.cardPadding
        cardW = max(width - TiebaPostRowLayout.cardMarginH * 2, 0)
        contentX = TiebaPostRowLayout.cardMarginH + pad + avatarSide + TiebaPostRowLayout.avatarGap
        contentW = max(cardW - pad * 2 - avatarSide - TiebaPostRowLayout.avatarGap, 0)
      } else {
        cardW = width
        // 子回复紧凑档：16 + 30 + 10 = 56pt 内容列（父楼/帖子页回复是 16 + 36 + 12 = 64pt）。
        contentX = replyInset + avatarSide + (
          inputs.compactReply ? TiebaPostRowLayout.avatarGap : 12
        )
        contentW = max(width - replyInset - contentX, 0)
      }
    }
    let avatarX: CGFloat = if isReply || isContext {
      isCardAppearance ? TiebaPostRowLayout.cardMarginH + TiebaPostRowLayout.cardPadding : replyInset
    } else {
      contentX
    }
    // 父楼摘要默认最多 5 行（旧版 2 行把长父楼永远截死）；点「展开全文」后原地不限行。
    // hero / 回复仍不限行。
    contentMaxLines = isContext ? (inputs.contextExpanded ? 0 : 5) : 0
    // 正文/楼中楼的行距因子：TextNode 不读段落样式的 minimumLineHeight，只能按「基准字体 + 目标行高」反推
    //（唯一换算在 TiebaTextLineMetrics）。字号/行高与 buildContent 同源：主贴 15pt/22pt、楼中楼 14pt/20pt，都乘字号缩放。
    let textScale = CGFloat(inputs.fontScale)
    contentLineSpacing = TiebaTextLineMetrics.lineSpacingFactor(
      for: UIFont.systemFont(ofSize: 17 * textScale, weight: .regular),
      targetLineHeight: 26 * textScale
    )
    subPostLineSpacing = TiebaTextLineMetrics.lineSpacingFactor(
      for: UIFont.systemFont(ofSize: 14 * textScale, weight: .regular),
      targetLineHeight: 21 * textScale
    )

    let cardTop: CGFloat
    let topPadding: CGFloat
    switch role {
    case .hero:
      cardTop = 0
      topPadding = 16
    case .context:
      cardTop = 0
      topPadding = TiebaPostRowLayout.replyTopPadding
    case .reply:
      cardTop = isCardAppearance ? TiebaPostRowLayout.cardMarginV : 0
      // 楼中楼页子回复收紧到 4pt（上下各 4 = 行间净距 8pt，见 subReplySpacing）：
      // 与父楼的 12pt 上留白形成层级，子回复更像同一段对话的续行。
      topPadding = isCardAppearance
        ? TiebaPostRowLayout.cardPadding
        : (inputs.compactReply ? TiebaPostRowLayout.subReplyTopPadding : TiebaPostRowLayout.replyTopPadding)
    }
    var y = cardTop + topPadding
    return LayoutContext(
      role: role,
      isReply: isReply,
      isContext: isContext,
      isAX: isAX,
      isCardAppearance: isCardAppearance,
      avatarSide: avatarSide,
      avatarX: avatarX,
      replyInset: replyInset,
      heroInset: heroInset,
      heroPadding: heroPadding,
      cardW: cardW,
      contentX: contentX,
      contentW: contentW,
      cardTop: cardTop,
      y: y,
      blockGap: 0,
      gap: 0
    )
  }

  /// 阶段 2/12：标题（仅主贴卡；逐字搬运原件 init 原 230-255 行）。
  mutating func layoutTitle(_ inputs: TiebaPostRowPlanInputs, _ state: inout LayoutContext) {
    let role = state.role
    let contentX = state.contentX
    let contentW = state.contentW
    var y = state.y
    // ── 标题（仅主贴卡）──
    // 卡片顶端第一块，下方留 authorBottom(12) —— 与已知主贴占位卡同尺同距
    //（占位卡 padding 16 / gap 12）：首包落地换卡时标题原地接管，不位移。
    if inputs.isMain, let title = inputs.titleText, title.length > 0 {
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
      y += height + (role == .hero ? 18 : TiebaPostRowLayout.authorBottom)
    }
    state.y = y
  }

  /// 阶段 3/12：作者行 / 徽章 / meta / 操作组 / 作者行底（逐字搬运原件 init 原 257-567 行）。
  mutating func layoutHeaderActions(_ inputs: TiebaPostRowPlanInputs, _ state: inout LayoutContext) {
    let role = state.role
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
    let likeText = inputs.likeText
    let likeIconSide: CGFloat = 18
    let likeGap: CGFloat = 4
    let likeTextWidth = likeText.isEmpty
      ? 0
      : TiebaSimpleText.singleLineWidth(likeText, font: actionFont) + 4
    let actionHitHeight = max(44, ceil(actionFont.lineHeight) + 8)
    let menuSide = actionHitHeight
    let likeWidth = max(
      likeIconSide + (likeTextWidth > 0 ? likeGap + likeTextWidth : 0),
      44
    )
    // 点踩（F-C）：与赞并列在最右（menu · like · disagree）。计数为 0 时只留 18pt
    // 图标 + 44pt 命中框，不占文字宽。
    let disagreeText = inputs.post.disagreeNum > 0
      ? TiebaForumFormat.count(inputs.post.disagreeNum)
      : ""
    let disagreeIconSide = likeIconSide
    let disagreeTextWidth = disagreeText.isEmpty
      ? 0
      : TiebaSimpleText.singleLineWidth(disagreeText, font: actionFont) + 4
    let disagreeWidth = TiebaPostRowLayout.disagreeWidth(
      iconSide: disagreeIconSide,
      textWidth: disagreeTextWidth
    )
    let actionsWidth = menuSide + TiebaPostRowLayout.actionGap + likeWidth
      + TiebaPostRowLayout.actionGap + disagreeWidth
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
      y: y + 2,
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

    let inlineBadgeRight = actionsRight - (stackedActions ? 0 : actionsWidth) - 4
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
      var badgeRowY = nameFrame.maxY + 6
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
    let metaStartY = max(nameFrame.maxY + TiebaPostRowLayout.nameRowGap + 2, badgeBottom + 4)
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
        TiebaSimpleText.singleLineWidth(floorText, font: floorFont) + 4,
        max(metaWidth, 0)
      )
      floorHeight = max(ceil(floorFont.lineHeight), metaLineHeight)
      floorFrame = CGRect(x: metaX, y: metaStartY, width: floorW, height: floorHeight)
      metaX += floorW + 4
      metaWidth = max(metaWidth - floorW - 4, 0)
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

    // 操作组：AX 下独占一行；普通字号仍在作者行右侧，但控件自身为 ≥44pt 命中框。
    let actionY = stackedActions
      ? metaFrame.maxY + 8
      : max(y + nameFrame.height / 2 - actionHitHeight / 2, 0)
    let actionsX = actionsRight - actionsWidth
    menuFrame = CGRect(
      x: actionsX,
      y: actionY,
      width: menuSide,
      height: actionHitHeight
    )
    likeFrame = CGRect(
      x: actionsX + menuSide + TiebaPostRowLayout.actionGap,
      y: actionY,
      width: likeWidth,
      height: actionHitHeight
    )
    let likeContentWidth = likeIconSide + (likeTextWidth > 0 ? likeGap + likeTextWidth : 0)
    let likeContentX = likeFrame.minX + (likeWidth - likeContentWidth) / 2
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
    }
    disagreeFrame = CGRect(
      x: actionsX + menuSide + TiebaPostRowLayout.actionGap + likeWidth
        + TiebaPostRowLayout.actionGap,
      y: actionY,
      width: disagreeWidth,
      height: actionHitHeight
    )
    let disagreeContentWidth = disagreeIconSide
      + (disagreeTextWidth > 0 ? likeGap + disagreeTextWidth : 0)
    let disagreeContentX = disagreeFrame.minX + (disagreeWidth - disagreeContentWidth) / 2
    disagreeIconFrame = CGRect(
      x: disagreeContentX,
      y: actionY + (actionHitHeight - disagreeIconSide) / 2,
      width: disagreeIconSide,
      height: disagreeIconSide
    )
    if disagreeText.isEmpty == false {
      let disagreeLabelHeight = ceil(actionFont.lineHeight)
      disagreeCountFrame = CGRect(
        x: disagreeIconFrame.maxX + likeGap,
        y: actionY + (actionHitHeight - disagreeLabelHeight) / 2,
        width: max(disagreeTextWidth, 0),
        height: disagreeLabelHeight
      )
    }

    let authorBottom = max(
      max(avatarFrame.maxY, metaFrame.maxY),
      max(badgeBottom, actionY + actionHitHeight)
    )
    y = authorBottom + (role == .hero ? 18 : TiebaPostRowLayout.authorBottom)
    state.y = y
  }
}
