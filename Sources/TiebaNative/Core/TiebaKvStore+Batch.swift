// TiebaKvStore 的批量写 / 清空 / 值编解码与 SQLite 原语（自 TiebaKvStore.swift 按职责拆出）。
// 行为不变：只搬方法；跨文件使用的语句/事务辅助方法由 private 提升为 internal。

import Foundation
import SQLite3
import Dispatch
import os

extension TiebaKvStore {
  /// 批量写（沿用旧实现的语义：value == nil = 删除）。整批一个事务：
  /// 半途失败回滚整批，不会出现「前几条生效、后几条丢失」。
  func batchWrite(_ writes: [(key: String, value: String?)]) throws {
    // 压缩/base64 在锁外预编码（值可能很大，绝不能占着全局 KV 锁做 gzip）。
    let prepared: [(key: String, value: String?, encoded: String?)] = writes.map { write in
      (write.key, write.value, write.value.map(Self.encodeValue))
    }
    lock.lock()
    defer { lock.unlock() }
    let db = try writableHandleLocked()
    try inTransactionLocked(db) {
      for write in prepared {
        if let encoded = write.encoded {
          try self.upsertEncodedLocked(db, key: write.key, encodedValue: encoded)
        } else {
          try self.deleteLocked(db, key: write.key)
        }
      }
    }
    // 提交成功后同步更新 L1 内存缓存，保证后续读取立即可见且不回落旧值。
    for write in prepared {
      cacheMemoryValueLocked(key: write.key, value: write.value)
    }
    // [B5] 提交成功后才登记：整批回滚时这些键并没有被窗口内写过，导入照常。
    recordLegacyImportOverridesLocked(prepared.map(\.key))
  }

  /// 清理。prefix == nil = 全清；否则只删该前缀的键。
  /// preserveKeys 之外，内部标记键（旧 MMKV 导入标记、孤儿登录态清理标记）
  /// **永远**保留：全清后从旧文件把数据灌回来是明确的 bug（旧实现把这种
  /// 情形叫「清空复活」）。
  /// 失败抛错（这是用户显式动作，不能假装成功）。
  func clear(prefix: String?, preserveKeys: [String]) throws {
    lock.lock()
    defer { lock.unlock() }
    // [B5] 不再等导入完成（原来 unlock→wait→lock 会卡同步调用线程）；改为在导入
    // 窗口内登记「抑制」，由后台导入跳过被清掉的旧值（见 recordLegacyImportClearLocked）。
    let db = try writableHandleLocked()
    // 去重 + 过滤空串：key NOT IN 列表里有重复不影响语义，但绑定参数少一点好。
    var preserved = Set(preserveKeys.filter { !$0.isEmpty })
    preserved.formUnion(Self.internalMarkerKeys)
    // sorted()：占位符编号按这个顺序生成，绑定必须同序（Set 本身无序）。
    let preservedKeys = preserved.sorted()

    var sql = "DELETE FROM kv WHERE key NOT IN (\(preservedKeys.indices.map { "?\($0 + 1)" }.joined(separator: ", ")))"
    if prefix != nil {
      sql += " AND substr(key, 1, ?\(preservedKeys.count + 1)) = ?\(preservedKeys.count + 2)"
    }
    guard let statement = cachedStatementLocked(db, sql: sql) else {
      throw TiebaKvError.statementFailed(TiebaSQLiteCore.errorMessage(db))
    }
    defer { Self.recycle(statement) }
    for (offset, key) in preservedKeys.enumerated() {
      TiebaSQLiteCore.bind(statement, Int32(offset + 1), key)
    }
    if let prefix {
      // substr 的第三参是「字符数」：SQLite 对 TEXT 按 Unicode 码点算，
      // 与 Swift 的 unicodeScalars.count 对齐（grapheme count 对组合字符会少算）。
      TiebaSQLiteCore.bind(statement, Int32(preservedKeys.count + 1), prefix.unicodeScalars.count)
      TiebaSQLiteCore.bind(statement, Int32(preservedKeys.count + 2), prefix)
    }
    guard sqlite3_step(statement) == SQLITE_DONE else {
      throw TiebaKvError.statementFailed(TiebaSQLiteCore.errorMessage(db))
    }
    // [B5] DELETE 成功后才登记：失败会抛出，导入照常（没有"该清而未清"的假象）。
    // 全清置 all、前缀清记前缀；导入侧的 apply 会跳过命中的旧条目——效果等价于
    // 原来的"先等导入完成再清"，但不再让同步调用方阻塞在导入上。
    // 清理成功后同步失效 L1 缓存（前缀清按前缀删，全清直接清空）。
    if let prefix {
      memoryCache = memoryCache.filter { !$0.key.hasPrefix(prefix) }
      memoryCacheOrder.removeAll { $0.hasPrefix(prefix) }
    } else {
      memoryCache.removeAll(keepingCapacity: true)
      memoryCacheOrder.removeAll(keepingCapacity: true)
    }
    l1Epoch &+= 1
    recordLegacyImportClearLocked(prefix: prefix)
    // “清除全部数据”还必须清掉同库里的派生缓存；否则页面缓存/吧头像表会在
    // 用户明确清数据后继续提供旧内容（账号隔离挡不住同一账号的旧页面）。
    // 前缀清理（例如只清设置页偏好）不碰这些表。
    if prefix == nil {
      for table in [TiebaDatabaseSchema.pageCacheTable, TiebaDatabaseSchema.forumAvatarTable] {
        if let failure = TiebaSQLiteCore.execute(db, "DELETE FROM \(table);", bind: { _ in }) {
          // 派生缓存可重建，不能因为清缓存失败让主 KV 的“清除全部数据”半途报错。
          Self.log.error("derive cache clear failed for \(table, privacy: .public): \(failure, privacy: .public)")
        }
      }
      // 页面缓存的实际数据已迁到 Caches/page_cache.db（TiebaSQLite.pageCache），
      // 与主库物理隔离，上面那条 DELETE 清不到；连 L1 一起清（异步排队，
      // 不阻塞本调用，也不碰本类的锁，无锁序风险）。
      TiebaPageCache.shared.clearDiskCache()
      TiebaDatabaseSchema.removeMigrationBackups(forDatabasePath: databaseURL.path)
    }
  }

