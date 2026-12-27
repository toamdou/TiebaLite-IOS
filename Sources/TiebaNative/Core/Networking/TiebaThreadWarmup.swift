// 进帖预热（issue #16 第 4 点「提升从列表进帖的速度」）。
//
// 列表滚动停稳后，把最可能被点开的那 1–2 条帖子的**第一页**提前拉进
// `TiebaPageCache`（TiebaThreadAPI.page 的正常请求路径自带落盘缓存），
// 用户点进去时首屏直接从缓存构造，网络等待被提前消化掉了。
//
// 四条纪律（perf.txt: 预热链路）：
//   · 只在滚动停稳 320ms 后发（滚动中发 = 抢带宽、和可见图片竞争）；
//   · 每轮最多 2 条、同一 tid 只预热一次（进程内 Set 记忆，上限 200 后清空）；
//   · 并发拉取、上限 2——串行预热时第二条要等第一条整个往返；但也不能全放，
//     否则和用户真正点开的进帖请求抢连接；
//   · 失败/取消静默且**不记入 warmed**：滑走的预热在下一轮滚动停稳后还能重来，
//     旧实现把取消的 id 也写进 warmed，用户回头看那帖时反而不预热了；
//   · 结果先写 `TiebaPageCache` 的 L1 内存（`TiebaThreadAPI.page` 的成功路径已
//     同步 storeMemory），落盘在后台，用户点进来时内存命中 <1ms。
//
// 并发：UI 事件驱动，调度状态固定在主 actor；真正发请求的 Task 内部 await 网络。

import Foundation
import UIKit

@MainActor
enum TiebaThreadWarmup {
  private static var warmed: Set<String> = []
  private static var inFlight: Set<String> = []
  private static var pending: [String] = []
  private static var pendingAccount = ""
  private static var debounce: Task<Void, Never>?
  private static var backgroundObserver: NSObjectProtocol?

  private static let debounceNanoseconds: UInt64 = 320_000_000
  private static var budgetObserver: NSObjectProtocol?
  private static var maxPerRound: Int {
    let state = TiebaPerformanceCenter.currentSnapshot()
    guard !state.memoryPressure, !state.lowPowerMode, !state.background else { return 0 }
    switch state.actions.threadPreheat {
    case .normal: return 2
    case .reduced: return 1
    case .restricted, .paused: return 0
    }
  }
  /// 同时在途的预热请求上限（页缓存回源/用户进帖请求不在这里限）。
  private static let maxConcurrent = 2
  private static let maxRemembered = 200

  /// 记忆键带账号作用域：页缓存按账号隔离，切号后旧账号预热过的帖子在新账号
  /// 仍要重新预热，不能因为进程内同一个 id 被记过就永远跳过。
  private static func scopedKey(_ id: String, account: String) -> String {
    account + "\u{1F}" + id
  }

  /// 滚动停稳后调用：ids 按可见顺序（第一条最可能被点）。
  static func schedule(_ ids: [String]) {
    guard maxPerRound > 0, !ids.isEmpty else {
      cancelScheduledWork()
      return
    }
    let account = TiebaPageCache.currentAccountKey()
    var seen = Set<String>()
    let wanted = ids.filter { id in
      guard !id.isEmpty else { return false }
      let key = scopedKey(id, account: account)
      guard seen.insert(key).inserted else { return false }
      return !warmed.contains(key) && !inFlight.contains(key)
    }
    guard !wanted.isEmpty else { return }
    installBackgroundObserverIfNeeded()
    pending = Array(wanted.prefix(maxPerRound))
    pendingAccount = account
    debounce?.cancel()
    debounce = Task(priority: .utility) { @MainActor in
      try? await Task.sleep(nanoseconds: debounceNanoseconds)
      guard !Task.isCancelled else { return }
      let account = pendingAccount
      let batch = Array(pending.prefix(maxPerRound))
      pending = []
      guard account == TiebaPageCache.currentAccountKey() else { return }
      let keys = batch.map { scopedKey($0, account: account) }
      var valid: [(id: String, key: String)] = []
      var batchSeen = Set<String>()
      for (id, key) in zip(batch, keys) {
        guard !Task.isCancelled, batchSeen.insert(key).inserted,
              !warmed.contains(key), !inFlight.contains(key)
        else { continue }
        valid.append((id, key))
      }
      guard !valid.isEmpty, shouldWarmupOnCurrentNetwork() else { return }
      for item in valid { inFlight.insert(item.key) }

      var succeeded: [String] = []
      await withTaskGroup(of: (id: String, ok: Bool).self) { group in
        var iterator = valid.makeIterator()
        var running = 0
        while running < maxConcurrent, let next = iterator.next() {
          group.addTask(priority: .utility) { (next.id, await warmOne(next.id)) }
          running += 1
        }
        while let result = await group.next() {
          if result.ok { succeeded.append(result.id) }
          // 取消后不再补充新任务；已发出的让 withTaskGroup 收尾（子任务继承取消）。
          if !Task.isCancelled, shouldWarmupOnCurrentNetwork(), let next = iterator.next() {
            group.addTask(priority: .utility) { (next.id, await warmOne(next.id)) }
          }
        }
      }

      let cancelled = Task.isCancelled || account != TiebaPageCache.currentAccountKey()
      for item in valid { inFlight.remove(item.key) }
      // 取消/超时/切号退出不能把 id 记成「已预热」：新账号或用户马上点开时还要预热。
      guard !cancelled else { return }
      for id in succeeded { warmed.insert(scopedKey(id, account: account)) }
      if warmed.count > maxRemembered { warmed.removeAll() }
    }
  }

