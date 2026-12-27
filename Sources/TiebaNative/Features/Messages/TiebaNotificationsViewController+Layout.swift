// TiebaNotificationsViewController 的页内分段栏装配与选中转发。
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

  func selectSegment(_ index: Int, animated: Bool) {
    guard index >= 0, index < pages.count else { return }
    tabBar.select(index: index, animated: animated)
  }
}
