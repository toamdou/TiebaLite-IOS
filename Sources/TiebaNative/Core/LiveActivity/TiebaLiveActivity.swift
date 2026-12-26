import ActivityKit
import Foundation

// MARK: - 签到结果展示投影（页内 Toast / 通知 / 灵动岛 / 页面同源文案）

/// 一次签到结束（或中断）后的展示语义。只承载 UI 需要的文案/数字，
/// 不含任何请求或调度逻辑；服务结束时机、错误字段、Live Activity 状态都从这里派生。
enum TiebaSignOutcome: Equatable, Sendable {
  case noTargets(growthDone: Bool)
  case completed(success: Int, fail: Int, exp: Int, growthDone: Bool)
  case cancelled(success: Int, fail: Int, exp: Int, done: Int, total: Int)
  case failed(message: String, success: Int, fail: Int, exp: Int)
  case interrupted

  var copy: TiebaSignCopy {
    switch self {
    case .noTargets(let growthDone):
      var lines = ["今天关注的吧都已签到"]
      if growthDone { lines.append("成长签到成功") }
      return TiebaSignCopy(title: "无需签到", lines: lines, isPositive: true)
    case .completed(let success, let fail, let exp, let growthDone):
      var lines = ["成功 \(success) 个吧"]
      if fail > 0 { lines.append("失败 \(fail) 个") }
      if exp > 0 { lines.append("今日获得 \(exp) 经验") }
      if growthDone { lines.append("成长签到成功") }
      return TiebaSignCopy(
        title: "签到完成",
        lines: lines,
        isPositive: success > 0 || fail == 0
      )
    case .cancelled(let success, let fail, let exp, let done, _):
      var lines: [String] = []
      if done == 0 {
        lines.append("已取消，未开始签到")
      } else {
        if success > 0 { lines.append("成功 \(success) 个吧") }
        if fail > 0 { lines.append("失败 \(fail) 个") }
        if exp > 0 { lines.append("今日获得 \(exp) 经验") }
      }
      return TiebaSignCopy(title: "签到已取消", lines: lines, isPositive: false)
    case .failed(let message, let success, let fail, let exp):
      var lines = [message.isEmpty ? "签到请求未完成" : message]
      if success > 0 { lines.append("成功 \(success) 个吧") }
      if fail > 0 { lines.append("失败 \(fail) 个") }
      if exp > 0 { lines.append("今日获得 \(exp) 经验") }
      return TiebaSignCopy(title: "签到失败", lines: lines, isPositive: false)
    case .interrupted:
      return TiebaSignCopy(title: "签到已中断", lines: ["签到进程已停止"], isPositive: false)
    }
  }

  /// 完成态在锁屏/灵动岛保持的秒数（结束后自然撤除，不永久挂岛）。
  static let completionDisplaySeconds: TimeInterval = 6
}

/// 跨展示面共享的签到结果文案。与 Extension 里的文案公式保持一致
/// （成功 X 个吧 / 失败 Y 个 / 今日获得 N 经验 / 无需签到 ...）。
struct TiebaSignCopy: Equatable, Sendable {
  let title: String
  let lines: [String]
  let isPositive: Bool

  var body: String { lines.joined(separator: "，") }
  var notificationTitle: String { title }
  var notificationBody: String { body.isEmpty ? title : body }
  var toastText: String { body.isEmpty ? title : "\(title)：\(body)" }
  var firstLine: String { lines.first ?? title }

  /// 吧名展示：forumName 通常不带「吧」，统一补一次，避免出现「吧吧」。
  static func forumDisplayName(_ raw: String) -> String {
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return "" }
    return name.hasSuffix("吧") ? name : "\(name)吧"
  }
}

