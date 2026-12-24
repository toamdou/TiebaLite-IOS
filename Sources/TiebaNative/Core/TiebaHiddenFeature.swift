// TiebaHiddenFeature —— 关于页隐藏功能（版本号连点 5 次解锁）
//
// 状态统一落在既有偏好层（TiebaPreferences → TiebaPreferenceSnapshot /
// TiebaKvStore）：读路径走进程内读缓存（带锁，主线程/网络线程均可直接调用，
// 首次之后为纯内存点查），写路径由统一偏好层落盘并广播，不引入第二套存储。
import Foundation

/// 隐藏功能状态与开关。线程安全：无可变静态状态，全部读写经
/// TiebaPreferenceSnapshot 的锁保护缓存 / TiebaKvStore 的串行化连接。
enum TiebaHiddenFeature {
  /// 是否已解锁（关于页版本号连点 5 次）。
  static let unlockedPreferenceKey = "hiddenFeatureUnlocked"
  /// 是否启用旧版 userpost 客户端版本（`_client_version = "8.0.0"`）拉取用户历史动态。
  static let legacyUserPostPreferenceKey = "legacyUserPostEnabled"

  /// 解锁状态，默认关闭。
  static var isUnlocked: Bool {
    TiebaPreferences.bool(unlockedPreferenceKey, default: false)
  }

  /// 解锁隐藏功能（幂等）；返回最终是否已解锁（写盘失败时调用方不应提示成功）。
  /// 解锁前清理可能残留/被篡改的旧版接口开关，避免解锁瞬间静默启用隐藏协议。
  @discardableResult
  static func unlock() -> Bool {
    if isUnlocked { return true }
    if TiebaPreferences.bool(legacyUserPostPreferenceKey, default: false),
      !TiebaPreferences.set(legacyUserPostPreferenceKey, bool: false)
    {
      return false
    }
    return TiebaPreferences.set(unlockedPreferenceKey, bool: true)
  }

  /// 写入旧版 userpost 开关；返回是否成功（调用方可据此让开关回弹）。
  /// 同值写幂等：快速连点/状态回放不重复落盘与广播（避免在屏页面无谓重载/重拉）。
  /// 未解锁时不允许开启隐藏能力。
  @discardableResult
  static func setLegacyUserPostEnabled(_ enabled: Bool) -> Bool {
    if enabled && !isUnlocked { return false }
    if TiebaPreferences.bool(legacyUserPostPreferenceKey, default: false) == enabled { return true }
    return TiebaPreferences.set(legacyUserPostPreferenceKey, bool: enabled)
  }

  /// 是否启用旧版 userpost 客户端版本（`_client_version = "8.0.0"`），默认关闭。
  /// 持久化在偏好层，跨启动保留；可由任意线程读取（网络层组装请求时直接调用）。
  /// 仅在隐藏功能已解锁时生效，防止未解锁/被篡改的偏好直接触发旧协议。
  static var legacyUserPostEnabled: Bool {
    get { isUnlocked && TiebaPreferences.bool(legacyUserPostPreferenceKey, default: false) }
    set { _ = setLegacyUserPostEnabled(newValue) }
  }
}
