// TiebaLite — 热状态分级与滞回策略（Foundation-only，纯逻辑可自检）
//
// 性能审计 §12：把系统的 `ProcessInfo.ThermalState` 与低电量/后台状态映射成统一的
// 分级动作表，并按能力等级限制非用户发起的后台工作；用户主动请求始终放行。
// 进入严重热态需要持续 2s（避免瞬时尖峰误伤），恢复需要持续 10s（避免反复启停）。
import Foundation

/// 统一热状态档（比 ProcessInfo.ThermalState 多一层"动作档"语义）。
public enum TiebaThermalLevel: Int, Comparable, Sendable {
  case nominal = 0
  case fair = 1
  case serious = 2
  case critical = 3

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

  public init(systemState: Int) {
    switch systemState {
    case 2: self = .serious
    case 3: self = .critical
    case 1: self = .fair
    default: self = .nominal
    }
  }
}

/// 每个子系统的动作档：正常 / 收敛 / 限制 / 暂停。
public enum TiebaThermalAction: Int, Comparable, Sendable {
  case normal = 0
  case reduced = 1
  case restricted = 2
  case paused = 3

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct TiebaThermalObservation: Sendable {
  private(set) var active: TiebaThermalLevel
  private var observed: TiebaThermalLevel
  private var since: TimeInterval = 0
  private(set) var deadline: TimeInterval?

  init(initial: TiebaThermalLevel) {
    active = initial
    observed = initial
  }

  mutating func update(_ level: TiebaThermalLevel, at now: TimeInterval) -> TiebaThermalLevel {
    if observed != level {
      observed = level
      since = now
    }
    active = TiebaThermalPolicy.transition(from: active, observed: observed,
      now: now, lastChangeAt: since).level
    let delay = active >= .serious ? TiebaThermalPolicy.recoveryDelay : TiebaThermalPolicy.seriousEngageDelay
    deadline = active == observed ? nil : since + delay
    return active
  }
}

public struct TiebaThermalPolicy: Equatable, Sendable {
  /// 子系统的统一动作表。用户主动发起的请求永远是 .normal。
  public struct Actions: Equatable, Sendable {
    public var userInitiatedRequest: TiebaThermalAction = .normal
    public var imagePrefetch: TiebaThermalAction = .normal
    public var gifPlayback: TiebaThermalAction = .normal
    public var videoAutoplay: TiebaThermalAction = .normal
    public var skeletonShimmer: TiebaThermalAction = .normal
    public var threadPreheat: TiebaThermalAction = .normal
    public var backgroundWork: TiebaThermalAction = .normal
  }

  /// 进入 serious 需要持续的时间（秒），避免瞬时峰值触发全局降级。
  public static let seriousEngageDelay: TimeInterval = 2.0
  /// 从 serious/critical 恢复需要持续的时间（秒），避免反复启停。
  public static let recoveryDelay: TimeInterval = 10.0

  /// 纯时间滞回状态机：返回当前应生效档位与是否发生变化。
  /// - critical 立即生效；serious 需要持续 seriousEngageDelay；
  ///   从严重档回到低档需要持续 recoveryDelay；nominal ↔ fair 直接跟随。
  public static func transition(
    from current: TiebaThermalLevel,
    observed raw: TiebaThermalLevel,
    now: TimeInterval,
    lastChangeAt: TimeInterval
  ) -> (level: TiebaThermalLevel, changed: Bool) {
    let held = now - lastChangeAt
    let target: TiebaThermalLevel
    if raw == .critical {
      target = .critical
    } else if current >= .serious {
      if raw >= current {
        target = raw
      } else if held >= recoveryDelay {
        target = raw
      } else {
        target = current
      }
    } else if raw >= .serious {
      target = held >= seriousEngageDelay ? raw : current
    } else {
      target = raw
    }
    return (target, target != current)
  }

  /// 系统热态 + 低电量 + 后台 → 综合动作档。
  /// 低电量至多把非关键任务降到 .restricted（不暂停用户可见内容），后台额外收敛一档。
  public static func actions(
    for level: TiebaThermalLevel,
    lowPowerMode: Bool = false,
    background: Bool = false
  ) -> Actions {
    let base = min(level.rawValue + (lowPowerMode ? 1 : 0), 3)
    let effective = TiebaThermalLevel(rawValue: base) ?? .critical
    func downgrade(_ action: TiebaThermalAction, by steps: Int) -> TiebaThermalAction {
      TiebaThermalAction(rawValue: min(action.rawValue + steps, 3)) ?? .paused
    }
    let backgroundPenalty = background ? 1 : 0
    switch effective {
    case .nominal:
      return Actions(
        userInitiatedRequest: .normal,
        imagePrefetch: downgrade(.normal, by: backgroundPenalty),
        gifPlayback: downgrade(.normal, by: backgroundPenalty),
        videoAutoplay: downgrade(.normal, by: backgroundPenalty),
        skeletonShimmer: downgrade(.normal, by: backgroundPenalty),
        threadPreheat: downgrade(.normal, by: backgroundPenalty),
        backgroundWork: downgrade(.normal, by: backgroundPenalty)
      )
    case .fair:
      return Actions(
        userInitiatedRequest: .normal,
        imagePrefetch: downgrade(.reduced, by: backgroundPenalty),
        gifPlayback: downgrade(.reduced, by: backgroundPenalty),
        videoAutoplay: downgrade(.reduced, by: backgroundPenalty),
        skeletonShimmer: downgrade(.reduced, by: backgroundPenalty),
        threadPreheat: downgrade(.reduced, by: backgroundPenalty),
        backgroundWork: downgrade(.restricted, by: backgroundPenalty)
      )
    case .serious:
      return Actions(
        userInitiatedRequest: .normal,
        imagePrefetch: downgrade(.restricted, by: backgroundPenalty),
        gifPlayback: downgrade(.restricted, by: backgroundPenalty),
        videoAutoplay: .paused,
        skeletonShimmer: .paused,
        threadPreheat: .paused,
        backgroundWork: .paused
      )
    case .critical:
      return Actions(
        userInitiatedRequest: .normal,
        imagePrefetch: .paused,
        gifPlayback: .paused,
        videoAutoplay: .paused,
        skeletonShimmer: .paused,
        threadPreheat: .paused,
        backgroundWork: .paused
      )
    }
  }
}
