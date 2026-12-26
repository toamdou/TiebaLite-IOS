// 分段控件：标题字体随 Dynamic Type / 界面字号缩放，同时把 intrinsicContentSize.height
// 抬到字体行高 + 上下留白。系统 UISegmentedControl 标题默认 13pt 不缩放且有固定 32pt
// 高度：大字号档（AX XXL）下文字又与周边 AX 文本极不协调、又会被固定高度裁掉。
// 供消息顶栏、广场、签到榜、浏览记录、粉丝/关注等分段共用。
import UIKit

final class TiebaScaledSegmentedControl: UISegmentedControl {
  /// 分段标题的 AX 封顶字号：系统分段控件不支持自动换行，窄屏/多段时字号超过
  /// 此档会横向截断标题。调用方走 `scaledTitleFont` 取同一口径。
  static let maximumTitlePointSize: CGFloat = 22
  private var styleRegistration: UITraitChangeRegistration?
  private var scaledHeight: CGFloat = 32
  /// 调用方通过 `applyScaledTitleFont` 显式下发过字体后，trait/入窗回调不再用默认
  /// 未封顶样式覆盖它（由调用方自己的字号变化监听负责重算）。
  private var hasExplicitTitleFont = false

  /// 应用内界面字号 × Dynamic Type，并封顶到顶栏可完整容纳的 22pt。
  static func scaledTitleFont(
    size: CGFloat,
    weight: UIFont.Weight = .medium,
    textStyle: UIFont.TextStyle = .footnote
  ) -> UIFont {
    let base = UIFont.systemFont(
      ofSize: max(size * TiebaTypography.uiScale(), 1), weight: weight)
    return UIFontMetrics(forTextStyle: textStyle).scaledFont(
      for: base, maximumPointSize: maximumTitlePointSize)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    installStyle()
  }

  override init(items: [Any]?) {
    super.init(items: items)
    installStyle()
  }

  convenience init(scaledTitles: [String]) {
    self.init(items: scaledTitles)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func installStyle() {
    applyScaledTitleStyle()
    guard styleRegistration == nil else { return }
    styleRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (control: TiebaScaledSegmentedControl, _: UITraitCollection) in
      control.applyScaledTitleStyle()
    }
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    // 入窗前 trait 可能是默认档：挂窗后按当前实际字号重刷一次。
    applyScaledTitleStyle()
  }

  /// 显式指定标题字体（调用方通常传 `scaledTitleFont(size:weight:)` 或已封顶字体）。
  func applyScaledTitleFont(_ font: UIFont) {
    hasExplicitTitleFont = true
    applyTitleFont(font)
  }

  private func applyTitleFont(_ font: UIFont) {
    let attributes: [NSAttributedString.Key: Any] = [.font: font]
    setTitleTextAttributes(attributes, for: .normal)
    setTitleTextAttributes(attributes, for: .selected)
    scaledHeight = max(32, ceil(font.lineHeight) + 16)
    invalidateIntrinsicContentSize()
    setNeedsLayout()
    superview?.setNeedsLayout()
  }

  private func applyScaledTitleStyle() {
    guard !hasExplicitTitleFont else { return }
    applyTitleFont(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.footnote, weight: .medium))
  }

  override var intrinsicContentSize: CGSize {
    let base = super.intrinsicContentSize
    return CGSize(width: base.width, height: max(base.height, scaledHeight))
  }

  override func sizeThatFits(_ size: CGSize) -> CGSize {
    let base = super.sizeThatFits(size)
    return CGSize(width: base.width, height: max(base.height, scaledHeight))
  }
}
