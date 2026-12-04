// 发现页数据访问：推荐（proto cmd=309264）/ 关注（309474）信息流、热榜（309661）、
// 不感兴趣上报，以及首页 SWR 快照（与 JS 共用的 KV 键，只读）。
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

  /// 推荐页容量（与 JS PERSONALIZED_PAGE_SIZE 同值：无 page 字段，翻页按条目数判）。
  static let personalizedPageSize = 11
  /// 旧 JS 写过的键：只用于写入时顺手清理。
  private static let snapshotKey = "@tiebalite:feed_snapshot_v1"

  /// 关注流增量时间戳（对齐 JS feed.ts 的模块级 lastSuccessRequestUnix）。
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
  // 旧键 @tiebalite:feed_snapshot_v1 是 JS 写的，JS 删除后**只读不写**变成死缓存：
  // 冷启动会先闪一份几个月前的列表。现在写入侧接回来了（页面 page=1 成功后写），
  // 并且带时间戳——过期就不采用，宁可走骨架也不给用户看陈年内容。

  /// 快照可采用上限：24 小时。Explore 首屏逻辑是“先 publish 快照 + 立即网络
  /// reload”，所以 stale 只影响首帧、不会被当成最终数据；原先 30 分钟会让
  /// 冷启动更常见地闪骨架。
  private static let snapshotMaxAge: TimeInterval = 24 * 60 * 60
  /// 快照条数上限（与旧 JS 一致）：序列化体积 ~40KB，避免 KV 常驻膨胀。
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

/// 信息流行字典：ThreadInfo 映射输出 + 行级偏好（键名与 TiebaRowMetrics 的解析键对应）。
enum TiebaFeedRowBuilder {
  struct Options {
    var hideMedia = false
    var showIpLocation = true
    var showBothUsername = false
    var fontScale = 1.0
    var timestampStyle = "relative"
    var closeMenuOptions: [String] = ["block", "copy-title"]
    var imageContextMenu = false
    /// Issue #5：多图走网格（设置 → 习惯设置 → 多图网格）。
    var imageGridLayout = false
    /// 卡片长按菜单（分享帖子/复制帖子内容/不感兴趣/屏蔽作者）开关。
    /// 缺省关：四个动作都由页面执行，只有接线了的页面才该打开（见 TiebaFeedRowModel）。
    var cardContextMenu = false

    /// 每次出现现读偏好：过渡期原生只读共享偏好，不做订阅（见 TiebaPreferenceSnapshot）。
    static func current() -> Options {
      Options(
        hideMedia: TiebaPreferenceSnapshot.bool("hideMedia", default: false),
        showIpLocation: TiebaPreferenceSnapshot.bool("showIpLocation", default: true),
        showBothUsername: TiebaPreferenceSnapshot.bool("showBothUsername", default: false),
        // 正文级字号（两级体系；旧 fontScale 键由 TiebaTypography 迁移）
        fontScale: TiebaTypography.snapshot().bodyScale,
        timestampStyle: TiebaPreferenceSnapshot.string("timestampStyle") ?? "relative"
      )
      .withImageGrid(TiebaPreferenceSnapshot.bool("imageGridLayout", default: false))
    }

    func withImageGrid(_ enabled: Bool) -> Options {
      var copy = self
      copy.imageGridLayout = enabled
      return copy
    }
  }

  static func make(thread: [String: Any], options: Options, expanded: Bool = false) -> [String: Any] {
    var row = thread
    // 吧名/吧头像回填（原 search.ts 的 forum_name ?? forumInfo.forum_name 与
    // feed.ts:97-118 backfillForumAvatars 的统一落点；服务端 forumInfo 恒空，
    // 缺名会让度量把整块吧徽章判为不渲染）。
    let forum = TiebaFeedRowFallback.resolve(thread)
    if !forum.name.isEmpty { row["forumName"] = forum.name }
    if !forum.avatar.isEmpty { row["forumAvatar"] = forum.avatar }
    row["kind"] = TiebaKindRowKind.feed.rawValue
    row["timeType"] = "create"
    row["expanded"] = expanded
    row["hideMedia"] = options.hideMedia
    row["showIpLocation"] = options.showIpLocation
    row["showBothUsername"] = options.showBothUsername
    row["fontScale"] = options.fontScale
    row["timestampStyle"] = options.timestampStyle
    row["closeMenuOptions"] = options.closeMenuOptions
    row["imageContextMenu"] = options.imageContextMenu
    row["imageGridLayout"] = options.imageGridLayout
    row["cardContextMenu"] = options.cardContextMenu
    row["showForumPill"] = true
    // 正文列与头像左对齐（issue #16 推广到所有帖子卡）：所有 thread 卡都从这里
    // 出字典（动态流/吧页/搜索/话题/个人页），页面无需各自标记；偏好
    // `cardContentFlush`（设置 → 内容）是总开关，关掉即回到旧版缩进排版。
    row["flushContent"] = true
    return row
  }
}


