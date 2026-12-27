// 从 TiebaPostRowMetrics.swift 拆出（H10 千行文件拆分）：行布局常量 + 时间文案。
// 纯搬运：整类型逐字搬走（不改访问级、不改一行逻辑）。

// MARK: - 布局常量

import UIKit
import Nuke

enum TiebaPostRowLayout {
  // 通栏阅读面只在内容列内留一次边距，骨架与实排共享几何。
  static let cardMarginH: CGFloat = 0
  static let cardMarginV: CGFloat = 0
  static let cardPadding: CGFloat = TiebaDesignSystem.Space.m
  static let cardRadius = TiebaThreadReadingStyle.cardRadius
  static let avatarSide: CGFloat = 34
  static let avatarSideMain: CGFloat = 36
  static let subReplyAvatarSide = avatarSide
  static let subReplySpacing: CGFloat = 20
  static let subReplyTopPadding: CGFloat = subReplySpacing / 2
  static let subReplyBottomPadding: CGFloat = subReplySpacing / 2
  static let avatarGap: CGFloat = TiebaDesignSystem.Space.ms
  static let subReplyIndent: CGFloat = 0
  static let subReplyAvatarGap = avatarGap
  static let relationRailWidth: CGFloat = 0 // 兼容骨架视图
  static let previewLimit = 2
  /// 楼层节奏（E 队 2026-12 收紧）：上 12 / 下 12，比旧版 14/20 每楼省 10pt；
  /// 楼层之间的归属改由 1px 发际线（contentX…宽度-16）交代，不再靠大片白空。
  static let replyTopPadding: CGFloat = TiebaDesignSystem.Space.ms
  static let replyBottomPadding: CGFloat = TiebaDesignSystem.Space.ms
  static let nameRowGap: CGFloat = TiebaDesignSystem.Space.xs
  static let authorBottom: CGFloat = TiebaDesignSystem.Space.ms
  static let levelGap: CGFloat = TiebaDesignSystem.Space.s
  static let actionGap: CGFloat = TiebaDesignSystem.Space.ms
  static let mediaGap: CGFloat = 10
  /// 媒体统一圆角（ROUND2 U2：与 `TiebaFeedRowLayout.mediaCornerRadius` 同口径）。
  /// 扁平档（帖子页楼层行恒扁平）= 通栏 media 档 10pt；卡片档与卡面同心
  ///（外圆角 − 卡内边距）。**不能写成 `static let`**：外观档运行期可切换，
  /// 旧值会在切档后残留，所以和 feed 行一样按 `TiebaListAppearance.isFlat` 现算。
  /// 媒体统一圆角（图片 / GIF 封面 / 视频封面）：固定 media 档 10pt，不做同心推导。
  static let mediaCornerRadius: CGFloat = TiebaDesignSystem.Radius.media
  static let imageRadius: CGFloat = TiebaDesignSystem.Radius.media
  static let stripHeight: CGFloat = 160
  static let stripSpacing: CGFloat = 6
  static let longImageHeight: CGFloat = 300
  static let singleImageMaxHeight: CGFloat = 520
  static let maxImages = 9
  /// Issue #5 网格：最多排 6 格（2 张并排 / 四宫格 / 六宫格）。
  /// 超过 6 张只排 6 格，第 6 格右下角挂 +N 角标（几何见 TiebaPostRowPlan 的网格分支）。
  static let gridMaxCells = 6
  static let gridSpacing: CGFloat = 4
  static let audioHeight: CGFloat = 52
  /// 楼中楼预览框：**条与条之间**留白 8pt（旧版 2×8=16 过松，E 队 2026-12 收紧）。
  /// 注意这是单份间距，plan 里不要再乘 2。
  static let subPostDividerGap: CGFloat = 8
  /// 楼中楼预览框：框内文字左右缩进（框本身与内容列同宽 x=contentX/width=contentW，
  /// 不再向外扩 10pt 贴边），以及框的圆角（media 档 10pt）。
  static let subPostBoxPadding: CGFloat = TiebaDesignSystem.Space.ms
  /// 主贴回复工具栏（ThreadHeader.replyToolbar：paddingVertical 12×2 + 药丸 30）。
  static let toolbarHeight: CGFloat = 54
  /// 1px 设备的真实发际线（8pt 屏 = 1/3，2x/3x 都由 trait 给，不读 UIScreen.main）。
  static func hairline(_ displayScale: CGFloat) -> CGFloat {
    1 / max(displayScale, 1)
  }

