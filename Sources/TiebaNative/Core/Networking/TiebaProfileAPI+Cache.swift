// 吧头像缓存（自 TiebaProfileAPI.swift 按职责拆出，行为不变）。

import Foundation
import SQLite3
import os


// MARK: - 吧头像缓存

/// 全站统一吧头像缓存：
/// - 读取走 tieba_forum_avatar_cache 主键点查（单行、毫秒级），不再在主线程解析
///   整张 forum_avatars_v1 JSON；
/// - warmUp() 在后台把旧 KV 全量迁入新表，并继续把新表镜像回旧 KV，保证
///   Settings/Home 等尚未改写的旧调用方仍能读到同一份数据；
/// - 写路径单行 upsert + 500 条 LRU 截断；旧 KV 镜像仍按 1s 合并窗口后台写。
final class TiebaForumAvatarCache: @unchecked Sendable {
  static let shared = TiebaForumAvatarCache()

  private static let diskKey = "forum_avatars_v1"
  private static let concurrency = 2
  private static let perForumDelayMs = 120
  private static let log = Logger(subsystem: "com.tiebalite.app", category: "forum-avatar-cache")
  private static let maxEntries = 500
  private static let persistInterval: TimeInterval = 1

  private let lock = NSLock()
  /// B5：加载期间到达的等待方（挂起点）。旧实现是 DispatchGroup + 同步 wait()，
  /// 会在协作线程池上堵线程；现在只挂起 continuation，加载完成统一唤醒。
  private var loadWaiters: [CheckedContinuation<Void, Never>] = []
  private var memory: [String: String] = [:]
  private var inflight: Set<String> = []
  private var loading = false
  private var loaded = false
  private var warmupScheduled = false
  private var lastPersistAt: TimeInterval = 0
  private var persistScheduled = false

  private init() {}

  private final class CursorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var cursor = 0

