// 启动画面控制——替代旧实现的 splash 屏控制。
//
// 机制选择：旧方案是把 storyboard 的 view 挂到旧根容器的 loadingView 上
//（依赖其内部字段，旧方案的源码注释也写明这类 cast 不可靠）。这里改用独立的
// 全屏子 VC：把 SplashScreen.storyboard 的初始 VC 作为 child 盖在导航壳根 VC 上，
// hide 时淡出移除——与旧实现的内部结构完全解耦。
//
// storyboard 本体仍是 TiebaLite/SplashScreen.storyboard（launchScreen=YES），
// 其中的 named color / image asset 按系统亮暗自动取图，深浅色启动不闪白。
//
// 时序：preventAutoHide 由原生启动流程调用（早于首帧提交），因此
// "系统撤掉 launch storyboard"的那一帧里我们的 splash 已经盖在 window 上，
// 不会露出中间内容帧。若从未调 hide（启动流程崩溃），splash 会一直盖着——
// 与旧实现阻止自动隐藏的语义一致，不做超时自动撤销（会把崩溃伪装成正常）。
//
// ------------------------------------------------------------
// 本次接线（task-12，落地说明见 docs/uikit-migration/22-接线-viewport.md）：
//   1) 淡出仍走系统 UIView.animate（判据③：系统接口更优就别动；本处不需要可中断/可拖拽）。
//   2) 并发：之前靠 @unchecked Sendable 把线程安全交给"约定"（入口先查 isMainThread 再 hop）。
//      现在可变状态收进 TiebaMutex<State>（TiebaMutex shim：iOS 18 的 Synchronization.Mutex 在 iOS 17 不可用，见 Core/TiebaMutex.swift），
//      setOptions 可任意线程调用；挂/摘视图的 preventAutoHide/hide 标 @MainActor，
//      由编译器保证 UIKit 操作只在主线程执行，不再需要手写 isMainThread + hop。
// ============================================================
import UIKit
import os

final class TiebaSplashController: Sendable {
  static let shared = TiebaSplashController()
  private static let log = Logger(subsystem: "com.tiebalite.app", category: "splash")

  /// 可变状态（见文件头改动 2）。三个字段都在锁里读写：
  ///   fade / duration ← setOptions 下发（任意线程）
  ///   splashViewController ← preventAutoHide/hide 里挂上与摘下的那个覆盖 VC（只在主线程动）
  private struct State {
    var fade = true
    var duration: TimeInterval = 0.28
    var splashViewController: UIViewController?
  }

  private let state = TiebaMutex(State())

  private init() {}

  func setOptions(fade: Bool, durationMs: Double) {
    // 淡出参数（duration 毫秒口径与旧实现参数下发一致）。
    // 默认 280ms 与旧实现的下发值一致。
    state.withLock {
      $0.fade = fade
      $0.duration = max(0, durationMs / 1000)
    }
  }

  /// 挂上 splash（幂等）。旧实现的阻止自动隐藏调用走这里。
  @MainActor
  func preventAutoHide() {
    guard state.withLock({ $0.splashViewController }) == nil else { return }
    guard let host = Self.rootViewController() else {
      // 调 preventAutoHide 时导航壳必已 install，走到这里说明启动顺序被改坏。
      // 记日志而不是静默：splash 不生效表现为用户可见的启动闪烁。
      Self.log.error("no root view controller yet; splash not attached")
      return
    }
    guard let splash = Self.makeSplashViewController() else { return }
    // 覆盖层必须盖满整屏（含安全区），所以这里仍取宿主视图的 bounds，
    // 覆盖层盖满整屏，不套用页面内容的安全区语义。
    splash.view.frame = host.view.bounds
    splash.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    // 只做视图覆盖，不能建立 VC 容器关系：host 是 UINavigationController，
    // 对它 addChild 会被当成一次 push（启动屏进栈 → 导航栏显形且 removeFromParent
    // 移不掉，表现为白屏 + 返回键）。
    host.view.addSubview(splash.view)
    state.withLock { $0.splashViewController = splash }
  }

  /// 淡出并移除（幂等）。旧实现的隐藏调用走这里；preventAutoHide 未调用时是
  /// no-op（此时由系统 launch storyboard 自己管显隐，不应凭空造一个 splash）。
  @MainActor
  func hide() {
    let (splash, fade, duration) = state.withLock {
      let splash = $0.splashViewController
      let fade = $0.fade
      let duration = $0.duration
      $0.splashViewController = nil
      return (splash, fade, duration)
    }
    guard let splash else { return }
    // 淡出前与已恢复的首屏对齐，避免暗色主题露出白色矩形。
    if let window = splash.view.window, window.overrideUserInterfaceStyle != .unspecified {
      splash.view.overrideUserInterfaceStyle = window.overrideUserInterfaceStyle
    }
    // 淡出用系统 UIView.animate：判据③的直接例子 —— 转场引擎那套包装在这里没有任何额外能力
    // （不可中断、不可拖拽），只是更绕。减弱动态效果时收敛到统一短淡出时长。
    let remove = {
      splash.view.removeFromSuperview()
    }
    let effectiveDuration = TiebaReduceMotion.isEnabled
      ? min(duration, TiebaReduceMotion.fadeDuration)
      : duration
    if fade && effectiveDuration > 0 {
      // 入口已 @MainActor：UIView.animate 与视图操作都在主 actor 上直接执行。
      UIView.animate(withDuration: effectiveDuration, animations: {
        splash.view.alpha = 0
      }, completion: { _ in
        remove()
      })
    } else {
      remove()
    }
  }

  // MARK: - 宿主 / storyboard

  /// key window 的 rootViewController。启动期 window 可能还没 key，
  /// 退到该 scene 的第一个 window（install 已把壳设成 rootViewController）。
  @MainActor
  private static func rootViewController() -> UIViewController? {
    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
      if let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first {
        return window.rootViewController
      }
    }
    return nil
  }

  /// storyboard 名沿用旧实现的查找方式：Info.plist 的 UILaunchStoryboardName，
  /// 缺省 "SplashScreen"（本仓 TiebaLite/SplashScreen.storyboard）。
  @MainActor
  private static func makeSplashViewController() -> UIViewController? {
    let name = Bundle.main.object(forInfoDictionaryKey: "UILaunchStoryboardName") as? String
      ?? "SplashScreen"
    guard Bundle.main.path(forResource: name, ofType: "storyboardc") != nil else {
      log.error("launch storyboard \(name, privacy: .public) missing from bundle; splash control disabled")
      return nil
    }
    return UIStoryboard(name: name, bundle: nil).instantiateInitialViewController()
  }
}
