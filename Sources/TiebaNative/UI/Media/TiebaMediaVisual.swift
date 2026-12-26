// TiebaMediaVisual —— 图片查看器 / 行内视频 / 语音条共用的沉浸式媒体视觉 token。
//
// 统一口径（2026-12 视觉规范）：
//   · 沉浸媒体页恒黑底，工具层只用**单层**深色半透明面（无玻璃、无阴影、无装饰渐变）；
//   · 深色面上的按钮给固定中性实色面（不是第二层半透明），保证关闭/返回等主操作高可见度；
//   · 圆角只用 6（控件/小标签）/10（媒体内嵌表面）/16（主容器）；
//   · 所有颜色在增强对比（accessibilityContrast == .high）时提高不透明度/明度差，
//     全部是动态色，trait 变化自动解析。
import UIKit

enum TiebaMediaVisual {
  /// 最小命中边长（HIG）。
  static let minimumHitTarget: CGFloat = 44

  /// 沉浸媒体页背景：恒黑（不依赖旧图/装饰）。
  static let immersiveBackground: UIColor = .black

  /// 沉浸页顶栏/浮层：单层深色半透明（不叠玻璃材质）。
  static let overlaySurface: UIColor = UIColor { traits in
    let alpha: CGFloat = traits.accessibilityContrast == .high ? 0.96 : 0.86
    return UIColor(red: 20 / 255, green: 20 / 255, blue: 22 / 255, alpha: alpha)
  }

  /// 底部提示/失败态表面：单层深色（比顶栏更实，保证小字可读）。
  static let overlaySurfaceStrong: UIColor = UIColor { traits in
    let alpha: CGFloat = traits.accessibilityContrast == .high ? 0.98 : 0.92
    return UIColor(red: 20 / 255, green: 20 / 255, blue: 22 / 255, alpha: alpha)
  }

  /// 深色沉浸面上的按钮中性实色面（单层不透明，无玻璃高光/投影）。
  static let controlSurface: UIColor = UIColor { traits in
    if traits.accessibilityContrast == .high {
      return UIColor(red: 62 / 255, green: 62 / 255, blue: 66 / 255, alpha: 1)
    }
    return UIColor(red: 44 / 255, green: 44 / 255, blue: 46 / 255, alpha: 1)
  }

  /// 视频封面上的轻量状态片（加载/失败提示底）：单层深色半透明，不铺满整块媒体。
  static let stateChipSurface: UIColor = UIColor { traits in
    let alpha: CGFloat = traits.accessibilityContrast == .high ? 0.90 : 0.74
    return UIColor(red: 20 / 255, green: 20 / 255, blue: 22 / 255, alpha: alpha)
  }

  /// 深色面上的主图标/文字。
  static let glyph: UIColor = .white
  /// 深色面上的次级文字（标题下的上下文/说明）。
  static let secondaryGlyph: UIColor = UIColor { traits in
    UIColor.white.withAlphaComponent(traits.accessibilityContrast == .high ? 1 : 0.82)
  }

  /// 页码指示器：当前页白、其余低对比白（增强对比提高）。
  static let pageIndicatorCurrent: UIColor = .white
  static let pageIndicatorInactive: UIColor = UIColor { traits in
    UIColor.white.withAlphaComponent(traits.accessibilityContrast == .high ? 0.62 : 0.34)
  }

  /// 播放进度：细线、白前景（视频）/品牌前景（语音条由 palette 覆盖）。
  static let progressTrack: UIColor = UIColor { traits in
    UIColor.white.withAlphaComponent(traits.accessibilityContrast == .high ? 0.46 : 0.26)
  }
  static let progressFill: UIColor = .white

  // MARK: - 圆角（只用 6/10/16 三档）

  /// 小控件按钮 / 小标签。
  static let controlRadius: CGFloat = TiebaDesignSystem.Radius.micro
  /// 媒体内嵌表面（视频中央状态片、失败提示片）。
  static let mediaSurfaceRadius: CGFloat = TiebaDesignSystem.Radius.media

  // MARK: - 播放按钮统一 token

  /// 行内视频封面播放按钮：56pt 中性深色面 + 24pt 白色 glyph（视觉中心 = 封面中心）。
  static let videoPlayButtonSide: CGFloat = 56
  static let videoPlayGlyphPointSize: CGFloat = 24
  /// 语音条紧凑播放/暂停 glyph（条形高度 52pt，整条可点）。
  static let audioPlayGlyphPointSize: CGFloat = 28

  /// 播放/暂停 glyph 名称（视频封面用 play.fill；语音条用 circle 变体）。
  static func playbackSymbol(playing: Bool, compactCircle: Bool = false) -> String {
    if compactCircle {
      return playing ? "pause.circle.fill" : "play.circle.fill"
    }
    return playing ? "pause.fill" : "play.fill"
  }

  static func symbolImage(
    _ name: String,
    pointSize: CGFloat,
    weight: UIImage.SymbolWeight = .regular
  ) -> UIImage? {
    UIImage(
      systemName: name,
      withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
    )
  }

  // MARK: - 固定高度条内的 Dynamic Type（带上限，防止 52pt 语音条溢出）

  /// 应用内界面字号倍率 × 系统 Dynamic Type，但限制最大 pt（固定高度媒体控件用）。
  /// 使用 UIFontMetrics.scaledFont(for:maximumPointSize:) 返回可随 trait 自动更新的字体。
  static func cappedUIFont(
    size: CGFloat,
    weight: UIFont.Weight,
    textStyle: UIFont.TextStyle,
    maximumPointSize: CGFloat
  ) -> UIFont {
    let base = UIFont.systemFont(
      ofSize: max(size * max(TiebaTypography.uiScale(), 0.1), 1),
      weight: weight
    )
    return UIFontMetrics(forTextStyle: textStyle).scaledFont(
      for: base,
      maximumPointSize: max(maximumPointSize, base.pointSize)
    )
  }
}
