// SQLite schema 版本与迁移注册表（自 TiebaSQLite.swift 按职责拆出，行为不变）。
// 只搬顶层类型：TiebaDatabaseMigrationError + TiebaDatabaseSchema 及其私有迁移实现。

import Foundation
import SQLite3
import os


enum TiebaDatabaseMigrationError: LocalizedError {
  case unknownVersion(Int)
  case failed(version: Int, detail: String)

  var errorDescription: String? {
    switch self {
    case .unknownVersion(let version):
      return "Unknown database schema migration version: \(version)"
    case .failed(let version, let detail):
      return "Database migration v\(version) failed: \(detail)"
    }
  }
}

/// 统一 SQLite schema 版本与迁移注册表。
///
/// 规则：
/// - PRAGMA user_version 是唯一版本号，所有连接（KV / 关系表 / 页面缓存）共享；
/// - 迁移只能追加、必须幂等；新版本只允许在事务成功后才推进 user_version；
/// - 首次从旧版本升级前用 sqlite3_backup 做一致性备份（WAL 中的已提交页也包含）；
/// - 备份失败不阻断纯 append-only DDL，但会记录 error；迁移失败则 ROLLBACK 并抛错，
///   旧表/旧数据保持原样，下次启动重试。
enum TiebaDatabaseSchema {
  static let currentVersion = 3
  static let mainDatabaseName = TiebaSQLite.mainDatabase
  static let pageCacheTable = "tieba_page_cache"
  static let forumAvatarTable = "tieba_forum_avatar_cache"
  /// 页面缓存库文件名（Caches/page_cache.db，独立于主库；schema 由连接自建）。
  static let pageCacheDatabaseName = "page_cache.db"

  /// 页面缓存表 schema：主库迁移（迁移前的老数据）与独立页面缓存库共用同一份。
  static let pageCacheSchema = """
    CREATE TABLE IF NOT EXISTS \(pageCacheTable) (
      cache_key TEXT PRIMARY KEY NOT NULL,
      kind TEXT NOT NULL,
      account_key TEXT NOT NULL,
      page_key TEXT NOT NULL,
      payload BLOB NOT NULL,
      fetched_at INTEGER NOT NULL,
      expires_at INTEGER NOT NULL,
      last_access_at INTEGER NOT NULL,
      byte_count INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_tieba_page_cache_scope_fresh
      ON \(pageCacheTable)(page_key, account_key, fetched_at DESC);
    CREATE INDEX IF NOT EXISTS idx_tieba_page_cache_account_kind_access
      ON \(pageCacheTable)(account_key, kind, last_access_at DESC);
    CREATE INDEX IF NOT EXISTS idx_tieba_page_cache_expiry
      ON \(pageCacheTable)(expires_at);
    """

  private static let migrationGate = TiebaMutex<Bool>(false)
  private static let migrationLaunchGate = TiebaMutex<Bool>(false)
  /// 新缓存表可用性：迁移完成前所有 page cache/avatar table 调用直接 miss。
  /// 登录态 KV/关注缓存走旧表，不需要等这个标记，所以升级不会挡住首屏内容。
  private static let cacheSchemaReady = TiebaMutex<Bool>(false)
  private static let log = Logger(subsystem: "com.tiebalite.app", category: "sqlite-migration")

  static var isCacheSchemaReady: Bool {
    cacheSchemaReady.withLock { $0 }
  }

  /// 已是最新版本时无需等后台迁移；open 路径只付一次 PRAGMA 点查。
  static func markCacheSchemaReadyIfCurrent(handle db: OpaquePointer) {
    guard let version = try? userVersion(db), version >= currentVersion else { return }
    cacheSchemaReady.withLock { $0 = true }
  }

  private static var mainDatabasePath: String {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("SQLite", isDirectory: true)
      .appendingPathComponent(mainDatabaseName)
      .path
  }

