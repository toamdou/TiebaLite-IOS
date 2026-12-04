// TiebaSQLite 的 SQLite 语句原语（自 TiebaSQLite.swift 按职责拆出，行为不变）。
// prepare/exec/bind/行构造/关闭句柄；调用方须已持有本实例的连接锁。

import Foundation
import SQLite3

extension TiebaSQLite {
  // MARK: - SQLite 原语（调用方须已持有 lock）

  /// 借一条可复用语句（连接语句缓存）；调用方用完必须 `prepared.recycle()`，
  /// **不要**再 `sqlite3_finalize`——语句属缓存，finalize 会留下野指针。
  func prepareLocked(_ db: OpaquePointer, sql: String) throws -> TiebaCachedStatement {
    guard let prepared = TiebaSQLiteCore.prepareCached(db, sql) else {
      throw TiebaSQLiteError.statementFailed(Self.errorMessage(db))
    }
    return prepared
  }

  /// 关闭连接的唯一入口（本实例内）：先摘掉语句缓存并 finalize 全部语句，
  /// 再关句柄。顺序不能反——语句句柄内嵌指向连接对象，连接先关就是
  /// use-after-free；而 `sqlite3_close_v2` 遇到未 finalize 的语句不会报错，
  /// 只是把关闭推迟、句柄继续存活（漏关也看不出来）。所有关闭路径都走这里。
  static func closeHandleLocked(_ db: OpaquePointer) {
    TiebaStatementCaches.uninstall(for: db)
    sqlite3_close_v2(db)
  }

  /// 事务控制语句（BEGIN/COMMIT/ROLLBACK/SAVEPOINT/RELEASE）走语句缓存：
  /// 每个写事务都会执行，没必要每次重新做词法分析 + 编译；这些语句只返回
  /// SQLITE_DONE、也不需要 bind，失败时把 sqlite3_errmsg 原样抛给调用方。
  func executeTransactionControlLocked(_ db: OpaquePointer, sql: String) throws {
    guard let prepared = TiebaSQLiteCore.prepareCached(db, sql) else {
      throw TiebaSQLiteError.statementFailed(Self.errorMessage(db))
    }
    defer { prepared.recycle() }
    guard sqlite3_step(prepared.statement) == SQLITE_DONE else {
      throw TiebaSQLiteError.statementFailed(Self.errorMessage(db))
    }
  }

  /// 多语句串行执行（execAsync 语义：分号切分的整段脚本，丢弃结果行）。
  /// withCString 保证游标指向的缓冲区在整个循环期间有效（sqlite3_prepare_v2
  /// 会把游标推到下一条语句，不能用临时的 NSString.utf8String）。
  func execLocked(_ db: OpaquePointer, sql: String) throws {
    try sql.withCString { cString in
      var cursor: UnsafePointer<CChar>? = cString
      while let current = cursor, current.pointee != 0 {
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v2(db, current, -1, &statement, &cursor)
        guard status == SQLITE_OK else {
          if let statement { sqlite3_finalize(statement) }
          throw TiebaSQLiteError.statementFailed(Self.errorMessage(db))
        }
        guard let statement else { continue }  // 空语句/注释：游标已前移
        defer { sqlite3_finalize(statement) }
        let step = sqlite3_step(statement)
        guard step == SQLITE_DONE || step == SQLITE_ROW else {
          throw TiebaSQLiteError.statementFailed(Self.errorMessage(db))
        }
      }
    }
  }

  func bindLocked(_ statement: OpaquePointer, values: [SQLiteBindValue]) {
    for (offset, value) in values.enumerated() {
      let index = Int32(offset + 1)
      switch value {
      case .null:
        sqlite3_bind_null(statement, index)
      case .text(let text):
        TiebaSQLiteCore.bind(statement, index, text)
      case .integer(let number):
        sqlite3_bind_int64(statement, index, number)
      case .double(let number):
        sqlite3_bind_double(statement, index, number)
      case .blob(let data):
        data.withUnsafeBytes { raw in
          _ = sqlite3_bind_blob(
            statement,
            index,
            raw.baseAddress,
            Int32(raw.count),
            TiebaSQLiteCore.transient()
          )
        }
      }
    }
  }

  /// 一行 → 字典（列名 → SQLiteColumnValue，出锁时才装箱成 String / Double / NSNull）。
  static func rowDictionary(_ statement: OpaquePointer) -> [String: SQLiteColumnValue] {
    var row: [String: SQLiteColumnValue] = [:]
    for index in 0..<sqlite3_column_count(statement) {
      guard let namePointer = sqlite3_column_name(statement, index) else { continue }
      let name = String(cString: namePointer)
      switch sqlite3_column_type(statement, index) {
      case SQLITE_INTEGER, SQLITE_FLOAT:
        row[name] = .real(sqlite3_column_double(statement, index))
      case SQLITE_TEXT:
        // column_bytes 而不是 cString：值里出现 NUL 时不被截断（core 内同款）。
        // 旧实现里 columnString 返回 nil 会装箱成 NSNull，这里保持同一语义。
        if let text = TiebaSQLiteCore.columnString(statement, index) {
          row[name] = .text(text)
        } else {
          row[name] = .null
        }
      case SQLITE_BLOB:
        let count = Int(sqlite3_column_bytes(statement, index))
        if count == 0 {
          row[name] = .blob(Data())
        } else if let bytes = sqlite3_column_blob(statement, index) {
          row[name] = .blob(Data(bytes: bytes, count: count))
        } else {
          row[name] = .null
        }
      default:
        // BLOB / NULL：本仓无 blob 列，统一给 NSNull（null 语义）。
        row[name] = .null
      }
    }
    return row
  }

  static func errorMessage(_ db: OpaquePointer) -> String {
    TiebaSQLiteCore.errorMessage(db)
  }
}
