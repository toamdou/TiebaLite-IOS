// 页面级持久缓存：动态页/吧页/帖子页/用户资料共用一张带索引的 SQLite 表。
//
// 设计取舍：
// - 三层：L1 内存 LRU（命中不进库、不跨线程 await）→ L2 SQLite 单页点查
//   （异步：走 TiebaSQLite 的串行 IO 队列，主线程只 await）→ 调用方在
//   Task.detached 上反序列化。
// - 只存“网络原始 Data”或调用方已归一化的 JSON Data，不把页面模型塞进全局
//   字典。
// - cache_key 是主键，单页点查；page_key/account_key/fetched_at 与
//   account_key/kind/last_access_at 各有索引，不做全表扫描。
// - accountKey 来自当前登录 uid（空账号 = anon），避免切号串缓存。
// - TTL 分 fresh / maxStale 两档；调用方可先拿 stale 立即渲染，再后台刷新。
// - 容量按 tieba_page_cache.byte_count 汇总，超出 32MB 时后台按 last_access_at
//   淘汰；淘汰不阻塞保存调用方。
// - 写路径不再同步 SQLite：L1 同步写内存，L2 通过 `TiebaSQLite.pageCache.enqueue`
//   排进串行 IO 队列（按调用顺序执行）。主线程上没有任何 SQLite 调用。
import Foundation
import SQLite3
#if DEBUG
import os
private let tiebaPageCacheLog = Logger(subsystem: "com.tiebalite.app", category: "page-cache")
#endif

enum TiebaPageCacheKind: String, Sendable {
  case feed
  case forum
  case thread
  case user

  /// 网络刷新后可直接信任的时间窗。
  var freshTTL: TimeInterval {
    switch self {
    case .feed: return 30 * 60
    case .forum: return 2 * 60
    case .thread: return 90
    case .user: return 10 * 60
    }
  }

  /// 网络失败/首屏 seed 时仍可展示的上限；超过即视为无缓存。
  var maxStale: TimeInterval {
    switch self {
    case .feed, .forum, .user: return 24 * 60 * 60
    // 帖子页内容变得快（热帖几分钟就翻几层），旧页拿出来读反而误导；
    // 6 小时足够覆盖"当天回头再看一眼"，又不会长期占着缓存表。
    case .thread: return 6 * 60 * 60
    }
  }
}

struct TiebaPageCacheScope: Hashable, Sendable {
  let kind: TiebaPageCacheKind
  let accountKey: String
  let pageKey: String

  var storageKey: String {
    "\(kind.rawValue)\u{1F}\(accountKey)\u{1F}\(pageKey)"
  }
}

struct TiebaPageCacheEntry: Sendable {
  let payload: Data
  let fetchedAt: Int64
  let expiresAt: Int64
  let lastAccessAt: Int64
  /// 轻量内容摘要（FNV-1a 64）：写入/读盘构造 entry 时算一次，L1 命中与 LRU 刷新
  /// 直接沿用，不再每次派生缓存查询都重扫整份 payload。只用于内容版本区分，
  /// 不做安全用途；与 payload.count + scope 身份一起消解碰撞。
  let contentToken: UInt64

  init(
    payload: Data,
    fetchedAt: Int64,
    expiresAt: Int64,
    lastAccessAt: Int64,
    contentToken: UInt64? = nil
  ) {
    self.payload = payload
    self.fetchedAt = fetchedAt
    self.expiresAt = expiresAt
    self.lastAccessAt = lastAccessAt
    self.contentToken = contentToken ?? TiebaPageCache.contentToken(for: payload)
  }

  func isFresh(at milliseconds: Int64 = TiebaPageCache.nowMilliseconds()) -> Bool {
    milliseconds <= expiresAt
  }
}

final class TiebaPageCache: @unchecked Sendable {
  static let shared = TiebaPageCache()

