// 帖子详情 / 楼中楼阅读面的统一几何与轻量控件（仅本阅读域使用）。
//
// 与 TiebaPostRowLayout 的关系：
//   · 行内文本/内容列几何仍在 TiebaPostRowLayout（测量与绘制同源）；
//   · 这里补充随**行宽**变化的卡片边距（iPad 行宽 = 700 居中列时不能再叠 16），
//     以及两页共享的底部阅读工具栏 / 顶部纯色细线 / 吸顶上下文条 token。
// 约束：圆角只用 6/10/16；hapLINE alpha 只用 0.08–0.14；不引入第二套渲染系统。

import UIKit

enum TiebaThreadReadingStyle {
  static let pageMargin: CGFloat = TiebaDesignSystem.Space.m
  static let cardPadding: CGFloat = TiebaDesignSystem.Space.m
  static let cardRadius: CGFloat = TiebaDesignSystem.Radius.card
  static let mediaRadius: CGFloat = TiebaDesignSystem.Radius.media
  static let controlRadius: CGFloat = TiebaDesignSystem.Radius.media
  static let tagRadius: CGFloat = TiebaDesignSystem.Radius.micro

  /// 发丝线透明度：常规 0.10，增强对比 0.14（均在 0.08–0.14 规范内）。
  static let hairlineAlpha: CGFloat = 0.10
  static let hairlineHighContrastAlpha: CGFloat = 0.14

  /// 主贴标题最多 3 行（超出省略，VoiceOver 读完整标题）。
  static let titleLineLimit = 3
  /// 楼中楼页子回复相对父楼内容列的轻缩进（8pt），与头像列共同构成关系层级。
  static let subReplyIndent: CGFloat = TiebaDesignSystem.Space.s
  /// 关系竖线宽度（2pt，圆角 1）。
  static let railWidth: CGFloat = 2

  /// 父楼滚出后吸顶的紧凑上下文条高度（44–56 区间）。
  static let contextBarHeight: CGFloat = 52
  /// 底部阅读工具栏保持 52pt 高 + 44pt 命中。
  static let bottomBarHeight: CGFloat = 52
  static let bottomBarBottomMargin: CGFloat = TiebaDesignSystem.Space.s
  static let bottomBarClearance: CGFloat = TiebaDesignSystem.Space.ms
  /// 列表底部为阅读工具栏预留的总高度（不含 safeArea.bottom）。
  static var bottomBarContentInset: CGFloat {
    bottomBarHeight + bottomBarBottomMargin + bottomBarClearance
  }
  /// Toast pill 停在工具栏之上所需的安全距离。
  static let pillBottomInset: CGFloat = 96

  /// 行内卡片左右边距：iPhone 16；iPad 行宽已经收窄到 700 居中列（列表 horizontalInset）
  /// 时为 0，避免 16+16 双重边距把内容列压到 668。
  static func cardMarginH(forRowWidth width: CGFloat) -> CGFloat {
    width >= TiebaLayout.maxContentWidth - 0.5 ? 0 : pageMargin
  }

  static func replyInset(forRowWidth width: CGFloat) -> CGFloat {
    cardMarginH(forRowWidth: width) + cardPadding
  }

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

  static func relationLineColor() -> UIColor { hairlineColor() }

  /// 工具栏 / 上下文条的 1 物理像素细线（中性，不叠玻璃/重阴影）。
  static func barBorderColor() -> UIColor { hairlineColor() }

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

