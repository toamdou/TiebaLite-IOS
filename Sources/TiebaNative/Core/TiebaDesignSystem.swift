// TiebaDesignSystem —— 视觉参数的**唯一真源**（圆角 / 字号 / 间距 / 层级 / 材质）
//
// ── 为什么需要这个文件 ──
//   改造前全仓有 19 种圆角、14 档字号、17 种间距、8 种蓝。每一处单独看都"能用"，
//   连起来看就是拼装感：参数不是从集合里取的，是每次实现时现编的。
//   设计规范如果不约束**基数**，只能产出"合规的丑"。
//
// ── 规矩（三条，违反即视为 bug）──
//   ① 圆角只许取 Radius.*（micro 6 / media 10 / card 16）。
//      禁止 `cornerRadius = 17`、`23`、`27`、`34` 这类字面量。
//   ② 字号只许取 Typography.*（徽标 11 / 元信息 12 / 辅助 13 / 操作 14 / 正文 16 /
//      列表标题 17 / 主标题 20 / 页面标题 22）。禁止 `font(size: 21)`。
//   ③ 间距只许取 Space.*（4 / 8 / 12 / 16 / 24 / 32 六档；2 为历史紧凑档保留）。
//      禁止 10 / 11 / 13 / 14 / 15 这类调参残留。
//
// ── 为什么是这几个数 ──
//   · 圆角：控件 6 / 嵌套面 10 / 卡片 16。16 是"卡片"这个层级的唯一定义，
//     与页面边距 16 一起构成"贴边即同心（16−16=0）、缩进 4 得 12"的连续半径。
//   · 字号：直接对齐 HIG 的 caption2 / caption1 / footnote / subheadline / callout /
//     body / title2，不发明新档位；每个层级都有语义别名 + Role，页面不再手写数字。
//   · 间距：4 的倍数网格，16 是页面边距（全屏唯一对齐线），24 是区块间距，
//     32 是宽屏大区块；4 / 8 / 12 分别承担图标与文字、同组信息、卡内区块。
//
// ── 表面层级（最多三层）──
//   1 页面背景 = 主题 groupedBackground（亮纯白 #FFFFFF / 暗系统黑底）；
//   2 主卡片 = 白 / elevated surface，圆角 16，最多一层细边框或极轻阴影；
//   3 内嵌区域 = secondary / nested surface，圆角 10，无阴影。
//   亮暗、增强对比统一由 TiebaChromeTheme 的语义色按 trait 解析，页面只调 helper。
//   禁止同时叠玻璃 / 大面积渐变光 / 黑投影 / 高亮描边 / 多层透明胶囊。
//
// ── 与既有类型的关系 ──
//   TiebaTypography 管的是**用户可调**的阅读字号（bodyScale / titleScale）与
//   Dynamic Type 字体工厂；本文件管的是**设计师决定**的界面字号档位。两者不冲突：
//   档位给出基准 pt，TiebaTypography 的倍率与 UIFontMetrics 在它之上缩放。
//
// 并发：全是常量，无状态，天然 Sendable。

import UIKit

