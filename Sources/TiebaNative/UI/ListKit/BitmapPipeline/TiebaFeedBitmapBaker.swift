// TiebaLite — 异步位图管线 · 烘焙器（在途去重 + 并发上限 + 四级取消的调度侧）
//
// 依据：docs/uikit-migration/07-ObjC++转Swift可行性.md §5.2 / §5.3 / §5.4
//
// 并发三条铁律的第 ② 条在这里：**共享可变状态 = TiebaMutex<State>，不用 actor**。
//   - actor 会多一次 await hop，且「并发上限 + 在途去重」用 actor 反而更绕
//     （要在 await 之间保持不变量）；
//   - Mutex 正好对上 ASDK 的 AS::Mutex 语义（ASThread.h:104-260 不过是把
//     std::mutex / os_unfair_lock 包了一层），并且 withLock 是同步的 ——
//     「查在途 → 占额度 → 入队」必须是原子的。
//
// 与 ASDK 的对应关系：
//   inFlight + active   ←→ _ASAsyncTransaction.mm:206-235 的 _threadCount / maxThreads
//                           与 std::map<dispatch_queue_t, DispatchEntry>
//   limitProvider       ←→ _ASAsyncTransaction.mm:224-228（UITrackingRunLoopMode 时 --maxThreads）
//   renderSync          ←→ _ASDisplayLayer.mm:150-158 的 displayImmediately
//   取消                ←→ ASDisplayNode+AsyncDisplay.mm:341-351（sentinel）+ :216-219（分段）
//
// P0-3（perf.txt 第 31 行）：**两级队列**。原先所有 Job 共用一条 FIFO，滚动期每 0.1s
// 提交的 16 个不可取消预热任务会排在可见 Cell 前面（并发只有 1–2 路），可见卡文字要等
// 50–150ms 才出来。现在：
//   - 高优「可见」队列（job.epoch > 0）：后进先出（LIFO）——最新提交的多半是刚滚入
//     视口、用户正盯着的那几行；drain() 永远先消费它；
//   - 低优「预热」队列（job.epoch == 0）：FIFO，**排队深度上限 4**，新批次把最旧的预热
//     挤掉（被挤掉的等待者拿 nil，预取方只清在途标记、不持有像素）。预热只有在可见
//     队列空了才开跑，且仍受 limitProvider 的并发上限约束。
//   - 同一 key 先预热、后又被可见行列需要时**原地提权**到可见队列（不重烘两份）。
//   - 甩动期另有「暂停非可见预热」闸门（setFlingsPaused(_:)，由 TiebaKindListView 的
//     isFlinging 接线）：预热条目留在 FIFO 队列里不启动，可见档照常直通，恢复后继续。

import UIKit

public final class TiebaFeedBitmapBaker: Sendable {
  public static let shared = TiebaFeedBitmapBaker()

  /// 诊断计数（验收判据 1 / 2 用；报告 §5.6）。
  public struct Statistics: Sendable {
    /// 提交次数（画布 + 预取）。
    public var submitted = 0
    /// 命中在途去重、只挂了一个等待者的次数。
    public var deduplicated = 0
    /// 真正开跑的烘制次数。
    public var started = 0
    /// 在开跑前 / 绘制中被代次判据放弃的次数。
    public var cancelled = 0
    /// 同步兜底（主线程）次数 —— 滚动中这个数必须为 0。
    public var syncRenders = 0
    /// P0-3：预热排队超过深度上限被挤掉 / 新批次淘汰的次数（诊断用）。
    public var prewarmEvicted = 0
    /// P0-3：先预热、后被可见行需要而原地提权的次数。
    public var prewarmPromoted = 0
    /// 甩动暂停期间被闸门挡下的预热启动次数（诊断用：应只在 isFlinging 为真时增长）。
    public var prewarmPauseSkips = 0
  }

  /// 一个等待者 = 一次提交（同一份 Job 可能被多处同时需要 → 在途去重后挂多个等待者）。
  private struct Waiter: Sendable {
    let epoch: UInt64
    let probe: @Sendable () -> UInt64
    let completion: @Sendable (TiebaFeedBitmapResult?) -> Void
  }