  static func barFont(primary: Bool, scale: CGFloat = TiebaTypography.uiScale()) -> UIFont {
    cappedFont(
      size: primary ? TiebaDesignSystem.Typography.footnote : TiebaDesignSystem.Typography.meta,
      weight: primary ? .semibold : .medium,
      scale: scale,
      maxPointSize: primary ? 16 : 14
    )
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

// MARK: - 顶部纯色细线（替代帖子/楼中楼页的模糊 Frost 叠层）

/// 顶部单层实色 + 底部 1px 发丝线：底色 = 页面 groupedBackground，和导航栏/内容背景
/// 连续；滚动后由调用方把整层 alpha 从 0 抬到 1。不再叠加 UIVisualEffectView。
@MainActor
final class TiebaThreadTopEdgeScrimView: UIView {
  private let hairlineView = UIView()
  private var solidHeight: CGFloat = 0
  private var lineHeight: CGFloat = 0.5

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isOpaque = false
    clipsToBounds = true
    hairlineView.isUserInteractionEnabled = false
    addSubview(hairlineView)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func configure(
    frame: CGRect,
    solidHeight: CGFloat,
    fallbackColor: UIColor,
    traits: UITraitCollection
  ) {
    if self.frame != frame { self.frame = frame }
    self.solidHeight = max(solidHeight, 0)
    lineHeight = TiebaThreadReadingStyle.hairline(for: traits.displayScale)
    backgroundColor = fallbackColor.resolvedColor(with: traits)
    hairlineView.backgroundColor = TiebaThreadReadingStyle.hairlineColor()
      .resolvedColor(with: traits)
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    hairlineView.frame = CGRect(
      x: 0,
      y: solidHeight,
      width: bounds.width,
      height: lineHeight
    )
  }
}

// MARK: - 底部阅读工具栏的单个动作按钮

/// 统一动作按钮：零独立圆角底（仅主操作有小面积品牌浅底），图标 + 短标题（+ 计数），
/// 44pt 命中由所在栏的按钮槽保证；选中态只改变小面积图标/计数颜色，不铺黄色高亮块。
@MainActor
final class TiebaReadingBarButton: UIButton {
  enum Emphasis {
    case primary
    case standard
  }

  private let pillView = UIView()
  private let iconView = UIImageView()
  private let titleTextLabel = UILabel()
  private let countTextLabel = UILabel()
  private var emphasis: Emphasis = .standard
  private var lastIconKey = ""

  override init(frame: CGRect) {
    super.init(frame: frame)
    pillView.isUserInteractionEnabled = false
    pillView.layer.cornerRadius = TiebaThreadReadingStyle.controlRadius
    pillView.layer.cornerCurve = .continuous
    pillView.clipsToBounds = true
    addSubview(pillView)
    iconView.contentMode = .scaleAspectFit
    iconView.isUserInteractionEnabled = false
    iconView.isAccessibilityElement = false
    addSubview(iconView)
    titleTextLabel.isUserInteractionEnabled = false
    titleTextLabel.numberOfLines = 1
    titleTextLabel.lineBreakMode = .byTruncatingTail
    titleTextLabel.adjustsFontSizeToFitWidth = true
    titleTextLabel.minimumScaleFactor = 0.82
    titleTextLabel.isAccessibilityElement = false
    addSubview(titleTextLabel)
    countTextLabel.isUserInteractionEnabled = false
    countTextLabel.numberOfLines = 1
    countTextLabel.lineBreakMode = .byTruncatingTail
    countTextLabel.isAccessibilityElement = false
    addSubview(countTextLabel)
    isAccessibilityElement = true
    accessibilityTraits = .button
    addTarget(self, action: #selector(handlePressDown), for: [.touchDown, .touchDragEnter])
    addTarget(
      self,
      action: #selector(handlePressUp),
      for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
    )
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func configure(
    icon: String,
    title: String,
    count: String?,
    emphasis: Emphasis,
    iconTint: UIColor,
    titleTint: UIColor,
    fill: UIColor,
    palette: TiebaFeedRowPalette
  ) {
    self.emphasis = emphasis
    let iconKey = "\(icon)|\(emphasis == .primary ? 1 : 0)"
    if lastIconKey != iconKey {
      lastIconKey = iconKey
      let side: CGFloat = emphasis == .primary ? 17 : 18
      iconView.image = TiebaSymbols.image(icon, pointSize: side, weight: .medium)
    }
    iconView.tintColor = iconTint
    titleTextLabel.font = TiebaThreadReadingStyle.barFont(primary: emphasis == .primary)
    titleTextLabel.text = title
    titleTextLabel.textColor = titleTint
    countTextLabel.font = TiebaFont.tabular(TiebaThreadReadingStyle.barFont(primary: false))
    countTextLabel.text = count
    countTextLabel.textColor = TiebaAccessibleColors.metadata
    pillView.backgroundColor = fill
    pillView.layer.borderWidth = 0
    pillView.layer.borderColor = UIColor.clear.cgColor
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let width = bounds.width
    let height = bounds.height
    let isPrimary = emphasis == .primary
    let iconSide: CGFloat = isPrimary ? 17 : 18
    let gap: CGFloat = 4
    let countGap: CGFloat = 3
    let titleFont = titleTextLabel.font ?? TiebaThreadReadingStyle.barFont(primary: isPrimary)
    let countFont = countTextLabel.font ?? TiebaThreadReadingStyle.barFont(primary: false)
    let title = titleTextLabel.text ?? ""
    let count = countTextLabel.text ?? ""
    let titleHeight = ceil(titleFont.lineHeight)
    let countHeight = ceil(countFont.lineHeight)
    let titleWidth = ceil((title as NSString).size(withAttributes: [.font: titleFont]).width)
    let countWidth = count.isEmpty
      ? 0
      : ceil((count as NSString).size(withAttributes: [.font: countFont]).width)
    let maxContentWidth = max(width - 8, 0)
    var showsCount = count.isEmpty == false
      && iconSide + gap + titleWidth + countGap + countWidth <= maxContentWidth
    var fitsTitle = min(titleWidth, max(maxContentWidth - iconSide - gap, 0))
    var totalWidth = iconSide + gap + fitsTitle + (showsCount ? countGap + countWidth : 0)
    if totalWidth > maxContentWidth, showsCount {
      showsCount = false
      totalWidth = iconSide + gap + fitsTitle
    }
    if totalWidth > maxContentWidth {
      fitsTitle = max(maxContentWidth - iconSide - gap, 0)
      totalWidth = iconSide + gap + fitsTitle
    }
    let startX = (width - totalWidth) / 2
    let midY = height / 2
    iconView.frame = CGRect(
      x: startX, y: midY - iconSide / 2, width: iconSide, height: iconSide
    ).integral
    let titleX = startX + iconSide + gap
    titleTextLabel.frame = CGRect(
      x: titleX, y: midY - titleHeight / 2, width: fitsTitle, height: titleHeight
    ).integral
    countTextLabel.isHidden = !showsCount
    if showsCount {
      countTextLabel.frame = CGRect(
        x: titleTextLabel.frame.maxX + countGap,
        y: midY - countHeight / 2,
        width: countWidth,
        height: countHeight
      ).integral
    } else {
      countTextLabel.frame = .zero
    }
    if isPrimary {
      let visualHeight = min(36, max(30, height - 8))
      pillView.frame = CGRect(
        x: 2, y: (height - visualHeight) / 2, width: max(width - 4, 0), height: visualHeight
      )
    } else {
      pillView.frame = .zero
    }
  }

  @objc private func handlePressDown() {
    TiebaLiquidAnimation.press(
      self,
      isPressed: true,
      animated: TiebaMotionWiring.isPressFeedbackAnimated
    )
  }

  @objc private func handlePressUp() {
    TiebaLiquidAnimation.press(
      self,
      isPressed: false,
      animated: TiebaMotionWiring.isPressFeedbackAnimated
    )
  }
}

/// 底部阅读工具栏的统一表面：16pt 圆角、实色卡片面 + 1px 中性细边，无玻璃/投影。
@MainActor
class TiebaReadingBarSurfaceView: UIView {
  private let surface = UIView()
  private var currentPalette: TiebaFeedRowPalette = .default
  private var traitRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = false
    isOpaque = false
    backgroundColor = .clear
    surface.isUserInteractionEnabled = false
    surface.clipsToBounds = true
    surface.layer.cornerRadius = TiebaThreadReadingStyle.cardRadius
    surface.layer.cornerCurve = .continuous
    surface.layer.shadowOpacity = 0
    surface.layer.shadowRadius = 0
    surface.layer.shadowOffset = .zero
    surface.layer.shadowPath = nil
    addSubview(surface)
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (view: TiebaReadingBarSurfaceView, _: UITraitCollection) in
      view.applySurface(palette: view.currentPalette, traits: view.traitCollection)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func applySurface(palette: TiebaFeedRowPalette, traits: UITraitCollection = .current) {
    currentPalette = palette
    surface.backgroundColor = palette.card.resolvedColor(with: traits)
    surface.layer.borderWidth = TiebaThreadReadingStyle.hairline(for: traits.displayScale)
    surface.layer.borderColor = TiebaThreadReadingStyle.barBorderColor()
      .resolvedColor(with: traits)
      .cgColor
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    surface.frame = bounds
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let hit = super.hitTest(point, with: event)
    if hit === self || hit === surface { return nil }
    return hit
  }
}
