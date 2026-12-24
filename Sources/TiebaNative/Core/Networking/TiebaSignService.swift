// 首页「一键签到」的实现：
// 官方批量 msign（与后台自动签到同一条通道）为主，失败/关闭官方接口时按吧串行
// sign 兜底；结果走应用内 pill + 触觉，勾号回填关注列表。
// 展示位二选一（设置）：灵动岛 Live Activity / 通知栏进度横幅。
import Foundation
import UIKit
import UserNotifications

/// /c/c/forum/msign 的唯一请求构造点：前台一键签到与后台自动签到（BGTask）共用，
/// 避免 user_id / stoken 这类参数在两条路径上漂移。
nonisolated enum TiebaSignAPI {
  static func msign(forumIds: [String], timeout: Double = 25) async throws -> [[String: Any]] {
    let snapshot = TiebaBackgroundSnapshot.shared
    // tbs 缺失会向 /c/s/login 续期。
    let tbs = try await TiebaSession.requireTbs()
    let response = try await TiebaNativeClient.shared.postForm(
      urlString: "https://c.tieba.baidu.com/c/c/forum/msign",
      fields: [
        "forum_ids": forumIds.joined(separator: ","),
        "tbs": tbs,
        "authsid": "null",
        "stoken": snapshot.stoken,
        "user_id": snapshot.uid,
      ],
      includeCommon: true,
      includeSign: true,
      requestId: "native-msign-\(UUID().uuidString)",
      timeout: timeout
    )
    return response["sign_list"] as? [[String: Any]] ?? []
  }
}

@MainActor
final class TiebaSignService {
  static let shared = TiebaSignService()

  private(set) var isSigning = false
  /// 状态变化（首页刷新签到按钮图标）。
  var onStateChange: (() -> Void)?
  /// 结果落地（首页重拉关注列表勾号）。
  var onFinished: (() -> Void)?

  /// 逐吧进度（设置页「进度列表」消费；首页只看 isSigning）。
  struct ProgressItem {
    var forumId = ""
    var forumName = ""
    /// pending / signing / success / failed
    var status = "pending"
    var exp = 0
  }
  private(set) var progressItems: [ProgressItem] = []
  private(set) var progressDone = 0
  private(set) var progressSuccess = 0
  private(set) var progressFail = 0
  private(set) var progressExp = 0
  /// 最新一次失败原因（设置页错误区块用；开始新一次签到即清空）。
  private(set) var lastError: String?
  /// 进度观察者（onStateChange/onFinished 是单消费者，设置页另走这一路）。
  private var progressObservers: [UUID: () -> Void] = [:]
  private var cancelRequested = false
  /// Live Activity 更新合并：同一时刻最多一条 update 在飞，期间只保留最新状态，
  /// 避免每批/每吧都 spawn 一个 Task 与 ActivityKit IPC 抢跑。
  private var liveActivityUpdateTask: Task<Void, Never>?
  private var liveActivityPendingUpdate: (id: String, state: TiebaLiveActivityKitAttributes.ContentState)?
  private var liveActivityUpdateGeneration = 0

  /// 请求取消：当前吧结束后停止（旧页「取消签到」同语义）。
  func cancel() { cancelRequested = true }

  @discardableResult
  func addProgressObserver(_ observer: @escaping () -> Void) -> UUID {
    let id = UUID()
    progressObservers[id] = observer
    return id
  }

  func removeProgressObserver(_ id: UUID) {
    progressObservers.removeValue(forKey: id)
  }

  private func notifyProgress() {
    for observer in progressObservers.values { observer() }
  }

  /// 一次进度刷新：页内观察者 + 灵动岛一起推。展示位原来只在开始与结束各写一次，
  /// 中途完全不动（用户："没有实时同步进度"）。
  /// ⚠️ 只推灵动岛：通知栏那条进度横幅（原 signDisplayMode=notification）实测永远停在
  /// 0/N（投递后无人更新），用户在通知中心看到一条卡死 0 的通知，已整体删除。
  private func publishProgress(
    activityId: String?,
    total: Int,
    success: Int,
    fail: Int,
    exp: Int,
    name: String
  ) {
    notifyProgress()
    guard let activityId else { return }
    let done = success + fail
    updateActivity(
      activityId, done: done, total: total, name: name, success: success, fail: fail, exp: exp
    )
  }

