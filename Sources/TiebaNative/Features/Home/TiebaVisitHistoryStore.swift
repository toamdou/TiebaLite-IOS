// 浏览记录 / 收藏图片快照的读写（旧实现：浏览记录 +
// 收藏图片快照）。**不新增存储路径**：浏览记录就是全 App 唯一的
// tiebalite.db 的 visit_history 表（帖子页已在写，见 TiebaThreadViewController），
// 收藏图片快照是同一个 KV 的 favorite_images 键。
// 旧版独立库 tiebalite_visit_history.db 一次性并进来（旧实现的
// 旧库迁移逻辑）：老设备不并库 = 历史读不到，搬完删旧库防"清空复活"。
import Foundation
import SQLite3
import os

struct TiebaHistoryEntry {
  var rowId: Int64 = 0
  /// "thread" | "forum"
  var type = "thread"
  var threadId = ""
  var forumId = ""
  var forumName = ""
  var avatar = ""
  var title = ""
  var authorName = ""
  var authorPortrait = ""
  var timestamp: Double = 0

  /// 展示/去重 id（原 rowToItem：吧记录优先 forum_id，帖记录优先 thread_id）。
  var id: String {
    if type == "forum" {
      if !forumId.isEmpty { return forumId }
      if !forumName.isEmpty { return forumName }
      return String(rowId)
    }
    return threadId.isEmpty ? String(rowId) : threadId
  }

  /// 去重键（原 dedupe：type + (threadId | forumName | id)）。
  var dedupeKey: String {
    let tail = threadId.isEmpty ? (forumName.isEmpty ? id : forumName) : threadId
    return "\(type)-\(tail)"
  }
}

enum TiebaVisitHistoryStore {
  private static let columns =
    "id, type, thread_id, forum_id, forum_name, avatar, title, author_name, author_portrait, timestamp"

  /// 每类历史的上限（117）：读带 LIMIT，超出即在同一次后台任务里淘汰旧行。
  /// 500 远超正常翻页需求，同时把"历史无上限增长"封顶。
  private static let maxRows = 500

  /// 旧版独立库文件名（与旧实现旧库迁移逻辑逐字一致）。
  private static let legacyDatabase = "tiebalite_visit_history.db"
  private static let migrationLock = NSLock()
  /// nonisolated(unsafe)：只在 migrationLock 内读写（进程内一次，失败下次启动再试）。
  nonisolated(unsafe) private static var migrationAttempted = false
  private static let log = Logger(subsystem: "com.tiebalite.app", category: "visit-history")

  /// 记录列表（按时间倒序 + 去重；与旧实现的查询同一份）。
  /// 缺表/缺列（老设备遗留库）按"没有记录"返回：页面给空态而非整屏加载失败。
  ///
  /// 原行为对照：旧实现是 `Task.detached` 里同步 `TiebaSQLite.shared.query`（在
  /// 协作线程池的宽线程上抢连接锁）；现在读直接走 `readAsync`——查询在 TiebaSQLite
  /// 自己的串行 IO 队列上执行，语句走连接级缓存，不再额外占一条协作线程等锁。
  static func list(type: String) async throws -> [TiebaHistoryEntry] {
    await migrateLegacyDatabaseIfNeeded()
    // 多取 1 行用于判断是否真的超出上限：只有多出旧行时才触发淘汰写事务，
    // 避免「刚好满 maxRows」时每次加载都开写事务。
    let visibleLimit = maxRows
    let queryLimit = visibleLimit + 1
    let sql: String
    if type == "all" {
      sql = "SELECT \(columns) FROM visit_history ORDER BY timestamp DESC, id DESC LIMIT \(queryLimit)"
    } else {
      // 按类过滤 + LIMIT：历史只增不减，全表 SELECT 会随使用无限变慢（117）。
      sql = "SELECT \(columns) FROM visit_history WHERE type = ? ORDER BY timestamp DESC, id DESC LIMIT \(queryLimit)"
    }
    let rows: [TiebaHistoryEntry]
    do {
      rows = try await TiebaSQLite.shared.readAsync(database: TiebaSQLite.mainDatabase) { db in
        guard let prepared = TiebaSQLiteCore.prepareCached(db, sql) else { return [] }
        defer { prepared.recycle() }
        let statement = prepared.statement
        if type != "all" {
          TiebaSQLiteCore.bind(statement, 1, type)
        }
        var entries: [TiebaHistoryEntry] = []
        while sqlite3_step(statement) == SQLITE_ROW {
          entries.append(entry(from: statement))
        }
        return entries
      }
    } catch {
      guard isSchemaMismatch(error) else { throw error }
      log.error("visit_history unreadable, showing empty: \(error.localizedDescription, privacy: .private)")
      return []
    }
    let hasOverflow: Bool
    if type == "all" {
      // 全量视图按类各保留 maxRows：不能只看总行数（某类 501 条、另一类 0 条时
      // 总行数 501 ≤ 1000 会被漏判成无溢出）。
      var threadCount = 0
      var forumCount = 0
      for row in rows {
        if row.type == "forum" { forumCount += 1 } else { threadCount += 1 }
      }
      hasOverflow = rows.count > visibleLimit || threadCount > maxRows || forumCount > maxRows
    } else {
      hasOverflow = rows.count > visibleLimit
    }
    if hasOverflow { await evictOverflow() }
    let visibleRows = hasOverflow ? Array(rows.prefix(visibleLimit)) : rows
    var seen = Set<String>()
    var result: [TiebaHistoryEntry] = []
    for entry in visibleRows {
      if type == "all" || entry.type == type {
        guard seen.insert(entry.dedupeKey).inserted else { continue }
        result.append(entry)
      } else {
        // 去重按全表口径（同一帖/吧的跨类型重复不该出现，这里保持一致）。
        seen.insert(entry.dedupeKey)
      }
    }
    return result
  }

