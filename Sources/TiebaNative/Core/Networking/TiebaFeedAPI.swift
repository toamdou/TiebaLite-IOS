// 发现页数据访问：推荐（proto cmd=309264）/ 关注（309474）信息流、热榜（309661）、
// 不感兴趣上报，以及首页 SWR 快照（沿用同一份 KV 键）。
// 行字典一律经 TiebaViewModelMapper（与帖子页/话题页同一份信息流映射）。
import Foundation
import SwiftProtobuf
import UIKit

enum TiebaFeedAPI {
  struct FeedPage: Sendable {
    var items: [TiebaTypedFeedItem] = []
    var hasMore = false
  }

  struct UserLikePage: Sendable {
    var items: [TiebaTypedFeedItem] = []
    var pageTag = ""
    var hasMore = false
  }

  struct Hot: Sendable {
    struct Topic: Sendable {
      var id = ""
      var name = ""
    }

    struct Tab: Sendable {
      var code = ""
      var name = ""
    }

    struct Thread: Sendable {
      var item: TiebaTypedFeedItem = TiebaTypedFeedItem()
      var hotNum: Double = 0
      var agreeNum: Double = 0
    }

    var topics: [Topic] = []
    var tabs: [Tab] = []
    var threads: [Thread] = []
    var hasMoreTopics = false
  }

  /// 推荐页容量（沿用客户端取值：无 page 字段，翻页按条目数判）。
  static let personalizedPageSize = 11
  /// 历史版本写过的键：只用于写入时顺手清理。
  private static let snapshotKey = "@tiebalite:feed_snapshot_v1"

  /// 关注流增量时间戳（模块级游标）。
  /// **按天作用域**：进程挂夜后第二天第一次刷新仍带着昨天的游标，会让服务端只回
  /// "昨天之后"的增量；跨天就当没有游标、从头拉一次（与签到态同一条纪律）。
  ///
  /// B4：原来两个 `nonisolated(unsafe)` 静态变量跨线程无锁读写（userLike 的 async
  /// 调用可与另一路读取交错），现收进 TiebaMutex —— 读改写同锁，跨天归零与
  /// "成功后推进"仍是一个原子步骤，对外游标语义不变。
  private struct UserLikeCursor {
    var unix = 0
    var day = ""
    var uid = ""
  }

  private static let userLikeCursor = TiebaMutex(UserLikeCursor())

  private static let cursorDayFormatter: DateFormatter = TiebaDateFormats.fixed("yyyy-MM-dd", timeZone: TimeZone(identifier: "Asia/Shanghai") ?? .current)

  private static func cursorDay() -> String { cursorDayFormatter.string(from: Date()) }

  /// 当前应当使用的游标：跨天或切号 → 0（重新拉，不走增量）。
  private static func currentUserLikeUnix(uid: String) -> Int {
    let today = cursorDay()
    return userLikeCursor.withLock { cursor in
      guard cursor.uid == uid, cursor.day == today else {
        cursor.unix = 0
        cursor.day = today
        cursor.uid = uid
        return 0
      }
      return cursor.unix
    }
  }

  /// 成功响应带回的服务端游标：只前进不后退（并发/乱序响应下单调，语义仍是
  /// "记住最近一次成功请求的 requestUnix"），并刷新按天作用域的日期。
  /// 只接受当前账号/当天作用域的响应：切号后迟到的旧账号响应直接丢弃。
  private static func advanceUserLikeUnix(_ next: Int, uid: String) {
    let today = cursorDay()
    userLikeCursor.withLock { cursor in
      guard cursor.uid == uid, cursor.day == today else { return }
      if next > cursor.unix { cursor.unix = next }
    }
  }

  // MARK: - 推荐 / 关注

  static func personalized(loadType: Int, page: Int) async throws -> FeedPage {
    return try await TiebaHttpClient.withReadBudget(seconds: 35) {
      let uid = TiebaBackgroundSnapshot.shared.uid
      let data = try await TiebaForumAPI.protoPost(
        path: "/c/f/excellent/personalized",
        cmd: "309264",
        coalescingKey: "feed-personalized|\(uid)|\(loadType)|\(page)"
      ) { common in
        var body = Tieba_PersonalizedRequestData()
        body.common = common
        body.loadType = UInt32(clamping: loadType)
        body.pn = UInt32(clamping: page)
        body.pageThreadCount = UInt32(personalizedPageSize)
        body.qType = 1
        body.newNetType = 1
        body.scrDip = 3
        body.scrH = 2532
        body.scrW = 1170
        body.appPos.apMac = "02:00:00:00:00:00"
        body.appPos.apConnected = true
        body.appPos.coordinateType = "BD09LL"
        var request = Tieba_PersonalizedRequest()
        request.data = body
        return request
      }
      // 纯强类型直解：Wire → SwiftProtobuf → [TiebaTypedFeedItem]（零 [String: Any]、零 @unchecked Sendable）。
      try TiebaHttpClient.checkReadBudget()
      TiebaLoadTrace.current?.mark("decode")
      let items = try await Task.detached(priority: .userInitiated) { () throws -> [TiebaTypedFeedItem] in
        let response = try Tieba_PersonalizedResponse(serializedBytes: data)
        try TiebaFeedDirectDecoder.assertSuccess(error: response.error, hasError: response.hasError)
        return TiebaFeedDirectDecoder.typedFeedItems(response)
      }.value
      return FeedPage(items: items, hasMore: items.count >= personalizedPageSize)
    }
  }

