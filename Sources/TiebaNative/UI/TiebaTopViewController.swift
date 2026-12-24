// 顶层可见视图控制器查找——原生壳里"要从当前界面 present 一个系统 VC"时的
// 公共入口（分享面板 / 内置浏览器 / 大图查看器）。
//
// 为什么抽出来（2026-09-12）：同一算法原先在 TiebaPhotoBrowser（查看器副本）与
// TiebaNavBarChrome（private topScreenView）各存一份，新增分享面板与
// SFSafariViewController 两个 present 方时，再复制就是多处漂移的隐患。
// NavBarChrome 的 topScreenView 仍保留（它取的是 view 且与栏扫描逻辑耦合）。
//
// 算法（与 NavBarChrome 同款）：key window（normal 层级优先）→ 沿 presented
// 链走到最深的一个 → 若是导航容器再取栈顶。深链/模态（分享面板、ActionSheet、
// Alert）都会在这条链上，所以从"最深的 presented"present 新 VC 不会撞上
// "already presenting"。
//
// 同文件另有 chrome 域的视图树查询（forEachSubviewRecursively / nearestAncestor /
// primaryScrollView）：全仓唯一一份。
import UIKit

@MainActor
enum TiebaTopViewController {
  static func find() -> UIViewController? {
    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
    let keyWindow = windows.first { $0.isKeyWindow && $0.windowLevel == .normal } ?? windows.first
    guard let window = keyWindow, let root = window.rootViewController else { return nil }
    return topmost(from: root)
  }

  /// 从根控制器沿可见链走到最顶层：presented 链优先，其次展开导航栈顶、
  /// tab 选中项；自定义容器（宿主包原生页）若内容子 VC 自己 present 了模态，
  /// 也顺着它继续往上找。此前只看 `window.rootViewController` 一层导航栈，
  /// 会停在 TabBarController（拿不到当前 tab 的栈顶/模态宿主）。
  private static func topmost(from root: UIViewController) -> UIViewController {
    var current = root
    // 防御异常容器成环：每轮都向下一层，几十层足够覆盖正常层级。
    for _ in 0..<64 {
      if let presented = current.presentedViewController, presented !== current {
        current = presented
        continue
      }
      if let nav = current as? UINavigationController {
        guard let top = nav.topViewController, top !== current else { break }
        current = top
        continue
      }
      if let tab = current as? UITabBarController {
        guard let selected = tab.selectedViewController, selected !== current else { break }
        current = selected
        continue
      }
      if let child = current.children.last(where: { $0.presentedViewController != nil }),
        let presented = child.presentedViewController
      {
        current = presented
        continue
      }
      break
    }
    return current
  }
}

// MARK: - 视图树查询（chrome 域唯一一份）

extension UIView {
  /// 深度优先遍历子树（含自身）。视图树遍历的唯一写法：栏收集、滚动边缘效果
  /// 扫描、scrollsToTop 收敛都走这里，避免"每处各写一遍递归"再漂移。
  ///
  /// 与 UIView 同属主 actor 隔离（闭包在主线程内执行，调用点全部是主线程 UIKit
  /// 路径）；不要加 nonisolated，否则子视图访问会丢失主 actor 检查。
  func forEachSubviewRecursively(_ body: (UIView) -> Void) {
    body(self)
    for sub in subviews { sub.forEachSubviewRecursively(body) }
  }

  /// 沿 superview 链找最近满足条件的祖先（不含自身）。
  func nearestAncestor(where matches: (UIView) -> Bool) -> UIView? {
    var cursor = superview
    while let view = cursor {
      if matches(view) { return view }
      cursor = view.superview
    }
    return nil
  }

  /// 本子树里的"主滚动视图"：可滚动、有高度、面积最大的那个。
  ///
  /// 为什么是"面积最大"而不是"第一个"：页面顶层常嵌横向药丸行/横滑条，它们是
  /// UIScrollView 但很矮；系统给栏找跟踪对象时若挑中它们，底栏收纳与栏边缘模糊
  /// 都会跟错对象（表现为滚正文栏底不变、药丸一滑栏就变）。
  func primaryScrollView() -> UIScrollView? {
    var best: (view: UIScrollView, area: CGFloat)?
    let visibleBounds = bounds
    forEachSubviewRecursively { view in
      guard let scroll = view as? UIScrollView, scroll.isScrollEnabled,
        !scroll.isHidden, scroll.alpha > 0.01,
        scroll.bounds.height > 1
      else { return }
      // 跳过纯横向分页容器（例如动态页横向翻页器）：底栏收纳与顶栏模糊必须跟踪当前页的纵向列表。
      if scroll.isPagingEnabled && !scroll.alwaysBounceVertical
        && scroll.contentSize.height <= scroll.bounds.height + 1
      {
        return
      }
      // 仅统计落在当前可见视口内的滚动视图面积，避免横向分页中离屏页抢占主滚动视图名额。
      let frameInSelf = scroll.convert(scroll.bounds, to: self)
      let visibleRect = frameInSelf.intersection(visibleBounds)
      guard !visibleRect.isNull, visibleRect.width > 1, visibleRect.height > 1 else { return }
      let area = visibleRect.width * visibleRect.height
      if area > (best?.area ?? 0) { best = (scroll, area) }
    }
    return best?.view
  }
}