/// 通用行字典的主题色（行字典的 colors 子字典只认 hex/rgba 串；映射与吧务页同）。
@MainActor
enum TiebaRowTheme {
  static func colors() -> [String: String] {
    let palette = TiebaSimpleRowPalette.default
    let dark = TiebaChromeTheme.current.dark
    let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)

    func hex(_ color: UIColor) -> String {
      let resolved = color.resolvedColor(with: traits)
      var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
      resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
      if a >= 0.999 {
        return String(
          format: "#%02X%02X%02X",
          Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())
        )
      }
      return String(
        format: "rgba(%d,%d,%d,%.2f)",
        Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()), a
      )
    }

    let tint = TiebaChromeTheme.current.tint
    return [
      "primary": hex(tint),
      "primarySoft": hex(tint.withAlphaComponent(0.12)),
      "card": hex(palette.base.card),
      "groupFill": hex(palette.groupFill),
      "surfaceSecondary": hex(palette.surfaceSecondary),
      "textTertiary": hex(palette.base.textTertiary),
      "textDisabled": hex(palette.textDisabled),
      "divider": hex(palette.divider),
      "chevronColor": hex(palette.textDisabled),
      "borderColor": hex(palette.divider),
    ]
  }
}

/// 信息流过滤（对齐 JS FeedContent.visibleItems：广告/直播开关 + 屏蔽词/屏蔽用户）。
enum TiebaFeedFilter {
  static func visible(_ items: [[String: Any]], filterAds: Bool) -> [[String: Any]] {
    // 一页一次：屏蔽词在这里预编译（此前逐行逐词现编 NSRegularExpression，
    // O(行×词) 次编译；正则只编一次）。
    // [算法审查 40 §4.E] 判据收敛：本页原来自己实现了一份「白名单放行 / 黑名单屏蔽 + 屏蔽用户」，
    // 现在直接用 TiebaPostBlockFilter（帖子行测量那条最热路径的同一张表）—— 同一规则一份实现。
    let filter = TiebaPostBlockFilter.load()
    return items.filter { item in
      guard let thread = item["threadInfo"] as? [String: Any] else { return true }
      if filterAds, TiebaViewModelMapper.isAdThreadInfo(thread) { return false }
      // 无效推荐卡（issue #14）：原帖/被推荐回复已被删除时，服务端仍把卡片下发，
      // 点进去只有「帖子已被删除」。这类卡对用户是无内容可看的噪声，默认隐藏；
      // 想看到服务端原样下发的卡片可在设置里关掉（filterDeletedThreads）。
      if TiebaPreferenceSnapshot.bool("filterDeletedThreads", default: true) {
        let origin = thread["originThreadInfo"] as? [String: Any]
        if (thread["isDeleted"] as? Bool) == true || (origin?["isDeleted"] as? Bool) == true {
          return false
        }
      }
      // 「回复：…」类推荐卡（推荐流把某条回复单独推出来）：卡片标题由服务端
      // 前缀「回复：」，点进去常只剩「帖子已被删除」（回复/原帖已删，服务端不填
      // is_deleted，上面的标记过滤抓不到）。issue #14 用户要求能过滤掉，做成开关
      // `filterReplyFeedCards`（默认开；关掉即恢复显示）。
      if TiebaPreferenceSnapshot.bool("filterReplyFeedCards", default: true) {
        let title = thread["title"] as? String ?? ""
        if title.hasPrefix("回复：") || title.hasPrefix("回复:") { return false }
      }
      if !filter.isEmpty {
        let text = "\(thread["title"] as? String ?? "") \(thread["abstract"] as? String ?? "")"
        if filter.isContentBlocked(text) { return false }
      }
      if !filter.users.isEmpty {
        let name = thread["authorName"] as? String ?? ""
        if filter.isUserBlocked(uid: thread["authorId"] as? String ?? "", name: name) {
          return false
        }
      }
      return true
    }
  }
}