  static func userLike(pageTag: String, loadType: Int) async throws -> UserLikePage {
    return try await TiebaHttpClient.withReadBudget(seconds: 35) {
      let uid = TiebaBackgroundSnapshot.shared.uid
      let unix = currentUserLikeUnix(uid: uid)
      let data = try await TiebaForumAPI.protoPost(
        path: "/c/f/concern/userlike",
        cmd: "309474",
        coalescingKey: "feed-userlike|\(uid)|\(pageTag.utf8.count):\(pageTag)|\(loadType)|\(unix)"
      ) { common in
        var body = Tieba_UserLike_UserLikeRequestData()
        body.common = common
        body.pageTag = pageTag
        body.lastRequestUnix = UInt64(max(unix, 0))
        body.followType = 1
        body.loadType = Int32(clamping: loadType)
        var request = Tieba_UserLike_UserLikeRequest()
        request.data = body
        return request
      }
      try TiebaHttpClient.checkReadBudget()
      TiebaLoadTrace.current?.mark("decode")
      let decoded = try await Task.detached(priority: .userInitiated) {
        let response = try Tieba_UserLike_UserLikeResponse(serializedBytes: data)
        try TiebaFeedDirectDecoder.assertSuccess(error: response.error, hasError: response.hasError)
        return TiebaFeedDirectDecoder.typedUserLikePage(response)
      }.value
      if decoded.requestUnix > 0 {
        advanceUserLikeUnix(Int(decoded.requestUnix), uid: uid)
      }
      return UserLikePage(items: decoded.items, pageTag: decoded.pageTag, hasMore: decoded.hasMore)
    }
  }

  // MARK: - 热榜

  static func hotThreadList(tabCode: String) async throws -> Hot {
    return try await TiebaHttpClient.withReadBudget(seconds: 35) {
      let uid = TiebaBackgroundSnapshot.shared.uid
      let data = try await TiebaForumAPI.protoPost(
        path: "/c/f/forum/hotThreadList",
        cmd: "309661",
        coalescingKey: "feed-hot|\(uid)|\(tabCode.utf8.count):\(tabCode)"
      ) { common in
        var body = Tieba_HotThreadList_HotThreadListRequestData()
        body.common = common
        body.tabID = "1"
        body.tabCode = tabCode
        var request = Tieba_HotThreadList_HotThreadListRequest()
        request.data = body
        return request
      }
      try TiebaHttpClient.checkReadBudget()
      TiebaLoadTrace.current?.mark("decode")
      return try await Task.detached(priority: .userInitiated) { () throws -> Hot in
        let response = try Tieba_HotThreadList_HotThreadListResponse(serializedBytes: data)
        try TiebaFeedDirectDecoder.assertSuccess(error: response.error, hasError: response.hasError)
        return TiebaFeedDirectDecoder.typedHotList(response)
      }.value
    }
  }

  // MARK: - 不感兴趣

  static func submitDislike(threadId: String, dislikeIds: String, forumId: String) async throws {
    let payload: [String: Any] = [
      "tid": threadId,
      "dislike_ids": dislikeIds,
      "fid": forumId,
      "click_time": Int(Date().timeIntervalSince1970 * 1000),
      "extra": "",
    ]
    guard let jsonData = try? JSONSerialization.data(withJSONObject: [payload]),
      let json = String(data: jsonData, encoding: .utf8)
    else { return }
    _ = try await TiebaSocialAPI.signedPost(
      path: "/c/c/excellent/submitDislike",
      fields: ["dislike": json, "dislike_from": "homepage"]
    )
  }

  // MARK: - 首屏 SWR 快照（写读同源）
  //
  // 旧键 @tiebalite:feed_snapshot_v1 由旧版本写入，旧代码删除后**只读不写**变成死缓存：
  // 冷启动会先闪一份几个月前的列表。现在写入侧接回来了（页面 page=1 成功后写），
  // 并且带时间戳——过期就不采用，宁可走骨架也不给用户看陈年内容。

