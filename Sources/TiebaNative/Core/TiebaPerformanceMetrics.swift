// TiebaLite — 自研性能埋点 / 时间线 / MetricKit 接入（Release 安全、无 PII）
//
// 性能审计 §14：统一 OSSignposter 分类、点击→首屏时间线事件、计数器、分位数统计，
// 以及 URLSessionTaskMetrics 与 MetricKit 的真实数据摄入。不记录 URL、账号或内容文本，
// 只看分类、计数与耗时；没有真实调用点时不会伪造任何指标。
import Foundation
import MetricKit
import UIKit
import os

public enum TiebaPerformanceCategory: String, Sendable {
  case app, route, network, decode, layout, image, prefetch, list, memory, energy, scroll
}

public struct TiebaPerformanceSample: Sendable, Equatable {
  public let event: String
  public let at: TimeInterval
  public let duration: TimeInterval?
  public let dimensions: [String: String]

  public init(
    event: String,
    at: TimeInterval = ProcessInfo.processInfo.systemUptime,
    duration: TimeInterval? = nil,
    dimensions: [String: String] = [:]
  ) {
    self.event = event
    self.at = at
    self.duration = duration
    self.dimensions = dimensions
  }
}

public struct TiebaPerformanceSnapshot: Sendable {
  public let events: [TiebaPerformanceSample]
  public let counters: [String: Double]
  public let networkTransferCount: Int
}

/// 线程安全的轻量性能中心：固定容量环形缓冲 + 计数器 + OSSignposter。
/// 所有事件都是调用方显式上报的真实事件；分位数只基于已记录的 duration 样本。
public final class TiebaPerformanceMetrics: @unchecked Sendable {
  public static let shared = TiebaPerformanceMetrics()

  private static let maxEvents = 2048
  private let signposter = OSSignposter(subsystem: "com.tiebalite.app", category: "perf")
  private let lock = NSLock()
  private var events: [TiebaPerformanceSample] = []
  private var writeIndex = 0
  private var counters: [String: Double] = [:]
  private var networkTransferCount = 0
  private var metricSubscriber: TiebaMetricSubscriber?
  private var windows = TiebaMetricWindows()
  var deviceWindows: TiebaMetricWindows { lock.withLock { windows } }
  fileprivate func ingest(_ window: TiebaMetricWindows.Window) {
    lock.withLock { windows.insert(window) }
  }

  private init() {}

  // MARK: - Signpost

  /// 零分配 phrase 的点事件（category 由 StaticString 编译期常量表达）。
  public func signpost(
    _ name: StaticString,
    id: OSSignpostID = .exclusive,
    _ value: StaticString? = nil
  ) {
    signposter.emitEvent(name, id: id)
    _ = value
  }

  /// 同步区间埋点：进入与退出都带同一个 signpost id，可直接被 Instruments/Time Profiler 聚合并对照。
  public func measure<T>(
    _ name: StaticString,
    id: OSSignpostID = .exclusive,
    _ body: () throws -> T
  ) rethrows -> T {
    let state = signposter.beginInterval(name, id: id)
    defer { signposter.endInterval(name, state) }
    return try body()
  }

  /// 异步区间埋点。
  public func measure<T>(
    _ name: StaticString,
    id: OSSignpostID = .exclusive,
    _ body: () async throws -> T
  ) async rethrows -> T {
    let state = signposter.beginInterval(name, id: id)
    defer { signposter.endInterval(name, state) }
    return try await body()
  }

  // MARK: - 时间线与计数器

  /// 记录一次真实时间线事件（例如 route.start / cache.read / first.content）。
  public func record(
    _ event: String,
    duration: TimeInterval? = nil,
    dimensions: [String: String] = [:]
  ) {
    let sample = TiebaPerformanceSample(event: event, duration: duration, dimensions: dimensions)
    lock.lock()
    if events.count < Self.maxEvents {
      events.append(sample)
      writeIndex = events.count % Self.maxEvents
    } else {
      events[writeIndex] = sample
      writeIndex = (writeIndex + 1) % Self.maxEvents
    }
    lock.unlock()
  }

  /// 累加计数器（image.mem_hit / row.rebuild / memory.warning 等）。
  public func increment(_ counter: String, by delta: Double = 1) {
    guard delta.isFinite else { return }
    lock.lock()
    counters[counter, default: 0] += delta
    lock.unlock()
  }

  public func snapshot() -> TiebaPerformanceSnapshot {
    lock.lock()
    defer { lock.unlock() }
    let ordered: [TiebaPerformanceSample]
    if events.count < Self.maxEvents {
      ordered = events
    } else {
      ordered = Array(events[writeIndex...]) + Array(events[..<writeIndex])
    }
    return TiebaPerformanceSnapshot(
      events: ordered,
      counters: counters,
      networkTransferCount: networkTransferCount
    )
  }

  /// 从已记录的 duration 样本计算分位数（0...100）；无样本返回 nil。
  public func percentile(_ p: Double, of event: String) -> TimeInterval? {
    guard p.isFinite else { return nil }
    let clamped = min(max(p, 0), 100)
    let snapshot = lock.withLock { events }
    let samples = snapshot.compactMap { $0.event == event ? $0.duration : nil }
    let durations = samples.filter { $0.isFinite && $0 >= 0 }.sorted()
    guard !durations.isEmpty else { return nil }
    if durations.count == 1 { return durations[0] }
    let position = (clamped / 100.0) * Double(durations.count - 1)
    let lower = Int(position.rounded(.down))
    let upper = min(lower + 1, durations.count - 1)
    let weight = position - Double(lower)
    return durations[lower] * (1 - weight) + durations[upper] * weight
  }

