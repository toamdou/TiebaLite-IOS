// 最近访问吧（Home 顶部「最近访问」胶囊）的 Core 侧异步读取。
//
// 由来（P3-2）：首页原实现在 viewWillAppear 里同步 query 主库（探针 + 明细 + 头像 KV 的
// JSON 解析都在主线程）——主库被 JS 的 synchronous=FULL 事务占用时，主线程最多等
// busy_timeout（1s），一帧直接掉光。这里把这段逻辑从页面里抽成 Core 的可复用 API：
//   · SQL 走 TiebaSQLite 的串行 IO 队列（readAsync），主线程不碰库、不持锁；
//   · 装箱 + 头像回填在调用方 await 之后执行，结果通过 completion 回到主线程；
//   · 两个缓存（最近访问快照 / 头像映射）用 TiebaMutex 串起来——原实现是主线程专属的
//     static var，异步化后读写跨线程，必须互斥（perf.txt 点名的未加锁 static 缓存）。
// 字段与旧 Home.readRecentForums 输出一致：forumName / forumId / avatar，按吧名去重，
// 最多 60 条（SQL LIMIT 60 与旧实现同值）；limit 只控制从这 60 条里取前几条。
//
// 原行为对照：本文件等价于旧 `readRecentForums()` 的读取 + 缓存 + 头像回填三步，
// 只把执行线程从主线程换成 TiebaSQLite 的串行 IO 队列，结果集合与顺序不变。
import Foundation
import SQLite3
import os

/// 最近访问吧的一行（字段与旧 Home.RecentForum 逐字一致）。
struct TiebaRecentForum: Sendable, Equatable {
  var forumName = ""
  var forumId = ""
  var avatar = ""
}

enum TiebaRecentForumStore {
  private static let log = Logger(subsystem: "com.tiebalite.app", category: "recent-forums")

  /// 头像 KV 键与旧实现一致（JS 侧写的全站吧头像缓存，只读）。
  private static let avatarCacheKey = "forum_avatars_v1"
  /// SQL 取数上限：与旧 `readRecentForums` 的 LIMIT 60 一致（去重后最多 60 条候选）。
  static let maxCandidates = 60
  /// 页面默认展示条数（旧实现 `break` 在 20 条时退出）。
  static let defaultLimit = 20

  private struct Cache {
    /// 最近访问快照：(MAX(timestamp), COUNT(*), 已回填头像的 items)。
    var recent: (stamp: Double, count: Int, items: [TiebaRecentForum])?
    var avatarRaw: String?
    var avatarMap: [String: String] = [:]
  }

  /// 两个静态缓存共用一把锁（最近访问 + 头像解析结果）。
  private static let cache = TiebaMutex<Cache>(Cache())

  /// 异步读最近访问吧：返回时头像已回填，按吧名去重、时间倒序，最多 `limit` 条。
  ///
  /// 不阻塞主线程：SQL 全部在 TiebaSQLite 的串行 IO 队列上执行；
  /// 调用方（页面）在 await 之后回主线程刷 UI 即可。
  static func load(limit: Int = defaultLimit) async -> [TiebaRecentForum] {
    let limit = min(maxCandidates, max(0, limit))
    guard limit > 0 else { return [] }
    guard let read = await readRecentRows() else { return [] }
    let cached = cache.withLock { state -> [TiebaRecentForum]? in
      guard let recent = state.recent, recent.stamp == read.stamp, recent.count == read.count
      else { return nil }
      return recent.items
    }
    if let cached { return Array(cached.prefix(limit)) }

    let avatarMap = avatarMapIfNeeded()
    var seen = Set<String>()
    var items: [TiebaRecentForum] = []
    for row in read.rows {
      // 旧实现：空吧名跳过；同吧名只留最新一条。
      guard !row.forumName.isEmpty, seen.insert(row.forumName).inserted else { continue }
      var item = row
      if item.avatar.isEmpty {
        // 旧实现：有 forumId 用 forumId 作键，否则 "n:" + 吧名。
        let key = item.forumId.isEmpty || item.forumId == "0" ? "n:\(item.forumName)" : item.forumId
        item.avatar = avatarMap[key] ?? ""
      }
      items.append(item)
      // items 是去重后的全量快照，按 limit 截断放到最后统一做（缓存里存全量）。
      if items.count >= maxCandidates { break }
    }
    cache.withLock { $0.recent = (read.stamp, read.count, items) }
    return Array(items.prefix(limit))
  }