// MARK: - 上游列表直解（list feed / hot thread list）
//
// 旧链路（perf 审计「上游列表 6 段式解码」）：Wire → SwiftProtobuf → jsonUTF8Bytes()
// → JSONSerialization → TiebaProtoRegistry.normalize（递归加锁）→ TiebaViewModelMapper。
// 列表页只需要「行字典」这一个产物，上面每一层都在把已经强类型的数据反复装箱拆箱。
// 这里对三条列表路径（推荐 / 关注 / 热榜）直接读生成类型，并在 Task.detached 内完成
// 全部映射，主线程不再解码。
//
// 行字典字段与 TiebaViewModelMapper.mapProtoThread 逐字段对齐（见该函数旁注释）：
// 数字一律 NSNumber、布尔一律 Swift Bool、id 一律 String、媒体/引用列表一律
// [[String: Any]]；「键缺席 → 调用方默认值」的语义保持不变（空串/0 不会被写成 "0"）。
//
// 跨并发边界：[[String: Any]] 不是 Sendable，用创建后只读的 @unchecked Sendable
// 盒子搬运（与 TiebaForumFeedAPI.PageCacheBox 同法）。

private struct TiebaFeedItemsBox: @unchecked Sendable {
  let items: [[String: Any]]
}

private struct TiebaFeedUserLikeBox: @unchecked Sendable {
  let items: [[String: Any]]
  let pageTag: String
  let hasMore: Bool
  let requestUnix: NSNumber
}

private struct TiebaFeedHotBox: @unchecked Sendable {
  let topics: [TiebaFeedAPI.Hot.Topic]
  let tabs: [TiebaFeedAPI.Hot.Tab]
  let threads: [TiebaFeedAPI.Hot.Thread]
  let hasMoreTopics: Bool
}

private enum TiebaFeedDirectDecoder {

  // MARK: 响应错误（对齐 TiebaViewModelMapper.assertProtoSuccess 的 proto error 段）

  static func assertSuccess(error: Tieba_Error, hasError: Bool) throws {
    guard hasError, error.errorCode != 0 else { return }
    let message = error.errorMsg.isEmpty
      ? "API error: \(error.errorCode)"
      : error.errorMsg
    throw TiebaViewModelError(code: Double(error.errorCode), message: message)
  }

  // MARK: 推荐（PersonalizedResponseData.threadList → feedThreadList 的 FeedItem[]）

  static func feedItems(_ response: Tieba_PersonalizedResponse) -> [[String: Any]] {
    guard response.hasData else { return [] }
    return response.data.threadList.map { thread in
      ["type": "thread", "threadInfo": threadRow(thread)] as [String: Any]
    }
  }

  // MARK: 关注（UserLikeResponseData → {items,pageTag,hasMore,requestUnix}）

  static func userLikePage(_ response: Tieba_UserLike_UserLikeResponse) -> TiebaFeedUserLikeBox {
    guard response.hasData else {
      return TiebaFeedUserLikeBox(
        items: [],
        pageTag: "",
        hasMore: false,
        requestUnix: NSNumber(value: 0)
      )
    }
    let data = response.data
    var items: [[String: Any]] = []
    for container in data.threadInfo {
      // mapUserLikeData：threadList 优先；容器本身没有 id/title（ConcernData 只有
      // postData/recommendUserList），缺 threadList 的分支在旧 mapper 里必然被
      // 「tid 与 title 双空」跳过 —— 这里同判，不产出空卡。
      guard container.hasThreadList else { continue }
      let thread = container.threadList
      guard thread.id != 0 || thread.threadID != 0 || !thread.title.isEmpty else { continue }
      // author 覆盖对齐 coalesce(tr.author, cd.author)：ConcernData 无 author 字段，
      // 取到的就是 thread 自带的 author，因此行字典无需二次覆盖。
      let row = threadRow(thread)
      let type = (row["isVideo"] as? Bool) == true ? "video_thread" : "thread"
      items.append(["type": type, "threadInfo": row])
    }
    return TiebaFeedUserLikeBox(
      items: items,
      pageTag: data.pageTag,
      hasMore: data.hasMore_p == 1,
      requestUnix: NSNumber(value: Double(data.requestUnix))
    )
  }

  // MARK: 热榜（HotThreadListResponseData → 话题 / 分类 tab / 帖子）

