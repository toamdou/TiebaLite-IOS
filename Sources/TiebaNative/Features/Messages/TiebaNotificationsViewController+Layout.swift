// TiebaNotificationsViewController 的 布局（分段控件） 分片（由 TiebaNotificationsViewController.swift 逐字拆出，行为与原实现完全一致）。
// 拆分纪律：只搬方法；跨文件访问的 private 成员已放宽为 internal。
import UIKit

extension TiebaNotificationsViewController {

  // MARK: - 分段控件

  /// 顶栏分段。系统控件原样上桌（不叠自绘白片，材质/圆角/命中/无障碍全由系统给）；
  /// 横滑跟手的连续进度视觉由 UIPageViewController 自己提供。
  func makeSegmentControl() -> UISegmentedControl {
    let control = TiebaScaledSegmentedControl(scaledTitles: Self.segmentTitles)
    control.selectedSegmentIndex = 0
    // 无障碍：titleView 分段没可见标题兜底，VoiceOver 读「消息分类，回复」。
    control.accessibilityLabel = "消息分类"
    control.addTarget(self, action: #selector(handleSegmentValueChanged), for: .valueChanged)
    return control
  }

  /// 选中某段。原生 UISegmentedControl 没有"动画选段"公开 API（系统惯例就是瞬时
  /// 切换），animated 参数仅为调用面兼容保留。
  func selectSegment(_ index: Int, animated: Bool) {
    guard index >= 0, index < pages.count else { return }
    _ = animated
    segmented.selectedSegmentIndex = index
  }

  @objc func handleSegmentValueChanged() {
    handleSegmentSelect(segmented.selectedSegmentIndex)
  }
}