  private let alreadySignedCode = 1101

  private init() {}

  func start(presenter: UIViewController) {
    guard !isSigning else { return }
    let snapshot = TiebaBackgroundSnapshot.shared
    guard !snapshot.bduss.isEmpty else {
      TiebaSceneHaptics.fire("action-fail")
      TiebaAppHooks.showSignToast("未登录或登录信息已过期，请重新登录", success: false, on: presenter)
      return
    }
    isSigning = true
    cancelRequested = false
    lastError = nil
    progressItems = []
    progressDone = 0
    progressSuccess = 0
    progressFail = 0
    progressExp = 0
    notifyProgress()
    onStateChange?()
    let signingUid = snapshot.uid

    // 展示位只有灵动岛（liveActivitySignEnabled 关掉就后台静默完成）。
    let islandMode = TiebaPreferenceSnapshot.bool("liveActivitySignEnabled", default: true)
    var activityId: String? = islandMode ? startActivity(total: 0) : nil

    Task { @MainActor in
      var success = 0
      var fail = 0
      var exp = 0
      var signedIds: [String] = []
      do {
        // 关注列表 5 分钟内仍新鲜时直接复用快照，不再强制全量 forumGuide 重拉；
        // 快照过期走 fetchAll(force: false)（内存→磁盘→网络按需回落）。
        let forums: [TiebaForumInfo]
        if let fresh = TiebaFollowedForums.freshSnapshot() {
          forums = fresh
        } else {
          forums = try await TiebaFollowedForums.fetchAll(force: false)
        }
        let targets = forums.filter { !$0.isSign }
        guard !targets.isEmpty else {
          // 成长签到（F-C）：吧签与成长任务互相独立，即使全部吧都已签也补一次；
          // 失败静默 —— 普通签到结果不受影响（allowlist 拒发/风控都在这里吞掉）。
          let growthDone = await performGrowthSign()
          finishDisplay(activityId: activityId, success: 0, fail: 0, exp: 0)
          isSigning = false
          onStateChange?()
          TiebaSceneHaptics.fire("action-success")
          TiebaAppHooks.showSignToast(
            growthDone ? "今天所有关注的吧都已签到过了 · 成长签到成功" : "今天所有关注的吧都已签到过了",
            on: presenter
          )
          return
        }
        updateActivity(activityId, done: 0, total: targets.count, name: "", success: 0, fail: 0, exp: 0)
        progressItems = targets.map { ProgressItem(forumId: $0.forumId, forumName: $0.forumName) }
        notifyProgress()

        let official = TiebaPreferenceSnapshot.bool("useOfficialSign", default: true)
          && !TiebaPreferenceSnapshot.bool("slowSignMode", default: false)
        var remaining = targets
        if official {
          // 官方 msign 原来一次提交全部吧，或按 5 个一批切块会打出大量请求/Live
          // Activity 更新；适度放大到 20 个一批，兼顾进度可见性与服务端压力。
          let chunkSize = 20
          var handled = Set<String>()
          var offset = 0
          while offset < targets.count, !cancelRequested {
            let chunk = Array(targets[offset..<min(offset + chunkSize, targets.count)])
            for forum in chunk {
              if let index = progressItems.firstIndex(where: { $0.forumId == forum.forumId }) {
                progressItems[index].status = "signing"
              }
            }
            publishProgress(
              activityId: activityId, total: targets.count,
              success: success, fail: fail, exp: exp, name: chunk.first?.forumName ?? ""
            )
            let outcomes = try await signBatch(chunk)
            for item in outcomes {
              handled.insert(item.forumId)
              if item.signed { success += 1; exp += item.exp; signedIds.append(item.forumId) }
              else { fail += 1 }
              if let index = progressItems.firstIndex(where: { $0.forumId == item.forumId }) {
                progressItems[index].status = item.signed ? "success" : "failed"
                progressItems[index].exp = item.exp
              }
            }
            progressSuccess = success
            progressFail = fail
            progressExp = exp
            progressDone = success + fail
            publishProgress(
              activityId: activityId, total: targets.count,
              success: success, fail: fail, exp: exp, name: chunk.last?.forumName ?? ""
            )
            offset += chunkSize
          }
          remaining = targets.filter { !handled.contains($0.forumId) }
        }
        let failAutoStop = TiebaPreferenceSnapshot.bool("failAutoStop", default: true)
        let slow = TiebaPreferenceSnapshot.bool("slowSignMode", default: false)
        for (index, forum) in remaining.enumerated() {
          if cancelRequested { break }
          if let itemIndex = progressItems.firstIndex(where: { $0.forumId == forum.forumId }) {
            progressItems[itemIndex].status = "signing"
            publishProgress(
              activityId: activityId, total: targets.count,
              success: success, fail: fail, exp: exp, name: forum.forumName
            )
          }
          let result = try? await signOne(forum)
          if let result, result.signed {
            success += 1
            exp += result.exp
            signedIds.append(forum.forumId)
          } else {
            fail += 1
          }
          if let itemIndex = progressItems.firstIndex(where: { $0.forumId == forum.forumId }) {
            progressItems[itemIndex].status = (result?.signed ?? false) ? "success" : "failed"
            progressItems[itemIndex].exp = result?.exp ?? 0
          }
          progressSuccess = success
          progressFail = fail
          progressExp = exp
          progressDone = success + fail
          publishProgress(
            activityId: activityId, total: targets.count,
            success: success, fail: fail, exp: exp, name: forum.forumName
          )
          if failAutoStop, !(result?.signed ?? false), fail > 0 { break }
          if index < remaining.count - 1 {
            // slowSignMode 对齐 Kotlin 的 3.5–8s 随机间隔；常规路径 1.2s 防风控。
            let delay = slow ? Double.random(in: 3.5...8.0) : 1.2
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
          }
        }
        TiebaFollowedForums.markSigned(signedIds, uid: signingUid)
        // 成长签到（F-C）：普通签到成功后再补 sign_growth；失败静默、不回滚已签结果。
        let growthDone = success > 0 ? await performGrowthSign() : false
        finishDisplay(activityId: activityId, success: success, fail: fail, exp: exp)
        activityId = nil
        isSigning = false
        onStateChange?()
        if fail == 0, success > 0 {
          TiebaSceneHaptics.fire("action-success")
        } else if success > 0 {
          TiebaSceneHaptics.fire("action-warning")
        } else {
          TiebaSceneHaptics.fire("action-fail")
        }
        if success > 0 || fail > 0 {
          let growthSuffix = growthDone ? " · 成长签到成功" : ""
          TiebaAppHooks.showSignToast(
            (fail > 0
              ? "成功 \(success) 个吧，失败 \(fail) 个，+\(exp) 经验"
              : "成功签到 \(success) 个吧，+\(exp) 经验") + growthSuffix,
            on: presenter
          )
        }
        // 勾号回填 + 由调用方（页面）失效缓存重拉服务端 is_sign。
        onFinished?()
      } catch {
        let message = TiebaErrorCopy.message(for: error)
        lastError = message
        finishDisplay(activityId: activityId, success: success, fail: fail, exp: exp)
        activityId = nil
        isSigning = false
        onStateChange?()
        TiebaSceneHaptics.fire("action-fail")
        TiebaAppHooks.showSignToast("签到失败：\(message)", success: false, on: presenter)
      }
    }
  }

