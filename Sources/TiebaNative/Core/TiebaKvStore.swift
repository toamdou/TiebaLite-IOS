// TiebaKvStore —— 同步键值存储（替代 react-native-mmkv，顺带拔掉 nitro-modules）
//
// 2026-09-12：react-native-mmkv v4 是 App 内最后一个 nitro-modules 消费者
// （包清单见 review-reports/nitro-usage-eval-2026-08-26.md），整包删除后 KV 层
// 由本文件接管。JS 门面签名不变（src/services/storage/unifiedDb.ts 的
// kvGetSync / kvSetSync / kvRemoveSync / kvBatchSync / getAllKeysSync /
// clearAllKvSync），偏好、账号元数据、屏蔽列表、各类磁盘缓存等消费方零改动。
//
// 为什么落回统一 SQLite（tiebalite.db）的 kv 表，而不是 UserDefaults / 新开库：
// 1. 全 App 只留一个存储系统。kv 表本来就是这套键值层的家：2026-08-25 有过一次
//    「SQLite kv 表 → MMKV」的搬运（unifiedDb.ts 的 drainSqliteKvTableIntoMmkv…），
//    现在把方向反过来就行——表结构 / 迁移标记 / clear 语义全部沿用，不新增数据槽；
// 2. UserDefaults/plist 是第二个并行存储（无事务、无跨进程一致语义，还要再写一份
//    导入导出与清理逻辑），与「收敛到单一存储」的目标相悖；
// 3. 库文件与 JS 侧 expo-sqlite 打开的是同一个（$(Documents)/SQLite/tiebalite.db）：
//    search_history / visit_history 仍在同一库里，kv 只是其中一张表——不引入第二个
//    文件、第二套备份/清理路径。
//
// ⚠️ 因此本文件与 expo-sqlite 各持一条到同一文件的连接，靠三件事避免互相打脸：
//   a. 打开即设 busy_timeout：短事务撞锁时等待，而不是直接 SQLITE_BUSY 失败；
//   b. 双方各自 best-effort 打开 WAL（读不阻塞写；任一连接成功即对库文件生效）；
//   c. 本文件所有写都是单条语句的短事务（批量走一个显式事务），不长时间持锁。
//
// 数据迁移（旧 MMKV 文件 → kv 表；一次性、幂等、非破坏）：
//   旧数据在 $(Documents)/mmkv/tiebalite.kv（+ .crc）。MMKV 代码删除后没人能读它，
//   所以这里按 MMKVCore 2.4.0 的落盘格式自带一个只读解析器（见 LegacyMmkvFile）：
//   主文件头 4 字节后是数据区，数据区是 protobuf 风格 varint 长度前缀的 key/value
//   串（值是 UTF-8 文本，长度 0 = 墓碑即删除），完整性用 .crc 里的 CRC32(zlib)
//   校验，校验不过按 MMKV::checkDataValid 的顺序退回 lastConfirmed 快照。
//   导入只在标记键 @tiebalite:mmkv_import_v1 不存在时跑一次，逐条按文件顺序 apply
//   （后写覆盖先写，与 MMKV 内存字典的语义一致），数据与标记同事务提交。
//   ⚠️ 导入成功后旧文件**删除**（本轮存储收尾 item 5，见 discardLegacyMmkvFilesLocked）：
//   MMKV 读代码已删、旧版本安装包也不会再有读路径，留盘只剩两个坏处——Documents
//   里的旧凭据/历史副本会跟着 iCloud/iTunes 备份离开设备，且 SQLite 库一旦被
//   open valve 删库重建（标记随库消失），下次启动会把旧数据重新灌回来（「清空
//   复活」）。失败/解码失败时保留原样重试，并给目录打「不参与备份」兜底。
//   标记还负责防「清空复活」——kvClear 全清时强制保留它（见 clear）。
//   ⚠️ 解析失败（文件损坏/格式不符）**不写标记**：宁可下次启动再试，也不把
//   「没导成功」记成「已导入」，否则用户的账号/偏好就永久丢了。
//
// ⚠️ 导入在后台执行（2026-09-13 起）：首帧不再被「开库 + 建表 + 全量解码」
//   阻塞。标记命中 / 旧文件不存在仍是同步快路径；确需全量解码时置
//   legacyImportState = .running，后台完成 upsert。
//   B5（2026-12，安全/并发收尾）：写路径**不再** unlock→DispatchGroup.wait→lock
//   地等导入完成（导入慢时会把 @JS 同步调用卡在锁外等待上）。语义靠两条保证：
//   - 导入窗口内的写（set/remove/batchWrite）把键登记进「覆盖键集合」，后台导入
//     直接跳过这些键——旧值不会盖掉窗口内刚写的新值；
//   - 导入窗口内的 clear 登记「抑制前缀/全量抑制」，导入跳过对应旧值——清空后
//     旧数据不会复活（与原来"先等导入再清"的结果一致，但不再阻塞）。
//   只有确实需要「导入已落库」的异步逻辑（prewarm）才 await 完成信号；
//   lookup() 在导入未完成/失败时对缺失键报 .unavailable 而非 .missing，
//   防止把"还没导进来"当成"确证为空"（purgeOrphanedSession 据此会删凭据）。
//
// 并发：SQLite 系统库是 serialized 线程模式，这里再用一把 NSLock 串行化
// 「同一条连接上的语句执行」。@JS 同步成员在 JS 线程被调用，读是主键索引点查
// （微秒级），不需要 MMKV 那样的 mmap 常驻。
// （保留 NSLock + @unchecked Sendable：所有可变状态（连接句柄、失败标记、导入
//   状态与覆盖键集合）都归 `lock` 保护；导入完成信号用 CheckedContinuation
//   在锁外 resume，不需要 Mutex 的闭包模型。见 22-接线报告的说明。）
//
// 大值压缩（本次接线）：kv 值 ≥512 字节、且 gzip+base64 确实比原文更小时，
// 存成 "\u{01}gz:" + base64(gzip(utf8))，读侧按前缀识别后解压。
// 没有前缀 = 明文（旧版本写的就是明文，这条读路径是老数据的命）；有前缀却解不开
// = 这一行坏了：get 如实返回 nil，lookup 报 .unavailable（**不** fail-open 当明文
// 返回，也不报成「确证为空」——破坏性调用方会拿空数据覆盖用户那一份）。
// 标记是控制字符，业务值不会以它开头，因此不动 schema、不加列；
// 小值与压不动的值字节完全不变，旧数据与旧 MMKV 导入照读。
// ⚠️ 单向兼容：新版写的压缩值，降级回旧版本会读成乱码（22-接线报告已注明）。
import Foundation
import SQLite3
import Dispatch
import os

