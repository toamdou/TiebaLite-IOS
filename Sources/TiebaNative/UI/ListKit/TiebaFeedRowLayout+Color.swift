// TiebaFeedRowLayout 行内配色（S3 千行拆分：从 TiebaFeedRowLayout.swift 逐字搬出，纯搬运）。
// 职责：解析 JS 主题下发的颜色串（tiebaColor(from:)），供行视图各处取语义色。

import UIKit

// MARK: - 行内配色（JS 主题下发）

/// JS 颜色串（'#RRGGBB' / '#RRGGBBAA' / 'rgb()' / 'rgba()'，即 colors.ts 的
/// 全部字面形态）→ UIColor。解析失败返回 nil（调用方保留既有默认值）。
public nonisolated func tiebaColor(from raw: String) -> UIColor? {
  let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  if value.hasPrefix("#") {
    var hex = String(value.dropFirst())
    if hex.count == 3 {
      hex = hex.map { "\($0)\($0)" }.joined()
    }
    guard hex.count == 6 || hex.count == 8, let number = UInt64(hex, radix: 16) else {
      return nil
    }
    let hasAlpha = hex.count == 8
    let r = CGFloat((number >> (hasAlpha ? 24 : 16)) & 0xFF) / 255
    let g = CGFloat((number >> (hasAlpha ? 16 : 8)) & 0xFF) / 255
    let b = CGFloat((number >> (hasAlpha ? 8 : 0)) & 0xFF) / 255
    let a = hasAlpha ? CGFloat(number & 0xFF) / 255 : 1
    return UIColor(red: r, green: g, blue: b, alpha: a)
  }
  guard value.hasPrefix("rgb") else { return nil }
  guard let open = value.firstIndex(of: "("), let close = value.lastIndex(of: ")") else {
    return nil
  }
  let parts = value[value.index(after: open)..<close]
    .split(separator: ",")
    .map { $0.trimmingCharacters(in: .whitespaces) }
  guard parts.count == 3 || parts.count == 4 else { return nil }
  func channel(_ text: String) -> CGFloat? {
    guard let number = Double(text) else { return nil }
    return CGFloat(min(max(number, 0), 255)) / 255
  }
  guard let r = channel(parts[0]), let g = channel(parts[1]), let b = channel(parts[2]) else {
    return nil
  }
  let a = parts.count == 4 ? CGFloat(Double(parts[3]) ?? 1) : 1
  return UIColor(red: r, green: g, blue: b, alpha: min(max(a, 0), 1))
}

/// 行视图的语义色。默认值 = 应用默认亮/暗语义色板（与 TiebaFeedRowView 原
/// 静态常量逐一相同，跟随系统外观）；JS 经 TiebaListView 的 themeColors prop
/// 下发实际主题（colors.ts 的 SemanticColors 子集），非默认主题的主色派生
/// token（primary/chip/onChip）由此真正生效——此前行内恒用默认蓝色。