/// 签到 Live Activity 的状态投影。
/// 字段复用既有 ContentState（title/subtitle/body/currentForum/status/progress/
/// extra...），不新增属性字段；所有计数同时写入 extra 供 Widget 稳定读取，
/// 旧活动仍可由 Widget 的兜底解析识别（不依赖新字段解码）。
enum TiebaLiveActivityStateBuilder {
  static func signing(
    done: Int,
    total: Int,
    currentForum: String,
    success: Int,
    fail: Int,
    exp: Int
  ) -> TiebaLiveActivityKitAttributes.ContentState {
    let safeDone = max(done, 0)
    let safeTotal = max(total, 0)
    let safeSuccess = max(success, 0)
    let safeFail = max(fail, 0)
    let safeExp = max(exp, 0)
    let ratio: Double = safeTotal > 0
      ? min(max(Double(safeDone) / Double(safeTotal), 0), 1)
      : 0
    let forum = currentForum.trimmingCharacters(in: .whitespacesAndNewlines)
    let forumDisplay = TiebaSignCopy.forumDisplayName(forum)
    let subtitle = forumDisplay.isEmpty ? "正在准备签到" : "正在签到 \(forumDisplay)"
    var meta = [
      "已完成 \(safeDone) / \(safeTotal)",
      "成功 \(safeSuccess)",
      "失败 \(safeFail)",
    ]
    if safeExp > 0 { meta.append("今日获得 \(safeExp) 经验") }
    let extra: [String: String] = [
      "phase": "signing",
      "done": "\(safeDone)",
      "total": "\(safeTotal)",
      "success": "\(safeSuccess)",
      "fail": "\(safeFail)",
      "exp": "\(safeExp)",
      "currentForum": forum,
    ]
    return TiebaLiveActivityKitAttributes.ContentState(
      title: "一键签到",
      subtitle: subtitle,
      body: meta.joined(separator: " · "),
      currentForum: forum.isEmpty ? nil : forum,
      status: "signing",
      progress: ratio,
      date: nil,
      imageName: "checkmark.circle.fill",
      tintColorHex: "#1A62D6",
      leading: "签到",
      trailing: "\(safeDone)/\(safeTotal)",
      extra: extra
    )
  }

  static func terminal(
    _ outcome: TiebaSignOutcome,
    total: Int
  ) -> TiebaLiveActivityKitAttributes.ContentState {
    let copy = outcome.copy
    let safeTotal = max(total, 0)
    var success = 0
    var fail = 0
    var exp = 0
    var done = 0
    var ratio = 1.0
    var growth = false
    let phase: String
    let imageName: String
    let tintColorHex: String
    switch outcome {
    case .noTargets(let growthDone):
      phase = "noTargets"
      growth = growthDone
      ratio = 1
      imageName = "checkmark.circle"
      tintColorHex = "#5D9C7C"
    case .completed(let s, let f, let e, let growthDone):
      phase = "completed"
      success = s
      fail = f
      exp = e
      growth = growthDone
      done = max(s, 0) + max(f, 0)
      ratio = 1
      imageName = "checkmark.seal.fill"
      tintColorHex = "#5D9C7C"
    case .cancelled(let s, let f, let e, let d, _):
      phase = "cancelled"
      success = s
      fail = f
      exp = e
      done = d
      ratio = safeTotal > 0
        ? min(max(Double(d) / Double(safeTotal), 0), 1)
        : 0
      imageName = "xmark.circle"
      tintColorHex = "#8E8E93"
    case .failed(_, let s, let f, let e):
      phase = "failed"
      success = s
      fail = f
      exp = e
      done = max(s, 0) + max(f, 0)
      ratio = safeTotal > 0
        ? min(max(Double(done) / Double(safeTotal), 0), 1)
        : 0
      imageName = "exclamationmark.circle"
      tintColorHex = "#B06A56"
    case .interrupted:
      phase = "interrupted"
      ratio = 0
      imageName = "pause.circle"
      tintColorHex = "#8E8E93"
    }
    var extra: [String: String] = [
      "phase": phase,
      "done": "\(max(done, 0))",
      "total": "\(safeTotal)",
      "success": "\(max(success, 0))",
      "fail": "\(max(fail, 0))",
      "exp": "\(max(exp, 0))",
    ]
    if growth { extra["growth"] = "1" }
    let subtitle: String
    switch outcome {
    case .failed:
      subtitle = copy.firstLine
    case .cancelled(_, _, _, let d, _) where d == 0:
      subtitle = "已取消，未开始签到"
    default:
      subtitle = copy.firstLine
    }
    return TiebaLiveActivityKitAttributes.ContentState(
      title: copy.title,
      subtitle: subtitle,
      body: copy.body,
      currentForum: nil,
      status: phase,
      progress: ratio,
      date: nil,
      imageName: imageName,
      tintColorHex: tintColorHex,
      leading: "签到",
      trailing: "\(max(done, 0))/\(safeTotal)",
      extra: extra
    )
  }

