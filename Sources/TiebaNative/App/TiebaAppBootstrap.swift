import BackgroundTasks
import Foundation
import UIKit
import os

/// 纯原生启动路径。
///
/// 调用点：AppDelegate 的 didFinishLaunching（installLaunchHandlers）、
/// scene(_:willConnectTo:)（start，建壳后、makeKeyAndVisible 前）与 scene 生命周期
/// 回调（sceneDidBecomeActive / sceneDidEnterBackground）。
/// 首帧前只保留"会话快照读入内存"这一项 IO，其余全部进延迟段。
/// 本文件**只读偏好**（不写）。
@MainActor
public final class TiebaAppBootstrap {
  public static let shared = TiebaAppBootstrap()
  /// nonisolated：延迟段的非主 actor 代码也要打日志（Logger 本身 Sendable）。
  nonisolated private static let log = Logger(subsystem: "com.tiebalite.app", category: "bootstrap")

  /// 底部「消息」tab 下标（未读角标挂它，与 TiebaNavigator 的 tabNames 同序）。
  /// 常量本体在 Core/Routing/TiebaTabIndex.swift —— 后台通知器（Core）也要用，
  /// 不能让下层反向依赖 App 层，所以这个路由事实放在最底层；这里只是转发。
  static let notificationsTabIndex = TiebaTabIndex.notifications

  private weak var window: UIWindow?
  private var started = false
  /// 系统外观变化 → 跟随模式下重刷主题（iOS 17 registerForTraitChanges）。
  private var traitRegistration: UITraitChangeRegistration?
  /// 应用级外观/触觉/底栏收纳偏好 → 回灌原生壳（含恢复默认的全量刷新）。
  private var preferenceObserver: TiebaPreferenceObservation?
  /// 自动检测更新：同会话只跑一次（与旧实现的内存节流同义）。
  private var autoUpdateChecked = false

  /// 原生壳直接消费的偏好键：任一写入（含设置页、恢复默认、旧数据导入）都应重刷。
  private static let chromePreferenceKeys = [
    "followSystemDarkMode", "lightTheme", "darkTheme", "customPrimaryColor",
    "toolbarPrimaryColor", "statusBarFontDark", "hapticFeedback", "tabBarMinimizeEnabled",
  ]

  private init() {}

  // MARK: - 入口

  /// launch 阶段（AppDelegate.didFinishLaunching）必须完成的两件事，缺一即静默失效：
  /// BGTask 的 launch handler 必须在启动结束前注册；UNUserNotificationCenter 的
  /// delegate 必须早于 scene 回调（冷启动点通知的响应只在 launch 阶段可达）。
  public func installLaunchHandlers() {
    // 侧载覆盖安装后的数据库升级必须与首帧/登录态读取解耦：这里只调度，
    // 迁移在 utility 队列完成；页面缓存表迁移好之前自动 miss，关注列表等
    // 登录态数据继续从旧 KV 表读取，不等备份/DDL。
    TiebaDatabaseSchema.startBackgroundMigration()
    TiebaNotificationCenter.shared.install()
    registerBackgroundTask(TiebaBackgroundSync.notificationTaskIdentifier)
    registerBackgroundTask(TiebaBackgroundSync.autoSignTaskIdentifier)
  }

