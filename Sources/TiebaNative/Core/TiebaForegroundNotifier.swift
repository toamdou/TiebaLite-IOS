import Foundation
import UIKit
import UserNotifications
import os

/// 前台消息轮询（旧实现轮询器的原生等价物）。
///
/// 工作体直接复用 TiebaBackgroundSync.performNotificationSync()——与
/// BGAppRefreshTask 走同一份逻辑、同一份 uid 基线，这里只补「回前台触发一次」
/// 与「未读角标回填」两层。定时轮询由系统后台任务负责（BGTask），前台不再
/// 常驻 Timer：didBecomeActive 已经天然覆盖"用户回来看消息"的时机。
@MainActor
final class TiebaForegroundNotifier {
  static let shared = TiebaForegroundNotifier()
  private static let log = Logger(subsystem: "com.tiebalite.app", category: "notifier")
  /// 前台消息轮询最小间隔：回前台/切 tab 频繁触发时最多每 2 分钟打一次 /c/s/msg。
  private static let minimumPollInterval: TimeInterval = 120
  /// 失败后的短冷却，防止首次失败时连续前台回调重复打网络。
  private static let failureRetryCooldown: TimeInterval = 30

  private var started = false
  private var polling = false
  /// 上次轮询所属 uid：登出后 TiebaSession 已清空快照，只有这里还知道该清谁的基线。
  private var lastKnownUid = ""
  private var lastSuccessfulSyncAt: TimeInterval = 0
  private var lastAttemptAt: TimeInterval = 0
  private var sessionObserver: NSObjectProtocol?

  private init() {}

  func start() {
    guard !started else { return }
    started = true
    sessionObserver = NotificationCenter.default.addObserver(
      forName: TiebaSession.didChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.syncBackgroundRegistration() }
    }
    if UIApplication.shared.applicationState == .active {
      // 冷启动首次立即拉一次；随后的 sceneDidBecomeActive 会被 started/在飞/
      // 时间窗节流挡住，不会双发。
      poll(force: true)
    }
  }

  /// sceneDidBecomeActive 转发（AppDelegate → TiebaAppBootstrap）。start() 尚未
  /// 跑完时交给 start() 的 active 分支补首次轮询，避免冷启动双发；热启动回前台
  /// 按「距上次成功同步 ≥2 分钟」节流。
  func handleDidBecomeActive() {
    guard started else { return }
    poll()
  }

  private func syncBackgroundRegistration() {
    guard TiebaSession.isLoggedIn else {
      TiebaBackgroundSync.shared.cancelNotificationSync()
      // 旧实现的 clearNotificationBaseline(previousUid)：清基线，重新登录后
      // 登出期间的增量才会再提醒一次（同 uid 再登录时基线不会残留）。
      if !lastKnownUid.isEmpty {
        TiebaBackgroundSync.shared.clearNotificationCounts(uid: lastKnownUid)
        lastKnownUid = ""
      }
      lastSuccessfulSyncAt = 0
      lastAttemptAt = 0
      TiebaAppHooks.setTabBadge(index: TiebaTabIndex.notifications, text: "")
      Task { await TiebaNotificationCenter.shared.setBadge(0) }
      return
    }
    Task {
      let status = await TiebaNotificationCenter.shared.permissionStatus()
      // 权限查询在途期间可能已登出或撤销授权：先复核登录态再注册；
      // 未授权则撤销已有后台轮询（不能保留上一个账号登记的 BGTask）。
      guard TiebaSession.isLoggedIn else { return }
      guard Self.allowsDelivery(status) else {
        TiebaBackgroundSync.shared.cancelNotificationSync()
        return
      }
      try? TiebaBackgroundSync.shared.registerNotificationPoll(minutes: Self.preferredBackgroundMinutes)
      self.poll(force: true)
    }
  }

  /// 授权状态 → 是否允许投递（granted/provisional/ephemeral 同判）。
  /// nonisolated：启动延迟段（非主 actor）也要用它决定后台注册去留。
  nonisolated static func allowsDelivery(_ status: UNAuthorizationStatus) -> Bool {
    status == .authorized || status == .provisional || status == .ephemeral
  }

  /// 后台 BGTask 间隔 = 偏好 notificationPollMinutes（设置页 30/60/120，坏值 30）。
  nonisolated static var preferredBackgroundMinutes: Double {
    let raw = TiebaPreferences.number("notificationPollMinutes", default: 30)
    return raw == 60 || raw == 120 ? raw : 30
  }

  private func poll(force: Bool = false) {
    guard !polling, UIApplication.shared.applicationState == .active else { return }
    // 自动消息同步也是投机网络：低电量/离线/低数据模式跳过，等条件恢复再由前台触发。
    guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
    let network = TiebaNetworkMonitor.shared.snapshot()
    guard network.isConnected, !network.isConstrained else { return }
    let snapshot = TiebaBackgroundSnapshot.shared
    let uid = snapshot.uid
    if uid != lastKnownUid {
      // 账号切换/登出：旧账号的成功时间不能节流新账号的首次同步，角标也先按新账号
      // 的已存计数重算（没有基线就清空），不能把上一个账号的未读数留在底栏。
      lastKnownUid = uid
      lastSuccessfulSyncAt = 0
      lastAttemptAt = 0
      refreshTabBadge()
    }
    guard !snapshot.bduss.isEmpty else {
      if !snapshot.hasAttemptedLoad { snapshot.requestLoad() }
      refreshTabBadge()
      return
    }
    let now = ProcessInfo.processInfo.systemUptime
    if !force {
      if lastSuccessfulSyncAt > 0, now - lastSuccessfulSyncAt < Self.minimumPollInterval {
        refreshTabBadge()
        return
      }
      if lastAttemptAt > 0, now - lastAttemptAt < Self.failureRetryCooldown {
        return
      }
    }
    polling = true
    lastAttemptAt = now
    Task { @MainActor in
      defer { self.polling = false }
      do {
        try await TiebaBackgroundSync.shared.performNotificationSync()
      } catch {
        Self.log.error("foreground poll failed: \(String(describing: error), privacy: .public)")
        return
      }
      self.lastSuccessfulSyncAt = ProcessInfo.processInfo.systemUptime
      self.refreshTabBadge()
    }
  }

  /// 未读数 → 消息 tab 角标（旧实现由 notificationStore 订阅下发；原生侧
  /// 消息页自己的 markSeen 也写同一处）。
  private func refreshTabBadge() {
    let uid = TiebaBackgroundSnapshot.shared.uid
    // 无 uid / 无该账号计数基线 ⇒ 清空角标（否则切号/登出后旧账号未读数会残留）。
    guard !uid.isEmpty,
      let counts = TiebaBackgroundSync.shared.getNotificationCounts(uid: uid)
    else {
      TiebaAppHooks.setTabBadge(index: TiebaTabIndex.notifications, text: "")
      return
    }
    let total = counts["total"] as? Int ?? 0
    TiebaAppHooks.setTabBadge(
      index: TiebaTabIndex.notifications,
      text: total > 99 ? "99+" : (total > 0 ? String(total) : "")
    )
  }
}
