import Foundation
import SQLite3

/// 语句缓存命中统计快照（不可变、可跨线程传递，便于打日志/上报）。
///
/// 读法：`hits` 是"直接从缓存拿到已 prepare 的语句"的次数，`misses` 是"必须真正
/// 调 sqlite3_prepare"的次数；`evictions` 是容量满被 LRU 挤出的条数；
/// `finalizations` 是累计 finalize 的语句数（逐出 + 关连接清空）。
struct TiebaStatementCacheStats: Sendable {
  let label: String
  let capacity: Int
  let cachedCount: Int
  let hits: Int
  let misses: Int
  let evictions: Int
  let finalizations: Int

  /// prepare 总次数（命中 + 未命中）。
  var prepareCount: Int { hits + misses }

  /// 命中率；没有 prepare 时为 0（不用 NaN 干扰日志）。
  var hitRate: Double {
    guard prepareCount > 0 else { return 0 }
    return Double(hits) / Double(prepareCount)
  }

  var summary: String {
    String(
      format: "%@: %d cached/%d cap, hit %.1f%% (%d/%d), evictions %d, finalized %d",
      label,
      cachedCount,
      capacity,
      hitRate * 100,
      hits,
      prepareCount,
      evictions,
      finalizations
    )
  }
}

/// 一条"可复用"语句的借用凭据。
///
/// 调用方拿它执行绑定/step，用完必须 `recycle()`：
/// - 来自缓存的语句：只 `sqlite3_reset` + `sqlite3_clear_bindings` 归还给缓存，
///   **绝不 finalize**（finalize 了缓存里就留下野指针）；
/// - 从未注册缓存的连接退化 prepare 出来的语句：`sqlite3_finalize` 正常释放。
///
/// 为什么必须在用完时 reset：`sqlite3_step` 返回 `SQLITE_ROW` 后语句停在打开状态，
/// 同一连接上再写会撞 "database table is locked"；只有走到 `SQLITE_DONE` 或
/// reset 才释放游标。缓存命中时下一次借用也会 reset，但跨语句的写操作可能先发生，
/// 所以每次用完立刻归还（reset）才安全。
struct TiebaCachedStatement {
  let statement: OpaquePointer
  private let cache: TiebaStatementCache?

  fileprivate init(statement: OpaquePointer, cache: TiebaStatementCache?) {
    self.statement = statement
    self.cache = cache
  }

  /// 归还语句：命中缓存的只 reset + 清绑定，一次性语句直接 finalize。
  /// 幂等性不保证（同一条语句 reset 两次无害，finalize 两次是 UB），调用方只调一次。
  func recycle() {
    guard let cache else {
      sqlite3_finalize(statement)
      return
    }
    cache.recycle(statement)
  }
}

/// 连接级语句缓存（LRU）。
///
/// 背景：`get`/`set`、页面缓存读写、搜索/浏览历史这些热路径原来每次都是
/// `prepare → bind → step → finalize`，让 SQLite 对同一条常量 SQL 反复做词法/语法
/// 分析与查询计划编译；高频路径上这部分 CPU 与内存分配都很可观。
///
/// 约束（必须成立，否则是 use-after-free）：
/// 1. `sqlite3_stmt` 内嵌指向连接对象，**连接一关语句就成野指针**；而
///    `sqlite3_close_v2` 遇到未 finalize 的语句不会报错、只是把关闭推迟，漏关
///    也看不出来。所以任何关闭连接的路径都必须先 `invalidate()`——本仓已把
///    TiebaSQLite / TiebaKvStore 的关闭入口各自收敛，且都先摘缓存再 close。
/// 2. 缓存按连接句柄注册（`TiebaStatementCaches`），句柄一变（重开/重建）就整批
///    作废重建；每个条目还记着自己所属的 handle，即使注册表出现陈旧映射
///    （新连接恰好复用同一地址），命中也因 handle 不匹配整批作废，不会把旧连接
///    的语句交给新连接用。
/// 3. LRU 逐出发生在 prepare 未命中时；此时本连接上的语句都在同一个串行临界区
///    （connections 锁 / KV 锁）里借用并已归还，逐出 finalize 的只可能是已归还的
///    语句，不会 finalize 正在 step 的语句。
final class TiebaStatementCache: @unchecked Sendable {
  /// 缓存条目：语句 + 所属连接 + 最近使用序号（LRU 用）。
  private struct Entry {
    let statement: OpaquePointer
    let database: OpaquePointer
    var lastUsed: UInt64
  }