  /// 覆盖安装后的数据库升级入口：调用即返回，迁移在 utility 队列执行。
  /// 不把迁移放进 open()，避免首个 KV 读（登录态/关注列表）被 DDL/备份阻塞。
  static func startBackgroundMigration() {
    let shouldStart = migrationLaunchGate.withLock { started -> Bool in
      guard started == false else { return false }
      started = true
      return true
    }
    guard shouldStart else { return }
    Task.detached(priority: .utility) {
      // 与 KV 连接打开串行：先让 KV 预热（建库/建表/WAL/旧 MMKV 导入调度）走完
      // 同一个后台队列，再开迁移连接；避免两处同时 open 同一文件并在主线程同步
      // KV 点查时撞上迁移的 DDL/备份导致 busy_timeout 等待。
      await TiebaKvStore.prewarm()
      let path = mainDatabasePath
      // 重试上限仍是 3 次；间隔指数退避（250ms 起、翻倍、封顶 8s）并加 ±20% 抖动。
      // 抖动不是装饰：KV 连接与这条迁移连接打的是同一个库文件，固定间隔会让
      // "撞锁 → 同时重试 → 再次撞锁"变成共振，退避+抖动把两次尝试错开。
      // 取消检查放在每轮开头；sleep 用 `try await` 让 CancellationError 正常
      // 传播（以前是 `try?`，连取消一起吞掉，任务被取消后还会继续睡、继续开库）。
      var attempt = 0
      var delayMilliseconds = 250.0
      while attempt < 3 {
        if Task.isCancelled { return }
        do {
          // 迁移连接与关系表连接同档（耐久优先）：它要写 schema 与 user_version，
          // 不值得为省 fsync 冒"改了一半"的风险；也不在同步热路径上。
          let handle = try TiebaSQLiteCore.open(path: path, profile: .relational)
          defer { sqlite3_close_v2(handle) }
          sqlite3_busy_timeout(handle, 3000)
          _ = TiebaSQLiteCore.executeScript(handle, "PRAGMA journal_mode = WAL;")
          try migrateIfNeeded(handle: handle, path: path)
          cacheSchemaReady.withLock { $0 = true }
          log.notice("database schema ready at v\(currentVersion, privacy: .public)")
          return
        } catch {
          attempt += 1
          if attempt >= 3 {
            log.error("background schema migration failed after retries: \(error.localizedDescription, privacy: .public)")
            return
          }
          let jittered = delayMilliseconds * Double.random(in: 0.8...1.2)
          do {
            try await Task.sleep(for: .milliseconds(jittered))
          } catch {
            // 任务被取消：结束迁移重试，不吞掉取消信号继续下一轮。
            return
          }
          delayMilliseconds = min(delayMilliseconds * 2, 8000)
        }
      }
    }
  }

  static let visitHistoryColumns: [(name: String, definition: String)] = [
    ("type", "TEXT NOT NULL DEFAULT ''"),
    ("thread_id", "TEXT NOT NULL DEFAULT ''"),
    ("forum_id", "TEXT NOT NULL DEFAULT ''"),
    ("forum_name", "TEXT NOT NULL DEFAULT ''"),
    ("avatar", "TEXT NOT NULL DEFAULT ''"),
    ("title", "TEXT NOT NULL DEFAULT ''"),
    ("author_name", "TEXT NOT NULL DEFAULT ''"),
    ("author_portrait", "TEXT NOT NULL DEFAULT ''"),
    ("timestamp", "INTEGER NOT NULL DEFAULT 0"),
  ]

  static func migrateIfNeeded(handle db: OpaquePointer, path: String) throws {
    try migrationGate.withLock { _ in
      let fromVersion = try userVersion(db)
      guard fromVersion < currentVersion else { return }
      if try hasUserTables(db) {
        do {
          try backupBeforeMigration(db: db, path: path, fromVersion: fromVersion)
        } catch {
          log.error("database backup before migration failed: \(error.localizedDescription, privacy: .public)")
        }
      }

      if let failure = TiebaSQLiteCore.executeScript(db, "BEGIN IMMEDIATE;") {
        throw TiebaDatabaseMigrationError.failed(version: fromVersion, detail: failure)
      }
      var version = fromVersion
      do {
        while version < currentVersion {
          let next = version + 1
          try applyMigration(version: next, db: db)
          if let failure = TiebaSQLiteCore.executeScript(db, "PRAGMA user_version = \(next);") {
            throw TiebaDatabaseMigrationError.failed(version: next, detail: failure)
          }
          version = next
        }
        if let failure = TiebaSQLiteCore.executeScript(db, "COMMIT;") {
          throw TiebaDatabaseMigrationError.failed(version: currentVersion, detail: failure)
        }
        log.notice("database migrated from v\(fromVersion, privacy: .public) to v\(currentVersion, privacy: .public)")
      } catch {
        _ = TiebaSQLiteCore.executeScript(db, "ROLLBACK;")
        if let migrationError = error as? TiebaDatabaseMigrationError {
          throw migrationError
        }
        throw TiebaDatabaseMigrationError.failed(
          version: version + 1,
          detail: error.localizedDescription
        )
      }
    }
  }

