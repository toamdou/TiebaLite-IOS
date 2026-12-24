import BackgroundTasks
import Foundation
import os

/// BGTask 调度器单例：expirationHandler（系统队列）与 Task 工作体（协作池）
/// 按设计并发，finish 由 TaskCompletionFlag 的锁保证 setTaskCompleted 恰好
/// 一次。Swift 6 下以 @unchecked Sendable 声明该不变量。
///
/// 实现按职责拆文件：本地状态/JSON 辅助见 TiebaBackgroundSync+State.swift，
/// 通知轮询见 +Notifications.swift，自动签到与签到提醒见 +AutoSign.swift；
/// 存储属性（extension 不能新增）与共享键名留在本文件。
final class TiebaBackgroundSync: @unchecked Sendable {
  static let shared = TiebaBackgroundSync()
  static let notificationTaskIdentifier = "com.tiebalite.app.notification-sync"
  static let autoSignTaskIdentifier = "com.tiebalite.app.auto-sign"

  /// 关键错误点日志（注册失败/任务失败等，非同帧级日志，不会刷屏）。
  /// internal 而非 private：+Notifications/+AutoSign 是跨文件 extension，
  /// private 在 Swift 里是文件级可见，扩展读不到（编译期报 inaccessible）。
  static let log = Logger(
    subsystem: "com.tiebalite.app",
    category: "background-sync"
  )

  /// 跨文件 extension 读写（+State/+Notifications/+AutoSign），故为 internal。
  let defaults = UserDefaults.standard
  /// 时间常量：自动签到的"明天此刻"兜底用。
  static let oneDay: TimeInterval = 24 * 60 * 60
  private enum RegistrationError: LocalizedError {
    case invalidAutoSignTime(hour: Int, minute: Int)

    var errorDescription: String? {
      switch self {
      case .invalidAutoSignTime(let hour, let minute):
        return "Invalid auto sign time: \(hour):\(minute)"
      }
    }
  }
  private let intervalKey = "tiebalite.native.notification_interval_minutes"
  private let autoSignTimeKey = "tiebalite.native.auto_sign_time"
  private let autoSignSuccessPrefixKey = "tiebalite.native.auto_sign_success"
  private let autoSignSummaryPrefixKey = "tiebalite.native.auto_sign_summary"

  // 键名构造被跨文件 extension 共用（+State/+Notifications/+AutoSign），故放宽
  // 为 internal；前缀键本身仍 private。
  func lastCountsKey(_ uid: String) -> String {
    return "tiebalite.native.last_counts.\(uid)"
  }

  func autoSignSuccessKey(_ uid: String) -> String {
    return "\(autoSignSuccessPrefixKey).\(uid)"
  }

  func autoSignSummaryKey(_ uid: String) -> String {
    return "\(autoSignSummaryPrefixKey).\(uid)"
  }

  /// 删除某账号在 UserDefaults 里遗留的后台同步状态：未读计数基线、
  /// 自动签到成功记录/摘要。删号后同 uid 再登录不应沿用旧基线或跳过签到。
  func clearAccountState(uid: String) {
    guard !uid.isEmpty else { return }
    for key in [
      lastCountsKey(uid),
      autoSignSuccessKey(uid),
      autoSignSummaryKey(uid),
    ] {
      defaults.removeObject(forKey: key)
    }
  }

  func registerNotificationPoll(minutes: Double, backoff: TimeInterval = 0) throws {
    // BGTaskScheduler 仅真机可用：模拟器上访问即抛 "not available on this
    // platform"（每次启动红屏，2026-09-09 模拟器实测）。模拟器静默跳过——
    // 后台调度本就是真机能力，注册语义保持成功。
    #if targetEnvironment(simulator)
    return
    #else
    let request = BGAppRefreshTaskRequest(identifier: Self.notificationTaskIdentifier)
    request.earliestBeginDate = Date(timeIntervalSinceNow: minutes * 60 + max(0, backoff))
    // 如实上抛 + 日志化：系统只允许 ~10 个挂起 BGTask，超出时 submit 抛错，
    // 旧实现吞掉错误后调用方无声无息（后台提醒悄悄失效）。
    // ⚠️ 保留 submit(_:)：async 替代 submitTaskRequest(_:) 是 iOS 27+（BGTaskScheduler.h:142-146），
    // 部署底线 26.0 必须走 26 可用的同步形；换 async 要连调用方一起 async，未做。
    do {
      try BGTaskScheduler.shared.submit(request)
    } catch {
      Self.log.error("registerNotificationPoll submit failed: \(error.localizedDescription, privacy: .public)")
      throw error
    }
    // 仅在 submit 成功后记录当前排期：失败时不得留下"已登记"的假状态。
    defaults.set(minutes, forKey: intervalKey)
    #endif
  }

