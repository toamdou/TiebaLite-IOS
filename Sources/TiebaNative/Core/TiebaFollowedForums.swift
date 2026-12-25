// 已关注吧列表（旧实现同名模块）：forumGuide web 表单分页
// （有界并发 4）、内存 5min / 磁盘 24h 双层缓存、关注/取关后失效。原生页与
// 后台快照共用同一份列表；缓存按登录 uid 隔离（内存/磁盘/in-flight/签到合并）。
import Foundation
import os

struct TiebaForumInfo: Sendable {
  var forumId = ""
  var forumName = ""
  var avatar = ""
  var memberCount = 0
  var levelId = 0
  var levelName = ""
  var isSign = false

  var displayName: String { forumName.isEmpty ? forumId : forumName }
}

enum TiebaFollowedForums {
  private static let pageSize = 50
  private static let maxPages = 20
  private static let maxTotal = 1000
  private static let concurrency = 4
  private static let pageTimeout: Double = 10
  private static let memoryTTL: TimeInterval = 300
  private static let diskTTL: TimeInterval = 24 * 60 * 60
  /// 旧版不分账号的磁盘缓存键：只用于失效清理，读取不再采用（缺少 uid 无法验证归属）。
  private static let legacyDiskKey = "followed_forums_cache_v1"
  private static let diskKeyPrefix = "followed_forums_cache_v2_"
  private static let logger = Logger(subsystem: "com.tiebalite.app", category: "followed-forums")

  private static func log(_ message: String) {
    logger.error("\(message, privacy: .public)")
  }

  private static func diskKey(for uid: String) -> String {
    diskKeyPrefix + (uid.isEmpty ? "anon" : uid)
  }

  private static func currentUid() -> String {
    TiebaBackgroundSnapshot.shared.uid
  }

  private struct CacheEntry {
    var expiresAt: Date
    var forums: [TiebaForumInfo]
    /// 这份数据属于哪个"签到自然日"（见 dayKey）：跨天只作废 isSign 这一位。
    var day: String
    /// 数据归属账号：切号后旧账号结果不会被当成新账号缓存命中。
    var uid: String
  }

  private struct InflightFetch {
    let id: UUID
    let uid: String
    let task: Task<[TiebaForumInfo], Error>
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var memory: CacheEntry? {
    didSet { rebuildAvatarIndexLocked() }
  }
  /// forumName → avatar 索引（随 memory 写入在同锁内重建，resolvedForumAvatar 查询 O(1)）。
  nonisolated(unsafe) private static var avatarByName: [String: String] = [:]
  private static func rebuildAvatarIndexLocked() {
    guard let memory else {
      avatarByName = [:]
      return
    }
    var map: [String: String] = [:]
    map.reserveCapacity(memory.forums.count)
    for forum in memory.forums where !forum.forumName.isEmpty && !forum.avatar.isEmpty {
      if map[forum.forumName] == nil { map[forum.forumName] = forum.avatar }
    }
    avatarByName = map
  }
  nonisolated(unsafe) private static var inflight: InflightFetch?
  /// 本会话内已签到的吧：服务端列表 is_sign 滞后时不让勾号回退（旧实现同款合并）。
  /// **按天 + 按账号作用域**：进程跨天活着（后台挂一夜）时，昨天的集合会让今天的
  /// 服务端列表全被标成已签到；切号后旧账号签到集合也不能污染新账号。
  nonisolated(unsafe) private static var sessionSigned: Set<String> = []
  nonisolated(unsafe) private static var sessionSignedDay = ""
  nonisolated(unsafe) private static var sessionSignedUid = ""
  /// 失效世代：异步磁盘写排队后若发生过 invalidate（切号/登出/手动失效），旧写入跳过。
  nonisolated(unsafe) private static var cacheGeneration: UInt64 = 0

  /// 磁盘写入串行队列：订阅/签到完成路径在主线程，KV 写与 JSON 编码都挪到这里，
  /// 同时保证 fetchAll → markSigned 的写入顺序。
  private static let diskQueue = DispatchQueue(
    label: "com.tiebalite.followed-forums.disk",
    qos: .utility
  )

  /// 签到状态的自然日（北京时间：服务端按它换日）。列表可以缓存 24h，但**勾号不能
  /// 跨天**——跨天读取时把 isSign 全部清零，靠服务端/重新签到再亮起来。
  static func today() -> String { dayKey() }

