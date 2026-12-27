// TiebaMoreSettingsViewController —— 更多设置
//
// 完整保留全部既有项与异步业务：通知检查频率（权限闸门 + 后台调度登记）、
// 缓存自动清理天数、最大缓存（写偏好 + 立即应用 Nuke 上限）、清除图片缓存、
// 重置所有设置、清除全部数据（KV / SQLite / Keychain / 通知 / 缓存 / 会话）、
// 关于入口与系统应用设置。危险操作走统一危险确认弹层；状态副标题现读真实偏好。
import Nuke
import UIKit
import UserNotifications

final class TiebaMoreSettingsViewController: TiebaSettingsPageController {
  private static let pollOptions: [(value: String, label: String)] = [
    ("30", "每 30 分钟"), ("60", "每 60 分钟"), ("120", "每 120 分钟"),
  ]
  private static let autoCleanOptions: [(value: String, label: String)] = [
    ("0", "关闭"), ("1", "每 1 天"), ("3", "每 3 天"), ("7", "每 7 天"),
    ("15", "每 15 天"), ("30", "每 30 天"),
  ]
  /// 缓存上限选项：文案里的数字用系统 Int.formatted()（locale 感知，1000 → 1,000）。
  private static let maxSizeOptions: [(value: String, label: String)] = [100, 200, 400, 1000].map {
    (value: String($0), label: "\($0.formatted()) MB")
  }
  /// 旧实现「清除全部数据」点名保留的旧搬运标记；本仓的一次性标记统一由
  /// TiebaKvStore.internalMarkerKeys 提供（clear 内部已强制保留）。
  private static let migrationKey = "@tiebalite:unified_migration_v1"
  nonisolated private static let legacyKvDatabase = "ExpoSQLiteStorage"

  private static let preferenceKeys: [String] = [
    "notificationPollMinutes", "cacheAutoCleanDays", "cacheMaxSizeMb",
  ]

  override var settingsScreenTitle: String? { "更多设置" }

  private var prefToken: TiebaPreferenceObservation?
  private var isBusy = false

  private var pollRow: TiebaSettingsPickerRow?
  private var autoCleanRow: TiebaSettingsPickerRow?
  private var maxSizeRow: TiebaSettingsPickerRow?
  private var usageRow: TiebaSettingsStaticValueRow?
  private var usageRequest = 0
  private var clearCacheRow: TiebaSettingsActionRow?
  private var resetAllRow: TiebaSettingsActionRow?
  private var clearAllRow: TiebaSettingsActionRow?

  override func viewDidLoad() {
    super.viewDidLoad()
    prefToken = TiebaPreferenceChange.observe(keys: Self.preferenceKeys) { [weak self] in
      self?.refreshSettingsValues()
    }
  }

  // MARK: - 内容

