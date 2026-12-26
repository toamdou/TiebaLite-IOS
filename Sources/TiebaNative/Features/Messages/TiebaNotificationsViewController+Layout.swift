// TiebaNotificationsViewController 的页内分段栏装配与选中转发。
// 轻量页内分段（TiebaMessageTabBar）：无系统 segmented/玻璃材质，三项标题 + 真实未读数，
// 下划线指示器平滑横移；Dynamic Type 放大后整栏横向滚动不裁切。
import UIKit

extension TiebaNotificationsViewController {

  // MARK: - 页内分段栏

  func makeTabBar() -> TiebaMessageTabBar {
    let bar = TiebaMessageTabBar(titles: Self.segmentTitles)
    bar.onSelect = { [weak self] index in
      self?.handleSegmentSelect(index)
    }
    return bar
  }

  /// 选中某段：更新分段栏选中样式并让 2pt 指示器平滑移到目标项
  /// （Reduce Motion 由 TiebaMessageTabBar 直接落终态）。
  func selectSegment(_ index: Int, animated: Bool) {
    guard index >= 0, index < pages.count else { return }
    tabBar.select(index: index, animated: animated)
  }
}
