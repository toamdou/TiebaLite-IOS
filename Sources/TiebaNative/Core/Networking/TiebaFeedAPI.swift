// 发现页数据访问：推荐（proto cmd=309264）/ 关注（309474）信息流、热榜（309661）、
// 不感兴趣上报，以及首页 SWR 快照（沿用同一份 KV 键）。
// 行字典一律经 TiebaViewModelMapper（与帖子页/话题页同一份信息流映射）。
import Foundation
import SwiftProtobuf
import UIKit

enum TiebaFeedAPI {
  /// 单条 ThreadInfo → 行字典（供吧页通用 tab 等外部复用；实现在文件尾部解码器里）。
  static func threadRow(_ thread: Tieba_ThreadInfo) -> [String: Any] {
    TiebaFeedDirectDecoder.threadRow(thread)
  }

  struct FeedPage {
    var items: [[String: Any]] = []
    var hasMore = false
  }

  struct UserLikePage {
    var items: [[String: Any]] = []
    var pageTag = ""
    var hasMore = false
  }

  struct Hot {
    struct Topic {
      var id = ""
      var name = ""
    }

    struct Tab {
      var code = ""
      var name = ""
    }

    struct Thread {
      var row: [String: Any] = [:]
      var hotNum = 0.0
      var agreeNum = 0.0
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
  }

  private static let userLikeCursor = TiebaMutex(UserLikeCursor())

  private static let cursorDayFormatter: DateFormatter = TiebaDateFormats.fixed("yyyy-MM-dd", timeZone: TimeZone(identifier: "Asia/Shanghai") ?? .current)

  private static func cursorDay() -> String { cursorDayFormatter.string(from: Date()) }

  /// 当前应当使用的游标：跨天 → 0（重新拉，不走增量）。
  private static func currentUserLikeUnix() -> Int {
    let today = cursorDay()
    return userLikeCursor.withLock { cursor in
      guard cursor.day == today else {
        cursor.unix = 0
        cursor.day = today
        return 0
      }
      return cursor.unix
    }
  }

  /// 成功响应带回的服务端游标：只前进不后退（并发/乱序响应下单调，语义仍是
  /// "记住最近一次成功请求的 requestUnix"），并刷新按天作用域的日期。
  private static func advanceUserLikeUnix(_ next: Int) {
    let today = cursorDay()
    userLikeCursor.withLock { cursor in
      if next > cursor.unix { cursor.unix = next }
      cursor.day = today
    }
  }

  // MARK: - 推荐 / 关注

