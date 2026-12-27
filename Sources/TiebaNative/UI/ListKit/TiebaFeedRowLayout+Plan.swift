// TiebaFeedRowLayout 帧计划（S3 千行拆分：从 TiebaFeedRowLayout.swift 逐字搬出，纯搬运）。
// 职责：plan(blocks:geometry:) —— 把测量块落成行内各子视图帧与内容高度。
// 测量期算总高、绘制期摆子视图共用这一个函数，保证「测画一致」；纯算术、无状态。

import UIKit

extension TiebaFeedRowLayout {
  /// 帧计划（纯算术）。测量期用它算总高，绘制期用它摆子视图 —— 同一函数，
  /// 保证"测多少、画多少"。
  static func plan(blocks: TiebaFeedRowBlocks, geometry: Geometry) -> TiebaFeedRowLayoutPlan {
    let cardX = geometry.cardMarginH
    let cardY = geometry.cardMarginV
    let innerX = cardX + geometry.cardPaddingX
    let avatarSize = geometry.scene.avatarSize
    let contentIndent = avatarSize + avatarGap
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
    let headerTop = cardY + geometry.cardPaddingTop
    let nameRowHeight = geometry.lineHeights.subhead
    // AX1+：名字与时间/句柄拆成上下两行，避免把「发帖于…」挤成省略号。
    // issue #16：搜索卡恒走两行头部（名字 / 时间·吧名），与 AX 分支同一套几何。
    let headerWidth = geometry.contentWidth - contentIndent - (blocks.showsMenu ? menuButtonSize + headerTextGap : 0)
    let stacksHeaderForAccessibility = blocks.searchStyle || geometry.scene == .following
      || (blocks.timeWidth != nil && (blocks.timeWidth ?? 0) + headerTextGap
        + blocks.displayNameWidth > headerWidth)
      || geometry.fonts.displayName.pointSize >= 28
    let hasMeta = blocks.handleWidth != nil || blocks.timeWidth != nil
    let ipHeight = geometry.fonts.ip.lineHeight
    let stackedContentHeight = nameRowHeight
      + (stacksHeaderForAccessibility && hasMeta ? 1 + nameRowHeight : 0)
      + (blocks.ipWidth == nil ? 0 : 1 + ipHeight)
    let headerHeight = stacksHeaderForAccessibility
      ? max(avatarSize, stackedContentHeight)
      : blocks.headerHeight
    let avatarY = geometry.scene.isExplore ? headerTop + (headerHeight - avatarSize) / 2 : headerTop
    let avatarFrame = CGRect(x: innerX, y: avatarY, width: avatarSize, height: avatarSize)
    let nameContentHeight = nameRowHeight + (blocks.ipWidth == nil ? 0 : 1 + ipHeight)
    let nameTop = stacksHeaderForAccessibility
      ? headerTop
      : headerTop + max((headerHeight - nameContentHeight) / 2, 0)
    // 右上角「更多」钮在 headerRow 里参与 flex 布局（26pt +
    // headerRow gap 10），名字行可用宽度必须让位，否则长名会压到按钮下面。
    let menuButtonFrame: CGRect? = blocks.showsMenu
      ? CGRect(
          x: innerX + geometry.contentWidth - menuButtonSize,
          y: headerTop + (headerHeight - menuButtonSize) / 2,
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

    // 元信息（@昵称 + 时间）是**一个** label：宽度 = 两段自然宽 + 段间 4pt（段间空隙
    // 由模型侧烘进 kern，见 metaAttributed）。只有一段时不含段间空隙。
    let handleWidth = blocks.handleWidth ?? 0
    let timeWidth = blocks.timeWidth ?? 0
    let gapBetween = (blocks.handleWidth != nil && blocks.timeWidth != nil) ? headerTextGap : 0
    let metaNaturalWidth = handleWidth + gapBetween + timeWidth
    // 单行头部先给元信息（时间等）预留自然宽，名字只拿剩余宽度并截断：长昵称不能把
    // 日期/时间挤成省略号（菜单钮的让位已包含在 availableNameWidth 里）。元信息本身
    // 宽过整行时才会截断。
    let reservedMetaWidth = (hasMeta && !stacksHeaderForAccessibility)
      ? min(metaNaturalWidth, availableNameWidth)
      : 0
    let reservedForMeta = reservedMetaWidth > 0
      ? min(reservedMetaWidth + headerTextGap, availableNameWidth)
      : 0
    let displayNameWidth = min(blocks.displayNameWidth, max(availableNameWidth - reservedForMeta, 0))
    let displayNameFrame = CGRect(x: nameX, y: nameTop, width: displayNameWidth, height: nameRowHeight)
    // 名字行的硬右界 = nameX + availableNameWidth（让位 × 钮后与旧实现的
    // 名字列宽一致）；handle/time 依次排在 displayName 之后、超宽即截断。
    let nameRowRight = nameX + availableNameWidth
    var nameCursor = displayNameFrame.maxX
    var metaFrame: CGRect?
    if hasMeta {
      if stacksHeaderForAccessibility {
        metaFrame = CGRect(
          x: nameX,
          y: displayNameFrame.maxY + 1,
          width: availableNameWidth,
          height: nameRowHeight
        )
        nameCursor = nameX
      } else {
        let x = geometry.scene == .recommendation
          ? max(nameCursor + headerTextGap, nameRowRight - metaNaturalWidth)
          : nameCursor + headerTextGap
        let width = max(min(metaNaturalWidth, nameRowRight - x), 0)
        // 名字（16pt）与元信息（12pt）并排：字号不同时按基线对齐会让小字视觉重心偏低。
        // 这里用两段实际字形墨迹盒的中心对齐：把元信息 frame 顶下移量算成
        // 「两段中心相对基线之差」减去「两段基线相对框顶之差」，使画出的字形视觉居中。
        let baselineDifference = TiebaFeedRowLayout.drawnBaselineOffsetFromTop(
          font: geometry.fonts.time, lineHeight: nameRowHeight
        ) - TiebaFeedRowLayout.drawnBaselineOffsetFromTop(
          font: geometry.fonts.displayName, lineHeight: nameRowHeight
        )
        let metaCenterShift: CGFloat
        if let nameCenter = blocks.nameGlyphCenter, let metaCenter = blocks.metaGlyphCenter {
          metaCenterShift = (metaCenter - nameCenter) - baselineDifference
        } else {
          metaCenterShift = 0
        }
        metaFrame = CGRect(
          x: x, y: nameTop + metaCenterShift, width: width, height: nameRowHeight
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

    // ── 内容列（顺序与旧实现内容列子节点一致：正文 → 媒体 → 引用 → chip → 操作栏）──
    // 两行头部（AX 放大字号 / 搜索卡）时，名字行与元信息行实际只排到
    // stackedContentHeight，而 headerHeight 取 max(avatarSize, …) 可能比它高：
    // 直接按 headerHeight 落正文会让标题压到「发帖于…」行上（issue #16 反馈
    // 「完全没有间隔」）。显式从头部实际排布高度之下起排；单行头部保持原公式。
    // 正文列贴着头像左边（flushContent）时，头像底边正好在正文列上方：不能再用
    // 单行头部的 -6pt 上提（那是给"缩进到名字列"的正文用的视觉对齐，flush 之后
    // 标题会顶到头像底边上，issue #16 反馈"标题完全贴着头像下边缘"）。flush 行
    // 统一按「头部实际高度与头像底边取大 + 12pt」起排。
    let flushContentTopGap = geometry.flushContentTopGap
    let contentColumnGap = geometry.contentColumnGap
    var cursor: CGFloat
    if blocks.flushContent {
      let headerBottom = headerTop + max(headerHeight, avatarSize, stackedContentHeight)
      cursor = headerBottom + flushContentTopGap
    } else if stacksHeaderForAccessibility {
      cursor = headerTop + headerHeight + 8
    } else {
      cursor = headerTop + headerHeight + 8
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
    let bodyWidth = contentW - (blocks.sideMediaWidth.map { $0 + sideGap } ?? 0)
    let bodyTop = cursor
    if blocks.hasBody {
      var bodyY = nextChildY()
      if let titleHeight = blocks.titleHeight {
        titleFrame = CGRect(x: contentX, y: bodyY, width: bodyWidth, height: titleHeight)
        bodyY += titleHeight
      }
      if let abstractHeight = blocks.abstractHeight {
        if blocks.titleHeight != nil { bodyY += geometry.paragraphGap }
        abstractFrame = CGRect(
          x: contentX,
          y: bodyY,
          width: bodyWidth,
          height: abstractHeight
        )
        bodyY += abstractHeight
      }
      if let showMoreHeight = blocks.showMoreHeight {
        let width = min(max(44, blocks.showMoreWidth ?? bodyWidth), bodyWidth)
        // 展开区独占至少 44pt，不外扩至相邻媒体。
        let textFrame = CGRect(
          x: contentX,
          y: bodyY + geometry.showMoreGap,
          width: width,
          height: showMoreHeight
        )
        showMoreTextFrame = textFrame
        showMoreFrame = textFrame
        bodyY += geometry.showMoreGap + showMoreHeight
      }
      cursor += blocks.bodyHeight
    }

    var mediaFrame: CGRect?
    var mediaItemFrames: [CGRect] = []
    var mediaContentWidth: CGFloat = 0
    if let side = blocks.sideMediaWidth {
      mediaFrame = CGRect(x: contentX + contentW - side, y: bodyTop, width: side, height: side)
      cursor = max(cursor, bodyTop + side)
    } else if let mediaHeight = blocks.mediaHeight {
      if placedAny { cursor += geometry.scene.isExplore ? 4 : 2 }
      let y = nextChildY()
      if blocks.mediaIsGrid {
        // Issue #5 网格：整块收进正文列（与单图同左界），格子在块内坐标里排。
        // 高度与格子尺寸都由 gridMetrics 算，和模型测量同源。
        let metrics = TiebaFeedRowLayout.gridMetrics(
          forCount: blocks.mediaGridCells,
          columnWidth: contentW
        )
        mediaFrame = CGRect(x: contentX, y: y, width: contentW, height: mediaHeight)
        let spacing = stripGap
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
        var x = blocks.flushContent ? geometry.cardPaddingX : geometry.stripLeadInset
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
      // 操作栏独占触摸高度，窄窗口限制各按钮宽度以免互相遮挡。
      let hitHeight = max(actionHeight, 44)
      let visualTop = nextChildY() + geometry.actionRowTopGap
      let hitTop = visualTop - (hitHeight - actionHeight) / 2
      actionRowFrame = CGRect(x: contentX, y: hitTop, width: contentW, height: hitHeight)
      let actionIconSize = geometry.actionIconSize
      let actionGroupGap = geometry.actionGroupGap
      let textWidths = [blocks.replyWidth, blocks.shareWidth, blocks.likeWidth]
      func pairWidth(_ index: Int) -> CGFloat {
        actionIconSize + actionIconGap + textWidths[index]
      }
      // 帧数组顺序保持 [回复, 分享, 点赞]（列表侧按序号分发命中，不能重排）；
      // 视觉位置按 style.txt：评论/点赞靠左成组（组间 24pt），分享收到右端。
      let widths = (0..<3).map { min(contentW / 3, max(44, pairWidth($0))) }
      let replyX = contentX
      let shareX = contentX + contentW - widths[1]
      let likeX = min(replyX + widths[0] + actionGroupGap, shareX - widths[2])
      let xs = [replyX, shareX, likeX]
      for i in 0..<3 {
        let iconX = xs[i]
        actionButtonFrames.append(CGRect(
          x: iconX,
          y: hitTop,
          width: widths[i],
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
          width: max(0, min(textWidths[i], widths[i] - actionIconSize - actionIconGap)),
          height: actionHeight
        ))
      }
      cursor += actionHeight + geometry.actionRowTopGap
    }

    let cardHeight = cursor + geometry.cardPaddingBottom - cardY
    return TiebaFeedRowLayoutPlan(
      rowHeight: cardHeight + geometry.cardMarginV * 2,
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
