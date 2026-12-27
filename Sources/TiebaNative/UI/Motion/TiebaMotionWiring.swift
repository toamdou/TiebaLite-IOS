// TiebaMotionWiring —— M-B 页面接线的共用手脚（不新增动效，只合并判据）
//
// 📚 分工：M-A 的 TiebaDecorationAnimationGate 只维护「滚动忙不忙」这一个状态，
//    Wire 层负责把它接到具体页面的三个位置：
//     1) 驱动：主列表的甩动判定（TiebaKindListView）→ setFlinging / updateScrollGate；
//     2) 读取：装饰动效播放前问 allowsDecorativeMotion（= 滚动不忙 && Reduce Motion 关闭）；
//     3) 通知：闸门状态变化时，已经在播的装饰动画（骨架 shimmer 等）要能**停下**，
//        所以这里发一条通知，在屏装饰视图自己去重新评估——不然闸门落下时动画还在跑。
//
// 硬约束（M-A 铁律）：本文件只做布尔判据与通知，不持有任何视图、不创建动画。
import UIKit

@MainActor
enum TiebaMotionWiring {
  /// 装饰动效是否允许播放：滚动不忙 && 用户没开「减弱动态效果」。
  /// 是 TiebaDecorationAnimationGate.shouldPlayDecorative 的转发（不要自己拼两个条件）。
  static var allowsDecorativeMotion: Bool {
    TiebaDecorationAnimationGate.shouldPlayDecorative
  }

  /// 按压反馈是否走弹簧：高速甩动期按钮跟手反馈没有价值，直接落终值。
  /// （Reduce Motion 由 TiebaLiquidAnimation.press 自己判，这里只叠加滚动判据。）
  static var isPressFeedbackAnimated: Bool {
    !TiebaDecorationAnimationGate.isFlinging
  }

  /// 闸门状态变化通知：在屏的装饰动画持有者（shimmer 等）收到后重新评估是否继续跑。
  static let decorationGateDidChange = Notification.Name(
    "TiebaMotionWiring.decorationGateDidChange"
  )

  // MARK: - 驱动（主列表调用）

  /// 列表自己的甩动判定变化时同步闸门；只有真变化才发通知（避免每帧 post）。
  static func setFlinging(_ flinging: Bool) {
    let wasFlinging = TiebaDecorationAnimationGate.isFlinging
    TiebaDecorationAnimationGate.setFlinging(flinging)
    guard wasFlinging != TiebaDecorationAnimationGate.isFlinging else { return }
    NotificationCenter.default.post(name: decorationGateDidChange, object: nil)
  }

  /// 已有拖动/减速 + 瞬时速度值时的口子（TiebaKindListView 的 updateScrollGate 复用）。
  static func updateScrollGate(isDragging: Bool, isDecelerating: Bool, velocityY: CGFloat,
                               viewport: UIScrollView? = nil) {
    let fast = (isDragging || isDecelerating) && abs(velocityY) >= TiebaDecorationAnimationGate.flingVelocityThreshold
    if let viewport {
      TiebaGIFVisibilityCenter.shared.noteScrollActivity(in: viewport, isFast: fast)
    } else {
      TiebaGIFVisibilityCenter.shared.updateMovingViewports()
    }
    let wasFlinging = TiebaDecorationAnimationGate.isFlinging
    TiebaDecorationAnimationGate.update(
      isDragging: isDragging,
      isDecelerating: isDecelerating,
      velocityY: velocityY
    )
    guard wasFlinging != TiebaDecorationAnimationGate.isFlinging else { return }
    NotificationCenter.default.post(name: decorationGateDidChange, object: nil)
  }

  /// 列表离窗（被 push 的页面盖住 / 整页销毁）：复位闸门，别把别的页面的装饰一起关掉。
  static func resetDecorationGate() {
    let wasFlinging = TiebaDecorationAnimationGate.isFlinging
    TiebaDecorationAnimationGate.reset()
    guard wasFlinging else { return }
    NotificationCenter.default.post(name: decorationGateDidChange, object: nil)
  }

  // MARK: - 按压反馈收尾

  /// 复用/离屏前的按压复位：清掉 TiebaLiquidAnimation 的弹簧并回正 layer.transform。
  /// 触点被列表回收时不一定能收到 touchCancel，不复位的话复用行会停在 0.97 的缩态。
  static func resetPressFeedback(_ view: UIView) {
    let layer = view.layer
    guard layer.animationKeys()?.isEmpty == false || !CATransform3DIsIdentity(layer.transform) else {
      return
    }
    layer.removeAnimation(forKey: "tieba.liquid.press")
    layer.transform = CATransform3DIdentity
  }
}
