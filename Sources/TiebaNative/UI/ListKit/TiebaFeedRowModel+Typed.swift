// TiebaFeedRowModel 强类型直构入口（零 [String: Any] / 零 TiebaRowDict 字符串键查找）
// 直接消费 TiebaTypedFeedRowInput 值类型，几何与测量口径与旧字典构造逐像素一致。

import UIKit

extension TiebaFeedRowModel {
  convenience init(
    pageKey: String,
    index: Int,
    typed input: TiebaTypedFeedRowInput,
    containerWidth: CGFloat
  ) {
    let item = input.item
    let options = input.options
    let fontScale = min(max(CGFloat(options.fontScale), 0.7), 1.45)
    let forumStyle = input.forumStyle
    let forumPinned = forumStyle && input.forumPinned
    let geometry = TiebaFeedRowLayout.geometry(
      containerWidth: containerWidth,
      fontScale: fontScale,
      forumStyle: forumStyle
    )
    let fonts = geometry.fonts
    let lineHeights = geometry.lineHeights
    let highlightQuery = input.highlightQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    let searchStyle = input.searchCard
      && TiebaPreferenceSnapshot.bool("searchCardTwoLine", default: true)
    let flushContent = forumStyle || searchStyle || (
      input.flushContent && TiebaPreferenceSnapshot.bool("cardContentFlush", default: true)
    )
    let textWidth = flushContent ? geometry.contentWidth : geometry.textColumnWidth

    // ── 头部 ──
    let authorNameShow = item.authorNameShow
      .tiebaWithoutReplacementCharacters
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let authorName = item.authorName
      .tiebaWithoutReplacementCharacters
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let displayName = authorNameShow.isEmpty ? (authorName.isEmpty ? "吧友" : authorName) : authorNameShow

    var handleText: String?
    if options.showBothUsername, !authorName.isEmpty, authorName != displayName {
      handleText = "@\(authorName)"
    }

    var timeText: String?
    let rawTimeValue = input.timeType == "last" ? item.lastTime : item.createTime
    if rawTimeValue > 0 {
      let label = options.timestampStyle == "absolute"
        ? TiebaTimeText.absolute(ms: rawTimeValue)
        : TiebaTimeText.relative(ms: rawTimeValue)
      if !label.isEmpty {
        timeText = (input.timeType == "last" ? "回复于 " : "发帖于 ") + label
      }
    }

    let allowsIp = item.showIpLocationOverride ?? options.showIpLocation
    let ipRaw = item.authorIP.trimmingCharacters(in: .whitespacesAndNewlines)
    let ipText: String? = (allowsIp && !ipRaw.isEmpty) ? "IP属地：\(ipRaw)" : nil

    let avatarURL = TiebaRowDict.avatarURL(item.authorPortrait)
    let avatarInitial = displayName.first.map(String.init) ?? "?"

    // ── 正文 ──
    let titleText = TiebaRowDict.singleLine(item.title)
    let abstractText = TiebaRowDict.multiline(item.abstractText)
    let isGood = item.isGood
    let isTop = item.isTop
    let expanded = input.expanded
    let weighted = TiebaFeedRowParser.weightedTextLength(titleText, abstractText)
    let collapseCandidate = weighted > TiebaFeedRowLayout.longTextWeightedChars / max(fontScale, 0.1)
    let collapsed = collapseCandidate && !expanded
    let titleLineLimit = collapsed ? TiebaFeedRowLayout.titleMaxLines : 0
    let abstractLineLimit = collapsed
      ? TiebaFeedRowLayout.collapseLines - TiebaFeedRowLayout.titleMaxLines
      : 0

    var titleAttributed: NSAttributedString?
    let titleBadgeText: String? = (isGood && !titleText.isEmpty) ? "精" : nil
    if !titleText.isEmpty {
      let composed = NSMutableAttributedString()
      if forumPinned {
        composed.append(TiebaFeedRowLayout.microBadge(
          text: "置顶",
          color: .systemBlue,
          font: fonts.title,
          lineHeight: lineHeights.title
        ))
        composed.append(TiebaFeedRowLayout.makeAttributed(
          text: " ",
          font: fonts.title,
          color: .label,
          lineHeight: lineHeights.title
        ))
      }
      if let titleBadgeText {
        composed.append(TiebaFeedRowLayout.microBadge(
          text: titleBadgeText,
          color: .systemOrange,
          font: fonts.title,
          lineHeight: lineHeights.title
        ))
        composed.append(TiebaFeedRowLayout.makeAttributed(
          text: " ",
          font: fonts.title,
          color: .label,
          lineHeight: lineHeights.title
        ))
      }
      composed.append(TiebaFeedRowLayout.makeAttributed(
        text: titleText,
        font: fonts.title,
        color: .label,
        lineHeight: lineHeights.title
      ))
      titleAttributed = composed
    }
    if !highlightQuery.isEmpty {
      titleAttributed = TiebaFeedRowLayout.highlighted(titleAttributed, query: highlightQuery)
    }
    let titleMeasure = titleAttributed.map {
      TiebaRowText.measure($0, width: textWidth, maxLines: titleLineLimit)
    }
    let titleHeight = titleMeasure?.height
    let naturalTitleHeight = titleMeasure?.exactHeight

    var abstractAttributed: NSAttributedString?
    if !abstractText.isEmpty {
      abstractAttributed = TiebaFeedRowLayout.makeAttributed(
        text: abstractText,
        font: fonts.abstract,
        color: .secondaryLabel,
        lineHeight: lineHeights.abstract
      )
    }
    if !highlightQuery.isEmpty {
      abstractAttributed = TiebaFeedRowLayout.highlighted(abstractAttributed, query: highlightQuery)
    }
    let abstractMeasure = abstractAttributed.map {
      TiebaRowText.measure($0, width: textWidth, maxLines: abstractLineLimit)
    }
    let abstractHeight = abstractMeasure?.height
    let naturalAbstractHeight = abstractMeasure?.exactHeight

    var metaAttributed: NSAttributedString?
    var metaParts: [String] = []
    if searchStyle {
      // 搜索卡（连续阅读面）：元信息 = 吧名 · 时间（用户名在上一行主标题）。
      if !item.forumName.isEmpty {
        metaParts.append(item.forumName.hasSuffix("吧") ? item.forumName : "\(item.forumName)吧")
      }
      if let timeText {
        metaParts.append(timeText.hasPrefix("发帖于 ")
          ? String(timeText.dropFirst("发帖于 ".count))
          : timeText)
      }
    } else {
      if let handleText { metaParts.append(handleText) }
      if let timeText {
        metaParts.append(timeText.hasPrefix("发帖于 ")
          ? String(timeText.dropFirst("发帖于 ".count))
          : timeText)
      }
      if let ipText { metaParts.append(ipText) }
    }
    let metaText = metaParts.isEmpty
      ? nil
      : (searchStyle
        ? metaParts.joined(separator: TiebaFeedRowLayout.metaSeparator)
        : "· " + metaParts.joined(separator: TiebaFeedRowLayout.metaSeparator))
    if let metaText {
      metaAttributed = TiebaFeedRowLayout.makeAttributed(
        text: metaText,
        font: fonts.time,
        color: .secondaryLabel,
        lineHeight: lineHeights.subhead
      )
    }
    let nameGlyphCenter: CGFloat?
    let metaGlyphCenter: CGFloat?
    if metaAttributed != nil {
      let nameAttr = TiebaFeedRowLayout.makeAttributed(
        text: displayName,
        font: fonts.displayName,
        color: .label,
        lineHeight: lineHeights.subhead
      )
      nameGlyphCenter = TiebaFeedRowLayout.glyphCenterAboveBaseline(nameAttr)
      metaGlyphCenter = metaAttributed.map(TiebaFeedRowLayout.glyphCenterAboveBaseline)
    } else {
      nameGlyphCenter = nil
      metaGlyphCenter = nil
    }

    let truncated = (titleMeasure?.truncated ?? false) || (abstractMeasure?.truncated ?? false)
    // 展开态也保留「收起」入口才能收回长文；未截断且未展开时不显示入口。
    let isCollapsible = collapseCandidate && (expanded || truncated)
    let showMoreText = expanded ? "收起" : "加载更多"
    let showMoreHeight: CGFloat? = isCollapsible ? lineHeights.subhead + 4 : nil

    // ── 媒体 ──
    let media: [TiebaFeedRowMedia] = options.hideMedia ? [] : item.mediaList.map { $0.toRowMedia() }
    let poster: URL? = (!options.hideMedia && item.isVideo && !item.videoPoster.isEmpty)
      ? TiebaImageURL.normalized(item.videoPoster)
      : nil
    let mediaIsGrid = media.count >= 2 && options.imageGridLayout
    let mediaIsStrip = media.count >= 2 && !mediaIsGrid
    let shownMedia = Array(media.prefix(TiebaFeedRowLayout.maxImagesPerRow))
    var singleMediaHeight: CGFloat?
    var stripHeight: CGFloat?
    var gridHeight: CGFloat?
    var gridCells = 0
    if mediaIsGrid {
      let metrics = TiebaFeedRowLayout.gridMetrics(forCount: media.count, columnWidth: textWidth)
      gridCells = min(media.count, TiebaPostRowLayout.gridMaxCells)
      gridHeight = metrics.height
    } else if mediaIsStrip {
      stripHeight = TiebaFeedRowLayout.stripHeight(for: shownMedia, columnWidth: textWidth)
    } else if let first = media.first {
      singleMediaHeight = TiebaFeedRowLayout.singleMediaHeight(for: first, columnWidth: textWidth)
    } else if poster != nil {
      singleMediaHeight = TiebaFeedRowLayout.mediaFallbackHeight
    }
    let mediaHeight = gridHeight ?? stripHeight ?? singleMediaHeight
    let showsMedia = mediaHeight != nil
    let mediaItemWidths: [CGFloat] = {
      guard mediaIsStrip, let stripHeight else { return [] }
      return shownMedia.map { stripHeight * $0.aspectRatio }
    }()

    // ── 转发引用帖 ──
    var quoteForumText: String?
    var quoteTitleText: String?
    var quoteContentText: String?
    var quoteThreadId: String?
    if item.isShareThread, let origin = item.originThread {
      let qForum = TiebaRowDict.singleLine(origin.forumName)
      let qTitle = TiebaRowDict.singleLine(origin.title)
      let qContent = TiebaRowDict.multiline(origin.contentText)
      quoteForumText = qForum.isEmpty ? nil : qForum
      quoteTitleText = qTitle.isEmpty ? nil : qTitle
      quoteContentText = qContent.isEmpty ? nil : qContent
      quoteThreadId = origin.threadId.isEmpty ? nil : origin.threadId
    }

    var quoteForumAttributed: NSAttributedString?
    var quoteTitleAttributed: NSAttributedString?
    var quoteContentAttributed: NSAttributedString?
    var quoteForumLineHeight: CGFloat?
    var quoteTitleLineHeight: CGFloat?
    var quoteContentLineHeight: CGFloat?
    var naturalQuoteContentHeight: CGFloat?
    var quoteHeight: CGFloat?
    if quoteForumText != nil || quoteTitleText != nil || quoteContentText != nil {
      var stacked = TiebaFeedRowLayout.quotePadding * 2
      var lineCount = 0
      if let quoteForumText {
        quoteForumAttributed = TiebaFeedRowLayout.makeAttributed(
          text: quoteForumText,
          font: fonts.quoteForum,
          color: .secondaryLabel,
          lineHeight: lineHeights.quoteForum
        )
        quoteForumLineHeight = lineHeights.quoteForum
        stacked += lineHeights.quoteForum
        lineCount += 1
      }
      if let quoteTitleText {
        quoteTitleAttributed = TiebaFeedRowLayout.makeAttributed(
          text: quoteTitleText,
          font: fonts.quoteTitle,
          color: .label,
          lineHeight: lineHeights.quoteTitle
        )
        quoteTitleLineHeight = lineHeights.quoteTitle
        stacked += lineHeights.quoteTitle
        lineCount += 1
      }
      if let quoteContentText {
        let content = TiebaFeedRowLayout.makeAttributed(
          text: quoteContentText,
          font: fonts.quoteContent,
          color: .secondaryLabel,
          lineHeight: lineHeights.quoteContent
        )
        quoteContentAttributed = content
        let contentMeasure = TiebaRowText.measure(
          content,
          width: textWidth - TiebaFeedRowLayout.quotePadding * 2,
          maxLines: 2
        )
        quoteContentLineHeight = contentMeasure.height
        naturalQuoteContentHeight = contentMeasure.exactHeight
        stacked += contentMeasure.height
        lineCount += 1
      }
      quoteHeight = stacked + TiebaFeedRowLayout.quoteGap * CGFloat(max(lineCount - 1, 0))
    }

    // ── 吧名徽章 ──
    let forumName = item.forumName
    // 吧页内每行都属于当前吧：不展示冗余的吧名徽章（forumStyle 隔离）。
    // 例外：搜索卡关掉「双行头部」时元信息不显示吧名，改由吧名 chip 兜底（默认双行不重复）。
    let showsForumChip = item.showForumPill && !forumName.isEmpty
      && (!forumStyle || (input.searchCard && !searchStyle))
    let chipText = forumName.isEmpty ? "" : "\(forumName)吧"
    let chipTextWidth = TiebaRowText.singleLineWidth(chipText, font: fonts.chipText)
    let chipHeight = TiebaFeedRowLayout.chipPadding * 2 + max(TiebaFeedRowLayout.chipAvatarSize, lineHeights.chipText)
    let chipWidth = TiebaFeedRowLayout.chipPadding * 2
      + TiebaFeedRowLayout.chipAvatarSize
      + TiebaFeedRowLayout.chipGap
      + chipTextWidth
      + 4
    let forumAvatarURL: URL? = (showsForumChip || item.forumIdentity || !item.forumAvatar.isEmpty)
      ? TiebaRowDict.avatarURL(item.resolvedForumAvatar())
      : nil
    let cleanForum = forumName.hasSuffix("吧") ? String(forumName.dropLast()) : forumName
    let forumChipInitial = cleanForum.first.map(String.init) ?? "吧"

    // ── 操作栏 ──
    let showsActions = !options.hideActions
    let replyText = TiebaForumFormat.count(item.replyNum)
    let shareText = item.shareNum > 0 ? TiebaForumFormat.count(item.shareNum) : "分享"
    let likeText = item.zanNum > 0 ? TiebaForumFormat.count(item.zanNum) : "赞"
    let isLiked = item.hasAgree

    let menuOptions = options.closeMenuOptions.filter {
      ["dislike", "block", "block-forum", "copy-title"].contains($0)
    }

    // ── 置顶横幅（仅非吧页连续流沿用；吧页置顶行走普通阅读行 + 轻量标识）──
    let isBanner = isTop && !forumStyle
    let bannerText: String
    if isBanner {
      let base = titleText.isEmpty ? "置顶帖子" : titleText
      bannerText = base.count <= TiebaFeedRowLayout.topTitleMax
        ? base
        : String(base.prefix(TiebaFeedRowLayout.topTitleMax)) + "…"
    } else {
      bannerText = ""
    }

    let nameRowHeight = lineHeights.subhead
    let headerHeight = max(TiebaFeedRowLayout.avatarSize, nameRowHeight)
    var bodyHeight: CGFloat = 0
    if let titleHeight { bodyHeight += titleHeight }
    if let abstractHeight { bodyHeight += geometry.paragraphGap + abstractHeight }
    if let showMoreHeight { bodyHeight += geometry.showMoreGap + showMoreHeight }

    let actionHeight: CGFloat? = showsActions
      ? max(geometry.actionRowMinHeight, lineHeights.actionText)
      : nil

    let bannerBadgeWidth = isBanner ? TiebaRowText.singleLineWidth("置顶", font: fonts.badge) + 16 : 0
    let bannerTextWidth = isBanner
      ? max(
        geometry.containerWidth
          - TiebaFeedRowLayout.bannerPaddingH * 2
          - TiebaFeedRowLayout.bannerIconSize
          - TiebaFeedRowLayout.bannerGap * 2
          - bannerBadgeWidth,
        1
      )
      : 0
    let bannerTextHeight = isBanner
      ? TiebaSimpleText.measureHeight(
        TiebaFeedRowLayout.makeAttributed(
          text: bannerText,
          font: fonts.bannerText,
          color: .label,
          lineHeight: lineHeights.bannerText
        ),
        width: bannerTextWidth,
        maxLines: 0
      )
      : 0

    let blocks = TiebaFeedRowBlocks(
      isBanner: isBanner,
      showsMenu: !isBanner && !menuOptions.isEmpty,
      searchStyle: searchStyle,
      flushContent: flushContent,
      headerHeight: headerHeight,
      titleHeight: titleHeight,
      abstractHeight: abstractHeight,
      showMoreHeight: showMoreHeight,
      naturalTitleHeight: naturalTitleHeight,
      naturalAbstractHeight: naturalAbstractHeight,
      naturalQuoteContentHeight: naturalQuoteContentHeight,
      bodyHeight: bodyHeight,
      mediaHeight: mediaHeight,
      mediaIsStrip: mediaIsStrip,
      mediaIsGrid: mediaIsGrid,
      mediaGridCells: gridCells,
      mediaItemWidths: mediaItemWidths,
      quoteHeight: quoteHeight,
      quoteForumHeight: quoteForumLineHeight,
      quoteTitleHeight: quoteTitleLineHeight,
      quoteContentHeight: quoteContentLineHeight,
      chipHeight: showsForumChip ? chipHeight : nil,
      chipWidth: showsForumChip ? chipWidth : nil,
      actionHeight: actionHeight,
      displayNameWidth: TiebaRowText.singleLineWidth(displayName, font: fonts.displayName),
      nameGlyphCenter: nameGlyphCenter,
      metaGlyphCenter: metaGlyphCenter,
      handleWidth: nil,
      timeWidth: metaText.map { TiebaRowText.singleLineWidth($0, font: fonts.time) },
      ipWidth: nil,
      showMoreWidth: showMoreHeight == nil
        ? nil
        : TiebaRowText.singleLineWidth(showMoreText, font: fonts.showMore),
      replyWidth: TiebaRowText.singleLineWidth(replyText, font: fonts.actionText),
      shareWidth: TiebaRowText.singleLineWidth(shareText, font: fonts.actionText),
      likeWidth: TiebaRowText.singleLineWidth(likeText, font: fonts.actionText),
      bannerHeight: isBanner
        ? TiebaFeedRowLayout.bannerPaddingV * 2 + max(
            TiebaFeedRowLayout.bannerIconSize,
            lineHeights.quoteForum + 4,
            bannerTextHeight
          )
        : 0,
      bannerBadgeWidth: bannerBadgeWidth
    )

    let plan = TiebaFeedRowLayout.plan(blocks: blocks, geometry: geometry)
    self.init(
      pageKey: pageKey,
      index: index,
      threadId: item.threadId,
      containerWidth: geometry.containerWidth,
      bodyColumnWidth: textWidth,
      fontScale: fontScale,
      avatarURL: avatarURL,
      avatarInitial: avatarInitial,
      displayName: displayName,
      timeText: timeText,
      ipText: ipText,
      metaAttributed: metaAttributed,
      titleText: titleText,
      titlePrefix: isGood ? "精品 " : nil,
      titleBadgeText: titleBadgeText,
      abstractText: abstractText,
      highlightQuery: highlightQuery,
      isCollapsible: isCollapsible,
      showMoreText: showMoreText,
      expanded: expanded,
      titleLineLimit: titleLineLimit,
      abstractLineLimit: abstractLineLimit,
      media: media,
      videoPosterURL: poster,
      singleMediaHeight: singleMediaHeight,
      stripHeight: stripHeight,
      mediaIsStrip: mediaIsStrip,
      mediaIsGrid: mediaIsGrid,
      showsVideoPoster: !mediaIsStrip && !mediaIsGrid && media.isEmpty && poster != nil,
      showsMedia: showsMedia,
      quoteForumText: quoteForumText,
      quoteTitleText: quoteTitleText,
      quoteContentText: quoteContentText,
      quoteThreadId: quoteThreadId,
      showsForumChip: showsForumChip,
      isForumIdentity: item.forumIdentity,
      forumName: forumName,
      forumAvatarURL: forumAvatarURL,
      forumChipInitial: forumChipInitial,
      showsActions: showsActions,
      replyText: replyText,
      shareText: shareText,
      likeText: likeText,
      isLiked: isLiked,
      likeCount: item.zanNum,
      isTopBanner: isBanner,
      bannerText: bannerText,
      isForumStyle: forumStyle,
      isForumPinned: forumPinned,
      menuOptions: menuOptions,
      showsImageContextMenu: options.imageContextMenu,
      showsCardContextMenu: options.cardContextMenu,
      geometry: geometry,
      blocks: blocks,
      plan: plan,
      titleAttributed: titleAttributed,
      abstractAttributed: abstractAttributed,
      quoteForumAttributed: quoteForumAttributed,
      quoteTitleAttributed: quoteTitleAttributed,
      quoteContentAttributed: quoteContentAttributed,
      bannerAttributed: isBanner
        ? TiebaFeedRowLayout.makeAttributed(
            text: bannerText,
            font: fonts.bannerText,
            color: .label,
            lineHeight: lineHeights.bannerText
          )
        : nil
    )
  }
}