  private static let maxBytes = 32 * 1024 * 1024
  private static let targetBytesAfterPrune = 28 * 1024 * 1024
  private static let pruneInterval: TimeInterval = 60


  private let revalidatingScopes = TiebaMutex<Set<String>>([])
  private let pruneState = TiebaMutex<(scheduled: Bool, lastPruneAt: TimeInterval)>((false, 0))

  // MARK: - L1 内存缓存（perf.txt: 页面缓存）

  /// L1：有界内存 LRU（16–24 条 payload 的原始 Data）。命中不进 SQLite、
  /// 不跨线程 await，主线程从 `load` 返回就是内存拷贝（<1ms）。SQLite 降为 L2。
  /// `entries` 存值、`order` 记录 LRU（尾部最新）；容量同时按条数与字节数约束：
  /// 条数上限防碎片，字节上限防"一页超大 payload 把其余热页挤光"——超过单条
  /// 上限的 payload 不进 L1，只走 L2。
  private struct MemoryState {
    var entries: [String: TiebaPageCacheEntry] = [:]
    var order: [String] = []
    var bytes = 0
    /// L1 代际：清空/删除时 +1。异步读回填前比对，避免"请求发出后缓存被清，
    /// 旧 payload 又被回填进 L1"。
    var generation = 0
  }

  private static let memoryCapacity = 36
  private static var memoryByteCapacity: Int { TiebaPerformanceCenter.currentSnapshot().budget.rawPageCacheBytes }
  private static let memoryMaxEntryBytes = 2 * 1024 * 1024
  private let memory = TiebaMutex<MemoryState>(MemoryState())

  /// SWR 回源完成通知：过期缓存先返回后，后台刷新成功会发这条通知。
  /// 调用方可按 (kind, pageKey) 过滤后局部刷新；不订阅也不影响旧值可用性。
  static let didRevalidateNotification = Notification.Name("TiebaPageCacheDidRevalidate")
  static let revalidatedKindKey = "kind"
  static let revalidatedPageKeyKey = "pageKey"

  /// 回源成功后的**统一广播口**：主线程投递（消费方可以直接改 UI），userInfo 带 kind/pageKey。
  ///
  /// 调用约定：只在「回源 payload 与旧缓存确有变化」时调（由回源方比较字节后决定，见
  /// TiebaThreadAPI / TiebaForumFeedAPI 的 scheduleRevalidate）。消费方按
  /// (kind, pageKey) + 自己的 generation 过滤，做**增量 diff**：原地更新已有 item 的数据
  /// 或局部 reload，**不得**重建列表/重新显示骨架，否则用户会看到列表闪跳。
  static func postDidRevalidate(scope: TiebaPageCacheScope) {
    if Thread.isMainThread {
      NotificationCenter.default.post(
        name: didRevalidateNotification,
        object: nil,
        userInfo: [
          revalidatedKindKey: scope.kind.rawValue,
          revalidatedPageKeyKey: scope.pageKey,
        ]
      )
    } else {
      DispatchQueue.main.async {
        NotificationCenter.default.post(
          name: didRevalidateNotification,
          object: nil,
          userInfo: [
            revalidatedKindKey: scope.kind.rawValue,
            revalidatedPageKeyKey: scope.pageKey,
          ]
        )
      }
    }
  }

  private init() {
    // 首次访问本单例时做一次后台预算检查，用于覆盖“上次退出前已超预算、
    // 这次还没发生新写入”的场景。走统一的 schedulePrune：登记 scheduled 与
    // lastPruneAt，避免与窗口期内的写入路径重复触发 prune。
    schedulePrune()
  }

  static func nowMilliseconds() -> Int64 {
    Int64(Date().timeIntervalSince1970 * 1000)
  }

  static func currentAccountKey() -> String {
    let uid = TiebaBackgroundSnapshot.shared.uid.trimmingCharacters(in: .whitespacesAndNewlines)
    return uid.isEmpty ? "anon" : uid
  }