/// 跨桥错误：@JS throws 成员的 errorDescription 会成为 JS 侧 Error.message
/// （与 TiebaCookieError 同义，1.0 Function 的抛出也走同一条路）。
enum TiebaKvError: LocalizedError {
  case databaseUnavailable(String)
  case statementFailed(String)
  case invalidBatchEntry
  /// 事务失败**且**回滚也失败：连接已作废（下次调用重开），两个原因都带出来
  /// ——original 是调用方要处理的业务错误，rollback 是排查用的现场信息。
  case transactionRollbackFailed(original: String, rollback: String)

  var errorDescription: String? {
    switch self {
    case .databaseUnavailable(let detail):
      return "KV store unavailable: \(detail)"
    case .statementFailed(let detail):
      return "KV statement failed: \(detail)"
    case .invalidBatchEntry:
      return "kvBatchWrite entries must be { key: string, value: string | null }"
    case .transactionRollbackFailed(let original, let rollback):
      return "KV transaction failed (\(original)) and ROLLBACK failed (\(rollback)); "
        + "connection discarded, next call reopens"
    }
  }
}

/// 读结果三态（112）：missing 才是「确证不存在/为空」，unavailable 表示读不出来
/// ——库不可用、打开失败（含退避窗口内）、旧 MMKV 导入还没完成/失败（缺失键未必真缺失）。
/// get() 沿用 nil 合并两态；需要区分的地方（清理、账号列表重写）用 lookup()。
enum TiebaKvReadResult {
  case value(String)
  case missing
  case unavailable(String)
}

/// 同步 KV。实例被 JS 桥线程（@JS 同步成员）长期共享，故 @unchecked Sendable：
/// 全部可变状态是 SQLite 连接句柄、失败标记与导入状态，都归 `lock` 保护；
/// 其余存储属性是初始化后不变的 let。@unchecked 是如实的「手动串行化」声明。
final class TiebaKvStore: @unchecked Sendable {
  static let shared = TiebaKvStore()

  /// 库文件：与 unifiedDb.ts 的 DB_NAME 一致。expo-sqlite 把相对库名解析到
  /// $(Documents)/SQLite/<name>（见其 pathUtils.createDatabasePath +
  /// defaultDatabaseDirectory），本文件必须落在同一个绝对路径上。
  /// 安全审计 S4：库目录的 iCloud/iTunes 备份排除与库文件数据保护统一由
  /// TiebaSQLiteCore.open（TiebaSQLite.swift）在建目录/开库时处理——本文件与
  /// expo-sqlite 都走同一路径，避免两处各设一遍。旧 MMKV 文件在库目录之外
  /// （Documents/mmkv），是导入成功后仍保留的历史遗留副本；本次收尾不删除、
  /// 也不扩范围给它加备份排除（见 K2 报告「残留风险」）。
  private static let databaseDirectory = "SQLite"
  private static let databaseName = "tiebalite.db"

  /// 旧 MMKV 实例：createMMKV({ id: 'tiebalite.kv' })。react-native-mmkv 的
  /// HybridMMKVPlatformContext 在 Documents 下拼 "mmkv"，文件名就是 mmapID。
  private static let legacyMmkvDirectory = "mmkv"
  private static let legacyMmkvID = "tiebalite.kv"

  /// 一次性导入标记（存 kv 表自身）。内部记账键：JS 不感知，kvClear 全清时
  /// 强制保留——否则清空数据后下次启动会把旧 MMKV 文件重新灌回来（清空复活）。
  static let legacyImportFlagKey = "@tiebalite:mmkv_import_v1"

  /// 孤儿登录态清理标记（Keychain 凭据存活但沙盒被清空的卸载重装场景）：
  /// 与导入标记同理，属"一次性迁移标记"，清数据时同样必须保留。
  static let orphanPurgeFlagKey = "@tiebalite:orphan_purge_v1"

  /// 任何"全清/重置"都必须保留的内部标记键：删掉它们会让一次性迁移重新执行
  /// （旧 MMKV 复活、或重跑孤儿登录态清理）。
  static let internalMarkerKeys: [String] = [legacyImportFlagKey, orphanPurgeFlagKey]

  /// 关键事件日志（导入结果/降级警告；低频，不刷屏）。
  private static let log = Logger(subsystem: "com.tiebalite.app", category: "kv")

