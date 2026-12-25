// TiebaLite — 强类型通用行与混合行族领域模型（彻底取代 .simple 行与混合列表的 [String: Any] 字典装箱）
//
// 100% 原生 Swift 6 值类型：Hashable / Sendable（零 @unchecked Sendable、零字符串键查找）。
// 覆盖全部通用行变体：user / message / section / summary，以及混合行族 TiebaTypedKindRow（.feed + .simple）。

import Foundation
import UIKit

public nonisolated struct TiebaTypedSimpleRowColors: Hashable, Sendable {
  public var bg: String?
  public var borderColor: String?
  public var chevronColor: String?
  public var badgeColor: String?
  public var badgeBg: String?
  public var unreadDotColor: String?
  public var iconColor: String?
  public var dotColor: String?
  public var chipBg: String?
  public var chipTextColor: String?
  public var iconBg: String?

  public init(
    bg: String? = nil,
    borderColor: String? = nil,
    chevronColor: String? = nil,
    badgeColor: String? = nil,
    badgeBg: String? = nil,
    unreadDotColor: String? = nil,
    iconColor: String? = nil,
    dotColor: String? = nil,
    chipBg: String? = nil,
    chipTextColor: String? = nil,
    iconBg: String? = nil
  ) {
    self.bg = bg
    self.borderColor = borderColor
    self.chevronColor = chevronColor
    self.badgeColor = badgeColor
    self.badgeBg = badgeBg
    self.unreadDotColor = unreadDotColor
    self.iconColor = iconColor
    self.dotColor = dotColor
    self.chipBg = chipBg
    self.chipTextColor = chipTextColor
    self.iconBg = iconBg
  }

  /// 当前主题色板快照（与旧 TiebaRowTheme.colors() 同源，纯强类型结构体，零字典分配）。
  @MainActor
  public static func currentTheme() -> TiebaTypedSimpleRowColors {
    let map = TiebaRowTheme.colors()
    return TiebaTypedSimpleRowColors(
      bg: map["card"],
      borderColor: map["borderColor"],
      chevronColor: map["chevronColor"],
      badgeColor: map["primary"],
      badgeBg: map["primarySoft"],
      unreadDotColor: map["primary"],
      iconColor: map["primary"],
      dotColor: map["primary"],
      chipBg: map["surfaceSecondary"],
      chipTextColor: map["textTertiary"],
      iconBg: map["groupFill"]
    )
  }
}

