// 从 TiebaRowMetrics.swift 拆出（H10 千行文件拆分）：行级共享工具（TextKit 测量 / 字典取值）+ 字典解析 + 兜底。
// 纯搬运：整类型逐字搬走；唯一改动 = TiebaFeedRowParser 的访问级从 private 放开到 internal
//（它现在被另一个文件里的 TiebaFeedRowModel 调用；这是本次拆分里唯一一处访问级调整）。

import UIKit

// MARK: - 字典解析（Proto 直解后的行字典 → 行模型）

/// 输入 = `TiebaFeedDirectDecoder` / `TiebaViewModelMapper.mapProtoThread` 产出的行字典；
/// 键名与 `TiebaFeedRowModel` 的行字典契约一致。所有字段都可缺省，缺失走
/// 行模型的兜底值。通用取值/测量在 TiebaRowDict / TiebaRowText。
nonisolated enum TiebaFeedRowParser {
  static func dictionary(_ value: Any?) -> [String: Any]? {
    guard let value, !(value is NSNull) else { return nil }
    return value as? [String: Any]
  }

  static func array(_ value: Any?) -> [Any]? {
    guard let value, !(value is NSNull) else { return nil }
    return value as? [Any]
  }

  /// 旧实现 weightedTextLength（88）：CJK 记 1、其余记 0.5。
  static func weightedTextLength(_ parts: String?...) -> CGFloat {
    var total: CGFloat = 0
    for part in parts {
      guard let part else { continue }
      for scalar in part.unicodeScalars {
        total += scalar.value > 0xFF ? 1 : 0.5
      }
    }
    return total
  }
}
