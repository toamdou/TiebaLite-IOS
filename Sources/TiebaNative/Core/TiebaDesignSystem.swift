// TiebaDesignSystem —— 视觉参数的**唯一真源**（圆角 / 字号 / 间距 / 层级 / 材质）
//
// ── 为什么需要这个文件 ──
//   改造前全仓有 19 种圆角、14 档字号、17 种间距、8 种蓝。每一处单独看都"能用"，
//   连起来看就是拼装感：参数不是从集合里取的，是每次实现时现编的。
//   设计规范如果不约束**基数**，只能产出"合规的丑"。
//
// ── 规矩（三条，违反即视为 bug）──
//   ① 圆角只许取 Radius.*（micro 6 / media 10 / card 16 三档，胶囊用 `capsule(_:)`）。
//      禁止 `cornerRadius = 17` 这类字面量。
//   ② 字号只许取 Type.*（6 个）。禁止 `font(size: 21)`。
//   ③ 间距只许取 Space.*（6 个）。禁止 10 / 11 / 13 / 14 —— 它们不是网格值，是调参残留。
//
// ── 为什么是这几个数 ──
//   · 圆角：控件 6 / 小容器 10 / 卡片 16 / 胶囊。16 是"卡片"这个层级的唯一定义，
//     与页面边距 16 一起构成"贴边即同心（16−16=0）、缩进 4 得 12"的连续半径；
//     旧值 20 比页面边距还大 4pt，卡片会粘成气泡链（2026-10 已按文档收为 16）。
//   · 字号：直接对齐 HIG 的 caption2 / footnote / subhead / body / title2 / title1，
//     不发明新档位。14 与 15、17 与 18、27 与 28 在屏幕上不可分辨，留着只会让层级失效。
//   · 间距：4 的倍数网格，16 是页面边距（全屏唯一对齐线），其余是它的分数与倍数。
//
// ── 与既有类型的关系 ──
//   TiebaTypography 管的是**用户可调**的阅读字号（bodyScale / titleScale），
//   本文件管的是**设计师决定**的界面字号档位。两者不冲突：档位给出基准 pt，
//   TiebaTypography 的倍率在它之上缩放。但字号滑杆（12–24 / 14–34）建议删除，
//   只保留系统 Dynamic Type —— 详见 out/design-critique-2026-10-19.html §05。
//
// 并发：全是常量，无状态，天然 Sendable。

import UIKit

