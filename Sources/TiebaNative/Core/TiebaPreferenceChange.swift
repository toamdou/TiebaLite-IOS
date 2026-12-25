// 偏好写入的唯一广播口（旧实现偏好存储的订阅语义）：写成功即发一次，
// 在屏页面订阅后立刻刷新 —— 不再靠"下次出现时现读偏好"兜着。
import Foundation

extension Notification.Name {
  static let tiebaPreferenceDidChange = Notification.Name("TiebaPreferenceDidChange")
}

/// 偏好订阅句柄：**持有即订阅，释放即注销**（RAII）。
///
/// 旧实现把 `NotificationCenter.addObserver` 返回的裸 token 直接交给调用方，
/// 注销全靠每个页面在 deinit 里手写 `removeObserver` —— 漏写一处就是订阅泄漏
/// （闭包活得比页面久，回调还可能打到已销毁的 UI）。现在观察者 token 收进本对象：
/// `deinit` 自动 remove，调用方即使忘记注销也不会泄漏。
///
/// 兼容性：现有调用点把返回值存进 `NSObjectProtocol?` 属性、deinit 里仍保留了
/// `NotificationCenter.default.removeObserver(prefToken)`。`TiebaPreferenceObservation`
/// 继承 `NSObject` 因此满足 `NSObjectProtocol` 赋值；对未注册为 observer 的对象调
/// `removeObserver` 是 no-op，真正的注销由本对象的 `deinit` 完成（属性释放与
/// 页面 deinit 同步发生），两套写法互不冲突。
final class TiebaPreferenceObservation: NSObject {
  /// NotificationCenter 返回的观察者 token；invalidate/deinit 时注销。
  private var observer: NSObjectProtocol?
  private let lock = NSLock()

  init(observer: NSObjectProtocol) {
    self.observer = observer
  }

  /// 显式注销（幂等）。正常路径不需要调用：释放句柄即自动注销。
  func invalidate() {
    lock.lock()
    let token = observer
    observer = nil
    lock.unlock()
    if let token { NotificationCenter.default.removeObserver(token) }
  }

  deinit {
    // deinit 里不能调用会再次触发 deinit 的逻辑；这里只 remove 一次，安全。
    invalidate()
  }
}

/// 把主队列回调转交给 NotificationCenter 的 @Sendable block。
/// 不可变盒子：block 由 `queue: .main` 在主线程同步调用，handler 只在该次调用里
/// 使用、从不由别的线程并发访问；@unchecked Sendable 声明的就是这条主队列纪律。
private final class TiebaPreferenceHandlerBox: @unchecked Sendable {
  let handler: () -> Void

  init(_ handler: @escaping () -> Void) {
    self.handler = handler
  }
}

private final class TiebaPreferenceKeyHandlerBox: @unchecked Sendable {
  let handler: (String) -> Void

  init(_ handler: @escaping (String) -> Void) {
    self.handler = handler
  }
}

enum TiebaPreferenceChange {
  private static let keyUserInfoKey = "key"

  /// 偏好键（与 KV 键同名，不带 `tiebalite_preferences:` 前缀）。
  static func post(_ key: String) {
    NotificationCenter.default.post(
      name: .tiebaPreferenceDidChange,
      object: nil,
      userInfo: [keyUserInfoKey: key]
    )
  }

  /// 订阅某个键（key == nil = 任意键；空串 = 全量刷新，任何订阅都收到）。
  /// 返回句柄释放即失效。
  ///
  /// 回调仍在主队列（`queue: .main`）：偏好写入可能发生在后台（同步/导入路径），
  /// 页面刷新订阅不允许被扔到任意线程。token 由 `TiebaPreferenceObservation` 托管，
  /// 调用方无需（也不能）再手动注销。
  static func observe(key: String? = nil, _ handler: @escaping () -> Void) -> TiebaPreferenceObservation {
    let box = TiebaPreferenceHandlerBox(handler)
    let observer = NotificationCenter.default.addObserver(
      forName: .tiebaPreferenceDidChange,
      object: nil,
      queue: .main
    ) { note in
      guard let changed = note.userInfo?[keyUserInfoKey] as? String else { return }
      guard key == nil || changed.isEmpty || key == changed else { return }
      box.handler()
    }
    return TiebaPreferenceObservation(observer: observer)
  }

  /// 订阅一组键（任一变化或全量刷新即回调一次）。返回句柄释放即失效。
  static func observe(keys: [String], _ handler: @escaping () -> Void) -> TiebaPreferenceObservation {
    let box = TiebaPreferenceHandlerBox(handler)
    let observer = NotificationCenter.default.addObserver(
      forName: .tiebaPreferenceDidChange,
      object: nil,
      queue: .main
    ) { note in
      guard let changed = note.userInfo?[keyUserInfoKey] as? String else { return }
      guard changed.isEmpty || keys.contains(changed) else { return }
      box.handler()
    }
    return TiebaPreferenceObservation(observer: observer)
  }

  /// 同 observe(keys:)，但把本次变化的键（全量刷新时为空串）交给回调：
  /// 需要区分「只影响 chrome 的键」与「影响行模型几何的键」的页面用。
  static func observeKey(
    keys: [String],
    _ handler: @escaping (String) -> Void
  ) -> TiebaPreferenceObservation {
    let box = TiebaPreferenceKeyHandlerBox(handler)
    let observer = NotificationCenter.default.addObserver(
      forName: .tiebaPreferenceDidChange,
      object: nil,
      queue: .main
    ) { note in
      guard let changed = note.userInfo?[keyUserInfoKey] as? String else { return }
      guard changed.isEmpty || keys.contains(changed) else { return }
      box.handler(changed)
    }
    return TiebaPreferenceObservation(observer: observer)
  }
}