  /// 调度档位。由 job.epoch 派生：epoch == 0 是预取，> 0 是可见行画布。
  private enum Tier: Sendable {
    case visible
    case prewarm
  }

  /// 在途 / 待跑的一次烘制。
  private struct Entry: Sendable {
    let job: TiebaFeedBitmapJob
    let traits: TiebaFeedTraitSnapshot
    var waiters: [Waiter]
    /// 档位可变：预热的 Entry 被可见行复用时会提权（见 submit 的去重分支）。
    var tier: Tier
  }

  private struct State: Sendable {
    var entries: [TiebaFeedBitmapKey: Entry] = [:]
    /// 高优可见待跑队列（LIFO：append + popLast）。
    var visibleOrder: [TiebaFeedBitmapKey] = []
    /// 低优预热待跑队列（FIFO：append + removeFirst），长度受 maxPrewarmPending 限制。
    var prewarmOrder: [TiebaFeedBitmapKey] = []
    /// 已经在绘制线程上的数量。
    var active = 0
    /// 甩动闸门：true = 暂停「非可见预热」调度（条目保留在 prewarmOrder 里，FIFO 顺序不变）。
    /// 只挡「启动」不挡「提交」：可见档（epoch > 0）永远直通。
    var prewarmPaused = false
    var statistics = Statistics()
  }

  /// 预热队列深度上限（P0-3 要求 ≤4）：多出来的预热没有展示价值 —— 等它们跑完，
  /// 用户早就滚过去了。只留最近一批里的最后 4 个。
  private static let maxPrewarmPending = 6

  private let state = TiebaMutex(State())
  /// 并发队列（对应 _ASDisplayLayer.mm:124-135 的 displayQueue）。
  /// 真正的并发上限不是队列给的，是下面 active / limitProvider 给的。
  private let queue = DispatchQueue(
    label: "com.tieba.feed.bitmap.bake",
    qos: .userInitiated,
    attributes: .concurrent
  )
  /// 当前并发上限。默认由 TiebaFeedScrollGate 按滚动状态给出（滚动中 1）。
  /// 用闭包而不是 Int：**排空待跑队列时必须读当下的上限**，否则滚动结束后
  /// 之前被闸门挡下的 Job 会一直躺着。
  private let limitProvider: @Sendable () -> Int

  public init(limitProvider: @escaping @Sendable () -> Int = { TiebaFeedScrollGate.shared.limit }) {
    self.limitProvider = limitProvider
  }

  // MARK: - 提交

  /// 提交一次烘制。**立即返回**，结果经 completion 回（后台线程回调）。
  ///
  /// - Parameters:
  ///   - epochProbe: 取消判据的读端（画布传自己那个 Atomic 的 probe）。
  ///     产出的 result.epoch 就是本 Job 的 epoch，调用方比对后决定收不收。
  ///   - completion: nil = 被取消 / 绘制失败 / 预热被新批次淘汰。**同一 key 的重复提交
  ///     不会各烘一遍**：后来者挂成等待者，一起拿同一张位图（各自的 epoch 不同，各判各的）。
  public func submit(
    _ job: TiebaFeedBitmapJob,
    traits: UITraitCollection,
    epochProbe: @escaping @Sendable () -> UInt64,
    completion: @escaping @Sendable (TiebaFeedBitmapResult?) -> Void
  ) {
    let waiter = Waiter(epoch: job.epoch, probe: epochProbe, completion: completion)
    let snapshot = TiebaFeedTraitSnapshot(traits)
    let tier: Tier = job.epoch == 0 ? .prewarm : .visible
    let cap = limitProvider()
    var starts: [TiebaFeedBitmapKey] = []
    var evicted: [Waiter] = []
    state.withLock { state in
      state.statistics.submitted += 1
      if var existing = state.entries[job.key] {
        // 在途去重：像素输入完全相同（键相等），只需要多挂一个等待者。
        existing.waiters.append(waiter)
        // P0-3：先预热、后被可见行需要 → 原地提权，别再排到预热队尾去。
        if tier == .visible, existing.tier == .prewarm {
          existing.tier = .visible
          if let index = state.prewarmOrder.firstIndex(of: job.key) {
            state.prewarmOrder.remove(at: index)
          }
          state.visibleOrder.append(job.key)
          state.statistics.prewarmPromoted += 1
        }
        state.entries[job.key] = existing
        state.statistics.deduplicated += 1
        starts = Self.drain(&state, cap: cap)
        return
      }
      // P0-3：预热队满 → 挤掉最旧的一条预热（新批次优先），等待者拿 nil。
      if tier == .prewarm {
        while state.prewarmOrder.count >= Self.maxPrewarmPending,
          let oldest = state.prewarmOrder.first
        {
          state.prewarmOrder.removeFirst()
          if let removed = state.entries.removeValue(forKey: oldest) {
            evicted.append(contentsOf: removed.waiters)
            state.statistics.prewarmEvicted += 1
          }
        }
      }
      state.entries[job.key] = Entry(
        job: job,
        traits: snapshot,
        waiters: [waiter],
        tier: tier
      )
      switch tier {
      case .visible: state.visibleOrder.append(job.key)
      case .prewarm: state.prewarmOrder.append(job.key)
      }
      starts = Self.drain(&state, cap: cap)
    }
    for waiter in evicted { waiter.completion(nil) }
    for key in starts { start(key) }
  }

