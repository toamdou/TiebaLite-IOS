// 从 TiebaPostRowMetrics.swift 拆出（H10 千行文件拆分）：行布局常量 + 时间文案。
// 纯搬运：整类型逐字搬走（不改访问级、不改一行逻辑）。

// MARK: - 布局常量

import UIKit
import Nuke

enum TiebaPostRowLayout {
  /// 帖子页/楼中楼统一卡片几何（2026-12 视觉规范）：**不再读全局外观档** ——
  /// 即使设置里主动选了扁平，帖子详情/楼中楼仍是卡片行。页面边距 16、外卡 16 圆角、
  /// 主卡面细边框；相邻卡之间净距 12（上下各 6）。
  static let cardMarginH: CGFloat = TiebaDesignSystem.Space.m
  static let cardMarginV: CGFloat = TiebaDesignSystem.Space.ms / 2
  static let cardPadding: CGFloat = TiebaDesignSystem.Space.m
  static let cardRadius: CGFloat = TiebaDesignSystem.Radius.card
  static let avatarSide: CGFloat = 36
  static let avatarSideMain: CGFloat = 40
  /// 楼中楼页子回复的头像边长：比父楼摘要（36pt）小一档，形成天然主次差；
  /// 内容列随之上收到 56pt（16 + 30 + 10），单屏能多装 25% 子回复。
  static let subReplyAvatarSide: CGFloat = 30
  /// 子回复之间的净间距 8pt（ROUND2 U2）：上下各半（4 + 4），
  /// 楼层发丝线正好落在两行内容中间，父楼/子回复形成「松 → 紧」的层级节奏。
  /// 只在 `compactReply == true`（楼中楼页子回复）时生效；帖子页回复仍走 12 + 12。
  static let subReplySpacing: CGFloat = 8
  static let subReplyTopPadding: CGFloat = subReplySpacing / 2
  static let subReplyBottomPadding: CGFloat = subReplySpacing / 2
  static let avatarGap: CGFloat = TiebaDesignSystem.Space.ms
  /// 楼中楼页子回复相对父楼头像列的轻缩进（8pt），与 2pt 关系竖线一起交代层级。
  static let subReplyIndent: CGFloat = TiebaDesignSystem.Space.s
  static let subReplyAvatarGap: CGFloat = TiebaDesignSystem.Space.s
  static let relationRailWidth: CGFloat = TiebaDesignSystem.Space.xxs
  /// 帖子页内部固定扁平（见 TiebaPostRowPlan 的固定扁平排版）。
  /// 楼层行没有卡面，这三项就是它**唯一**的边距来源：骨架屏、已知主贴占位卡
  /// 都必须读这里，否则首包落地会横移/换形状。
  /// 卡片内容列左缘：外层 16 边距 + 卡内 16 内边距 = 32；回复头像列从这条线起排。
  static let replyInset: CGFloat = cardMarginH + cardPadding
  /// 楼层节奏（E 队 2026-12 收紧）：上 12 / 下 12，比旧版 14/20 每楼省 10pt；
  /// 楼层之间的归属改由 1px 发际线（contentX…宽度-16）交代，不再靠大片白空。
  static let replyTopPadding: CGFloat = TiebaDesignSystem.Space.ms
  static let replyBottomPadding: CGFloat = TiebaDesignSystem.Space.ms
  static let nameRowGap: CGFloat = TiebaDesignSystem.Space.xs
  static let authorBottom: CGFloat = TiebaDesignSystem.Space.ms
  static let levelGap: CGFloat = TiebaDesignSystem.Space.s
  static let actionGap: CGFloat = TiebaDesignSystem.Space.ms
  static let mediaGap: CGFloat = TiebaDesignSystem.Space.ms
  /// 媒体统一圆角（ROUND2 U2：与 `TiebaFeedRowLayout.mediaCornerRadius` 同口径）。
  /// 扁平档（帖子页楼层行恒扁平）= 通栏 media 档 10pt；卡片档与卡面同心
  ///（外圆角 − 卡内边距）。**不能写成 `static let`**：外观档运行期可切换，
  /// 旧值会在切档后残留，所以和 feed 行一样按 `TiebaListAppearance.isFlat` 现算。
  /// 媒体统一圆角（图片 / GIF 封面 / 视频封面）：固定 media 档 10pt，不做同心推导。
  static let mediaCornerRadius: CGFloat = TiebaDesignSystem.Radius.media
  static let imageRadius: CGFloat = TiebaDesignSystem.Radius.media
  static let stripHeight: CGFloat = 160
  static let stripSpacing: CGFloat = TiebaDesignSystem.Space.s
  static let longImageHeight: CGFloat = 300
  static let singleImageMaxHeight: CGFloat = 520
  static let maxImages = 9
  /// Issue #5 网格：最多排 6 格（2 张并排 / 四宫格 / 六宫格）。
  /// 超过 6 张只排 6 格，第 6 格右下角挂 +N 角标（几何见 TiebaPostRowPlan 的网格分支）。
  static let gridMaxCells = 6
  static let gridSpacing: CGFloat = TiebaDesignSystem.Space.s
  static let audioHeight: CGFloat = 52
  static let subPostTop: CGFloat = TiebaDesignSystem.Space.ms
  /// 楼中楼预览框：**条与条之间**留白 8pt（旧版 2×8=16 过松，E 队 2026-12 收紧）。
  /// 注意这是单份间距，plan 里不要再乘 2。
  static let subPostDividerGap: CGFloat = 8
  /// 楼中楼预览框：框内文字左右缩进（框本身与内容列同宽 x=contentX/width=contentW，
  /// 不再向外扩 10pt 贴边），以及框的圆角（media 档 10pt）。
  static let subPostBoxPadding: CGFloat = TiebaDesignSystem.Space.ms
  static let subPostBoxRadius: CGFloat = TiebaDesignSystem.Radius.inset
  /// 主贴回复工具栏（ThreadHeader.replyToolbar：paddingVertical 12×2 + 药丸 30）。
  static let toolbarHeight: CGFloat = 54
  /// 工具栏独立圆角：比外层卡小一档，避免“卡中卡”看起来像同层组件。
  static let toolbarRadius: CGFloat = TiebaDesignSystem.Radius.media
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
  // 不再读 bodyScale。默认 22pt（titleScale = 1）、行高 28pt；14…34pt 滑杆
  // 只改标题，正文/回复/楼中楼的 fontSize/lineHeight 仍只读 fontScale。
  static var nameFont: UIFont {
    TiebaSimpleText.bodyFont(size: TiebaDesignSystem.Typography.body, weight: .semibold)
  }
  static var nameFontMain: UIFont {
    TiebaSimpleText.bodyFont(size: TiebaDesignSystem.Typography.title, weight: .semibold)
  }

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

