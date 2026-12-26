// TiebaNumericSafety —— UI 层把外部/缓存数值转 Int 的安全收口。
//
// 背景（E 轮 QA）：`Int(Double)` 在 NaN / ±∞ / 超出 Int 范围时会直接运行时陷阱。
// 行头等 spec 字典来自服务端/缓存，异常值不该让列表崩；与 Core 侧
// TiebaForumFeedAPI / TiebaUserCardAPI 的 safeInt 同口径（拒绝非有限值并钳制到安全区）。
import Foundation

nonisolated enum TiebaNumericSafety {
  /// 可安全转 Int 的绝对值上界（远小于 Int64.max，避免浮点精度边界与加减溢出）。
  private static let upperBound: Double = 9_000_000_000_000_000_000

  /// 非有限返回 fallback；有限则钳制后截断（与 `Int(double)` 对正常值的语义一致）。
  static func int(_ value: Double?, fallback: Int = 0) -> Int {
    guard let value, value.isFinite else { return fallback }
    let clamped = min(max(value, -upperBound), upperBound)
    return Int(clamped)
  }

  /// 从 spec 字典取数并安全转 Int（字段缺失/类型不符/NaN/∞ → fallback）。
  static func int(_ raw: Any?, fallback: Int = 0) -> Int {
    int(TiebaSimpleRowParser.double(raw), fallback: fallback)
  }
}