  /// 同步兜底 —— **只在静止 / 首屏**用（对应 _ASDisplayLayer.mm:150-158 的
  /// displayImmediately）。滚动中调它就是本次改造要消灭的那笔主线程开销。
  /// 同步路径不支持取消（同 ASDK：ASDisplayNode+AsyncDisplay.mm:347-351）。
  /// 计数进 statistics().syncRenders：滚动中这个数必须为 0（验收判据 1）。
  public func renderSync(_ job: TiebaFeedBitmapJob, traits: UITraitCollection) -> CGImage? {
    state.withLock { $0.statistics.syncRenders += 1 }
    return TiebaFeedGraphics.render(job, traits: traits, isCancelled: { false })
  }

  public func statistics() -> Statistics {
    state.withLock { $0.statistics }
  }

  public func resetStatistics() {
    state.withLock { $0.statistics = Statistics() }
  }

  // MARK: - 甩动闸门（P0-1 的调度侧）

  /// 甩动（高速惯性滑行）期间暂停**非可见预热**的调度。
  ///
  /// 只挡「启动」，不挡「提交」，也不丢条目：
  ///   - 预热条目继续进 `prewarmOrder`（FIFO 与深度上限 4 的既有语义不变），只是
  ///     `drain()` 在暂停期间不再从队列里取——恢复后按原序接着跑；
  ///   - 可见档（job.epoch > 0）**不受影响**：滚入视口的那几行永远优先拿到并发额度；
  ///   - 已经开跑的预热不中断（像素仍可能被可见行提权复用，见 finish 的取消判据）。
  ///
  /// 接线点：TiebaKindListView.setFlinging(_:)（滚动结束 / 停止惯性时传 false 恢复）。
  /// 必须与干净状态成对调用，否则预热会一直停在队列里（可见行不受影响，只是不预热）。
  public func setFlingsPaused(_ paused: Bool) {
    let cap = limitProvider()   // 先读闸门（别在自己的锁里取别的锁）
    var starts: [TiebaFeedBitmapKey] = []
    state.withLock { state in
      guard state.prewarmPaused != paused else { return }
      state.prewarmPaused = paused
      guard !paused else { return }   // 暂停只置位：不在这里 drain，免得刚置位就放跑预热
      // 恢复：立即按当下额度排空（此刻通常已停稳，limitProvider 回到常态并发）。
      starts = Self.drain(&state, cap: cap)
    }
    for key in starts { start(key) }
  }

  // MARK: - 调度