  private static let dayFormatter: DateFormatter = TiebaDateFormats.fixed(
    "yyyy-MM-dd",
    timeZone: TimeZone(identifier: "Asia/Shanghai") ?? .current
  )

  private static func dayKey(_ date: Date = Date()) -> String {
    dayFormatter.string(from: date)
  }

  /// 跨天读缓存：列表照用，签到位清零。
  private static func withoutSigns(_ forums: [TiebaForumInfo]) -> [TiebaForumInfo] {
    forums.map { forum in
      guard forum.isSign else { return forum }
      var item = forum
      item.isSign = false
      return item
    }
  }

  /// 调用方须已持 lock。
  private static func normalizeSignedLocked(uid: String, today: String) {
    if sessionSignedDay != today || sessionSignedUid != uid {
      sessionSigned.removeAll()
      sessionSignedDay = today
      sessionSignedUid = uid
    }
  }

  /// 有界并发拉全量（同一时间只有一个在途请求）；失败向上抛给页面重试入口。
  /// force = 用户主动刷新/签到后：跳过两层缓存直连服务端。
  static func fetchAll(force: Bool = false) async throws -> [TiebaForumInfo] {
    let uid = currentUid()
    let today = dayKey()
    if !force, let entry = lock.withLock({ memory }), entry.uid == uid, entry.expiresAt > Date() {
      guard entry.day == today else {
        // 跨天：列表还能用，签到位作废（并就地修正缓存，别每次读都重算）。
        let cleared = withoutSigns(entry.forums)
        lock.withLock {
          if memory?.uid == uid {
            memory = CacheEntry(expiresAt: entry.expiresAt, forums: cleared, day: today, uid: uid)
          }
        }
        return cleared
      }
      return entry.forums
    }
    // 冷启动秒显：内存 miss 时用 24h 磁盘缓存先出列表（内存 TTL 仍是 5min，
    // 过期后下一次聚焦自然走网络）。
    if !force, let disk = readDiskCache(uid: uid), disk.expiresAt > Date(), !disk.forums.isEmpty {
      if currentUid() == uid {
        let crossedDay = disk.day != today
        let forums = crossedDay ? withoutSigns(disk.forums) : disk.forums
        lock.withLock {
          if currentUid() == uid {
            memory = CacheEntry(
              expiresAt: Date().addingTimeInterval(memoryTTL),
              forums: forums,
              day: today,
              uid: uid
            )
          }
        }
        if crossedDay { writeDiskCache(forums, expiresAt: disk.expiresAt, uid: uid) }
        return forums
      }
    }

    // 单飞：检查和安装 in-flight 必须在同一把锁内完成。检查与安装分开时，后来的
    // 调用者会白起一个 Task 又在锁内被丢弃（原实现会多打一轮 forumGuide，且丢弃的
    // Task 未取消）。不同 uid 的旧在途请求直接取消并替换。
    let launch: (fetch: InflightFetch, isOwner: Bool) = lock.withLock {
      if let existing = inflight, existing.uid == uid {
        return (existing, false)
      }
      if let existing = inflight {
        existing.task.cancel()
        inflight = nil
      }
      let record = InflightFetch(
        id: UUID(),
        uid: uid,
        task: Task { try await fetchAllPages(uid: uid) }
      )
      inflight = record
      return (record, true)
    }
    if !launch.isOwner {
      return try await launch.fetch.task.value
    }
    defer {
      lock.withLock {
        if inflight?.id == launch.fetch.id { inflight = nil }
      }
    }
    let forums = try await launch.fetch.task.value
    // 账号在请求途中切走：结果不写内存/磁盘/后台快照，避免旧账号污染新账号。
    guard currentUid() == uid else { return forums }
    let merged = mergeSigned(forums, uid: uid)
    let generation = lock.withLock { cacheGeneration }
    let dayAfter = dayKey()
    lock.withLock {
      guard currentUid() == uid, cacheGeneration == generation else { return }
      memory = CacheEntry(
        expiresAt: Date().addingTimeInterval(memoryTTL),
        forums: merged,
        day: dayAfter,
        uid: uid
      )
    }
    guard currentUid() == uid, lock.withLock({ cacheGeneration == generation }) else {
      return merged
    }
    writeDiskCache(merged, uid: uid, generation: generation)
    // 后台自动签到按 uid 的 forumIds 工作，列表刷新即同步；只有列表实际变化时
    // 才写 Keychain（updateFollowedForums 在 persistLock 内原子核对 uid）。
    TiebaBackgroundSnapshot.shared.updateFollowedForums(
      forumIds: merged.map(\.forumId),
      forumNames: merged.map(\.forumName),
      expectedUid: uid
    )
    return merged
  }

