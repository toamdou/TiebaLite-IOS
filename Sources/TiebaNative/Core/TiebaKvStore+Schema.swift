// TiebaKvStore 的打开 / 建表 / WAL / 失败重试退避（自 TiebaKvStore.swift 按职责拆出）。
// 行为不变：只搬方法；跨文件使用的打开/连接辅助方法由 private 提升为 internal。

import Foundation
import SQLite3
import Dispatch
import os

extension TiebaKvStore {
  // MARK: - 打开 / 建表 / WAL / 导入调度

  var documentsURL: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
  }

  var databaseURL: URL {
    documentsURL
      .appendingPathComponent(Self.databaseDirectory, isDirectory: true)
      .appendingPathComponent(Self.databaseName)
  }

  var legacyMmkvURL: URL {
    documentsURL
      .appendingPathComponent(Self.legacyMmkvDirectory, isDirectory: true)
      .appendingPathComponent(Self.legacyMmkvID)
  }

  /// 旧文件删除队列（item 5）：成功路径的后台清理不占 KV 锁、不挡同步调用方。
  private static let legacyCleanupQueue = DispatchQueue(
    label: "com.tiebalite.kv.legacy-cleanup",
    qos: .utility
  )

  /// 旧 MMKV 导入成功后的文件清理（存储收尾 item 5）。
  ///
  /// 导入成功后旧文件只剩「人工取证」一个用途：MMKV 读代码已经删除，降级回旧版
  /// 安装包也不会再读它，而它留在 Documents 里会跟着 iCloud/iTunes 备份离开设备
  ///（SQLite 目录在 S4 里已排除备份，这个目录之前被漏掉了），所以成功路径上
  /// 删掉主文件 + `.crc`，目录空了顺手删目录。失败/解码失败时保留原样（下次启动
  /// 重试），并给目录打「不参与备份」兜底——见 markLegacyMmkvDirectoryExcludedFromBackup。
  /// 删除在后台做：文件 IO 不该占着 KV 锁。调用方须已持 lock。
  func discardLegacyMmkvFilesLocked(reason: String) {
    let mainFile = legacyMmkvURL
    guard FileManager.default.fileExists(atPath: mainFile.path) else { return }
    Self.log.notice("discarding legacy mmkv files (\(reason, privacy: .public))")
    Self.legacyCleanupQueue.async {
      let fileManager = FileManager.default
      let metaFile = URL(fileURLWithPath: mainFile.path + ".crc")
      for file in [mainFile, metaFile] {
        do {
          try fileManager.removeItem(at: file)
        } catch {
          // 已经不在了（并发清理/上次启动删过）不算错；其它失败留日志，下次再试。
          let nsError = error as NSError
          if nsError.code != NSFileNoSuchFileError {
            Self.log.error(
              "legacy mmkv cleanup failed for \(file.lastPathComponent, privacy: .public): \(nsError.localizedDescription, privacy: .public)"
            )
          }
        }
      }
      let directory = mainFile.deletingLastPathComponent()
      if let leftovers = try? fileManager.contentsOfDirectory(atPath: directory.path),
        leftovers.isEmpty
      {
        try? fileManager.removeItem(at: directory)
      }
    }
  }

  /// 兜底备份排除（item 5）：导入失败/解码失败时旧文件会保留到下次启动（重试语义），
  /// 这期间也不能让它跟着备份离开设备。目录级标记覆盖目录下所有文件；失败不致命。
  func markLegacyMmkvDirectoryExcludedFromBackup() {
    var directory = legacyMmkvURL.deletingLastPathComponent()
    guard FileManager.default.fileExists(atPath: directory.path) else { return }
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? directory.setResourceValues(values)
  }

  /// 懒打开（首次调用发生在调用线程，同步接口）。返回 nil = 库不可用，
  /// 原因记在 openFailure / 日志里。建表/导入失败也走 catch：连接必须关掉并把
  /// database 复原，否则下次调用会拿一条半初始化的句柄继续用。
  ///
  /// [B9] 失败**不再粘滞**：只有 `openRetryNotBefore` 的退避窗口内才直接返回 nil，
  /// 窗口一过立即重试（成功即清退避与失败描述）；锁屏 EPERM/EACCES、fd 打满、
  /// ENOSPC/EAGAIN 这类瞬时错误连退避都不设 —— 下次调用立刻重试。
  func openLocked() -> OpaquePointer? {
    if let database { return database }
    if let notBefore = openRetryNotBefore, DispatchTime.now() < notBefore {
      // 退避窗口内：不再撞磁盘。openFailure 保留上次原因（写路径照旧抛给调用方）。
      return nil
    }
    // 退避到点（或从未退避）：清掉窗口再试 —— 失败分支会重新设置它。
    openRetryNotBefore = nil
    return openDatabaseLocked()
  }

  /// 真正尝试打开一次（调用方已确认不在退避窗口内）。
  /// 失败时按错误类型决定是否设置退避：可计数失败 0.5s 起翻倍，瞬时失败不设。
  func openDatabaseLocked() -> OpaquePointer? {
    var failureErrno: Int32 = 0
    do {
      let handle = try TiebaSQLiteCore.open(path: databaseURL.path, profile: .keyValueStore)
      if let opened = finishOpenLocked(handle) { return opened }
      // 建表失败 = 文件层面已经不对（malformed / 半截 schema）。errno 取不到，按 0 计数：
      // `shouldCount(0)` 为真，这是有意为之 —— 这类失败删库确实能修。
      failureErrno = 0
    } catch {
      if let handle = database {
        database = nil
        closeConnectionLocked(handle)
      }
      failureErrno = (error as? TiebaSQLiteCoreError)?.systemErrno ?? 0
      let detail = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
      Self.log.error("kv open failed (errno \(failureErrno, privacy: .public)): \(detail, privacy: .public)")
      openFailure = detail
    }
    // 11-02：连续失败达阈值才删库重建，而且**只重建一次**（再失败就老实走下面的
    // 退避，交给下次重试）。锁屏/瞬时锁竞争这类错误在 shouldCount 里已被过滤，
    // 不会走到这里。
    if TiebaSQLiteOpenValve.recordFailureAndShouldWipe(
      databaseURL.path,
      systemErrno: failureErrno
    ) {
      Self.log.error(
        "kv open failed \(TiebaSQLiteOpenValve.wipeThreshold, privacy: .public) times in a row; rebuilding database"
      )
      openFailure = nil
      if let rebuilt = rebuildLocked() { return rebuilt }
    }
    scheduleRetryBackoffLocked(systemErrno: failureErrno)
    return nil
  }

  /// 失败后的重试节流（[B9]）：
  /// - 瞬时错误（`shouldCount == false`：锁屏 EPERM/EACCES、fd 打满、ENOSPC/EAGAIN…）
  ///   → **不设退避**，下次 kv 调用立刻重试（旧实现正是在这里永久放弃）；
  /// - 可计数错误（磁盘 IO、schema 损坏、拿不到 errno 的 0…）→ 退避 0.5s 起翻倍、
  ///   上限 8s：只降重试频率，不永久放弃。
  func scheduleRetryBackoffLocked(systemErrno: Int32) {
    guard TiebaSQLiteOpenValve.shouldCount(systemErrno: systemErrno) else {
      openRetryNotBefore = nil
      openRetryBackoff = 0
      return
    }
    let backoff =
      openRetryBackoff == 0
      ? Self.openRetryBackoffInitial
      : min(openRetryBackoff * 2, Self.openRetryBackoffCap)
    openRetryBackoff = backoff
    openRetryNotBefore = .now() + backoff
  }

  /// 删库重建（owner 专属，只由 `openLocked` 在阈值达成时调用一次）。
  ///
  /// 删主库必须连 `-wal` / `-shm` 一起删：只删主库会让新连接配上旧 WAL 索引，
  /// 打开"成功"但读出来是垃圾（比打不开更难查）。
  func rebuildLocked() -> OpaquePointer? {
    TiebaSQLiteOpenValve.removeDatabaseFiles(databaseURL.path)
    do {
      let handle = try TiebaSQLiteCore.open(path: databaseURL.path, profile: .keyValueStore)
      return finishOpenLocked(handle)
    } catch {
      let detail = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
      Self.log.error("kv rebuild failed: \(detail, privacy: .public)")
      openFailure = detail
      return nil
    }
  }

  /// 打开成功后的公共收尾：建表 → WAL → 清零失败计数 → 调度旧数据导入。
  /// 返回 nil 表示建表失败（此时已关句柄、已记 openFailure）。
  func finishOpenLocked(_ handle: OpaquePointer) -> OpaquePointer? {
    database = handle
    // 语句缓存按句柄登记（与连接同生共死）：失败分支会走 closeConnectionLocked
    // 先 uninstall 再关句柄；成功时缓存随连接一直用到关闭。
    TiebaStatementCaches.install(statementCache, for: handle)
    // 表结构与旧实现的建表语句逐字一致（同一张表，旧实现与本文件谁先建都得到
    // 同一形状；列/约束不同会在这里暴露成 SQL 错误而不是静默分歧）。
    if let failure = TiebaSQLiteCore.execute(handle, """
      CREATE TABLE IF NOT EXISTS kv (
        key TEXT PRIMARY KEY NOT NULL,
        value TEXT NOT NULL
      );
      """, bind: { _ in }) {
      database = nil
      closeConnectionLocked(handle)
      Self.log.error("kv schema failed: \(failure, privacy: .public)")
      openFailure = failure
      return nil
    }
    enableWALLocked(handle)
    // 一次成功即清零连续失败计数（上游 clearOpenFailures 同款）。
    TiebaSQLiteOpenValve.clear(databaseURL.path)
    // [B9] 成功即清失败缓存与退避：旧实现只在重建路径清 openFailure，正常重试
    // 成功后仍留着旧文案，后续若再失败会被 lookup 报成上一次的错误。
    openFailure = nil
    openRetryNotBefore = nil
    openRetryBackoff = 0
    scheduleLegacyImportLocked(handle)
    return handle
  }

  func openOrThrowLocked() throws -> OpaquePointer {
    guard let db = openLocked() else {
      throw TiebaKvError.databaseUnavailable(openFailure ?? "unknown")
    }
    return db
  }

  /// 后台预热队列：只承担「首次 open」这一类一次性建库工作（建表 + WAL 切换 +
  /// 旧 MMKV 导入调度），不承载日常点查（日常调用点仍直接走本类的锁）。
  private static let prewarmQueue = DispatchQueue(
    label: "com.tiebalite.kv.prewarm",
    qos: .utility
  )

  /// 后台预热：把「首次 open（建库/建表/WAL/旧数据导入）」从启动主线程挪到
  /// 后台队列，await 返回时连接已就绪，主线程随后的点查不再触发开库。
  ///
  /// 原行为对照：旧实现第一次 `get()` 在主线程同步走 `openLocked`（sqlite3_open +
  /// CREATE TABLE + PRAGMA journal_mode=WAL + 等旧 MMKV 导入），冷启动首帧后的
  /// 首次偏好读会把这段 IO 全付在主线程上；现在由 TiebaAppBootstrap 在首帧后
  /// 先 await 本方法，主线程只等一次异步跳转。库不可用时同样只是一次失败返回
  /// （不设永久失败状态，后续调用照旧按 [B9] 重试）。
  ///
  /// [B5] 开库后如果调起了旧 MMKV 后台导入，这里不再 await 整份导入落库：
  /// 预热只需要「连接已打开、kv 表可用」，全量解码/压缩/upsert 在后台任务里
  /// 继续跑（导入窗口内的写由 legacyImportOverrides 保护）；导入完成会广播
  /// legacyImportDidFinishNotification 让偏好/页面刷新，避免启动被旧数据导入
  /// 时长拖住。需要等待导入落库的调用方仍可显式 await waitForLegacyImportIfNeeded()。
  static func prewarm() async {
    let store = shared
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      prewarmQueue.async {
        // withLock（scoped）而不是 lock()/unlock()：NSLock.lock() 带 noasync 标注，
        // 不能出现在异步上下文里（这里虽然只是包在同步队列块中，统一用 scoped API 更稳）。
        store.lock.withLock {
          _ = try? store.openOrThrowLocked()
        }
        continuation.resume()
      }
    }
  }

  /// 写路径的公共前置：打开库（首次打开会调度旧 MMKV 后台导入）并返回句柄。
  /// [B5] 不再等导入完成：导入窗口内的新写由 legacyImportOverrides 保护，
  /// 旧值不会覆盖新值（原来在这里 unlock→DispatchGroup.wait→lock，导入慢时
  /// 直接卡住同步调用方）。调用方须已持 lock。
  func writableHandleLocked() throws -> OpaquePointer {
    try openOrThrowLocked()
  }

  /// WAL：两条连接读写同一库时读不阻塞写。单条 PRAGMA，失败只记日志——
  /// 回滚日志模式下靠 busy_timeout 也能跑，只是写-写撞车时表现为等待。
  /// 排在下面 scheduleLegacyImportLocked 之前：导入是写事务，journal_mode
  /// 切不动的时机就是在写事务里。
  /// `synchronous=NORMAL`（WAL 的标准搭配）**不在这里设**：它随开库档位由
  /// TiebaSQLiteCore.open(profile: .keyValueStore) 一处给出，见那边的 Profile 注释。
  func enableWALLocked(_ db: OpaquePointer) {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, "PRAGMA journal_mode = WAL;", -1, &statement, nil) == SQLITE_OK,
          let statement else { return }
    defer { sqlite3_finalize(statement) }
    if sqlite3_step(statement) == SQLITE_ROW {
      let mode = TiebaSQLiteCore.columnString(statement, 0) ?? "unknown"
      if mode.lowercased() != "wal" {
        Self.log.notice("journal_mode=\(mode, privacy: .public) (WAL 未生效，并发写可能等待)")
      }
    }
  }
}
