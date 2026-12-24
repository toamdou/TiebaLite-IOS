#if DEBUG
import UIKit

/// 无头 UI 自动化滚动测试（仅 DEBUG + TIEBA_UI_TEST=1 + TIEBA_UI_AUTOSCROLL=1）：
/// 在无触摸注入的模拟器里驱动主滚动视图逐屏滚动，日志打印几何信息，配合宿主
/// `simctl io screenshot` 抓取滚动中/滚动后的画面，用于回归错位、跳动、空白等问题。
@MainActor
enum TiebaUIAutopilot {
  static func startIfNeeded() {
    let env = ProcessInfo.processInfo.environment
    guard env["TIEBA_UI_TEST"] == "1", env["TIEBA_UI_AUTOSCROLL"] == "1" else { return }
    let delay = Double(env["TIEBA_UI_AUTOSCROLL_DELAY"] ?? "") ?? 3.0
    let steps = Int(env["TIEBA_UI_AUTOSCROLL_STEPS"] ?? "") ?? 8
    let interval = Double(env["TIEBA_UI_AUTOSCROLL_INTERVAL"] ?? "") ?? 1.0
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
      run(steps: steps, interval: interval)
    }
  }

  private static func run(steps: Int, interval: Double) {
    guard let scrollView = findVerticalScrollView() else {
      NSLog("[DiagScroll] no vertical scroll view found")
      return
    }
    let name = String(describing: type(of: scrollView))
    let minY = -scrollView.adjustedContentInset.top
    let maxY = max(
      minY,
      scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
    )
    NSLog(
      "[DiagScroll] start sv=%@ bounds=%@ content=%@ offset=%@ inset=%@ adjInset=%@ minY=%.1f maxY=%.1f",
      name,
      NSCoder.string(for: scrollView.bounds),
      NSCoder.string(for: scrollView.contentSize),
      NSCoder.string(for: scrollView.contentOffset),
      NSCoder.string(for: scrollView.contentInset),
      NSCoder.string(for: scrollView.adjustedContentInset),
      minY,
      maxY
    )
    var step = 0
    func next() {
      guard step < steps else {
        NSLog("[DiagScroll] done steps=%d offset=%.1f", step, scrollView.contentOffset.y)
        return
      }
      let visibleHeight = max(
        scrollView.bounds.height - scrollView.adjustedContentInset.top - scrollView.adjustedContentInset.bottom,
        120
      )
      let delta = max(visibleHeight * 0.72, 220)
      let from = scrollView.contentOffset.y
      let target = min(from + delta, maxY)
      if target <= from + 1 {
        NSLog("[DiagScroll] reached end at step=%d offset=%.1f", step, from)
        return
      }
      scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: target), animated: true)
      NSLog("[DiagScroll] step=%d from=%.1f to=%.1f", step, from, target)
      step += 1
      DispatchQueue.main.asyncAfter(deadline: .now() + interval) {
        let visibleCells = (scrollView as? UICollectionView)?.visibleCells.count
          ?? (scrollView as? UITableView)?.visibleCells.count
          ?? -1
        NSLog(
          "[DiagScroll] settled step=%d offset=%.1f content=%@ visibleCells=%d",
          step,
          scrollView.contentOffset.y,
          NSCoder.string(for: scrollView.contentSize),
          visibleCells
        )
        next()
      }
    }
    next()
  }

  private static func findVerticalScrollView() -> UIScrollView? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let windows = scenes.flatMap(\.windows)
    guard
      let window = windows.first(where: { $0.isKeyWindow })
        ?? windows.first(where: { !$0.isHidden })
    else { return nil }
    let center = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
    var best: (view: UIScrollView, depth: Int)?
    func visit(_ view: UIView, depth: Int) {
      if let scrollView = view as? UIScrollView,
        !scrollView.isHidden,
        scrollView.alpha > 0.01,
        scrollView.bounds.width > 1,
        scrollView.bounds.height > 1,
        scrollView.contentSize.height > scrollView.bounds.height + 8
      {
        let point = view.convert(center, from: window)
        if view.bounds.contains(point) {
          if let current = best {
            if depth >= current.depth { best = (scrollView, depth) }
          } else {
            best = (scrollView, depth)
          }
        }
      }
      for subview in view.subviews {
        visit(subview, depth: depth + 1)
      }
    }
    visit(window, depth: 0)
    return best?.view
  }
}
#endif
