// TiebaSQLite 的异步入口（自 TiebaSQLite.swift 按职责拆出，行为不变）。
// readAsync/writeAsync/enqueue/transaction 与它们的锁内实现；
// 跨文件调用（close/open 等）需要的 private 方法提升为 internal。

import Foundation
import SQLite3
import os

extension TiebaSQLite {
  // MARK: - 异步入口（主线程不阻塞）
  //
  // 为什么要有这一层：`TiebaHomeViewController.readRecentForums` 这类"页面渲染前
  // 顺手读一下本地库"的调用点，之前是在主线程上同步 `query`——主库那条连接同时被
  // 同步写事务占用时，主线程最多要等 busy_timeout（1s），
  // 一帧直接掉光。这里把"取连接 + 执行"整体挪到串行 IO 队列，主线程只 await。
  //
  // 并发语义（与既有同步 API 完全一致，不新增第二套锁）：
  //   - 所有异步工作排在本实例的 ioQueue 上，语句执行仍由 connections 锁串行化；
  //   - `writeAsync` 在**同一把锁内**完成 BEGIN → body → COMMIT，事务期间别的线程
  //     的语句进不来——这是旧 begin/commit 三段式做不到的（旧写法里别线程的 SQL
  //     会挤进事务中间，事务回滚时被一起带走）。同步的 `transaction(database:)`
  //     是给旧调用点迁移用的同款实现。
  //   - body 只在执行期间持有句柄，不要把它带出闭包；body 里不要回调本实例的
  //     同步 API（NSLock 不可重入，会死锁）。