  func registerAutoSign(hour: Int, minute: Int, backoff: TimeInterval = 0) throws {
    // 校验先于一切副作用（含模拟器分支）：坏时间不得落库/登记/排本地提醒。
    guard (0...23).contains(hour), (0...59).contains(minute) else {
      throw RegistrationError.invalidAutoSignTime(hour: hour, minute: minute)
    }
    // 模拟器守卫：同 registerNotificationPoll（BGTaskScheduler 真机专属）。
    #if targetEnvironment(simulator)
    return
    #else
    let request = BGProcessingTaskRequest(identifier: Self.autoSignTaskIdentifier)
    request.requiresNetworkConnectivity = true
    request.earliestBeginDate = nextAutoSignDate(hour: hour, minute: minute)
      .addingTimeInterval(max(0, backoff))
    // submit(_:) 同上：async 形 iOS 27+，26.0 部署底线只能用同步形（见 registerNotificationPoll）。
    do {
      try BGTaskScheduler.shared.submit(request)
    } catch {
      Self.log.error("registerAutoSign submit failed: \(error.localizedDescription, privacy: .public)")
      throw error
    }
    // 仅在 submit 成功后记录当前排期：失败时不得留下"已登记"的假状态。
    defaults.set("\(hour):\(minute)", forKey: autoSignTimeKey)
    #endif
  }