  // ── 帖子卡字体（正文级 + 标题独立档）──
  // 用户口径 2026-10-06：「点进去帖子之后」的正文/回复/楼中楼都吃正文字号；
  // 而卡内作者名/时间/徽标/操作栏同属这张卡，跟着正文级一起缩放才不会出现
  // "字大了但名字还是小字"的断层。入口统一走 TiebaSimpleText.bodyFont。
  //
  // 2026 标题字号需求：主贴标题是**独立档**，只从 Snapshot.titleScale 缩放，
  // 不再读 bodyScale。默认 22pt（titleScale = 1）、行高 31pt；14…34pt 滑杆
  // 只改标题，正文/回复/楼中楼的 fontSize/lineHeight 仍只读 fontScale。
  static var nameFont: UIFont { TiebaSimpleText.bodyFont(size: 16, weight: .semibold) }
  static var nameFontMain: UIFont { nameFont }

  /// 主贴标题字体。与已知主贴占位卡 knownTitle 共用同一函数，首包落地换卡时
  /// 标题字号/行盒原地接管；首参 scale 来自 TiebaPostPreferences.titleScaleClamped。
  static func titleFont(scale: CGFloat) -> UIFont {
    TiebaSimpleText.scaledFont(
      size: CGFloat(TiebaTypography.titleReferenceSize),
      weight: .semibold,
      scale: max(scale, 0.1)
    )
  }
  /// 读全局快照的便捷入口（占位卡等没有 TiebaPostPreferences 的调用点）。
  static var titleFont: UIFont { titleFont(scale: TiebaTypography.titleScale()) }

  /// 标题行盒基准：默认 22pt 字对应 31pt 行高。**只乘 titleScale** —— 行高不
  /// 跟着字长会让大字多行标题互相压；但乘错成 bodyScale 又会让正文滑杆越权。
  static let titleLineHeightBase: CGFloat = 31
  static func titleLineHeight(scale: CGFloat) -> CGFloat {
    // 与 bodyLineHeight 同口径：应用内标题倍率 × 系统 Dynamic Type（UIFontMetrics）。
    // 只乘 titleScale 的话 AX 大字号档下字体涨了行盒不涨，多行标题会互相压。
    let style = TiebaSimpleText.textStyle(for: CGFloat(TiebaTypography.titleReferenceSize))
    return ceil(
      UIFontMetrics(forTextStyle: style)
        .scaledValue(for: titleLineHeightBase * max(scale, 0.1)))
  }
  static var titleLineHeight: CGFloat { titleLineHeight(scale: TiebaTypography.titleScale()) }
  static let titleLineLimit = TiebaThreadReadingStyle.titleLineLimit
  static var metaFont: UIFont {
    TiebaSimpleText.bodyFont(size: TiebaDesignSystem.Typography.meta, weight: .regular)
  }
  static var badgeFont: UIFont {
    TiebaSimpleText.bodyFont(size: TiebaDesignSystem.Typography.caption, weight: .bold)
  }
  /// 徽标圆角（micro 档 = 6pt；C 队 Radius.micro 落地后改为引用同一 token）。
  static let badgeRadius: CGFloat = TiebaDesignSystem.Radius.micro
  static var lzFont: UIFont {
    TiebaSimpleText.bodyFont(size: TiebaDesignSystem.Typography.caption, weight: .semibold)
  }
  /// 楼层号（「#3」）在 E4 里从灰底小方框改成纯文本：等宽数字 + 12pt + tertiaryLabel，
  /// 宽高都按文本自身算，不再预留胶囊内边距。
  static var floorFont: UIFont {
    let base = TiebaSimpleText.bodyFont(
      size: TiebaDesignSystem.Typography.meta, weight: .regular
    )
    // 等宽数字走 featureSettings：kNumberSpacingType + kMonospacedNumbersSelector
    //（与 TiebaFont 里同一套键名，旧键名语义相反且已废弃）。
    let descriptor = base.fontDescriptor.addingAttributes([
      UIFontDescriptor.AttributeName.featureSettings: [
        [UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
         UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector]
      ]
    ])
    return UIFont(descriptor: descriptor, size: base.pointSize)
  }
  static var actionFont: UIFont {
    TiebaSimpleText.bodyFont(size: TiebaDesignSystem.Typography.action, weight: .medium)
  }
  static var moreFont: UIFont {
    TiebaSimpleText.bodyFont(size: TiebaDesignSystem.Typography.footnote, weight: .semibold)
  }
  static var pillFont: UIFont {
    TiebaSimpleText.bodyFont(size: TiebaDesignSystem.Typography.footnote, weight: .semibold)
  }
  /// 排序药丸尾部那个向下箭头（点开 = 热门/正序/倒序三档菜单）。
  static var pillChevronConfig: UIImage.SymbolConfiguration {
    UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
  }
  /// 箭头占的宽度（10pt 字形 + 与标题的 4pt 间距）：药丸宽度要算上它。
  static let pillChevronWidth: CGFloat = 14
  /// 正文 / 楼中楼实际字体：应用内字号倍率 × 系统 Dynamic Type（UIFontMetrics）。
  /// 渲染（TiebaPostRowText）与测量（TiebaPostRowPlan）必须共用这两个函数，
  /// 否则 AX 档位下字变大而行盒没变，多行正文互相压 / 末行被裁。
  private static func bodySize(isSubPost: Bool) -> CGFloat {
    isSubPost ? 16 : CGFloat(TiebaTypography.referenceSize)
  }