  static func scope(kind: TiebaPageCacheKind, pageKey: String) -> TiebaPageCacheScope {
    TiebaPageCacheScope(
      kind: kind,
      accountKey: currentAccountKey(),
      pageKey: pageKey
    )
  }

  /// 异步读/写回来时账号可能已切换；page cache 只能使用发起时同一账号的数据。
  static func isScopeCurrent(_ scope: TiebaPageCacheScope) -> Bool {
    currentAccountKey() == scope.accountKey
  }

  /// 只有传输层/服务端 5xx/响应损坏才回退旧缓存；取消与业务错误必须原样上抛，
  /// 不能让用户点了取消或登录过期后看到一份旧页面当成成功。
  static func shouldFallbackToCache(_ error: Error) -> Bool {
    if error is CancellationError { return false }
    if let error = error as? TiebaClientError {
      switch error {
      case .httpStatus(let status): return status >= 500
      case .invalidResponse: return true
      case .cancelled, .invalidUrl, .invalidMultipart, .disallowedHost: return false
      }
    }
    if let error = error as? TiebaForumAPIError {
      switch error {
      case .http(let status): return status >= 500
      case .invalidResponse: return true
      case .api, .invalidURL: return false
      }
    }
    if let error = error as? URLError {
      switch error.code {
      case .timedOut, .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet,
        .dnsLookupFailed, .cannotFindHost, .secureConnectionFailed, .dataNotAllowed,
        .internationalRoamingOff, .callIsActive:
        return true
      default:
        return false
      }
    }
    return false
  }

  /// 后台 revalidate 单飞：同一 scope 同一时刻只起一条刷新任务。
  func beginRevalidation(scope: TiebaPageCacheScope) -> Bool {
    revalidatingScopes.withLock { scopes in
      if scopes.count > 256 {
        scopes.removeAll(keepingCapacity: true)
      }
      return scopes.insert(scope.storageKey).inserted
    }
  }

  func endRevalidation(scope: TiebaPageCacheScope) {
    _ = revalidatingScopes.withLock { $0.remove(scope.storageKey) }
  }

  func load(
    scope: TiebaPageCacheScope,
    maxStale: TimeInterval,
    touch: Bool = true
  ) async -> TiebaPageCacheEntry? {
    TiebaLoadTrace.current?.mark("cacheLookup")
    // L1 命中直接返回（已解码 payload 的内存副本，不需要 await 磁盘）。
    // 命中记一次 L2 的 last_access_at（≤1 次/分钟/页），否则长期只读 L1 的热页
    // 在 L2 里会显得很旧，被预算淘汰时先删掉。写操作同样只是排队，不阻塞。
    if let memoryHit = memoryLoad(scope: scope, maxStale: maxStale) {
      if touch, Self.nowMilliseconds() - memoryHit.lastAccessAt > 60_000 {
        enqueueTouch(scope: scope)
      }
      TiebaLoadTrace.current?.mark("cacheHit", fields: ["tier": "memory"])
      return memoryHit
    }
    // L2：点查走 TiebaSQLite 的异步入口（串行 IO 队列），主线程只 await。
    // 库打开/建表失败按 miss 处理——缓存坏了不能影响页面加载。
    let started = DispatchTime.now().uptimeNanoseconds
    let generation = memory.withLock { $0.generation }
    let read: DiskRead?
    do {
      read = try await TiebaSQLite.pageCache.readAsync { db in
        Self.readEntryLocked(db, scope: scope, maxStale: maxStale)
      }
    } catch {
      read = nil
    }
    if let read {
      TiebaLoadTrace.current?.mark("cacheHit", fields: ["tier": "disk"])
      // 回填 L1：下次同一页直接内存命中（清缓存/删除期间不回填，见代际）。
      storeMemory(scope: scope, entry: read.entry, generation: generation)
      // LRU touch 最多 60s 一次；排进串行队列，不在读路径上等写事务。
      if touch, read.needsTouch {
        enqueueTouch(scope: scope)
      }
    } else {
      TiebaLoadTrace.current?.mark("cacheMiss")
    }
#if DEBUG
    let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
    tiebaPageCacheLog.debug(
      "page cache \(read == nil ? "miss" : "hit", privacy: .public) kind=\(scope.kind.rawValue, privacy: .public) ms=\(elapsedMs, privacy: .public)"
    )
#endif
    return read?.entry
  }