  static func interrupted() -> TiebaLiveActivityKitAttributes.ContentState {
    terminal(.interrupted, total: 0)
  }
}

/// start 的完整载荷投影：异步入口收到的是自由字典 [String: Any]
/// （非 Sendable），而管理器在主 actor——跨域前先在调用队列把字典归一成值类型，
/// 字典一个字段都不进主 actor（否则 Swift 6 判 sending 'state'）。
struct TiebaLiveActivityPayload: Sendable {
  let name: String
  let extra: [String: String]?
  let state: TiebaLiveActivityKitAttributes.ContentState

  init(raw: [String: Any]) {
    self.name = raw["name"] as? String ?? "TiebaLiteSign"
    self.extra = raw["extra"] as? [String: String]
    self.state = TiebaLiveActivityKitAttributes.ContentState(raw: raw)
  }

  init(
    state: TiebaLiveActivityKitAttributes.ContentState,
    name: String = "TiebaLiteSign",
    extra: [String: String]? = nil
  ) {
    self.name = name
    self.extra = extra
    self.state = state
  }
}

/// 结束时的锁屏/灵动岛通知（AlertConfiguration 值类型：标题 + 正文 + 声音）。
struct TiebaLiveActivityAlert: Sendable {
  let title: String
  let body: String
}

/// Live Activity 结束时的撤除策略。旧实现传 "immediate"/"default" 字符串，
/// 字符串在类型上无处可查（写错的串静默落成 .default），这里封闭成枚举。
enum TiebaLiveActivityDismissalPolicy: Sendable {
  /// 立刻从锁屏与通知中心撤掉（中断残留清理用）。
  case immediate
  /// 系统默认（结束后仍短暂留在锁屏，由系统决定撤除时机）。
  case `default`
  /// 在指定时刻自然撤除（签到完成态保留几秒后消失）。
  case after(Date)
}

/// ActivityKit 句柄的 Sendable 包装。@unchecked 的不变量：Activity 是系统活动的
/// 只读句柄（attributes/id 是 let，activityState 由系统维护且只有 getter），
/// 而它自己的 update/end/request 全部声明为 nonisolated async——框架契约就是可
/// 从任意隔离域调用；SDK 只是还没跟上 Swift 6 的 Sendable 标注。本包装只在
/// @MainActor 的 TiebaLiveActivityManager 内读写缓存，唯一"送出"的去处就是这些
/// nonisolated API，所以这条断言被刻意收窄在管理器内部，不外泄给调用方。
private struct TiebaLiveActivityHandle: @unchecked Sendable {
  let activity: Activity<TiebaLiveActivityKitAttributes>
}

@MainActor
final class TiebaLiveActivityManager {
  static let shared = TiebaLiveActivityManager()

  private var activities: [String: TiebaLiveActivityHandle] = [:]

  private init() {}

  nonisolated static func areActivitiesEnabled() -> Bool {
    ActivityAuthorizationInfo().areActivitiesEnabled
  }

  func start(payload: TiebaLiveActivityPayload) throws -> String {
    guard ActivityAuthorizationInfo().areActivitiesEnabled else {
      throw TiebaLiveActivityError.disabled
    }
    let attributes = TiebaLiveActivityKitAttributes(name: payload.name, extra: payload.extra)
    let content = ActivityContent(
      state: payload.state,
      staleDate: nil,
      relevanceScore: 0
    )
    let activity = try Activity<TiebaLiveActivityKitAttributes>.request(
      attributes: attributes,
      content: content,
      pushType: nil
    )
    activities[activity.id] = TiebaLiveActivityHandle(activity: activity)
    return activity.id
  }

