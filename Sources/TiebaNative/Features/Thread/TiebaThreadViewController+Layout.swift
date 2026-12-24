// TiebaThreadViewController 的外观/滚动片（由 TiebaThreadViewController.swift 拆出，逐字搬运；
// 成员跨文件可见性只在确实被引用的那一处放宽）。
//
// 主题刷新、首屏入场动画与列表滚动回调。注意：applyPalette/applyInsets/
// applyChromeVisibility 等覆写方法**不能**搬进 extension——它们覆写的基类方法不是
// @objc，Swift 不允许在 extension 里覆写这类方法，因此留在主文件类体里。

import UIKit

extension TiebaThreadViewController {

  /// M-B ④：帖子页首屏入场（仅首次 viewDidAppear）。
  ///
  /// 为什么只动 list/skeleton：系统导航栏是 push 转场在管，这里再位移会与转场打架；
  /// 列表与骨架才是这个页面"自己"的首屏内容。12pt 上移 + 淡入走 `.fluid`
  /// （iOS 26 系统弹簧，ζ=1 临界，收尾干净），用精确版 `animate(motion:fade:)`：
  /// Reduce Motion 下位移立即落定、只剩 0.15s 淡入，绝不会出现"整屏上下滑"。
  /// 不进滚动回调，不做布局/约束动画（只动合成层 transform/opacity）。
  func playFirstScreenEntrance() {
    guard TiebaMotionWiring.allowsDecorativeMotion else { return }
    let targets: [UIView] = [list, skeletonView].filter { $0.isHidden == false && $0.window != nil }
    guard targets.isEmpty == false else { return }
    for target in targets {
      target.layer.removeAnimation(forKey: "tieba.motion.firstScreen")
      target.transform = CGAffineTransform(translationX: 0, y: 12)
      target.alpha = 0
    }
    TiebaMotionSpec.animate(
      .fluid,
      motion: {
        for target in targets { target.transform = .identity }
      },
      fade: {
        for target in targets { target.alpha = 1 }
      },
      completion: { _ in
        // 动画被页面消失/回收打断时兜底落终态，避免下次露出是半透明/偏移的。
        for target in targets {
          target.transform = .identity
          target.alpha = 1
        }
      }
    )
  }

  /// 主题色板（基类实现）+ 已知主贴占位同色（骨架期可见，必须一起换色）。
  /// 主题变化（含跟随系统时的实时切换）→ 重取主题重刷自绘色（页面底色/列表色板/页头）。
  func screenThemeDidChange() {
    applyPalette()
    floatingBar.configure(
      hasAgree: thread?.hasAgree ?? false,
      zanNum: thread?.zanNum ?? 0,
      isCollected: isCollected,
      palette: list.palette.base
    )
    guard mainPost != nil || !posts.isEmpty else { return }
    // 行模型色板/卡片底色是发布期解析的：清复用备忘并换页键重测，避免旧主题色残留。
    discardReuseMemoForAppearance()
    publish(fresh: true)
  }

  func handleScroll(_ scrollView: UIScrollView) {
    floatingBar.handleScroll(scrollView)
  }
}