  /// 成长每日签到（sign_growth）。官方协议只回 BoolResponse，**没有经验值字段**，
  /// 所以只能返回「是否提交成功」，UI 提示不带 +N（见报告「未确认字段/跨域需求」）。
  /// 任何失败（未登录、tbs 缺失、allowlist 拒绝、风控）都返回 false，由调用方静默。
  private func performGrowthSign() async -> Bool {
    do {
      _ = try await TiebaSocialAPI.signGrowth()
      return true
    } catch {
      return false
    }
  }

  // MARK: - 接口

  private struct SignOutcome {
    var forumId = ""
    var signed = false
    var exp = 0
  }

  /// 官方批量：/c/c/forum/msign（error_code 1101 = 已签）。
  private func signBatch(_ forums: [TiebaForumInfo]) async throws -> [SignOutcome] {
    let list = try await TiebaSignAPI.msign(forumIds: forums.map(\.forumId))
    var outcomes: [SignOutcome] = []
    for item in list {
      var outcome = SignOutcome()
      outcome.forumId = Self.string(item["forum_id"] ?? item["forumId"])
      let code = Self.int(item["error_code"] ?? item["errorCode"])
      outcome.signed = code == 0 || code == alreadySignedCode
      outcome.exp = outcome.signed ? Self.int(item["exp"]) : 0
      if !outcome.forumId.isEmpty { outcomes.append(outcome) }
    }
    return outcomes
  }