  override func makeSettingsContent() -> [UIView] {
    pollRow = nil
    autoCleanRow = nil
    maxSizeRow = nil
    clearCacheRow = nil
    resetAllRow = nil
    clearAllRow = nil

    let poll = TiebaPreferences.string(
      "notificationPollMinutes", allowed: Self.pollOptions.map(\.value), default: "30")
    let pollRow = TiebaSettingsPickerRow()
    pollRow.configure(
      id: "notificationPollMinutes",
      title: "消息检查频率",
      options: Self.pollOptions,
      selectedValue: poll
    )
    pollRow.onPick = { [weak self] value in self?.handlePollPick(value) }
    self.pollRow = pollRow
    let notificationSection = makeSettingsSection(
      title: "通知",
      footer: "后台任务检查未读消息的间隔；实际触发由系统统一调度，可能因省电策略延后。回到前台时也会在节流后补查一次。",
      card: TiebaSettingsCardView(rows: [pollRow])
    )

    let autoClean = Self.allowedNumber(
      "cacheAutoCleanDays", options: Self.autoCleanOptions, default: 0)
    let autoCleanRow = TiebaSettingsPickerRow()
    autoCleanRow.configure(
      id: "cacheAutoCleanDays",
      title: "自动清理缓存",
      detail: "启动时检查清理间隔，到期后清空图片缓存",
      options: Self.autoCleanOptions,
      selectedValue: TiebaPreferences.numberLiteral(autoClean)
    )
    autoCleanRow.onPick = { [weak self] value in self?.handleAutoCleanPick(value) }
    self.autoCleanRow = autoCleanRow

    let maxSize = Self.allowedNumber(
      "cacheMaxSizeMb", options: Self.maxSizeOptions, default: 400)
    let maxSizeRow = TiebaSettingsPickerRow()
    maxSizeRow.configure(
      id: "cacheMaxSizeMb",
      title: "磁盘缓存上限",
      options: Self.maxSizeOptions,
      selectedValue: TiebaPreferences.numberLiteral(maxSize)
    )
    maxSizeRow.onPick = { [weak self] value in self?.handleMaxSizePick(value) }
    self.maxSizeRow = maxSizeRow

    let clearCacheRow = TiebaSettingsActionRow()
    clearCacheRow.configure(
      title: "清除图片缓存", detail: nil, style: .destructive, showsChevron: false,
      enabled: !isBusy)
    clearCacheRow.onTap = { [weak self] in self?.confirmClearCache() }
    self.clearCacheRow = clearCacheRow
    let usage = TiebaSettingsStaticValueRow()
    usage.configure(title: "磁盘已使用", value: "正在计算…")
    usageRow = usage
    refreshUsage()
    let dataSection = makeSettingsSection(
      title: "图片缓存",
      footer: "容量仅统计图片磁盘缓存。清除时也会移除内存中的图片和缓存的吧头像，保留浏览记录、登录状态与设置。",
      card: TiebaSettingsCardView(rows: [usage, maxSizeRow, autoCleanRow, clearCacheRow])
    )

    let resetAllRow = TiebaSettingsActionRow()
    resetAllRow.configure(
      title: "重置所有设置", detail: nil, style: .destructive, showsChevron: false,
      enabled: !isBusy)
    resetAllRow.onTap = { [weak self] in self?.confirmResetAll() }
    self.resetAllRow = resetAllRow

    let clearAllRow = TiebaSettingsActionRow()
    clearAllRow.configure(
      title: "清除全部数据", detail: nil, style: .destructive, showsChevron: false,
      enabled: !isBusy)
    clearAllRow.onTap = { [weak self] in self?.confirmClearAll() }
    self.clearAllRow = clearAllRow
    let dangerSection = makeSettingsSection(
      title: "危险操作",
      footer: "以下操作不可撤销，请确认后再执行。",
      card: TiebaSettingsCardView(rows: [resetAllRow, clearAllRow])
    )

    let aboutRow = TiebaSettingsLinkRow()
    aboutRow.firesPressHaptic = false
    aboutRow.configure(
      title: "关于 贴吧Lite",
      detail: "版本信息、检查更新与仓库致谢",
      showsChevron: true
    )
    aboutRow.onTap = { TiebaSettingsForm.push(.settingsAbout) }

    let systemRow = TiebaSettingsActionRow()
    systemRow.configure(
      title: "系统应用设置",
      detail: "管理通知、权限等系统设置",
      style: .brand,
      showsChevron: false
    )
    systemRow.onTap = {
      guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
      UIApplication.shared.open(url)
    }
    let moreSection = makeSettingsSection(
      title: "系统设置",
      footer: nil,
      card: TiebaSettingsCardView(rows: [systemRow, aboutRow])
    )

    return [notificationSection, dataSection, moreSection, dangerSection]
  }

  /// 数值偏好白名单清洗：历史脏值/非选项值回退默认档，避免选择器显示不在选项内的数字。
  private static func allowedNumber(
    _ key: String, options: [(value: String, label: String)], default fallback: Double
  ) -> Double {
    let literal = TiebaPreferences.numberLiteral(TiebaPreferences.number(key, default: fallback))
    guard options.contains(where: { $0.value == literal }), let value = Double(literal),
      value.isFinite
    else { return fallback }
    return value
  }

  override func refreshSettingsValues() {
    pollRow?.setValue(
      TiebaPreferences.string(
        "notificationPollMinutes", allowed: Self.pollOptions.map(\.value), default: "30"))
    autoCleanRow?.setValue(
      TiebaPreferences.numberLiteral(
        Self.allowedNumber("cacheAutoCleanDays", options: Self.autoCleanOptions, default: 0)))
    maxSizeRow?.setValue(
      TiebaPreferences.numberLiteral(
        Self.allowedNumber("cacheMaxSizeMb", options: Self.maxSizeOptions, default: 400)))
  }

  // MARK: - 选择器