public nonisolated enum TiebaDesignSystem {

  // MARK: - 圆角

  /// 圆角**严格三档**（iOS 27 高密度目标规范）：micro / media / capsule。
  /// 卡片档外圆角单列为 16（`card`），卡内元素用 `concentric(_:inset:)` 推导。
  /// 旧常量名 `control` / `inset` 保留为别名（别处引用不破），新代码写 micro / media。
  public enum Radius {
    /// micro = 6pt：LZ / 精 / 等级徽标、按钮、输入框、小徽章、标签。
    public static let micro: CGFloat = 6
    /// media = 10pt：图片、楼中楼框、引用块、卡内小容器、图标底。
    public static let media: CGFloat = 10
    /// 旧名别名（= micro），保留给存量代码。
    public static let control: CGFloat = micro
    /// 旧名别名（= media），保留给存量代码。
    public static let inset: CGFloat = media
    /// 卡片、分组容器。**全仓卡片的唯一定义。**
    /// iOS 26/27 观感：卡片档外圆角收为 16pt（文档目标；旧版 20 已废）；
    /// 卡内元素用 `concentric(_:inset:)` 推导，避免"外圆内方"。
    public static let card: CGFloat = 16
    /// 胶囊（用高度的一半，别写字面量）。
    public static func capsule(_ height: CGFloat) -> CGFloat { height / 2 }
  }

  // MARK: - 字号

  /// 界面字号六档（对齐 HIG Dynamic Type 的 Large 档）。
  /// 需要字重时配 `UIFont.Weight`，不要靠"再大 1pt"来强调。
  public enum Typography {
    /// caption2 · 11pt —— 徽章、极次要标注。
    public static let caption: CGFloat = 11
    /// footnote · 12pt —— 时间、IP 属地、计数、脚注。**元信息只能在这里。**
    /// iOS 27 高密度目标：元信息/计数 12pt regular（旧值 13）。
    public static let meta: CGFloat = 12
    /// subhead · 15pt —— 正文、列表副标题。
    public static let body: CGFloat = 15
    /// body/headline · 17pt —— 昵称、列表主标题。
    public static let title: CGFloat = 17
    /// title2 · 22pt —— 页面级标题（如主贴标题）。
    public static let heading: CGFloat = 22
    /// title1 · 28pt —— 大标题（设置页、我的页顶部）。
    public static let display: CGFloat = 28
  }

  /// 信息流 / 详情页的行内字阶（iOS 27 高密度目标规范的唯一一份）：
  /// 标题 16 semibold（行高 22） > 摘要 14.5 regular（行高 20） > 作者 13.5 medium
  /// > 元信息/计数 12 regular（等宽数字）；帖子详情正文 16/24，楼中楼 14/21。
  /// 给信息流行 / 帖子行族取用；不替换上面 Typography 的通用档位。
  public enum InfoFlow {
    public static let title: CGFloat = 16
    public static let titleLineHeight: CGFloat = 22
    public static let summary: CGFloat = 14.5
    public static let summaryLineHeight: CGFloat = 20
    public static let author: CGFloat = 13.5
    public static let meta: CGFloat = 12
    /// 帖子详情正文 16 / 24。
    public static let detailBody: CGFloat = 16
    public static let detailBodyLineHeight: CGFloat = 24
    /// 楼中楼正文 14 / 21。
    public static let subpostBody: CGFloat = 14
    public static let subpostLineHeight: CGFloat = 21
  }

  /// 等宽数字字体（Tabular Figures）：楼层号、回复数、点赞数、时间、等级等数字列
  /// 纵向扫读时对齐、数字变动不左右抖动。
  /// 其它队需要计数/时间字体时走这里（或 `TiebaFont.monospacedDigit(size:weight:)`）。
  public static func monospacedDigitFont(
    size: CGFloat,
    weight: UIFont.Weight = Weight.regular,
    scaledFor textStyle: UIFont.TextStyle? = nil
  ) -> UIFont {
    let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    guard let textStyle else { return font }
    return UIFontMetrics(forTextStyle: textStyle).scaledFont(for: font)
  }

  /// 行高段落样式：`lineHeight` 为目标行高（含行距的排版口径），
  /// `fontSize` 用来扣掉字体自带行高；`lineSpacing = max(0, lineHeight − fontSize)`。
  public static func paragraphStyle(
    lineHeight: CGFloat,
    fontSize: CGFloat,
    alignment: NSTextAlignment = .natural
  ) -> NSMutableParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.alignment = alignment
    style.minimumLineHeight = lineHeight
    style.maximumLineHeight = lineHeight
    style.lineSpacing = max(0, lineHeight - fontSize)
    return style
  }

  /// 字重只有三档语义。`semibold` 是"强调"，`regular` 是"默认"，`medium` 是"可点"。
  public enum Weight {
    public static let regular = UIFont.Weight.regular
    public static let medium = UIFont.Weight.medium
    public static let semibold = UIFont.Weight.semibold
  }

  // MARK: - 间距

  /// 间距六档（4 的倍数）。页面边距恒为 `m`。
  public enum Space {
    public static let xxs: CGFloat = 2
    public static let xs: CGFloat = 4
    public static let s: CGFloat = 8
    /// 页面左右边距。全屏所有内容的左边线都从这条线起。
    public static let m: CGFloat = 16
    public static let l: CGFloat = 24
    public static let xl: CGFloat = 32
  }

  // MARK: - 层级（一屏最多三级）

  /// 文本层级的三档语义。一屏之内只用这三档，不许出现第四种"音量"。
  public enum Level {
    /// 主角：一屏只有一个。字号 title + semibold + label。
    case primary
    /// 正文：可读内容。字号 body + regular + label。
    case secondary
    /// 元信息：时间、来源、计数。字号 meta + regular + secondaryLabel。
    case tertiary

    public var size: CGFloat {
      switch self {
      case .primary: return Typography.title
      case .secondary: return Typography.body
      case .tertiary: return Typography.meta
      }
    }

    public var weight: UIFont.Weight {
      switch self {
      case .primary: return Weight.semibold
      case .secondary, .tertiary: return Weight.regular
      }
    }

    public var color: UIColor {
      switch self {
      case .primary, .secondary: return .label
      case .tertiary: return .secondaryLabel
      }
    }

    public func font(scaledFor textStyle: UIFont.TextStyle) -> UIFont {
      UIFontMetrics(forTextStyle: textStyle).scaledFont(
        for: .systemFont(ofSize: size, weight: weight))
    }
  }

  // MARK: - 表面

  /// 表面三档。**一屏最多用两种**：画布 + 一种承载面。
  public enum Surface {
    /// 页面画布。三个 tab 共用同一个值（改造前是 #F4F3FA / #F4F4F4 / #F3F2F7 三种）。
    public static let canvas = UIColor.systemGroupedBackground
    /// 承载面（卡片 / 分组容器）。纯色，**不用玻璃、不用渐变**。
    public static let raised = UIColor.secondarySystemGroupedBackground
    /// 卡内再下一层（引用块、代码块）。
    public static let sunken = UIColor.tertiarySystemGroupedBackground
  }

  // MARK: - 材质

  /// 材质分层：玻璃只属于功能层。
  ///
  /// HIG · Liquid Glass：玻璃只用于浮在内容之上的控件（导航栏、标签栏、工具栏、
  /// sheet、浮层）。**用在卡片、列表行、内容容器上是缺陷** —— 何况玻璃的语义是
  /// "折射身后的内容"，身后是纯色画布时它只剩半透明灰，观感即"脏"。
  public enum Material {
    /// 功能层（导航栏 / 标签栏 / 浮动操作条）：系统玻璃，交给 UIKit 自动处理。
    public static let functional = true
    /// 内容层（卡片 / 列表行 / 分组容器）：**永远是纯色**。
    public static let content = false
  }

  // MARK: - 几何

  /// 同心圆角：内圆角 = 外圆角 − 内边距。
  ///
  /// 这是"高级感"最容易被忽略的几何来源：16pt 的卡配 16pt 内边距时，
  /// 内层元素应该用 0（贴边即同心）；配 4pt 内边距时用 12，而不是随手一个 8pt。
  /// 半径不连续，眼睛就读出"拼的"。
  /// （HIG · Toolbars：自定义控件必须与栏的圆角同心。iOS 26 起系统直接给了 API：
  ///  SwiftUI 是 `ConcentricRectangle`，UIKit 是 `UICornerConfiguration` —— 需要
  ///  跟随屏幕/父容器物理圆角时优先用系统 API，这个函数只用于纯数值推导。）
  public static func concentric(_ outer: CGFloat, inset: CGFloat) -> CGFloat {
    max(outer - inset, 0)
  }

  // MARK: - 自检 / lint 白名单

  /// 允许出现的圆角字面量（含 0 = 直角）。lint 脚本据此比对。
  /// 三档：micro 6 / media 10 / 卡片 16（`capsule` 由函数算，不列白名单）。
  public static let allowedRadii: Set<CGFloat> = [0, 6, 10, 16]

  /// 允许出现的字号字面量（旧档 11/13/15/17/22/28 + 高密度新档 12/13.5/14/14.5/16）。
  /// lint 脚本据此比对。
  public static let allowedTypeSizes: Set<CGFloat> = [11, 12, 13, 13.5, 14, 14.5, 15, 16, 17, 22, 28]

  /// 允许出现的间距字面量（含 0）。
  public static let allowedSpacings: Set<CGFloat> = [0, 2, 4, 8, 16, 24, 32]

  /// 调试期自检：返回 nil = 全过。约定同 TiebaTypography.selfCheck()。
  public static func selfCheck() -> String? {
    var failures: [String] = []
    func expect(_ ok: Bool, _ label: String) { if !ok { failures.append(label) } }

    expect(allowedRadii.count == 4, "圆角白名单不是 4 档")
    expect(allowedTypeSizes.count == 11, "字号白名单不是 11 档")
    expect(allowedSpacings.count == 7, "间距白名单不是 7 档（含 0）")

    // 三档圆角必须可区分：micro 6 < media 10 < 卡片 16。
    expect(Radius.micro == 6 && Radius.media == 10 && Radius.card == 16, "圆角三档数值漂移")
    // 同心：卡片 16 配 16 内边距时内层应为 0；配 4 时 12。
    expect(concentric(Radius.card, inset: Space.m) == 0, "同心圆角算错")
    expect(concentric(Radius.card, inset: Space.xs) == 12, "同心圆角算错")

    // 层级：三级三档，不许两级同字号同字重。
    expect(Level.primary.size != Level.secondary.size, "主角与正文同字号")
    expect(Level.secondary.size != Level.tertiary.size, "正文与元信息同字号")

    return failures.isEmpty ? nil : failures.joined(separator: " / ")
  }
}
