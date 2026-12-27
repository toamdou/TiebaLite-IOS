import UIKit

/// 只改变表现层亮度，首帧文字可读，点击区域和复用时的模型值始终不变。
@MainActor
enum TiebaEntrance {
  nonisolated static let animationKey = "tieba.entrance"
  private static let active = NSHashTable<UIView>.weakObjects()
  private static let observers = (TiebaDecorationAnimationGate.visibilityNotifications + [
    UIAccessibility.voiceOverStatusDidChangeNotification
  ]).map { name in
    NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated {
        for view in TiebaEntrance.active.allObjects { TiebaEntrance.cancel(on: view) }
      }
    }
  }

  static func play(on view: UIView, index _: Int = 0) {
    cancel(on: view)
    guard view.window != nil, UIView.areAnimationsEnabled,
          UIApplication.shared.applicationState == .active,
          TiebaMotionWiring.allowsDecorativeMotion, !UIAccessibility.isVoiceOverRunning else { return }
    _ = observers
    active.add(view)
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = view.layer.opacity * 0.9
    fade.toValue = view.layer.opacity
    fade.duration = TiebaReduceMotion.fadeDuration
    fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
    view.layer.add(fade, forKey: animationKey)
  }

  static func cancel(on view: UIView) {
    view.layer.removeAnimation(forKey: animationKey)
    active.remove(view)
  }
}
