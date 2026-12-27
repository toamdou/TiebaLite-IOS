// 首页「一键签到」的实现：
// 官方批量 msign（与后台自动签到同一条通道）为主，失败/关闭官方接口时按吧串行
// sign 兜底；结果走应用内 pill + 触觉，勾号回填关注列表。
// 前台由页内提示反馈，后台由灵动岛负责。
import Foundation
import UIKit

/// /c/c/forum/msign 的唯一请求构造点：前台一键签到与后台自动签到（BGTask）共用，
/// 避免 user_id / stoken 这类参数在两条路径上漂移。
nonisolated enum TiebaSignAPI {
  struct SubmissionStopped: Error {
    var cause: Error? = nil
  }

  static func msign(
    forumIds: [String], timeout: Double = 25,
    canSubmit: (@MainActor @Sendable () -> Bool)? = nil
  ) async throws -> [[String: Any]] {
    let snapshot = TiebaBackgroundSnapshot.shared
    let uid = snapshot.uid
    // tbs 缺失会向 /c/s/login 续期。
    let tbs: String
    do { tbs = try await TiebaSession.requireTbs() }
    catch {
      guard canSubmit != nil else { throw error }
      throw SubmissionStopped(cause: error)
    }
    if let canSubmit, !(await canSubmit()) { throw SubmissionStopped() }
    try Task.checkCancellation()
    guard snapshot.uid == uid, !uid.isEmpty, !snapshot.bduss.isEmpty else { throw CancellationError() }
    let response = try await TiebaNativeClient.shared.postForm(
      urlString: "https://c.tieba.baidu.com/c/c/forum/msign",
      fields: [
        "forum_ids": forumIds.joined(separator: ","),
        "tbs": tbs,
        "authsid": "null",
        "stoken": snapshot.stoken,
        "user_id": uid,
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
    /// pending / signing / success / failed / unconfirmed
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
  /// 最近一次签到结束的展示投影（页面结果卡/Toast/通知/灵动岛共用同一来源）。
  /// 仅展示状态：不参与任何请求/分批/取消/调度判断。
  private(set) var lastOutcome: TiebaSignOutcome?
  /// 进度观察者（onStateChange/onFinished 是单消费者，设置页另走这一路）。
  private var progressObservers: [UUID: () -> Void] = [:]
  private(set) var cancelRequested = false
  /// Live Activity 更新合并：同一时刻最多一条 update 在飞，期间只保留最新状态，
  /// 避免每批/每吧都 spawn 一个 Task 与 ActivityKit IPC 抢跑。
  private var liveActivityUpdateTask: Task<Void, Never>?
  private var activityProgress: TiebaSignActivityProgress<TiebaLiveActivityKitAttributes.ContentState>?
  private var activityDelay: Task<Void, Never>?
  private let activityEpoch = ContinuousClock.now

  /// 请求取消：当前吧结束后停止（旧页「取消签到」同语义）。
  func cancel() {
    guard isSigning, !cancelRequested else { return }
    cancelRequested = true
    intervalTask?.cancel()
    notifyProgress()
  }

  // 重试核对列表本身失败时仍保留原范围，不能退化为全量签到。
  private var requestedRetryIDs: Set<String>?
  var retryIDs: Set<String>? {
    guard progressDay == TiebaFollowedForums.today() else { return nil }
    guard !progressItems.isEmpty else { return requestedRetryIDs }
    let failed = progressItems.filter { $0.status == "failed" || $0.status == "signing" || $0.status == "unconfirmed" }
    let targets = failed.isEmpty ? progressItems.filter { $0.status == "pending" } : failed
    return Set(targets.map(\.forumId))
  }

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

  // 已经提交但未收到回执时，不能把零个已确认结果解释成“未开始”。
  private func displayCopy(for outcome: TiebaSignOutcome) -> TiebaSignCopy {
    let unknown = progressItems.filter { $0.status == "unconfirmed" }.count
    if unknown > 0 {
      let title = cancelRequested ? "已取消签到" : "部分签到结果未确认"
      var lines = ["已签到 \(progressSuccess) 个吧，\(unknown) 个待核对"]
      if progressFail > 0 { lines.append("失败 \(progressFail) 个") }
      return TiebaSignCopy(title: title, lines: lines, isPositive: false)
    }
    return outcome.copy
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

  private var sessionObserver: TiebaPreferenceObservation?
  private var owner = ""
  private var run: Task<Void, Never>?
  private var intervalTask: Task<Void, Never>?
  private var activeIsland: String?
  private var singles = Set<String>()
  private var backgroundRun: UUID?

  func reserveBackgroundSign(uid: String) -> UUID? {
    syncAccount()
    guard !uid.isEmpty, owner == uid, !isSigning, singles.isEmpty, backgroundRun == nil else { return nil }
    let token = UUID()
    backgroundRun = token
    return token
  }

  func ownsBackgroundSign(_ token: UUID) -> Bool { backgroundRun == token }

  func endBackgroundSign(_ token: UUID) {
    if backgroundRun == token { backgroundRun = nil }
  }
  private(set) var accountGeneration = 0
  private(set) var progressDay = ""

  private init() {
    let token = NotificationCenter.default.addObserver(
      forName: TiebaSession.didChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.syncAccount() }
    }
    sessionObserver = TiebaPreferenceObservation(observer: token)
    syncAccount()
  }

  func syncAccount() {
    let snapshot = TiebaBackgroundSnapshot.shared
    let uid = snapshot.bduss.isEmpty ? "" : snapshot.uid
    let expired = !progressDay.isEmpty && progressDay != TiebaFollowedForums.today()
    guard uid != owner || expired else { return }
    if uid != owner {
      owner = uid
      accountGeneration &+= 1
      singles.removeAll()
      backgroundRun = nil
    }
    intervalTask?.cancel()
    intervalTask = nil
    run?.cancel()
    run = nil
    cancelRequested = false
    isSigning = false
    progressDay = ""
    requestedRetryIDs = nil
    progressItems = []
    progressDone = 0
    progressSuccess = 0
    progressFail = 0
    progressExp = 0
    lastError = nil
    lastOutcome = nil
    let update = stopActivityProgress()
    if let id = activeIsland {
      activeIsland = nil
      Task {
        await update?.value
        await TiebaLiveActivityManager.shared.end(activityId: id,
          state: TiebaLiveActivityStateBuilder.interrupted(), dismissalPolicy: .immediate)
      }
    }
    notifyProgress()
  }

  func beginSingle(_ id: String, uid: String) -> Int? {
    syncAccount()
    guard !isSigning, backgroundRun == nil, !uid.isEmpty, uid == owner, singles.insert(id).inserted else { return nil }
    return accountGeneration
  }

  func endSingle(_ id: String, generation: Int) {
    if generation == accountGeneration { singles.remove(id) }
  }

  func start(presenter: UIViewController, retryIDs: Set<String>? = nil) {
    syncAccount()
    guard !isSigning else { return }
    guard singles.isEmpty, backgroundRun == nil else {
      TiebaAppHooks.showSignToast("单吧签到中，请稍后再试", success: false, on: presenter)
      return
    }
    let snapshot = TiebaBackgroundSnapshot.shared
    guard !snapshot.bduss.isEmpty, !owner.isEmpty else {
      TiebaAppHooks.showSignToast("未登录或登录信息已过期，请重新登录", success: false, on: presenter)
      return
    }
    let needsVerification = retryIDs != nil || (progressDay == TiebaFollowedForums.today()
      && (lastError != nil || requestedRetryIDs != nil || progressItems.contains { $0.status == "unconfirmed" }))
    requestedRetryIDs = retryIDs
    progressDay = TiebaFollowedForums.today()
    isSigning = true
    cancelRequested = false
    lastError = nil
    lastOutcome = nil
    progressItems = []
    progressDone = 0
    progressSuccess = 0
    progressFail = 0
    progressExp = 0
    notifyProgress()
    onStateChange?()
    let signingDay = progressDay
    let signingUid = owner
    let generation = accountGeneration

    // 展示位只有灵动岛（liveActivitySignEnabled 关掉就后台静默完成）。
    let islandMode = TiebaPreferenceSnapshot.bool("liveActivitySignEnabled", default: true)
    var activityId: String? = islandMode ? startActivity(total: 0) : nil

    activeIsland = activityId
    run = Task { @MainActor in
      let current = { [self] in
        syncAccount()
        return generation == accountGeneration && signingDay == progressDay && !Task.isCancelled
      }
      guard current() else { return }
      defer { if generation == accountGeneration && signingDay == progressDay { run = nil } }
      var success = 0
      var fail = 0
      var exp = 0
      var totalTargets = 0
      var signedIds: [String] = []
      do {
        if cancelRequested { throw CancellationError() }
        // 关注列表 5 分钟内仍新鲜时直接复用快照，不再强制全量 forumGuide 重拉；
        // 快照过期走 fetchAll(force: false)（内存→磁盘→网络按需回落）。
        let forums: [TiebaForumInfo]
        if needsVerification {
          // 未确认的请求可能已经写入，先核对服务端再决定重试范围。
          forums = try await TiebaFollowedForums.fetchAll(force: true)
        } else if let fresh = TiebaFollowedForums.freshSnapshot() {
          forums = fresh
        } else {
          forums = try await TiebaFollowedForums.fetchAll(force: false)
        }
        guard current() else { return }
        var seen = Set<String>()
        let targets = forums.filter {
          !$0.isSign && !$0.forumId.isEmpty && (retryIDs?.contains($0.forumId) ?? true)
            && seen.insert($0.forumId).inserted
        }
        if cancelRequested { throw CancellationError() }
        if targets.isEmpty, retryIDs != nil {
          requestedRetryIDs = nil
          // 重试范围已经全部签过或不再关注，不能据此声称全量完成。
          if let activityId {
            activeIsland = nil
            await stopActivityProgress()?.value
            await TiebaLiveActivityManager.shared.end(activityId: activityId,
              state: TiebaLiveActivityStateBuilder.interrupted(), dismissalPolicy: .immediate)
            guard current() else { return }
          }
          isSigning = false
          onStateChange?()
          notifyProgress()
          onFinished?()
          if presenter.viewIfLoaded?.window != nil, UIApplication.shared.applicationState == .active {
            TiebaAppHooks.showSignToast("没有需要重试的吧", success: true, on: presenter)
          }
          return
        }
        guard !targets.isEmpty else {
          // 成长签到（F-C）：吧签与成长任务互相独立，即使全部吧都已签也补一次；
          // 失败静默 —— 普通签到结果不受影响（allowlist 拒发/风控都在这里吞掉）。
          let growthDone = await performGrowthSign()
          guard current() else { return }
          if cancelRequested { throw CancellationError() }
          let outcome = TiebaSignOutcome.noTargets(growthDone: growthDone)
          finishDisplay(activityId: activityId, outcome: outcome, total: 0)
          isSigning = false
          onStateChange?()
          notifyProgress()
          onFinished?()
          guard presenter.viewIfLoaded?.window != nil, UIApplication.shared.applicationState == .active else { return }
          TiebaAppHooks.showSignToast(
            outcome.copy.toastText, success: outcome.copy.isPositive, on: presenter
          )
          return
        }
        totalTargets = targets.count
        updateActivity(activityId, done: 0, total: targets.count, name: "", success: 0, fail: 0, exp: 0)
        progressItems = targets.map { ProgressItem(forumId: $0.forumId, forumName: $0.forumName) }
        notifyProgress()

        let official = TiebaPreferenceSnapshot.bool("useOfficialSign", default: true)
          && !TiebaPreferenceSnapshot.bool("slowSignMode", default: false)
        var remaining = targets
        let failAutoStop = TiebaPreferenceSnapshot.bool("failAutoStop", default: true)
        if official {
          // 官方 msign 原来一次提交全部吧，或按 5 个一批切块会打出大量请求/Live
          // Activity 更新；适度放大到 20 个一批，兼顾进度可见性与服务端压力。
          let chunkSize = 20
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
            guard current() else { return }
            let outcomes: [SignOutcome]
            do {
              outcomes = try await signBatch(chunk)
            } catch {
              guard current() else { return }
              for index in progressItems.indices where progressItems[index].status == "signing" {
                progressItems[index].status = error is TiebaSignAPI.SubmissionStopped ? "pending" : "unconfirmed"
              }
              throw (error as? TiebaSignAPI.SubmissionStopped)?.cause ?? error
            }
            guard current() else { return }
            for item in outcomes {
              if item.signed { success += 1; exp += item.exp; signedIds.append(item.forumId) }
              else {
                fail += 1
                if !item.reason.isEmpty { lastError = item.reason }
              }
              if let index = progressItems.firstIndex(where: { $0.forumId == item.forumId }) {
                progressItems[index].status = item.signed ? "success" : "failed"
                progressItems[index].exp = item.exp
              }
            }
            for index in progressItems.indices where progressItems[index].status == "signing" {
              progressItems[index].status = "unconfirmed"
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
            if failAutoStop && fail > 0 { break }
          }
          // 缺失回执先对账。只把仍关注且明确未签的吧交给单吧接口。
          let unknown = Set(progressItems.filter { $0.status == "unconfirmed" }.map(\.forumId))
          remaining = []
          if !unknown.isEmpty, !cancelRequested, !(failAutoStop && fail > 0) {
            let verified = try await TiebaFollowedForums.fetchAll(force: true)
            guard current() else { return }
            let signed = Set(verified.filter(\.isSign).map(\.forumId)).intersection(unknown)
            let followed = Set(verified.map(\.forumId))
            for index in progressItems.indices where signed.contains(progressItems[index].forumId) {
              progressItems[index].status = "success"
            }
            success += signed.count
            signedIds.append(contentsOf: signed)
            progressSuccess = success
            progressDone = success + fail
            remaining = targets.filter {
              unknown.contains($0.forumId) && followed.contains($0.forumId) && !signed.contains($0.forumId)
            }
            notifyProgress()
          }
        }
        let slow = TiebaPreferenceSnapshot.bool("slowSignMode", default: false)
        for (index, forum) in remaining.enumerated() {
          guard current() else { return }
          if cancelRequested || (failAutoStop && fail > 0) { break }
          guard let itemIndex = progressItems.firstIndex(where: { $0.forumId == forum.forumId }) else { continue }
          let previousStatus = progressItems[itemIndex].status
          progressItems[itemIndex].status = "signing"
          publishProgress(
            activityId: activityId, total: targets.count,
            success: success, fail: fail, exp: exp, name: forum.forumName
          )
          do {
            let result = try await signOne(forum)
            guard current() else { return }
            if result.signed {
              success += 1
              exp += result.exp
              signedIds.append(forum.forumId)
            } else {
              if !result.reason.isEmpty { lastError = result.reason }
              fail += 1
            }
            progressItems[itemIndex].status = result.signed ? "success" : "failed"
            progressItems[itemIndex].exp = result.signed ? result.exp : 0
          } catch {
            guard current() else { return }
            if let stopped = error as? TiebaSignAPI.SubmissionStopped {
              progressItems[itemIndex].status = previousStatus
              throw stopped.cause ?? error
            }
            // 请求已发出，断网或超时不能证明服务端没有写入。
            progressItems[itemIndex].status = "unconfirmed"
            lastError = TiebaErrorCopy.message(for: error)
            if failAutoStop || cancelRequested { throw error }
          }
          progressSuccess = success
          progressFail = fail
          progressExp = exp
          progressDone = success + fail
          publishProgress(
            activityId: activityId, total: targets.count,
            success: success, fail: fail, exp: exp, name: forum.forumName
          )
          if failAutoStop, fail > 0 { break }
          if !cancelRequested, index < remaining.count - 1 {
            // slowSignMode 对齐 Kotlin 的 3.5–8s 随机间隔；常规路径 1.2s 防风控。
            let delay = slow ? Double.random(in: 3.5...8.0) : 1.2
            let interval = Task<Void, Never> {
              try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            intervalTask = interval
            await interval.value
            guard current() else { return }
            intervalTask = nil
          }
        }
        guard current() else { return }
        TiebaFollowedForums.markSigned(signedIds, uid: signingUid)
        // 成长签到（F-C）：普通签到成功后再补 sign_growth；失败静默、不回滚已签结果。
        let growthDone = success > 0 && !cancelRequested ? await performGrowthSign() : false
        guard current() else { return }
        let done = success + fail
        let wasCancelled = cancelRequested
        let outcome: TiebaSignOutcome = wasCancelled
          ? .cancelled(success: success, fail: fail, exp: exp, done: done, total: totalTargets)
          : fail > 0 || done != totalTargets
            ? .failed(message: lastError ?? "部分贴吧未签到", success: success, fail: fail, exp: exp)
            : .completed(success: success, fail: fail, exp: exp, growthDone: growthDone)
        finishDisplay(activityId: activityId, outcome: outcome, total: totalTargets)
        activityId = nil
        isSigning = false
        onStateChange?()
        notifyProgress()
        if !wasCancelled, presenter.viewIfLoaded?.window != nil, UIApplication.shared.applicationState == .active {
          let feedback = success == totalTargets ? "action-success" : (success > 0 ? "action-warning" : "action-fail")
          TiebaSceneHaptics.fire(feedback)
        }
        if presenter.viewIfLoaded?.window != nil, UIApplication.shared.applicationState == .active {
          TiebaAppHooks.showSignToast(
            displayCopy(for: outcome).toastText, success: outcome.copy.isPositive, on: presenter
          )
        }
        // 勾号回填 + 由调用方（页面）失效缓存重拉服务端 is_sign。
        onFinished?()
      } catch {
        guard current() else { return }
        if !signedIds.isEmpty { TiebaFollowedForums.markSigned(signedIds, uid: signingUid) }
        let message = TiebaErrorCopy.message(for: error)
        lastError = cancelRequested ? nil : message
        let outcome: TiebaSignOutcome = cancelRequested
          ? .cancelled(success: success, fail: fail, exp: exp, done: success + fail, total: totalTargets)
          : .failed(message: message, success: success, fail: fail, exp: exp)
        finishDisplay(activityId: activityId, outcome: outcome, total: totalTargets)
        activityId = nil
        isSigning = false
        onStateChange?()
        notifyProgress()
        if !signedIds.isEmpty { onFinished?() }
        if !cancelRequested, presenter.viewIfLoaded?.window != nil, UIApplication.shared.applicationState == .active {
          TiebaSceneHaptics.fire("action-fail")
        }
        guard presenter.viewIfLoaded?.window != nil, UIApplication.shared.applicationState == .active else { return }
        TiebaAppHooks.showSignToast(
          displayCopy(for: outcome).toastText, success: false, on: presenter
        )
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
    var reason = ""
    var signed = false
    var exp = 0
  }

  /// 官方批量：/c/c/forum/msign（error_code 1101 = 已签）。
  private func signBatch(_ forums: [TiebaForumInfo]) async throws -> [SignOutcome] {
    let generation = accountGeneration
    let list = try await TiebaSignAPI.msign(forumIds: forums.map(\.forumId)) { [self] in
      generation == accountGeneration && !cancelRequested && progressDay == TiebaFollowedForums.today()
    }
    var receipts = TiebaSignReceipts(forums.map(\.forumId))
    var outcomes: [SignOutcome] = []
    for item in list {
      var outcome = SignOutcome()
      outcome.forumId = Self.string(item["forum_id"] ?? item["forumId"])
      guard let code = receipts.accept(id: outcome.forumId,
        code: Self.string(item["error_code"] ?? item["errorCode"])) else { continue }
      outcome.reason = Self.string(item["error_msg"] ?? item["errorMsg"])
      outcome.signed = code == 0 || code == alreadySignedCode
      outcome.exp = code == 0 ? max(0, Self.int(item["exp"])) : 0
      if !outcome.forumId.isEmpty { outcomes.append(outcome) }
    }
    return outcomes
  }

  /// 单吧：统一走 TiebaForumFeedAPI.sign（/c/c/forum/sign 的唯一实现）。
  private func signOne(_ forum: TiebaForumInfo) async throws -> SignOutcome {
    let tbs: String
    do { tbs = try await TiebaSession.requireTbs() }
    catch { throw TiebaSignAPI.SubmissionStopped(cause: error) }
    try Task.checkCancellation()
    guard progressDay == TiebaFollowedForums.today(), !cancelRequested, owner == TiebaBackgroundSnapshot.shared.uid, !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      throw TiebaSignAPI.SubmissionStopped()
    }
    let result: TiebaForumSignResult
    do {
      result = try await TiebaForumFeedAPI.sign(forumName: forum.forumName, tbs: tbs, forumId: forum.forumId)
    } catch let rejection as TiebaViewModelError {
      return SignOutcome(forumId: forum.forumId, reason: TiebaErrorCopy.message(for: rejection),
        signed: rejection.code == Double(alreadySignedCode))
    }
    var outcome = SignOutcome()
    outcome.forumId = forum.forumId
    outcome.signed = result.isSuccess || result.errorCode == alreadySignedCode
    outcome.reason = result.errorMessage
    outcome.exp = result.isSuccess ? max(0, result.exp) : 0
    return outcome
  }

  // MARK: - 展示位

  private func startActivity(total: Int) -> String? {
    let state = TiebaLiveActivityStateBuilder.signing(
      done: 0, total: total, currentForum: "", success: 0, fail: 0, exp: 0
    )
    guard let id = try? TiebaLiveActivityManager.shared.start(
      payload: TiebaLiveActivityPayload(state: state)
    ) else { return nil }
    activityProgress = .init(initial: state)
    return id
  }

  private func stopActivityProgress() -> Task<Void, Never>? {
    activityDelay?.cancel()
    activityDelay = nil
    activityProgress = nil
    defer { liveActivityUpdateTask = nil }
    return liveActivityUpdateTask
  }

  private func updateActivity(_ id: String?, done: Int, total: Int, name: String, success: Int, fail: Int, exp: Int) {
    guard let id, activeIsland == id else { return }
    let state = TiebaLiveActivityStateBuilder.signing(
      done: done, total: total, currentForum: name, success: success, fail: fail, exp: exp
    )
    activityProgress?.offer(state)
    guard liveActivityUpdateTask == nil, activityProgress?.pending != nil else { return }
    liveActivityUpdateTask = Task { @MainActor [weak self] in
      guard let self else { return }
      while self.activeIsland == id, let progress = self.activityProgress, progress.pending != nil {
        let elapsed = self.activityEpoch.duration(to: .now)
        if let latest = self.activityProgress?.take(at: elapsed) {
          await TiebaLiveActivityManager.shared.update(activityId: id, state: latest)
        } else {
          let delay = Task<Void, Never> { try? await Task.sleep(for: progress.delay(at: elapsed)) }
          self.activityDelay = delay
          await delay.value
          guard self.activeIsland == id else { return }
          self.activityDelay = nil
        }
      }
      if self.activeIsland == id { self.liveActivityUpdateTask = nil }
    }
  }

  /// 收尾时等待最后一条进度更新，避免覆盖最终结果。
  /// 通知/Toast/灵动岛/页面结果共用 `outcome.copy` 一套文案与数字。
  private func finishDisplay(activityId: String?, outcome: TiebaSignOutcome, total: Int) {
    activeIsland = nil
    let generation = accountGeneration
    lastOutcome = outcome
    guard let activityId else { return }
    let copy = displayCopy(for: outcome)
    var state = TiebaLiveActivityStateBuilder.terminal(outcome, total: total)
    state.subtitle = copy.firstLine
    state.body = copy.body
    let alert = TiebaLiveActivityAlert(
      title: copy.notificationTitle,
      body: copy.notificationBody
    )
    // 前台仅由页内提示播报，后台交给 ActivityKit。
    let inForeground = UIApplication.shared.applicationState == .active
    let previousUpdate = stopActivityProgress()
    let dismissalPolicy: TiebaLiveActivityDismissalPolicy = .after(
      Date().addingTimeInterval(TiebaSignOutcome.completionDisplaySeconds)
    )
    Task { @MainActor in
      // 等在飞的进度更新结束再 end，避免旧 update 在 end 之后回写 Activity。
      await previousUpdate?.value
      guard generation == accountGeneration else {
        await TiebaLiveActivityManager.shared.end(activityId: activityId,
          state: TiebaLiveActivityStateBuilder.interrupted(), dismissalPolicy: .immediate)
        return
      }
      await TiebaLiveActivityManager.shared.end(
        activityId: activityId,
        state: state,
        dismissalPolicy: dismissalPolicy,
        alert: inForeground ? nil : alert
      )
    }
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

// MARK: - 结果展示

/// 结果展示统一由 `TiebaSignOutcome` / `TiebaSignCopy` 投影：
/// 页内 Toast、前台本地通知、灵动岛/锁屏通知与设置页结果卡共用同一套文案。
/// Toast 视图本体在 UI/Overlay/TiebaSignToast.swift（中性表面 + 6pt 圆角）。