  private let lock = NSLock()
  private var database: OpaquePointer?
  /// 最近一次打开失败的描述（**只作报错文案，不再当粘滞闸**）：写路径把它抛给
  /// JS，lookup() 回 .unavailable 的原因也读它。
  ///
  /// [B9] 旧实现失败一次就往这里赋值、`openLocked()` 见到非 nil 直接短路：锁屏
  /// 瞬间的 EPERM/EACCES 或一次瞬时锁竞争就能让本进程**永久**失去 KV（偏好/账号
  /// 元数据全程读空、写全抛），体验上就是"数据丢了"。现在失败可重试，只有可计数
  /// 的真失败才在 `openRetryNotBefore` 的退避窗口内不再撞磁盘（见 openLocked）。
  private var openFailure: String?
  /// 打开失败后的退避截止时刻（`DispatchTime` 单调时钟，不受系统对时影响）。
  /// nil = 可立即重试。
  private var openRetryNotBefore: DispatchTime?
  /// 当前退避时长（秒）：连续失败翻倍，上限 openRetryBackoffCap，打开成功清零。
  private var openRetryBackoff: TimeInterval = 0
  /// 退避起点（秒）。数值选小：退避只为挡"每次 kv 调用都同步撞一遍 sqlite3_open"
  /// 的热路径浪费，不能挡住瞬时故障恢复后的正常读写 —— 0.5s 足够让一次瞬时故障
  /// 在下次交互前过去。
  private static let openRetryBackoffInitial: TimeInterval = 0.5
  /// 退避上限（秒）：8s 后不再翻倍，仍持续重试（只降频、不放弃）。
  private static let openRetryBackoffCap: TimeInterval = 8

  /// 连接级语句缓存（11-06 的三条语句 → 现在的 LRU，见 TiebaStatementCache）：
  /// `get`/`set`/`remove`/`scan`/`keys`/`clear` 这些热路径不再每次
  /// `prepare → step → finalize`，而是从缓存借还。与连接同生共死：开库成功后
  /// 登记到 `TiebaStatementCaches`，关闭入口（closeConnectionLocked）先 uninstall
  /// 再 close —— 语句内嵌指向连接，连接先关就是 use-after-free，而 close_v2
  /// 遇到未 finalize 的语句只会把关闭推迟、不报错。容量 12：本类用到的常量 SQL
  /// 共 7 条左右（clear/scan 的文本随参数个数变化），留一倍余量。
  private let statementCache = TiebaStatementCache(capacity: 12, label: "kv")

  /// 旧 MMKV 导入状态（见文件头）。idle → running → done / failed 单向流转；
  /// failed 本进程不重试（下次启动再来），但 lookup 会如实报 unavailable。
  private enum LegacyImportState {
    case idle
    case running
    case done
    case failed
  }

  private var legacyImportState = LegacyImportState.idle
  /// [B5] 导入窗口内被写方动过的键：后台导入按文件顺序 apply 时跳过它们，
  /// 否则旧 MMKV 里的旧值会把窗口内刚写的新值盖回去（原实现靠"写等导入"避免，
  /// 但那种等法会在 @JS 线程上阻塞）。锁保护，导入完成后清空。
  private var legacyImportOverrides: Set<String> = []
  /// [B5] 导入窗口内发生过 clear：全清置 true，前缀清记前缀。导入跳过命中的旧值，
  /// 保证"清空不复活"与原来"先等导入再清"的结果一致。
  private var legacyImportSuppressedAll = false
  private var legacyImportSuppressedPrefixes: [String] = []
  /// [B5] 等导入完成的异步等待者（prewarm 等）。完成时在锁外 resume，
  /// 恢复的调用方可能立刻再调本类接口，持锁 resume 会撞不可重入的 NSLock。
  private var legacyImportWaiters: [CheckedContinuation<Void, Never>] = []

  private init() {}

  // MARK: - 对外 API（全部同步；调用方在锁内收敛）

  /// 读一个键。不存在 → nil；库不可用/语句失败也 → nil。
  /// 读不抛错是刻意的：kv 读遍布启动链路（clientId / uid / 账号列表 / 偏好），
  /// 一次磁盘级故障不该把无关流程一起打断；写路径才抛错（写失败必须被看见）。
  func get(key: String) -> String? {
    lock.withLock {
      guard let db = openLocked() else { return nil }
      return queryStringLocked(db, key: key)
    }
  }

  /// 读一个键并区分「确证没有」与「读不出来」（112）。会做破坏性决策的调用方
  /// （孤儿会话清理、账号列表重写）必须用它，不能拿 get() == nil 当空。
  func lookup(key: String) -> TiebaKvReadResult {
    lock.withLock {
      guard let db = openLocked() else {
        return .unavailable(openFailure ?? "database unavailable")
      }
      switch readKeyLocked(db, key: key) {
      case .value(let value):
        return .value(value)
      case .unreadable(let reason):
        // 行在、值解不开（压缩值坏了 / 语句失败）：这**不是**「确证为空」。
        // 消费方的破坏性决策（账号列表重写、孤儿登录态清理）必须看到「读不出来」，
        // 否则会拿空数据覆盖掉用户真正的那一份（112 的教训）。
        return .unavailable(reason)
      case .missing:
        break
      }
      switch legacyImportState {
      case .running:
        return .unavailable("legacy mmkv import in progress")
      case .failed:
        return .unavailable("legacy mmkv import failed")
      case .idle, .done:
        return .missing
      }
    }
  }

  /// 写一个键（upsert）。失败抛错。
  /// [B5] 导入窗口内写完即登记覆盖键（见 legacyImportOverrides），不再等导入。
  func set(key: String, value: String) throws {
    lock.lock()
    defer { lock.unlock() }
    let db = try writableHandleLocked()
    try upsertLocked(db, key: key, value: value)
    recordLegacyImportOverridesLocked([key])
  }

  /// 删一个键。删不存在的键是 no-op（与 MMKV remove 一致）。失败抛错。
  func remove(key: String) throws {
    lock.lock()
    defer { lock.unlock() }
    let db = try writableHandleLocked()
    try deleteLocked(db, key: key)
    recordLegacyImportOverridesLocked([key])
  }

