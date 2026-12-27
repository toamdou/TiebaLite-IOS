// TiebaListAppearance —— 列表外观档（卡片 / 扁平）
//
// 未设置偏好时使用连续列表。卡片档在分组底上显示独立内容面。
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
    /// 分组背景与 16 圆角卡片。
    case card
    /// 连续阅读面与行间分隔。
    case flat

    var title: String {
      switch self {
      case .card: return "卡片"
      case .flat: return "扁平"
      }
    }
  }

  /// 仅当没有可用的持久化偏好时生效。
  /// 帖子内部（楼层/楼中楼）由 TiebaPostRowPlan 固定走扁平行，不受这个全局档位影响。
  static let defaultStyle: Style = .flat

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

  /// 外观档世代：任何一次档位变化 +1（首次解析也算一次变化，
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

  /// 卡片档使用分组底，连续列表使用阅读底。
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

  /// 行间发际线：只有扁平档画（卡片档靠 12pt 垂直间距 + 卡片表面分层）。
  static var drawsRowHairline: Bool { isFlat }

  /// 通用卡面圆角：扁平档一律 0，卡片档 = 全局卡片圆角（`Radius.card`，16）。
  /// 传入的 `card` 只在调用方明确要覆盖默认卡片半径时使用；卡内元素用
  /// `TiebaDesignSystem.concentric(Radius.card, inset: padding)` 推导同心圆角。
  static func surfaceRadius(_ card: CGFloat = TiebaDesignSystem.Radius.card) -> CGFloat {
    isFlat ? 0 : card
  }

  /// 卡内媒体（图片 / GIF 封面 / 视频封面）圆角，两档口径的**唯一真源**：
  /// 两档均使用 Radius.media，保留旧参数以兼容调用方。
  static func mediaRadius(inset cardPadding: CGFloat) -> CGFloat {
    _ = cardPadding
    return TiebaDesignSystem.Radius.media
  }
}
