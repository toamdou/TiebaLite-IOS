// TiebaListAppearance —— 列表外观档（卡片 / 扁平）
//
// 【最新规范 2026-12】默认卡片档：
//   · 页面背景 = 系统分组背景（亮浅灰 / 暗系统暗底；自定义主题底优先）；
//   · 主卡片 = elevated / 白表面，圆角 16（Radius.card），最多一层 1px 细边框或极轻阴影；
//   · 卡片水平边距 16、垂直边距 12、卡内边距 16；媒体圆角固定 10（Radius.media）；
//   · 不再依赖通栏发际线作为主要层级手段（发际线只保留给存量 `.flat` 可选风格）。
// `.flat`（通栏 + 发际线 + 纯白底）保留为设置 → 个性化 → 「设计风格」的存量可选风格，
// 默认档位改为 `.card`。`TiebaListAppearance.generation` 仍会在档位切换时前进，
// 让全仓行测量缓存按内容身份整体失效。
//
// ── 为什么要有"世代（generation）" ──
//   与 TiebaTypography 同一个理由：行几何（边距 / 圆角 / 底色）是**测量缓存键**的输入
//   ——全仓按「内容身份」（TiebaRowDiff 的行指纹）键控度量缓存。外观档一变，每一行的
//   几何都变，旧测量必须整体失配重测。把世代混进行指纹就得到结构性解法：不逐个缓存
//   去清（清漏一处就是静默旧档），而是让"换了外观档"直接等于"这一行是另一行内容"。
//
// ── 并发 ──
//   行模型在后台测量队列构造，每行都要问一次外观档 ⇒ 快照走 TiebaMutex 缓存，读零
//   SQLite。失效由 TiebaPreferenceSnapshot 的写入路径驱动（与字号同一处，顺序同款）。

import UIKit