  /// 异步读：在串行 IO 队列上取连接执行 body，结果回到调用方。
  /// 不额外开事务（单条读语句自带隐式事务）；要一致快照就放进 `writeAsync`。
  func readAsync<T: Sendable>(
    database: String? = nil,
    _ body: @escaping @Sendable (OpaquePointer) throws -> T
  ) async throws -> T {
    let queued = ProcessInfo.processInfo.systemUptime
    let name = database ?? primaryDatabaseName
    return try await withCheckedThrowingContinuation { continuation in
      ioQueue.async {
        let started = ProcessInfo.processInfo.systemUptime
        defer {
          let end = ProcessInfo.processInfo.systemUptime
          TiebaPerformanceMetrics.shared.record("sqlite.read.queue", duration: started - queued)
          TiebaPerformanceMetrics.shared.record("sqlite.read.execute", duration: end - started)
        }
        do {
          let result = try self.withConnectionLocked(name) { db in
            try body(db)
          }
          continuation.resume(returning: result)
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  /// 异步写事务：BEGIN IMMEDIATE → body → COMMIT，body 抛错整批 ROLLBACK。
  /// 事务期间 connections 锁一直被持有（单写多读的既有串行语义不变）。
  func writeAsync<T: Sendable>(
    database: String? = nil,
    _ body: @escaping @Sendable (OpaquePointer) throws -> T
  ) async throws -> T {
    let queued = ProcessInfo.processInfo.systemUptime
    let name = database ?? primaryDatabaseName
    return try await withCheckedThrowingContinuation { continuation in
      ioQueue.async {
        let started = ProcessInfo.processInfo.systemUptime
        defer {
          let end = ProcessInfo.processInfo.systemUptime
          TiebaPerformanceMetrics.shared.record("sqlite.write.queue", duration: started - queued)
          TiebaPerformanceMetrics.shared.record("sqlite.write.execute", duration: end - started)
        }
        do {
          let result = try self.withTransactionLocked(name) { db in
            try body(db)
          }
          continuation.resume(returning: result)
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  /// 异步写入队：不等结果、按调用顺序串行执行。给"可丢"的写用（页面缓存回写这类：
  /// 失败等价于缓存 miss，不影响业务正确性），主线程/异步上下文都能调，不阻塞。
  func enqueue(
    database: String? = nil,
    _ body: @escaping @Sendable (OpaquePointer) throws -> Void
  ) {
    let queued = ProcessInfo.processInfo.systemUptime
    let name = database ?? primaryDatabaseName
    ioQueue.async {
      let started = ProcessInfo.processInfo.systemUptime
      defer {
        let end = ProcessInfo.processInfo.systemUptime
        TiebaPerformanceMetrics.shared.record("sqlite.enqueue.queue", duration: started - queued)
        TiebaPerformanceMetrics.shared.record("sqlite.enqueue.execute", duration: end - started)
      }
      do {
        try self.withTransactionLocked(name) { db in
          try body(db)
        }
      } catch {
        // 缓存写失败只丢一次命中，不向上抛（调用方全是 fire-and-forget 路径）。
        #if DEBUG
        Self.asyncLog.error("async enqueue failed: \(String(describing: error), privacy: .public)")
        #endif
      }
    }
  }

  /// 同步事务（闭包持有锁的版本）：给旧 begin/commit/rollback 三段式调用点迁移用。
  /// 语义与 `writeAsync` 相同，只是不换队列——调用方须保证不在主线程调用。
  func transaction<T>(database: String, _ body: (OpaquePointer) throws -> T) throws -> T {
    try withTransactionLocked(database) { db in
      try body(db)
    }
  }

  /// 锁内取连接并执行。取连接 6 行必须内联（把 table 以 inout 传给助手会触发
  /// region-isolation，见 exec 的注释），这里把整段抽出来，body 只拿句柄。
  func withConnectionLocked<T>(
    _ database: String,
    _ body: (OpaquePointer) throws -> T
  ) throws -> T {
    try connections.withLock { table in
      let connection: TiebaSQLiteConnection
      if let cached = table[database] {
        connection = cached
      } else {
        let created = try openLocked(database)
        table[database] = created
        connection = created
      }
      return try body(connection.handle)
    }
  }

  /// 锁内完整事务（同步核心，异步入口与同步 transaction 共用）。
  func withTransactionLocked<T>(
    _ database: String,
    _ body: (OpaquePointer) throws -> T
  ) throws -> T {
    try connections.withLock { table in
      let connection: TiebaSQLiteConnection
      if let cached = table[database] {
        connection = cached
      } else {
        let created = try openLocked(database)
        table[database] = created
        connection = created
      }
      // 与 begin() 同款：最外层 BEGIN IMMEDIATE，嵌套退化成保存点。
      let startingDepth = connection.transactionDepth
      let isOutermost = startingDepth == 0
      try executeTransactionControlLocked(
        connection.handle,
        sql: isOutermost ? "BEGIN IMMEDIATE;" : "SAVEPOINT tieba_nested;"
      )
      connection.transactionDepth = startingDepth + 1
      do {
        let result = try body(connection.handle)
        connection.transactionDepth = startingDepth
        if isOutermost {
          try executeTransactionControlLocked(connection.handle, sql: "COMMIT;")
        } else {
          try executeTransactionControlLocked(connection.handle, sql: "RELEASE tieba_nested;")
        }
        return result
      } catch {
        // body 抛错或 COMMIT/RELEASE 抛错：整批回滚，深度收敛回事务开始前。
        connection.transactionDepth = startingDepth
        do {
          if isOutermost {
            try executeTransactionControlLocked(connection.handle, sql: "ROLLBACK;")
          } else {
            try executeTransactionControlLocked(connection.handle, sql: "ROLLBACK TO tieba_nested;")
            try executeTransactionControlLocked(connection.handle, sql: "RELEASE tieba_nested;")
          }
        } catch {
          // 回滚自己失败 ⇒ 连接状态不可信：摘掉并关闭，下次访问重开干净连接。
          // 原始错误照抛（与 rollback() 同款，不吞）。
          table.removeValue(forKey: database)
          Self.closeHandleLocked(connection.handle)
        }
        throw error
      }
    }
  }
}
