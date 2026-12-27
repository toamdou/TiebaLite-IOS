// TiebaSimpleRowModel 强类型直构入口（零 [String: Any] / 零字符串键查找）
// 直接消费 TiebaTypedSimpleRow，几何与测量口径与旧字典构造逐像素一致。

import UIKit

extension TiebaSimpleRowModel {
  convenience init(
    pageKey: String,
    index: Int,
    typed row: TiebaTypedSimpleRow,
    containerWidth: CGFloat
  ) {
    let width = max(containerWidth, 0)
    let variant = row.variant

    func color(_ hex: String?, _ fallback: UIColor?) -> UIColor? {
      guard let hex, !hex.isEmpty else { return fallback }
      return tiebaColor(from: hex) ?? fallback
    }
    func number(_ value: Double?, _ fallback: CGFloat) -> CGFloat {
      value.map { CGFloat($0) } ?? fallback
    }
    func makeBlock(
      text: String,
      lines: Int = 1,
      width: CGFloat,
      sizeOverride: Double?,
      weightOverride: Double?,
      lineHeightOverride: Double?,
      fallbackSize: CGFloat,
      fallbackWeight: Double
    ) -> TiebaSimpleTextBlock? {
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return nil }
      let size = sizeOverride.map { CGFloat($0) } ?? fallbackSize
      let weight = TiebaSimpleText.weight(weightOverride ?? fallbackWeight)
      let font = TiebaSimpleText.font(size: size, weight: weight)
      let lineHeight = TiebaSimpleText.lineHeight(
        lineHeightOverride,
        font: font,
        scale: TiebaTypography.uiScale(),
        textStyle: TiebaSimpleText.textStyle(for: size)
      )
      let attributed = TiebaSimpleText.makeAttributed(text: trimmed, font: font, lineHeight: lineHeight)
      let height = TiebaSimpleText.measureHeight(attributed, width: width, maxLines: lines)
      return TiebaSimpleTextBlock(
        attributed: attributed,
        font: font,
        lineHeight: lineHeight,
        height: height,
        text: trimmed,
        lines: max(lines, 1),
        singleLineWidth: TiebaSimpleText.singleLineWidth(trimmed, font: font)
      )
    }