  // MARK: - 值编解码（大值压缩）

  /// 压缩值的前缀标记。`\u{01}` 是控制字符，正常业务值（JSON / 文本 / 数字串）
  /// 不会以它开头，所以不需要新增列、也不动 schema 就能区分明文与压缩值。
  private static let compressedValuePrefix = "\u{01}gz:"
  /// 低于这个长度不值得压：gzip 头 + base64 的 33% 膨胀赚不回来。
  private static let compressionThreshold = 512

  /// 写入前的值编码：够大、且 gzip+base64 **确实更小**时才换格式，否则原样返回。
  /// 绝大多数键值（偏好、账号元数据、逐项键）字节完全不变——旧版本写的数据、
  /// 旧 MMKV 导入的数据都不受影响。
  static func encodeValue(_ value: String) -> String {
    guard value.utf8.count >= compressionThreshold else { return value }
    guard let compressed = TiebaGZip.compress(Data(value.utf8)), !compressed.isEmpty else {
      return value
    }
    let encoded = compressedValuePrefix + compressed.base64EncodedString()
    guard encoded.utf8.count < value.utf8.count else { return value }
    return encoded
  }

  /// 读取后的值解码。
  /// - 没有标记 = 明文（**真实的旧数据兼容**：旧版本写的就是明文，删了会丢用户数据）；
  /// - 有标记却解不开 = 这一行坏了 → 返回 nil，如实报"读不出来"。
  ///   ⚠️ 刻意**没有** fail-open 兜底：把坏数据当明文返回，调用方会拿到一段垃圾却以为
  ///   读成功（写回缓存 / 回填 UI 都是错的），比读失败危险得多。
  static func decodeValue(_ value: String) -> String? {
    guard value.hasPrefix(compressedValuePrefix) else { return value }
    let payload = value.dropFirst(compressedValuePrefix.count)
    guard let compressed = Data(base64Encoded: String(payload)),
          // 安全审计 S8：解压必须给上限。kv 单值正常上限远小于 16 MiB（大值本来
          // 才会进压缩分支，而压缩的意义就是让大值变小）；无上限时代恶意的
          // / 损坏的 "\u{01}gz:" 值能把内存打爆（几百字节 → GB 级）。
          let raw = TiebaGZip.decompress(compressed, sizeLimit: 16 * 1024 * 1024),
          let text = String(data: raw, encoding: .utf8) else {
      return nil
    }
    return text
  }

  // MARK: - SQLite 原语（调用方须已持有 lock）

  /// 单键读写的固定 SQL（11-06 的语句缓存只认这三条：文本与参数个数都不变）。
  private static let selectKeySQL = "SELECT value FROM kv WHERE key = ?1;"
  private static let upsertKeySQL = "INSERT OR REPLACE INTO kv (key, value) VALUES (?1, ?2);"
  private static let deleteKeySQL = "DELETE FROM kv WHERE key = ?1;"