  static func invalidate() {
    lock.withLock {
      memory = nil
      if let existing = inflight {
        existing.task.cancel()
        inflight = nil
      }
      sessionSigned.removeAll()
      sessionSignedDay = ""
      sessionSignedUid = ""
      cacheGeneration &+= 1
    }
    diskQueue.async {
      let store = TiebaKvStore.shared
      do {
        var keys = store.keys(prefix: diskKeyPrefix)
        keys.append(legacyDiskKey)
        let writes: [(key: String, value: String?)] = keys.map { (key: $0, value: nil) }
        try store.batchWrite(writes)
      } catch {
        log("followed forums cache invalidate failed: \(error.localizedDescription)")
      }
    }
  }

  /// L1 内存勾号同步更新；磁盘缓存写排到后台串行队列（调用点通常是主线程）。
  /// 只改签到位，不动 BackgroundSnapshot（forumIds/Names 未变，无需 Keychain 写）。
  static func markSigned(_ forumIds: [String], uid explicitUid: String? = nil) {
    let today = dayKey()
    let uid = explicitUid ?? currentUid()
    var diskUpdate: (forums: [TiebaForumInfo], expiresAt: Date)?
    var generation: UInt64 = 0
    lock.withLock {
      normalizeSignedLocked(uid: uid, today: today)
      for id in forumIds where !id.isEmpty { sessionSigned.insert(id) }
      guard var entry = memory, entry.uid == uid else { return }
      // 内存里可能是昨天的列表：先把旧勾号清掉再打今天这批。
      if entry.day != today {
        entry.forums = withoutSigns(entry.forums)
        entry.day = today
      }
      let signed = sessionSigned
      entry.forums = entry.forums.map {
        guard signed.contains($0.forumId) else { return $0 }
        var item = $0
        item.isSign = true
        return item
      }
      entry.expiresAt = Date().addingTimeInterval(memoryTTL)
      memory = entry
      diskUpdate = (entry.forums, entry.expiresAt)
      generation = cacheGeneration
    }
    if let diskUpdate {
      writeDiskCache(
        diskUpdate.forums,
        expiresAt: diskUpdate.expiresAt,
        uid: uid,
        generation: generation
      )
    }
  }

  /// O(1) 查关注吧头像（resolvedForumAvatar 的行热路径入口，不再逐行锁内线性扫数组）。
  static func avatar(forForumName name: String) -> String? {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    return lock.withLock { avatarByName[trimmed] ?? avatarByName[name] }
  }

  /// 当前内存列表（签到完成后就地刷新用）：没有内存条目 → nil（调用方回落到重拉）。
  /// 存在的意义是**别为了几个勾号把整份列表重拉一遍**（原来 onFinished 会
  /// invalidate + force，一次签到最多打出 20 个 forumGuide 请求）。
  static func currentSnapshot() -> [TiebaForumInfo]? {
    let uid = currentUid()
    return lock.withLock {
      guard let entry = memory, entry.uid == uid else { return nil }
      return entry.forums
    }
  }

  /// 仍在新窗口内的内存快照（签到入口用：避免每次一键签到都强制全量重拉）。
  static func freshSnapshot() -> [TiebaForumInfo]? {
    let uid = currentUid()
    let today = dayKey()
    let now = Date()
    return lock.withLock {
      guard let entry = memory, entry.uid == uid, entry.expiresAt > now else { return nil }
      if entry.day == today { return entry.forums }
      // 跨天：列表可用，签到位清零并就地修正缓存。
      let cleared = withoutSigns(entry.forums)
      memory = CacheEntry(expiresAt: entry.expiresAt, forums: cleared, day: today, uid: uid)
      return cleared
    }
  }

