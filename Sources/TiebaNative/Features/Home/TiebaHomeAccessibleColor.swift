// 可读语义色唯一真源（Home / Explore 共用）：小字号正文/图标在 light/dark/
// Increase Contrast 下都有明确档位；Explore 的 readable*/brandFill/brandForeground
// 全部别名转发到这里，不再各自维护一套数值。
// 全屏只保留一种强调色：沉稳钴蓝 #1A62D6（替代旧的电光蓝 #0A6CFF），
// Increase Contrast 用同色相更深档，不引入第三套蓝色。
import UIKit

enum TiebaHomeAccessibleColor {
  /// 主标题/正文的近黑色：比纯黑柔和，仍远高于正文 4.5:1。
  static let primaryText = UIColor { trait in
    if trait.accessibilityContrast == .high { return .label }
    return trait.userInterfaceStyle == .dark
      ? UIColor(white: 0.92, alpha: 1)
      : UIColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1)
  }

  static let secondaryText = UIColor { trait in
    if trait.accessibilityContrast == .high { return .label }
    if trait.userInterfaceStyle == .dark { return UIColor(white: 0.66, alpha: 1) }
    return UIColor(red: 0.408, green: 0.408, blue: 0.435, alpha: 1)
  }

  /// 正文/图标通用第三档：亮底也需 ≥4.5:1（分组底上约 4.7:1），
  /// Increase Contrast 升到 label。Home 图标与 Explore 元信息共用同一档。
  static let tertiaryIcon = UIColor { trait in
    if trait.accessibilityContrast == .high { return .label }
    if trait.userInterfaceStyle == .dark { return UIColor(white: 0.60, alpha: 1) }
    return UIColor(red: 0.42, green: 0.42, blue: 0.445, alpha: 1)
  }

  /// 「精品」等小字号 warning 前缀在亮底也需 ≥4.5:1。
  static let warning = UIColor { trait in
    if trait.userInterfaceStyle == .dark {
      return trait.accessibilityContrast == .high
        ? UIColor(red: 1, green: 0.82, blue: 0.48, alpha: 1)
        : UIColor(red: 1, green: 0.70, blue: 0.28, alpha: 1)
    }
    return trait.accessibilityContrast == .high
      ? UIColor(red: 0.42, green: 0.23, blue: 0.02, alpha: 1)
      : UIColor(red: 0.64, green: 0.35, blue: 0.02, alpha: 1)
  }

  /// like 状态不是装饰色：小字号红字在亮底也要 ≥4.5:1。
  static let liked = UIColor { trait in
    if trait.userInterfaceStyle == .dark {
      return trait.accessibilityContrast == .high
        ? UIColor(red: 1, green: 0.52, blue: 0.62, alpha: 1)
        : UIColor(red: 1, green: 0.42, blue: 0.54, alpha: 1)
    }
    return trait.accessibilityContrast == .high
      ? UIColor(red: 0.55, green: 0.02, blue: 0.13, alpha: 1)
      : UIColor(red: 0.69, green: 0.05, blue: 0.19, alpha: 1)
  }

  /// 品牌填充：沉稳钴蓝 #1A62D6（白字对比约 5.6:1），Increase Contrast 用更深档。
  static let brand = UIColor { trait in
    if trait.accessibilityContrast == .high {
      return UIColor(red: 0.05, green: 0.26, blue: 0.62, alpha: 1)
    }
    return UIColor(red: 0x1A / 255, green: 0x62 / 255, blue: 0xD6 / 255, alpha: 1)
  }

  /// 品牌色作为小字号前景/链接时必须满足暗色底 4.5:1：暗色用同色相提升明度版。
  static let brandForeground = UIColor { trait in
    if trait.userInterfaceStyle == .dark {
      return trait.accessibilityContrast == .high
        ? UIColor(red: 0.78, green: 0.87, blue: 1, alpha: 1)
        : UIColor(red: 0.42, green: 0.63, blue: 1.0, alpha: 1)
    }
    return trait.accessibilityContrast == .high
      ? UIColor(red: 0.05, green: 0.26, blue: 0.62, alpha: 1)
      : UIColor(red: 0x1A / 255, green: 0x62 / 255, blue: 0xD6 / 255, alpha: 1)
  }

  static let onBrand: UIColor = .white

  /// 等宽数字字体（D2-6）：计数/等级/排名/时间戳统一 tabular figures，
  /// 数字变化时不左右抖动。按 textStyle 做 Dynamic Type 缩放。
  static func tabular(_ size: CGFloat, _ weight: UIFont.Weight, _ style: UIFont.TextStyle = .body) -> UIFont {
    UIFontMetrics(forTextStyle: style).scaledFont(
      for: UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    )
  }
}
