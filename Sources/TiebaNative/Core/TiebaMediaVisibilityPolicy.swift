// TiebaMediaVisibilityPolicy —— GIF/媒体可见性阈值与滞回策略（纯逻辑，Foundation/CoreGraphics，可单测）。
//
// 目标（性能审计 §5.3）：不再用宽松的“与窗口相交”决定播放，而是按媒体视图真实可见比例调度：
//   · 0%（< 1% 视为不可见）→ 停止并释放播放器/帧，保留静态首帧；
//   · 1%～20%            → 只保留静态帧；
//   · 20%～50%           → 准备（暂停/预加载源，不新建解码器、不触发帧解码）；
//   · 超过 50%           → 允许播放。
//
// 滞回（避免边缘反复启停）：
//   · 非播放态 → 播放：必须严格大于 startThreshold（0.5）；
//   · 播放态 → 暂停：低于 pauseThreshold（0.2）才退出播放，0.2～0.5 之间维持播放；
//   · 释放：比例归零（或低于 minimumVisibleFraction 的无效细条）才释放。
import CoreGraphics
import Foundation

struct TiebaMediaVisibilityPolicy: Equatable, Sendable {
  enum Action: Equatable, Sendable {
    /// 0%：停播并释放播放器/帧；静态图仍由调用方保留。
    case release
    /// 1%～20%：只保留静态帧（不保留解码中的帧窗口）。
    case staticOnly
    /// 20%～50%：准备（源已就绪，保持暂停，不触发帧解码）。
    case prepare
    /// > 50%：允许播放（仍受全局暂停闸门/前后台/滚动状态约束）。
    case play
  }

  /// 0% 释放阈值（约 0；实际另以 minimumVisibleFraction 过滤无意义的亚像素细条）。
  static let releaseThreshold: CGFloat = 0
  /// 1%：低于该比例视为不可见，避免 0.1% 细条也保留解码资源。
  static let minimumVisibleFraction: CGFloat = 0.01
  /// 20%：静态帧 / 准备的分界；也是“播放中降级暂停”的滞回下界。
  static let staticOnlyUpperBound: CGFloat = 0.2
  /// 50%：启动播放阈值（严格大于）。
  static let startThreshold: CGFloat = 0.5
  /// 播放态维持阈值：低于该值才从播放降级（与 startThreshold 分离形成滞回）。
  static let pauseThreshold: CGFloat = 0.2

  /// 根据真实可见比例与上一次动作计算下一次动作。
  ///
  /// - Parameters:
  ///   - visibleFraction: 图像视图被祖先/窗口裁剪后的真实可见比例，0...1。
  ///   - previous: 上一次结算出的动作（用于滞回）。
  static func action(
    for visibleFraction: CGFloat,
    previous: Action
  ) -> Action {
    let fraction: CGFloat
    if visibleFraction.isFinite {
      fraction = min(max(visibleFraction, 0), 1)
    } else {
      fraction = 0
    }
    if fraction <= releaseThreshold || fraction < minimumVisibleFraction {
      return .release
    }
    // 已在播放：只要没跌破 pauseThreshold 就维持播放，即使落在 0.2～0.5 的“准备区”。
    if previous == .play, fraction >= pauseThreshold {
      return .play
    }
    if fraction < staticOnlyUpperBound {
      return .staticOnly
    }
    // 从非播放态进入播放必须跨过 0.5（严格大于），避免在阈值边缘反复启停。
    if fraction > startThreshold {
      return .play
    }
    return .prepare
  }
}