public nonisolated enum TiebaDesignSystem {

  // MARK: - 圆角

  /// 圆角**三档**（iOS 27 高密度目标规范）：micro / media / card。
  /// 卡片档外圆角单列为 16（`card`），卡内元素用 `concentric(_:inset:)` 推导；
  /// 但媒体/嵌套区按新规范固定 10（`media`），不再推导出 4 这类非标准半径。
  public enum Radius {
    /// micro = 6pt：LZ / 精 / 等级徽标、按钮、输入框、小徽章、标签。
    public static let micro: CGFloat = 6
    /// media = 10pt：图片、楼中楼框、引用块、卡内小容器、图标底、嵌套面。
    public static let media: CGFloat = 10
    /// 旧名别名（= media），保留给存量代码。
    public static let inset: CGFloat = media
    /// 卡片、分组容器、页面级表面、底部弹窗。**全仓卡片的唯一定义。**
    public static let card: CGFloat = 16

    // 语义别名（值仍只有 6 / 10 / 16 三档，供页面按角色取用）。
    /// 徽标 / 标签。
    public static let badge: CGFloat = micro
    /// 小按钮 / 控件。
    public static let control: CGFloat = micro
    /// 主卡片 / 表面容器。
    public static let surface: CGFloat = card
    /// 底部弹窗 / sheet。
    public static let sheet: CGFloat = card
    /// 嵌套区域 / 分段容器。
    public static let nested: CGFloat = media
    /// 媒体（图片 / 视频封面 / GIF 封面）。
    public static let mediaContent: CGFloat = media
  }

  // MARK: - 字号

  /// 界面字号档位（对齐 HIG Dynamic Type 的 Large 档）。
  /// 需要字重时配 `UIFont.Weight`，不要靠"再大 1pt"来强调。
  /// 实际落字体请走 `TiebaTypography.font(for:)` / `TiebaSimpleText.*`（含
  /// UIFontMetrics Dynamic Type 与应用内阅读字号倍率）。
  public enum Typography {
    /// caption2 · 11pt —— 徽章、极次要标注。
    public static let caption: CGFloat = 11
    /// caption1 · 12pt —— 时间、IP 属地、计数、脚注。**元信息只能在这里。**
    public static let meta: CGFloat = 12
    /// footnote · 13pt —— 辅助说明、次级文本。
    public static let footnote: CGFloat = 13
    /// subheadline · 14pt —— 操作按钮、小标题、辅助操作字。
    public static let action: CGFloat = 14
    /// callout · 16pt —— 正文（规范区间 16–17）。
    public static let body: CGFloat = 16
    /// body/headline · 17pt —— 昵称、列表主标题、正文大档。
    public static let title: CGFloat = 17
    /// title3 · 20pt —— 吧名、页面主标题。
    public static let titleLarge: CGFloat = 20
    /// title2 · 22pt —— 页面级标题（如主贴标题）。
    public static let heading: CGFloat = 22

    // 语义别名：与上面的档位同值，页面按含义取用。
    /// 徽标。
    public static let badge: CGFloat = caption
    /// 元信息。
    public static let metaInfo: CGFloat = meta
    /// 辅助文本（13）。
    public static let auxiliary: CGFloat = footnote
    /// 操作按钮 / 次级操作（14）。
    public static let control: CGFloat = action
    /// 正文（16）。
    public static let bodyText: CGFloat = body
    /// 列表标题（17）。
    public static let listTitle: CGFloat = title
    /// 吧名 / 主标题（20）。
    public static let mainTitle: CGFloat = titleLarge
    /// 页面标题（22）。
    public static let pageTitle: CGFloat = heading

    /// 字体缩放来源：界面级 / 正文级 / 帖子标题独立档。
    public enum Level: Sendable {
      case ui
      case body
      case title
    }

    /// 语义字阶（字号 + 默认字重 + 缩放来源）。页面优先用 Role，而不是散落的数字。
    public enum Role: String, Sendable, CaseIterable {
      /// 页面级标题：22 semibold（主贴标题可用 .title level 吃 titleScale）。
      case pageTitle
      /// 吧名 / 页面主标题：20 semibold。
      case mainTitle
      /// 列表标题 / 昵称：17 semibold。
      case listTitle
      /// 正文：16 regular（阅读面走 .body level）。
      case body
      /// 操作按钮 / 次级操作：14 semibold。
      case action
      /// 辅助说明：13 regular。
      case footnote
      /// 元信息：12 regular。
      case meta
      /// 徽标：11 semibold。
      case badge

      public var pointSize: CGFloat {
        switch self {
        case .pageTitle: return Typography.heading
        case .mainTitle: return Typography.titleLarge
        case .listTitle: return Typography.title
        case .body: return Typography.body
        case .action: return Typography.action
        case .footnote: return Typography.footnote
        case .meta: return Typography.meta
        case .badge: return Typography.caption
        }
      }

      public var defaultWeight: UIFont.Weight {
        switch self {
        case .pageTitle, .mainTitle, .listTitle, .action, .badge: return .semibold
        case .body, .footnote, .meta: return .regular
        }
      }

      public var level: Level {
        switch self {
        case .body: return .body
        default: return .ui
        }
      }

      public var textStyle: UIFont.TextStyle {
        Typography.textStyle(for: pointSize)
      }
    }

    /// 与 TiebaSimpleText / TiebaTypography 同口径：基准字号 → 最接近的 HIG 字标。
    /// 独立放在这里让 Core 与 UI 共用同一张映射表，不在各处再抄一份阈值。
    public static func textStyle(for size: CGFloat) -> UIFont.TextStyle {
      switch size {
      case ..<11.5: return .caption2
      case ..<12.5: return .caption1
      case ..<14.5: return .footnote
      case ..<15.5: return .subheadline
      case ..<16.5: return .callout
      default: return .body
      }
    }
  }

  // MARK: - 间距

  /// 间距档位（4 的倍数）。页面边距恒为 `m`（16）。
  /// 六档：4（图标与文字紧凑）/ 8（同组信息内）/ 12（卡内区块、列表项之间）/
  /// 16（页面边距、主卡内边距）/ 24（页面级区块之间）/ 32（宽屏大区块）。
  public enum Space {
    /// 2pt：仅历史紧凑档保留（如极小 splash / 描边内缩），新 UI 不要当常规档。
    public static let xxs: CGFloat = 2
    /// 4pt：图标与文字紧凑间距。
    public static let xs: CGFloat = 4
    /// 8pt：同组信息内间距。
    public static let s: CGFloat = 8
    /// 12pt：卡片内区块 / 列表项之间。
    public static let ms: CGFloat = 12
    /// 16pt：页面左右边距 / 主卡内边距。全屏所有内容的左边线都从这条线起。
    public static let m: CGFloat = 16
    /// 24pt：页面级区块之间。
    public static let l: CGFloat = 24
    /// 32pt：宽屏大区块间距。
    public static let xl: CGFloat = 32

    // 语义别名（覆盖全部六档）。
    /// 图标与文字紧凑（4）。
    public static let iconInline = xs
    /// 同组信息内（8）。
    public static let group = s
    /// 卡内区块 / 列表项之间（12）。
    public static let listItem = ms
    /// 页面左右边距（16）。
    public static let pageMargin = m
    /// 主卡内边距（16）。
    public static let cardPadding = m
    /// 页面级区块之间（24）。
    public static let section = l
    /// 宽屏 / 大区块（32）。
    public static let wideSection = xl
  }

  // MARK: - 表面层级 / 颜色 helper

  /// 三层表面：页面背景 / 主卡片 / 内嵌区域。
  /// 颜色随系统 trait（亮暗、增强对比、自定义主题底色）自动解析；页面只需要按层级取用。
  public enum Surface {
    public typealias Level = TiebaChromeTheme.SurfaceLevel
    /// 细边框宽度（1 物理像素）。
    public static let hairline: CGFloat = 0.5

    /// 表面颜色（按当前主题语义色解析）。
    public static func color(
      _ level: Level,
      theme: TiebaChromeTheme = .current
    ) -> UIColor {
      theme.surface(level)
    }

    /// 表面圆角：页面 0 / 主卡片 16 / 内嵌 10。
    public static func cornerRadius(for level: Level) -> CGFloat {
      switch level {
      case .page: return 0
      case .primary: return Radius.card
      case .secondary: return Radius.media
      }
    }

    /// 1 物理像素细边框宽度（随屏幕 scale）。
    public static func borderWidth(displayScale: CGFloat) -> CGFloat {
      1 / max(displayScale, 1)
    }

    /// 卡片细边框色（亮暗 / 增强对比自适应）。
    public static func borderColor(theme: TiebaChromeTheme = .current) -> UIColor {
      theme.cardBorder
    }

    /// 极轻阴影参数：默认关闭（主卡片优先用细边框分层，避免黑投影叠玻璃）。
    public static let shadowOpacity: Float = 0
    public static let shadowRadius: CGFloat = 0
    public static let shadowOffsetY: CGFloat = 0

    /// 主卡片统一装配：elevated 底色 + 连续 16 圆角 + 一层 1px 细边框，无阴影/玻璃。
    @MainActor
    public static func applyCard(
      to view: UIView,
      theme: TiebaChromeTheme = .current,
      traits: UITraitCollection? = nil
    ) {
      let resolved = traits ?? view.traitCollection
      view.backgroundColor = theme.surface(.primary)
      view.layer.cornerRadius = Radius.card
      view.layer.cornerCurve = .continuous
      view.layer.borderWidth = borderWidth(displayScale: resolved.displayScale)
      view.layer.borderColor = theme.cardBorder.resolvedColor(with: resolved).cgColor
      view.layer.shadowOpacity = 0
      view.layer.shadowRadius = 0
      view.layer.shadowOffset = .zero
      view.layer.shadowPath = nil
    }

    /// 内嵌区域统一装配：secondary 底色 + 10 圆角，无边框、无阴影。
    @MainActor
    public static func applyInset(
      to view: UIView,
      theme: TiebaChromeTheme = .current
    ) {
      view.backgroundColor = theme.surface(.secondary)
      view.layer.cornerRadius = Radius.media
      view.layer.cornerCurve = .continuous
      view.layer.borderWidth = 0
      view.layer.borderColor = nil
      view.layer.shadowOpacity = 0
      view.layer.shadowRadius = 0
      view.layer.shadowOffset = .zero
      view.layer.shadowPath = nil
    }
  }

  // MARK: - 几何

  /// 同心圆角：内圆角 = 外圆角 − 内边距。
  ///
  /// 这是"高级感"最容易被忽略的几何来源：16pt 的卡配 16pt 内边距时，
  /// 内层元素应该用 0（贴边即同心）；配 4pt 内边距时用 12，而不是随手一个 8pt。
  /// 半径不连续，眼睛就读出"拼的"。
  /// 注意：媒体/嵌套区按新规范固定 `Radius.media`（10），不要对媒体再套同心推导。
  /// （HIG · Toolbars：自定义控件必须与栏的圆角同心。iOS 26 起系统直接给了 API：
  ///  SwiftUI 是 `ConcentricRectangle`，UIKit 是 `UICornerConfiguration` —— 需要
  ///  跟随屏幕/父容器物理圆角时优先用系统 API，这个函数只用于纯数值推导。）
  public static func concentric(_ outer: CGFloat, inset: CGFloat) -> CGFloat {
    max(outer - inset, 0)
  }

  // MARK: - 自检

  /// 设计 token 不变量自检（返回 nil = 全过）。
  /// 调用点：测试目标或调试期手动 `_ = TiebaDesignSystem.selfCheck()`。
  public static func selfCheck() -> String? {
    var failures: [String] = []
    func expect(_ ok: Bool, _ label: String) {
      if !ok { failures.append(label) }
    }
    expect(Radius.micro == 6 && Radius.media == 10 && Radius.card == 16, "圆角必须只有 6/10/16")
    expect(Radius.inset == Radius.media, "Radius.inset 别名丢失")
    expect(Radius.sheet == Radius.card && Radius.badge == Radius.micro, "圆角语义别名漂移")
    expect(Space.xs == 4 && Space.s == 8 && Space.ms == 12 && Space.m == 16, "间距 4/8/12/16 档漂移")
    expect(Space.l == 24 && Space.xl == 32, "间距 24/32 档漂移")
    expect(
      Typography.caption == 11 && Typography.meta == 12 && Typography.footnote == 13
        && Typography.action == 14 && Typography.body == 16 && Typography.title == 17
        && Typography.titleLarge == 20 && Typography.heading == 22,
      "字号档位漂移")
    expect(Typography.Role.pageTitle.pointSize == 22 && Typography.Role.mainTitle.pointSize == 20, "角色字号漂移")
    expect(Typography.Role.listTitle.pointSize == 17 && Typography.Role.body.pointSize == 16, "角色字号漂移")
    expect(Typography.Role.action.pointSize == 14 && Typography.Role.footnote.pointSize == 13, "角色字号漂移")
    expect(Typography.Role.meta.pointSize == 12 && Typography.Role.badge.pointSize == 11, "角色字号漂移")
    expect(Surface.cornerRadius(for: .primary) == Radius.card, "主卡片圆角应为 16")
    expect(Surface.cornerRadius(for: .secondary) == Radius.media, "内嵌面圆角应为 10")
    return failures.isEmpty ? nil : failures.joined(separator: " / ")
  }
}
