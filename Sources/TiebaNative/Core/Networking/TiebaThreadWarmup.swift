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

@MainActor
enum TiebaThreadWarmup {
  private static var warmed: Set<String> = []
  private static var inFlight: Set<String> = []
  private static var pending: [String] = []
  private static var debounce: Task<Void, Never>?

  private static let debounceNanoseconds: UInt64 = 320_000_000
  private static let maxPerRound = 2
  /// 同时在途的预热请求上限（页缓存回源/用户进帖请求不在这里限）。
  private static let maxConcurrent = 2
  private static let maxRemembered = 200

  /// 滚动停稳后调用：ids 按可见顺序（第一条最可能被点）。
  static func schedule(_ ids: [String]) {
    let wanted = ids.filter { !$0.isEmpty && !warmed.contains($0) && !inFlight.contains($0) }
    guard !wanted.isEmpty else { return }
    pending = Array(wanted.prefix(maxPerRound))
    debounce?.cancel()
    debounce = Task(priority: .utility) { @MainActor in
      try? await Task.sleep(nanoseconds: debounceNanoseconds)
      guard !Task.isCancelled else { return }
      let batch = pending
      pending = []
      let valid = batch.filter { !Task.isCancelled && !warmed.contains($0) && !inFlight.contains($0) }
      guard !valid.isEmpty, shouldWarmupOnCurrentNetwork() else { return }
      for id in valid { inFlight.insert(id) }

      var succeeded: [String] = []
      await withTaskGroup(of: (id: String, ok: Bool).self) { group in
        var iterator = valid.makeIterator()
        var running = 0
        while running < maxConcurrent, let id = iterator.next() {
          group.addTask(priority: .utility) { (id, await warmOne(id)) }
          running += 1
        }
        while let result = await group.next() {
          if result.ok { succeeded.append(result.id) }
          // 取消后不再补充新任务；已发出的让 withTaskGroup 收尾（子任务继承取消）。
          if !Task.isCancelled, shouldWarmupOnCurrentNetwork(), let id = iterator.next() {
            group.addTask(priority: .utility) { (id, await warmOne(id)) }
          }
        }
      }

      let cancelled = Task.isCancelled
      for id in valid { inFlight.remove(id) }
      // 取消/超时退出不能把 id 记成「已预热」：这个帖子用户可能马上会点开。
      guard !cancelled else { return }
      for id in succeeded { warmed.insert(id) }
      if warmed.count > maxRemembered { warmed.removeAll() }
    }
  }

  /// 只在网络良好且非按流量计费/低数据模式时预热：弱网/蜂窝/热点下预热会和
  /// 用户正在看的页面抢带宽，直接跳过（不记 warmed，网络变好后可重试）。
  private static func shouldWarmupOnCurrentNetwork() -> Bool {
    let snapshot = TiebaNetworkMonitor.shared.snapshot()
    return snapshot.isConnected && !snapshot.isExpensive && !snapshot.isConstrained
  }

  /// 单条预热：成功返回 true；失败/取消返回 false 且静默。
  private static func warmOne(_ id: String) async -> Bool {
    guard !Task.isCancelled, shouldWarmupOnCurrentNetwork() else { return false }
    let sort = defaultSort()
    // 已有新鲜缓存就不必再发网络：直接算作已预热，避免每次滚动重复拉同一帖。
    if await TiebaThreadAPI.hasFreshCachedPage(
      threadId: id,
      page: 1,
      postId: nil,
      seeLz: false,
      sort: sort
    ) {
      return true
    }
    do {
      let page = try await TiebaThreadAPI.page(
        threadId: id,
        page: 1,
        postId: nil,
        seeLz: false,
        sort: sort,
        // false = 真发一次网络（true 会命中缓存直接返回，等于不预热）。
        // 成功路径会同步写 L1 内存、后台落盘（见 TiebaThreadAPI.page）。
        // 预热是后台可丢弃任务：跳过只读重试，失败就静默等下一轮。
        preferCache: false,
        retryRead: false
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