  /// 取关（旧实现的取关入口）：写接口，需 tbs。
  static func unfollow(forumId: String, forumName: String) async throws {
    // 缺失会向 /c/s/login 续期（对齐旧的 tbs 校验；原实现只抛错 ⇒ 冷启动后取关必失败）
    let tbs = try await TiebaSession.requireTbs()
    let uid = currentUid()
    let response = try await TiebaNativeClient.shared.postForm(
      urlString: "https://c.tieba.baidu.com/c/c/forum/unfavolike",
      fields: ["fid": forumId, "kw": forumName, "tbs": tbs],
      includeCommon: true,
      includeSign: true,
      requestId: "native-unfavolike-\(UUID().uuidString)",
      timeout: 15
    )
    if let code = TiebaJSON.int(response, "error_code", "errno"), code != 0 {
      throw TiebaForumAPIError.api(
        code: Int32(clamping: code),
        message: (response["error_msg"] as? String) ?? "取消关注失败"
      )
    }
    guard currentUid() == uid else { return }
    let remaining = lock.withLock { () -> [TiebaForumInfo]? in
      guard let current = memory, current.uid == uid else { return nil }
      let filtered = current.forums.filter { $0.forumId != forumId }
      memory = CacheEntry(
        expiresAt: current.expiresAt,
        forums: filtered,
        day: current.day,
        uid: uid
      )
      return filtered
    }
    if let remaining {
      let generation = lock.withLock { cacheGeneration }
      writeDiskCache(remaining, uid: uid, generation: generation)
      TiebaBackgroundSnapshot.shared.updateFollowedForums(
        forumIds: remaining.map(\.forumId),
        forumNames: remaining.map(\.forumName),
        expectedUid: uid
      )
    }
  }

  // MARK: - 网络

  private static func fetchAllPages(uid: String) async throws -> [TiebaForumInfo] {
    var pageMap: [Int: [TiebaForumInfo]] = [:]
    var seen = Set<String>()
    var total = 0
    var pageNo = 1
    while pageNo <= maxPages {
      guard currentUid() == uid else { throw CancellationError() }
      let batch = Array(pageNo..<min(pageNo + concurrency, maxPages + 1))
      let results = try await withThrowingTaskGroup(of: (Int, [TiebaForumInfo]).self) { group in
        for page in batch {
          group.addTask { (page, try await fetchPage(page, uid: uid)) }
        }
        var collected: [(Int, [TiebaForumInfo])] = []
        for try await item in group { collected.append(item) }
        return collected
      }
      var batchHasMore = false
      for (page, forums) in results {
        var kept: [TiebaForumInfo] = []
        for item in forums {
          guard !item.forumId.isEmpty, !seen.contains(item.forumId) else { continue }
          seen.insert(item.forumId)
          kept.append(item)
          total += 1
          if total >= maxTotal { break }
        }
        pageMap[page] = kept
        if forums.count >= pageSize { batchHasMore = true }
      }
      if !batchHasMore || total >= maxTotal { break }
      pageNo += concurrency
    }
    var all: [TiebaForumInfo] = []
    for page in 1...maxPages {
      if let forums = pageMap[page] { all.append(contentsOf: forums) }
    }
    return all
  }

  private static func fetchPage(_ pageNo: Int, uid: String) async throws -> [TiebaForumInfo] {
    guard currentUid() == uid else { throw CancellationError() }
    var components = URLComponents()
    components.scheme = "https"
    components.host = "tieba.baidu.com"
    components.path = "/c/f/forum/forumGuide"
    let snapshot = TiebaBackgroundSnapshot.shared
    let fields: [String: String] = [
      "sort_type": "3",
      "call_from": "3",
      "page_no": String(pageNo),
      "res_num": String(pageSize),
      "tbs": snapshot.tbs,
    ]
    let body = TiebaRoutePath.formBody(fields)
    guard let url = components.url else { throw TiebaForumAPIError.invalidURL }
    var cookies: [String] = []
    if !snapshot.bduss.isEmpty { cookies.append("BDUSS=\(snapshot.bduss)") }
    if !snapshot.stoken.isEmpty { cookies.append("STOKEN=\(snapshot.stoken)") }
    let response = try await TiebaHttpClient.shared.send(
      urlString: url.absoluteString,
      method: "POST",
      headers: [
        "User-Agent": "tieba/12.41.7.1",
        "Accept-Language": "zh-CN,zh;q=0.9",
        "Accept": "application/json",
        "Charset": "UTF-8",
        "Content-Type": "application/x-www-form-urlencoded",
        "Subapp-Type": "hybrid",
        "Cookie": cookies.joined(separator: "; "),
      ],
      body: body,
      formParts: [],
      requestId: "native-forum-guide-\(UUID().uuidString)",
      timeoutMs: pageTimeout * 1000
    )
    guard (200..<300).contains(response.status) else { throw TiebaForumAPIError.http(response.status) }
    guard let data = response.body.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { throw TiebaForumAPIError.invalidResponse }
    if let code = TiebaJSON.int(object, "error_code", "errno"), code != 0 {
      throw TiebaForumAPIError.api(
        code: Int32(clamping: code),
        message: (object["error_msg"] as? String) ?? "加载关注的贴吧失败"
      )
    }
    let container = (object["data"] as? [String: Any]) ?? object
    let list = (container["like_forum"] as? [[String: Any]])
      ?? (container["likeForum"] as? [[String: Any]])
      ?? []
    return list.compactMap(mapForumInfo)
  }