  private func handlePollPick(_ value: String) {
    guard let minutes = Double(value),
      Self.pollOptions.contains(where: { $0.value == value })
    else { return }
    guard writeNumber("notificationPollMinutes", minutes) else {
      refreshDisplayedValues()
      return
    }
    TiebaSceneHaptics.fire("toggle")
    // 与启动/回前台注册共用权限闸门：未授权时不为后台检查排程，避免无效唤醒。
    Task { @MainActor in
      let status = await TiebaNotificationCenter.shared.permissionStatus()
      guard TiebaForegroundNotifier.allowsDelivery(status) else {
        TiebaBackgroundSync.shared.cancelNotificationSync()
        return
      }
      do {
        // 读最新偏好：连续切换时晚到的任务不会把旧间隔写回排期。
        try TiebaBackgroundSync.shared.registerNotificationPoll(
          minutes: TiebaForegroundNotifier.preferredBackgroundMinutes)
      } catch {
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "后台调度登记失败，稍后会自动重试", style: .error)
      }
    }
  }

  private func handleAutoCleanPick(_ value: String) {
    guard Self.autoCleanOptions.contains(where: { $0.value == value }),
      let days = Double(value)
    else { return }
    guard writeNumber("cacheAutoCleanDays", days) else {
      refreshDisplayedValues()
      return
    }
    TiebaSceneHaptics.fire("toggle")
  }

  private func handleMaxSizePick(_ value: String) {
    guard Self.maxSizeOptions.contains(where: { $0.value == value }),
      let mb = Double(value)
    else { return }
    guard writeNumber("cacheMaxSizeMb", mb) else {
      refreshDisplayedValues()
      return
    }
    applyCacheLimit(mb: mb)
    TiebaSceneHaptics.fire("toggle")
  }

  private func refreshDisplayedValues() {
    refreshSettingsValues()
  }

  // MARK: - 确认（统一危险确认弹层）

  private func confirmClearCache() {
    guard !isBusy else { return }
    presentSettingsConfirm(
      title: "清除图片缓存",
      message: "图片与吧头像缓存将被清除（可在下次浏览时重新加载）；登录状态和应用设置不会被清除。",
      confirmLabel: "确定清除",
      destructive: true
    ) { [weak self] in
      self?.clearImageCache()
    }
  }

  private func confirmResetAll() {
    guard !isBusy else { return }
    presentSettingsConfirm(
      title: "重置所有设置",
      message: "这将恢复默认主题、偏好等，请重启应用以生效。",
      confirmLabel: "确定重置",
      destructive: true
    ) { [weak self] in
      self?.resetAllSettings()
    }
  }

  private func confirmClearAll() {
    guard !isBusy else { return }
    presentSettingsConfirm(
      title: "清除全部数据",
      message: "将清除登录状态、设置、历史、屏蔽数据与本地凭据，且不可恢复。",
      confirmLabel: "确定清除",
      destructive: true
    ) { [weak self] in
      self?.clearAllData()
    }
  }

  private func setBusy(_ busy: Bool) {
    if !busy { refreshUsage(flush: true) }
    isBusy = busy
    clearCacheRow?.setRowEnabled(!busy)
    resetAllRow?.setRowEnabled(!busy)
    clearAllRow?.setRowEnabled(!busy)
  }

  // MARK: - 缓存

  private func refreshUsage(flush: Bool = false) {
    usageRequest &+= 1
    let request = usageRequest
    guard let cache = TiebaNuke.pipeline.configuration.dataCache as? DataCache else {
      usageRow?.configure(title: "磁盘已使用", value: "不可用")
      return
    }
    Task { [weak self] in
      let bytes = await Task.detached(priority: .utility) {
        if flush { await cache.flush() }
        return cache.totalAllocatedSize
      }.value
      guard let self, request == self.usageRequest else { return }
      let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .binary)
      self.usageRow?.configure(title: "磁盘已使用", value: size)
    }
  }

  /// 内存档口径与启动同源（TiebaNuke.memoryLimitBytes，磁盘/4 夹 32–96MB）。
  private func applyCacheLimit(mb: Double) {
    let bytes = Int(max(0, mb) * 1024 * 1024)
    TiebaNuke.setCacheLimits(
      diskBytes: bytes,
      memoryBytes: TiebaNuke.memoryLimitBytes(forDiskBytes: bytes)
    )
  }

  /// 重置/清除偏好后把已下发的运行态同步回默认：主题与深浅、触觉总闸、底栏收纳、
  /// 图片缓存上限，并广播一次全量偏好刷新（在屏页的控件/配色随之回到默认档）。
  private func applyResetRuntimeDefaults() {
    let systemStyle = view.window?.windowScene?.traitCollection.userInterfaceStyle
      ?? traitCollection.userInterfaceStyle
    let dark = TiebaSettingsForm.isDark(systemIsDark: systemStyle == .dark)
    let accent = TiebaThemePalette.accent(
      themeName: TiebaThemePalette.themeName(dark: dark),
      customPrimary: TiebaPreferenceSnapshot.string("customPrimaryColor"),
      isDark: dark
    )
    TiebaSettingsForm.applyTheme(dark: dark, accentHex: accent)
    TiebaChrome.setChromeDarkMode(
      TiebaPreferences.bool("followSystemDarkMode", default: true) ? nil : dark
    )
    TiebaChrome.setHapticChromeHapticsEnabled(
      TiebaPreferences.bool("hapticFeedback", default: true)
    )
    TiebaNavigator.shared.setTabBarMinimizeEnabled(
      TiebaPreferences.bool("tabBarMinimizeEnabled", default: true)
    )
    applyCacheLimit(mb: TiebaPreferences.number("cacheMaxSizeMb", default: 400))
    TiebaPreferenceChange.post("")
    _ = TiebaChrome.forceNavBarLiquidGlass()
  }

  private func clearImageCache() {
    setBusy(true)
    Task { @MainActor [weak self] in
      // Nuke 内存+磁盘（唯一图片缓存栈）；吧头像缓存立即清内存/负缓存，SQLite 表与
      // 旧 KV 键由 TiebaForumAvatarCache.clearAll() 在后台清理；历史头像引用随后
      // 在写事务里擦除（记录本身保留），全部不阻塞主线程。
      TiebaNuke.clearCaches()
      TiebaGIFPlayer.purgeFrameCachesForMemoryWarning()
      TiebaForumAvatarCache.clearAll()
      let legacyRemoval = Task.detached(priority: .utility) {
        TiebaNuke.removeLegacyImageCacheDirectory()
        TiebaPhotoLibrary.sweepStaleTemporaryFiles(olderThan: 0)
      }
      do {
        _ = try await TiebaSQLite.shared.writeAsync(database: TiebaSQLite.mainDatabase) { db in
          if let detail = TiebaSQLiteCore.executeScript(
            db,
            """
              UPDATE visit_history SET author_portrait = '' WHERE type = 'thread';
              UPDATE visit_history SET avatar = '' WHERE type = 'forum';
              """
          ) {
            throw TiebaSQLiteError.statementFailed(detail)
          }
        }
        await legacyRemoval.value
        guard let self else { return }
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: "图片缓存已清除", style: .success)
        self.setBusy(false)
      } catch {
        await legacyRemoval.value
        guard let self else { return }
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(
          message: "缓存清理失败：\(TiebaErrorCopy.message(for: error))",
          style: .error
        )
        self.setBusy(false)
      }
    }
  }

  // MARK: - 重置 / 清除

  private func resetAllSettings() {
    setBusy(true)
    Task { @MainActor [weak self] in
      do {
        try await Task.detached(priority: .userInitiated) {
          try TiebaPreferences.resetAll()
          let prefixes = ["@tiebalite:blocked_word:", "@tiebalite:blocked_user:"]
          let legacyKeys = ["@tiebalite:blocked_words", "@tiebalite:blocked_users"]
          let keys = TiebaKvStore.shared.allKeys().filter { key in
            legacyKeys.contains(key) || prefixes.contains { key.hasPrefix($0) }
          }
          if !keys.isEmpty {
            try TiebaKvStore.shared.batchWrite(keys.map { (key: $0, value: nil) })
          }
          if TiebaSQLite.shared.databaseExists(named: Self.legacyKvDatabase) {
            try TiebaSQLite.shared.deleteDatabase(named: Self.legacyKvDatabase)
          }
        }.value
        guard let self else { return }
        self.applyResetRuntimeDefaults()
        TiebaBlockStore.clearMemoryCache()
        // 恢复默认后同步收掉后台派生状态：自动签到排期与签名偏好重置一致，
        // UserDefaults 轻量镜像（tab 顺序/更新节流/间隔）也回到默认。
        TiebaBackgroundSync.shared.cancelAutoSign()
        TiebaBackgroundSync.shared.cancelSignReminder()
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "tiebalite.native.tab_order")
        defaults.removeObject(forKey: "tiebalite.native.auto_sign_time")
        defaults.removeObject(forKey: "tiebalite.native.notification_interval_minutes")
        defaults.removeObject(forKey: "tiebalite.native.last_auto_update_check_at")
        // 通知检查间隔回到默认 30 分钟；未授权时不排程。
        Task { @MainActor in
          let status = await TiebaNotificationCenter.shared.permissionStatus()
          guard TiebaForegroundNotifier.allowsDelivery(status) else {
            TiebaBackgroundSync.shared.cancelNotificationSync()
            return
          }
          do {
            try TiebaBackgroundSync.shared.registerNotificationPoll(minutes: 30)
          } catch {
            TiebaStatusPill.shared.show(
              message: "后台调度登记失败，稍后会自动重试", style: .error)
          }
        }
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: "设置已重置", style: .success)
      } catch {
        guard self != nil else { return }
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(
          message: "重置失败：\(TiebaErrorCopy.message(for: error))",
          style: .error
        )
      }
      self?.setBusy(false)
    }
  }

  private func clearAllData() {
    setBusy(true)
    Task { @MainActor [weak self] in
      do {
        // 先等在途的反感吧后台写入落盘、收藏图片快照的防抖写清空并收尾，
        // 避免清 KV 后又被迟到的写复活。
        await TiebaAccountSyncService.flushPendingWrites()
        TiebaVisitHistoryStore.clearFavoriteImagesCache()
        let kv = TiebaKvStore.shared
        let preserveKeys = [Self.migrationKey]
        try await Task.detached(priority: .userInitiated) {
          try TiebaPreferences.resetAll()
          // 全清 KV（账号列表/元数据/历史引用/屏蔽项/缓存），保留一次性迁移标记：
          // 删了标记会让旧 MMKV 在下次启动被重新灌回来、或重跑孤儿登录态清理。
          try kv.clear(prefix: nil, preserveKeys: preserveKeys)
          TiebaPreferenceSnapshot.invalidateCache()
          // 旧实现遗留的独立 KV 库同样存有用户数据，随全清一并删除。
          if TiebaSQLite.shared.databaseExists(named: Self.legacyKvDatabase) {
            try TiebaSQLite.shared.deleteDatabase(named: Self.legacyKvDatabase)
          }
        }.value
        _ = try await TiebaSQLite.shared.writeAsync(database: TiebaSQLite.mainDatabase) { db in
          if let detail = TiebaSQLiteCore.executeScript(
            db, "DELETE FROM search_history; DELETE FROM visit_history;"
          ) {
            throw TiebaSQLiteError.statementFailed(detail)
          }
        }
        // 凭据删除不读 KV（走查 D13-1）：上面的 KV 全清已把 account_list 删掉，
        // 旧实现靠它枚举每账号凭据，恒枚举为空 ⇒ Keychain 残留。现在按 Keychain 自己的
        // account 名枚举，两行的先后顺序不再影响结果。
        _ = await TiebaCookieStore.clearAll()
        TiebaSession.clearAllCredentials()
        TiebaBackgroundSnapshot.shared.clear()
        TiebaFollowedForums.invalidate()
        TiebaBackgroundSync.shared.cancelAll()
        // cancelAll 只撤 BGTask 与两个排期键；按账号的未读基线/签到记录、退避档
        // 与轻量镜像同样只在 UserDefaults，不清会残留旧账号数据（同账号再登录沿用旧基线）。
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("tiebalite.native.") {
          defaults.removeObject(forKey: key)
        }
        TiebaNuke.clearCaches()
        TiebaGIFPlayer.purgeFrameCachesForMemoryWarning()
        TiebaForumAvatarCache.clearAll()
        TiebaBlockStore.clearMemoryCache()
        TiebaPageCache.shared.clearDiskCache()
        TiebaSearchAPI.clearThreadPageCache()
        TiebaMessageCaches.clearAll()
        TiebaSquareCaches.clearAll()
        TiebaVisitHistoryStore.clearFavoriteImagesCache()
        TiebaAccountSyncService.resetLocalCache()
        await Task.detached(priority: .utility) {
          TiebaNuke.removeLegacyImageCacheDirectory()
          TiebaPhotoLibrary.sweepStaleTemporaryFiles(olderThan: 0)
        }.value
        TiebaNavigator.shared.setTabBadge(index: 2, text: "")
        self?.applyResetRuntimeDefaults()
        // 清会话后通知在屏页（关注页/账号页/前台轮询）同步退出登录态并撤下角标基线。
        NotificationCenter.default.post(name: TiebaSession.didChangeNotification, object: nil)
        // 已投递/待投递的本地通知可能含旧账号消息内容与深链：一并清掉，角标归零。
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        Task { await TiebaNotificationCenter.shared.setBadge(0) }
        guard self != nil else { return }
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: "已清除全部数据", style: .success)
      } catch {
        guard self != nil else { return }
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(
          message: "清除失败：\(TiebaErrorCopy.message(for: error))",
          style: .error
        )
      }
      self?.setBusy(false)
    }
  }
}