  /// 标题行盒基准：默认 22pt 字对应 28pt 行高。**只乘 titleScale** —— 行高不
  /// 跟着字长会让大字多行标题互相压；但乘错成 bodyScale 又会让正文滑杆越权。
  static let titleLineHeightBase: CGFloat = 28
  static func titleLineHeight(scale: CGFloat) -> CGFloat {
    // 与 bodyLineHeight 同口径：应用内标题倍率 × 系统 Dynamic Type（UIFontMetrics）。
    // 只乘 titleScale 的话 AX 大字号档下字体涨了行盒不涨，多行标题会互相压。
    let style = TiebaSimpleText.textStyle(for: CGFloat(TiebaTypography.titleReferenceSize))
    return ceil(
      UIFontMetrics(forTextStyle: style)
        .scaledValue(for: titleLineHeightBase * max(scale, 0.1)))
  }
  static var titleLineHeight: CGFloat { titleLineHeight(scale: TiebaTypography.titleScale()) }
  /// 正文摘要行盒（基准 22pt，与 TiebaPostRowPlan 的 22×textScale 同源）。
  /// 注意：这是**正文级**，标题字号滑杆不能影响它。
  static var abstractLineHeight: CGFloat { ceil(26 * TiebaTypography.bodyScale()) }
  /// 主贴标题最多 3 行（20–22pt semibold，超出截断；VoiceOver 由行视图给完整标题）。
  /// 与 `TiebaThreadReadingStyle.titleLineLimit` 同值；测量/绘制与占位必须同口径。
  static let titleLineLimit = TiebaThreadReadingStyle.titleLineLimit
  /// 主贴标题上方元信息（吧名 · 作者 · 时间）：13pt，元信息色；作者名 semibold 强调可点。
  static var heroMetaFont: UIFont {
    TiebaSimpleText.bodyFont(size: TiebaDesignSystem.Typography.footnote, weight: .regular)
  }
  static var heroMetaNameFont: UIFont {
    TiebaSimpleText.bodyFont(size: TiebaDesignSystem.Typography.footnote, weight: .semibold)
  }
  static func heroMetaLineHeight() -> CGFloat {
    max(ceil(heroMetaFont.lineHeight), ceil(heroMetaNameFont.lineHeight))
  }
  /// 主贴元信息富文本（测量与展示同源；颜色不影响排版，供两处共用同一字体/行高）。
  static func heroMetaAttributed(
    forumName: String,
    nameText: String,
    metaText: String,
    nameColor: UIColor,
    metaColor: UIColor,
    maxWidth: CGFloat? = nil
  ) -> NSAttributedString {
    let forum = forumName.trimmingCharacters(in: .whitespacesAndNewlines)
    let forumDisplay = forum.isEmpty ? "" : forum.tiebaForumDisplayName
    let author = nameText.trimmingCharacters(in: .whitespacesAndNewlines)
    let meta = metaText.trimmingCharacters(in: .whitespacesAndNewlines)
    var parts: [(text: String, emphasized: Bool)] = []
    if forumDisplay.isEmpty == false { parts.append((forumDisplay, false)) }
    if author.isEmpty == false { parts.append((author, true)) }
    if meta.isEmpty == false { parts.append((meta, false)) }
    let paragraph = NSMutableParagraphStyle()
    let lineHeight = heroMetaLineHeight()
    paragraph.minimumLineHeight = lineHeight
    paragraph.maximumLineHeight = lineHeight
    paragraph.lineBreakMode = .byWordWrapping
    let regular = heroMetaFont
    let emphasized = heroMetaNameFont

    func joined(_ range: Range<Int>) -> NSAttributedString {
      let result = NSMutableAttributedString()
      for index in range {
        let part = parts[index]
        if index > range.lowerBound {
          result.append(NSAttributedString(
            string: " · ",
            attributes: [
              .font: regular,
              .foregroundColor: metaColor,
              .paragraphStyle: paragraph,
            ]
          ))
        }
        result.append(NSAttributedString(
          string: part.text,
          attributes: [
            .font: part.emphasized ? emphasized : regular,
            .foregroundColor: part.emphasized ? nameColor : metaColor,
            .paragraphStyle: paragraph,
          ]
        ))
      }
      return result
    }

    // 单行放得下就保持一行；放不下时在元信息组之间选一个最均衡的换行点，
    // 避免系统按字符折行把「新疆」拆成孤零零的「疆」落在第二行。
    let single = joined(0..<parts.count)
    if let maxWidth, maxWidth > 0, parts.count >= 2,
       single.size().width > maxWidth - 0.5 {
      var best: (first: NSAttributedString, second: NSAttributedString, maxW: CGFloat)?
      for split in 1..<parts.count {
        let first = joined(0..<split)
        let second = joined(split..<parts.count)
        let w1 = first.size().width
        let w2 = second.size().width
        guard w1 <= maxWidth, w2 <= maxWidth else { continue }
        let worst = max(w1, w2)
        if best == nil || worst < best!.maxW {
          best = (first, second, worst)
        }
      }
      if let best {
        let result = NSMutableAttributedString(attributedString: best.first)
        result.append(NSAttributedString(
          string: "\n",
          attributes: [
            .font: regular,
            .foregroundColor: metaColor,
            .paragraphStyle: paragraph,
          ]
        ))
        result.append(best.second)
        return result
      }
    }
    return single
  }
  /// 主贴元信息（VoiceOver/无障碍摘要用）：空格分隔的完整元信息。
  static func heroMetaPlainText(forumName: String, nameText: String, metaText: String) -> String {
    let forum = forumName.trimmingCharacters(in: .whitespacesAndNewlines)
    let forumDisplay = forum.isEmpty ? "" : forum.tiebaForumDisplayName
    var parts: [String] = []
    if forumDisplay.isEmpty == false { parts.append(forumDisplay) }
    let author = nameText.trimmingCharacters(in: .whitespacesAndNewlines)
    if author.isEmpty == false { parts.append(author) }
    let meta = metaText.trimmingCharacters(in: .whitespacesAndNewlines)
    if meta.isEmpty == false { parts.append(meta) }
    return parts.joined(separator: " · ")
  }
  static var metaFont: UIFont {
    TiebaSimpleText.bodyFont(size: TiebaDesignSystem.Typography.meta, weight: .regular)
  }
  static var badgeFont: UIFont {
    TiebaSimpleText.bodyFont(size: TiebaDesignSystem.Typography.caption, weight: .bold)
  }
  /// 徽标圆角（micro 档 = 6pt；C 队 Radius.micro 落地后改为引用同一 token）。
  static let badgeRadius: CGFloat = TiebaDesignSystem.Radius.micro
  /// 徽标描边令牌（ROUND2 U2）：等级/楼主/高赞共用 1 物理像素、同色 32% 描边，
  /// 与 badgeRadius 一起构成唯一一套「圆角 + 描边」口径。只在填充色外面**加一条线**，
  /// 不再叠第二层外框（去掉「方框套方框」）。
  static let badgeBorderAlpha: CGFloat = 0.32
  static func badgeBorderWidth(_ displayScale: CGFloat) -> CGFloat { hairline(displayScale) }
  static func badgeBorderColor(_ tint: UIColor) -> UIColor {
    tint.withAlphaComponent(badgeBorderAlpha)
  }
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
  static func bodyFont(scale: CGFloat, isSubPost: Bool) -> UIFont {
    TiebaSimpleText.scaledFont(
      size: TiebaDesignSystem.Typography.body,
      weight: .regular,
      scale: max(scale, 0.1)
    )
  }
  /// 正文 / 楼中楼目标行盒高度：与 bodyFont 同一级缩放（应用内倍率 × UIFontMetrics）。
  static func bodyLineHeight(scale: CGFloat, isSubPost: Bool) -> CGFloat {
    let size: CGFloat = TiebaDesignSystem.Typography.body
    let base: CGFloat = isSubPost ? 23 : 26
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
      size: TiebaDesignSystem.Typography.body, weight: .semibold, scale: CGFloat(scale)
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
  /// 卡片圆角（与楼中楼预览框同档，低面积嵌套容器）。
  static let pollCardRadius: CGFloat = TiebaDesignSystem.Radius.media
  /// 选项行高（百分比条与文字同高）与行间距：随 Dynamic Type 长高，避免 AX 下文字被裁。
  static var pollOptionHeight: CGFloat {
    max(30, ceil(pollOptionFont.lineHeight) + 10)
  }
  static let pollOptionSpacing: CGFloat = 8
  /// 题目：16pt semibold，最多 2 行。
  static var pollTitleFont: UIFont {
    TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .semibold)
  }
  static let pollTitleLineHeight: CGFloat = 22
  static let pollTitleLineLimit = 2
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

  /// 点踩按钮宽度：图标 18 + 间距 4 + 计数文本宽（无计数时只留图标命中区）。
  static func disagreeWidth(iconSide: CGFloat = 18, gap: CGFloat = 4, textWidth: CGFloat = 0) -> CGFloat {
    max(iconSide + (textWidth > 0 ? gap + textWidth + 4 : 0), 44)
  }

  /// 投票卡底部元信息：「1234 人参与 · 截止 3月2日 12:00」(或「已结束」) + tips。
  static func pollMetaText(_ poll: TiebaThreadPoll) -> String {
    var parts: [String] = []
    parts.append("\(poll.displayTotal) 人参与")
    if poll.isClosed {
      parts.append("已结束")
    } else if poll.endTime > 0 {
      parts.append("截止 \(pollDeadlineText(endTime: poll.endTime))")
    }
    if poll.isMulti { parts.append("多选") }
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