  func cancelAutoSign() {
    #if !targetEnvironment(simulator)
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.autoSignTaskIdentifier)
    #endif
    defaults.removeObject(forKey: autoSignTimeKey)
  }

  func cancelNotificationSync() {
    #if !targetEnvironment(simulator)
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.notificationTaskIdentifier)
    #endif
    defaults.removeObject(forKey: intervalKey)
  }

  func cancelAll() {
    // 模拟器守卫：同注册路径（BGTaskScheduler 真机专属，模拟器上访问即抛错）。
    #if !targetEnvironment(simulator)
    // 只取消本模块登记的两个 identifier：cancelAllTaskRequests() 会把其它子系统
    // （旧扩展等）登记的请求一并清掉，"清除全部数据"不该越界动它们。
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.notificationTaskIdentifier)
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.autoSignTaskIdentifier)
    #endif
    defaults.removeObject(forKey: intervalKey)
    defaults.removeObject(forKey: autoSignTimeKey)
    cancelSignReminder()
  }

  func isAutoSignRegistered() -> Bool {
    return defaults.object(forKey: autoSignTimeKey) != nil
  }

  func handle(_ task: BGTask) {
    // BGTask 是系统对象、非 Sendable，而工作体闭包是 @escaping @Sendable
    // （Task 会跑在协作线程池）。所以闭包不直接捕获 task：先装进
    // BackgroundTaskHandle（见该类的访问纪律），闭包只捕获这个 Sendable 句柄
    // 与锁保护的 TaskCompletionFlag——这两样才是允许跨线程共享的类型。
    let taskHandle = BackgroundTaskHandle(task)
    let completion = TaskCompletionFlag()
    let work = WorkTaskHolder()
    task.expirationHandler = {
      // 到期不只是上报完成：还要取消在飞工作并按指数退避重排下一次。改前只取消
      // 在飞请求，不重排会导致后续后台同步静默停摆（旧实现同样吞掉过期路径）。
      work.cancel()
      self.completeOnce(
        taskHandle: taskHandle,
        completion: completion,
        success: false,
        backoff: true
      )
    }
    // ⚠️ 闭包内必须显式 self.（2026-09-12 补）：work.run 的闭包是
    // @escaping @Sendable，Swift 要求显式捕获语义；漏写会编译失败。
    work.run {
      do {
        await TiebaBackgroundSnapshot.shared.loadIfNeededAsync()
        if taskHandle.identifier == Self.notificationTaskIdentifier {
          try await self.performNotificationSync()
        } else if taskHandle.identifier == Self.autoSignTaskIdentifier {
          try await self.performAutoSign()
        }
        if Task.isCancelled {
          self.completeOnce(
            taskHandle: taskHandle,
            completion: completion,
            success: false,
            backoff: true
          )
          return
        }
        self.completeOnce(
          taskHandle: taskHandle,
          completion: completion,
          success: true,
          backoff: false
        )
      } catch {
        if Task.isCancelled {
          // 到期处理器已负责退避重排与上报完成；这里同样走一次性收口，
          // 谁先拿到 completion 谁负责收尾，不会覆盖已写入的退避。
          self.completeOnce(
            taskHandle: taskHandle,
            completion: completion,
            success: false,
            backoff: true
          )
          return
        }
        Self.log.error("background task \(taskHandle.identifier, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        self.completeOnce(
          taskHandle: taskHandle,
          completion: completion,
          success: false,
          backoff: false
        )
      }
    }
  }

  /// 过期处理器与工作体并发收口：抢到 completion 的一方负责重排下一次与
  /// setTaskCompleted；后到者直接退出，避免重复提交/退避被成功路径清零。
  private func completeOnce(
    taskHandle: BackgroundTaskHandle,
    completion: TaskCompletionFlag,
    success: Bool,
    backoff: Bool
  ) {
    guard completion.take() else { return }
    reschedule(forIdentifier: taskHandle.identifier, backoff: backoff)
    taskHandle.complete(success)
  }

  /// 按 identifier 重排下一次调度。BGTask 本体不进 @Sendable 工作体
  ///（见 BackgroundTaskHandle）：identifier 是它唯一被读的属性。
  private func reschedule(forIdentifier identifier: String, backoff: Bool) {
    let delay = backoff ? nextExpirationBackoff(forIdentifier: identifier) : 0
    if !backoff { resetExpirationBackoff(forIdentifier: identifier) }
    if identifier == Self.notificationTaskIdentifier {
      rescheduleNotificationPoll(backoff: delay)
    } else if identifier == Self.autoSignTaskIdentifier {
      rescheduleAutoSign(backoff: delay)
    }
  }

  /// 到期退避：5 分钟起指数翻倍，封顶 4 小时；成功后清零。
  private static let baseExpirationBackoff: TimeInterval = 5 * 60
  private static let maxExpirationBackoff: TimeInterval = 4 * 60 * 60

  private func expirationBackoffStepKey(_ identifier: String) -> String {
    "tiebalite.native.expiration_backoff_step.\(identifier)"
  }

  private func nextExpirationBackoff(forIdentifier identifier: String) -> TimeInterval {
    let key = expirationBackoffStepKey(identifier)
    let step = min(max(defaults.integer(forKey: key), 0) + 1, 8)
    defaults.set(step, forKey: key)
    let delay = Self.baseExpirationBackoff * pow(2, Double(step - 1))
    return min(delay, Self.maxExpirationBackoff)
  }

  private func resetExpirationBackoff(forIdentifier identifier: String) {
    let key = expirationBackoffStepKey(identifier)
    if defaults.object(forKey: key) != nil {
      defaults.removeObject(forKey: key)
    }
  }

  /// BGTask 的 Sendable 句柄：BGTask 本身非 Sendable，本模块对它只有两种
  /// 操作，边界明确——
  ///   1. identifier 只读：BGTask 创建后 identifier 不再变化；
  ///   2. complete(_:)：setTaskCompleted 只上报完成，由 TaskCompletionFlag
  ///      保证恰好一次（重复调用会 abort 进程），故不存在两线程并发写。
  /// expirationHandler 的赋值发生在 expirationHandler/工作体两条路径启动之前
  ///（handle 内，同一线程完成），此后无人再写 BGTask 的任何属性。
  /// @unchecked Sendable 声明的就是这套"手动同步 + 只读共享"的访问纪律；
  /// 除纪律覆盖的部分外本类没有共享可变状态，不是拿它压编译错误。
  private final class BackgroundTaskHandle: @unchecked Sendable {
    private let task: BGTask

    init(_ task: BGTask) {
      self.task = task
    }

    var identifier: String { task.identifier }

    func complete(_ success: Bool) {
      task.setTaskCompleted(success: success)
    }
  }

  /// BGTask 的一次性完成标志。expirationHandler（系统队列）与工作体（协作
  /// 线程池）可能并发调用 finish：用锁保护"恰好一次 setTaskCompleted"
  /// （重复调用会 abort 进程）。用引用类型而不是 `inout` 捕获局部变量——
  /// 后者要求对捕获变量独占访问贯穿整个调用，两线程并发进入时 Swift 独占性
  /// 检查会直接 trap（release 下为未定义行为），锁挡不住。
  ///
  /// @unchecked Sendable：本类就是一个"锁保护的盒子"，done 的读写全部在
  /// lock 内（take() 是唯一入口），被 expirationHandler 与工作体两个并发
  /// 上下文共享正是它的设计目标——Swift 6 下必须把这条不变量写进类型。
  private final class TaskCompletionFlag: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()

    /// 第一次调用返回 true（应当调用 setTaskCompleted），此后恒为 false。
    func take() -> Bool {
      lock.lock()
      defer { lock.unlock() }
      guard !done else { return false }
      done = true
      return true
    }
  }

  /// 后台任务工作体句柄：expirationHandler（系统队列）与工作体的创建可能交错，
  /// 到期甚至可能早于"任务入箱"，所以取消标记与任务引用都在锁内维护——晚到的
  /// 任务会立刻被取消，不会留下一个没人取消的在飞请求。
  private final class WorkTaskHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var cancelled = false

    func run(_ body: @escaping @Sendable () async -> Void) {
      let job = Task { await body() }
      lock.lock()
      if cancelled {
        lock.unlock()
        job.cancel()
        return
      }
      task = job
      lock.unlock()
    }

    func cancel() {
      lock.lock()
      cancelled = true
      let job = task
      lock.unlock()
      job?.cancel()
    }
  }

  private func rescheduleNotificationPoll(backoff: TimeInterval = 0) {
    let minutes = defaults.double(forKey: intervalKey)
    guard minutes > 0 else { return }
    do {
      try registerNotificationPoll(minutes: minutes, backoff: backoff)
    } catch {
      // 吞掉会让"后台提醒失效"无声无息（旧实现吞错后的教训，见注册路径注释）。
      Self.log.error("reschedule notification poll failed: \(error.localizedDescription, privacy: .public)")
    }
  }

  private func rescheduleAutoSign(backoff: TimeInterval = 0) {
    guard let raw = defaults.string(forKey: autoSignTimeKey) else { return }
    let parts = raw.split(separator: ":").compactMap { Int($0) }
    guard parts.count == 2 else { return }
    do {
      try registerAutoSign(hour: parts[0], minute: parts[1], backoff: backoff)
    } catch {
      Self.log.error("reschedule auto sign failed: \(error.localizedDescription, privacy: .public)")
    }
  }

  private func nextAutoSignDate(hour: Int, minute: Int) -> Date {
    let calendar = Calendar.current
    var components = calendar.dateComponents([.year, .month, .day], from: Date())
    components.hour = hour
    components.minute = minute
    // 取不到今天的候选（日历异常）时退化为"明天此刻"。
    guard let candidate = calendar.date(from: components) else {
      return Date(timeIntervalSinceNow: Self.oneDay)
    }
    return candidate > Date() ? candidate : calendar.date(byAdding: .day, value: 1, to: candidate) ?? candidate
  }
}
