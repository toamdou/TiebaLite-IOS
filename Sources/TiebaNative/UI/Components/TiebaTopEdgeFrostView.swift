// 页面顶部「透明 + 轻微模糊」边缘层：系统 ultraThin 材质 + 底部渐隐 mask。
//
// 用于自绘顶栏（动态页悬浮分段）、帖子页/吧页导航栏背后滚动内容：
// 内容从下方滚过时只被柔和磨砂虚化，而不是被一层与页面同色的纯色遮罩盖住。
// 降低透明度开启时退回纯页面底色渐变（保证可读性与无障碍设置一致）。
// 单实例常驻，只在尺寸/主题/状态变化时更新 mask 与兜底色，滚动路径零对象创建。
import UIKit

@MainActor
final class TiebaTopEdgeFrostView: UIView {
  private let effectView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
  private let fallbackView = UIView()
  private let maskLayer = CAGradientLayer()
  private var solidHeight: CGFloat = 0
  private var fallbackColor: UIColor = .systemBackground
  private var reduceTransparency = UIAccessibility.isReduceTransparencyEnabled

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isOpaque = false
    backgroundColor = .clear
    effectView.isUserInteractionEnabled = false
    fallbackView.isUserInteractionEnabled = false
    addSubview(fallbackView)
    addSubview(effectView)
    maskLayer.startPoint = CGPoint(x: 0.5, y: 0)
    maskLayer.endPoint = CGPoint(x: 0.5, y: 1)
    layer.mask = maskLayer
    syncTransparencyMode()
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleReduceTransparencyChange),
      name: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
      object: nil
    )
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  isolated deinit {
    NotificationCenter.default.removeObserver(self)
  }

  @objc private func handleReduceTransparencyChange() {
    syncTransparencyMode()
    updateMask()
  }

  /// 更新几何与兜底底色（主题/浅深切换时调用）。
  /// - Parameters:
  ///   - frame: 顶部覆盖区域（0 起点）。
  ///   - solidHeight: 保持完全遮挡（= 模糊或实色）的高度，通常为安全区顶部（含状态栏/导航栏）。
  ///   - fallbackColor: 降低透明度时的纯色兜底（页面底色）。
  func configure(
    frame: CGRect,
    solidHeight: CGFloat,
    fallbackColor: UIColor,
    traits: UITraitCollection
  ) {
    if self.frame != frame {
      self.frame = frame
    }
    self.solidHeight = max(solidHeight, 0)
    self.fallbackColor = fallbackColor.resolvedColor(with: traits)
    fallbackView.backgroundColor = self.fallbackColor
    let reduce = UIAccessibility.isReduceTransparencyEnabled
    if reduce != reduceTransparency {
      reduceTransparency = reduce
      syncTransparencyMode()
    }
    updateMask()
  }

  private func syncTransparencyMode() {
    let reduce = UIAccessibility.isReduceTransparencyEnabled
    reduceTransparency = reduce
    if reduce {
      effectView.isHidden = true
      fallbackView.isHidden = false
    } else {
      fallbackView.isHidden = true
      effectView.isHidden = false
      if effectView.effect == nil {
        effectView.effect = UIBlurEffect(style: .systemUltraThinMaterial)
      }
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    if effectView.frame != bounds { effectView.frame = bounds }
    if fallbackView.frame != bounds { fallbackView.frame = bounds }
    updateMask()
  }

  private func updateMask() {
    let size = bounds.size
    guard size.width > 0, size.height > 0 else { return }
    let ratio = min(max(solidHeight / size.height, 0), 1)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if maskLayer.frame != bounds { maskLayer.frame = bounds }
    maskLayer.colors = [
      UIColor.black.cgColor,
      UIColor.black.cgColor,
      UIColor.clear.cgColor,
    ]
    maskLayer.locations = [0, NSNumber(value: ratio), 1]
    CATransaction.commit()
  }
}
