// TiebaFeedRowLayout 文本属性串（S3 千行拆分：从 TiebaFeedRowLayout.swift 逐字搬出，纯搬运）。
// 职责：makeAttributed（字距/行距属性串）、highlighted（搜索关键词高亮）、microBadge（精/置顶位图内绘徽章）。
// 注意：高亮色与徽章位图缓存的静态存储因 extension 不能声明存储属性而留在主文件（internal）。

import UIKit

extension TiebaFeedRowLayout {
  /// 段落属性串（正文/摘要/引用/名字/时间…全行走这一个入口）。
  ///
  /// ⚠️ **段落的 lineBreakMode 必须是 .byWordWrapping，不能写 .byTruncatingTail**
  ///（2026-10-06 用户报「正文过长只以 ... 隐藏、没有加载更多按钮、标题与图片之间大片空白」）：
  /// 段落的截断档会盖住容器的 maximumNumberOfLines（TextKit 实测）——整段排版**直接塌成
  /// 一行**，usedRect 也只报一行。于是：
  ///   · 截断判据（TiebaRowText.measure 的 truncated）永远为假 ⇒ 折叠/展开永不触发、
  ///     「加载更多」永远不出现（用户报的第一句）；
  ///   · 行高按 1 行算、绘制也只画 1 行 +「…」，而模型可能已按多行预留了高度 ⇒ 预留而没画的
  ///     那几行就是用户看到的空白（用户报的第二句）。
  /// 截断职责只在两处，别再往段落里塞：测量期 = 容器的 lineBreakMode / maximumNumberOfLines
  ///（TiebaRowText.measure），绘制期 = .truncatesLastVisibleLine（TiebaFeedGraphics.draw）。
  static func makeAttributed(
    text: String,
    font: UIFont,
    color: UIColor,
    lineHeight: CGFloat
  ) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = lineHeight
    paragraph.maximumLineHeight = lineHeight
    paragraph.lineBreakMode = .byWordWrapping
    return NSAttributedString(
      string: text,
      attributes: [
        .font: font,
        .foregroundColor: color,
        .paragraphStyle: paragraph,
      ]
    )
  }

  // MARK: - 搜索关键词高亮

  /// 搜索关键词高亮：不区分大小写地给命中段覆盖**前景色**（不改字体/字号/行高/
  /// 断行 ⇒ 文本宽度与不套高亮时完全一致，测量期与绘制期共用同一份 attributed）。
  /// query 为空或无命中时原样返回——未带 `highlightQuery` 的行完全走原路径。
  static func highlighted(_ attributed: NSAttributedString?, query: String) -> NSAttributedString? {
    guard let attributed, attributed.length > 0, !query.isEmpty else { return attributed }
    let nsText = attributed.string as NSString
    var searchRange = NSRange(location: 0, length: nsText.length)
    var found: [NSRange] = []
    while searchRange.length > 0 {
      let match = nsText.range(of: query, options: [.caseInsensitive], range: searchRange)
      guard match.location != NSNotFound else { break }
      found.append(match)
      let next = match.location + max(match.length, 1)
      guard next < nsText.length else { break }
      searchRange = NSRange(location: next, length: nsText.length - next)
    }
    guard !found.isEmpty else { return attributed }
    let highlighted = NSMutableAttributedString(attributedString: attributed)
    for range in found {
      highlighted.addAttribute(.foregroundColor, value: highlightColor, range: range)
    }
    return highlighted
  }

  // MARK: - 微徽章（精 / 置顶：位图内绘 4pt 微圆角实底）

  /// 「精品」等文字徽章：先烘成 4pt 微圆角实底位图，再作为 NSTextAttachment 塞进
  /// 属性串——画布（TiebaFeedGraphics 的 `attributed.draw`）按普通字形绘制，不新增
  /// 视图、不触发离屏阴影，TiebaFeedBitmapBaker 零改动（style.txt 第 8 条）。
  ///
  /// 宽高只由文案/字号/行高决定、与颜色无关：测量期用占位色定宽，绘制期按当前色板
  /// 取同尺寸徽章 ⇒ 换主题不改变排版（只是重取一张位图）。
  static func microBadge(
    text: String,
    color: UIColor,
    font: UIFont,
    lineHeight: CGFloat
  ) -> NSAttributedString {
    let resolved = color.resolvedColor(with: UITraitCollection.current)
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var alpha: CGFloat = 0
    _ = resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    // 徽章高 = 行高 − 6（贴住文字行盒、不撑破行高）；文字 11pt semibold 白色。
    let badgeHeight = max(lineHeight - 6, 12)
    let badgeFont = UIFont.systemFont(ofSize: min(max(badgeHeight - 5, 9), 11), weight: .semibold)
    let textWidth = ceil(TiebaRowText.singleLineWidth(text, font: badgeFont))
    let badgeWidth = ceil(textWidth + microBadgePaddingH * 2)
    let key = "\(text)|\(badgeWidth)x\(badgeHeight)|\(UInt32(red * 255))-\(UInt32(green * 255))-\(UInt32(blue * 255))-\(UInt32(alpha * 255))"

    return microBadgeLock.withLock {
      if let cached = microBadgeCache[key] { return cached }
      let format = UIGraphicsImageRendererFormat()
      format.opaque = false
      format.scale = microBadgeImageScale
      let renderer = UIGraphicsImageRenderer(
        size: CGSize(width: badgeWidth, height: badgeHeight),
        format: format
      )
      let image = renderer.image { context in
        let rect = CGRect(x: 0, y: 0, width: badgeWidth, height: badgeHeight)
        let path = UIBezierPath(roundedRect: rect, cornerRadius: microBadgeCornerRadius)
        resolved.setFill()
        context.cgContext.addPath(path.cgPath)
        context.cgContext.fillPath()
        let attributed = NSAttributedString(
          string: text,
          attributes: [
            .font: badgeFont,
            .foregroundColor: UIColor.white,
          ]
        )
        let textSize = attributed.size()
        attributed.draw(
          at: CGPoint(
            x: (badgeWidth - textSize.width) / 2,
            y: (badgeHeight - textSize.height) / 2
          )
        )
      }
      let attachment = NSTextAttachment()
      attachment.image = image
      // 以行盒基线为基准微调：capHeight 居中口径（徽章放低一点，与 16pt 标题
      // 的 x-height 居中，而不是贴着行盒顶）。
      attachment.bounds = CGRect(
        x: 0,
        y: (font.capHeight - badgeHeight) / 2,
        width: badgeWidth,
        height: badgeHeight
      )
      let attributed = NSAttributedString(attachment: attachment)
      microBadgeCache[key] = attributed
      if microBadgeCache.count > 64 { microBadgeCache.removeAll() }
      return attributed
    }
  }
}