  static func bodyFont(scale: CGFloat, isSubPost: Bool) -> UIFont {
    TiebaSimpleText.scaledFont(
      size: bodySize(isSubPost: isSubPost), weight: .regular, scale: max(scale, 0.1)
    )
  }

  static func bodyLineHeight(scale: CGFloat, isSubPost: Bool) -> CGFloat {
    let size = bodySize(isSubPost: isSubPost)
    let base: CGFloat = isSubPost ? 23 : 27
    let style = TiebaSimpleText.textStyle(for: size)
    return ceil(
      UIFontMetrics(forTextStyle: style)
        .scaledValue(for: base * max(scale, 0.1))
    )
  }
  /// 楼中楼名字的字体。**必须与楼中楼正文同一个 pointSize**（16pt × 应用倍率 ×
  /// Dynamic Type）：名字现在并进同一条富文本，字号不一致时行盒里首行基线又会对不上。
  static func subPostNameFont(_ scale: Double) -> UIFont {
    TiebaSimpleText.scaledFont(
      size: bodySize(isSubPost: true), weight: .semibold, scale: CGFloat(scale)
    )
  }
  static var replyCountFont: UIFont {
    TiebaSimpleText.bodyFont(size: TiebaDesignSystem.Typography.title, weight: .semibold)
  }

  /// 楼中楼预览的行盒高度（14pt 字 / 21pt 行高，与 plan 的测量目标同值，随 Dynamic Type 缩放）。
  static func subPostLineHeight(_ scale: Double) -> CGFloat {
    bodyLineHeight(scale: CGFloat(scale), isSubPost: true)
  }

  /// 名字标签必须与正文文本框共用同一行盒，否则正文首行会掉到名字右下角。
  /// 统一 21×scale×DynamicType：旧版 20×scale 与正文 23×scale 撕裂，首行会上下错位。
  static func subPostNameParagraph(_ scale: Double) -> NSParagraphStyle {
    let paragraph = NSMutableParagraphStyle()
    let lineHeight = subPostLineHeight(scale)
    paragraph.minimumLineHeight = lineHeight
    paragraph.maximumLineHeight = lineHeight
    paragraph.lineBreakMode = .byTruncatingTail
    return paragraph
  }