  /// 模拟器守卫：BGTaskScheduler 注册在模拟器不可用（同 submit）。
  ///
  /// ⚠️ `nonisolated` 是必需的，不是风格问题：launch handler 由 BGTaskScheduler 在
  /// **后台队列**上调用（真机崩溃报告实证：BGTaskScheduler _runTask: →
  /// closure #1 in registerBackgroundTask → swift_task_checkIsolated →
  /// dispatch_assert_queue_fail，SIGTRAP，2026-09-13 两次）。本类是 @MainActor，
  /// 闭包会被推断成 @MainActor，于是运行期隔离检查在后台队列上直接崩；标
  /// nonisolated 后闭包不再继承主 actor，而 handle(_:) 本身是非隔离方法
  /// （TiebaBackgroundSync 用 @unchecked Sendable 声明线程纪律），无需跳主线程。
  private nonisolated func registerBackgroundTask(_ identifier: String) {
    #if targetEnvironment(simulator)
    return
    #else
    BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
      TiebaBackgroundSync.shared.handle(task)
    }
    #endif
  }

  public func start(in window: UIWindow) {
    guard !started else { return }
    started = true
    let bootStart = ProcessInfo.processInfo.systemUptime
    self.window = window

    // 首帧前登记导航栏外观和滚动关联。
    TiebaChrome.installNavBarChromeHooks()
    TiebaChrome.markChromeDirty()
    TiebaChrome.scheduleChromeTick()

    // 首帧前只留零 I/O 的挂载：trait 观察、启动图、内存告警观察。
    // [P1 冷启 I/O] 持久化会话读（Keychain IPC）、偏好点查（首次读会触发 SQLite
    // 打开/建库）都挪到首帧后的一跳主队列里：启动图已 preventAutoHide、280ms 后
    // 才淡出，这一跳在淡出前完成，用户看不见；同时深链压栈（applyLaunchRouteIfNeeded
    // 自带 1.5s 延迟）与 selectTab 仍在同一跳里先于深链落地，不会被顶掉。
    observeTraitChanges(on: window)
    startSplash()
    TiebaPerformanceCenter.shared.start()
    TiebaPerformanceCenter.shared.refreshContext(window: window)
    NotificationCenter.default.addObserver(forName: TiebaSession.didChangeNotification, object: nil, queue: nil) { _ in
      TiebaThreadAPI.purgeDecodedPages()
    }
    NotificationCenter.default.addObserver(forName: TiebaPerformanceCenter.stateDidChange, object: nil, queue: .main) { _ in
      if TiebaNuke.prefetchLimit(2) < 2 { TiebaNuke.stopSpeculativeLoads() }
      MainActor.assumeIsolated { TiebaFeedBitmapStore.shared.applyMemoryBudget() }
      Task { await TiebaAnimatedImageSourceStore.shared.trimToCapacity() }
      Self.budgetQueue.async {
        Self.applyCacheLimits()
        TiebaPageCache.shared.applyMemoryBudget()
        TiebaThreadAPI.applyDecodedBudget()
        TiebaRowMetrics.shared.applyMemoryBudget()
        TiebaSimpleRowMetrics.shared.applyMemoryBudget()
      }
    }
    TiebaPerformanceMetrics.shared.installMetricSubscriber()
    installMemoryWarningObserver()
    observeLegacyImportFinish()
    observePreferenceChanges()

    DispatchQueue.main.async {
      Task { @MainActor in
        // Keychain 装载与 KV 预热并行（都在后台任务）：Keychain IPC/解压/JSON 解码
        // 不在主线程；两者都完成后再应用启动偏好，避免旧 MMKV 导入拖住首帧。
        async let snapshotLoaded: Void = TiebaBackgroundSnapshot.shared.loadIfNeededAsync()
        // [P3 冷启 I/O] 先把 TiebaKvStore 的 open（建库 + 建表 + WAL）挪到后台
        // 预热，随后主线程的偏好读直接命中已打开的连接。旧 MMKV 全量导入已在
        // 后台独立进行，不再 await；导入完成会广播通知刷新偏好。
        await TiebaKvStore.prewarm()
        await snapshotLoaded
        // 老版本只有 KV 里的 tab 顺序：后台迁到 UserDefaults 并重排已建好的
        // tab，install 阶段本身不读 KV。
        await TiebaNavigator.shared.migrateLegacyTabOrderIfNeeded()
        // 主题/偏好：SQLite 点查（此时库已预热，不再触发开库）。必须早于深链压栈。
        self.applyBootPreferences()
        TiebaSplashController.shared.hide()
        TiebaPerformanceMetrics.shared.record("launch.splashRemoved", duration: ProcessInfo.processInfo.systemUptime - bootStart)
        #if DEBUG
        // 无头验证入口（DEBUG 专用；release 不包含环境变量门控的自动化代码）。
        self.applyLaunchRouteIfNeeded()
        #endif
        // 其余启动项（僵尸会话清理 / 描述符解析 / 磁盘清扫 / 后台任务重排）
        // 全部离开主线程：@MainActor 类里的 Task{} 会继承主 actor，必须显式 detached。
        Task.detached(priority: .utility) { await TiebaAppBootstrap.runDeferredWork() }
      }
    }
  }

  /// 无头验证入口（仅 DEBUG）：`simctl launch <udid> <bundle> -TiebaRoute forum/iphone`
  /// 直接走 navigator 的深链解析，绕过 `simctl openurl` 在 iOS 26 上弹出的
  /// "在 TiebaLite 中打开？"系统确认框（无头模拟器里没人能点它）。
  ///
  /// 延迟 1.5s：等 splash 收起、根控制器完成首次布局，否则压栈会被随后的
  /// selectTab/popToRoot 顶掉。参数值就是深链 host+path（不含 scheme），
  /// 与 `tiebalite://<host>/<path>` 同构。
  #if DEBUG
  private func applyLaunchRouteIfNeeded() {
    let env = ProcessInfo.processInfo.environment
    guard env["TIEBA_UI_TEST"] == "1" else { return }
    if env["TIEBA_UI_TEST_UNLOCK_HIDDEN"] == "1" { TiebaHiddenFeature.unlock() }
    TiebaUIAutopilot.startIfNeeded()
    let args = ProcessInfo.processInfo.arguments
    // -TiebaRoutePath：直接按内部路由表解析并压栈（深链语法没覆盖的页面，如
    // settings/habit，仅供无头验证用）。优先级高于 -TiebaRoute。
    if let flag = args.firstIndex(of: "-TiebaRoutePath"), flag + 1 < args.count {
      let path = args[flag + 1]
      // 调用点已在 `start` 的异步启动段末尾（壳已挂窗、`applyBootPreferences`
      // 已下发，不会再被随后的 selectTab/popToRoot 顶掉），无需再叠 1.5s 定时：
      // 冷启动（数据库/快照预热）本就耗时，再延 1.5s 会让启动验证截图拍在压栈前。
      let route = TiebaRouteTable.parse(path: path) ?? .notFound(path: path)
      _ = TiebaNavigator.shared.navigate(route)
      return
    }
    guard let flag = args.firstIndex(of: "-TiebaRoute"), flag + 1 < args.count else { return }
    let route = args[flag + 1]
    guard let url = URL(string: "tiebalite://" + route) else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
      _ = TiebaNavigator.shared.open(url: url)
    }
  }
  #endif

  // MARK: - scene 生命周期（AppDelegate 转发）
  /// 回前台：触觉引擎预热、分享面板预热、前台消息轮询。
  /// ⚠️ 这里**只做准备、不刷新数据**：列表的新数据一律由用户显式动作拉
  /// （下拉刷新 / 底栏重选 / 错误页重试），别在 scene 回调里长刷新路径。
  public func sceneDidBecomeActive() {
    TiebaPerformanceCenter.shared.refreshContext(window: window)
    TiebaPerformanceCenter.shared.setBackground(false)
    if TiebaPreferences.bool("hapticFeedback", default: true) { TiebaSceneHaptics.warmUp() }
    // 系统分享面板的首次构建要等系统查分享扩展（见 TiebaShareSheet.prewarm）：
    // 回前台先付掉，别让它落在用户点分享那一刻。延迟 1s = 让前台转场先跑完
    // （预热是纯主线程构建，不跟转场抢帧）；预热一次即常驻本进程。
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(1))
      TiebaShareSheet.prewarm()
    }
    TiebaForegroundNotifier.shared.handleDidBecomeActive()
  }

  /// 进后台：触觉引擎销毁省电。
  public func sceneDidEnterBackground() {
    TiebaPerformanceCenter.shared.setBackground(true)
    TiebaSceneHaptics.shutdown()
  }

  // MARK: - 同步启动项（首帧前）

  private func applyBootPreferences() {
    applyTheme()
    TiebaChrome.setHapticChromeHapticsEnabled(
      TiebaPreferences.bool("hapticFeedback", default: true)
    )
    TiebaNavigator.shared.setTabBarMinimizeEnabled(
      TiebaPreferences.bool("tabBarMinimizeEnabled", default: true)
    )
    // [P1 冷启 I/O] 图片缓存上限不在这里设：内存档偏低时 setCacheLimits 会同步
    // 触发 DataCache.sweep()（全目录磁盘遍历），已挪进延迟段（runDeferredWork）。
    applyStartTab()
  }

  /// 主题 → 原生壳（tint/navTint/背景/状态栏/窗口底色）。原生页面各自出现时
  /// 也会重刷，这里补的是「冷启动到首次进入设置页」之间的窗口。
  private func applyTheme() {
    let followSystem = TiebaPreferences.bool("followSystemDarkMode", default: true)
    let dark = TiebaSettingsForm.isDark(systemIsDark: systemIsDark)
    let themeName = TiebaThemePalette.themeName(dark: dark)
    let accent = TiebaThemePalette.accent(
      themeName: themeName,
      customPrimary: TiebaPreferenceSnapshot.string("customPrimaryColor"),
      isDark: dark
    )
    TiebaSettingsForm.applyTheme(dark: dark, accentHex: accent)
    // 跟随模式必须下发 nil：具体值会锁死窗口 trait，系统切换不再生效
    // （与旧实现"清空外观覆盖"的判据相同）。
    // ⚠️ 这是**全应用唯一的深浅决策点**（连同设置页 applyChrome 的同一条）：
    // 落点是窗口级 override（TiebaChrome.setChromeDarkMode 同步写），栏/底栏/
    // 宿主/表单都不再各自写 override，随窗口继承。
    TiebaChrome.setChromeDarkMode(followSystem ? nil : dark)
  }

  /// 系统外观：新窗口自己的 trait 在 makeKeyAndVisible 前还是 unspecified，
  /// 必须问 scene（它随屏幕解析）。
  private var systemIsDark: Bool {
    let style = window?.windowScene?.traitCollection.userInterfaceStyle
      ?? window?.traitCollection.userInterfaceStyle
      ?? .light
    return style == .dark
  }

  /// 启动默认页（设置→使用习惯→首页）。首帧前应用：冷启动深链已在
  /// `start(in:)` 返回后同步落地（可能压栈或切了别的 tab），交给 navigator 的
  /// `applyStartTab` 协调：不会像 selectTab 那样 popToRoot 顶掉深链，也不覆盖
  /// 深链已经切到的 tab。
  private func applyStartTab() {
    let startTab = TiebaPreferences.string("startTab", default: "index")
    guard let index = TiebaRouteTable.tabNames.firstIndex(of: startTab), index > 0 else { return }
    TiebaNavigator.shared.applyStartTab(index)
  }

  /// 图片缓存上限（设置→最大缓存大小，默认 400MB）。内存档口径见
  /// TiebaNuke.memoryLimitBytes(forDiskBytes:)（磁盘/4 夹 32–96MB，唯一一份公式）。
  ///
  /// [P1 冷启 I/O] nonisolated static：`setCacheLimits` 线程安全（Nuke 内部锁），
  /// 但缩容分支会同步 `dataCache.sweep()` 全目录扫描 —— 必须离开首帧主线程执行，
  /// 由 runDeferredWork（协作线程池）调用；设置页改档仍走自己的主线程路径（用户
  /// 主动动作，那次 sweep 是预期成本）。
  private nonisolated static let budgetQueue = DispatchQueue(label: "tieba.memory.budget", qos: .utility)
  private nonisolated static func applyCacheLimits() {
    let mb = max(0, TiebaPreferences.number("cacheMaxSizeMb", default: 400))
    let bytes = Int(mb * 1024 * 1024)
    let budget = TiebaPerformanceCenter.currentSnapshot().budget
    TiebaNuke.setCacheLimits(
      diskBytes: bytes,
      memoryBytes: min(TiebaNuke.memoryLimitBytes(forDiskBytes: bytes), budget.staticImageBytes)
    )
  }

  /// 首选在主题和默认页就绪时淡出。存储响应慢时仍按原启动时长放行。
  private func startSplash() {
    TiebaSplashController.shared.setOptions(fade: true, durationMs: 280)
    TiebaSplashController.shared.preventAutoHide()
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(280))
      TiebaSplashController.shared.hide()
    }
  }

  private func observeTraitChanges(on window: UIWindow) {
    // 跟随系统模式的实时切换链（这里是唯一入口）：窗口 trait 变 → applyTheme →
    // 导航壳（tint/navTint/底色/状态栏字色 + 逐宿主子页 trait）+ TiebaSystemUI
    // 根视图底色 + 窗口级深浅重申；其余页面/栏没有自己的 override，随窗口 trait
    // 原生一起变（含 presented）。手动模式下窗口有 override，系统切档不触发这里。
    traitRegistration = window.registerForTraitChanges([UITraitUserInterfaceStyle.self]) {
      (_: UIWindow, _) in
      guard TiebaPreferences.bool("followSystemDarkMode", default: true) else { return }
      TiebaAppBootstrap.shared.applyTheme()
    }
  }

  private func installMemoryWarningObserver() {
    // 内存告警 → 清图片缓存（旧实现经自定义事件转一手，现直接观察系统通知）。
    // 改前症状：告警只清 Nuke，行内文字位图缓存（TiebaFeedRowTextCanvas，整表上限 24MB）
    // 一个字节都不放，告警后仍常驻，且它唯一的作废入口 invalidateCache() 只有换外观档才走到。
    // 改后行为：告警同时作废整表（画布下次布局按需重烘），与 Nuke 一同把峰值还给系统。
    NotificationCenter.default.addObserver(
      forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated { TiebaPerformanceCenter.shared.noteMemoryWarning() }
      // 内存告警只清 Nuke 内存层（已解码位图 + GIF 探测字典），不动 400MB 磁盘原图
      // 缓存；手动「清理缓存」仍走 clearCaches()。见 TiebaNuke.clearMemoryCache 说明。
      TiebaNuke.clearMemoryCache()
      // 页缓存 L1（内存里的 JSON 响应）与字体度量缓存同样在告警时回收：
      // 前者整表 64 项、后者大字号行高表，都是纯可重建数据。
      TiebaPageCache.shared.clearMemoryCache()
      TiebaKvStore.shared.clearMemoryCache()
      TiebaFont.clearCache()
      // 三处无界私有缓存在告警时也要松手：拉黑词表、SF Symbol 颜色图、骨架屏
      // 占位位图，都是纯可重建数据（此前只有各自的零散入口能清）。
      TiebaBlockStore.clearMemoryCache()
      // 度量缓存（行模型）与搜索页结果缓存同样按 LRU 收紧：只裁未在显页/最久未用行，
      // 在屏页与最近行保留，被裁的由缺页自愈重推恢复。
      TiebaRowMetrics.shared.clearMemoryCache()
      TiebaSimpleRowMetrics.shared.clearMemoryCache()
      TiebaPostRowMetrics.shared.clearMemoryCache()
      TiebaSearchAPI.clearThreadPageCache()
      // GIF 帧缓存也要放：一屏十几张动图时，帧位图（查看器单帧 603KB × 8 帧窗）是那一刻
      // 最大的一块可回收内存。在屏的播放器只清帧（下一拍按需在后台重解，观感是"跳一帧"），
      // 离屏的直接整份回收（连 CGImageSource 里那 MB 级压缩字节一起还掉）——
      // 见 TiebaGIFPlayer.purgeFrameCachesForMemoryWarning。
      Task { @MainActor in
        TiebaFeedRowTextCanvas.invalidateCache()
        TiebaSymbols.clearMemoryCache()
        TiebaSkeletonBoneView.clearMemoryCache()
        TiebaThreadSnapshots.clear()
        TiebaGIFPlayer.purgeFrameCachesForMemoryWarning()
      }
    }
  }

  /// 应用级偏好写入后回灌原生壳：设置页各自会主动应用，但「恢复默认」全量刷新、
  /// 旧数据导入等路径没有页面负责，不订阅就会停在旧主题/触觉/底栏收纳状态。
  private func observePreferenceChanges() {
    preferenceObserver = TiebaPreferenceChange.observe(keys: Self.chromePreferenceKeys) { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.applyTheme()
        TiebaChrome.setHapticChromeHapticsEnabled(
          TiebaPreferences.bool("hapticFeedback", default: true)
        )
        TiebaNavigator.shared.setTabBarMinimizeEnabled(
          TiebaPreferences.bool("tabBarMinimizeEnabled", default: true)
        )
      }
    }
  }

  /// 旧 MMKV 后台导入完成后（升级安装首次启动）：启动早期读到的可能还是默认
  /// 偏好，重新应用主题/触觉/底栏收纳，并补一次 tab 顺序迁移（UserDefaults 缺省时）。
  private func observeLegacyImportFinish() {
    _ = NotificationCenter.default.addObserver(
      forName: TiebaKvStore.legacyImportDidFinishNotification, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        guard let self else { return }
        self.applyTheme()
        TiebaChrome.setHapticChromeHapticsEnabled(
          TiebaPreferences.bool("hapticFeedback", default: true)
        )
        TiebaNavigator.shared.setTabBarMinimizeEnabled(
          TiebaPreferences.bool("tabBarMinimizeEnabled", default: true)
        )
        await TiebaNavigator.shared.migrateLegacyTabOrderIfNeeded()
      }
    }
  }

  // MARK: - 延迟启动项（首帧后、协作线程池）

  /// nonisolated static：@MainActor 类的实例方法默认继承主 actor，这些
  /// Keychain/JSON/磁盘工作不能占主线程；主 actor 只接收末尾的挂载点。
  /// 独立分支并行执行，尤其不能把前台通知器/更新检查串行排在通知权限弹窗后。
  private nonisolated static func runDeferredWork() async {
    let started = ProcessInfo.processInfo.systemUptime
    defer {
      TiebaPerformanceMetrics.shared.record("launch.deferred", duration: ProcessInfo.processInfo.systemUptime - started)
    }
    await withTaskGroup(of: Void.self) { group in
      // 预热主 API 域名的 DNS + TCP + TLS 1.3 + HTTP/2 连接池，缩短首次点进贴吧/帖子的首字节耗时。
      group.addTask(priority: .utility) {
        TiebaHttpClient.shared.prewarmConnections()
      }
      // [P1 冷启 I/O] 图片缓存上限、旧 TiebaImageIO 清扫、定期自动清缓存：
      // 全在后台；清缓存只走组件 API，不再整目录删 Caches。
      group.addTask(priority: .utility) {
        applyCacheLimits()
        TiebaNuke.removeLegacyImageCacheDirectory()
        maybeAutoCleanCache()
        TiebaPhotoLibrary.sweepStaleTemporaryFiles(olderThan: 0)
      }
      // 吧头像磁盘缓存在后台读进内存：否则首个用到它的 cell 会在主线程解析整张表。
      group.addTask(priority: .utility) {
        TiebaForumAvatarCache.shared.warmUp()
      }
      // 屏蔽词/拉黑用户表同样在后台预热：避免首屏首次行测量/设置页在主线程触发
      // SQLite 扫描与逐条 JSON 解码。
      group.addTask(priority: .utility) {
        TiebaBlockStore.prewarm()
      }
      // 僵尸会话清理（Keychain 读 + 可能整份删除）+ 自动签到重排，独立于通知授权。
      group.addTask(priority: .utility) {
        TiebaSession.purgeOrphanedSession()
        scheduleAutoSign()
      }
      group.addTask(priority: .utility) {
        await recoverLiveActivities()
      }
      // 通知权限可能弹窗等待用户：单独一条分支，不阻塞下面两个主 actor 挂载点。
      group.addTask(priority: .utility) {
        await setupNotifications()
      }
      // 主 actor 只接收必须挂 UI/主 actor 单例的挂载点；与权限弹窗并行启动。
      group.addTask {
        await MainActor.run {
          TiebaForegroundNotifier.shared.start()
          TiebaAppBootstrap.shared.maybeAutoCheckUpdate()
        }
      }
    }
  }

  /// 缓存定期自动清理（设置可选 1/3/7/15/30 天，0 = 关闭）。
  private nonisolated static func maybeAutoCleanCache() {
    let days = Int(TiebaPreferences.number("cacheAutoCleanDays", default: 0))
    guard days > 0 else { return }
    let key = "@tiebalite:cache_auto_clean_at"
    let now = Date().timeIntervalSince1970 * 1000
    let last = Double(TiebaKvStore.shared.get(key: key) ?? "0") ?? 0
    if last > 0, now - last < Double(days) * 86_400_000 { return }
    clearImageCaches()
    try? TiebaKvStore.shared.set(key: key, value: String(Int(now)))
  }

  /// 只清缓存类数据（自动清理用，不动用户数据）。
  /// 只走各组件自己的清理入口：**绝不能**整目录删除 Caches —— page_cache.db
  /// 及其 -wal/-shm 与 Nuke DataCache 目录在进程内仍有打开句柄，整删会造成
  /// 句柄失效/数据损坏。旧目录只删已知无主的 legacy 目录。
  private nonisolated static func clearImageCaches() {
    // Nuke 内存 + DataCache 磁盘层（组件 API 会按目录句柄安全清理）。
    TiebaNuke.clearCaches()
    // 页面缓存 L1 + L2（SQLite 串行队列异步 DELETE，不动库文件）。
    TiebaPageCache.shared.clearDiskCache()
    // URLSession 磁盘缓存。
    URLCache.shared.removeAllCachedResponses()
    // 旧 TiebaImageIO 遗留目录（迁移后无主，组件 API 清不到它）。
    TiebaNuke.removeLegacyImageCacheDirectory()
  }

  /// 冷启动重排自动签到（旧实现的自动签到排期）：BGTask 请求不保证跨启动
  /// 存活，偏好里开着就重新提交一次（registerAutoSign 内部按 identifier 覆盖）。
  private nonisolated static func scheduleAutoSign() {
    guard TiebaPreferences.bool("autoSign", default: false) else { return }
    let parts = TiebaPreferences
      .string("autoSignTime", default: "08:00")
      .split(separator: ":")
      .compactMap { Int($0) }
    guard parts.count == 2 else { return }
    do {
      try TiebaBackgroundSync.shared.registerAutoSign(hour: parts[0], minute: parts[1])
      TiebaBackgroundSync.shared.scheduleSignReminder(hour: parts[0], minute: parts[1])
    } catch {
      log.error("auto sign re-register failed: \(String(describing: error), privacy: .public)")
    }
  }

  /// 抢救残留的签到 Live Activity（进程被杀后灵动岛会一直挂着）——旧实现
  /// recoverStaleSignLiveActivities，含清掉持久化的 activity id。
  private nonisolated static func recoverLiveActivities() async {
    try? TiebaKvStore.shared.remove(key: "tiebalite_sign_live_activity_id")
    guard TiebaLiveActivityManager.areActivitiesEnabled() else { return }
    let state = TiebaLiveActivityKitAttributes.ContentState(
      title: "签到已中断",
      subtitle: "签到进程已停止",
      status: "中断",
      progress: 0,
      imageName: "xmark.circle.fill",
      tintColorHex: "#3B82F6"
    )
    await TiebaLiveActivityManager.shared.endAll(state: state, dismissalPolicy: .immediate)
  }

  /// 通知权限 + 原生后台同步注册（旧实现的通知注册）。
  private nonisolated static func setupNotifications() async {
    // 无头 UI 冒烟/截图环境：系统权限弹窗会独占模拟器窗口，导致 autopilot 无法截图。
    // 只由显式 launch env 触发，且只在 DEBUG 编译；生产构建与正常调试路径完全不变。
    #if DEBUG
    if ProcessInfo.processInfo.environment["TIEBA_UI_TEST"] == "1" { return }
    #endif
    let center = TiebaNotificationCenter.shared
    var status = await center.permissionStatus()
    if status == .notDetermined { status = await center.requestPermission() }
    guard TiebaForegroundNotifier.allowsDelivery(status) else {
      // 未授权 = 后台拉取无意义（与旧实现同语义：拒绝就撤销注册）。
      TiebaBackgroundSync.shared.cancelNotificationSync()
      return
    }
    do {
      try TiebaBackgroundSync.shared.registerNotificationPoll(
        minutes: TiebaForegroundNotifier.preferredBackgroundMinutes
      )
    } catch {
      log.error("register notification sync failed: \(String(describing: error), privacy: .public)")
    }
  }

  /// 自动检测更新（设置开关，默认开）：同会话一次，24h 持久化节流；静默失败。
  /// 结果落在 TiebaUpdateService，「关于」页读同一份状态（与旧实现同义）。
  private func maybeAutoCheckUpdate() {
    guard !autoUpdateChecked else { return }
    autoUpdateChecked = true
    guard TiebaPreferences.bool("autoCheckUpdate", default: true) else { return }
    Task { await TiebaUpdateService.shared.autoCheckIfNeeded() }
  }
}
