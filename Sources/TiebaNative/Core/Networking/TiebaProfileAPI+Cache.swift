// 吧头像缓存（自 TiebaProfileAPI.swift 按职责拆出，行为不变）。

import Foundation
import SQLite3
import UIKit
import os


// MARK: - 吧头像缓存

/// 全站统一吧头像缓存：
/// - 读取走 tieba_forum_avatar_cache 主键点查（单行、毫秒级），不再在主线程解析
///   整张 forum_avatars_v1 JSON；
/// - warmUp() 在后台把旧版 KV（forum_avatars_v1）一次性迁入新表后删除旧键；
///   全仓已无旧 KV 读方，新数据只落 SQLite，不再每个 1s 窗口重写整张 JSON 镜像；
/// - 写路径单行 upsert + 500 条 LRU 截断；搜索补齐按滚动/前后台闸门限流。
final class TiebaForumAvatarCache: @unchecked Sendable {
  static let shared = TiebaForumAvatarCache()

  private static let diskKey = "forum_avatars_v1"
  private static let concurrency = 2
  private static let perForumDelayMs = 120
  private static let log = Logger(subsystem: "com.tiebalite.app", category: "forum-avatar-cache")
  private static let maxEntries = 500
  /// 每次 ensure 最多入队的搜索补齐条数：避免历史页一次几百个吧触发搜索风暴。
  /// 超出的条目本轮不占用 inflight，下次 ensure 调用仍可补齐。
  private static let maxBackfillPerRound = 24
  /// 跨 ensure 调用的在途/排队上限，避免重复触发把待探测队列无限堆高。
  private static let maxInflightBackfill = maxBackfillPerRound * 2
  private static let scrollWaitStepNs: UInt64 = 150_000_000
  private static let scrollWaitLimitNs: UInt64 = 3_000_000_000
  /// 全局限流：多个页面同时触发 ensure 时，跨任务仍最多 concurrency 路搜索。
  private static let backfillLimiter = BackfillLimiter(limit: concurrency)
  /// 空/失败查询的负缓存 TTL：避免主线程每次 cell 配置都重新排队查库/搜吧。
  private static let lookupNegativeTTL: TimeInterval = 120
  private static let searchNegativeTTL: TimeInterval = 300
  private static let searchFailureNegativeTTL: TimeInterval = 60

  private let lock = NSLock()
  /// B5：加载期间到达的等待方（挂起点）。旧实现是 DispatchGroup + 同步 wait()，
  /// 会在协作线程池上堵线程；现在只挂起 continuation，加载完成统一唤醒。
  private var loadWaiters: [CheckedContinuation<Void, Never>] = []
  private var memory: [String: String] = [:]
  private var negative: [String: TimeInterval] = [:]
  private var pendingLookup: Set<String> = []
  private var lookupScheduled = false
  private var inflight: Set<String> = []
  private var loading = false
  private var loaded = false
  private var warmupScheduled = false
  /// 清缓存代际：clearAll 递增，在途补查/搜索/加载在收尾时比对，防止清完又被旧结果写回。
  private var epoch = 0

  private init() {}

