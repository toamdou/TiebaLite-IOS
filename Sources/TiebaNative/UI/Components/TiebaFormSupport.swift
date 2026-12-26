// TiebaFormSupport —— 从旧表单组件中提取的通用工具（仍在设置行 / 网页容器中使用）。
//
// 旧 TiebaFormListView 表单系统已经退出构建；这里只保留仍被引用的颜色解析与
// 选项值类型，避免为了两个小工具继续携带整套 2,900 行表单实现。
import UIKit

// MARK: - 颜色

/// 十六进制 / 语义 token → UIColor。
enum TiebaFormColor {
  static func hex(_ raw: String?) -> UIColor? {
    guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), s.hasPrefix("#") else {
      return nil
    }
    s.removeFirst()
    if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
    guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
    return UIColor(
      red: CGFloat((v >> 16) & 0xFF) / 255,
      green: CGFloat((v >> 8) & 0xFF) / 255,
      blue: CGFloat(v & 0xFF) / 255,
      alpha: 1
    )
  }

  /// 颜色键解析：#RRGGBB/#RGB 或系统语义 token。
  static func resolve(_ raw: String?) -> UIColor? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      return nil
    }
    switch raw {
    case "label": return .label
    case "secondaryLabel": return .secondaryLabel
    case "tertiaryLabel": return .tertiaryLabel
    case "placeholderText": return .placeholderText
    case "systemRed": return .systemRed
    case "systemGreen": return .systemGreen
    case "systemOrange": return .systemOrange
    case "systemBlue": return .systemBlue
    case "systemGray": return .systemGray
    default: return hex(raw)
    }
  }

  /// UIColor → "#RRGGBB"（大写；越界分量钳制兜底）。
  static func hexString(from color: UIColor) -> String {
    var r: CGFloat = 0
    var g: CGFloat = 0
    var b: CGFloat = 0
    var a: CGFloat = 0
    guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return "#000000" }
    func part(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
    return String(format: "#%02X%02X%02X", part(r), part(g), part(b))
  }
}

// MARK: - 选择器模型

/// 选择器的一档：value 落库、label 显示。
struct TiebaFormOption: Equatable {
  let value: String
  let label: String
}