  // MARK: - URLSessionTaskMetrics / MetricKit

  /// 网络层摄入单次传输的分段耗时（秒），不传 URL / 头部 / 账号信息。
  public func recordNetworkTransfer(
    dns: TimeInterval? = nil,
    connection: TimeInterval? = nil,
    tls: TimeInterval? = nil,
    ttfb: TimeInterval? = nil,
    download: TimeInterval? = nil,
    cellCondition: String? = nil,
    elapsed: TimeInterval? = nil
  ) {
    var dimensions: [String: String] = [:]
    if let cellCondition { dimensions["cell"] = cellCondition }
    // TLS 与连接建立可能重叠。未取得完整时间戳时只记录事件与可用分段。
    record("network.transfer", duration: elapsed, dimensions: dimensions)
    if let dns { increment("network.dns", by: dns) }
    if let connection { increment("network.connection", by: connection) }
    if let tls { increment("network.tls", by: tls) }
    if let ttfb { increment("network.ttfb", by: ttfb) }
    if let download { increment("network.download", by: download) }
    lock.lock()
    networkTransferCount += 1
    lock.unlock()
  }

  /// 在 AppBootstrap 启动段注册 MetricKit 订阅；重复调用幂等。
  public func installMetricSubscriber() {
    guard #available(iOS 14.0, *) else { return }
    lock.lock()
    guard metricSubscriber == nil else { lock.unlock(); return }
    let subscriber = TiebaMetricSubscriber(metrics: self)
    metricSubscriber = subscriber
    lock.unlock()
    MXMetricManager.shared.add(subscriber)
  }
}

/// 保留独立统计窗口，不跨窗口累加峰值或比率。
@available(iOS 14.0, *)
public final class TiebaMetricSubscriber: NSObject, MXMetricManagerSubscriber {
  private weak var metrics: TiebaPerformanceMetrics?

  init(metrics: TiebaPerformanceMetrics) {
    self.metrics = metrics
    super.init()
  }

  public func didReceive(_ payloads: [MXMetricPayload]) {
    for payload in payloads {
      let hitch = payload.animationMetrics?.scrollHitchTimeRatio
      metrics?.ingest(.init(start: payload.timeStampBegin, end: payload.timeStampEnd,
        version: payload.latestApplicationVersion, mixedVersions: payload.includesMultipleApplicationVersions,
        cpuSeconds: payload.cpuMetrics?.cumulativeCPUTime.converted(to: .seconds).value,
        gpuSeconds: payload.gpuMetrics?.cumulativeGPUTime.converted(to: .seconds).value,
        peakBytes: payload.memoryMetrics?.peakMemoryUsage.converted(to: .bytes).value,
        hitchRatio: hitch?.value, hitchUnit: hitch?.unit.symbol))
    }
  }

  public func didReceive(_ payloads: [MXDiagnosticPayload]) {
    for payload in payloads {
      metrics?.increment("mk.hangs", by: Double(payload.hangDiagnostics?.count ?? 0))
      metrics?.increment("mk.crashes", by: Double(payload.crashDiagnostics?.count ?? 0))
    }
  }
}


// 不携带账号、路由参数或请求内容。每个逻辑动作只允许一个终态。
nonisolated final class TiebaLoadTrace: Sendable {
  @TaskLocal static var current: TiebaLoadTrace?
  let id = UUID().uuidString
  private let route: String
  private let start = ProcessInfo.processInfo.systemUptime
  private let ended = TiebaMutex(false)
  var active: Bool { ended.withLock { !$0 } }

  init(_ route: String) {
    self.route = route
    mark("routeStart")
  }

  func mark(_ stage: String, fields: [String: String] = [:]) {
    ended.withLock { done in
      guard !done else { return }
      emit(stage, fields)
    }
  }

  private func emit(_ stage: String, _ fields: [String: String]) {
    var values = fields
    values["action"] = id
    values["route"] = route
    TiebaPerformanceMetrics.shared.record("load." + stage,
      duration: ProcessInfo.processInfo.systemUptime - start, dimensions: values)
  }

  func finish(_ result: String) {
    let first = ended.withLock { done in
      guard !done else { return false }
      done = true
      return true
    }
    if first { emit("end", ["result": result]) }
  }

  deinit { finish("cancelled") }

  @MainActor private static let pending = NSMapTable<UIViewController, TiebaLoadTrace>.weakToStrongObjects()

  @MainActor static func beginNavigation(_ controller: UIViewController, name: String) {
    pending.setObject(TiebaLoadTrace(name), forKey: controller)
  }

  @MainActor static func run(_ route: String, owner: UIViewController,
    continuingBootstrap: Bool = false,
    operation: @escaping @MainActor @Sendable () async -> Void) -> Task<Void, Never> {
    let parent = current
    let inherited = continuingBootstrap && parent?.active == true ? parent : nil
    let trace = pending.object(forKey: owner) ?? inherited ?? TiebaLoadTrace(route)
    if let parent, parent !== trace, parent.active {
      trace.mark("parent", fields: ["parent": parent.id])
    }
    pending.removeObject(forKey: owner)
    return Task { @MainActor in
      await $current.withValue(trace) {
        await operation()
        if Task.isCancelled { trace.finish("cancelled") }
      }
    }
  }
}
