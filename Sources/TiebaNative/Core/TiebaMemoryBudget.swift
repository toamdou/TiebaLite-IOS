// TiebaLite — 动态设备内存预算（Foundation-only，纯逻辑可自检）
//
// 性能审计 §11.2：不再用设备型号硬编码单一内存上限，而是从物理内存 / 核数定档，
// 再按内存压力、热状态、低电量、当前场景、屏幕像素与可见行数做有界收缩。
// 初始档位与审计一致：静态图 32/56/80 MiB、GIF 解码帧 12/20/32 MiB、
// 信息流位图 8/16/24 MiB、原始页缓存 4/6/8 MiB；布局模型成本为动态预算。
import Foundation

public struct TiebaMemoryBudget: Equatable, Sendable {
  public enum Tier: Int, Comparable, Sendable {
    case low = 0
    case mid = 1
    case high = 2

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
  }

  public enum Scene: Equatable, Sendable {
    case list
    case reading
    case photoViewer
    case background
  }

  public let tier: Tier
  /// 静态图片解码位图总预算（字节）。
  public let staticImageBytes: Int
  /// GIF 解码帧窗口总预算（字节）。
  public let gifFrameBytes: Int
  /// 信息流预渲染位图总预算（字节）。
  public let feedBitmapBytes: Int
  /// 原始页响应（protobuf/JSON）L1 总预算（字节）。
  public let rawPageCacheBytes: Int
  /// 行布局模型动态预算（字节）。
  public let layoutModelBytes: Int
  /// 综合收缩系数（1.0 = 基线，越小越激进）。
  public let pressureFactor: Double

  public static func mib(_ value: Int) -> Int { value * 1024 * 1024 }

  /// 设备基线档：3GB 以下或 ≤4 核 = low，3–6GB 或 5–6 核 = mid，否则 high。
  /// 两者取较小档，保证低内存多核设备不会被误判成高配。
  public static func tier(physicalMemoryBytes: Int, processorCount: Int) -> Tier {
    let memoryGiB = Double(max(physicalMemoryBytes, 0)) / (1024.0 * 1024.0 * 1024.0)
    let memoryTier: Tier = memoryGiB < 3.0 ? .low : (memoryGiB < 6.0 ? .mid : .high)
    let cpuTier: Tier = processorCount <= 4 ? .low : (processorCount <= 6 ? .mid : .high)
    return min(memoryTier, cpuTier)
  }

  /// 计算当前生效预算。所有系数都有上下界，不会归零或无限膨胀。
  /// - Parameters:
  ///   - physicalMemoryBytes: ProcessInfo.physicalMemory
  ///   - processorCount: ProcessInfo.activeProcessorCount / processorCount
  ///   - thermal: 当前热档
  ///   - memoryPressure: 是否发生过内存警告/系统压力
  ///   - lowPowerMode: 低电量模式
  ///   - scene: 当前界面场景（阅读/查看器/列表/后台）
  ///   - screenPixels: 屏幕宽 × 高 × scale²（像素）
  ///   - visibleContentCount: 当前可见内容行数（用于行模型预算微调）
  public static func compute(
    physicalMemoryBytes: Int,
    processorCount: Int,
    thermal: TiebaThermalLevel,
    memoryPressure: Bool = false,
    lowPowerMode: Bool = false,
    scene: Scene = .list,
    screenPixels: Int = 0,
    visibleContentCount: Int = 0
  ) -> TiebaMemoryBudget {
    let tier = tier(physicalMemoryBytes: physicalMemoryBytes, processorCount: processorCount)
    var factor = 1.0
    switch thermal {
    case .nominal: break
    case .fair: factor *= 0.9
    case .serious: factor *= 0.7
    case .critical: factor *= 0.5
    }
    if lowPowerMode { factor *= 0.85 }
    if memoryPressure { factor *= 0.7 }
    switch scene {
    case .list: break
    case .reading: factor *= 0.9
    case .photoViewer: factor *= 1.1   // 查看器前台优先，允许略高静态图预算
    case .background: factor *= 0.5
    }
    // 屏幕像素非常大时适度收紧解码位图；小屏不放大。
    if screenPixels > 3_000_000 { factor *= 0.9 }
    factor = min(max(factor, 0.25), 1.1)

    let baseStatic: [Tier: Int] = [.low: mib(32), .mid: mib(56), .high: mib(80)]
    let baseGIF: [Tier: Int] = [.low: mib(12), .mid: mib(20), .high: mib(32)]
    let baseFeed: [Tier: Int] = [.low: mib(8), .mid: mib(16), .high: mib(24)]
    let baseRawPage: [Tier: Int] = [.low: mib(4), .mid: mib(6), .high: mib(8)]
    // 行模型预算随可见行数温和增长（以 12 行为基线，最多 +50%），避免大屏设备过紧。
    let visibleBoost = 1.0 + min(max(Double(visibleContentCount - 12) * 0.015, 0), 0.5)
    let baseLayout = mib(tier == .low ? 12 : (tier == .mid ? 20 : 28))
    let staticBoost = scene == .photoViewer ? 1.15 : 1.0

    return TiebaMemoryBudget(
      tier: tier,
      staticImageBytes: Int((Double(baseStatic[tier]!) * factor * staticBoost).rounded()),
      gifFrameBytes: Int((Double(baseGIF[tier]!) * factor).rounded()),
      feedBitmapBytes: Int((Double(baseFeed[tier]!) * factor).rounded()),
      rawPageCacheBytes: Int((Double(baseRawPage[tier]!) * factor).rounded()),
      layoutModelBytes: Int((Double(baseLayout) * factor * visibleBoost).rounded()),
      pressureFactor: factor
    )
  }
}