  static func hotList(_ response: Tieba_HotThreadList_HotThreadListResponse) -> TiebaFeedHotBox {
    guard response.hasData else {
      return TiebaFeedHotBox(topics: [], tabs: [], threads: [], hasMoreTopics: false)
    }
    let root = response.data

    var topics: [TiebaFeedAPI.Hot.Topic] = []
    for item in root.topicList {
      // 旧链路：topicId 缺省（0）时 String 得 ""，再被 !id.isEmpty 过滤 —— 同判。
      guard item.topicID != 0, !item.topicName.isEmpty else { continue }
      topics.append(TiebaFeedAPI.Hot.Topic(id: String(item.topicID), name: item.topicName))
    }

    var tabs: [TiebaFeedAPI.Hot.Tab] = []
    for item in root.hotThreadTabInfo {
      guard !item.tabCode.isEmpty, !item.tabName.isEmpty else { continue }
      tabs.append(TiebaFeedAPI.Hot.Tab(code: item.tabCode, name: item.tabName))
    }

    var threads: [TiebaFeedAPI.Hot.Thread] = []
    for item in root.threadInfo {
      var row = threadRow(item)
      guard !row.isEmpty else { continue }
      // 吧名/吧头像兜底（同 TiebaFeedRowBuilder.make：热榜行同样缺 avatar）。
      let forum = TiebaFeedRowFallback.resolve(row)
      if !forum.name.isEmpty { row["forumName"] = forum.name }
      if !forum.avatar.isEmpty { row["forumAvatar"] = forum.avatar }
      var thread = TiebaFeedAPI.Hot.Thread(row: row)
      thread.hotNum = Double(item.hotNum)
      thread.agreeNum = zanValue(item)
      threads.append(thread)
    }
    // 话题只展示前 8 个（与旧页 slice(0, 8) 同）。
    return TiebaFeedHotBox(
      topics: topics,
      tabs: tabs,
      threads: threads,
      hasMoreTopics: topics.count > 8
    )
  }

  // MARK: - ThreadInfo → 行字典（逐字段对齐 mapProtoThread）

  static func threadRow(_ thread: Tieba_ThreadInfo) -> [String: Any] {
    var out: [String: Any] = [:]
    let hasAuthor = thread.hasAuthor
    let author = thread.author
    out["id"] = thread.id != 0 ? String(thread.id) : idString(thread.threadID)
    out["isAd"] = thread.hasAlaInfo
    // 不能拿 id 兜 threadId（推荐里的回复卡 id 是回复 pid，见 mapper 注释）。
    out["threadId"] = idString(thread.threadID)
    out["firstPostId"] = idString(thread.firstPostID)
    out["postId"] = idString(thread.postID)
    out["isDeleted"] = thread.isDeleted != 0
    out["title"] = thread.title
    out["forumId"] = forumId(thread)
    out["forumName"] = forumName(thread)
    out["forumAvatar"] = thread.hasForumInfo ? thread.forumInfo.avatar : ""
    out["authorId"] = thread.authorID != 0
      ? String(thread.authorID)
      : (hasAuthor ? idString(author.id) : "")
    out["authorName"] = hasAuthor ? author.name : ""
    out["authorNameShow"] = hasAuthor ? (author.nameShow.isEmpty ? author.name : author.nameShow) : ""
    out["authorPortrait"] = hasAuthor ? author.portrait : ""
    out["authorLevelId"] = NSNumber(value: Double(hasAuthor ? author.levelID : 0))
    // ThreadInfo 无 ipLocation 字段，旧 mapper 的顶层兜底恒空，唯一来源是 author.ip。
    out["authorIP"] = hasAuthor ? author.ip : ""
    out["replyNum"] = NSNumber(value: Double(thread.replyNum))
    out["viewNum"] = NSNumber(value: Double(thread.viewNum))
    out["lastTime"] = NSNumber(value: lastTimeMillis(thread))
    out["createTime"] = NSNumber(value: TiebaViewModelMapper.toMillis(Double(thread.createTime)))
    out["isTop"] = thread.isTop == 1
    out["isGood"] = thread.isGood == 1
    // 旧 mapper 还看 mediaList 里 type == "video"；生成类型的 Media.type 是数字图片
    // 类型、无 vsrc 字段，mapMediaList 对同一份 JSON 也判不出视频 —— 视频只由
    // videoInfo 消息表达，两边等价。
    out["isVideo"] = thread.hasVideoInfo
    out["mediaList"] = mediaRows(thread.media)
    out["abstract"] = thread.abstract.map(\.text).joined()
    out["zanNum"] = NSNumber(value: zanValue(thread))
    out["shareNum"] = NSNumber(value: Double(thread.shareNum))
    out["hasAgree"] = thread.hasAgree && thread.agree.hasAgree_p == 1
    out["isShareThread"] = thread.isShareThread == 1
    if thread.hasOriginThreadInfo {
      out["originThreadInfo"] = originRow(thread.originThreadInfo)
    }
    return out
  }

