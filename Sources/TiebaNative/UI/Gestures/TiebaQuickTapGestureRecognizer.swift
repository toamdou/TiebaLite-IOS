// 大图查看器专用的轻量单击识别器。
//
// 为什么不用裸 UITapGestureRecognizer：按住超过时长后抬手仍会算 tap，长按菜单弹出
// 时 chrome 会闪一下；这里用 TiebaQuickTapPolicy（≤0.15s、位移 ≤10pt）作废长按。
// 双击缩放仍由框架 doubleTapGesture 承担，调用方用 require(toFail:) 让它先等本件；
// 本件不吞触摸（cancelsTouchesInView = false）、允许与滚动/缩放/翻页同时识别，
// 且不可阻止或被其它识别器阻止，避免抢走滚动/缩放手势。
import UIKit

@MainActor
final class TiebaQuickTapGestureRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
  /// 单击成立回调（主线程）。
  var onTap: (() -> Void)?

  private var policy = TiebaQuickTapPolicy()

  override init(target: Any?, action: Selector?) {
    super.init(target: target, action: action)
    cancelsTouchesInView = false
    delaysTouchesBegan = false
    delaysTouchesEnded = false
    delegate = self
  }

  override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
    false
  }

  override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
    false
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    true
  }

  override func reset() {
    super.reset()
    policy.reset()
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesBegan(touches, with: event)
    guard let touch = touches.first else { return }
    // 第二根手指落下按多指手势处理，本次不作单击。
    if policy.isTracking || touches.count > 1 {
      policy.reset()
      state = .failed
      return
    }
    _ = policy.began(at: touch.location(in: view), time: touch.timestamp)
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesMoved(touches, with: event)
    guard let touch = touches.first, policy.isTracking else { return }
    if policy.moved(to: touch.location(in: view)) == .fail {
      state = .failed
    }
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesEnded(touches, with: event)
    guard let touch = touches.first else {
      state = .failed
      return
    }
    let outcome = policy.ended(at: touch.location(in: view), time: touch.timestamp)
    if outcome == .fire, state == .possible {
      state = .recognized
      onTap?()
    } else {
      state = .failed
    }
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesCancelled(touches, with: event)
    _ = policy.cancelled()
    state = .failed
  }
}