  /// mapForumInfo（旧实现的字段映射）：snake_case / camelCase 双读；实现统一在 TiebaJSON。
  private static func mapForumInfo(_ item: [String: Any]) -> TiebaForumInfo? {
    var forum = TiebaForumInfo()
    forum.forumId = TiebaJSON.string(item, "forum_id", "forumId", "fid") ?? ""
    forum.forumName = TiebaJSON.string(item, "forum_name", "forumName") ?? ""
    forum.avatar = TiebaJSON.string(item, "avatar") ?? ""
    forum.memberCount = TiebaJSON.int(item, "member_count", "memberCount") ?? 0
    forum.levelId = TiebaJSON.int(item, "level_id", "levelId") ?? 0
    forum.levelName = TiebaJSON.string(item, "level_name", "levelName") ?? ""
    forum.isSign = TiebaJSON.bool(item, "is_sign", "isSign") ?? false
    return forum.forumId.isEmpty ? nil : forum
  }

  private static func mergeSigned(_ forums: [TiebaForumInfo], uid: String) -> [TiebaForumInfo] {
    let today = dayKey()
    let signed: Set<String> = lock.withLock {
      normalizeSignedLocked(uid: uid, today: today)
      return sessionSigned
    }
    guard !signed.isEmpty else { return forums }
    return forums.map {
      guard signed.contains($0.forumId) else { return $0 }
      var item = $0
      item.isSign = true
      return item
    }
  }

  // MARK: - 磁盘缓存（按 uid 分键，形状沿用旧实现）

  private static func readDiskCache(
    uid: String
  ) -> (expiresAt: Date, forums: [TiebaForumInfo], day: String)? {
    // KV 锁只覆盖取文本；JSON 解码在本函数内（锁外）进行。
    guard let raw = TiebaKvStore.shared.get(key: diskKey(for: uid)),
      let data = raw.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let list = object["forums"] as? [[String: Any]]
    else { return nil }
    if let storedUid = object["uid"] as? String, storedUid != uid { return nil }
    let expiresAt = Date(timeIntervalSince1970: (TiebaJSON.doubleValue(object["expiresAt"]) ?? 0) / 1000)
    // 旧格式（无 day）一律按"跨天"处理：宁可少一个勾号，也不让昨天的签到态活到今天。
    let day = (object["day"] as? String) ?? ""
    return (expiresAt, list.compactMap(mapForumInfo), day)
  }

  private static func writeDiskCache(
    _ forums: [TiebaForumInfo],
    expiresAt: Date? = nil,
    uid: String,
    generation: UInt64? = nil
  ) {
    let capturedGeneration = generation ?? lock.withLock { cacheGeneration }
    let targetExpiresAt = expiresAt ?? Date().addingTimeInterval(diskTTL)
    let capturedDay = dayKey()
    diskQueue.async {
      guard lock.withLock({ cacheGeneration == capturedGeneration }) else { return }
      let payload: [String: Any] = [
        "expiresAt": Int(targetExpiresAt.timeIntervalSince1970 * 1000),
        "day": capturedDay,
        "uid": uid,
        "forums": forums.map { forum -> [String: Any] in
          [
            "forumId": forum.forumId,
            "forumName": forum.forumName,
            "name": forum.forumName,
            "avatar": forum.avatar,
            "memberCount": forum.memberCount,
            "levelId": forum.levelId,
            "levelName": forum.levelName,
            "isLike": true,
            "isSign": forum.isSign,
          ]
        },
      ]
      guard let data = try? JSONSerialization.data(withJSONObject: payload),
        let text = String(data: data, encoding: .utf8)
      else { return }
      guard lock.withLock({ cacheGeneration == capturedGeneration }) else { return }
      do {
        try TiebaKvStore.shared.set(key: diskKey(for: uid), value: text)
      } catch {
        // 磁盘缓存写失败不致命（下次刷新重写），但不能无声：留日志。
        TiebaFollowedForums.log("followed forums disk cache write failed: \(error.localizedDescription)")
      }
    }
  }
}