  /// 单吧：统一走 TiebaForumFeedAPI.sign（/c/c/forum/sign 的唯一实现）。
  private func signOne(_ forum: TiebaForumInfo) async throws -> SignOutcome {
    let result = try await TiebaForumFeedAPI.sign(
      forumName: forum.forumName,
      tbs: try await TiebaSession.requireTbs(),
      forumId: forum.forumId
    )
    var outcome = SignOutcome()
    outcome.forumId = forum.forumId
    outcome.signed = result.isSuccess || result.errorCode == alreadySignedCode
    outcome.exp = result.exp
    return outcome
  }

  // MARK: - 展示位

  private func startActivity(total: Int) -> String? {
    try? TiebaLiveActivityManager.shared.start(
      payload: TiebaLiveActivityPayload(raw: activityState(
        done: 0, total: total, name: "", success: 0, fail: 0, exp: 0, signing: true
      ))
    )
  }

  private func updateActivity(_ id: String?, done: Int, total: Int, name: String, success: Int, fail: Int, exp: Int) {
    guard let id else { return }
    let state = TiebaLiveActivityKitAttributes.ContentState(
      raw: activityState(
        done: done, total: total, name: name, success: success, fail: fail, exp: exp, signing: true
      )
    )
    if liveActivityUpdateTask != nil {
      liveActivityPendingUpdate = (id, state)
      return
    }
    let generation = liveActivityUpdateGeneration
    liveActivityUpdateTask = Task { @MainActor [weak self] in
      await TiebaLiveActivityManager.shared.update(activityId: id, state: state)
      guard let self else { return }
      while let pending = self.liveActivityPendingUpdate {
        self.liveActivityPendingUpdate = nil
        await TiebaLiveActivityManager.shared.update(
          activityId: pending.id,
          state: pending.state
        )
      }
      if self.liveActivityUpdateGeneration == generation {
        self.liveActivityUpdateTask = nil
      }
    }
  }