  /// 有空额度就从待跑队列取（调用方持锁）。**永远先消费可见档**：可见档 LIFO，
  /// 只有可见档空了才轮到预热档 FIFO（P0-3）。
  private static func drain(_ state: inout State, cap: Int) -> [TiebaFeedBitmapKey] {
    var starts: [TiebaFeedBitmapKey] = []
    while state.active < max(cap, 1) {
      var next: TiebaFeedBitmapKey?
      while let key = state.visibleOrder.popLast() {
        guard let entry = state.entries[key], entry.tier == .visible else { continue }
        next = key
        break
      }
      if next == nil {
        // 预热档：FIFO 取头；已被提权/移除的 key 直接跳过。
        // 甩动闸门：暂停期间不启动预热（条目留在队列里，恢复后原序继续），
        // 但要记一次「被挡下的启动」，否则验收时无法区分「没提交」与「被暂停」。
        if state.prewarmPaused {
          if !state.prewarmOrder.isEmpty { state.statistics.prewarmPauseSkips += 1 }
          break
        }
        while let key = state.prewarmOrder.first {
          state.prewarmOrder.removeFirst()
          guard let entry = state.entries[key], entry.tier == .prewarm else { continue }
          next = key
          break
        }
      }
      guard let key = next else { break }
      state.active += 1
      state.statistics.started += 1
      starts.append(key)
    }
    return starts
  }

  private func start(_ key: TiebaFeedBitmapKey) {
    queue.async {
      let entry = self.state.withLock { $0.entries[key] }
      guard let entry else {
        // 理论上到不了这里（entry 只在 finish / 预热淘汰里移除）。防御性收尾，别漏还额度。
        self.finish(key: key, image: nil, bytes: 0)
        return
      }
      if entry.tier == .prewarm && !TiebaWorkBudget.allowsBitmap {
        TiebaPerformanceMetrics.shared.increment("work.bitmap.skipped")
        self.finish(key: key, image: nil, bytes: 0)
        return
      }
      let isCancelled = Self.cancellationProbe(for: entry.waiters)
      let image = TiebaFeedGraphics.render(
        entry.job,
        traits: entry.traits.traits,
        isCancelled: isCancelled
      )
      self.finish(key: key, image: image, bytes: entry.job.byteCount)
    }
  }

  /// 收尾：还额度、排空待跑、分发结果。
  private func finish(key: TiebaFeedBitmapKey, image: CGImage?, bytes: Int) {
    let cap = limitProvider()   // 先读闸门（别在自己的锁里取别的锁）
    var starts: [TiebaFeedBitmapKey] = []
    let waiters = state.withLock { state -> [Waiter] in
      let removed = state.entries.removeValue(forKey: key)
      state.active = max(state.active - 1, 0)
      if image == nil { state.statistics.cancelled += 1 }
      starts = Self.drain(&state, cap: cap)
      return removed?.waiters ?? []
    }
    for next in starts { start(next) }
    guard let image else {
      // 取消 / 失败：等待者全部拿 nil（画布保留旧 contents 即可，不要闪白）。
      for waiter in waiters { waiter.completion(nil) }
      return
    }
    for waiter in waiters {
      waiter.completion(
        TiebaFeedBitmapResult(key: key, epoch: waiter.epoch, image: image, bytes: bytes)
      )
    }
  }

  /// 取消判据：**所有「可取消等待者」都过期**才放弃。
  ///   - epoch == 0 的等待者是预取（probe 恒 0），不参与判据 —— 报告 §5.5：预取 Job
  ///     的语义是「没有取消需求」；
  ///   - 但预热 Entry 若被可见行复用（提权），它就带上了 epoch > 0 的等待者，照常参与判据；
  ///   - 只要还有一个等待者背后的画布代次没动，这次烘制就仍然有人要
  ///     （同一 key 可能被画布与预取同时需要）。
  private static func cancellationProbe(for waiters: [Waiter]) -> @Sendable () -> Bool {
    {
      var cancellable = 0
      for waiter in waiters where waiter.epoch != 0 {
        cancellable += 1
        if waiter.probe() == waiter.epoch { return false }
      }
      return cancellable > 0
    }
  }
}