  let label: String
  let capacity: Int

  private let lock = NSLock()
  private var entries: [String: Entry] = [:]
  private var useCounter: UInt64 = 0
  private var hits = 0
  private var misses = 0
  private var evictions = 0
  private var finalizations = 0

  init(capacity: Int = 24, label: String = "sqlite") {
    self.capacity = max(capacity, 1)
    self.label = label
  }

  /// 借一条语句：命中直接 reset + 清绑定后返回；未命中才真正 prepare。
  /// 返回 nil 表示 SQL 编译失败（错误详情调用方用 `TiebaSQLiteCore.errorMessage(db)` 取）。
  ///
  /// `SQLITE_PREPARE_PERSISTENT` 提示 SQLite 这条语句会长期复用，可以省掉一些为
  /// 短命语句做的优化（该 flag 是建议性的，旧版本/不支持时等价于 0）。
  func prepare(_ db: OpaquePointer, _ sql: String) -> OpaquePointer? {
    lock.lock()
    defer { lock.unlock() }
    useCounter &+= 1

    if var entry = entries[sql] {
      // 防御：缓存里的语句必须属于当前连接。正常路径下注册表按 handle 隔离，
      // 但句柄地址复用（旧连接关了、新连接拿到同一地址）时注册表可能残留旧缓存，
      // 这时整批作废（finalize 的是已关闭连接的语句，close_v2 之后 finalize 安全），
      // 再按未命中走 rebuild。
      if entry.database == db {
        entry.lastUsed = useCounter
        entries[sql] = entry
        hits += 1
        sqlite3_reset(entry.statement)
        sqlite3_clear_bindings(entry.statement)
        return entry.statement
      }
      invalidateLocked()
    }

    misses += 1
    var statement: OpaquePointer?
    let status = sqlite3_prepare_v3(
      db,
      sql,
      -1,
      UInt32(SQLITE_PREPARE_PERSISTENT),
      &statement,
      nil
    )
    guard status == SQLITE_OK, let statement else {
      if let statement { sqlite3_finalize(statement) }
      return nil
    }
    if entries.count >= capacity {
      evictLocked()
    }
    entries[sql] = Entry(statement: statement, database: db, lastUsed: useCounter)
    return statement
  }

  /// 归还语句：reset + 清绑定（不 finalize）。调用方已确认不再使用该语句。
  func recycle(_ statement: OpaquePointer) {
    lock.lock()
    defer { lock.unlock() }
    sqlite3_reset(statement)
    sqlite3_clear_bindings(statement)
  }

  /// 作废全部缓存（关闭连接前必须调用）：逐条 finalize 并清空，留下统计计数。
  func invalidate() {
    lock.lock()
    defer { lock.unlock() }
    invalidateLocked()
  }

  var statistics: TiebaStatementCacheStats {
    lock.lock()
    defer { lock.unlock() }
    return TiebaStatementCacheStats(
      label: label,
      capacity: capacity,
      cachedCount: entries.count,
      hits: hits,
      misses: misses,
      evictions: evictions,
      finalizations: finalizations
    )
  }

  private func invalidateLocked() {
    for entry in entries.values {
      sqlite3_finalize(entry.statement)
      finalizations += 1
    }
    entries.removeAll()
  }

  /// LRU 逐出：找 lastUsed 最小的条目（容量只有几十条，线性扫描足够）。
  private func evictLocked() {
    guard let victim = entries.min(by: { $0.value.lastUsed < $1.value.lastUsed }) else { return }
    entries.removeValue(forKey: victim.key)
    sqlite3_finalize(victim.value.statement)
    evictions += 1
    finalizations += 1
  }
}