    func next(of pending: [(key: String, name: String)]) -> (key: String, name: String)? {
      lock.withLock {
        guard cursor < pending.count else { return nil }
        defer { cursor += 1 }
        return pending[cursor]
      }
    }
  }

  /// 启动预热：后台把旧 KV 迁入新表并把最近 500 条读进内存。
  /// 首次 cell 的 cached(key:) 不触发整表解析；若预热未完成只做单行表查询。
  func warmUp() {
    let shouldSchedule = lock.withLock { () -> Bool in
      guard loaded == false, loading == false, warmupScheduled == false else { return false }
      warmupScheduled = true
      return true
    }
    guard shouldSchedule else { return }
    Task.detached(priority: .utility) { [weak self] in
      guard let self else { return }
      await self.loadStoreIfNeeded()
      self.lock.withLock { self.warmupScheduled = false }
    }
  }

  static func key(forumId: String, forumName: String) -> String? {
    let id = forumId.trimmingCharacters(in: .whitespaces)
    if id.isEmpty == false, id != "0" { return id }
    let name = forumName.trimmingCharacters(in: .whitespaces)
    return name.isEmpty ? nil : "n:\(name)"
  }

  static func entries(
    from forums: [(forumId: String, forumName: String)]
  ) -> [(key: String, name: String)] {
    var seen = Set<String>()
    var pending: [(key: String, name: String)] = []
    for forum in forums {
      guard let key = key(forumId: forum.forumId, forumName: forum.forumName),
        forum.forumName.isEmpty == false,
        seen.insert(key).inserted
      else { continue }
      pending.append((key: key, name: forum.forumName))
    }
    return pending
  }

  func cached(key: String) -> String {
    if let hit = lock.withLock({ memory[key] }) { return hit }
    if let avatar = Self.lookupAvatarRow(key), avatar.isEmpty == false {
      lock.withLock { memory[key] = avatar }
      return avatar
    }
    warmUp()
    return ""
  }

  /// 幂等补齐（已缓存/在途跳过）；拉到新头像后在主线程回调 onUpdate。
  func ensure(entries: [(key: String, name: String)], onUpdate: @escaping @MainActor () -> Void) {
    Task.detached(priority: .utility) { [weak self] in
      guard let self else { return }
      await self.loadStoreIfNeeded()
      let pending: [(key: String, name: String)] = self.lock.withLock {
        var result: [(key: String, name: String)] = []
        for entry in entries where entry.name.isEmpty == false {
          guard self.memory[entry.key] == nil, self.inflight.contains(entry.key) == false else { continue }
          self.inflight.insert(entry.key)
          result.append(entry)
        }
        return result
      }
      guard pending.isEmpty == false else { return }
      let cursor = CursorBox()
      func worker() async {
        while let entry = cursor.next(of: pending) {
          var avatar = ""
          if let hits = try? await TiebaSearchAPI.forums(keyword: entry.name), hits.isEmpty == false {
            let hit = hits.first { $0.name == entry.name } ?? hits[0]
            avatar = TiebaSimpleRowParser.string(hit.row["avatar"]) ?? ""
          }
          if self.commit(key: entry.key, avatar: avatar) {
            await MainActor.run { onUpdate() }
          }
          try? await Task.sleep(nanoseconds: UInt64(Self.perForumDelayMs) * 1_000_000)
        }
      }
      await withTaskGroup(of: Void.self) { group in
        for _ in 0..<Self.concurrency { group.addTask { await worker() } }
      }
    }
  }

  private func commit(key: String, avatar: String) -> Bool {
    var changed = false
    lock.withLock {
      inflight.remove(key)
      if avatar.isEmpty == false, memory[key] != avatar {
        memory[key] = avatar
        if memory.count > Self.maxEntries {
          for oldKey in memory.keys.prefix(Self.maxEntries / 4) {
            memory.removeValue(forKey: oldKey)
          }
        }
        changed = true
      }
    }
    guard changed else { return false }
    Self.upsertAvatarRow(key: key, avatar: avatar)
    schedulePersist()
    return true
  }

  // MARK: - 后台加载 / 旧数据迁移

  /// 冷启动加载角色：第一个调用方真正加载，后来者挂起等待同一次加载。
  private enum LoadRole {
    case alreadyLoaded
    case loader
    case waiter
  }

  /// 首次全量加载（旧 KV → 新表迁移 + 最近 500 条读进内存）。
  ///
  /// B5：旧实现在 `Task.detached` 里同步 `loadGroup.wait()`，把 Swift 并发协作
  /// 线程池的线程堵死在别人的 DB 加载上（多路 ensure 同时到达时池子被占满，
  /// 无关的 awaited 任务一起挨饿）。现在只有 loader 在专用后台队列上跑同步 IO，
  /// 其余调用方挂起在 continuation 上、加载完成统一唤醒——协作线程只 await。
  private func loadStoreIfNeeded() async {
    let role: LoadRole = lock.withLock {
      if loaded { return .alreadyLoaded }
      if loading { return .waiter }
      loading = true
      return .loader
    }
    switch role {
    case .alreadyLoaded:
      return
    case .loader:
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        // 同步 IO 放专用后台队列；调用方只挂起等待，不占协作线程。
        DispatchQueue.global(qos: .utility).async { [weak self] in
          self?.performLoadAndFinish()
          continuation.resume()
        }
      }
    case .waiter:
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        // 先复查再挂队（loader 可能刚好收尾），避免丢唤醒。
        let finished = lock.withLock { () -> Bool in
          if loaded { return true }
          loadWaiters.append(continuation)
          return false
        }
        if finished { continuation.resume() }
      }
    }
  }

  /// 加载主体：只在 loadStoreIfNeeded 的 loader 分支、专用后台队列上执行一次。
  private func performLoadAndFinish() {
    let legacy = Self.readLegacyKV()
    var tableMap = Self.readAllAvatarRows()
    var needsMirror = legacy != tableMap

    if let legacy {
      if legacy.isEmpty {
        Self.clearAvatarTable()
        tableMap = [:]
        needsMirror = false
      } else {
        var missingFromTable: [(String, String)] = []
        for (key, avatar) in legacy where tableMap[key] == nil {
          tableMap[key] = avatar
          missingFromTable.append((key, avatar))
        }
        for entry in missingFromTable {
          Self.upsertAvatarRow(key: entry.0, avatar: entry.1)
        }
        needsMirror = legacy != tableMap
      }
    }

    if tableMap.count > Self.maxEntries {
      Self.pruneAvatarTable()
      tableMap = Self.readAllAvatarRows()
    }

    let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
      memory = tableMap
      loaded = true
      loading = false
      let pending = loadWaiters
      loadWaiters = []
      return pending
    }
    for waiter in waiters { waiter.resume() }

    if needsMirror {
      persistNow()
    }
    Self.pruneAvatarTable()
  }

  private static func readLegacyKV() -> [String: String]? {
    switch TiebaKvStore.shared.lookup(key: diskKey) {
    case .value(let raw):
      guard let data = raw.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { return nil }
      if object.isEmpty { return [:] }
      var result: [String: String] = [:]
      for (key, value) in object {
        guard let entry = value as? [String: Any],
              let avatar = entry["avatar"] as? String,
              avatar.isEmpty == false
        else { continue }
        result[key] = avatar
      }
      return result
    case .missing, .unavailable:
      return nil
    }
  }

  private static func readAllAvatarRows() -> [String: String] {
    guard TiebaDatabaseSchema.isCacheSchemaReady else { return [:] }
    let sql = """
      SELECT cache_key, avatar
      FROM \(TiebaDatabaseSchema.forumAvatarTable)
      ORDER BY last_access_at DESC
      LIMIT \(maxEntries);
      """
    guard let rows = try? TiebaSQLite.shared.query(
      database: TiebaDatabaseSchema.mainDatabaseName,
      sql: sql,
      params: []
    ) else { return [:] }
    var result: [String: String] = [:]
    for row in rows {
      guard let key = row["cache_key"] as? String,
            let avatar = row["avatar"] as? String,
            avatar.isEmpty == false
      else { continue }
      result[key] = avatar
    }
    return result
  }

  private static func lookupAvatarRow(_ key: String) -> String? {
    guard TiebaDatabaseSchema.isCacheSchemaReady else { return nil }
    let sql = """
      SELECT avatar
      FROM \(TiebaDatabaseSchema.forumAvatarTable)
      WHERE cache_key = ?1
      LIMIT 1;
      """
    guard let row = try? TiebaSQLite.shared.queryFirst(
      database: TiebaDatabaseSchema.mainDatabaseName,
      sql: sql,
      params: [["v": key]]
    ) else { return nil }
    return row["avatar"] as? String
  }

  private static func upsertAvatarRow(key: String, avatar: String) {
    guard TiebaDatabaseSchema.isCacheSchemaReady, avatar.isEmpty == false else { return }
    let now = Int(Date().timeIntervalSince1970 * 1000)
    let sql = """
      INSERT INTO \(TiebaDatabaseSchema.forumAvatarTable)
        (cache_key, avatar, fetched_at, last_access_at)
      VALUES (?1, ?2, ?3, ?4)
      ON CONFLICT(cache_key) DO UPDATE SET
        avatar = excluded.avatar,
        fetched_at = excluded.fetched_at,
        last_access_at = excluded.last_access_at;
      """
    _ = try? TiebaSQLite.shared.run(
      database: TiebaDatabaseSchema.mainDatabaseName,
      sql: sql,
      params: [["v": key], ["v": avatar], ["v": now], ["v": now]]
    )
  }

  private static func clearAvatarTable() {
    guard TiebaDatabaseSchema.isCacheSchemaReady else { return }
    _ = try? TiebaSQLite.shared.run(
      database: TiebaDatabaseSchema.mainDatabaseName,
      sql: "DELETE FROM \(TiebaDatabaseSchema.forumAvatarTable);",
      params: []
    )
  }

  private static func pruneAvatarTable() {
    guard TiebaDatabaseSchema.isCacheSchemaReady else { return }
    let sql = """
      DELETE FROM \(TiebaDatabaseSchema.forumAvatarTable)
      WHERE cache_key NOT IN (
        SELECT cache_key
        FROM \(TiebaDatabaseSchema.forumAvatarTable)
        ORDER BY last_access_at DESC
        LIMIT \(maxEntries)
      );
      """
    _ = try? TiebaSQLite.shared.run(
      database: TiebaDatabaseSchema.mainDatabaseName,
      sql: sql,
      params: []
    )
  }

  // MARK: - 旧 KV 镜像（兼容 Home / Settings 的直接读写）

  private func schedulePersist() {
    let now = ProcessInfo.processInfo.systemUptime
    var delay: TimeInterval = 0
    lock.lock()
    if persistScheduled {
      lock.unlock()
      return
    }
    if now - lastPersistAt < Self.persistInterval {
      delay = Self.persistInterval - (now - lastPersistAt)
    }
    persistScheduled = true
    lock.unlock()

    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self] in
      self?.persistNow()
    }
  }

  private func persistNow() {
    let payload = lock.withLock { () -> [String: Any] in
      memory.mapValues { avatar in
        ["avatar": avatar, "ts": Int(Date().timeIntervalSince1970 * 1000)] as [String: Any]
      }
    }
    guard let data = try? JSONSerialization.data(withJSONObject: payload),
          let text = String(data: data, encoding: .utf8)
    else { return }
    do {
      try TiebaKvStore.shared.set(key: Self.diskKey, value: text)
    } catch {
      Self.log.error("avatar cache legacy mirror write failed: \(error.localizedDescription, privacy: .public)")
    }
    Self.pruneAvatarTable()
    lock.lock()
    lastPersistAt = ProcessInfo.processInfo.systemUptime
    persistScheduled = false
    lock.unlock()
  }
}