  static func personalized(loadType: Int, page: Int) async throws -> FeedPage {
    let data = try await TiebaForumAPI.protoPost(path: "/c/f/excellent/personalized", cmd: "309264") { common in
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
    // 上游列表直解：整条「wire → 生成类型 → 行字典」链路在后台线程完成，
    // 不再经过 jsonUTF8Bytes / JSONSerialization / TiebaProtoRegistry 归一化的中转。
    let box = try await Task.detached(priority: .userInitiated) { () throws -> TiebaFeedItemsBox in
      let response = try Tieba_PersonalizedResponse(serializedBytes: data)
      try TiebaFeedDirectDecoder.assertSuccess(error: response.error, hasError: response.hasError)
      return TiebaFeedItemsBox(items: TiebaFeedDirectDecoder.feedItems(response))
    }.value
    return FeedPage(items: box.items, hasMore: box.items.count >= personalizedPageSize)
  }

  static func userLike(pageTag: String, loadType: Int) async throws -> UserLikePage {
    let unix = currentUserLikeUnix()
    let data = try await TiebaForumAPI.protoPost(path: "/c/f/concern/userlike", cmd: "309474") { common in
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
    let box = try await Task.detached(priority: .userInitiated) { () throws -> TiebaFeedUserLikeBox in
      let response = try Tieba_UserLike_UserLikeResponse(serializedBytes: data)
      try TiebaFeedDirectDecoder.assertSuccess(error: response.error, hasError: response.hasError)
      return TiebaFeedDirectDecoder.userLikePage(response)
    }.value
    if box.requestUnix.doubleValue > 0 {
      advanceUserLikeUnix(Int(box.requestUnix.doubleValue))
    }
    return UserLikePage(items: box.items, pageTag: box.pageTag, hasMore: box.hasMore)
  }

  // MARK: - 热榜

  static func hotThreadList(tabCode: String) async throws -> Hot {
    let data = try await TiebaForumAPI.protoPost(path: "/c/f/forum/hotThreadList", cmd: "309661") { common in
      var body = Tieba_HotThreadList_HotThreadListRequestData()
      body.common = common
      body.tabID = "1"
      body.tabCode = tabCode
      var request = Tieba_HotThreadList_HotThreadListRequest()
      request.data = body
      return request
    }
    let box = try await Task.detached(priority: .userInitiated) { () throws -> TiebaFeedHotBox in
      let response = try Tieba_HotThreadList_HotThreadListResponse(serializedBytes: data)
      try TiebaFeedDirectDecoder.assertSuccess(error: response.error, hasError: response.hasError)
      return TiebaFeedDirectDecoder.hotList(response)
    }.value
    return Hot(
      topics: box.topics,
      tabs: box.tabs,
      threads: box.threads,
      hasMoreTopics: box.hasMoreTopics
    )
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

  private static func snapshotKey(segment: String, uid: String) -> String {
    "@tiebalite:feed_snapshot_v2_\(segment)_\(uid.isEmpty ? "anon" : uid)"
  }

  /// 读快照（按分段 + 账号）：过期 / 跨天 / 脏行一律丢弃。
  static func cachedSnapshot(segment: String) -> [[String: Any]] {
    let key = snapshotKey(segment: segment, uid: TiebaBackgroundSnapshot.shared.uid)
    guard let raw = TiebaKvStore.shared.get(key: key),
      let data = raw.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let list = object["items"] as? [[String: Any]]
    else { return [] }
    let ts = TiebaJSON.doubleValue(object["ts"]) ?? 0
    // 快照存活时长改用单调时钟：这个 ts 会跨进程/跨重启存进 KV，而墙上时钟会被
    // 对时或手动改时间拨动——往回拨一次，过期快照就能"续命"很久；往回拨之后写的
    // 新快照又会被判成过期。TiebaMonotonicTime 以本次开机时刻为锚，重启后仍连续，
    // 正是给这种"持久化下来的间隔"用的（同机同钟，历史值由 Date 写成也照常可比）。
    guard ts > 0, TiebaMonotonicTime.now * 1000 - ts <= snapshotMaxAge * 1000 else { return [] }
    let visible = list.filter { ($0["threadInfo"] as? [String: Any])?["id"] is String }
    // seed 行马上会被 ListKit publish；先异步发起首图 raw-data 预取。Nuke 会先查
    // DataCache 并与展示请求的无处理器依赖合并，已有数据不会重复下载。
    let imageURLs = firstImageURLs(in: visible, limit: 6)
    if imageURLs.isEmpty == false {
      Task.detached(priority: .utility) {
        TiebaNuke.prefetchFirstImageData(urls: imageURLs)
      }
    }
    return visible
  }

  /// 写快照（页面 page=1 成功后调用；失败静默——快照是加速手段，不影响主流程）。
  /// 序列化（~1ms 级）留在调用线程，KV 写事务（含 fsync）挪后台：首屏成功路径
  /// 不被一条写事务拖住。旧死键的清理 DELETE 随写同批进后台（此后每次都命中
  /// 0 行，只花后台线程）。
  static func saveSnapshot(_ items: [[String: Any]], segment: String) {
    guard !items.isEmpty else { return }
    let payload: [String: Any] = [
      // 与 cachedSnapshot 的读数同源（TiebaMonotonicTime），见那里的注释。
      "ts": Int(TiebaMonotonicTime.now * 1000),
      "items": Array(items.prefix(snapshotMaxItems)),
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: payload),
      let text = String(data: data, encoding: .utf8)
    else { return }
    let key = snapshotKey(segment: segment, uid: TiebaBackgroundSnapshot.shared.uid)
    let legacyKey = snapshotKey
    let cacheScope = TiebaPageCache.scope(kind: .feed, pageKey: segment)
    // 只抽 URL（Sendable），真正的 Nuke 磁盘预取在 worker 上发起；首图是否已在
    // Nuke DataCache 由 Nuke 自己判断，URL/处理器参数不改写，不会绕开展示键。
    let firstImageURLs = firstImageURLs(in: items, limit: 6)
    Task.detached(priority: .utility) {
      try? TiebaKvStore.shared.set(key: key, value: text)
      try? TiebaKvStore.shared.remove(key: legacyKey)
      // 新表同步落一份 account-scoped 原始 JSON：冷启动 KV 同步 seed 保持兼容，
      // 新调用方可用 TiebaPageCache 的异步读/LRU 预算路径。
      TiebaPageCache.shared.store(
        scope: cacheScope,
        payload: data,
        ttl: TiebaPageCacheKind.feed.freshTTL
      )
      TiebaNuke.prefetchFirstImageData(urls: firstImageURLs)
    }
  }

  /// 快照行=feedThreadList 容器（threadInfo.mediaList），按帖子取第一张图片的
  /// 展示档 src（取不到退 smallSrc），转 secureURL 后交给 Nuke raw-data 预取。
  private static func firstImageURLs(in items: [[String: Any]], limit: Int) -> [URL] {
    var urls: [URL] = []
    for item in items.prefix(limit) {
      guard let thread = item["threadInfo"] as? [String: Any],
            let mediaList = thread["mediaList"] as? [[String: Any]],
            let media = mediaList.first(where: { ($0["type"] as? String) == "image" })
      else { continue }
      let raw = (media["src"] as? String) ?? (media["smallSrc"] as? String) ?? ""
      guard raw.isEmpty == false, let url = TiebaRowDict.sanitizedURL(raw) else { continue }
      urls.append(url)
    }
    return urls
  }
}