  func store(
    scope: TiebaPageCacheScope,
    payload: Data,
    ttl: TimeInterval
  ) {
    store(
      scope: scope,
      payload: payload,
      ttl: ttl,
      contentToken: Self.contentToken(for: payload)
    )
  }

  /// 写入已算好内容摘要的 payload：与 `store(scope:payload:ttl:)` 同语义，返回
  /// 该 token，供网络成功路径复用为 decoded L1 / in-flight 身份而不重复扫描。
  @discardableResult
  func store(
    scope: TiebaPageCacheScope,
    payload: Data,
    ttl: TimeInterval,
    contentToken: UInt64
  ) -> UInt64 {
    guard payload.isEmpty == false, payload.count <= Self.maxBytes else { return contentToken }
    // L1 同步写内存（纯内存，无 I/O）；L2 排进串行队列异步落盘，主线程不等。
    storeMemory(
      scope: scope,
      entry: Self.makeEntry(payload: payload, ttl: ttl, contentToken: contentToken)
    )
    enqueueStore(scope: scope, payload: payload, ttl: ttl)
    return contentToken
  }

  /// FNV-1a 64 content token for a freshly fetched payload. Callers that decode a
  /// payload can compute/pass this once and reuse it for both raw cache storage and
  /// decoded L1 identity, avoiding a second full-payload scan.
  static func contentToken(for payload: Data) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    payload.withUnsafeBytes { raw in
      for byte in raw {
        hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
      }
    }
    return hash
  }

  private static func makeEntry(
    payload: Data,
    ttl: TimeInterval,
    contentToken: UInt64
  ) -> TiebaPageCacheEntry {
    let now = nowMilliseconds()
    return TiebaPageCacheEntry(
      payload: payload,
      fetchedAt: now,
      expiresAt: now + Int64(max(ttl, 1) * 1000),
      lastAccessAt: now,
      contentToken: contentToken
    )
  }

  /// L2 落盘：排进串行 IO 队列（按调用顺序执行），调用方不等结果。
  /// 失败等价于一次缓存 miss，不影响业务正确性（enqueue 内部只 DEBUG 记日志）。
  private func enqueueStore(scope: TiebaPageCacheScope, payload: Data, ttl: TimeInterval) {
    guard payload.isEmpty == false, payload.count <= Self.maxBytes else { return }
    let now = Self.nowMilliseconds()
    let expiresAt = now + Int64(max(ttl, 1) * 1000)
    let byteCount = Int64(payload.count + scope.storageKey.utf8.count + 64)
    TiebaSQLite.pageCache.enqueue { db in
      let sql = """
        INSERT INTO \(TiebaDatabaseSchema.pageCacheTable)
          (cache_key, kind, account_key, page_key, payload, fetched_at, expires_at, last_access_at, byte_count)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)
        ON CONFLICT(cache_key) DO UPDATE SET
          kind = excluded.kind,
          account_key = excluded.account_key,
          page_key = excluded.page_key,
          payload = excluded.payload,
          fetched_at = excluded.fetched_at,
          expires_at = excluded.expires_at,
          last_access_at = excluded.last_access_at,
          byte_count = excluded.byte_count;
        """
      guard let prepared = TiebaSQLiteCore.prepareCached(db, sql) else {
        throw TiebaSQLiteError.statementFailed(TiebaSQLiteCore.errorMessage(db))
      }
      defer { prepared.recycle() }
      let statement = prepared.statement
      TiebaSQLiteCore.bind(statement, 1, scope.storageKey)
      TiebaSQLiteCore.bind(statement, 2, scope.kind.rawValue)
      TiebaSQLiteCore.bind(statement, 3, scope.accountKey)
      TiebaSQLiteCore.bind(statement, 4, scope.pageKey)
      payload.withUnsafeBytes { raw in
        _ = sqlite3_bind_blob(
          statement,
          5,
          raw.baseAddress,
          Int32(raw.count),
          TiebaSQLiteCore.transient()
        )
      }
      sqlite3_bind_int64(statement, 6, now)
      sqlite3_bind_int64(statement, 7, expiresAt)
      sqlite3_bind_int64(statement, 8, now)
      sqlite3_bind_int64(statement, 9, byteCount)
      guard sqlite3_step(statement) == SQLITE_DONE else {
        throw TiebaSQLiteError.statementFailed(TiebaSQLiteCore.errorMessage(db))
      }
    }
    schedulePrune()
  }

  /// LRU touch：命中后最多 60s 记一次访问时间（窗口淘汰用），排队异步执行。
  private func enqueueTouch(scope: TiebaPageCacheScope) {
    let now = Self.nowMilliseconds()
    TiebaSQLite.pageCache.enqueue { db in
      let sql = "UPDATE \(TiebaDatabaseSchema.pageCacheTable) SET last_access_at = ?1 WHERE cache_key = ?2;"
      guard let prepared = TiebaSQLiteCore.prepareCached(db, sql) else {
        throw TiebaSQLiteError.statementFailed(TiebaSQLiteCore.errorMessage(db))
      }
      defer { prepared.recycle() }
      let statement = prepared.statement
      sqlite3_bind_int64(statement, 1, now)
      TiebaSQLiteCore.bind(statement, 2, scope.storageKey)
      guard sqlite3_step(statement) == SQLITE_DONE else {
        throw TiebaSQLiteError.statementFailed(TiebaSQLiteCore.errorMessage(db))
      }
    }
  }

  func storeInBackground(
    scope: TiebaPageCacheScope,
    payload: Data,
    ttl: TimeInterval
  ) {
    // 与 store 同语义：L1 同步、L2 异步。保留独立入口表达"调用方在后台"的意图。
    store(scope: scope, payload: payload, ttl: ttl)
  }

  @discardableResult
  func storeInBackground(
    scope: TiebaPageCacheScope,
    payload: Data,
    ttl: TimeInterval,
    contentToken: UInt64
  ) -> UInt64 {
    store(
      scope: scope,
      payload: payload,
      ttl: ttl,
      contentToken: contentToken
    )
  }

  func remove(scope: TiebaPageCacheScope) {
    removeMemory(scope: scope)
    TiebaSQLite.pageCache.enqueue { db in
      let sql = "DELETE FROM \(TiebaDatabaseSchema.pageCacheTable) WHERE cache_key = ?1;"
      guard let prepared = TiebaSQLiteCore.prepareCached(db, sql) else {
        throw TiebaSQLiteError.statementFailed(TiebaSQLiteCore.errorMessage(db))
      }
      defer { prepared.recycle() }
      let statement = prepared.statement
      TiebaSQLiteCore.bind(statement, 1, scope.storageKey)
      guard sqlite3_step(statement) == SQLITE_DONE else {
        throw TiebaSQLiteError.statementFailed(TiebaSQLiteCore.errorMessage(db))
      }
    }
  }

  /// L1 代际：清空/删除时 +1。异步读回填前比对，避免"请求发出后缓存被清，
  /// 旧 payload 又被回填进 L1"；调用方（如 ThreadAPI 的已解码 L1）也用它
  /// 判断是否需要丢弃自己的派生缓存。
  var memoryGeneration: Int {
    memory.withLock { $0.generation }
  }

  /// 内存告警时只清 L1（SQLite 页缓存由系统在 Caches 目录回收时处理）。
  func clearMemoryCache() {
    memory.withLock { state in
      state.entries.removeAll(keepingCapacity: true)
      state.order.removeAll(keepingCapacity: true)
      state.bytes = 0
      // 代际 +1：在飞的读请求不许把刚清掉的 payload 回填。
      state.generation += 1
    }
    TiebaThreadAPI.purgeDecodedPages()
  }

  /// 全清：L1 + L2。页面缓存库在 Caches 目录、与主库物理隔离，
  /// `TiebaKvStore.clear(prefix: nil)` 清主库的 tieba_page_cache 表清不到它，
  /// "清除全部数据"由本方法统一兜住。
  func clearDiskCache() {
    clearMemoryCache()
    TiebaSQLite.pageCache.enqueue { db in
      let sql = "DELETE FROM \(TiebaDatabaseSchema.pageCacheTable);"
      guard let prepared = TiebaSQLiteCore.prepareCached(db, sql) else {
        throw TiebaSQLiteError.statementFailed(TiebaSQLiteCore.errorMessage(db))
      }
      defer { prepared.recycle() }
      let statement = prepared.statement
      guard sqlite3_step(statement) == SQLITE_DONE else {
        throw TiebaSQLiteError.statementFailed(TiebaSQLiteCore.errorMessage(db))
      }
    }
  }

  private func memoryLoad(
    scope: TiebaPageCacheScope,
    maxStale: TimeInterval
  ) -> TiebaPageCacheEntry? {
    memory.withLock { state -> TiebaPageCacheEntry? in
      guard let entry = state.entries[scope.storageKey] else { return nil }
      let now = Self.nowMilliseconds()
      let age = now - entry.fetchedAt
      guard age >= -5_000, age <= Int64(maxStale * 1000) else {
        Self.removeMemoryLocked(&state, key: scope.storageKey)
        return nil
      }
      // 记下"上次访问"用于节流 L2 补记（返回的 entry 保持旧值，调用方据此判断）；
      // 命中即刷新 L1 内的值，同一页一分钟内不会重复排队 touch。
      let refreshed = TiebaPageCacheEntry(
        payload: entry.payload,
        fetchedAt: entry.fetchedAt,
        expiresAt: entry.expiresAt,
        lastAccessAt: now,
        contentToken: entry.contentToken
      )
      state.entries[scope.storageKey] = refreshed
      state.order.removeAll { $0 == scope.storageKey }
      state.order.append(scope.storageKey)
      return entry
    }
  }

  private func storeMemory(scope: TiebaPageCacheScope, entry: TiebaPageCacheEntry) {
    guard entry.payload.count <= Self.memoryMaxEntryBytes else { return }
    memory.withLock { state in
      Self.insertMemoryLocked(&state, scope: scope, entry: entry)
    }
  }

  /// 读路径回填：只在本请求发起后 L1 没被清/删过（代际一致）且不会用旧 payload
  /// 覆盖更新的 L1 条目时写入。
  private func storeMemory(
    scope: TiebaPageCacheScope,
    entry: TiebaPageCacheEntry,
    generation: Int
  ) {
    guard entry.payload.count <= Self.memoryMaxEntryBytes else { return }
    memory.withLock { state in
      guard state.generation == generation else { return }
      // 回填的是磁盘旧值：若这期间 store() 已写入更新的条目，不能倒退覆盖。
      if let existing = state.entries[scope.storageKey], existing.fetchedAt >= entry.fetchedAt {
        return
      }
      Self.insertMemoryLocked(&state, scope: scope, entry: entry)
    }
  }

  private static func insertMemoryLocked(
    _ state: inout MemoryState,
    scope: TiebaPageCacheScope,
    entry: TiebaPageCacheEntry
  ) {
    let key = scope.storageKey
    if let previous = state.entries[key] {
      state.bytes -= previous.payload.count
    }
    state.entries[key] = entry
    state.bytes += entry.payload.count
    state.order.removeAll { $0 == key }
    state.order.append(key)
    trimLocked(&state)
  }

  func applyMemoryBudget() {
    memory.withLock { Self.trimLocked(&$0) }
  }

  private static func trimLocked(_ state: inout MemoryState) {
    let memoryByteCapacity = Self.memoryByteCapacity
    while state.order.count > memoryCapacity || state.bytes > memoryByteCapacity {
      guard let evicted = state.order.first else { break }
      state.order.removeFirst()
      if let removed = state.entries.removeValue(forKey: evicted) {
        state.bytes -= removed.payload.count
      }
    }
  }

  private func removeMemory(scope: TiebaPageCacheScope) {
    memory.withLock { state in
      Self.removeMemoryLocked(&state, key: scope.storageKey)
      // 代际 +1：读路径上可能已有"读旧值"的请求在飞，别让它把刚删的页回填。
      state.generation += 1
    }
  }

  private static func removeMemoryLocked(_ state: inout MemoryState, key: String) {
    if let removed = state.entries.removeValue(forKey: key) {
      state.bytes -= removed.payload.count
    }
    state.order.removeAll { $0 == key }
  }

  /// DEBUG 轻量指标：页面缓存反序列化在 detached task 完成后回填耗时。
  /// Release 版本函数体为空，不产生日志/I/O。
  static func debugDidDecode(kind: TiebaPageCacheKind, pageKey: String, started: UInt64) {
#if DEBUG
    let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
    tiebaPageCacheLog.debug(
      "page cache deserialize kind=\(kind.rawValue, privacy: .public) ms=\(elapsedMs, privacy: .public)"
    )
#endif
  }

  // MARK: - 单页读取 / LRU

  /// 一次 L2 点查的结果：payload + 是否需要补记 last_access_at。
  private struct DiskRead: Sendable {
    let entry: TiebaPageCacheEntry
    let needsTouch: Bool
  }

  /// L2 单页点查（在 TiebaSQLite 的串行 IO 队列上执行，调用方已持有连接锁）。
  /// 失败/过期/坏行统一返回 nil = miss；本方法不写库（touch 由调用方另行排队）。
  private static func readEntryLocked(
    _ db: OpaquePointer,
    scope: TiebaPageCacheScope,
    maxStale: TimeInterval
  ) -> DiskRead? {
    let sql = """
      SELECT payload, fetched_at, expires_at, last_access_at
      FROM \(TiebaDatabaseSchema.pageCacheTable)
      WHERE cache_key = ?1
      LIMIT 1;
      """
    guard let prepared = TiebaSQLiteCore.prepareCached(db, sql) else { return nil }
    defer { prepared.recycle() }
    let statement = prepared.statement
    TiebaSQLiteCore.bind(statement, 1, scope.storageKey)
    guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
    guard sqlite3_column_type(statement, 0) == SQLITE_BLOB,
      let bytes = sqlite3_column_blob(statement, 0)
    else { return nil }
    let count = Int(sqlite3_column_bytes(statement, 0))
    let payload = count > 0 ? Data(bytes: bytes, count: count) : Data()
    let fetchedAt = sqlite3_column_int64(statement, 1)
    let expiresAt = sqlite3_column_int64(statement, 2)
    let lastAccessAt = sqlite3_column_int64(statement, 3)

    let now = nowMilliseconds()
    let age = now - fetchedAt
    // 允许 5 秒时钟回拨容差；超过 maxStale 直接当 miss，避免展示远古页面。
    guard age >= -5_000, age <= Int64(maxStale * 1000) else { return nil }
    return DiskRead(
      entry: TiebaPageCacheEntry(
        payload: payload,
        fetchedAt: fetchedAt,
        expiresAt: expiresAt,
        lastAccessAt: lastAccessAt
      ),
      // LRU touch 最多 60s 一次，避免每个命中都产生一条写。
      needsTouch: now - lastAccessAt > 60_000
    )
  }

  private func schedulePrune() {
    let now = Date().timeIntervalSince1970
    let shouldSchedule = pruneState.withLock { state -> Bool in
      guard state.scheduled == false else { return false }
      guard now - state.lastPruneAt >= Self.pruneInterval else { return false }
      state.scheduled = true
      return true
    }
    guard shouldSchedule else { return }
    Task.detached(priority: .utility) { [weak self] in
      guard let self else { return }
      await self.pruneIfNeeded()
      self.pruneState.withLock { state in
        state.scheduled = false
        state.lastPruneAt = Date().timeIntervalSince1970
      }
    }
  }

  private struct PruneStats: Sendable {
    let before: Int64
    let after: Int64
    let didPrune: Bool
  }

  /// 预算检查 + 按 LRU 淘汰。整个"读总量 → 删除"放在一个异步写事务里，
  /// 避免检查与删除之间插进别的写；执行在串行 IO 队列上，不占主线程。
  private func pruneIfNeeded() async {
    let stats: PruneStats? = try? await TiebaSQLite.pageCache.writeAsync { db in
      let sumSQL = """
        SELECT COALESCE(SUM(byte_count), 0) AS total_bytes
        FROM \(TiebaDatabaseSchema.pageCacheTable);
        """
      guard let total = Self.scalarInt64Locked(db, sumSQL) else { return nil }
      guard total > Self.maxBytes else {
        return PruneStats(before: total, after: total, didPrune: false)
      }
      // 用窗口函数按 LRU 序累计 byte_count，一次删除最老的一段直到回到目标预算。
      // 命中路径永远只走主键点查。
      let bytesToRemove = max(total - Int64(Self.targetBytesAfterPrune), 0)
      let pruneSQL = """
        WITH oldest AS (
          SELECT cache_key, byte_count,
                 SUM(byte_count) OVER (ORDER BY last_access_at ASC, cache_key ASC) AS cumulative_bytes
          FROM \(TiebaDatabaseSchema.pageCacheTable)
        )
        DELETE FROM \(TiebaDatabaseSchema.pageCacheTable)
        WHERE cache_key IN (
          SELECT cache_key FROM oldest WHERE cumulative_bytes - byte_count < ?1
        );
        """
      guard let prepared = TiebaSQLiteCore.prepareCached(db, pruneSQL) else {
        throw TiebaSQLiteError.statementFailed(TiebaSQLiteCore.errorMessage(db))
      }
      defer { prepared.recycle() }
      let statement = prepared.statement
      sqlite3_bind_int64(statement, 1, bytesToRemove)
      guard sqlite3_step(statement) == SQLITE_DONE else {
        throw TiebaSQLiteError.statementFailed(TiebaSQLiteCore.errorMessage(db))
      }
      let after = Self.scalarInt64Locked(db, sumSQL) ?? 0
      return PruneStats(before: total, after: after, didPrune: true)
    }
#if DEBUG
    if let stats {
      if stats.didPrune {
        tiebaPageCacheLog.debug(
          "page cache pruned before_bytes=\(stats.before, privacy: .public) after_bytes=\(stats.after, privacy: .public)"
        )
      } else {
        tiebaPageCacheLog.debug("page cache db_bytes=\(stats.before, privacy: .public)")
      }
    }
#endif
  }

  /// 单值整数查询（调用方已持有连接锁；失败返回 nil）。
  private static func scalarInt64Locked(_ db: OpaquePointer, _ sql: String) -> Int64? {
    guard let prepared = TiebaSQLiteCore.prepareCached(db, sql) else { return nil }
    defer { prepared.recycle() }
    let statement = prepared.statement
    guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
    return sqlite3_column_int64(statement, 0)
  }
}
