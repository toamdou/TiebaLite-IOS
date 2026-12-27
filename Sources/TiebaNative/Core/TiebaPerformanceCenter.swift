// TiebaLite — 全局性能协调中心（热状态 / 内存预算 / 低电量 / 前后台）
//
// 性能审计 §11–§12：把系统热状态、低电量、内存警告与场景收敛成一份实时快照与
// 统一动作表，供图片/GIF/预取/骨架/视频等子系统按需读取；自身不做重活、不持锁等 I/O。
import Foundation
import UIKit

@MainActor
public final class TiebaPerformanceCenter {
  public static let shared = TiebaPerformanceCenter()
  public static let stateDidChange = Notification.Name("TiebaPerformanceStateDidChange")

  public struct Snapshot: Sendable, Equatable {
    public let thermalLevel: TiebaThermalLevel
    public let actions: TiebaThermalPolicy.Actions
    public let budget: TiebaMemoryBudget
    public let lowPowerMode: Bool
    public let memoryPressure: Bool
    public let memoryWarnings: Int
    public let background: Bool
  }

  /// 启动前的默认快照（全部 nominal），供任何线程只读。
  public nonisolated static let defaultSnapshot: Snapshot = Snapshot(
    thermalLevel: .nominal,
    actions: TiebaThermalPolicy.actions(for: .nominal),
    budget: TiebaMemoryBudget.compute(
      physicalMemoryBytes: Int(ProcessInfo.processInfo.physicalMemory),
      processorCount: max(ProcessInfo.processInfo.activeProcessorCount, 1),
      thermal: .nominal,
      lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
    ),
    lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
    memoryPressure: false,
    memoryWarnings: 0,
    background: false
  )

  /// 非主 actor 可读的实时快照缓存（NSLock 保护；渲染/图片/后台线程只读，主线程写入）。
  private nonisolated static let snapshotLock = NSLock()
  private nonisolated(unsafe) static var cachedSnapshot: Snapshot?

  public nonisolated static func currentSnapshot() -> Snapshot {
    snapshotLock.lock()
    let value = cachedSnapshot
    snapshotLock.unlock()
    return value ?? Self.defaultSnapshot
  }

  private var started = false
  private var observation: TiebaThermalObservation
  private var activeLevel: TiebaThermalLevel { observation.active }
  private var engageWorkItem: DispatchWorkItem?
  private var pressureRelaxToken = UUID()
  private var lowPowerMode = false
  private var memoryPressure = false
  private var memoryWarnings = 0
  private var background = false
  private let readers = NSHashTable<UIViewController>.weakObjects()
  private let viewers = NSHashTable<UIViewController>.weakObjects()
  private let visibleRows = NSMapTable<UIView, NSNumber>.weakToStrongObjects()
  private var screenPixels = 0
  private var visibleCount = 0
  private var refreshQueued = false

  func setScene(_ scene: TiebaMemoryBudget.Scene, owner: UIViewController, visible: Bool) {
    let owners = scene == .photoViewer ? viewers : readers
    if visible { owners.add(owner) } else { owners.remove(owner) }
    refreshContext(window: owner.viewIfLoaded?.window)
  }

  func setVisibleCount(_ count: Int, owner: UIView) {
    let bucket = count <= 12 ? 0 : min(48, ((count + 3) / 4) * 4)
    guard (visibleRows.object(forKey: owner)?.intValue ?? 0) != bucket else { return }
    if bucket == 0 { visibleRows.removeObject(forKey: owner) }
    else { visibleRows.setObject(NSNumber(value: bucket), forKey: owner) }
    refreshContext(window: owner.window)
  }