/// 连接句柄 → 语句缓存的注册表。
///
/// 为什么需要一个注册表：调用点散落在 `readAsync` / `writeAsync` / `enqueue` 的闭包里，
/// 手里只有 `OpaquePointer` 句柄（闭包签名是 `@Sendable (OpaquePointer) throws -> T`），
/// 拿不到连接对象，也就拿不到缓存。注册表让"按句柄取缓存"成为可能，
/// 同时保持与 TiebaSQLite/TiebaKvStore 既有锁次序一致：
///   connections 锁 / KV 锁 → 注册表锁 → 缓存自身锁（单向，绝不反向）。
enum TiebaStatementCaches {
  private static let registry = TiebaMutex<[UInt: TiebaStatementCache]>([:])

  /// 登记一条连接（开库成功后调用）。
  static func install(_ cache: TiebaStatementCache, for db: OpaquePointer) {
    registry.withLock { $0[handleKey(db)] = cache }
  }

  /// 摘掉一条连接的缓存并 finalize 全部语句（关库前**必须**调用）。
  /// 不存在的句柄是 no-op。
  static func uninstall(for db: OpaquePointer) {
    let cache = registry.withLock { state -> TiebaStatementCache? in
      state.removeValue(forKey: handleKey(db))
    }
    cache?.invalidate()
  }

  /// 借一条语句：注册过缓存走缓存，没有缓存退化一次性 prepare。
  /// 调用方必须 `TiebaCachedStatement.recycle()`；有缓存时只归还、不 finalize。
  static func prepare(_ db: OpaquePointer, _ sql: String) -> TiebaCachedStatement? {
    if let cache = registry.withLock({ $0[handleKey(db)] }) {
      guard let statement = cache.prepare(db, sql) else { return nil }
      return TiebaCachedStatement(statement: statement, cache: cache)
    }
    // 迁移/备份这类临时连接（不走 TiebaSQLite 连接表）没有缓存，退化为一次性语句。
    guard let statement = TiebaSQLiteCore.prepare(db, sql) else { return nil }
    return TiebaCachedStatement(statement: statement, cache: nil)
  }

  /// 全部已登记连接的统计快照（label → stats）。
  static func statistics() -> [String: TiebaStatementCacheStats] {
    let caches = registry.withLock { Array($0.values) }
    var result: [String: TiebaStatementCacheStats] = [:]
    for cache in caches {
      let stats = cache.statistics
      if let existing = result[stats.label] {
        // 极端情况下同名（同一实例重复注册）不该发生；合并成一条避免丢计数。
        result[stats.label] = TiebaStatementCacheStats(
          label: stats.label,
          capacity: existing.capacity,
          cachedCount: existing.cachedCount + stats.cachedCount,
          hits: existing.hits + stats.hits,
          misses: existing.misses + stats.misses,
          evictions: existing.evictions + stats.evictions,
          finalizations: existing.finalizations + stats.finalizations
        )
      } else {
        result[stats.label] = stats
      }
    }
    return result
  }

  /// 可读的一行摘要（DEBUG 日志 / 上报用）。
  static func summary() -> String {
    let stats = statistics().values.sorted { $0.label < $1.label }
    guard !stats.isEmpty else { return "no statement caches registered" }
    return stats.map(\.summary).joined(separator: " | ")
  }

  private static func handleKey(_ db: OpaquePointer) -> UInt {
    UInt(bitPattern: db)
  }
}

extension TiebaSQLiteCore {
  /// 借一条可复用语句（与注册表同语义）。
  ///
  /// 供 `readAsync` / `writeAsync` / `enqueue` 闭包里的调用点使用：闭包只拿得到
  /// 连接句柄，借还都通过注册表完成。用法：
  /// ```swift
  /// guard let prepared = TiebaSQLiteCore.prepareCached(db, sql) else { ... }
  /// defer { prepared.recycle() }
  /// let statement = prepared.statement
  /// ```
  static func prepareCached(_ db: OpaquePointer, _ sql: String) -> TiebaCachedStatement? {
    TiebaStatementCaches.prepare(db, sql)
  }

  /// 语句缓存命中统计（全部连接：主库 / 页面缓存 / KV）。
  static func statementCacheStatistics() -> [String: TiebaStatementCacheStats] {
    TiebaStatementCaches.statistics()
  }
}