  private static func applyMigration(version: Int, db: OpaquePointer) throws {
    switch version {
    case 1:
      try migrateBaseline(db)
    case 2:
      try migratePageCache(db)
    case 3:
      try migrateForumAvatarCache(db)
    default:
      throw TiebaDatabaseMigrationError.unknownVersion(version)
    }
  }

  private static func migrateBaseline(_ db: OpaquePointer) throws {
    let sql = """
      CREATE TABLE IF NOT EXISTS kv (
        key TEXT PRIMARY KEY NOT NULL,
        value TEXT NOT NULL
      );
      CREATE TABLE IF NOT EXISTS search_history (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        forum_id TEXT NOT NULL DEFAULT '',
        keyword TEXT NOT NULL,
        timestamp INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS idx_search_history_scope_time
        ON search_history(forum_id, timestamp DESC, id DESC);
      CREATE TABLE IF NOT EXISTS visit_history (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        type TEXT NOT NULL,
        thread_id TEXT NOT NULL DEFAULT '',
        forum_id TEXT NOT NULL DEFAULT '',
        forum_name TEXT NOT NULL DEFAULT '',
        avatar TEXT NOT NULL DEFAULT '',
        title TEXT NOT NULL DEFAULT '',
        author_name TEXT NOT NULL DEFAULT '',
        author_portrait TEXT NOT NULL DEFAULT '',
        timestamp INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS idx_visit_history_type_time
        ON visit_history(type, timestamp DESC, id DESC);
      """
    try execute(db, sql, version: 1)
    try ensureColumns(db, table: "visit_history", columns: visitHistoryColumns, version: 1)
  }

  private static func migratePageCache(_ db: OpaquePointer) throws {
    try execute(db, pageCacheSchema, version: 2)
  }

  private static func migrateForumAvatarCache(_ db: OpaquePointer) throws {
    let sql = """
      CREATE TABLE IF NOT EXISTS \(forumAvatarTable) (
        cache_key TEXT PRIMARY KEY NOT NULL,
        avatar TEXT NOT NULL,
        fetched_at INTEGER NOT NULL,
        last_access_at INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS idx_tieba_forum_avatar_access
        ON \(forumAvatarTable)(last_access_at DESC);
      """
    try execute(db, sql, version: 3)
  }

  private static func execute(_ db: OpaquePointer, _ sql: String, version: Int) throws {
    if let failure = TiebaSQLiteCore.executeScript(db, sql) {
      throw TiebaDatabaseMigrationError.failed(version: version, detail: failure)
    }
  }

  private static func ensureColumns(
    _ db: OpaquePointer,
    table: String,
    columns: [(name: String, definition: String)],
    version: Int
  ) throws {
    let existing = Set(try columnNames(db, table: table))
    for column in columns where existing.contains(column.name) == false {
      try execute(
        db,
        "ALTER TABLE \(table) ADD COLUMN \(column.name) \(column.definition);",
        version: version
      )
    }
  }