  /// hideMedia / blockVideo 的占位条（无视频/未屏蔽 → nil）。
  static func mediaPlaceholder(
    hasVideo: Bool,
    preferences: TiebaPostPreferences
  ) -> TiebaPostMediaPlaceholder? {
    guard hasVideo else { return nil }
    if preferences.hideMedia { return TiebaPostMediaPlaceholder(icon: "video", text: "[视频]") }
    if preferences.blockVideo { return TiebaPostMediaPlaceholder(icon: "video.slash", text: "[视频已屏蔽]") }
    return nil
  }

  static func metaText(post: TiebaThreadPost, isMain: Bool, preferences: TiebaPostPreferences) -> String {
    let time = TiebaTimeText.label(ms: post.createTimeMs, style: preferences.timestampStyle)
    var parts: [String] = []
    if !time.isEmpty { parts.append(time) }
    if !isMain, post.floor > 0 { parts.append("\(post.floor)楼") }
    if preferences.showIpLocation, !post.ipLocation.isEmpty {
      parts.append("IP属地：\(post.ipLocation)")
    }
    return parts.joined(separator: " · ")
  }

  // MARK: - 帖内投票卡 / 点踩（F-B、F-C）

  /// 投票卡与主贴正文的间距（正文块已经 flushGap 过，这里再加一拍呼吸）。
  static let pollCardGap: CGFloat = 12
  /// 卡片内边距。
  static let pollCardPadding: CGFloat = TiebaDesignSystem.Space.ms
  /// 选项行高（百分比条与文字同高）与行间距：随 Dynamic Type 长高，避免 AX 下文字被裁。
  static var pollOptionHeight: CGFloat {
    max(44, ceil(pollOptionFont.lineHeight) + 10)
  }
  static let pollOptionSpacing: CGFloat = 8
  /// 题目随字号换行。
  static var pollTitleFont: UIFont {
    TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .semibold)
  }
  static let pollTitleLineHeight: CGFloat = 22
  static let pollTitleLineLimit = 0
  /// 选项文字：14pt regular；右侧票数/百分比 12pt medium（小字号信息色）。
  static var pollOptionFont: UIFont {
    TiebaSimpleText.font(size: TiebaDesignSystem.Typography.action, weight: .regular)
  }
  static var pollOptionDetailFont: UIFont {
    TiebaSimpleText.font(size: TiebaDesignSystem.Typography.meta, weight: .medium)
  }
  /// 底部元信息（共 N 人参与 · 截止时间 / tips）：12pt，metadata 色。
  static var pollMetaFont: UIFont {
    TiebaSimpleText.font(size: TiebaDesignSystem.Typography.meta, weight: .regular)
  }
  static let pollMetaLineHeight: CGFloat = 16
  /// 选项文字左侧留白 / 右侧票数留白（进度条铺满行宽，文字叠在上面）。
  static let pollOptionTextInset: CGFloat = TiebaDesignSystem.Space.ms
  static let pollOptionDetailGap: CGFloat = TiebaDesignSystem.Space.s

  /// 投票卡底部元信息：「1234 人参与 · 截止 3月2日 12:00」(或「已结束」) + tips。
  static func pollMetaText(_ poll: TiebaThreadPoll) -> String {
    var parts: [String] = []
    if poll.totalNum > 0 { parts.append("\(poll.totalNum) 人参与") }
    else if poll.totalPoll > 0 { parts.append("共 \(poll.totalPoll) 票") }
    if poll.isClosed {
      parts.append("已结束")
    } else if poll.endTime > 0 {
      parts.append("截止 \(pollDeadlineText(endTime: poll.endTime))")
    }
    parts.append(poll.isMulti ? "多选" : "单选")
    if poll.tips.isEmpty == false { parts.append(poll.tips) }
    return parts.joined(separator: " · ")
  }

  /// 截止时间：同年只显示「M月d日 HH:mm」，跨年补年份（Unix 秒；POSIX localtime_r 零 Calendar/DateFormatter 开销）。
  static func pollDeadlineText(endTime: Int32) -> String {
    var target = time_t(endTime)
    var now = time_t(Date().timeIntervalSince1970)
    var tTm = tm()
    var nTm = tm()
    localtime_r(&target, &tTm)
    localtime_r(&now, &nTm)
    let month = Int(tTm.tm_mon) + 1
    let day = Int(tTm.tm_mday)
    let hour = Int(tTm.tm_hour)
    let minute = Int(tTm.tm_min)
    let hStr = hour < 10 ? "0\(hour)" : "\(hour)"
    let mStr = minute < 10 ? "0\(minute)" : "\(minute)"
    if tTm.tm_year == nTm.tm_year {
      return "\(month)月\(day)日 \(hStr):\(mStr)"
    }
    return "\(Int(tTm.tm_year) + 1900)年\(month)月\(day)日 \(hStr):\(mStr)"
  }

  /// 选项右侧明细：「45% · 123票」（总票数为 0 时只显示「0票」）。
  static func pollOptionDetailText(_ poll: TiebaThreadPoll, option: TiebaThreadPollOption) -> String {
    guard poll.displayTotal > 0 else { return "\(option.num)票" }
    let percent = Int((poll.ratio(of: option) * 100).rounded())
    return "\(percent)% · \(option.num)票"
  }

  /// 已选选项的无障碍/选中文案（读屏用）。
  static func pollOptionAccessibilityText(
    _ poll: TiebaThreadPoll,
    option: TiebaThreadPollOption
  ) -> String {
    var parts: [String] = [option.text]
    parts.append(pollOptionDetailText(poll, option: option))
    if poll.hasVoted(option.index) { parts.append("已选") }
    return parts.joined(separator: "，")
  }

  /// Kotlin getIconColorByLevel + greifyColor(0.2)（等级色字 + 25% 透明底）。
  static func levelColor(_ level: Int) -> UIColor? {
    guard level > 0 else { return nil }
    let base: (CGFloat, CGFloat, CGFloat)
    switch level {
    case ...3: base = (0x2F, 0xBE, 0xAB)
    case ...9: base = (0x3A, 0xA7, 0xE9)
    case ...15: base = (0xFF, 0xA1, 0x26)
    case ...18: base = (0xFF, 0x9C, 0x19)
    default: base = (0xB7, 0xBC, 0xB6)
    }
    var (h, s, v) = rgbToHSV(base)
    s = max(0, s - 0.2)
    v = max(0, v - 0.2 / 3)
    return hsvToColor(h, s, v)
  }

  private static func rgbToHSV(_ rgb: (CGFloat, CGFloat, CGFloat)) -> (CGFloat, CGFloat, CGFloat) {
    let (r, g, b) = (rgb.0 / 255, rgb.1 / 255, rgb.2 / 255)
    let maxValue = max(r, g, b), minValue = min(r, g, b), delta = maxValue - minValue
    var h: CGFloat = 0
    if delta != 0 {
      if maxValue == r { h = ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
      else if maxValue == g { h = (b - r) / delta + 2 }
      else { h = (r - g) / delta + 4 }
      h *= 60
      if h < 0 { h += 360 }
    }
    return (h, maxValue == 0 ? 0 : delta / maxValue, maxValue)
  }

  private static func hsvToColor(_ h: CGFloat, _ s: CGFloat, _ v: CGFloat) -> UIColor {
    let c = v * s
    let x = c * (1 - abs((h / 60).truncatingRemainder(dividingBy: 2) - 1))
    let m = v - c
    let rgb: (CGFloat, CGFloat, CGFloat)
    switch h {
    case ..<60: rgb = (c, x, 0)
    case ..<120: rgb = (x, c, 0)
    case ..<180: rgb = (0, c, x)
    case ..<240: rgb = (0, x, c)
    case ..<300: rgb = (x, 0, c)
    default: rgb = (c, 0, x)
    }
    return UIColor(red: rgb.0 + m, green: rgb.1 + m, blue: rgb.2 + m, alpha: 1)
  }
}