  func refreshContext(window: UIWindow?) {
    if let screen = window?.windowScene?.screen {
      screenPixels = Int(screen.nativeBounds.width * screen.nativeBounds.height)
    }
    guard !refreshQueued else { return }
    refreshQueued = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.refreshQueued = false
      self.visibleCount = self.visibleRows.keyEnumerator().compactMap { key -> Int? in
        guard let view = key as? UIView, view.window != nil else { return nil }
        return self.visibleRows.object(forKey: view)?.intValue
      }.max() ?? 0
      if self.snapshot != Self.currentSnapshot() { self.postStateChange() }
    }
  }
  private var observers: [NSObjectProtocol] = []

  private init() {
    let initial = TiebaThermalLevel(systemState: ProcessInfo.processInfo.thermalState.rawValue)
    observation = TiebaThermalObservation(initial: initial)
    lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
  }

  public var snapshot: Snapshot {
    Snapshot(
      thermalLevel: activeLevel,
      actions: TiebaThermalPolicy.actions(
        for: activeLevel, lowPowerMode: lowPowerMode, background: background),
      budget: TiebaMemoryBudget.compute(
        physicalMemoryBytes: Int(ProcessInfo.processInfo.physicalMemory),
        processorCount: max(ProcessInfo.processInfo.activeProcessorCount, 1),
        thermal: activeLevel,
        memoryPressure: memoryPressure,
        lowPowerMode: lowPowerMode,
        scene: background ? .background : (viewers.anyObject != nil ? .photoViewer :
          (readers.anyObject != nil ? .reading : .list)),
        screenPixels: screenPixels, visibleContentCount: visibleCount
      ),
      lowPowerMode: lowPowerMode,
      memoryPressure: memoryPressure,
      memoryWarnings: memoryWarnings,
      background: background
    )
  }

  public func start() {
    guard !started else { return }
    started = true
    let center = NotificationCenter.default
    observers.append(
      center.addObserver(
        forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.thermalStateChanged() }
      })
    observers.append(
      center.addObserver(
        forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.powerStateChanged() }
      })
    observers.append(
      center.addObserver(
        forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.setBackground(true) }
      })
    observers.append(
      center.addObserver(
        forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.setBackground(false) }
      })
    thermalStateChanged()
    postStateChange()
  }

  public func noteMemoryWarning() {
    memoryWarnings += 1
    memoryPressure = true
    TiebaPerformanceMetrics.shared.increment("memory.warning")
    TiebaPerformanceMetrics.shared.record("memory.warning")
    // 压力峰值后给一次自愈窗口：10s 后允许预算回升（若热态/低电量未收敛）。
    schedulePressureRelax()
    postStateChange()
  }

  public func setBackground(_ value: Bool) {
    guard background != value else { return }
    background = value
    TiebaPerformanceMetrics.shared.record(value ? "app.background" : "app.active")
    postStateChange()
  }

  private func thermalStateChanged() {
    let now = ProcessInfo.processInfo.systemUptime
    let next = TiebaThermalLevel(systemState: ProcessInfo.processInfo.thermalState.rawValue)
    let previous = activeLevel
    engageWorkItem?.cancel()
    engageWorkItem = nil
    if observation.update(next, at: now) != previous {
      TiebaPerformanceMetrics.shared.record(
        "thermal.change", dimensions: ["level": String(activeLevel.rawValue)])
      TiebaPerformanceMetrics.shared.increment("thermal.level.\(activeLevel.rawValue)")
      postStateChange()
    }
    // 还未达到滞回时间：安排一次延迟结算（只保留最近一个待生效定时器）。
    if let deadline = observation.deadline {
      let work = DispatchWorkItem { [weak self] in
        MainActor.assumeIsolated { self?.thermalStateChanged() }
      }
      engageWorkItem = work
      DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - now), execute: work)
    }
  }

  private func powerStateChanged() {
    let next = ProcessInfo.processInfo.isLowPowerModeEnabled
    guard lowPowerMode != next else { return }
    lowPowerMode = next
    TiebaPerformanceMetrics.shared.record(
      "power.change", dimensions: ["low_power": next ? "1" : "0"])
    postStateChange()
  }

  private func schedulePressureRelax() {
    let token = UUID()
    pressureRelaxToken = token
    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.pressureRelaxToken == token else { return }
        self.memoryPressure = false
        self.postStateChange()
      }
    }
  }

  private func postStateChange() {
    let current = snapshot
    Self.snapshotLock.lock()
    Self.cachedSnapshot = current
    Self.snapshotLock.unlock()
    NotificationCenter.default.post(name: Self.stateDidChange, object: nil)
  }
  // 进程级单例，不实现 deinit：避免 Swift 6 MainActor 隔离下的非主 actor 析构访问。
}


// 按实际网络工作分配共享名额。前台请求只计数，不因投机任务被拒绝。
nonisolated enum TiebaWorkBudget {
  @TaskLocal static var speculative = false
  private struct State {
    var visible = 0
    var active = 0
  }
  private static let state = TiebaMutex(State())

  static var allowsBitmap: Bool {
    let snapshot = TiebaPerformanceCenter.currentSnapshot()
    return !snapshot.background && !snapshot.memoryPressure && snapshot.actions.imagePrefetch < .restricted
  }

  static func foreground(_ delta: Int) {
    state.withLock { $0.visible = max(0, $0.visible + delta) }
  }

  final class Lease: Sendable {
    let kind: String
    private let done = TiebaMutex(false)
    fileprivate init(_ kind: String) { self.kind = kind }
    func release() {
      guard done.withLock({ if $0 { return false }; $0 = true; return true }) else { return }
      state.withLock { $0.active -= 1 }
      TiebaPerformanceMetrics.shared.increment("work." + kind + ".released")
    }
    deinit { release() }
  }

  static func acquire(_ kind: String) -> Lease? {
    let policy = TiebaPerformanceCenter.currentSnapshot()
    let action = kind == "thread" ? policy.actions.threadPreheat : policy.actions.imagePrefetch
    let (reason, count) = state.withLock { state -> (TiebaWorkAdmission, Int) in
      let result = TiebaWorkAdmission.decide(
        blocked: policy.background || policy.memoryPressure || policy.lowPowerMode || action >= .restricted,
        reduced: action != .normal, visible: state.visible, active: state.active)
      if result == .admitted { state.active += 1 }
      return (result, state.active)
    }
    TiebaPerformanceMetrics.shared.record("work.admission", dimensions: [
      "kind": kind, "policy": String(action.rawValue), "reason": reason.rawValue, "active": String(count)
    ])
    return reason == .admitted ? Lease(kind) : nil
  }
}
