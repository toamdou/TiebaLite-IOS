// 轻量单击判定逻辑（Foundation + CoreGraphics，可单测）。
//
// 约定：按下到抬手不超过 maximumDuration、位移不超过 maximumDistance 才算单击；
// 超时/超距/取消都作废。识别器只把触摸事件转给本结构，不参与 UIKit 目标动作。
import CoreGraphics
import Foundation

struct TiebaQuickTapPolicy: Equatable {
  enum Outcome: Equatable {
    /// 保持现状（继续等待抬手）。
    case pending
    /// 单击成立。
    case fire
    /// 本次触摸不再可能成立。
    case fail
  }

  /// 按下时长上限（秒）。超过即作废（与旧识别器 0.15s 上限一致）。
  var maximumDuration: TimeInterval = 0.15
  /// 允许的最大位移（点）。
  var maximumDistance: CGFloat = 10

  private(set) var isTracking = false
  private var startTime: TimeInterval = 0
  private var origin: CGPoint = .zero

  mutating func began(at point: CGPoint, time: TimeInterval) -> Outcome {
    isTracking = true
    origin = point
    startTime = time
    return .pending
  }

  mutating func moved(to point: CGPoint) -> Outcome {
    guard isTracking else { return .pending }
    guard Self.distance(from: origin, to: point) <= maximumDistance else {
      isTracking = false
      return .fail
    }
    return .pending
  }

  mutating func ended(at point: CGPoint, time: TimeInterval) -> Outcome {
    guard isTracking else { return .fail }
    isTracking = false
    let elapsed = time - startTime
    guard elapsed >= 0, elapsed <= maximumDuration,
      Self.distance(from: origin, to: point) <= maximumDistance
    else { return .fail }
    return .fire
  }

  mutating func cancelled() -> Outcome {
    guard isTracking else { return .pending }
    isTracking = false
    return .fail
  }

  mutating func reset() {
    isTracking = false
  }

  private static func distance(from origin: CGPoint, to point: CGPoint) -> CGFloat {
    hypot(point.x - origin.x, point.y - origin.y)
  }
}
