// TiebaAnimatedImageSourceStore —— 跨播放器共享 AnimatedImageSource 的小缓存。
//
// 性能审计 §5.1：Nuke 的 AnimatedImageFramePool 以 AnimatedImageSource 的**对象身份**作为
// 帧表键（AnimatedImageFrameKey.source = ObjectIdentifier(source)）。每个播放器各自
// `AnimatedImageSource(data:)` 会导致同一条 GIF 在信息流 / 楼中楼 / 图片浏览器之间无法复用
// 解码帧。这里按「稳定资源身份 + 内容指纹」缓存同一个 source 实例：
//   · 同 identity 同字节 → 命中同一个对象，Nuke 帧池跨播放器复用；
//   · 同 identity 不同字节（资源内容更新）→ 指纹不同，不会误用旧 source；
//   · 哈希与解析都在非主线程完成；并发请求同一键合并到同一个在途解析任务；
//   · 容量有界（默认 12，审计建议 8～16），LRU 淘汰；内存告警时清空。
// 播放器仍各自创建 AnimatedImagePlayer，播放进度互相独立；source 只共享元数据与原始字节。
import Foundation
import Nuke

actor TiebaAnimatedImageSourceStore {
  static let shared = TiebaAnimatedImageSourceStore()
  /// 有界容量（8～16 之间，取 12）。
  static let defaultCapacity = 12

  typealias ResourceKey = TiebaAnimationResourceKey

  private struct Entry {
    let source: AnimatedImageSource
    let byteCount: Int
    var lastAccess: UInt64
  }

  private struct InFlight {
    let id: UInt64
    let task: Task<AnimatedImageSource?, Never>
  }

  private let capacity: Int
  private(set) var retainedBytes = 0
  private var entries: [ResourceKey: Entry] = [:]
  private var inFlight: [ResourceKey: InFlight] = [:]
  private var accessCounter: UInt64 = 0
  private var loadCounter: UInt64 = 0
  /// 清空缓存时递增；在途解析完成时若 epoch 已变则不再回写（避免内存告警后旧任务把缓存重新灌满）。
  private var epoch: UInt64 = 0

  init(capacity: Int = TiebaAnimatedImageSourceStore.defaultCapacity) {
    self.capacity = max(1, capacity)
  }

  /// 取得（或创建）共享动画源。哈希与 ImageIO 解析都在非主线程。
  ///
  /// - Parameters:
  ///   - data: 原始图片字节（调用方已用 "GIF8" 魔数筛过 GIF，但这里仍以 AnimatedImageSource 的解析结果为准）。
  ///   - identity: 稳定资源身份（如 URL 字符串）；与内容指纹一起组成键，缺省时只按内容共享。
  func source(for data: Data, identity: String?) async -> AnimatedImageSource? {
    guard !Task.isCancelled else { return nil }
    let startEpoch = epoch
    // Data 是写时复制值。字典按完整内容校验相等性，同一缓冲区无需重复计算全量摘要。
    let key = ResourceKey(identity: identity ?? "", bytes: data)
    let start = ProcessInfo.processInfo.systemUptime
    defer {
      TiebaPerformanceMetrics.shared.record("gif.source.prepare",
        duration: ProcessInfo.processInfo.systemUptime - start,
        dimensions: ["retainedBytes": String(retainedBytes)])
    }

    if var entry = entries[key] {
      accessCounter &+= 1
      TiebaPerformanceMetrics.shared.increment("gif.source.hit")
      entry.lastAccess = accessCounter
      entries[key] = entry
      return entry.source
    }

    if let pending = inFlight[key] {
      TiebaPerformanceMetrics.shared.increment("gif.source.join")
      return await pending.task.value
    }

    TiebaPerformanceMetrics.shared.increment("gif.source.create")
    let startLoadID = nextLoadID()
    let task = Task.detached(priority: .userInitiated) {
      AnimatedImageSource(data: data)
    }
    inFlight[key] = InFlight(id: startLoadID, task: task)
    let source = await task.value

    // 期间可能被 clear()：只有仍是自己登记的那次在途任务才移除标记。
    if inFlight[key]?.id == startLoadID {
      inFlight[key] = nil
    }
    guard epoch == startEpoch else { return source }
    if let source, data.count <= byteLimit {
      accessCounter &+= 1
      retainedBytes += data.count
      entries[key] = Entry(source: source, byteCount: data.count, lastAccess: accessCounter)
      trimToCapacity()
    }
    return source
  }

  /// 内存告警/账号无关的进程级释放：清空全部缓存源（在途任务不取消，但完成后不回写）。
  func clear() {
    epoch &+= 1
    entries.removeAll(keepingCapacity: false)
    retainedBytes = 0
    inFlight.removeAll(keepingCapacity: false)
  }

  /// 当前缓存条目数（调试/测试用）。
  var cachedSourceCount: Int { entries.count }

  private func nextLoadID() -> UInt64 {
    loadCounter &+= 1
    return loadCounter
  }

  private var byteLimit: Int { TiebaPerformanceCenter.currentSnapshot().budget.gifFrameBytes / 2 }

  func trimToCapacity() {
    let limit = byteLimit
    while entries.count > capacity || retainedBytes > limit {
      guard let victim = entries.min(by: { $0.value.lastAccess < $1.value.lastAccess }) else { break }
      retainedBytes -= victim.value.byteCount
      entries[victim.key] = nil
    }
  }

  /// 从任意线程请求清空共享源缓存（内存告警等同步路径用）。
  nonisolated static func clearSharedCache() {
    Task(priority: .utility) {
      await TiebaAnimatedImageSourceStore.shared.clear()
    }
  }
}
