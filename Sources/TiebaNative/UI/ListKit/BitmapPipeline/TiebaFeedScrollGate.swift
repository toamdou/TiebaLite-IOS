// TiebaLite — 异步位图管线 · 滚动闸门（甩动期降并发）
//
// 依据：docs/uikit-migration/07-ObjC++转Swift可行性.md §3.6
// 上游：_ASAsyncTransaction.mm:221-235
//
//   NSUInteger maxThreads = [NSProcessInfo processInfo].activeProcessorCount * 2;
//   // Bit questionable maybe - we can give main thread more CPU time during tracking.
//   if ([[NSRunLoop mainRunLoop].currentMode isEqualToString:UITrackingRunLoopMode])
//     --maxThreads;
//   if (entry._threadCount < maxThreads) { ... }
//
// 三个必须说清楚的事实（报告原话）：
//   1. 它**只影响「要不要新开一条线程」**：已经开跑的那次不会因此停下来；
//   2. 判据等价于 scrollView.isDragging / isDecelerating；
//   3. ASDK 自己在源码里写了「Bit questionable maybe」——**别把它当主力**。
//      真正省帧的是「不要在主线程排版」（本管线）与「预取提前量」。
//
// 本文件的 isScrolling 有三条判据，**从强到弱**：
//   ① 显式驱动（推荐）：列表在 scrollViewDidScroll / willBeginDragging 里调 update(...)；
//   ② 宿主推断：从画布往上找 UIScrollView 读 isDragging / isDecelerating
//      —— 零接线即可生效（拖拽与惯性都覆盖）；
//   ③ 主 runloop 模式：RunLoop.main.currentMode == .tracking
//      —— 与 ASDK 逐字同款的兜底（非主线程不读）。
// 三条都不成立 = 静止 ⇒ limit 放开（静止期走同步兜底，不进后台）。

import QuartzCore
import UIKit

public final class TiebaFeedScrollGate: Sendable {
  public static let shared = TiebaFeedScrollGate()

  private struct State: Sendable {
    var dragging = false
    var decelerating = false
    /// 最近一次 `scrollViewDidScroll` 的主机时间（0 = 从未滚动）。
    /// 覆盖程序化 `setContentOffset(_:animated:)` / 惯性收尾：这两类滚动期间
    /// `isDragging` / `isDecelerating` 都可能是 false，但偏移仍在连续变化，画布
    /// 未命中缓存时仍必须走后烘而不是主线程同步排版。
    var lastScrollActivity: CFTimeInterval = 0
    /// 整列表不可见（离屏 / 查看器打开）：对应 TiebaKindListView 的 updatePrefetcherPause。
    /// **不降到 0**：0 会让待跑队列积压，而解锁那一刻未必有人来重新驱动画布。
    var paused = false
  }

  /// 滚动偏移仍在变化的判定窗口（秒）：`scrollViewDidScroll` 每帧刷新，停止一帧
  /// 间隔后自然过期，不额外起定时器。
  private static let scrollActivityWindow: CFTimeInterval = 0.2

  private let state = TiebaMutex(State())

  public init() {}

  // MARK: - 驱动（主线程调用）

  /// 显式驱动（推荐接线点：UICollectionView 的 scrollViewDidScroll + willBeginDragging/
  /// didEndDragging，TiebaKindListView 的滚动回调已经在算这个 moving）。
  public func update(isDragging: Bool, isDecelerating: Bool) {
    state.withLock {
      $0.dragging = isDragging
      $0.decelerating = isDecelerating
    }
  }

  /// 每次 `scrollViewDidScroll` 调用：记录偏移活动时间，程序化动画滚动也计入。
  public func noteScrollActivity() {
    let now = CACurrentMediaTime()
    state.withLock { $0.lastScrollActivity = now }
  }

  // MARK: - 查询

  /// 是否处于滚动中（判据 ① 或 ③）。**可跨线程读**（只碰 Mutex 与主 runloop 模式判定）。
  public var isScrolling: Bool {
    let now = CACurrentMediaTime()
    if state.withLock({
      $0.dragging || $0.decelerating
        || ($0.lastScrollActivity > 0 && now - $0.lastScrollActivity < Self.scrollActivityWindow)
    }) { return true }
    // 判据 ③：主 runloop 模式只能在主线程读；非主线程保守地按「未滚动」处理
    // （未滚动 = 同步兜底 = 旧行为，不会有并发风险）。
    guard Thread.isMainThread else { return false }
    return RunLoop.main.currentMode == .tracking
  }

  /// 仅「手指按住拖动」中（**不含**惯性滑行）。
  ///
  /// 预烘闸门用它而不是 `isScrolling`：拖动期主线程在跑手势/吸合/上拉判定，预热让位；
  /// 惯性期正是新行涌进来、最需要提前量的窗口，必须放行。旧代码用 `isScrolling` 把两者
  /// 一起挡掉，等于「最该预热的时候不预热」。
  public var isDragging: Bool {
    state.withLock { $0.dragging }
  }

  /// 判据 ②：从某个视图往上找宿主 UIScrollView 读实时状态。
  /// 只读两个属性、最多几层 superview，纳秒级；由画布在**未命中缓存**那一刻调一次。
  @MainActor
  public func isScrolling(in view: UIView) -> Bool {
    if isScrolling { return true }
    var node: UIView? = view.superview
    while let current = node {
      if let scrollView = current as? UIScrollView {
        return scrollView.isDragging || scrollView.isDecelerating
      }
      node = current.superview
    }
    return false
  }

  /// 后台并发上限：滚动中 2（按核数，≥4 核才给 2，否则仍 1），静止放开到 CPU-1（至少 2）。
  ///
  /// 为什么滚动期不是 1：甩动一屏 6 张卡，单卡烘制 3-5ms，串行要 20-30ms 才能填满，
  /// 而一帧只有 16ms —— 期间是**没有旧图可留**的空卡。给 2 路仍然远低于 CPU-1，
  /// 主线程该拿的时间没被抢走（ASDK 自己也只是「--maxThreads」，不是砍到 1）。
  public var limit: Int {
    if state.withLock({ $0.paused }) { return 1 }
    let cores = ProcessInfo.processInfo.activeProcessorCount
    if isScrolling {
      if cores >= 6 { return 3 }
      return cores >= 4 ? 2 : 1
    }
    return max(cores - 1, 2)
  }
}