  /// 快照可采用上限：24 小时。Explore 首屏逻辑是“先 publish 快照 + 立即网络
  /// reload”，所以 stale 只影响首帧、不会被当成最终数据；原先 30 分钟会让
  /// 冷启动更常见地闪骨架。
  private static let snapshotMaxAge: TimeInterval = 24 * 60 * 60
  /// 快照条数上限（沿用旧取值）：序列化体积 ~40KB，避免 KV 常驻膨胀。
  private static let snapshotMaxItems = 25

  private struct TypedSnapshot: Codable, Sendable {
    var layoutVersion: Int?
    let ts: Double
    let items: [TiebaTypedFeedItem]
  }

  private static func snapshotKey(segment: String, uid: String) -> String {
    "@tiebalite:feed_snapshot_v3_\(segment)_\(uid.isEmpty ? "anon" : uid)"
  }

  /// 读强类型 Codable 快照（按分段 + 账号）：零 JSONSerialization / 零 [String: Any]。
  static func cachedSnapshot(segment: String) -> [TiebaTypedFeedItem] {
    let key = snapshotKey(segment: segment, uid: TiebaBackgroundSnapshot.shared.uid)
    guard let raw = TiebaKvStore.shared.get(key: key),
      let data = raw.data(using: .utf8),
      let snapshot = try? JSONDecoder().decode(TypedSnapshot.self, from: data),
      snapshot.ts > 0
    else { return [] }
    // 下界防未来时间戳/时钟回拨：ts 晚于当前时间（负数 age）同样视为不可信。
    let age = TiebaMonotonicTime.now * 1000 - snapshot.ts
    guard age >= 0, age <= snapshotMaxAge * 1000 else { return [] }
    var items = snapshot.items.filter { !$0.id.isEmpty }
    // 旧快照曾用 300 补齐任一维度，也可能把吧名写进作者字段。
    if snapshot.layoutVersion != 1 {
      for i in items.indices {
        for j in items[i].mediaList.indices {
          items[i].mediaList[j].width = 0
          items[i].mediaList[j].height = 0
        }
        if items[i].forumIdentity {
          items[i].authorName = ""
          items[i].authorNameShow = ""
          items[i].authorPortrait = ""
        }
      }
    }
    return TiebaFeedFilter.visible(items, filterAds: TiebaPreferenceSnapshot.bool("filterAdThreads", default: true))
  }

  /// 写强类型 Codable 快照：切片、编码、首图预取与写盘全在后台 utility 队列完成（主线程 0ms）。
  static func saveSnapshot(_ items: [TiebaTypedFeedItem], segment: String) {
    guard !items.isEmpty else { return }
    let slice = Array(items.prefix(snapshotMaxItems))
    let nowMs = TiebaMonotonicTime.now * 1000
    let key = snapshotKey(segment: segment, uid: TiebaBackgroundSnapshot.shared.uid)
    let legacyKey = snapshotKey
    Task.detached(priority: .utility) {
      let snapshot = TypedSnapshot(layoutVersion: 1, ts: nowMs, items: slice)
      guard let data = try? JSONEncoder().encode(snapshot),
        let text = String(data: data, encoding: .utf8)
      else { return }
      try? TiebaKvStore.shared.set(key: key, value: text)
      try? TiebaKvStore.shared.remove(key: legacyKey)
      guard key == Self.snapshotKey(segment: segment, uid: TiebaBackgroundSnapshot.shared.uid),
        !TiebaPreferenceSnapshot.bool("hideMedia", default: false),
        TiebaPreferenceSnapshot.string("imageLoadType") != "all_no",
        TiebaPreferenceSnapshot.string("dataSaverMode") != "lite" else { return }
      let visible = TiebaFeedFilter.visible(slice, filterAds: TiebaPreferenceSnapshot.bool("filterAdThreads", default: true))
      let firstImageURLs = Self.firstImageURLs(in: visible, limit: 6)
      TiebaNuke.prefetchFirstImageData(urls: firstImageURLs)
    }
  }

  private static func firstImageURLs(in items: [TiebaTypedFeedItem], limit: Int) -> [URL] {
    var urls: [URL] = []
    for item in items.prefix(limit) {
      guard let first = item.mediaList.first else { continue }
      let raw = first.src.isEmpty ? first.smallSrc : first.src
      guard !raw.isEmpty, let url = TiebaRowDict.sanitizedURL(raw) else { continue }
      urls.append(url)
    }
    return urls
  }
}