  /// 进后台立即撤掉尚未发出的预热与在途子任务：预热是纯投机请求，后台跑只会耗电。
  private static func installBackgroundObserverIfNeeded() {
    guard backgroundObserver == nil else { return }
    budgetObserver = NotificationCenter.default.addObserver(
      forName: TiebaPerformanceCenter.stateDidChange, object: nil, queue: .main
    ) { _ in
      Task { @MainActor in
        if maxPerRound == 0 || inFlight.count > maxPerRound { cancelScheduledWork() }
      }
    }
    backgroundObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification,
      object: nil,
      queue: .main
    ) { _ in
      Task { @MainActor in
        TiebaThreadWarmup.cancelScheduledWork()
      }
    }
  }

  private static func cancelScheduledWork() {
    debounce?.cancel()
    debounce = nil
    pending = []
    pendingAccount = ""
  }

  /// 只在应用前台、网络良好且非按流量计费/低数据模式时预热：后台/弱网/蜂窝/热点下
  /// 预热会和用户正在看的页面抢带宽或白耗电，直接跳过（不记 warmed，网络变好后可重试）。
  private static func shouldWarmupOnCurrentNetwork() -> Bool {
    guard maxPerRound > 0, UIApplication.shared.applicationState == .active else { return false }
    // 低电量模式：投机预热应让位于省电（不记 warmed，退出低电量后滚动可重试）。
    guard ProcessInfo.processInfo.isLowPowerModeEnabled == false else { return false }
    let snapshot = TiebaNetworkMonitor.shared.snapshot()
    return snapshot.isConnected && !snapshot.isExpensive && !snapshot.isConstrained
  }

  /// 单条预热：成功返回 true；失败/取消返回 false 且静默。
  private static func warmOne(_ id: String) async -> Bool {
    guard !Task.isCancelled, shouldWarmupOnCurrentNetwork() else { return false }
    guard let lease = TiebaWorkBudget.acquire("thread") else { return false }
    defer { lease.release() }
    return await TiebaWorkBudget.$speculative.withValue(true) { await runWarmup(id) }
  }

  private static func runWarmup(_ id: String) async -> Bool {
    let sort = defaultSort()
    // 磁盘命中也走共享解码，点击时可直接加入同一任务或命中 decoded L1。
    if await TiebaThreadAPI.warmFreshCachedPage(
      threadId: id,
      page: 1,
      postId: nil,
      seeLz: false,
      sort: sort
    ) {
      return true
    }
    guard !Task.isCancelled, shouldWarmupOnCurrentNetwork() else { return false }
    do {
      let page = try await TiebaThreadAPI.page(
        threadId: id,
        page: 1,
        postId: nil,
        seeLz: false,
        sort: sort,
        // false = 真发一次网络（true 会命中缓存直接返回，等于不预热）。
        // 成功路径会同步写 L1 内存、后台落盘（见 TiebaThreadAPI.page），并把解码
        // 结果登记进 decoded L1；用户点进来时按同一 content token 直接内存命中。
        // 预热是后台可丢弃任务：跳过只读重试，解码走低优先级 .utility，失败静默。
        preferCache: false,
        retryRead: false,
        decodePriority: .utility
      )
      guard !Task.isCancelled else { return false }
      return page.thread != nil || page.posts.isEmpty == false
    } catch {
      return false
    }
  }

  /// 预热用的排序 = 用户设置的「帖子排序规则」（与进帖首屏一致才能命中同一缓存 scope）。
  private static func defaultSort() -> TiebaThreadSort {
    let raw = TiebaPreferences.string("defaultPostSort", allowed: ["2", "0", "1"], default: "2")
    return TiebaThreadSort(rawValue: Int(raw) ?? TiebaThreadSort.hot.rawValue) ?? .hot
  }
}
