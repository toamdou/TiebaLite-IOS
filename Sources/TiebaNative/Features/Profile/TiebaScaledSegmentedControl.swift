// 分段控件：标题字体随 Dynamic Type / 界面字号缩放，同时把 intrinsicContentSize.height
// 抬到字体行高 + 上下留白。系统 UISegmentedControl 标题默认 13pt 不缩放且有固定 32pt
// 高度：大字号档（AX XXL）下文字又与周边 AX 文本极不协调、又会被固定高度裁掉。
// 供消息顶栏、广场、签到榜、浏览记录、粉丝/关注等分段共用。
import UIKit

final class TiebaScaledSegmentedControl: UISegmentedControl {
  private var styleRegistration: UITraitChangeRegistration?
  private var scaledHeight: CGFloat = 32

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

  /// 显式指定标题字体（调用方通常传 `TiebaSimpleText.uiFont(style: .footnote, weight: .medium)`）。
  func applyScaledTitleFont(_ font: UIFont) {
    let attributes: [NSAttributedString.Key: Any] = [.font: font]
    setTitleTextAttributes(attributes, for: .normal)
    setTitleTextAttributes(attributes, for: .selected)
    scaledHeight = max(32, ceil(font.lineHeight) + 16)
    invalidateIntrinsicContentSize()
    setNeedsLayout()
    superview?.setNeedsLayout()
  }

  private func applyScaledTitleStyle() {
    applyScaledTitleFont(TiebaSimpleText.uiFont(style: .footnote, weight: .medium))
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
