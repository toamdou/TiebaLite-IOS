#if DEBUG
import UIKit

/// 无头 UI 自动化滚动测试（仅 DEBUG + TIEBA_UI_TEST=1 + TIEBA_UI_AUTOSCROLL=1）：
/// 在无触摸注入的模拟器里驱动主滚动视图逐屏滚动，日志打印几何信息，配合宿主
/// `simctl io screenshot` 抓取滚动中/滚动后的画面，用于回归错位、跳动、空白等问题。
///
/// 支持嵌套滚动链（如吧页 JXPaging 的主表 + 当前板块子列表）：按视图树深度从
/// 外到内依次驱动，外层先滚到底再轮到内层。默认纵向；可选横向：
///   TIEBA_UI_AUTOSCROLL_AXIS=horizontal（或兼容开关 TIEBA_UI_AUTOSCROLL_HORIZONTAL=1）。
@MainActor
enum TiebaUIAutopilot {
  private enum Axis: String {
    case vertical
    case horizontal
  }

  private struct Candidate {
    let scrollView: UIScrollView
    let depth: Int
  }

  static func startIfNeeded() {
    let env = ProcessInfo.processInfo.environment
    guard env["TIEBA_UI_TEST"] == "1" else { return }
    if env["TIEBA_UI_BITMAP_CHECK"] == "1" {
      let result = TiebaFeedBitmapStore.checkBitmapRelease() ? "PASS" : "FAIL"
      FileHandle.standardOutput.write(Data("[SELF-CHECK] bitmap release \(result)\n".utf8))
    }
    guard env["TIEBA_UI_AUTOSCROLL"] == "1" else { return }
    let delay = max(0, Double(env["TIEBA_UI_AUTOSCROLL_DELAY"] ?? "") ?? 3.0)
    let steps = max(0, Int(env["TIEBA_UI_AUTOSCROLL_STEPS"] ?? "") ?? 8)
    let interval = max(0.05, Double(env["TIEBA_UI_AUTOSCROLL_INTERVAL"] ?? "") ?? 1.0)
    let axis = resolvedAxis(from: env)
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
      run(steps: steps, interval: interval, axis: axis)
    }
  }

  private static func resolvedAxis(from env: [String: String]) -> Axis {
    let raw = (env["TIEBA_UI_AUTOSCROLL_AXIS"] ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    if !raw.isEmpty {
      return raw == "horizontal" || raw == "h" || raw == "x" ? .horizontal : .vertical
    }
    return env["TIEBA_UI_AUTOSCROLL_HORIZONTAL"] == "1" ? .horizontal : .vertical
  }

  private static func run(steps: Int, interval: Double, axis: Axis) {
    guard let window = targetWindow() else {
      NSLog("[DiagScroll] no window found")
      return
    }
    let candidates = scrollViewCandidates(in: window, axis: axis)
    guard !candidates.isEmpty else {
      NSLog("[DiagScroll] no %@ scroll view found", axis.rawValue)
      return
    }
    NSLog(
      "[DiagScroll] chain axis=%@ count=%d",
      axis.rawValue,
      candidates.count
    )
    runChain(candidates, at: 0, steps: steps, interval: interval, axis: axis)
  }

  private static func runChain(
    _ candidates: [Candidate],
    at index: Int,
    steps: Int,
    interval: Double,
    axis: Axis
  ) {
    guard index < candidates.count else {
      NSLog("[DiagScroll] chain done")
      return
    }
    let candidate = candidates[index]
    let scrollView = candidate.scrollView
    guard scrollView.window != nil, !scrollView.isHidden, scrollView.alpha > 0.01 else {
      NSLog("[DiagScroll] skip view=%d reason=detached", index)
      runChain(candidates, at: index + 1, steps: steps, interval: interval, axis: axis)
      return
    }
    runScrollView(
      scrollView,
      viewIndex: index,
      viewCount: candidates.count,
      depth: candidate.depth,
      steps: steps,
      interval: interval,
      axis: axis
    ) {
      runChain(candidates, at: index + 1, steps: steps, interval: interval, axis: axis)
    }
  }

  private static func runScrollView(
    _ scrollView: UIScrollView,
    viewIndex: Int,
    viewCount: Int,
    depth: Int,
    steps: Int,
    interval: Double,
    axis: Axis,
    completion: @escaping () -> Void
  ) {
    let name = String(describing: type(of: scrollView))
    let startMetrics = metrics(for: scrollView, axis: axis)
    NSLog(
      "[DiagScroll] start view=%d/%d depth=%d sv=%@ axis=%@ bounds=%@ content=%@ offset=%@ inset=%@ adjInset=%@ min=%.1f max=%.1f",
      viewIndex,
      viewCount,
      depth,
      name,
      axis.rawValue,
      NSCoder.string(for: scrollView.bounds),
      NSCoder.string(for: scrollView.contentSize),
      NSCoder.string(for: scrollView.contentOffset),
      NSCoder.string(for: scrollView.contentInset),
      NSCoder.string(for: scrollView.adjustedContentInset),
      startMetrics.minOffset,
      startMetrics.maxOffset
    )
    var step = 0
    func next() {
      guard step < steps else {
        NSLog(
          "[DiagScroll] done view=%d steps=%d offset=%.1f",
          viewIndex,
          step,
          offset(of: scrollView, axis: axis)
        )
        completion()
        return
      }
      let metrics = metrics(for: scrollView, axis: axis)
      let from = offset(of: scrollView, axis: axis)
      let delta = max(metrics.visibleExtent * 0.72, 220)
      let target = min(from + delta, metrics.maxOffset)
      if target <= from + 1 {
        NSLog(
          "[DiagScroll] reached end view=%d step=%d offset=%.1f max=%.1f",
          viewIndex,
          step,
          from,
          metrics.maxOffset
        )
        completion()
        return
      }
      scrollView.setContentOffset(
        contentOffset(from: scrollView, value: target, axis: axis),
        animated: true
      )
      NSLog(
        "[DiagScroll] view=%d step=%d from=%.1f to=%.1f",
        viewIndex,
        step,
        from,
        target
      )
      step += 1
      let settledStep = step
      DispatchQueue.main.asyncAfter(deadline: .now() + interval) {
        let visibleCells = (scrollView as? UICollectionView)?.visibleCells.count
          ?? (scrollView as? UITableView)?.visibleCells.count
          ?? -1
        NSLog(
          "[DiagScroll] settled view=%d step=%d offset=%.1f content=%@ visibleCells=%d",
          viewIndex,
          settledStep,
          offset(of: scrollView, axis: axis),
          NSCoder.string(for: scrollView.contentSize),
          visibleCells
        )
        next()
      }
    }
    next()
  }

  private struct Metrics {
    let minOffset: CGFloat
    let maxOffset: CGFloat
    let visibleExtent: CGFloat
  }

  private static func metrics(for scrollView: UIScrollView, axis: Axis) -> Metrics {
    let inset = scrollView.adjustedContentInset
    let bounds = scrollView.bounds
    switch axis {
    case .horizontal:
      let minX = -inset.left
      let maxX = max(
        minX,
        scrollView.contentSize.width - bounds.width + inset.right
      )
      return Metrics(
        minOffset: minX,
        maxOffset: maxX,
        visibleExtent: max(bounds.width - inset.left - inset.right, 120)
      )
    case .vertical:
      let minY = -inset.top
      let maxY = max(
        minY,
        scrollView.contentSize.height - bounds.height + inset.bottom
      )
      return Metrics(
        minOffset: minY,
        maxOffset: maxY,
        visibleExtent: max(bounds.height - inset.top - inset.bottom, 120)
      )
    }
  }

  private static func offset(of scrollView: UIScrollView, axis: Axis) -> CGFloat {
    axis == .horizontal ? scrollView.contentOffset.x : scrollView.contentOffset.y
  }

  private static func contentOffset(
    from scrollView: UIScrollView,
    value: CGFloat,
    axis: Axis
  ) -> CGPoint {
    switch axis {
    case .horizontal:
      return CGPoint(x: value, y: scrollView.contentOffset.y)
    case .vertical:
      return CGPoint(x: scrollView.contentOffset.x, y: value)
    }
  }

  private static func targetWindow() -> UIWindow? {
    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap(\.windows)
    return windows.first(where: { $0.isKeyWindow && $0.windowLevel == .normal })
      ?? windows.first(where: { $0.isKeyWindow })
      ?? windows.first(where: { !$0.isHidden })
  }

  private static func scrollViewCandidates(
    in window: UIWindow,
    axis: Axis
  ) -> [Candidate] {
    let center = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
    var result: [Candidate] = []
    func visit(_ view: UIView, depth: Int) {
      if let scrollView = view as? UIScrollView,
        isVisible(scrollView, in: window),
        scrollView.isScrollEnabled,
        hasOverflow(scrollView, axis: axis)
      {
        let point = scrollView.convert(center, from: window)
        if scrollView.bounds.contains(point) {
          result.append(Candidate(scrollView: scrollView, depth: depth))
        }
      }
      for subview in view.subviews {
        visit(subview, depth: depth + 1)
      }
    }
    visit(window, depth: 0)
    // 外层 → 内层：view 树更浅的祖先滚动件优先；同深度按可视面积降序，
    // 避免小的行内滚动件先于页面主滚动视图被驱动。
    result.sort { lhs, rhs in
      if lhs.depth != rhs.depth { return lhs.depth < rhs.depth }
      let lhsArea = lhs.scrollView.bounds.width * lhs.scrollView.bounds.height
      let rhsArea = rhs.scrollView.bounds.width * rhs.scrollView.bounds.height
      return lhsArea > rhsArea
    }
    return result
  }

  private static func isVisible(_ view: UIView, in window: UIWindow) -> Bool {
    guard view.window === window, !view.isHidden, view.alpha > 0.01,
      view.bounds.width > 1, view.bounds.height > 1
    else { return false }
    var ancestor = view.superview
    while let current = ancestor {
      if current.isHidden || current.alpha <= 0.01 { return false }
      if current === window { break }
      ancestor = current.superview
    }
    let frame = view.convert(view.bounds, to: window)
    return frame.width > 1 && frame.height > 1 && frame.intersects(window.bounds)
  }

  private static func hasOverflow(_ scrollView: UIScrollView, axis: Axis) -> Bool {
    let inset = scrollView.adjustedContentInset
    switch axis {
    case .horizontal:
      return scrollView.contentSize.width + inset.left + inset.right > scrollView.bounds.width + 8
    case .vertical:
      return scrollView.contentSize.height + inset.top + inset.bottom > scrollView.bounds.height + 8
    }
  }
}
#endif
