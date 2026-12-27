// TiebaDesignSystem —— 视觉参数的**唯一真源**（圆角 / 字号 / 间距 / 层级 / 材质）
//
// ── 为什么需要这个文件 ──
//   改造前全仓有 19 种圆角、14 档字号、17 种间距、8 种蓝。每一处单独看都"能用"，
//   连起来看就是拼装感：参数不是从集合里取的，是每次实现时现编的。
//   设计规范如果不约束**基数**，只能产出"合规的丑"。
//
// 分组背景、组内表面与引用块由 TiebaChromeTheme 按外观和对比度解析。
// 连续阅读面保持通栏，系统导航及弹层使用 UIKit 提供的轮廓与材质。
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

  public enum Radius {
    public static let micro: CGFloat = 6
    public static let icon: CGFloat = 8
    public static let media: CGFloat = 12
    public static let inset: CGFloat = 10
    /// 卡片、分组容器、页面级表面、底部弹窗。**全仓卡片的唯一定义。**
    public static let card: CGFloat = 16

    /// 徽标 / 标签。
    public static let badge: CGFloat = 4
    /// 小按钮 / 控件。
    public static let control: CGFloat = micro
    /// 主卡片 / 表面容器。
    public static let surface: CGFloat = card
    /// 底部弹窗 / sheet。
    public static let sheet: CGFloat = card
    /// 嵌套区域 / 分段容器。
    public static let nested: CGFloat = inset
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
    /// 操作按钮 / 次级操作（14）。
    public static let control: CGFloat = action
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
      case ..<19: return .body
      case ..<21: return .title3
      default: return .title2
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

    // 语义别名。
    /// 同组信息内（8）。
    public static let group = s
    /// 卡内区块 / 列表项之间（12）。
    public static let listItem = ms
    /// 页面左右边距（16）。
    public static let pageMargin = m
    /// 主卡内边距（16）。
    public static let cardPadding = m
    /// 分组之间。
    public static let section: CGFloat = 20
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
      case .secondary: return Radius.nested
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

    /// 常规分组靠底色分层，仅增强对比度时添加轮廓。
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
      view.layer.borderWidth = resolved.accessibilityContrast == .high
        ? borderWidth(displayScale: resolved.displayScale) : 0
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
      view.layer.cornerRadius = Radius.nested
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

  // MARK: - 自检

  /// 设计 token 不变量自检（返回 nil = 全过）。
  /// 调用点：测试目标或调试期手动 `_ = TiebaDesignSystem.selfCheck()`。
  public static func selfCheck() -> String? {
    var failures: [String] = []
    func expect(_ ok: Bool, _ label: String) {
      if !ok { failures.append(label) }
    }
    expect(Radius.badge == 4 && Radius.icon == 8, "徽章与图标圆角漂移")
    expect(Radius.nested == 10 && Radius.media == 12 && Radius.card == 16, "内容圆角漂移")
    expect(Space.section == 20, "组距漂移")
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
    expect(Surface.cornerRadius(for: .secondary) == Radius.nested, "内嵌面圆角应为 10")
    return failures.isEmpty ? nil : failures.joined(separator: " / ")
  }
}
