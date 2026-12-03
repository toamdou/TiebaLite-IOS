// 进帖预热（issue #16 第 4 点「提升从列表进帖的速度」）。
//
// 列表滚动停稳后，把最可能被点开的那 1–2 条帖子的**第一页**提前拉进
// `TiebaPageCache`（TiebaThreadAPI.page 的正常请求路径自带落盘缓存），
// 用户点进去时首屏直接从缓存构造，网络等待被提前消化掉了。
//
// 三条纪律：
//   · 只在滚动停稳 320ms 后发（滚动中发 = 抢带宽、和可见图片竞争）；
//   · 每轮最多 2 条、同一 tid 只预热一次（进程内 Set 记忆，上限 200 后清空）；
//   · 失败静默：预热是为了快，不是为了正确，任何错误都不上报、不重试。
//
// 并发：UI 事件驱动，固定在主 actor；真正发请求的 Task 内部 await 网络。

import Foundation

@MainActor
enum TiebaThreadWarmup {
  private static var warmed: Set<String> = []
  private static var inFlight: Set<String> = []
  private static var pending: [String] = []
  private static var debounce: Task<Void, Never>?

  private static let debounceNanoseconds: UInt64 = 320_000_000
  private static let maxPerRound = 2
  private static let maxRemembered = 200

  /// 滚动停稳后调用：ids 按可见顺序（第一条最可能被点）。
  static func schedule(_ ids: [String]) {
    let wanted = ids.filter { !$0.isEmpty && !warmed.contains($0) && !inFlight.contains($0) }
    guard !wanted.isEmpty else { return }
    pending = Array(wanted.prefix(maxPerRound))
    debounce?.cancel()
    debounce = Task { @MainActor in
      try? await Task.sleep(nanoseconds: debounceNanoseconds)
      guard !Task.isCancelled else { return }
      let batch = pending
      pending = []
      for id in batch {
        guard !Task.isCancelled, !inFlight.contains(id), !warmed.contains(id) else { continue }
        inFlight.insert(id)
        _ = try? await TiebaThreadAPI.page(
          threadId: id,
          page: 1,
          postId: nil,
          seeLz: false,
          sort: defaultSort(),
          // false = 真发一次网络（true 会命中缓存直接返回，等于不预热）。
          preferCache: false
        )
        inFlight.remove(id)
        warmed.insert(id)
        if warmed.count > maxRemembered { warmed.removeAll() }
      }
    }
  }

  /// 预热用的排序 = 用户设置的「帖子排序规则」（与进帖首屏一致才能命中同一缓存 scope）。
  private static func defaultSort() -> TiebaThreadSort {
    let raw = TiebaPreferences.string("defaultPostSort", allowed: ["2", "0", "1"], default: "2")
    return TiebaThreadSort(rawValue: Int(raw) ?? TiebaThreadSort.hot.rawValue) ?? .hot
  }
}