  /// 收尾：先把灵动岛改成完成态并**弹一条通知**（用户要的"签到完成提醒"），
  /// 再按系统默认策略结束（结束后仍短暂留在锁屏/灵动岛，用户点得到）。
  /// 通知文案与页内 pill 同源（成功数/失败数/经验），不另造一套措辞。
  private func finishDisplay(activityId: String?, success: Int, fail: Int, exp: Int) {
    guard let activityId else { return }
    let done = success + fail
    let state = activityState(
      done: done, total: max(done, 1), name: "", success: success, fail: fail, exp: exp, signing: false
    )
    var body = done == 0 ? "今天所有关注的吧都已签到过了" : "成功 \(success) 个吧"
    if fail > 0 { body += "，失败 \(fail) 个" }
    if exp > 0 { body += "，+\(exp) 经验" }
    let alert = TiebaLiveActivityAlert(
      title: done == 0 ? "无需签到" : "签到完成",
      body: body
    )
    // 弹出提示分两条通道，按前后台二选一（都走会重复弹）：
    //   - 前台：ActivityKit 的 alertConfiguration **只在 App 不在前台时展示**，
    //     而一键签到几乎总在前台跑完 ⇒ 只靠它用户什么也看不到、要下拉通知中心
    //     才知道结果（用户 2026-09-19 报）。前台改用本地通知，横幅照常弹。
    //   - 后台/锁屏：交回 ActivityKit 的 alert（灵动岛/锁屏原生形态）。
    let inForeground = UIApplication.shared.applicationState == .active
    if inForeground {
      Task { @MainActor in
        // 没授权就不投递（投了也是静默丢弃），此时灵动岛仍会更新到完成态。
        var status = await TiebaNotificationCenter.shared.permissionStatus()
        if status == .notDetermined {
          status = await TiebaNotificationCenter.shared.requestPermission()
        }
        guard TiebaForegroundNotifier.allowsDelivery(status) else { return }
        TiebaNotificationCenter.shared.deliver(
          identifier: "sign-complete-\(Int(Date().timeIntervalSince1970))",
          title: alert.title,
          body: alert.body,
          playSound: true,
          dataType: "sign_complete",
          deepLink: "tiebalite://settings/oksign"
        )
      }
    }
    liveActivityUpdateGeneration &+= 1
    let previousUpdate = liveActivityUpdateTask
    liveActivityUpdateTask = nil
    liveActivityPendingUpdate = nil
    Task { @MainActor in
      // 等在飞的进度更新结束再 end，避免旧 update 在 end 之后回写 Activity。
      await previousUpdate?.value
      await TiebaLiveActivityManager.shared.end(
        activityId: activityId,
        state: TiebaLiveActivityKitAttributes.ContentState(raw: state),
        dismissalPolicy: .default,
        alert: inForeground ? nil : alert
      )
    }
  }

  /// 签到快照的状态机（相位只有 signing / 完成）。
  private func activityState(
    done: Int, total: Int, name: String, success: Int, fail: Int, exp: Int, signing: Bool
  ) -> [String: Any] {
    let ratio = total > 0 ? min(max(Double(done) / Double(total), 0), 1) : 1
    var meta = ["已完成 \(done)/\(total)", "成功 \(success)", "失败 \(fail)"]
    if exp > 0 { meta.append("获得 \(exp) 经验") }
    let status = signing ? "\(done)/\(total)" : "完成"
    var state: [String: Any] = [
      "title": signing ? "一键签到" : "签到完成",
      "subtitle": signing
        ? (name.isEmpty ? "正在准备签到" : "正在签到 \(name)")
        : "成功 \(success) 个\(fail > 0 ? "，失败 \(fail) 个" : "")",
      "body": meta.joined(separator: " · "),
      "currentForum": name,
      "status": status,
      "pill": status,
      "progress": ratio,
      "imageName": signing ? "checkmark.circle.fill" : "checkmark.seal.fill",
      "tintColorHex": "#3B82F6",
      "accent": signing ? "#60A5FA" : "#30D158",
      "leading": signing ? "签到" : "签到",
      "trailing": signing ? "\(done)/\(total)" : "\(done)/\(total)",
    ]
    if signing {
      state["date"] = Date().addingTimeInterval(60).timeIntervalSince1970 * 1000
      state["extra"] = ["currentForum": name, "success": "\(success)", "fail": "\(fail)", "exp": "\(exp)"]
    }
    return state
  }

  // MARK: - 工具

  private static func string(_ value: Any?) -> String {
    if let string = value as? String { return string }
    if let number = value as? NSNumber { return number.stringValue }
    return ""
  }

  private static func int(_ value: Any?) -> Int {
    if let number = value as? NSNumber { return number.intValue }
    if let string = value as? String { return Int(string) ?? 0 }
    return 0
  }
}

// MARK: - 结果 toast（玻璃 pill）

/// 签到结果 toast：尺寸沿用旧查看器 pill（圆角 18 / 图标 18 / 2.2s 自动消失），
/// 材质走系统玻璃（部署底线 iOS 26，UIGlassEffect 恒可用），不再手写深色底。
/// ⚠️ TiebaPhotoBrowser 里还有同名用途的旧 pill（那个文件不在本批改动范围）。