import Foundation
import UserNotifications

/// Baidu Tieba returns error_code 1101 for a forum that is already signed
/// today. Both /c/c/forum/msign and /c/c/forum/sign use it. It is a
/// successful state, never a failure.
private let alreadySignedErrorCode = 1101

/// 自动签到：BGProcessingTask 工作体、签到协调状态（day-scoped、uid 命名空间）、
/// 签到提醒本地通知。
extension TiebaBackgroundSync {
  func performAutoSign() async throws {
    let snapshot = TiebaBackgroundSnapshot.shared
    guard !snapshot.tbs.isEmpty, !snapshot.forumIds.isEmpty else { return }
    let uid = snapshot.uid
    let day = dayKey()
    guard let token = await TiebaSignService.shared.reserveBackgroundSign(uid: uid) else { return }
    defer { Task { @MainActor in TiebaSignService.shared.endBackgroundSign(token) } }

    // Coordination with the foreground sign channel:
    // 1. Forums a native auto-sign already completed today are persisted under
    //    `autoSignSuccessKey(uid)`. Skip them so a re-run (or a run that fires
    //    after the user signed manually in the foreground) does not re-hit the
    //    server.
    // 2. The server is idempotent: msign returns error_code 1101 for forums
    //    already signed today (by this app or another client). Those are
    //    classified as "已签到" (successful state), NOT as failures, so the
    //    completion notification never misreports "失败 N".
    var targets = snapshot.forumIds
    let foreground = TiebaFollowedForums.currentSnapshot()?.filter(\.isSign).map(\.forumId) ?? []
    let alreadySignedToday = Set(loadAutoSignSuccessIds(uid: uid, day: day)).union(foreground)
    var unique = Set<String>()
    targets = targets.filter { !$0.isEmpty && $0 != "0" && unique.insert($0).inserted }
    if !alreadySignedToday.isEmpty {
      targets = targets.filter { !alreadySignedToday.contains($0) }
    }
    if targets.isEmpty {
      return
    }

    guard !uid.isEmpty, snapshot.uid == uid else { return }
    let list = try await TiebaSignAPI.msign(forumIds: targets) {
      TiebaBackgroundSnapshot.shared.uid == uid && TiebaSignReceipts.day(Date(), compact: true) == day
        && TiebaSignService.shared.ownsBackgroundSign(token)
    }
    // 请求在途期间切号/登出：签到结果不能写进旧账号的协调状态/摘要/通知。
    guard await TiebaSignService.shared.ownsBackgroundSign(token), TiebaBackgroundSnapshot.shared.uid == uid, day == dayKey() else { return }

    var success = 0
    var fail = 0
    var alreadySigned = 0
    var exp = 0
    var successIds = Set(alreadySignedToday)

    var receipts = TiebaSignReceipts(targets)
    for item in list {
      let id = string(item["forum_id"] ?? item["forumId"])
      guard let code = receipts.accept(id: id, code: string(item["error_code"] ?? item["errorCode"])) else { continue }
      if code == alreadySignedErrorCode {
        alreadySigned += 1
        successIds.insert(id)
      } else if code == 0 {
        success += 1
        exp += max(0, int(item["exp"]))
        successIds.insert(id)
      } else {
        fail += 1
      }
    }

    TiebaFollowedForums.markSigned(Array(successIds), uid: uid)
    saveAutoSignSuccessIds(uid: uid, day: day, ids: Array(successIds))
    saveLastAutoSignSummary(
      uid: uid,
      day: day,
      success: success,
      fail: fail,
      alreadySigned: alreadySigned,
      exp: exp
    )

    let pending = receipts.pending
    if !pending.isEmpty {
      sendNotification("部分签到结果未确认", "已确认签到 \(success + alreadySigned) 个吧，失败 \(fail) 个，待核对 \(pending.count) 个。",
        identifier: "sign_complete", silent: TiebaPreferenceSnapshot.bool("signSilent", default: false))
    } else if !list.isEmpty {
      // 文案与手动签到（灵动岛 / Toast / 通知 / 结果卡）同源：
      // msign 的 1101「已签到」与手动 signBatch 一样计入成功；成功/失败/经验
      // 的标题与正文统一由 TiebaSignOutcome.copy 投影，不再手写旧句式。
      let outcome = TiebaSignOutcome.completed(
        success: success + alreadySigned,
        fail: fail,
        exp: exp,
        growthDone: false
      )
      let copy = outcome.copy
      sendNotification(
        copy.notificationTitle, copy.notificationBody, identifier: "sign_complete",
        silent: TiebaPreferenceSnapshot.bool("signSilent", default: false)
      )
    }
  }

  // Auto-sign coordination state (day-scoped, uid-namespaced)

  // getLastAutoSignSummary / clearAutoSignSummary 已于 2026-08-25 删除：
  // 全仓零引用（旧实现侧从未接入，前台签到走自己的协调状态），保留
  // saveLastAutoSignSummary / clearBackgroundSnapshot 的写路径。
  private func dayKey(_ date: Date = Date()) -> String {
    TiebaSignReceipts.day(date, compact: true)
  }

  private func loadAutoSignSuccessIds(uid: String, day: String) -> [String] {
    guard let raw = defaults.string(forKey: autoSignSuccessKey(uid)),
          let json = decodeJSON(raw) as? [String: Any],
          json["day"] as? String == day
    else {
      return []
    }
    return json["ids"] as? [String] ?? []
  }

  private func saveAutoSignSuccessIds(uid: String, day: String, ids: [String]) {
    saveJSON(["day": day, "ids": ids], forKey: autoSignSuccessKey(uid))
  }

  private func saveLastAutoSignSummary(
    uid: String,
    day: String,
    success: Int,
    fail: Int,
    alreadySigned: Int,
    exp: Int
  ) {
    let payload: [String: Any] = [
      "day": day,
      "success": success,
      "fail": fail,
      "alreadySigned": alreadySigned,
      "exp": exp,
      "timestamp": Int(Date().timeIntervalSince1970 * 1000)
    ]
    saveJSON(payload, forKey: autoSignSummaryKey(uid))
  }

  func scheduleSignReminder(hour: Int, minute: Int) {
    guard (0...23).contains(hour), (0...59).contains(minute) else { return }
    var date = DateComponents()
    date.hour = hour
    date.minute = minute
    // 固定 id 重排即覆盖（同 id 的 pending 请求被替换），无需先 remove。
    TiebaNotificationCenter.shared.deliver(
      identifier: "auto_sign_reminder",
      title: "一键签到",
      body: "已安排，将在系统空闲时尝试",
      playSound: true,
      badge: 1,
      dataType: "auto_sign_reminder",
      trigger: UNCalendarNotificationTrigger(dateMatching: date, repeats: true)
    )
  }

  func cancelSignReminder() {
    TiebaNotificationCenter.shared.cancel(identifier: "auto_sign_reminder")
  }
}