  /// 旧 mapper 的原帖引用卡字典：content 空时退化成 ""（coalesce(..., "") 的字面语义），
  /// 非空时原样透传 PbContent 数组（数字 type 与旧 JSON 中转一致，不改写类型）。
  private static func originRow(_ origin: Tieba_OriginThreadInfo) -> [String: Any] {
    var row: [String: Any] = [:]
    row["title"] = origin.title
    if origin.content.isEmpty {
      row["content"] = ""
    } else {
      row["content"] = origin.content.map(contentRow)
    }
    row["forumName"] = origin.fname
    row["threadId"] = origin.tid
    row["isDeleted"] = origin.isDeleted != 0
    row["media"] = mediaRows(origin.media)
    return row
  }

  private static func contentRow(_ segment: Tieba_PbContent) -> [String: Any] {
    var row: [String: Any] = [:]
    // 旧链路是 proto JSON 原样透传：默认值字段缺键。保持同一形状（缺键=默认）。
    if segment.type != 0 { row["type"] = NSNumber(value: segment.type) }
    if !segment.text.isEmpty { row["text"] = segment.text }
    if !segment.c.isEmpty { row["c"] = segment.c }
    return row
  }

  // MARK: - 媒体（mapMediaList 的 proto 字段子集）

  static func mediaRows(_ medias: [Tieba_Media]) -> [[String: Any]] {
    var rows: [[String: Any]] = []
    for media in medias {
      // src 的 coalesce 顺序：bigPic → srcPic → originPic（proto 无 bigSrc/src 字段）。
      let src = httpsURL(firstNonEmpty(media.bigPic, media.srcPic, media.originPic))
      guard !src.isEmpty else { continue }
      var row: [String: Any] = [:]
      row["type"] = "image"
      row["src"] = src
      let originSrc = httpsURL(firstNonEmpty(media.originPic, media.bigPic))
      if !originSrc.isEmpty { row["originSrc"] = originSrc }
      if !media.srcPic.isEmpty, media.srcPic != media.bigPic {
        let small = httpsURL(media.srcPic)
        if !small.isEmpty { row["smallSrc"] = small }
      }
      // mapMediaList：0/NaN → 300（占位宽高，避免布局按 0 塌陷）。
      row["width"] = NSNumber(value: media.width == 0 ? 300 : Double(media.width))
      row["height"] = NSNumber(value: media.height == 0 ? 300 : Double(media.height))
      row["isLongPic"] = media.isLongPic == 1
      row["showOriginalBtn"] = media.showOriginalBtn == 1
      rows.append(row)
    }
    return rows
  }

  // MARK: - 字段小工具

  /// Int64 id → 字符串；0 视为缺省（旧 JSON 缺键 → coalesce 退到下一源/"")。
  private static func idString(_ value: Int64) -> String {
    value == 0 ? "" : String(value)
  }

  private static func forumId(_ thread: Tieba_ThreadInfo) -> String {
    if thread.forumID != 0 { return String(thread.forumID) }
    if thread.hasForumInfo, thread.forumInfo.id != 0 { return String(thread.forumInfo.id) }
    return ""
  }

  private static func forumName(_ thread: Tieba_ThreadInfo) -> String {
    if !thread.forumName.isEmpty { return thread.forumName }
    if thread.hasForumInfo, !thread.forumInfo.name.isEmpty { return thread.forumInfo.name }
    return ""
  }

  /// lastTimeInt 秒/毫秒混用：非 0 优先，否则回退 lastTime 字符串（与旧 mapper 同）。
  private static func lastTimeMillis(_ thread: Tieba_ThreadInfo) -> Double {
    if thread.lastTimeInt != 0 {
      return TiebaViewModelMapper.toMillis(Double(thread.lastTimeInt))
    }
    return TiebaViewModelMapper.toMillis(Double(thread.lastTime) ?? 0)
  }

  /// zanNum/热榜 agreeNum 共同口径：agreeNum 优先，缺省回退 agree.agreeNum。
  private static func zanValue(_ thread: Tieba_ThreadInfo) -> Double {
    if thread.agreeNum != 0 { return Double(thread.agreeNum) }
    if thread.hasAgree { return Double(thread.agree.agreeNum) }
    return 0
  }

  private static func firstNonEmpty(_ values: String...) -> String {
    for value in values where !value.isEmpty { return value }
    return ""
  }

  private static func httpsURL(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    return TiebaViewModelMapper.toHttpsImgUrl(trimmed)
  }
}