  /// 全部键（含内部标记键，与 MMKV getAllKeys 同形）。前缀过滤/排序留在 JS
  /// 门面（getAllKeysSync 的 .filter(...).sort()），这里只管取全量。
  /// 库不可用 → 空数组（读语义，同上）。
  func allKeys() -> [String] {
    lock.withLock {
      guard let db = openLocked() else { return [] }
      return keysLocked(db, sql: "SELECT key FROM kv;", bind: { _ in })
    }
  }

  /// 前缀键（屏蔽列表这类逐项键的读取）：走 substr 比较而不是全表取回再
  /// Swift 侧 hasPrefix 过滤（116）。库不可用/导入未完成 → 空数组。
  func keys(prefix: String) -> [String] {
    lock.withLock {
      guard let db = openLocked() else { return [] }
      return keysLocked(db, sql: "SELECT key FROM kv WHERE substr(key, 1, ?1) = ?2;") { statement in
        // substr 第三参按 Unicode 码点算，与 prefix.unicodeScalars.count 对齐。
        TiebaSQLiteCore.bind(statement, 1, prefix.unicodeScalars.count)
        TiebaSQLiteCore.bind(statement, 2, prefix)
      }
    }
  }

  /// 前缀键值对一次取回（屏蔽列表读取的主路径）：GLOB 'prefix*' 前缀模式会被
  /// 查询计划器转成主键索引的 range 扫描（BINARY 排序），一条语句替代
  /// keys(prefix:) + 逐键 get 的 N+1（每次 get 一轮 prepare/step/finalize）。
  /// prefix 不得含 GLOB 通配符（*?[，当前调用方都是固定 ASCII 前缀）。
  /// 库不可用/导入未完成 → 空数组。
  func scan(prefix: String) -> [(key: String, value: String)] {
    lock.withLock {
      guard let db = openLocked() else { return [] }
      guard let statement = cachedStatementLocked(
        db,
        sql: "SELECT key, value FROM kv WHERE key GLOB ?1 ORDER BY key;"
      ) else { return [] }
      defer { Self.recycle(statement) }
      TiebaSQLiteCore.bind(statement, 1, prefix + "*")
      var result: [(key: String, value: String)] = []
      while sqlite3_step(statement) == SQLITE_ROW {
        // 解不开的行直接跳过（scan 的契约是"可用的键值对"）。
        if let key = TiebaSQLiteCore.columnString(statement, 0),
          let raw = TiebaSQLiteCore.columnString(statement, 1),
          let value = Self.decodeValue(raw)
        {
          result.append((key, value))
        }
      }
      return result
    }
  }

  /// 批量写（旧 kvBatchSync 的语义：value == nil = 删除）。整批一个事务：
  /// 半途失败回滚整批，不会出现「前几条生效、后几条丢失」。
  func batchWrite(_ writes: [(key: String, value: String?)]) throws {
    lock.lock()
    defer { lock.unlock() }
    let db = try writableHandleLocked()
    try inTransactionLocked(db) {
      for write in writes {
        if let value = write.value {
          try self.upsertLocked(db, key: write.key, value: value)
        } else {
          try self.deleteLocked(db, key: write.key)
        }
      }
    }
    // [B5] 提交成功后才登记：整批回滚时这些键并没有被窗口内写过，导入照常。
    recordLegacyImportOverridesLocked(writes.map(\.key))
  }

  /// 清理。prefix == nil = 全清；否则只删该前缀的键。
  /// preserveKeys 之外，内部标记键（旧 MMKV 导入标记、孤儿登录态清理标记）
  /// **永远**保留：全清后又
  /// 从旧文件把数据灌回来是明确的 bug（unifiedDb.ts 的旧注释叫「清空复活」）。
  /// 失败抛错（这是用户显式动作，不能假装成功）。
  func clear(prefix: String?, preserveKeys: [String]) throws {
    lock.lock()
    defer { lock.unlock() }
    // [B5] 不再等导入完成（原来 unlock→wait→lock 会卡 @JS 线程）；改为在导入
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

  // MARK: - 打开 / 建表 / WAL / 导入调度

  private var documentsURL: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
  }

  private var databaseURL: URL {
    documentsURL
      .appendingPathComponent(Self.databaseDirectory, isDirectory: true)
      .appendingPathComponent(Self.databaseName)
  }

  private var legacyMmkvURL: URL {
    documentsURL
      .appendingPathComponent(Self.legacyMmkvDirectory, isDirectory: true)
      .appendingPathComponent(Self.legacyMmkvID)
  }

