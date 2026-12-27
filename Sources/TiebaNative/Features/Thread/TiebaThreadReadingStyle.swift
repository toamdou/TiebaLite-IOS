import UIKit

enum TiebaThreadReadingStyle {
  static let cardRadius: CGFloat = 0
  static let mediaRadius: CGFloat = TiebaDesignSystem.Radius.media

  /// 发丝线透明度：常规 0.10，增强对比 0.14（均在 0.08–0.14 规范内）。
  static let hairlineAlpha: CGFloat = 0.10
  static let hairlineHighContrastAlpha: CGFloat = 0.14
  static let titleLineLimit = 0

  /// 父楼滚出后吸顶的紧凑上下文条高度（44–56 区间）。
  static let contextBarHeight: CGFloat = 52

  static func cardMarginH(forRowWidth _: CGFloat) -> CGFloat { 0 }

  static func hairline(for displayScale: CGFloat) -> CGFloat {
    1 / max(displayScale, 1)
  }

  static func hairlineColor() -> UIColor {
    UIColor { traits in
      let alpha = traits.accessibilityContrast == .high
        ? hairlineHighContrastAlpha
        : hairlineAlpha
      return UIColor.label.resolvedColor(with: traits).withAlphaComponent(alpha)
    }
  }

  // MARK: - Chrome 字体（固定栏高内封顶，避免 AX 下纵向裁切）

  private static func cappedFont(
    size: CGFloat,
    weight: UIFont.Weight,
    scale: CGFloat,
    maxPointSize: CGFloat
  ) -> UIFont {
    let appScaled = max(size * max(scale, 0.1), 1)
    let base = UIFont.systemFont(ofSize: appScaled, weight: weight)
    return UIFontMetrics(forTextStyle: TiebaSimpleText.textStyle(for: size))
      .scaledFont(for: base, maximumPointSize: max(maxPointSize, appScaled))
  }

  static func contextBarPrimaryFont(
    scale: CGFloat = TiebaTypography.uiScale()
  ) -> UIFont {
    cappedFont(
      size: TiebaDesignSystem.Typography.action,
      weight: .semibold,
      scale: scale,
      maxPointSize: 17
    )
  }

  static func contextBarSecondaryFont(
    scale: CGFloat = TiebaTypography.uiScale()
  ) -> UIFont {
    cappedFont(
      size: TiebaDesignSystem.Typography.meta,
      weight: .regular,
      scale: scale,
      maxPointSize: 15
    )
  }
}
