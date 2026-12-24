// 交互式返回手势准入（TiebaInteractivePopGuard）
//
// 移植自上游: submodules/Display/Source/InteractiveTransitionGestureRecognizer.swift:10-39
// 的 `hasHorizontalGestures` 命中链探测（上游沿 superview 链上溯，逐级问"这一层
// 是否要吃横向手势"）。
//
// 为什么需要：本仓有 4 处横滑容器 + 2 个 UIPageViewController（段页/图集），
// 而从屏幕左缘起手的右滑返回与它们的横滑是同一段手势。TiebaNavigationShell 原先
// 只判 `viewControllers.count > 1`，
// 于是"在横滑带上右滑"会同时触发切页与返回。
//
// ⚠️ 本文件**不替换系统 interactivePopGestureRecognizer**：替换会丢掉 iOS 26 的
// 转场联动（Liquid Glass 栏过渡 / rubber-band / transitionCoordinator 绑定）。
// 只在既有的 `gestureRecognizerShouldBegin` 里补一个准入判断 —— 也就是
// 10 号报告建议的"给系统手势加 shouldReceive"做法。

import UIKit

/// 显式声明"本视图区域内的横向手势优先，别触发返回"。
/// 用于自动探测覆盖不到的容器（例如自绘的横滑带）。
@MainActor
protocol TiebaHorizontalGestureHost: AnyObject {}

@MainActor
enum TiebaInteractivePopGuard {
  /// 命中点处是否应屏蔽交互式返回：命中链上任一层声明了横向手势宿主、或它是
  /// **横向可滚动**的 UIScrollView（UIPageViewController 内部就是这种 scrollView，
  /// 自动覆盖）⇒ 屏蔽；其余放行。
  static func shouldBlockInteractivePop(at point: CGPoint, in root: UIView) -> Bool {
    // 用系统 hitTest 取命中视图：hidden / alpha≈0 / 不接收触摸 / 越出父层 bounds 的层
    // 由 UIKit 按**真实触摸同口径**跳过，不再手写一套可能与系统分叉的递归（旧实现
    // 每次手势都要遍历整棵子树，且漏掉 UIApplication 的一些命中规则）。
    // point 是 root 坐标系（调用方 gestureRecognizer.location(in: host)），直接喂即可。
    guard let hit = root.hitTest(point, with: nil) else { return false }
    var node: UIView? = hit
    while let current = node {
      if current is TiebaHorizontalGestureHost {
        return true
      }
      if let scrollView = current as? UIScrollView, blocksPop(scrollView) {
        return true
      }
      node = current.superview
    }
    return false
  }

  /// 横向可滚动且确实能向右滑回上一页（contentOffset.x > 0）才屏蔽返回。
  /// 留 1pt 容差，避免等宽容器（含 0.5pt 舍入）被误判。
  /// 典型场景：JXPaging 容器在首个吧时 offset.x == 0，右滑无页可切，应放行返回手势；
  /// 在后续吧（offset.x > 0）时才由横滑容器接管。
  private static func blocksPop(_ scrollView: UIScrollView) -> Bool {
    guard scrollView.isScrollEnabled else { return false }
    let overflow = scrollView.contentSize.width - scrollView.bounds.width
    guard overflow > 1 else { return false }
    return scrollView.contentOffset.x > 0.5
  }

}