    switch variant {
    case .user:
      let paddingH = number(row.paddingH, 12)
      let paddingV = number(row.paddingV, 12)
      let gap = number(row.gap, 10)
      let avatarSize = number(row.avatarSize, 40)
      let marginH = number(row.marginH, 0)
      let marginV = number(row.marginV, 0)
      let borderWidth = number(row.borderWidth, 0)
      let bottomMargin = number(row.marginBottom, 0)
      let showsChevron = row.showsChevron
      let chevronSize = number(row.chevronSize, 14)
      let subtitleMarginTop = number(row.subtitleMarginTop, 0)
      let chevronWeight = TiebaSimpleText.weight(row.chevronWeight ?? 400)
      let contentWidth = max(width - marginH * 2 - (paddingH + borderWidth) * 2, 0)
      let textWidth = max(
        contentWidth - avatarSize - gap - (showsChevron ? chevronSize + gap : 0),
        0
      )
      let badgePaddingH = number(row.badgePaddingH, 5)
      let badgePaddingV = number(row.badgePaddingV, 1)
      let badgeSpacing = number(row.badgeSpacing, 6)
      let badgeBlock = makeBlock(
        text: row.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : row.badge,
        width: max(textWidth * 0.5 - 2 * badgePaddingH, 0),
        sizeOverride: row.badgeSize, weightOverride: row.badgeWeight, lineHeightOverride: row.badgeLineHeight,
        fallbackSize: 10, fallbackWeight: 700
      )
      let reserved = badgeBlock.map { min(textWidth * 0.5, $0.singleLineWidth + badgePaddingH * 2) + badgeSpacing } ?? 0
      let titleBlock = makeBlock(
        text: row.title, width: max(textWidth - reserved, 0),
        sizeOverride: row.titleSize, weightOverride: row.titleWeight, lineHeightOverride: row.titleLineHeight,
        fallbackSize: 14, fallbackWeight: 600
      )
      let subtitleBlock = makeBlock(
        text: row.subtitle, width: textWidth,
        sizeOverride: row.subtitleSize, weightOverride: row.subtitleWeight, lineHeightOverride: row.subtitleLineHeight,
        fallbackSize: 11, fallbackWeight: 400
      )
      let textHeight = max(titleBlock?.height ?? 0, badgeBlock.map { $0.height + badgePaddingV * 2 } ?? 0)
        + (subtitleBlock.map { subtitleMarginTop + $0.height } ?? 0)
      let measuredHeight = borderWidth * 2 + marginV * 2 + paddingV * 2
        + max(avatarSize, textHeight) + bottomMargin
      let a11y = row.a11y.isEmpty ? (titleBlock?.text ?? "") : row.a11y
      self.init(
        pageKey: pageKey,
        index: index,
        variant: variant,
        containerWidth: width,
        measuredHeight: measuredHeight,
        accessibilityLabel: a11y,
        marginH: marginH,
        bottomMargin: bottomMargin,
        gap: gap,
        titleBlock: titleBlock,
        chevronWeight: chevronWeight,
        sectionDotSize: .zero,
        payload: .user(.init(
          marginV: marginV,
          paddingH: paddingH,
          paddingV: paddingV,
          cornerRadius: number(row.radius, 20),
          borderWidth: borderWidth,
          backgroundColor: color(row.colors.bg, TiebaSimpleRowPalette.default.base.card),
          borderColor: color(row.colors.borderColor, nil),
          avatarSize: avatarSize,
          avatarURL: TiebaSimpleRowParser.avatarURL(row.avatar),
          avatarInitial: row.avatarInitial,
          showsChevron: showsChevron,
          chevronSize: chevronSize,
          chevronColor: color(row.colors.chevronColor, nil),
          subtitleBlock: subtitleBlock,
          subtitleMarginTop: subtitleMarginTop,
          badgeText: row.badge.isEmpty ? nil : row.badge,
          badgeBlock: badgeBlock,
          badgeTextColor: color(row.colors.badgeColor, nil),
          badgeBackgroundColor: color(row.colors.badgeBg, nil),
          badgePaddingH: badgePaddingH,
          badgePaddingV: badgePaddingV,
          badgeRadius: number(row.badgeRadius, 8),
          badgeSpacing: badgeSpacing,
          typeIconSize: 13,
          bodyGap: 3,
          headerGap: 8
        ))
      )

    case .message:
      let paddingH = number(row.paddingH, 12)
      let paddingV = number(row.paddingV, 12)
      let gap = number(row.gap, 10)
      let avatarSize = number(row.avatarSize, 40)
      let marginH = number(row.marginH, 0)
      let marginV = number(row.marginV, 0)
      let borderWidth = number(row.borderWidth, 0)
      let bottomMargin = number(row.marginBottom, 8)
      let typeIconName: String? = row.icon.isEmpty ? nil : row.icon
      let typeIconSize = number(row.iconSize, 13)
      let bodyGap = number(row.bodyGap, 3)
      let headerGap = number(row.headerGap, 8)
      let bodyWidth = max(
        width - marginH * 2 - (paddingH + borderWidth) * 2 - avatarSize - gap,
        0
      )
      let nameWidth = max(
        bodyWidth - (typeIconName == nil ? 0 : typeIconSize + headerGap),
        0
      )
      let titleBlock = makeBlock(
        text: row.name, width: nameWidth,
        sizeOverride: row.nameSize, weightOverride: row.nameWeight, lineHeightOverride: row.nameLineHeight,
        fallbackSize: 15, fallbackWeight: 600
      )
      let contentLines = max(row.contentLines ?? 2, 1)
      let contentBlock = makeBlock(
        text: row.content, lines: contentLines, width: bodyWidth,
        sizeOverride: row.contentSize, weightOverride: row.contentWeight, lineHeightOverride: row.contentLineHeight,
        fallbackSize: 15, fallbackWeight: 400
      )
      let threadBlock = makeBlock(
        text: row.threadTitle, width: bodyWidth,
        sizeOverride: row.threadTitleSize, weightOverride: row.threadTitleWeight, lineHeightOverride: row.threadTitleLineHeight,
        fallbackSize: 12, fallbackWeight: 400
      )
      let timeBlock = makeBlock(
        text: row.time, width: bodyWidth,
        sizeOverride: row.timeSize, weightOverride: row.timeWeight, lineHeightOverride: row.timeLineHeight,
        fallbackSize: 11, fallbackWeight: 400
      )
      var bodyHeight = (titleBlock?.height ?? 0)
      if let contentBlock { bodyHeight += bodyGap + contentBlock.height }
      if let threadBlock { bodyHeight += bodyGap + threadBlock.height }
      if let timeBlock { bodyHeight += bodyGap + timeBlock.height }
      let measuredHeight = borderWidth * 2 + marginV * 2 + paddingV * 2
        + max(avatarSize, bodyHeight) + bottomMargin
      self.init(
        pageKey: pageKey,
        index: index,
        variant: variant,
        containerWidth: width,
        measuredHeight: measuredHeight,
        accessibilityLabel: row.a11y.isEmpty
          ? [row.name, row.content, row.threadTitle, row.time].filter { !$0.isEmpty }.joined(separator: "，")
          : row.a11y,
        marginH: marginH,
        bottomMargin: bottomMargin,
        gap: gap,
        titleBlock: titleBlock,
        chevronWeight: .regular,
        sectionDotSize: .zero,
        payload: .message(.init(
          marginV: marginV,
          paddingH: paddingH,
          paddingV: paddingV,
          cornerRadius: number(row.radius, 20),
          borderWidth: borderWidth,
          backgroundColor: color(row.colors.bg, TiebaSimpleRowPalette.default.base.card),
          borderColor: color(row.colors.borderColor, nil),
          avatarSize: avatarSize,
          avatarURL: TiebaSimpleRowParser.avatarURL(row.avatar),
          avatarInitial: row.avatarInitial,
          isUnread: row.isUnread,
          unreadDotColor: color(row.colors.unreadDotColor, nil),
          typeIconName: typeIconName,
          typeIconSize: typeIconSize,
          typeIconColor: color(row.colors.iconColor, nil),
          bodyGap: bodyGap,
          headerGap: headerGap,
          contentBlock: contentBlock,
          threadBlock: threadBlock,
          timeBlock: timeBlock
        ))
      )

    case .section:
      let marginH = number(row.marginH, 28)
      let topSpacing = number(row.marginTop, 18)
      let bottomMargin = number(row.marginBottom, 8)
      let dotColor = color(row.colors.dotColor, nil)
      let dotSize = CGSize(
        width: number(row.dotWidth, 4),
        height: number(row.dotHeight, 14)
      )
      let dotSpacing = number(row.dotSpacing, 7)
      let chipPaddingH = number(row.chipPaddingH, 8)
      let chipPaddingV = number(row.chipPaddingV, 2)
      let contentWidth = max(width - marginH * 2, 0)
      let chipBlock = makeBlock(
        text: row.count, width: max(contentWidth * 0.5 - chipPaddingH * 2, 0),
        sizeOverride: row.countSize, weightOverride: row.countWeight, lineHeightOverride: row.countLineHeight,
        fallbackSize: 11, fallbackWeight: 600
      )
      let chipTotalWidth = chipBlock.map { min(contentWidth * 0.5, $0.singleLineWidth + chipPaddingH * 2) } ?? 0
      let titleWidth = max(contentWidth - dotSize.width - dotSpacing - (chipTotalWidth > 0 ? chipTotalWidth + 8 : 0), 0)
      let titleBlock = makeBlock(
        text: row.title, width: titleWidth,
        sizeOverride: row.titleSize, weightOverride: row.titleWeight, lineHeightOverride: row.titleLineHeight,
        fallbackSize: 15, fallbackWeight: 700
      )
      let lineBase = max(
        dotSize.height,
        titleBlock?.height ?? 0,
        chipBlock.map { $0.height + chipPaddingV * 2 } ?? 0
      )
      let measuredHeight = topSpacing + lineBase + bottomMargin
      let a11y = row.a11y.isEmpty ? (titleBlock?.text ?? "") : row.a11y
      self.init(
        pageKey: pageKey,
        index: index,
        variant: variant,
        containerWidth: width,
        measuredHeight: measuredHeight,
        accessibilityLabel: a11y,
        marginH: marginH,
        bottomMargin: bottomMargin,
        gap: number(row.gap, 7),
        titleBlock: titleBlock,
        chevronWeight: .regular,
        sectionDotSize: dotSize,
        payload: .section(.init(
          topSpacing: topSpacing,
          sectionDotColor: dotColor,
          sectionDotSpacing: dotSpacing,
          countChipText: row.count.isEmpty ? nil : row.count,
          countChipBlock: chipBlock,
          countChipBackgroundColor: color(row.colors.chipBg, nil),
          countChipTextColor: color(row.colors.chipTextColor, nil),
          countChipPaddingH: chipPaddingH,
          countChipPaddingV: chipPaddingV,
          countChipRadius: number(row.chipRadius, 8)
        ))
      )

    case .summary:
      let marginH = number(row.marginH, 16)
      let paddingH = number(row.paddingH, 14)
      let paddingV = number(row.paddingV, 13)
      let gap = number(row.gap, 12)
      let bottomMargin = number(row.marginBottom, 6)
      let iconBoxSize = number(row.iconBox, 40)
      let subtitleMarginTop = number(row.subtitleMarginTop, 2)
      let contentWidth = max(width - marginH * 2 - paddingH * 2, 0)
      let textWidth = max(contentWidth - iconBoxSize - gap, 0)
      let titleBlock = makeBlock(
        text: row.title, width: textWidth,
        sizeOverride: row.titleSize, weightOverride: row.titleWeight, lineHeightOverride: row.titleLineHeight,
        fallbackSize: 16, fallbackWeight: 600
      )
      let subtitleBlock = makeBlock(
        text: row.subtitle, width: textWidth,
        sizeOverride: row.subtitleSize, weightOverride: row.subtitleWeight, lineHeightOverride: row.subtitleLineHeight,
        fallbackSize: 12, fallbackWeight: 400
      )
      let textHeight = (titleBlock?.height ?? 0)
        + (subtitleBlock.map { subtitleMarginTop + $0.height } ?? 0)
      let measuredHeight = paddingV * 2 + max(iconBoxSize, textHeight) + bottomMargin
      let a11y = row.a11y.isEmpty ? (titleBlock?.text ?? "") : row.a11y
      self.init(
        pageKey: pageKey,
        index: index,
        variant: variant,
        containerWidth: width,
        measuredHeight: measuredHeight,
        accessibilityLabel: a11y,
        marginH: marginH,
        bottomMargin: bottomMargin,
        gap: gap,
        titleBlock: titleBlock,
        chevronWeight: .regular,
        sectionDotSize: .zero,
        payload: .summary(.init(
          paddingH: paddingH,
          paddingV: paddingV,
          cornerRadius: number(row.radius, 20),
          backgroundColor: color(row.colors.bg, nil),
          iconName: row.icon.isEmpty ? nil : row.icon,
          iconSize: number(row.iconSize, 20),
          iconColor: color(row.colors.iconColor, nil),
          iconBoxSize: iconBoxSize,
          iconBoxRadius: number(row.iconBoxRadius, 12),
          iconBoxColor: color(row.colors.iconBg, nil),
          subtitleBlock: subtitleBlock,
          subtitleMarginTop: subtitleMarginTop
        ))
      )
    }
  }
}