  func update(activityId: String, state: TiebaLiveActivityKitAttributes.ContentState) async {
    // 缓存未命中时回落系统活动列表（对齐 endAll 的遍历写法）：app 重启后
    // 内存缓存为空，但系统里可能仍有该活动（如签到 Live Activity 存续期间
    // 杀进程再开），命中后补入缓存，后续 update/end 直接走缓存。
    guard let handle = cachedOrLiveActivity(activityId) else { return }
    let content = ActivityContent(
      state: state,
      staleDate: nil,
      relevanceScore: 0
    )
    await handle.activity.update(content, alertConfiguration: nil)
  }

  func end(
    activityId: String,
    state: TiebaLiveActivityKitAttributes.ContentState,
    dismissalPolicy: TiebaLiveActivityDismissalPolicy,
    alert: TiebaLiveActivityAlert? = nil
  ) async {
    guard let handle = cachedOrLiveActivity(activityId) else { return }
    let content = ActivityContent(
      state: state,
      staleDate: nil,
      relevanceScore: 0
    )
    // 弹通知只能走 update 的 alertConfiguration（end 没有这个参数）：先带告警
    // 更新一次，再按策略结束。只 end 的话灵动岛只是静静改文案，用户看不到"弹出"。
    if let alert {
      await handle.activity.update(
        content,
        alertConfiguration: AlertConfiguration(
          title: LocalizedStringResource(stringLiteral: alert.title),
          body: LocalizedStringResource(stringLiteral: alert.body),
          sound: .default
        )
      )
    }
    await handle.activity.end(content, dismissalPolicy: Self.endPolicy(dismissalPolicy))
    activities.removeValue(forKey: activityId)
  }

  /// 缓存优先，未命中则从系统活动列表找回并补入缓存；两端都没有才返回 nil。
  private func cachedOrLiveActivity(_ activityId: String) -> TiebaLiveActivityHandle? {
    if let cached = activities[activityId] {
      // 用户在锁屏上划掉、或活动已结束：内存里的对象已失效，剪掉再走系统列表。
      if cached.activity.activityState == .dismissed || cached.activity.activityState == .ended {
        activities.removeValue(forKey: activityId)
      } else {
        return cached
      }
    }
    guard let live = Activity<TiebaLiveActivityKitAttributes>.activities.first(where: { $0.id == activityId }) else {
      return nil
    }
    let handle = TiebaLiveActivityHandle(activity: live)
    activities[activityId] = handle
    return handle
  }

  /// 结束「签到」类中断残留的活动（切换展示位 / 上次中途退出）：文案与页内
  /// 「签到已中断」一致，immediate = 立刻从锁屏与通知中心撤掉。
  func endAllInterrupted() async {
    await endAll(
      state: TiebaLiveActivityStateBuilder.interrupted(),
      dismissalPolicy: .immediate
    )
  }

  func endAll(
    state: TiebaLiveActivityKitAttributes.ContentState,
    dismissalPolicy: TiebaLiveActivityDismissalPolicy
  ) async {
    let content = ActivityContent(
      state: state,
      staleDate: nil,
      relevanceScore: 0
    )
    let policy = Self.endPolicy(dismissalPolicy)
    // Activity.activities 的返回值来自 nonisolated 静态属性、不与主 actor 状态相连，
    // 可以直接送进 nonisolated 的 end（内容本身已因 Sendable 而合法）。
    for activity in Activity<TiebaLiveActivityKitAttributes>.activities {
      await activity.end(content, dismissalPolicy: policy)
    }
    activities.removeAll()
  }

  private static func endPolicy(_ policy: TiebaLiveActivityDismissalPolicy) -> ActivityUIDismissalPolicy {
    switch policy {
    case .immediate: return .immediate
    case .default: return .default
    case .after(let date): return .after(date)
    }
  }
}

enum TiebaLiveActivityError: LocalizedError {
  case disabled

  var errorDescription: String? {
    switch self {
    case .disabled:
      return "Live Activities are not enabled for this app."
    }
  }
}
