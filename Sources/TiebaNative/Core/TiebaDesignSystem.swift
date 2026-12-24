// TiebaDesignSystem —— 视觉参数的**唯一真源**（圆角 / 字号 / 间距 / 层级 / 材质）
//
// ── 为什么需要这个文件 ──
//   改造前全仓有 19 种圆角、14 档字号、17 种间距、8 种蓝。每一处单独看都"能用"，
//   连起来看就是拼装感：参数不是从集合里取的，是每次实现时现编的。
//   设计规范如果不约束**基数**，只能产出"合规的丑"。
//
// ── 规矩（三条，违反即视为 bug）──
//   ① 圆角只许取 Radius.*（micro 6 / media 10 / card 16）。
//      禁止 `cornerRadius = 17` 这类字面量。
//   ② 字号只许取 Typography.*。禁止 `font(size: 21)`。
//   ③ 间距只许取 Space.*（5 个）。禁止 10 / 11 / 13 / 14 —— 它们不是网格值，是调参残留。
//
// ── 为什么是这几个数 ──
//   · 圆角：控件 6 / 小容器 10 / 卡片 16。16 是"卡片"这个层级的唯一定义，
//     与页面边距 16 一起构成"贴边即同心（16−16=0）、缩进 4 得 12"的连续半径。
//   · 字号：直接对齐 HIG 的 caption2 / footnote / subhead / body / title2 / title1，
//     不发明新档位。
//   · 间距：4 的倍数网格，16 是页面边距（全屏唯一对齐线），其余是它的分数与倍数。
//
// ── 与既有类型的关系 ──
//   TiebaTypography 管的是**用户可调**的阅读字号（bodyScale / titleScale），
//   本文件管的是**设计师决定**的界面字号档位。两者不冲突：档位给出基准 pt，
//   TiebaTypography 的倍率在它之上缩放。
//
// 并发：全是常量，无状态，天然 Sendable。

import UIKit

public nonisolated enum TiebaDesignSystem {

  // MARK: - 圆角

  /// 圆角**三档**（iOS 27 高密度目标规范）：micro / media / card。
  /// 卡片档外圆角单列为 16（`card`），卡内元素用 `concentric(_:inset:)` 推导。
  public enum Radius {
    /// micro = 6pt：LZ / 精 / 等级徽标、按钮、输入框、小徽章、标签。
    public static let micro: CGFloat = 6
    /// media = 10pt：图片、楼中楼框、引用块、卡内小容器、图标底。
    public static let media: CGFloat = 10
    /// 旧名别名（= media），保留给存量代码。
    public static let inset: CGFloat = media
    /// 卡片、分组容器。**全仓卡片的唯一定义。**
    public static let card: CGFloat = 16
  }

  // MARK: - 字号

  /// 界面字号档位（对齐 HIG Dynamic Type 的 Large 档）。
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
  }

  // MARK: - 间距

  /// 间距档位（4 的倍数）。页面边距恒为 `m`。
  public enum Space {
    public static let xxs: CGFloat = 2
    public static let xs: CGFloat = 4
    public static let s: CGFloat = 8
    /// 页面左右边距。全屏所有内容的左边线都从这条线起。
    public static let m: CGFloat = 16
    public static let l: CGFloat = 24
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
}