  /// 跨 ensure 任务的全局并发闸门（最多 concurrency 路同时搜索）。
  private final class BackfillLimiter: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
      self.limit = max(1, limit)
    }

    func acquire() async {
      let needsWait: Bool = lock.withLock {
        if active < limit {
          active += 1
          return false
        }
        return true
      }
      guard needsWait else { return }
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let granted: Bool = lock.withLock {
          if active < limit {
            active += 1
            return true
          }
          waiters.append(continuation)
          return false
        }
        if granted { continuation.resume() }
      }
    }

    func release() {
      let next: CheckedContinuation<Void, Never>? = lock.withLock {
        if waiters.isEmpty {
          active = max(0, active - 1)
          return nil
        }
        return waiters.removeFirst()
      }
      next?.resume()
    }
  }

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

    func remaining(of pending: [(key: String, name: String)]) -> [(key: String, name: String)] {
      lock.withLock {
        guard cursor < pending.count else { return [] }
        return Array(pending[cursor...])
      }
    }
  }

  private enum LegacyKVRead {
    case missing
    case unavailable
    case entries([String: String])
  }

  private enum BackfillProbeOutcome {
    case avatar(String)
    case empty
    case failed
    case cancelled
  }

  /// 启动预热：后台把旧 KV 一次性迁入新表（成功后删除旧键）并把最近 500 条读进内存。
  /// 首次 cell 的 cached(key:) 不触发整表解析；若预热未完成则排队后台补查。
  func warmUp() {
    let shouldSchedule = lock.withLock { () -> Bool in
      guard loaded == false, loading == false, warmupScheduled == false else { return false }
      warmupScheduled = true
      return true
    }
    guard shouldSchedule else { return }
    Task.detached(priority: .utility) { [weak self] in
      guard let self else { return }
      // 缓存 schema 迁移未完成时等待就绪（loadStoreIfNeeded 内部会等），
      // 失败/超时只重置 warmupScheduled，下次调用可重试。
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

  /// 主线程安全的内存读：只查内存，绝不在这里做同步 SQLite 查询。
  /// 未命中返回 "" 并排队一次后台批量补查（不阻塞当前渲染）；负缓存 TTL 内直接
  /// 返回 ""，避免空头像反复触发查询。
  func cached(key: String) -> String {
    let now = ProcessInfo.processInfo.systemUptime
    let result = lock.withLock { () -> (hit: String?, shouldFill: Bool) in
      if let hit = memory[key] { return (hit, false) }
      if isNegativeLocked(key, now: now) { return (nil, false) }
      return (nil, true)
    }
    if let hit = result.hit { return hit }
    if result.shouldFill {
      scheduleLookup(keys: [key])
    }
    return ""
  }

  /// 幂等补齐（已缓存/在途/负缓存 TTL 内跳过）；拉到新头像后在主线程回调 onUpdate。
  /// 仅在前台且列表未滚动时探测（滚动中最多等约 3s，后台直接结束本轮）；
  /// 单轮最多 `maxBackfillPerRound` 条，跨任务最多 `concurrency` 路并发搜索。
  func ensure(entries: [(key: String, name: String)], onUpdate: @escaping @MainActor () -> Void) {
    Task.detached(priority: .utility) { [weak self] in
      guard let self else { return }
      // 冷启动/深链直达时首屏数据返回可能早于 scene 进入 active（applicationState
      // 仍为 inactive）；旧实现直接 return，头像补齐被永久丢弃，页面只剩首字占位。
      // 等一会 active 再补齐，仍非前台才放弃。
      guard await Self.waitForApplicationActive() else { return }
      guard Self.hasUsableBackfillNetwork() else { return }
      await self.loadStoreIfNeeded()
      let now = ProcessInfo.processInfo.systemUptime
      let (pending, epoch): ([(key: String, name: String)], Int) = self.lock.withLock {
        var result: [(key: String, name: String)] = []
        for entry in entries where entry.name.isEmpty == false {
          if self.inflight.count >= Self.maxInflightBackfill { break }
          if self.memory[entry.key] != nil { continue }
          if self.isNegativeLocked(entry.key, now: now) { continue }
          guard self.inflight.contains(entry.key) == false else { continue }
          self.inflight.insert(entry.key)
          result.append(entry)
          if result.count >= Self.maxBackfillPerRound { break }
        }
        return (result, self.epoch)
      }
      guard pending.isEmpty == false else { return }
      let cursor = CursorBox()
      func worker() async {
        while true {
          guard await Self.backfillWindowOpen() else { return }
          guard let entry = cursor.next(of: pending) else { return }
          await Self.backfillLimiter.acquire()
          // 等并发许可期间可能开始滚动/切后台：不探测并释放该条 inflight。
          guard await Self.canProbeNow() else {
            Self.backfillLimiter.release()
            self.releaseInflight(key: entry.key, epoch: epoch)
            return
          }
          let outcome = await Self.probeForumAvatar(named: entry.name)
          Self.backfillLimiter.release()
          switch outcome {
          case .cancelled:
            self.releaseInflight(key: entry.key, epoch: epoch)
            return
          case .avatar(let avatar):
            if self.commit(
              key: entry.key, avatar: avatar, negativeTTL: Self.searchNegativeTTL, epoch: epoch
            ) {
              await MainActor.run { onUpdate() }
            }
          case .empty:
            _ = self.commit(
              key: entry.key, avatar: "", negativeTTL: Self.searchNegativeTTL, epoch: epoch
            )
          case .failed:
            _ = self.commit(
              key: entry.key, avatar: "", negativeTTL: Self.searchFailureNegativeTTL, epoch: epoch
            )
          }
          do {
            try await Task.sleep(nanoseconds: UInt64(Self.perForumDelayMs) * 1_000_000)
          } catch {
            return
          }
        }
      }
      await withTaskGroup(of: Void.self) { group in
        for _ in 0..<Self.concurrency { group.addTask { await worker() } }
      }
      // 滚动/后台/取消中断时，释放尚未开始探测的条目，下次 ensure 可重试。
      let leftover = cursor.remaining(of: pending)
      if leftover.isEmpty == false {
        self.lock.withLock {
          guard epoch == self.epoch else { return }
          for entry in leftover { self.inflight.remove(entry.key) }
        }
      }
    }
  }

  /// 拉起头像补齐；低电量模式/后台/蜂窝/热点/低数据模式一律跳过，避免为一屏空头像
  /// 在昂贵链路上触发搜索风暴，也避免后台空转耗电。用户主动打开页面的显式请求不走这里。
  private static func isApplicationActive() async -> Bool {
    await MainActor.run {
      UIApplication.shared.applicationState == .active
        && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }
  }

  /// 等待 App 真正前台（最多约 3s）：冷启动首屏返回时 applicationState 可能还是
  /// inactive，不能因此把补齐任务直接丢掉。
  private static func waitForApplicationActive(maxAttempts: Int = 30) async -> Bool {
    if await isApplicationActive() { return true }
    for _ in 0..<maxAttempts {
      if Task.isCancelled { return false }
      do {
        try await Task.sleep(nanoseconds: 100_000_000)
      } catch {
        return false
      }
      if await isApplicationActive() { return true }
    }
    return false
  }

  /// 补齐是投机网络任务：只在 Wi-Fi（非昂贵/非按流量计费）且非低数据模式时进行。
  private static func hasUsableBackfillNetwork() -> Bool {
    let snapshot = TiebaNetworkMonitor.shared.snapshot()
    return snapshot.isConnected && !snapshot.isExpensive && !snapshot.isConstrained
  }

  /// 前台且不在滚动/惯性中才允许发起补齐；滚动时短暂等待结束（最多约 3s）。
  private static func backfillWindowOpen() async -> Bool {
    guard Self.hasUsableBackfillNetwork(), await isApplicationActive() else { return false }
    var waited: UInt64 = 0
    while TiebaFeedScrollGate.shared.isScrolling {
      if Task.isCancelled || waited >= scrollWaitLimitNs { return false }
      do {
        try await Task.sleep(nanoseconds: scrollWaitStepNs)
      } catch {
        return false
      }
      waited += scrollWaitStepNs
      guard Self.hasUsableBackfillNetwork(), await isApplicationActive() else { return false }
    }
    guard Self.hasUsableBackfillNetwork() else { return false }
    return await isApplicationActive()
  }

  /// 不等待的即时判定（用于拿到并发许可后复核）。
  private static func canProbeNow() async -> Bool {
    if TiebaFeedScrollGate.shared.isScrolling { return false }
    guard Self.hasUsableBackfillNetwork() else { return false }
    return await isApplicationActive()
  }

  private static func probeForumAvatar(named name: String) async -> BackfillProbeOutcome {
    do {
      let hits = try await TiebaSearchAPI.forums(keyword: name)
      guard let hit = hits.first(where: { $0.name == name }) ?? hits.first else {
        return .empty
      }
      let avatar = hit.row.avatar
      return avatar.isEmpty ? .empty : .avatar(avatar)
    } catch {
      if Task.isCancelled || error is CancellationError { return .cancelled }
      return .failed
    }
  }

  private func releaseInflight(key: String, epoch: Int) {
    lock.withLock {
      guard epoch == self.epoch else { return }
      inflight.remove(key)
    }
  }

  private func isNegativeLocked(_ key: String, now: TimeInterval) -> Bool {
    guard let expiry = negative[key] else { return false }
    if expiry <= now {
      negative.removeValue(forKey: key)
      return false
    }
    return true
  }

  private func markNegativeLocked(_ key: String, ttl: TimeInterval, now: TimeInterval) {
    if negative.count >= Self.maxEntries * 2 {
      negative = negative.filter { $0.value > now }
      if negative.count >= Self.maxEntries * 2 {
        negative.removeAll(keepingCapacity: true)
      }
    }
    negative[key] = now + ttl
  }

  private func trimMemoryLocked() {
    if memory.count > Self.maxEntries {
      for oldKey in memory.keys.prefix(Self.maxEntries / 4) {
        memory.removeValue(forKey: oldKey)
      }
    }
  }

  /// 把若干 key 排队到一次后台补查：loadStoreIfNeeded 加载全表到内存；仍未命中
  /// 的 key 再用一条预编译语句批量点查 SQLite（不在主线程、不产生 N+1 同步调用）。
  private func scheduleLookup(keys: [String]) {
    let shouldSchedule = lock.withLock { () -> Bool in
      let now = ProcessInfo.processInfo.systemUptime
      for key in keys where !key.isEmpty {
        if memory[key] != nil { continue }
        if isNegativeLocked(key, now: now) { continue }
        // 缓存 schema 未就绪时补查会反复排队：给待查队列设上界，避免大列表滚动无限堆积。
        if pendingLookup.count >= Self.maxEntries * 2 { break }
        pendingLookup.insert(key)
      }
      guard pendingLookup.isEmpty == false, lookupScheduled == false else { return false }
      lookupScheduled = true
      return true
    }
    guard shouldSchedule else { return }
    Task.detached(priority: .utility) { [weak self] in
      guard let self else { return }
      await self.fillPendingLookups()
    }
  }

  private func fillPendingLookups() async {
    await loadStoreIfNeeded()
    guard TiebaDatabaseSchema.isCacheSchemaReady else {
      // schema 迁移尚未就绪：保留 pending keys，等下次 cached 命中时再排队重试。
      lock.withLock { lookupScheduled = false }
      return
    }
    let (keys, epoch): ([String], Int) = lock.withLock {
      let keys = Array(pendingLookup)
      pendingLookup.removeAll(keepingCapacity: true)
      lookupScheduled = false
      return (keys, self.epoch)
    }
    guard keys.isEmpty == false else { return }
    let now = ProcessInfo.processInfo.systemUptime
    let missing: [String] = lock.withLock {
      guard epoch == self.epoch else { return [] }
      return keys.filter { memory[$0] == nil && !isNegativeLocked($0, now: now) }
    }
    guard missing.isEmpty == false else { return }
    let found = await Self.lookupAvatarRows(keys: missing)
    let finishedAt = ProcessInfo.processInfo.systemUptime
    lock.withLock {
      guard epoch == self.epoch else { return }
      // 查询期间 ensure/commit 可能已写入更新的头像：不覆盖已有内存值，
      // 也不对已有内存值的 key 落负缓存。
      for (key, avatar) in found where memory[key] == nil {
        memory[key] = avatar
        negative.removeValue(forKey: key)
      }
      for key in missing where found[key] == nil && memory[key] == nil {
        markNegativeLocked(key, ttl: Self.lookupNegativeTTL, now: finishedAt)
      }
      trimMemoryLocked()
    }
  }

  private func commit(key: String, avatar: String, negativeTTL: TimeInterval, epoch: Int) -> Bool {
    var changed = false
    let now = ProcessInfo.processInfo.systemUptime
    lock.withLock {
      guard epoch == self.epoch else { return }
      inflight.remove(key)
      if avatar.isEmpty == false {
        negative.removeValue(forKey: key)
        if memory[key] != avatar {
          memory[key] = avatar
          trimMemoryLocked()
          changed = true
        }
      } else {
        // 空结果/失败同样做短 TTL 负缓存，避免同一空吧反复触发搜索。
        markNegativeLocked(key, ttl: negativeTTL, now: now)
      }
    }
    guard changed else { return false }
    Self.enqueueAvatarUpsert(key: key, avatar: avatar, epoch: epoch)
    return true
  }

  // MARK: - 后台加载 / 旧数据迁移

  /// 冷启动加载角色：第一个调用方真正加载，后来者挂起等待同一次加载。
  private enum LoadRole {
    case alreadyLoaded
    case loader
    case waiter
  }

  /// 缓存 schema 迁移在后台执行；未就绪时轮询等待（最多约 3s，可被取消），
  /// 不把未迁移的库当成“空缓存”永久标记 loaded；超时后 warmupScheduled 复位可重试。
  private func waitForCacheSchemaReady() async -> Bool {
    if TiebaDatabaseSchema.isCacheSchemaReady { return true }
    for _ in 0..<30 {
      if Task.isCancelled { return false }
      do {
        try await Task.sleep(nanoseconds: 100_000_000)
      } catch {
        return false
      }
      if TiebaDatabaseSchema.isCacheSchemaReady { return true }
    }
    return TiebaDatabaseSchema.isCacheSchemaReady
  }

  /// 首次全量加载（旧 KV → 新表迁移 + 最近 500 条读进内存）。
  ///
  /// B5：旧实现在 `Task.detached` 里同步 `loadGroup.wait()`，把 Swift 并发协作
  /// 线程池的线程堵死在别人的 DB 加载上（多路 ensure 同时到达时池子被占满，
  /// 无关的 awaited 任务一起挨饿）。现在只有 loader 在专用后台队列上跑同步 IO，
  /// 其余调用方挂起在 continuation 上、加载完成统一唤醒——协作线程只 await。
  private func loadStoreIfNeeded() async {
    if TiebaDatabaseSchema.isCacheSchemaReady == false {
      guard await waitForCacheSchemaReady() else { return }
    }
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
    let startEpoch: Int = lock.withLock { epoch }
    let legacy = Self.readLegacyKV()
    var tableMap = Self.readAllAvatarRows()
    var legacyConsumed = false
    var clearedByLegacy = false

    switch legacy {
    case .missing, .unavailable:
      break
    case .entries(let legacyMap):
      if legacyMap.isEmpty {
        // 旧版设置页「清除缓存」写入 {}：清一次表后删旧键，避免下次启动重复清空。
        if Self.clearAvatarTable() {
          tableMap = [:]
          legacyConsumed = true
          clearedByLegacy = true
        }
      } else {
        var missingFromTable: [(String, String)] = []
        for (key, avatar) in legacyMap where tableMap[key] == nil {
          tableMap[key] = avatar
          missingFromTable.append((key, avatar))
        }
        // 迁移写入合并成单个写事务；失败时保留旧 KV 键，下次启动重试。
        if missingFromTable.isEmpty || Self.upsertAvatarRows(missingFromTable) {
          legacyConsumed = true
        } else {
          tableMap = Self.readAllAvatarRows()
        }
      }
    }

    if tableMap.count > Self.maxEntries {
      Self.pruneAvatarTable()
      tableMap = Self.readAllAvatarRows()
    }

    var clearedDuringLoad = false
    let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
      clearedDuringLoad = startEpoch != epoch
      if clearedDuringLoad {
        // 加载期间被手动清缓存：旧表结果不得灌回内存。
        memory.removeAll(keepingCapacity: true)
      } else {
        memory = tableMap
        if clearedByLegacy { negative.removeAll(keepingCapacity: true) }
        for key in tableMap.keys {
          negative.removeValue(forKey: key)
        }
      }
      loaded = true
      loading = false
      let pending = loadWaiters
      loadWaiters = []
      return pending
    }
    for waiter in waiters { waiter.resume() }

    if clearedDuringLoad {
      // 旧 KV 迁移可能抢在清表之后落盘：再排一次清表，旧 KV 交给 clearAll 的清理任务。
      Self.enqueueClearAvatarTable()
      return
    }

    if legacyConsumed {
      do {
        try TiebaKvStore.shared.remove(key: Self.diskKey)
      } catch {
        Self.log.error(
          "avatar cache legacy KV cleanup failed: \(error.localizedDescription, privacy: .public)"
        )
      }
    }
    Self.pruneAvatarTable()
  }

  private static func readLegacyKV() -> LegacyKVRead {
    switch TiebaKvStore.shared.lookup(key: diskKey) {
    case .value(let raw):
      guard let data = raw.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { return .unavailable }
      if object.isEmpty { return .entries([:]) }
      var result: [String: String] = [:]
      for (key, value) in object {
        guard let entry = value as? [String: Any],
              let avatar = entry["avatar"] as? String,
              avatar.isEmpty == false
        else { continue }
        result[key] = avatar
      }
      return .entries(result)
    case .missing:
      return .missing
    case .unavailable:
      return .unavailable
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

  private static func lookupAvatarRows(keys: [String]) async -> [String: String] {
    guard keys.isEmpty == false, TiebaDatabaseSchema.isCacheSchemaReady else { return [:] }
    let sql = """
      SELECT cache_key, avatar
      FROM \(TiebaDatabaseSchema.forumAvatarTable)
      WHERE cache_key = ?1
      LIMIT 1;
      """
    let result = try? await TiebaSQLite.shared.readAsync(
      database: TiebaDatabaseSchema.mainDatabaseName
    ) { db -> [String: String] in
      guard let prepared = TiebaSQLiteCore.prepareCached(db, sql) else { return [:] }
      defer { prepared.recycle() }
      let statement = prepared.statement
      var found: [String: String] = [:]
      for key in keys {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        TiebaSQLiteCore.bind(statement, 1, key)
        guard sqlite3_step(statement) == SQLITE_ROW,
              let avatar = TiebaSQLiteCore.columnString(statement, 1),
              avatar.isEmpty == false
        else { continue }
        found[key] = avatar
      }
      return found
    }
    return result ?? [:]
  }

  private static func enqueueAvatarUpsert(key: String, avatar: String, epoch: Int) {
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
    let pruneSQL = Self.pruneAvatarSQL
    TiebaSQLite.shared.enqueue(database: TiebaDatabaseSchema.mainDatabaseName) { db in
      // 入队后、执行前可能已被 clearAll 清表（epoch 递增）：旧补查结果不得再写回。
      let isCurrent = shared.lock.withLock { shared.epoch == epoch }
      guard isCurrent else { return }
      guard let prepared = TiebaSQLiteCore.prepareCached(db, sql) else { return }
      defer { prepared.recycle() }
      let statement = prepared.statement
      TiebaSQLiteCore.bind(statement, 1, key)
      TiebaSQLiteCore.bind(statement, 2, avatar)
      sqlite3_bind_int64(statement, 3, Int64(now))
      sqlite3_bind_int64(statement, 4, Int64(now))
      _ = sqlite3_step(statement)
      // 旧 KV 镜像 persistNow 里的 500 条裁剪挪到同事务，避免表无限增长。
      if let prune = TiebaSQLiteCore.prepareCached(db, pruneSQL) {
        defer { prune.recycle() }
        _ = sqlite3_step(prune.statement)
      }
    }
  }

  /// 批量 upsert（调用方已在后台队列；整批一个事务）。返回是否成功落盘。
  @discardableResult
  private static func upsertAvatarRows(_ entries: [(String, String)]) -> Bool {
    guard TiebaDatabaseSchema.isCacheSchemaReady else { return false }
    guard entries.isEmpty == false else { return true }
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
    do {
      try TiebaSQLite.shared.transaction(database: TiebaDatabaseSchema.mainDatabaseName) { db in
        guard let prepared = TiebaSQLiteCore.prepareCached(db, sql) else { return }
        defer { prepared.recycle() }
        let statement = prepared.statement
        for (key, avatar) in entries where avatar.isEmpty == false {
          sqlite3_reset(statement)
          sqlite3_clear_bindings(statement)
          TiebaSQLiteCore.bind(statement, 1, key)
          TiebaSQLiteCore.bind(statement, 2, avatar)
          sqlite3_bind_int64(statement, 3, Int64(now))
          sqlite3_bind_int64(statement, 4, Int64(now))
          _ = sqlite3_step(statement)
        }
      }
      return true
    } catch {
      return false
    }
  }

  /// 手动清理缓存（设置页）：立即清空内存/负缓存，并在后台清 SQLite 表与旧 KV 键。
  /// 递增 epoch 让在途补查/搜索/加载的旧结果作废；清表排进同一串行 IO 队列，
  /// 保证排在此前已入队的 upsert 之后。
  static func clearAll() {
    let cache = shared
    cache.lock.withLock {
      cache.epoch &+= 1
      cache.loaded = true
      cache.memory.removeAll()
      cache.negative.removeAll()
      cache.pendingLookup.removeAll()
      cache.inflight.removeAll()
    }
    enqueueClearAvatarTable()
    Task.detached(priority: .utility) {
      try? TiebaKvStore.shared.remove(key: diskKey)
    }
  }

  /// 清空头像表（排进 ioQueue，与 enqueueAvatarUpsert 按入队顺序串行）。
  private static func enqueueClearAvatarTable() {
    let sql = "DELETE FROM \(TiebaDatabaseSchema.forumAvatarTable);"
    TiebaSQLite.shared.enqueue(database: TiebaDatabaseSchema.mainDatabaseName) { db in
      guard let prepared = TiebaSQLiteCore.prepareCached(db, sql) else { return }
      defer { prepared.recycle() }
      _ = sqlite3_step(prepared.statement)
    }
  }

  @discardableResult
  private static func clearAvatarTable() -> Bool {
    guard TiebaDatabaseSchema.isCacheSchemaReady else { return false }
    return (try? TiebaSQLite.shared.run(
      database: TiebaDatabaseSchema.mainDatabaseName,
      sql: "DELETE FROM \(TiebaDatabaseSchema.forumAvatarTable);",
      params: []
    )) != nil
  }

  private static var pruneAvatarSQL: String {
    """
    DELETE FROM \(TiebaDatabaseSchema.forumAvatarTable)
    WHERE cache_key NOT IN (
      SELECT cache_key
      FROM \(TiebaDatabaseSchema.forumAvatarTable)
      ORDER BY last_access_at DESC
      LIMIT \(maxEntries)
    );
    """
  }

  private static func pruneAvatarTable() {
    guard TiebaDatabaseSchema.isCacheSchemaReady else { return }
    _ = try? TiebaSQLite.shared.run(
      database: TiebaDatabaseSchema.mainDatabaseName,
      sql: pruneAvatarSQL,
      params: []
    )
  }
}