public nonisolated struct TiebaTypedSimpleRow: Hashable, Sendable {
  public var variant: TiebaSimpleRowVariant
  public var a11y: String

  // ── 文本内容 ──
  public var title: String
  public var subtitle: String
  public var badge: String
  public var name: String
  public var content: String
  public var threadTitle: String
  public var time: String
  public var count: String

  // ── 媒体 / 图标 ──
  public var avatar: String
  public var avatarInitial: String
  public var icon: String
  public var isUnread: Bool
  public var showsChevron: Bool

  // ── 可选几何与字号覆盖（nil 表示走变体默认，与旧 TiebaSimpleRows 逐像素一致）──
  public var marginH: Double?
  public var marginV: Double?
  public var marginTop: Double?
  public var marginBottom: Double?
  public var paddingH: Double?
  public var paddingV: Double?
  public var gap: Double?
  public var radius: Double?
  public var borderWidth: Double?
  public var avatarSize: Double?
  public var chevronSize: Double?
  public var chevronWeight: Double?
  public var subtitleMarginTop: Double?
  public var badgePaddingH: Double?
  public var badgePaddingV: Double?
  public var badgeRadius: Double?
  public var badgeSpacing: Double?
  public var iconSize: Double?
  public var iconBox: Double?
  public var iconBoxRadius: Double?
  public var bodyGap: Double?
  public var headerGap: Double?
  public var contentLines: Int?
  public var dotWidth: Double?
  public var dotHeight: Double?
  public var dotSpacing: Double?
  public var chipPaddingH: Double?
  public var chipPaddingV: Double?
  public var chipRadius: Double?

  // ── 字号 / 字重 / 行高覆盖 ──
  public var titleSize: Double?
  public var titleWeight: Double?
  public var titleLineHeight: Double?
  public var subtitleSize: Double?
  public var subtitleWeight: Double?
  public var subtitleLineHeight: Double?
  public var badgeSize: Double?
  public var badgeWeight: Double?
  public var badgeLineHeight: Double?
  public var nameSize: Double?
  public var nameWeight: Double?
  public var nameLineHeight: Double?
  public var contentSize: Double?
  public var contentWeight: Double?
  public var contentLineHeight: Double?
  public var threadTitleSize: Double?
  public var threadTitleWeight: Double?
  public var threadTitleLineHeight: Double?
  public var timeSize: Double?
  public var timeWeight: Double?
  public var timeLineHeight: Double?
  public var countSize: Double?
  public var countWeight: Double?
  public var countLineHeight: Double?

  public var colors: TiebaTypedSimpleRowColors

  public init(
    variant: TiebaSimpleRowVariant = .user,
    a11y: String = "",
    title: String = "",
    subtitle: String = "",
    badge: String = "",
    name: String = "",
    content: String = "",
    threadTitle: String = "",
    time: String = "",
    count: String = "",
    avatar: String = "",
    avatarInitial: String = "",
    icon: String = "",
    isUnread: Bool = false,
    showsChevron: Bool = false,
    marginH: Double? = nil,
    marginV: Double? = nil,
    marginTop: Double? = nil,
    marginBottom: Double? = nil,
    paddingH: Double? = nil,
    paddingV: Double? = nil,
    gap: Double? = nil,
    radius: Double? = nil,
    borderWidth: Double? = nil,
    avatarSize: Double? = nil,
    chevronSize: Double? = nil,
    chevronWeight: Double? = nil,
    subtitleMarginTop: Double? = nil,
    badgePaddingH: Double? = nil,
    badgePaddingV: Double? = nil,
    badgeRadius: Double? = nil,
    badgeSpacing: Double? = nil,
    iconSize: Double? = nil,
    iconBox: Double? = nil,
    iconBoxRadius: Double? = nil,
    bodyGap: Double? = nil,
    headerGap: Double? = nil,
    contentLines: Int? = nil,
    dotWidth: Double? = nil,
    dotHeight: Double? = nil,
    dotSpacing: Double? = nil,
    chipPaddingH: Double? = nil,
    chipPaddingV: Double? = nil,
    chipRadius: Double? = nil,
    titleSize: Double? = nil,
    titleWeight: Double? = nil,
    titleLineHeight: Double? = nil,
    subtitleSize: Double? = nil,
    subtitleWeight: Double? = nil,
    subtitleLineHeight: Double? = nil,
    badgeSize: Double? = nil,
    badgeWeight: Double? = nil,
    badgeLineHeight: Double? = nil,
    nameSize: Double? = nil,
    nameWeight: Double? = nil,
    nameLineHeight: Double? = nil,
    contentSize: Double? = nil,
    contentWeight: Double? = nil,
    contentLineHeight: Double? = nil,
    threadTitleSize: Double? = nil,
    threadTitleWeight: Double? = nil,
    threadTitleLineHeight: Double? = nil,
    timeSize: Double? = nil,
    timeWeight: Double? = nil,
    timeLineHeight: Double? = nil,
    countSize: Double? = nil,
    countWeight: Double? = nil,
    countLineHeight: Double? = nil,
    colors: TiebaTypedSimpleRowColors = TiebaTypedSimpleRowColors()
  ) {
    self.variant = variant
    self.a11y = a11y
    self.title = title
    self.subtitle = subtitle
    self.badge = badge
    self.name = name
    self.content = content
    self.threadTitle = threadTitle
    self.time = time
    self.count = count
    self.avatar = avatar
    self.avatarInitial = avatarInitial
    self.icon = icon
    self.isUnread = isUnread
    self.showsChevron = showsChevron
    self.marginH = marginH
    self.marginV = marginV
    self.marginTop = marginTop
    self.marginBottom = marginBottom
    self.paddingH = paddingH
    self.paddingV = paddingV
    self.gap = gap
    self.radius = radius
    self.borderWidth = borderWidth
    self.avatarSize = avatarSize
    self.chevronSize = chevronSize
    self.chevronWeight = chevronWeight
    self.subtitleMarginTop = subtitleMarginTop
    self.badgePaddingH = badgePaddingH
    self.badgePaddingV = badgePaddingV
    self.badgeRadius = badgeRadius
    self.badgeSpacing = badgeSpacing
    self.iconSize = iconSize
    self.iconBox = iconBox
    self.iconBoxRadius = iconBoxRadius
    self.bodyGap = bodyGap
    self.headerGap = headerGap
    self.contentLines = contentLines
    self.dotWidth = dotWidth
    self.dotHeight = dotHeight
    self.dotSpacing = dotSpacing
    self.chipPaddingH = chipPaddingH
    self.chipPaddingV = chipPaddingV
    self.chipRadius = chipRadius
    self.titleSize = titleSize
    self.titleWeight = titleWeight
    self.titleLineHeight = titleLineHeight
    self.subtitleSize = subtitleSize
    self.subtitleWeight = subtitleWeight
    self.subtitleLineHeight = subtitleLineHeight
    self.badgeSize = badgeSize
    self.badgeWeight = badgeWeight
    self.badgeLineHeight = badgeLineHeight
    self.nameSize = nameSize
    self.nameWeight = nameWeight
    self.nameLineHeight = nameLineHeight
    self.contentSize = contentSize
    self.contentWeight = contentWeight
    self.contentLineHeight = contentLineHeight
    self.threadTitleSize = threadTitleSize
    self.threadTitleWeight = threadTitleWeight
    self.threadTitleLineHeight = threadTitleLineHeight
    self.timeSize = timeSize
    self.timeWeight = timeWeight
    self.timeLineHeight = timeLineHeight
    self.countSize = countSize
    self.countWeight = countWeight
    self.countLineHeight = countLineHeight
    self.colors = colors
  }

  /// 强类型 64 位内容指纹（行族统一 Mixer：字符串走 persistentHashValue + splitmix64
  /// 雪崩收尾，覆盖全部参与渲染/点击语义的字段；改字段集必须升版本号）。
  public var stableFingerprint: UInt64 {
    var m = TiebaRowDiff.Mixer()
    @inline(__always) func optStr(_ s: String?) {
      if let s { m.mix(UInt64(0xfe)); m.mix(s) } else { m.mix(UInt64(0xfd)) }
    }
    @inline(__always) func optBool(_ b: Bool?) {
      if let b { m.mix(UInt64(0xfc)); m.mix(b ? UInt64(1) : UInt64(0)) }
      else { m.mix(UInt64(0xfb)) }
    }
    m.mix(UInt64(0x53494d504c45)) // "SIMPLE" domain tag
    m.mix(UInt64(3)) // 字段集版本
    m.mix(TiebaTypography.textGeneration)
    m.mix(TiebaTypography.generation)
    m.mix(TiebaListAppearance.generation)
    m.mix(variant.rawValue)
    m.mix(a11y)
    m.mix(title)
    m.mix(subtitle)
    m.mix(badge)
    m.mix(name)
    m.mix(content)
    m.mix(threadTitle)
    m.mix(time)
    m.mix(count)
    m.mix(avatar)
    m.mix(avatarInitial)
    m.mix(icon)
    m.mix(isUnread ? UInt64(1) : UInt64(0))
    m.mix(showsChevron ? UInt64(1) : UInt64(0))
    @inline(__always) func optD(_ d: Double?) {
      if let d { m.mix(UInt64(0xfc)); m.mix(d) } else { m.mix(UInt64(0xfb)) }
    }
    optD(marginH); optD(marginV); optD(marginTop); optD(marginBottom)
    optD(paddingH); optD(paddingV); optD(gap); optD(radius); optD(borderWidth)
    optD(avatarSize); optD(chevronSize); optD(chevronWeight); optD(subtitleMarginTop)
    optD(badgePaddingH); optD(badgePaddingV); optD(badgeRadius); optD(badgeSpacing)
    optD(iconSize); optD(iconBox); optD(iconBoxRadius); optD(bodyGap); optD(headerGap)
    optD(dotWidth); optD(dotHeight); optD(dotSpacing)
    optD(chipPaddingH); optD(chipPaddingV); optD(chipRadius)
    optD(titleSize); optD(titleWeight); optD(titleLineHeight)
    optD(subtitleSize); optD(subtitleWeight); optD(subtitleLineHeight)
    optD(badgeSize); optD(badgeWeight); optD(badgeLineHeight)
    optD(nameSize); optD(nameWeight); optD(nameLineHeight)
    optD(contentSize); optD(contentWeight); optD(contentLineHeight)
    optD(threadTitleSize); optD(threadTitleWeight); optD(threadTitleLineHeight)
    optD(timeSize); optD(timeWeight); optD(timeLineHeight)
    optD(countSize); optD(countWeight); optD(countLineHeight)
    if let contentLines { m.mix(UInt64(0xfc)); m.mix(Int64(contentLines)) }
    else { m.mix(UInt64(0xfb)) }
    optStr(colors.bg)
    optStr(colors.borderColor)
    optStr(colors.chevronColor)
    optStr(colors.badgeColor)
    optStr(colors.badgeBg)
    optStr(colors.unreadDotColor)
    optStr(colors.iconColor)
    optStr(colors.dotColor)
    optStr(colors.chipBg)
    optStr(colors.chipTextColor)
    optStr(colors.iconBg)
    return m.value
  }
}

/// 统一强类型列表行联合：支持纯 `.feed`、纯 `.simple` 或混合页面，全链路零 `[String: Any]`。
public nonisolated enum TiebaTypedKindRow: Hashable, Sendable {
  case feed(TiebaTypedFeedRowInput)
  case simple(TiebaTypedSimpleRow)

  public var kind: TiebaKindRowKind {
    switch self {
    case .feed: return .feed
    case .simple: return .simple
    }
  }

  public var stableFingerprint: UInt64 {
    switch self {
    case .feed(let input): return input.stableFingerprint
    case .simple(let row): return row.stableFingerprint
    }
  }

  public static func identities(for rows: [TiebaTypedKindRow]) -> [TiebaRowDiff.Entry.Identity] {
    var seen: [UInt64: Int] = [:]
    seen.reserveCapacity(rows.count)
    var result: [TiebaRowDiff.Entry.Identity] = []
    result.reserveCapacity(rows.count)
    for row in rows {
      let fp = row.stableFingerprint
      let ordinal = seen[fp] ?? 0
      seen[fp] = ordinal + 1
      result.append(TiebaRowDiff.Entry.Identity(fingerprint: fp, ordinal: ordinal))
    }
    return result
  }
}