  /// 取一条缓存语句（首次用到才 prepare）。调用方须已持 lock，且 `db` 是当前连接。
  /// prepare 失败返回 nil（不缓存失败，下次重试）。
  ///
  /// 连接换了（重开 / 删库重建 / 作废后重连）由缓存自身兜底：条目记着所属句柄，
  /// 命中时句柄不匹配就整批作废重建，不会把上一条连接的语句交出去。
  func cachedStatementLocked(_ db: OpaquePointer, sql: String) -> OpaquePointer? {
    statementCache.prepare(db, sql)
  }

  /// 复用语句的收尾：`reset` 复位到可再次 step，`clear_bindings` 清掉上一轮绑定的
  /// 参数（不 clear 的话，某轮少绑一个参数就会静默沿用上一次的值）。
  static func recycle(_ statement: OpaquePointer) {
    sqlite3_reset(statement)
    sqlite3_clear_bindings(statement)
  }

  /// 单键读取的结果：行不在 / 值可解 / **行在但值解不开**。
  /// 第三态只给 lookup 用（见下）；get 只关心「能不能给出值」。
  enum KeyReadOutcome {
    case missing
    case value(String)
    case unreadable(String)
  }

  /// 单键读取。区分「确证没有这一行」与「这一行读不出来」——压缩值（\u{01}gz: 前缀）
  /// 解不开时若报成前者，破坏性调用方会把坏行当空数据写回（丢的是用户数据）。
  func readKeyLocked(_ db: OpaquePointer, key: String) -> KeyReadOutcome {
    guard let statement = cachedStatementLocked(db, sql: Self.selectKeySQL) else {
      return .unreadable("prepare failed: \(TiebaSQLiteCore.errorMessage(db))")
    }
    defer { Self.recycle(statement) }
    TiebaSQLiteCore.bind(statement, 1, key)
    // step 的三种结果必须分开：SQLITE_DONE 才是"确证没有这一行"，
    // 其余（BUSY / IOERR / 语句被破坏）是"读不出来"。原来一律当 missing，
    // 正好踩中本文件反复强调的那条线：破坏性调用方会把故障当空数据写回。
    let step = sqlite3_step(statement)
    if step == SQLITE_DONE { return .missing }
    guard step == SQLITE_ROW else {
      return .unreadable("step failed: \(TiebaSQLiteCore.errorMessage(db))")
    }
    guard let raw = TiebaSQLiteCore.columnString(statement, 0) else {
      return .unreadable("value column is not text")
    }
    guard let value = Self.decodeValue(raw) else {
      return .unreadable("stored value failed to decode (corrupted compressed row)")
    }
    return .value(value)
  }

  /// 单键读取（只要值）。读不出来（行在但解不开 / 语句失败）一律 nil，与旧行为一致。
  func queryStringLocked(_ db: OpaquePointer, key: String) -> String? {
    if case .value(let value) = readKeyLocked(db, key: key) { return value }
    return nil
  }

  /// 只取出原始存储文本（不解码 gzip/base64）：get 在锁外做解码，避免大值解压
  /// 期间占着全局 KV 锁阻塞其它读写。
  enum RawKeyReadOutcome {
    case missing
    case raw(String)
    case unreadable(String)
  }

  func readRawKeyLocked(_ db: OpaquePointer, key: String) -> RawKeyReadOutcome {
    guard let statement = cachedStatementLocked(db, sql: Self.selectKeySQL) else {
      return .unreadable("prepare failed: \(TiebaSQLiteCore.errorMessage(db))")
    }
    defer { Self.recycle(statement) }
    TiebaSQLiteCore.bind(statement, 1, key)
    let step = sqlite3_step(statement)
    if step == SQLITE_DONE { return .missing }
    guard step == SQLITE_ROW else {
      return .unreadable("step failed: \(TiebaSQLiteCore.errorMessage(db))")
    }
    guard let raw = TiebaSQLiteCore.columnString(statement, 0) else {
      return .unreadable("value column is not text")
    }
    return .raw(raw)
  }