nonisolated enum TiebaListAppearance {

  /// 偏好键（设置 → 个性化 → 设计风格）。
  static let key = "listAppearance"

  enum Style: String, Sendable, CaseIterable {
    /// 卡片档（默认）：分组背景 + 16 圆角 elevated 卡片 + 极轻边框。
    case card
    /// 扁平档（存量可选）：通栏 + 发际线 + 纯白底。
    case flat

    var title: String {
      switch self {
      case .card: return "卡片"
      case .flat: return "扁平"
      }
    }
  }

  /// 默认档（最新规范）：**卡片** —— 页面分组背景 + 16 圆角卡片 + 三层表面。
  /// 帖子内部（楼层/楼中楼）由 TiebaPostRowPlan 固定走扁平行，不受这个全局档位影响。
  static let defaultStyle: Style = .card

  private struct State {
    var style: Style?
    var generation: UInt64 = 0
  }

  private static let state = TiebaMutex<State>(State())

  // MARK: - 读

  /// 当前外观档（进程内缓存；偏好变更时由写入路径失效）。
  static func style() -> Style {
    if let cached = state.withLock({ $0.style }) { return cached }
    return reload()
  }

  static var isFlat: Bool { style() == .flat }

  /// 外观档世代：任何一次档位变化 +1（首次解析 nil → .card 也算一次变化，
  /// 所以任何人取到的 generation 都不是 0；卡片 ↔ 扁平切换必定换号）。
  /// 混进行指纹用（见文件头）：换档 = 每一行都是"另一行内容"，旧测量整体失配。
  static var generation: UInt64 { _ = style(); return state.withLock { $0.generation } }

  /// 本体系的偏好键（TiebaPreferenceSnapshot 写盘后据此决定要不要刷快照）。
  static func isAppearanceKey(_ key: String) -> Bool { key == Self.key }

  /// 重新解析偏好并刷新缓存。偏好广播与设置页写盘后调用。
  @discardableResult
  static func reload() -> Style {
    let next = Style(rawValue: TiebaPreferenceSnapshot.string(key) ?? "") ?? defaultStyle
    state.withLock { state in
      guard state.style != next else { return }
      state.style = next
      state.generation &+= 1
    }
    return next
  }

  // MARK: - 几何 / 颜色
  //
  // 行族（TiebaPostRowPlan / TiebaPostRowView / TiebaPostRowLayout / 骨架卡 /
  // 已知主贴占位卡）**只读**这一组，不在绘制期加分支 —— 换档 = 换输入常量。
  // 数值全部取自 TiebaDesignSystem token，不再写裸数字。

  /// 行左右的卡片边距（扁平 = 0 通栏；卡片 = 16 页面边距）。
  static var cardMarginH: CGFloat { isFlat ? 0 : TiebaDesignSystem.Space.m }
  /// 行上下的卡片边距（扁平 = 0：行间只靠发丝线；卡片 = 12 垂直间距）。
  static var cardMarginV: CGFloat { isFlat ? 0 : TiebaDesignSystem.Space.ms }
  /// 行内容的内边距（两档一致 16：主卡内边距 token）。
  static let cardPadding: CGFloat = TiebaDesignSystem.Space.m
  /// 行底圆角（扁平 = 0；卡片 = 16）。
  static var cardRadius: CGFloat { isFlat ? 0 : TiebaDesignSystem.Radius.card }

  /// 页面底色：卡片档 = 主题分组背景（亮浅灰 / 暗系统暗底，自定义主题底优先）；
  /// 扁平档 = 主题页面底（亮纯白 / 暗系统底）。
  static var pageBackground: UIColor {
    let theme = TiebaChromeTheme.current
    return isFlat ? theme.pageBackground : theme.groupedBackground
  }

  /// 主卡片表面（卡片档 = elevated / 白；扁平档 = 页面底，因为行没有独立卡面）。
  static var cardSurface: UIColor {
    let theme = TiebaChromeTheme.current
    return isFlat ? theme.pageBackground : theme.surface(.primary)
  }

  /// 内嵌区域表面（引用 / 楼中楼 / 卡片内小块）：secondary surface，圆角 10，无阴影。
  static var insetSurface: UIColor { TiebaChromeTheme.current.surface(.secondary) }
  /// 内嵌区域圆角（固定 10）。
  static let nestedRadius: CGFloat = TiebaDesignSystem.Radius.media

  /// 卡片细边框色（1px；亮暗/增强对比自适应）。卡片档优先用细边框分层，不堆阴影。
  static var cardBorderColor: UIColor { TiebaChromeTheme.current.cardBorder }

  /// 卡片细边框宽度（1 物理像素）。
  static func cardBorderWidth(displayScale: CGFloat) -> CGFloat {
    TiebaDesignSystem.Surface.borderWidth(displayScale: displayScale)
  }

  /// 行间发际线：只有扁平档画（卡片档靠 12pt 垂直间距 + 卡片表面分层）。
  static var drawsRowHairline: Bool { isFlat }

  /// 行卡面底色：扁平档不画独立卡面 ⇒ 用页面底色；卡片档 = 主题 elevated 表面
  /// （入参 `card` 为调用方既有色板值，保留签名兼容）。
  static func rowSurface(card: UIColor) -> UIColor {
    isFlat ? pageBackground : card
  }

  /// 通用卡面圆角：扁平档一律 0，卡片档 = 全局卡片圆角（`Radius.card`，16）。
  /// 传入的 `card` 只在调用方明确要覆盖默认卡片半径时使用；卡内元素用
  /// `TiebaDesignSystem.concentric(Radius.card, inset: padding)` 推导同心圆角。
  static func surfaceRadius(_ card: CGFloat = TiebaDesignSystem.Radius.card) -> CGFloat {
    isFlat ? 0 : card
  }

  /// 卡内媒体（图片 / GIF 封面 / 视频封面）圆角，两档口径的**唯一真源**：
  /// 按最新规范统一为 `Radius.media`（10）——不再从 16 圆角卡面推导出 4pt 这类
  /// 非标准半径。参数保留用于兼容既有调用方签名。
  /// - Parameter cardPadding: 历史参数（媒体到卡面边缘距离）；当前口径两档均为 10。
  static func mediaRadius(inset cardPadding: CGFloat) -> CGFloat {
    _ = cardPadding
    return TiebaDesignSystem.Radius.media
  }
}
