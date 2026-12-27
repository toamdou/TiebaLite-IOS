// TiebaNotificationsViewController 的 动作（段切换） 分片（由 TiebaNotificationsViewController.swift 逐字拆出，行为与原实现完全一致）。
// 拆分纪律：只搬方法；跨文件访问的 private 成员已放宽为 internal。
import UIKit

extension TiebaNotificationsViewController {

  // MARK: - 段切换


  func handleSegmentSelect(_ index: Int) {
    guard index >= 0, index < pages.count else { return }
    requestShow(index)
  }

  /// 请求换页：能开就开；开不了只挂起「另一个目标」，正在去同一个目标就直接丢。
  func requestShow(_ index: Int) {
    guard index >= 0, index < pages.count else { return }
    guard !structureTransitionInFlight else {
      pendingShowIndex = index
      selectSegment(activeIndex, animated: false)
      return
    }
    performShow(index)
  }

  /// 转场落定的**唯一出口**：清占用位 → 排空挂起意图（上游 completeTransition + drain）。
  func finishStructureTransition() {
    structureTransitionInFlight = false
    guard let pending = pendingShowIndex else { return }
    pendingShowIndex = nil
    requestShow(pending)
  }

  /// 单实例常驻：切换只换视图，子 VC 与其滚动位置/数据都常驻。
  func performShow(_ index: Int) {
    guard index >= 0, index < pages.count else { return }
    selectSegment(index, animated: true)
    let previous = activeIndex
    activeIndex = index
    guard TiebaUserAPI.isLoggedIn, let loadedAccountUID, !loadedAccountUID.isEmpty,
      loadedAccountUID == TiebaMessageCaches.currentUID() else { return }
    let next = pages[index]
    // 深链初始分段 / 切号重建后的页面：先确保 viewDidLoad 已装配再触发 load。
    next.loadViewIfNeeded()
    if !isSamePage(next, current) {
      // 手势还在进行中就被换页请求打断：先把系统滚动手势取消掉（上游 :732-735 的三行）。
      TiebaScrollGestureHandoff.cancelInFlightScroll(resolvedPagerScrollView())
      structureTransitionInFlight = true
      pager.setViewControllers(
        [next] as [UIViewController],
        direction: index >= previous ? .forward : .reverse,
        animated: current != nil && !TiebaReduceMotion.isEnabled
      ) { [weak self, weak next] _ in
        guard let self, let next, self.pages.indices.contains(index), self.pages[index] === next else { return }
        self.finishStructureTransition()
      }
      current = next
    }
    next.loadIfNeeded()
    next.handleBecameVisible()
  }
}
