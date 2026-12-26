// TiebaWebProgressBarView —— 内置网页顶部细进度条（2pt 实线，真实 progress 驱动）。
//
// 规格（2026-12）：顶部细线、progress 真实（WKWebView.estimatedProgress）、
// 完成淡出、不遮挡页面内容/不抢触摸。轨道与填充都是单层纯色（无渐变/阴影/材质）。
import UIKit

final class TiebaWebProgressBarView: UIView {
  static let lineHeight: CGFloat = TiebaDesignSystem.Space.xxs

  private let fillView = UIView()
  private var progress: CGFloat = 0
  private var trackColor: UIColor = UIColor.label.withAlphaComponent(0.08)
  private var fillColor: UIColor = .systemBlue
  /// reveal / reset / 淡出完成校验令牌：新一轮加载开始后，上一轮迟到的淡出回调失效。
  private var generation = 0

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    backgroundColor = trackColor
    clipsToBounds = true
    fillView.isUserInteractionEnabled = false
    addSubview(fillView)
    isHidden = true
    alpha = 0
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme(_ theme: TiebaChromeTheme) {
    let separator = theme.separatorColor
    trackColor = UIColor { traits in
      // 增强对比档提高轨道可见度（仍为中性色，不抢页面内容）。
      let alpha: CGFloat = traits.accessibilityContrast == .high ? 0.7 : 0.4
      return separator.resolvedColor(with: traits).withAlphaComponent(alpha)
    }
    fillColor = theme.tint
    backgroundColor = trackColor
    fillView.backgroundColor = fillColor
  }

  /// 写入真实进度（0…1），不隐式动画、不自动显示/隐藏（由控制器控制生命周期）。
  func setProgress(_ value: CGFloat) {
    let clamped = min(max(value.isFinite ? value : 0, 0), 1)
    guard abs(clamped - progress) > 0.0005 else { return }
    progress = clamped
    layoutFill()
  }

  /// 显示进度条（从当前真实进度继续，不重置成 0 以免闪一下）。
  func reveal() {
    generation += 1
    layer.removeAllAnimations()
    fillView.layer.removeAllAnimations()
    isHidden = false
    alpha = 1
    layoutFill()
  }

  /// 加载结束：保持当前进度淡出（Reduce Motion 直接在控制器侧传 false 立即收尾）。
  func finish(animated: Bool) {
    guard !isHidden else {
      reset()
      return
    }
    guard animated else {
      reset()
      return
    }
    let token = generation
    UIView.animate(
      withDuration: TiebaAnimationDuration.fastFade,
      delay: 0,
      options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut],
      animations: { [weak self] in
        self?.alpha = 0
      },
      completion: { [weak self] _ in
        guard let self, token == self.generation else { return }
        self.reset()
      }
    )
  }

  /// 立即复位（离屏/失败/Reduce Motion 终态）。
  func reset() {
    generation += 1
    layer.removeAllAnimations()
    fillView.layer.removeAllAnimations()
    progress = 0
    alpha = 0
    isHidden = true
    fillView.frame = .zero
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    layoutFill()
  }

  private func layoutFill() {
    let width = bounds.width * progress
    let target = CGRect(
      x: 0,
      y: 0,
      width: max(width.isFinite ? width : 0, 0),
      height: bounds.height
    )
    if fillView.frame != target {
      fillView.frame = target
    }
  }
}