  /// 删除若干行（单条 IN 批量，与原 removeVisit 一次写库同法）。
  /// 走 `writeAsync`：写语句在 IO 队列上的单锁事务里执行，不再从协作池线程同步等锁。
  static func remove(rowIds: [Int64]) async throws {
    guard !rowIds.isEmpty else { return }
    let placeholders = rowIds.map { _ in "?" }.joined(separator: ", ")
    try await TiebaSQLite.shared.writeAsync(database: TiebaSQLite.mainDatabase) { db in
      if let detail = TiebaSQLiteCore.execute(
        db,
        "DELETE FROM visit_history WHERE id IN (\(placeholders))",
        bind: { statement in
          for (offset, rowId) in rowIds.enumerated() {
            sqlite3_bind_int64(statement, Int32(offset + 1), rowId)
          }
        }
      ) {
        throw TiebaSQLiteError.statementFailed(detail)
      }
    }
  }

  /// 清空某一类（type 为空 = 全清）。同样改走 `writeAsync` 单锁事务。
  static func clear(type: String) async throws {
    try await TiebaSQLite.shared.writeAsync(database: TiebaSQLite.mainDatabase) { db in
      let sql = type.isEmpty
        ? "DELETE FROM visit_history"
        : "DELETE FROM visit_history WHERE type = ?"
      if let detail = TiebaSQLiteCore.execute(db, sql, bind: { statement in
        if !type.isEmpty {
          TiebaSQLiteCore.bind(statement, 1, type)
        }
      }) {
        throw TiebaSQLiteError.statementFailed(detail)
      }
    }
  }