  func keysLocked(
    _ db: OpaquePointer,
    sql: String,
    bind: (OpaquePointer) -> Void
  ) -> [String] {
    guard let statement = cachedStatementLocked(db, sql: sql) else { return [] }
    defer { Self.recycle(statement) }
    bind(statement)
    var keys: [String] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      if let key = TiebaSQLiteCore.columnString(statement, 0) { keys.append(key) }
    }
    return keys
  }

  func upsertLocked(_ db: OpaquePointer, key: String, value: String) throws {
    try upsertEncodedLocked(db, key: key, encodedValue: Self.encodeValue(value))
  }

  /// 写入**已编码**值（调用方已在锁外完成 encodeValue）：导入/批量写/单键写的主路径。
  func upsertEncodedLocked(_ db: OpaquePointer, key: String, encodedValue: String) throws {
    guard let statement = cachedStatementLocked(db, sql: Self.upsertKeySQL) else {
      throw TiebaKvError.statementFailed(TiebaSQLiteCore.errorMessage(db))
    }
    defer { Self.recycle(statement) }
    TiebaSQLiteCore.bind(statement, 1, key)
    TiebaSQLiteCore.bind(statement, 2, encodedValue)
    guard sqlite3_step(statement) == SQLITE_DONE else {
      throw TiebaKvError.statementFailed(TiebaSQLiteCore.errorMessage(db))
    }
  }

  func deleteLocked(_ db: OpaquePointer, key: String) throws {
    guard let statement = cachedStatementLocked(db, sql: Self.deleteKeySQL) else {
      throw TiebaKvError.statementFailed(TiebaSQLiteCore.errorMessage(db))
    }
    defer { Self.recycle(statement) }
    TiebaSQLiteCore.bind(statement, 1, key)
    guard sqlite3_step(statement) == SQLITE_DONE else {
      throw TiebaKvError.statementFailed(TiebaSQLiteCore.errorMessage(db))
    }
  }

  /// BEGIN IMMEDIATE：立刻拿写锁（与 TiebaSQLite 的写事务排队而不是等 COMMIT
  /// 时才失败），失败回滚后把原始错误抛出去。
  ///
  /// ROLLBACK 也失败时**不能**把错误一丢了之：连接很可能仍停在事务里，下一次
  /// BEGIN IMMEDIATE 会永久报 "cannot start a transaction within a transaction"，
  /// 进程内所有 KV 写全部作废，而报错文案指向 BEGIN、与真因（回滚失败）无关。
  /// 所以这条连接直接作废（关闭 = 由 SQLite 自己回滚未完成的事务），下次调用重开。
  func inTransactionLocked(_ db: OpaquePointer, _ work: () throws -> Void) throws {
    if let failure = TiebaSQLiteCore.execute(db, "BEGIN IMMEDIATE;", bind: { _ in }) {
      throw TiebaKvError.statementFailed(failure)
    }
    do {
      try work()
      if let failure = TiebaSQLiteCore.execute(db, "COMMIT;", bind: { _ in }) {
        throw TiebaKvError.statementFailed(failure)
      }
    } catch {
      guard let rollbackFailure = TiebaSQLiteCore.execute(db, "ROLLBACK;", bind: { _ in }) else {
        // 回滚成功：事务状态已收敛，连接可以继续用，原始错误原样抛出。
        throw error
      }
      // 注意：这里在调用方的 lock 内，而 lock 是 NSLock（不可重入），
      // 所以摘连接只能是"就地改字段"，不能再取同一把锁。
      discardConnectionLocked(db)
      Self.log.error(
        "kv transaction rollback failed, connection discarded: \(rollbackFailure, privacy: .public)"
      )
      let original = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
      throw TiebaKvError.transactionRollbackFailed(original: original, rollback: rollbackFailure)
    }
  }

  /// 关闭连接的唯一入口（11-06）：先 finalize 缓存的语句，再关句柄。
  /// 顺序不能反 —— 语句句柄内嵌指向连接对象，连接先关就是 use-after-free；
  /// 而且 `sqlite3_close_v2` 遇到未 finalize 的语句不会报错，只是把关闭推迟，
  /// 句柄继续存活（漏关也看不出来）。所有关闭路径都必须走这里。
  func closeConnectionLocked(_ db: OpaquePointer) {
    // uninstall 会 finalize 缓存里的全部语句并摘掉注册表映射；顺序不能反。
    TiebaStatementCaches.uninstall(for: db)
    memoryCache.removeAll(keepingCapacity: true)
    memoryCacheOrder.removeAll(keepingCapacity: true)
    l1Epoch &+= 1
    sqlite3_close_v2(db)
  }

  /// 作废连接：关闭句柄并清空字段，下次 openLocked() 重开。
  /// 刻意**不**写 openFailure —— 这不是"库打不开"，下次调用必须允许重试。
  /// 调用方须已持 lock；句柄不匹配时什么都不做（防御重复作废）。
  func discardConnectionLocked(_ db: OpaquePointer) {
    guard database == db else { return }
    database = nil
    closeConnectionLocked(db)
  }
}