  /// 旧文件删除队列（item 5）：成功路径的后台清理不占 KV 锁、不挡 @JS 同步调用方。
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
  private func discardLegacyMmkvFilesLocked(reason: String) {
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
  private func markLegacyMmkvDirectoryExcludedFromBackup() {
    var directory = legacyMmkvURL.deletingLastPathComponent()
    guard FileManager.default.fileExists(atPath: directory.path) else { return }
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? directory.setResourceValues(values)
  }

  /// 懒打开（首次调用发生在 JS 线程，@JS 同步成员）。返回 nil = 库不可用，
  /// 原因记在 openFailure / 日志里。建表/导入失败也走 catch：连接必须关掉并把
  /// database 复原，否则下次调用会拿一条半初始化的句柄继续用。
  ///
  /// [B9] 失败**不再粘滞**：只有 `openRetryNotBefore` 的退避窗口内才直接返回 nil，
  /// 窗口一过立即重试（成功即清退避与失败描述）；锁屏 EPERM/EACCES、fd 打满、
  /// ENOSPC/EAGAIN 这类瞬时错误连退避都不设 —— 下次调用立刻重试。
  private func openLocked() -> OpaquePointer? {
    if let database { return database }
    if let notBefore = openRetryNotBefore, DispatchTime.now() < notBefore {
      // 退避窗口内：不再撞磁盘。openFailure 保留上次原因（写路径照旧抛给 JS）。
      return nil
    }
    // 退避到点（或从未退避）：清掉窗口再试 —— 失败分支会重新设置它。
    openRetryNotBefore = nil
    return openDatabaseLocked()
  }

  /// 真正尝试打开一次（调用方已确认不在退避窗口内）。
  /// 失败时按错误类型决定是否设置退避：可计数失败 0.5s 起翻倍，瞬时失败不设。
  private func openDatabaseLocked() -> OpaquePointer? {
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
  private func scheduleRetryBackoffLocked(systemErrno: Int32) {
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
  private func rebuildLocked() -> OpaquePointer? {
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
  private func finishOpenLocked(_ handle: OpaquePointer) -> OpaquePointer? {
    database = handle
    // 语句缓存按句柄登记（与连接同生共死）：失败分支会走 closeConnectionLocked
    // 先 uninstall 再关句柄；成功时缓存随连接一直用到关闭。
    TiebaStatementCaches.install(statementCache, for: handle)
    // 表结构与 unifiedDb.ts 的 createSchemaAsync 逐字一致（同一张表，两边
    // 谁先建都得到同一形状；列/约束不同会在这里暴露成 SQL 错误而不是静默分歧）。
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

  private func openOrThrowLocked() throws -> OpaquePointer {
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
  /// [B5] 开库后如果调起了旧 MMKV 后台导入，这里再 await 导入落库：预热是异步的，
  /// 等它不阻塞任何同步调用（原来每个写操作都要在锁里同步等）。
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
    await waitForLegacyImportIfNeeded()
  }

  /// 写路径的公共前置：打开库（首次打开会调度旧 MMKV 后台导入）并返回句柄。
  /// [B5] 不再等导入完成：导入窗口内的新写由 legacyImportOverrides 保护，
  /// 旧值不会覆盖新值（原来在这里 unlock→DispatchGroup.wait→lock，导入慢时
  /// 直接卡住 @JS 同步调用方）。调用方须已持 lock。
  private func writableHandleLocked() throws -> OpaquePointer {
    try openOrThrowLocked()
  }

  /// WAL：两条连接读写同一库时读不阻塞写。单条 PRAGMA，失败只记日志——
  /// 回滚日志模式下靠 busy_timeout 也能跑，只是写-写撞车时表现为等待。
  /// 排在下面 scheduleLegacyImportLocked 之前：导入是写事务，journal_mode
  /// 切不动的时机就是在写事务里。
  /// `synchronous=NORMAL`（WAL 的标准搭配）**不在这里设**：它随开库档位由
  /// TiebaSQLiteCore.open(profile: .keyValueStore) 一处给出，见那边的 Profile 注释。
  private func enableWALLocked(_ db: OpaquePointer) {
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

  /// 首次导入调度（见文件头）：标记命中 / 旧文件不存在是同步快路径，全量解码
  /// 排后台。调用方须已持有 lock。
  private func scheduleLegacyImportLocked(_ db: OpaquePointer) {
    guard legacyImportState == .idle else { return }
    // 稳态零成本：标记命中就结束（一次主键点查）。
    if queryStringLocked(db, key: Self.legacyImportFlagKey) != nil {
      legacyImportState = .done
      // item 5：导入早已完成但旧文件可能因崩溃/旧版本留在盘上，补一次清理（幂等）。
      discardLegacyMmkvFilesLocked(reason: "legacy import flag present")
      return
    }
    guard FileManager.default.fileExists(atPath: legacyMmkvURL.path) else {
      // 全新安装（没有旧文件）：直接落标记，免得每次启动都 stat。
      writeImportFlagLocked(db, count: 0, note: "no-legacy-file")
      legacyImportState = .done
      return
    }
    legacyImportState = .running
    // 导入窗口内（或失败后）文件会留在盘上：先打备份排除，成功后再删。
    markLegacyMmkvDirectoryExcludedFromBackup()
    let mainFile = legacyMmkvURL
    let metaFile = URL(fileURLWithPath: mainFile.path + ".crc")
    Task.detached(priority: .utility) { [weak self] in
      guard let self else { return }
      // 解码（读盘 + CRC32）在锁外做；只有 upsert 事务持锁。
      let entries = LegacyMmkvFile.decode(mainFile: mainFile, metaFile: metaFile)
      // 用 scoped 的 withLock 而不是 lock()/unlock()：Swift 6 里 NSLock.lock() 被
      // 标成 noasync，在 Task.detached 的异步上下文直接调会编译失败。
      let waiters = self.lock.withLock {
        self.finishLegacyImportLocked(entries: entries)
      }
      // [B5] 锁外 resume：续体恢复后可能立刻回调本类接口，而 NSLock 不可重入。
      for waiter in waiters { waiter.resume() }
    }
  }

  /// 导入任务收尾（调用方须已持 lock）：落状态、清覆盖/抑制登记、摘下等待者。
  /// 返回的等待者必须由调用方在**锁外** resume。解码失败不写标记（下次启动重试）。
  private func finishLegacyImportLocked(
    entries: [(key: String, value: String?)]?
  ) -> [CheckedContinuation<Void, Never>] {
    if let entries {
      if let failure = applyLegacyEntriesLocked(entries) {
        // 事务没提交（数据与标记都没落），保持旧文件原样，下次启动重试。
        // failure 里已区分"回滚成功"与"回滚也失败、连接已作废"。
        legacyImportState = .failed
        Self.log.error("legacy mmkv import failed: \(failure, privacy: .public)")
      } else {
        Self.log.notice("imported \(entries.count, privacy: .public) legacy mmkv entries into kv table")
        legacyImportState = .done
        // item 5：数据与标记同事务已落库，旧 MMKV 文件不再需要（后台删除，幂等）。
        discardLegacyMmkvFilesLocked(reason: "imported \(entries.count) entries")
      }
    } else {
      // ⚠️ 解析失败不写标记：下次启动再试，绝不把「没导成功」记成「已导入」。
      Self.log.error("legacy mmkv decode failed; keeping files and retrying on next launch")
      legacyImportState = .failed
    }
    // 覆盖/抑制登记只在导入窗口内有意义：窗口结束（成功或失败）即清空。
    // 失败时本进程不再重试（下次启动重来），旧的登记留着只会占内存。
    legacyImportOverrides.removeAll()
    legacyImportSuppressedAll = false
    legacyImportSuppressedPrefixes.removeAll()
    let waiters = legacyImportWaiters
    legacyImportWaiters.removeAll()
    return waiters
  }

  /// [B5] 导入窗口内的写登记（调用方须已持 lock）：后台导入 apply 时跳过这些键，
  /// 旧 MMKV 里的旧值就不会盖掉窗口内刚写的新值。
  private func recordLegacyImportOverridesLocked(_ keys: [String]) {
    guard legacyImportState == .running, !keys.isEmpty else { return }
    legacyImportOverrides.formUnion(keys)
  }

  /// [B5] 导入窗口内的 clear 登记（调用方须已持 lock，且 DELETE 已成功）：
  /// 全清 = 所有旧值都不许再导；前缀清 = 该前缀的旧值不许导（清空复活防护）。
  /// 效果等价于原来"先等导入完成再清"，但不再阻塞同步调用方。
  private func recordLegacyImportClearLocked(prefix: String?) {
    guard legacyImportState == .running else { return }
    if let prefix {
      legacyImportSuppressedPrefixes.append(prefix)
    } else {
      legacyImportSuppressedAll = true
      legacyImportSuppressedPrefixes.removeAll()
    }
  }

  /// 导入 apply 是否必须跳过该键（调用方须已持 lock，且处于导入事务内）。
  private func shouldSkipLegacyEntryLocked(_ key: String) -> Bool {
    if legacyImportSuppressedAll { return true }
    if legacyImportOverrides.contains(key) { return true }
    return legacyImportSuppressedPrefixes.contains { key.hasPrefix($0) }
  }

  /// 顺序敏感：MMKV 是 append-only 日志，同一个键可能先写后删（或反过来），
  /// 按文件顺序 apply 才与它的内存字典一致（后写覆盖先写）。调用方须已持 lock。
  /// [B5] 导入窗口内被写方/清理动过的键跳过（见 legacyImportOverrides 与抑制登记），
  /// 保证旧值不覆盖新值、已清数据不复活。
  /// 返回 nil = 成功；否则是失败描述（回滚失败时还带连接已作废的说明）。
  private func applyLegacyEntriesLocked(_ entries: [(key: String, value: String?)]) -> String? {
    guard let db = database else { return "database closed before import" }
    var skipped = 0
    for entry in entries where shouldSkipLegacyEntryLocked(entry.key) {
      skipped += 1
    }
    do {
      try inTransactionLocked(db) {
        for entry in entries where !self.shouldSkipLegacyEntryLocked(entry.key) {
          if let value = entry.value {
            try self.upsertLocked(db, key: entry.key, value: value)
          } else {
            try self.deleteLocked(db, key: entry.key)
          }
        }
        self.writeImportFlagLocked(db, count: entries.count, skipped: skipped, note: nil)
      }
      if skipped > 0 {
        Self.log.notice(
          "legacy mmkv import skipped \(skipped, privacy: .public) keys written during import"
        )
      }
      return nil
    } catch {
      return (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
  }

  /// 标记与数据同事务写入：要么「数据 + 已导入」一起可见，要么都不可见。
  /// [B5] skipped = 导入窗口内被写方覆盖/清理掉、主动跳过的条目数（只记账）。
  private func writeImportFlagLocked(
    _ db: OpaquePointer,
    count: Int,
    skipped: Int = 0,
    note: String?
  ) {
    let timestamp = Int(Date().timeIntervalSince1970 * 1000)
    var noteSuffix = note.map { ",\"note\":\"\($0)\"" } ?? ""
    if skipped > 0 {
      noteSuffix += ",\"skipped\":\(skipped)"
    }
    let value = "{\"migratedAt\":\(timestamp),\"count\":\(count)\(noteSuffix)}"
    do {
      try upsertLocked(db, key: Self.legacyImportFlagKey, value: value)
    } catch {
      // 标记写失败不是致命：下次启动导入会重跑，而 upsert/墓碑的语义保证
      // 重跑是幂等的（同值覆盖、删除重复执行结果相同）。
      Self.log.error("failed to persist legacy import flag")
    }
  }

  /// [B5] 异步等旧 MMKV 导入完成：原实现让每个写操作在锁内
  /// unlock→DispatchGroup.wait→lock 地同步等，导入慢时把 @JS 调用方卡在锁外。
  /// 现在只有确实要「导入已落库」的异步逻辑（prewarm）才 await 这里；
  /// 不在导入中则立即返回，不占锁、不阻塞。
  static func waitForLegacyImportIfNeeded() async {
    let store = shared
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      // scoped 加锁：NSLock.lock() 是 noasync API，不能在异步函数体里直接调。
      // 续体必须出锁后 resume（持锁 resume 会让恢复的调用方撞不可重入的 NSLock）。
      let needsWait = store.lock.withLock { () -> Bool in
        let running = store.legacyImportState == .running
        if running {
          store.legacyImportWaiters.append(continuation)
        }
        return running
      }
      if !needsWait {
        continuation.resume()
      }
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
  private func cachedStatementLocked(_ db: OpaquePointer, sql: String) -> OpaquePointer? {
    statementCache.prepare(db, sql)
  }

  /// 复用语句的收尾：`reset` 复位到可再次 step，`clear_bindings` 清掉上一轮绑定的
  /// 参数（不 clear 的话，某轮少绑一个参数就会静默沿用上一次的值）。
  private static func recycle(_ statement: OpaquePointer) {
    sqlite3_reset(statement)
    sqlite3_clear_bindings(statement)
  }

  /// 单键读取的结果：行不在 / 值可解 / **行在但值解不开**。
  /// 第三态只给 lookup 用（见下）；get 只关心「能不能给出值」。
  private enum KeyReadOutcome {
    case missing
    case value(String)
    case unreadable(String)
  }

  /// 单键读取。区分「确证没有这一行」与「这一行读不出来」——压缩值（\u{01}gz: 前缀）
  /// 解不开时若报成前者，破坏性调用方会把坏行当空数据写回（丢的是用户数据）。
  private func readKeyLocked(_ db: OpaquePointer, key: String) -> KeyReadOutcome {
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
  private func queryStringLocked(_ db: OpaquePointer, key: String) -> String? {
    if case .value(let value) = readKeyLocked(db, key: key) { return value }
    return nil
  }

  private func keysLocked(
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

  private func upsertLocked(_ db: OpaquePointer, key: String, value: String) throws {
    guard let statement = cachedStatementLocked(db, sql: Self.upsertKeySQL) else {
      throw TiebaKvError.statementFailed(TiebaSQLiteCore.errorMessage(db))
    }
    defer { Self.recycle(statement) }
    TiebaSQLiteCore.bind(statement, 1, key)
    TiebaSQLiteCore.bind(statement, 2, Self.encodeValue(value))
    guard sqlite3_step(statement) == SQLITE_DONE else {
      throw TiebaKvError.statementFailed(TiebaSQLiteCore.errorMessage(db))
    }
  }

  private func deleteLocked(_ db: OpaquePointer, key: String) throws {
    guard let statement = cachedStatementLocked(db, sql: Self.deleteKeySQL) else {
      throw TiebaKvError.statementFailed(TiebaSQLiteCore.errorMessage(db))
    }
    defer { Self.recycle(statement) }
    TiebaSQLiteCore.bind(statement, 1, key)
    guard sqlite3_step(statement) == SQLITE_DONE else {
      throw TiebaKvError.statementFailed(TiebaSQLiteCore.errorMessage(db))
    }
  }

  /// BEGIN IMMEDIATE：立刻拿写锁（与 expo-sqlite 的写事务排队而不是等 COMMIT
  /// 时才失败），失败回滚后把原始错误抛出去。
  ///
  /// ROLLBACK 也失败时**不能**把错误一丢了之：连接很可能仍停在事务里，下一次
  /// BEGIN IMMEDIATE 会永久报 "cannot start a transaction within a transaction"，
  /// 进程内所有 KV 写全部作废，而报错文案指向 BEGIN、与真因（回滚失败）无关。
  /// 所以这条连接直接作废（关闭 = 由 SQLite 自己回滚未完成的事务），下次调用重开。
  private func inTransactionLocked(_ db: OpaquePointer, _ work: () throws -> Void) throws {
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
  private func closeConnectionLocked(_ db: OpaquePointer) {
    // uninstall 会 finalize 缓存里的全部语句并摘掉注册表映射；顺序不能反。
    TiebaStatementCaches.uninstall(for: db)
    sqlite3_close_v2(db)
  }

  /// 作废连接：关闭句柄并清空字段，下次 openLocked() 重开。
  /// 刻意**不**写 openFailure —— 这不是"库打不开"，下次调用必须允许重试。
  /// 调用方须已持 lock；句柄不匹配时什么都不做（防御重复作废）。
  private func discardConnectionLocked(_ db: OpaquePointer) {
    guard database == db else { return }
    database = nil
    closeConnectionLocked(db)
  }
}

// MMKV 落盘格式的只读解析（MMKVCore 2.4.0）
//
// 依据（删包前从 ios/Pods/MMKVCore/Core 逐行核对，非猜测）：
//   - MMKV_IO.cpp readActualSize/loadFromFile：数据区 = 主文件偏移 Fixed32Size(=4)
//     起、长度 = 元信息 actualSize（version >= MMKVVersionActualSize(3)；更老
//     的文件长度写在主文件头 4 字节）；
//   - MMKVMetaInfo.hpp / MMKVMetaInfo::write：.crc 文件就是 MMKVMetaInfo 的
//     memcpy 落盘：crc(0) version(4) sequence(8) iv(12..27) actualSize(28)
//     lastActualSize(32) lastCRCDigest(36)；
//   - MiniPBCoder::writeRootObject/decodeOneMap + CodedInputData：数据区 =
//     varint(容器字节数) 后跟若干「varint(keyLen) keyBytes varint(valueLen)
//     valueBytes」，valueLen == 0 是墓碑（删除）；循环读到数据区结束；
//   - MMKV::checkFileCRCValid：CRC32(zlib, 初始 0) 覆盖数据区。
private enum LegacyMmkvFile {
  /// 主文件数据区偏移（MMKV.h 的 Fixed32Size / MMKVPredef.h pbFixed32Size）。
  static let dataOffset = 4
  /// .crc（MMKVMetaInfo）里的字段偏移。
  static let metaCRCOffset = 0
  static let metaVersionOffset = 4
  static let metaActualSizeOffset = 28
  static let metaLastActualSizeOffset = 32
  static let metaLastCRCOffset = 36
  /// version >= 3 时 actualSize 才在元信息里（MMKVVersionActualSize）。
  static let versionWithMetaActualSize: UInt32 = 3
  /// 版本号上限防御：未来格式变了就宁可判失败，也不按旧布局瞎读。
  static let versionSaneLimit: UInt32 = 64

  /// 返回 nil = 无法可信解码（文件缺失/损坏/CRC 全不匹配）。调用方据此
  /// 不写导入标记。解码成功时返回顺序敏感的 entry 序列（value == nil 为墓碑）。
  static func decode(mainFile: URL, metaFile: URL) -> [(key: String, value: String?)]? {
    guard let meta = try? Data(contentsOf: metaFile), meta.count >= metaLastCRCOffset + 4,
          let main = try? Data(contentsOf: mainFile), main.count > dataOffset else { return nil }

    let version = readUInt32(meta, metaVersionOffset)
    guard version <= versionSaneLimit else { return nil }

    // 空库是合法状态（写过又全删、或从未写过）：没有条目可导，返回空序列
    // （导入方落标记）。不能当损坏——否则空库设备每次启动都重试一遍。
    // 判定与 MMKV::readActualSize 一致：v3+ 看元信息，更老的看主文件头。
    if version >= versionWithMetaActualSize {
      if readUInt32(meta, metaActualSizeOffset) == 0 { return [] }
    } else if readUInt32(main, 0) == 0 {
      return []
    }

    // 候选数据长度按 MMKV checkDataValid 的顺序：
    //   1. 元信息 actualSize（正常路径）；
    //   2. 主文件头的老式长度（降级后再升级的库）；
    //   3. lastConfirmed 快照（上次写盘中途崩溃的恢复位置）。
    var candidates: [(size: Int, crc: UInt32)] = []
    if version >= versionWithMetaActualSize {
      candidates.append((Int(readUInt32(meta, metaActualSizeOffset)), readUInt32(meta, metaCRCOffset)))
      candidates.append((Int(readUInt32(main, 0)), readUInt32(meta, metaCRCOffset)))
      candidates.append(
        (Int(readUInt32(meta, metaLastActualSizeOffset)), readUInt32(meta, metaLastCRCOffset))
      )
    } else {
      candidates.append((Int(readUInt32(main, 0)), readUInt32(meta, metaCRCOffset)))
    }

    for candidate in candidates {
      let size = candidate.size
      guard size > 0, size + dataOffset <= main.count else { continue }
      // TiebaCrc32 就是 zlib 的 crc32(初始 0)，与 MMKV::checkFileCRCValid 同算法。
      // 切片用 rebasing 包一层，不复制数据（数据区可能有几十 MB）。
      let matches = main.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
        TiebaCrc32.checksum(
          UnsafeRawBufferPointer(rebasing: raw[dataOffset ..< (dataOffset + size)])
        ) == candidate.crc
      }
      guard matches else { continue }
      return decodePayload(main, offset: dataOffset, length: size)
    }
    return nil
  }

  /// 数据区 → 有序 entry 序列。格式不符返回 nil（宁可整体失败，不导入半截）。
  static func decodePayload(_ data: Data, offset: Int, length: Int) -> [(key: String, value: String?)]? {
    var reader = VarintReader(bytes: [UInt8](data[offset..<(offset + length)]))
    // 顶层容器头：MiniPBCoder 写容器的子项总字节数，decodeOneMap 在 position=0
    // 时先 readInt32() 跳过它。
    guard reader.readVarint32() != nil else { return nil }

    var entries: [(key: String, value: String?)] = []
    while reader.remaining > 0 {
      guard let keyLength = reader.readVarint32(), keyLength > 0, keyLength <= reader.remaining,
            let keyBytes = reader.readBytes(keyLength),
            let valueLength = reader.readVarint32(), valueLength >= 0, valueLength <= reader.remaining,
            let valueBytes = reader.readBytes(valueLength) else { return nil }
      let key = String(decoding: keyBytes, as: UTF8.self)
      // 长度 0 = 墓碑：键被删过，导入时要同样从目标表删掉（不是「跳过」）。
      let value = valueLength == 0 ? nil : String(decoding: valueBytes, as: UTF8.self)
      entries.append((key, value))
    }
    return entries
  }

  static func readUInt32(_ data: Data, _ offset: Int) -> UInt32 {
    UInt32(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) })
  }

  // 这里原先有一张手写的 CRC32 查表（0xEDB88320 + init/xorout 全 1），
  // 已删除并改用 Core/Binary/TiebaCrc32（zlib crc32，同一算法、同一起始值 0）。
  // 等价性用 4004 组随机向量逐位对拍过（见 docs/uikit-migration/22-接线-crypto-binary.md）。

  /// protobuf 风格 varint（CodedInputData::readRawVarint32 同款）。
  private struct VarintReader {
    let bytes: [UInt8]
    private var index = 0

    init(bytes: [UInt8]) {
      self.bytes = bytes
    }

    var remaining: Int { bytes.count - index }

    mutating func readVarint32() -> Int? {
      var result: UInt32 = 0
      var shift: UInt32 = 0
      for _ in 0..<5 {
        guard index < bytes.count else { return nil }
        let byte = bytes[index]
        index += 1
        result |= UInt32(byte & 0x7F) << shift
        if byte & 0x80 == 0 {
          // 长度/计数不该超过 Int32 正区间；越界按坏数据拒绝。
          return result <= UInt32(Int32.max) ? Int(result) : nil
        }
        shift += 7
      }
      return nil
    }

    mutating func readBytes(_ count: Int) -> [UInt8]? {
      guard count >= 0, count <= remaining else { return nil }
      let slice = Array(bytes[index..<(index + count)])
      index += count
      return slice
    }
  }
}