  private static func columnNames(_ db: OpaquePointer, table: String) throws -> [String] {
    guard let statement = TiebaSQLiteCore.prepare(db, "PRAGMA table_info(\(table));") else {
      throw TiebaDatabaseMigrationError.failed(version: currentVersion, detail: TiebaSQLiteCore.errorMessage(db))
    }
    defer { sqlite3_finalize(statement) }
    var names: [String] = []
    while true {
      let step = sqlite3_step(statement)
      if step == SQLITE_ROW {
        if let text = TiebaSQLiteCore.columnString(statement, 1) {
          names.append(text)
        }
      } else if step == SQLITE_DONE {
        return names
      } else {
        throw TiebaDatabaseMigrationError.failed(version: currentVersion, detail: TiebaSQLiteCore.errorMessage(db))
      }
    }
  }

  private static func userVersion(_ db: OpaquePointer) throws -> Int {
    guard let statement = TiebaSQLiteCore.prepare(db, "PRAGMA user_version;") else {
      throw TiebaDatabaseMigrationError.failed(version: 0, detail: TiebaSQLiteCore.errorMessage(db))
    }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else {
      throw TiebaDatabaseMigrationError.failed(version: 0, detail: TiebaSQLiteCore.errorMessage(db))
    }
    return Int(sqlite3_column_int64(statement, 0))
  }

  private static func hasUserTables(_ db: OpaquePointer) throws -> Bool {
    guard let statement = TiebaSQLiteCore.prepare(
      db,
      "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' LIMIT 1;"
    ) else {
      throw TiebaDatabaseMigrationError.failed(version: currentVersion, detail: TiebaSQLiteCore.errorMessage(db))
    }
    defer { sqlite3_finalize(statement) }
    return sqlite3_step(statement) == SQLITE_ROW
  }

  /// 用户显式“清除全部数据”时删除迁移备份（备份同样包含登录/历史等用户数据）。
  static func removeMigrationBackups(forDatabasePath path: String) {
    let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
      .appendingPathComponent("Backups", isDirectory: true)
    guard let files = try? FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: nil
    ) else { return }
    for file in files where file.lastPathComponent.hasPrefix("tiebalite-before-v") {
      try? FileManager.default.removeItem(at: file)
    }
  }

  private static func backupBeforeMigration(
    db: OpaquePointer,
    path: String,
    fromVersion: Int
  ) throws {
    let sourceURL = URL(fileURLWithPath: path)
    let backupDirectory = sourceURL.deletingLastPathComponent()
      .appendingPathComponent("Backups", isDirectory: true)
    try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
    let destinationURL = backupDirectory
      .appendingPathComponent("tiebalite-before-v\(currentVersion)-from-v\(fromVersion).db")
    if FileManager.default.fileExists(atPath: destinationURL.path) {
      try FileManager.default.removeItem(at: destinationURL)
    }

    var destination: OpaquePointer?
    // 安全审计 S4：迁移备份同样是整库明文副本（含登录态 KV），新文件按本设备
    // 首次解锁后可读写保护；目录已排除备份（见 markDatabaseDirectoryExcludedFromBackupIfNeeded）。
    let flags = SQLITE_OPEN_READWRITE
      | SQLITE_OPEN_CREATE
      | SQLITE_OPEN_FULLMUTEX
      | SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION
    guard sqlite3_open_v2(destinationURL.path, &destination, flags, nil) == SQLITE_OK,
          let destination else {
      if let destination { sqlite3_close_v2(destination) }
      throw TiebaDatabaseMigrationError.failed(
        version: fromVersion,
        detail: "backup open failed: \(TiebaSQLiteCore.errorMessage(db))"
      )
    }
    defer { sqlite3_close_v2(destination) }
    guard let backup = sqlite3_backup_init(destination, "main", db, "main") else {
      throw TiebaDatabaseMigrationError.failed(
        version: fromVersion,
        detail: "backup init failed: \(TiebaSQLiteCore.errorMessage(destination))"
      )
    }
    let step = sqlite3_backup_step(backup, -1)
    let finish = sqlite3_backup_finish(backup)
    guard step == SQLITE_DONE, finish == SQLITE_OK else {
      throw TiebaDatabaseMigrationError.failed(
        version: fromVersion,
        detail: "backup step=\(step) finish=\(finish)"
      )
    }
    log.notice(
      "database migration backup: \(destinationURL.lastPathComponent, privacy: .public)"
    )
  }
}