  /// 单事务记录一条浏览历史：去重删除 → 插入 → 同事务内按类截断到 maxRows。
  /// 新增 API（不改旧调用方）；线程页/吧页可直接 await 一次写事务完成整条链。
  @discardableResult
  static func recordVisit(
    type: String = "thread",
    threadId: String = "",
    forumId: String = "",
    forumName: String = "",
    avatar: String = "",
    title: String = "",
    authorName: String = "",
    authorPortrait: String = "",
    timestamp: Double? = nil
  ) async throws -> Int64 {
    let normalizedType = type == "forum" ? "forum" : "thread"
    let now = timestamp ?? Date().timeIntervalSince1970 * 1000
    let limit = maxRows
    let database = TiebaSQLite.mainDatabase
    return try await TiebaSQLite.shared.writeAsync(database: database) { db in
      if normalizedType == "forum" {
        let keyColumn = forumName.isEmpty ? "forum_id" : "forum_name"
        let keyValue = forumName.isEmpty ? forumId : forumName
        if !keyValue.isEmpty {
          if let detail = TiebaSQLiteCore.execute(
            db,
            "DELETE FROM visit_history WHERE type = ? AND \(keyColumn) = ?",
            bind: { statement in
              TiebaSQLiteCore.bind(statement, 1, normalizedType)
              TiebaSQLiteCore.bind(statement, 2, keyValue)
            }
          ) {
            throw TiebaSQLiteError.statementFailed(detail)
          }
        }
      } else if !threadId.isEmpty {
        if let detail = TiebaSQLiteCore.execute(
          db,
          "DELETE FROM visit_history WHERE type = ? AND thread_id = ?",
          bind: { statement in
            TiebaSQLiteCore.bind(statement, 1, normalizedType)
            TiebaSQLiteCore.bind(statement, 2, threadId)
          }
        ) {
          throw TiebaSQLiteError.statementFailed(detail)
        }
      }
      if let detail = TiebaSQLiteCore.execute(
        db,
        """
          INSERT INTO visit_history (
            type, thread_id, forum_id, forum_name, avatar, title, author_name, author_portrait, timestamp
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        bind: { statement in
          TiebaSQLiteCore.bind(statement, 1, normalizedType)
          TiebaSQLiteCore.bind(statement, 2, threadId)
          TiebaSQLiteCore.bind(statement, 3, forumId)
          TiebaSQLiteCore.bind(statement, 4, forumName)
          TiebaSQLiteCore.bind(statement, 5, avatar)
          TiebaSQLiteCore.bind(statement, 6, title)
          TiebaSQLiteCore.bind(statement, 7, authorName)
          TiebaSQLiteCore.bind(statement, 8, authorPortrait)
          sqlite3_bind_double(statement, 9, now)
        }
      ) {
        throw TiebaSQLiteError.statementFailed(detail)
      }
      let rowId = sqlite3_last_insert_rowid(db)
      for kind in ["thread", "forum"] {
        if let detail = TiebaSQLiteCore.execute(
          db,
          """
            DELETE FROM visit_history WHERE type = ? AND id NOT IN (
              SELECT id FROM visit_history WHERE type = ? ORDER BY timestamp DESC, id DESC LIMIT ?
            )
            """,
          bind: { statement in
            TiebaSQLiteCore.bind(statement, 1, kind)
            TiebaSQLiteCore.bind(statement, 2, kind)
            TiebaSQLiteCore.bind(statement, 3, limit)
          }
        ) {
          throw TiebaSQLiteError.statementFailed(detail)
        }
      }
      return rowId
    }
  }

  /// 回填老记录缺失的作者信息（只补空字段，与原 updateThreadAuthorInfo 同 SQL）。
  static func updateAuthorInfo(
    threadId: String,
    authorName: String,
    authorPortrait: String,
    forumName: String
  ) async {
    guard !threadId.isEmpty else { return }
    _ = try? await TiebaSQLite.shared.writeAsync(database: TiebaSQLite.mainDatabase) { db in
      if let detail = TiebaSQLiteCore.execute(
        db,
        """
          UPDATE visit_history SET
            author_name = CASE WHEN author_name = '' THEN ? ELSE author_name END,
            author_portrait = CASE WHEN author_portrait = '' THEN ? ELSE author_portrait END,
            forum_name = CASE WHEN forum_name = '' THEN ? ELSE forum_name END
          WHERE type = 'thread' AND thread_id = ?
          """,
        bind: { statement in
          TiebaSQLiteCore.bind(statement, 1, authorName)
          TiebaSQLiteCore.bind(statement, 2, authorPortrait)
          TiebaSQLiteCore.bind(statement, 3, forumName)
          TiebaSQLiteCore.bind(statement, 4, threadId)
        }
      ) {
        throw TiebaSQLiteError.statementFailed(detail)
      }
    }
  }

  // MARK: - 旧版独立库并库（一次性；对应旧实现的旧库迁移逻辑）

  /// 旧库一行（只保留并库用得到的列；Sendable：要带进 writeAsync 的 @Sendable 闭包）。
  private struct LegacyVisitRow: Sendable {
    var type = "thread"
    var threadId = ""
    var forumId = ""
    var forumName = ""
    var avatar = ""
    var title = ""
    var authorName = ""
    var authorPortrait = ""
    var timestamp: Double = 0
  }

  /// 并库事务失败（把 SQLite 错误文本带出来只为日志；旧实现也是只记日志）。
  private struct LegacyMergeError: LocalizedError, Sendable {
    var detail: String
    var errorDescription: String? { detail }
  }

  /// 把 tiebalite_visit_history.db 的行并进统一库，成功即删旧库——不删则
  /// "清空历史"后下次启动旧行复活。失败只记日志不重试（下次启动再试）。
  ///
  /// 原行为对照：旧实现是「query 读旧库 → begin → 逐行 queryFirst/run → commit，
  /// 失败 rollback」——begin/commit 与每行的语句各自抢一次连接锁，别的线程的 SQL
  /// 会插进事务中间、回滚时被一起带走。现在读旧库走 readAsync、合并走一次
  /// writeAsync 单事务：整个「读-改-写」期间持同一把锁，行级「同键跳过」判断与
  /// 落库字段逐列不变（旧表缺失的列仍按空串/0 落库）。
  private static func migrateLegacyDatabaseIfNeeded() async {
    let shouldRun = migrationLock.withLock { () -> Bool in
      guard !migrationAttempted else { return false }
      migrationAttempted = true
      return true
    }
    guard shouldRun, TiebaSQLite.shared.databaseExists(named: legacyDatabase) else { return }
    do {
      let rows = try await TiebaSQLite.shared.readAsync(database: legacyDatabase) { db -> [LegacyVisitRow] in
        var rows: [LegacyVisitRow] = []
        guard let prepared = TiebaSQLiteCore.prepareCached(
          db,
          "SELECT * FROM visit_history ORDER BY timestamp DESC, id DESC"
        ) else { return rows }
        defer { prepared.recycle() }
        let statement = prepared.statement
        let columnCount = sqlite3_column_count(statement)
        while sqlite3_step(statement) == SQLITE_ROW {
          // SELECT * 的列名在旧表上可能缺列：缺的键按空串/0 落库（与原 query 同口径）。
          var values: [String: String] = [:]
          var timestamp: Double = 0
          for index in 0..<columnCount {
            let name = String(cString: sqlite3_column_name(statement, index))
            switch sqlite3_column_type(statement, index) {
            case SQLITE_INTEGER, SQLITE_FLOAT, SQLITE_TEXT:
              if name == "timestamp" {
                timestamp = sqlite3_column_double(statement, index)
              } else {
                values[name] = TiebaSQLiteCore.columnString(statement, index) ?? ""
              }
            default:
              break
            }
          }
          rows.append(LegacyVisitRow(
            type: values["type"] == "forum" ? "forum" : "thread",
            threadId: values["thread_id"] ?? "",
            forumId: values["forum_id"] ?? "",
            forumName: values["forum_name"] ?? "",
            avatar: values["avatar"] ?? "",
            title: values["title"] ?? "",
            authorName: values["author_name"] ?? "",
            authorPortrait: values["author_portrait"] ?? "",
            timestamp: timestamp
          ))
        }
        return rows
      }
      if !rows.isEmpty {
        try await TiebaSQLite.shared.writeAsync(database: TiebaSQLite.mainDatabase) { db in
          for row in rows { try mergeLegacyRowLocked(row, db: db) }
        }
      }
      try? TiebaSQLite.shared.deleteDatabase(named: legacyDatabase)
    } catch {
      log.error("legacy visit history merge failed: \(error.localizedDescription, privacy: .private)")
    }
  }

  /// 单行并库：统一库已有同键（type + 帖 id / 吧名）就跳过，旧行不得覆盖或
  /// 降级新记录；旧表可能没有的列在 SELECT * 里缺失 → 按空串落库。
  ///
  /// 原行为对照：原来是 queryFirst + run 两条独立语句（各抢一次锁），现在在同一
  /// writeAsync 事务的句柄上 prepare/step/execute，判断条件、插入列序、取值不变。
  private static func mergeLegacyRowLocked(_ row: LegacyVisitRow, db: OpaquePointer) throws {
    let keyColumn = row.type == "forum" ? "forum_name" : "thread_id"
    let keyValue = row.type == "forum" ? row.forumName : row.threadId
    if !keyValue.isEmpty {
      if let prepared = TiebaSQLiteCore.prepareCached(
        db,
        "SELECT id FROM visit_history WHERE type = ? AND \(keyColumn) = ? LIMIT 1"
      ) {
        defer { prepared.recycle() }
        let statement = prepared.statement
        TiebaSQLiteCore.bind(statement, 1, row.type)
        TiebaSQLiteCore.bind(statement, 2, keyValue)
        if sqlite3_step(statement) == SQLITE_ROW { return }
      }
    }
    if let detail = TiebaSQLiteCore.execute(
      db,
      """
        INSERT INTO visit_history (
          type, thread_id, forum_id, forum_name, avatar, title, author_name, author_portrait, timestamp
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        """,
      bind: { statement in
        TiebaSQLiteCore.bind(statement, 1, row.type)
        TiebaSQLiteCore.bind(statement, 2, row.threadId)
        TiebaSQLiteCore.bind(statement, 3, row.forumId)
        TiebaSQLiteCore.bind(statement, 4, row.forumName)
        TiebaSQLiteCore.bind(statement, 5, row.avatar)
        TiebaSQLiteCore.bind(statement, 6, row.title)
        TiebaSQLiteCore.bind(statement, 7, row.authorName)
        TiebaSQLiteCore.bind(statement, 8, row.authorPortrait)
        sqlite3_bind_double(statement, 9, row.timestamp)
      }
    ) {
      throw LegacyMergeError(detail: detail)
    }
  }

  /// schema 级错误（no such table / no such column）：读不出来按空历史显示。
  private static func isSchemaMismatch(_ error: Error) -> Bool {
    let message = error.localizedDescription.lowercased()
    return message.contains("no such table") || message.contains("no such column")
  }

  /// 淘汰超出上限的旧行（每类保留最新 maxRows 条，排序与 list 同口径）。
  /// 维护动作失败不影响本次读取（下次 list 再试），但必须留日志。
  /// 两条 DELETE 在同一个 `writeAsync` 事务里执行（旧实现是两次独立的同步 run）。
  private static func evictOverflow() async {
    do {
      try await TiebaSQLite.shared.writeAsync(database: TiebaSQLite.mainDatabase) { db in
        for type in ["thread", "forum"] {
          if let detail = TiebaSQLiteCore.execute(
            db,
            """
              DELETE FROM visit_history WHERE type = ? AND id NOT IN (
                SELECT id FROM visit_history WHERE type = ? ORDER BY timestamp DESC, id DESC LIMIT ?
              )
              """,
            bind: { statement in
              TiebaSQLiteCore.bind(statement, 1, type)
              TiebaSQLiteCore.bind(statement, 2, type)
              TiebaSQLiteCore.bind(statement, 3, maxRows)
            }
          ) {
            throw TiebaSQLiteError.statementFailed(detail)
          }
        }
      }
    } catch {
      log.error("visit_history eviction failed: \(error.localizedDescription, privacy: .private)")
    }
  }

  /// 按 `columns` 的固定列序把当前行解成历史条目（替代旧的 [String: Any] + makeEntry 路径）。
  private static func entry(from statement: OpaquePointer) -> TiebaHistoryEntry {
    var entry = TiebaHistoryEntry()
    entry.rowId = sqlite3_column_int64(statement, 0)
    entry.type = (TiebaSQLiteCore.columnString(statement, 1) ?? "") == "forum" ? "forum" : "thread"
    entry.threadId = TiebaSQLiteCore.columnString(statement, 2) ?? ""
    entry.forumId = TiebaSQLiteCore.columnString(statement, 3) ?? ""
    entry.forumName = TiebaSQLiteCore.columnString(statement, 4) ?? ""
    entry.avatar = TiebaSQLiteCore.columnString(statement, 5) ?? ""
    entry.title = TiebaSQLiteCore.columnString(statement, 6) ?? ""
    entry.authorName = TiebaSQLiteCore.columnString(statement, 7) ?? ""
    entry.authorPortrait = TiebaSQLiteCore.columnString(statement, 8) ?? ""
    entry.timestamp = sqlite3_column_double(statement, 9)
    return entry
  }

  // MARK: - 收藏图片快照（KV 键与旧实现同一份）

  private static let favoriteImagesKey = "@tiebalite:favorite_images_v1"
  /// 进程内 L1：收藏页每次 decorate / 收藏切换都读这份快照；KV JSON 解析只做一次。
  /// 写入同步更新 L1，KV 落盘走串行后台队列（保持快照先后顺序，不阻塞主线程）。
  private static let favoriteImagesLock = NSLock()
  private static let favoriteImagesWriteQueue = DispatchQueue(
    label: "com.tiebalite.favorite-images.write",
    qos: .utility
  )
  nonisolated(unsafe) private static var favoriteImagesCache: [String: [String]]?
  nonisolated(unsafe) private static var favoriteImagesGeneration: UInt64 = 0
  /// 最近一次待落盘的 KV 写：短时间内连续收藏/取消只落最后一版。
  nonisolated(unsafe) private static var favoriteImagesPendingWrite: DispatchWorkItem?
  nonisolated(unsafe) private static var favoriteImagesWriteVersion: UInt64 = 0

  private static func loadFavoriteImagesFromKV() -> [String: [String]] {
    guard let raw = TiebaKvStore.shared.get(key: favoriteImagesKey),
      let data = raw.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return [:] }
    // 逐条容错：单条类型损坏只丢弃该条，不把其余收藏图片快照整批清空。
    var result: [String: [String]] = [:]
    for (tid, value) in object {
      guard let images = value as? [String] else { continue }
      result[tid] = images
    }
    return result
  }

  /// 全量快照（L1 命中零解析；返回字典副本，调用方可安全读取）。
  static func favoriteImagesMap() -> [String: [String]] {
    favoriteImagesLock.lock()
    defer { favoriteImagesLock.unlock() }
    if let cached = favoriteImagesCache { return cached }
    let loaded = loadFavoriteImagesFromKV()
    favoriteImagesCache = loaded
    return loaded
  }

  /// 全量快照的后台加载版：L1 未命中时把 KV 点查 + JSON 解码挪出主线程，
  /// 冷启动首次打开收藏页不再在主线程等库/解析整张快照。
  static func favoriteImagesMapAsync() async -> [String: [String]] {
    if let cached = favoriteImagesLock.withLock({ favoriteImagesCache }) { return cached }
    let loaded = await Task.detached(priority: .utility) {
      loadFavoriteImagesFromKV()
    }.value
    return favoriteImagesLock.withLock {
      if let cached = favoriteImagesCache { return cached }
      favoriteImagesCache = loaded
      return loaded
    }
  }

  /// 收藏时保存主贴图片快照（最多 6 张；总条目封顶 200）。
  static func saveFavoriteImages(tid: String, images: [String]) {
    let limited = Array(images.prefix(6))
    guard !tid.isEmpty, !limited.isEmpty else { return }
    let snapshot: [String: [String]] = {
      favoriteImagesLock.lock()
      defer { favoriteImagesLock.unlock() }
      var map = favoriteImagesCache ?? loadFavoriteImagesFromKV()
      map[tid] = limited
      if map.count > 200 {
        for key in map.keys.sorted().prefix(map.count - 200) {
          map.removeValue(forKey: key)
        }
      }
      favoriteImagesCache = map
      return map
    }()
    persistFavoriteImages(snapshot)
  }

  static func removeFavoriteImages(tid: String) {
    let snapshot: [String: [String]]? = {
      favoriteImagesLock.lock()
      defer { favoriteImagesLock.unlock() }
      var map = favoriteImagesCache ?? loadFavoriteImagesFromKV()
      let removed = map.removeValue(forKey: tid) != nil
      favoriteImagesCache = map
      return removed ? map : nil
    }()
    guard let snapshot else { return }
    persistFavoriteImages(snapshot)
  }

  /// 清除全部数据时调用：清掉 L1 并递增代际，避免此前排队的旧快照回写复活 KV。
  static func clearFavoriteImagesCache() {
    favoriteImagesLock.withLock {
      favoriteImagesCache = [:]
      favoriteImagesGeneration &+= 1
      favoriteImagesPendingWrite?.cancel()
      favoriteImagesPendingWrite = nil
    }
    // 等已经在执行的 KV 写收尾：调用方随后可能清 KV，迟到的旧快照不得回写复活。
    // 未来到期的防抖项会因 generation 不符直接跳过。
    favoriteImagesWriteQueue.sync {}
  }

  private static func persistFavoriteImages(_ map: [String: [String]]) {
    guard let data = try? JSONSerialization.data(withJSONObject: map),
      let text = String(data: data, encoding: .utf8)
    else { return }
    let (generation, version) = favoriteImagesLock.withLock {
      favoriteImagesWriteVersion &+= 1
      return (favoriteImagesGeneration, favoriteImagesWriteVersion)
    }
    let write = DispatchWorkItem { [generation, version, text] in
      let state = favoriteImagesLock.withLock {
        (favoriteImagesGeneration, favoriteImagesWriteVersion)
      }
      guard state.0 == generation, state.1 == version else { return }
      do {
        try TiebaKvStore.shared.set(key: favoriteImagesKey, value: text)
      } catch {
        log.error("favorite images snapshot write failed: \(error.localizedDescription, privacy: .private)")
      }
    }
    favoriteImagesLock.withLock {
      favoriteImagesPendingWrite?.cancel()
      favoriteImagesPendingWrite = write
    }
    // 150ms 防抖：连续收藏/取消只把最后一版快照写到 KV，且仍在串行后台队列上执行。
    favoriteImagesWriteQueue.asyncAfter(deadline: .now() + 0.15, execute: write)
  }

}