  /// completion 版（给没有 async 上下文的页面/回调代码用）：completion 保证在主线程回调。
  static func load(
    limit: Int = defaultLimit,
    completion: @escaping @MainActor ([TiebaRecentForum]) -> Void
  ) {
    Task { @MainActor in
      let items = await load(limit: limit)
      completion(items)
    }
  }

  /// 探针 + 明细在同一个 readAsync 调用内完成：都在 TiebaSQLite 的串行 IO 队列上，
  /// 主线程既不阻塞也不持锁（原实现两次同步 query 都在主线程）。
  private static func readRecentRows() async -> (stamp: Double, count: Int, rows: [TiebaRecentForum])? {
    do {
      return try await TiebaSQLite.shared.readAsync(database: TiebaSQLite.mainDatabase) { db in
        var stamp: Double = 0
        var count = 0
        // 探针：只有 (MAX(timestamp), COUNT(*)) 变了才重新装箱（与旧实现同款判断）。
        if let prepared = TiebaSQLiteCore.prepareCached(
          db,
          "SELECT MAX(timestamp) AS ts, COUNT(*) AS n FROM visit_history WHERE type = 'forum'"
        ) {
          defer { prepared.recycle() }
          let probe = prepared.statement
          if sqlite3_step(probe) == SQLITE_ROW {
            stamp = sqlite3_column_double(probe, 0)
            count = Int(sqlite3_column_int64(probe, 1))
          }
        }
        guard let prepared = TiebaSQLiteCore.prepareCached(
          db,
          // LIMIT 与旧实现一致；ORDER BY 保证取到最新几条。
          "SELECT forum_name, forum_id, avatar FROM visit_history WHERE type = 'forum' ORDER BY timestamp DESC, id DESC LIMIT 60"
        ) else { return (stamp, count, [TiebaRecentForum]()) }
        defer { prepared.recycle() }
        let statement = prepared.statement
        var rows: [TiebaRecentForum] = []
        while sqlite3_step(statement) == SQLITE_ROW {
          rows.append(
            TiebaRecentForum(
              forumName: TiebaSQLiteCore.columnString(statement, 0) ?? "",
              forumId: TiebaSQLiteCore.columnString(statement, 1) ?? "",
              avatar: TiebaSQLiteCore.columnString(statement, 2) ?? ""
            )
          )
        }
        return (stamp, count, rows)
      }
    } catch {
      log.error("recent forums read failed: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// 全站吧头像磁盘缓存（JS 写的同一份 KV，只读）：原文相同直接复用解析结果
  /// （比较字符串 ≪ 解 JSON）。TiebaKvStore 内部有锁，可在 IO 队列上安全调用。
  private static func avatarMapIfNeeded() -> [String: String] {
    guard let raw = TiebaKvStore.shared.get(key: avatarCacheKey) else { return [:] }
    let cached = cache.withLock { state -> [String: String]? in
      state.avatarRaw == raw ? state.avatarMap : nil
    }
    if let cached { return cached }
    guard let data = raw.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]]
    else { return [:] }
    var out: [String: String] = [:]
    for (key, value) in object {
      if let avatar = value["avatar"] as? String, !avatar.isEmpty { out[key] = avatar }
    }
    cache.withLock { state in
      state.avatarRaw = raw
      state.avatarMap = out
    }
    return out
  }
}
