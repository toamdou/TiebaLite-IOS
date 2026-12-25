// TiebaKvStore —— 同步键值存储（替代旧实现的第三方 KV 库及其模块依赖）
//
// 2026-09-12：旧版的第三方 KV 库是 App 内最后一个外部模块依赖的消费者
// （评估记录见 review-reports 目录），整包删除后 KV 层由本文件接管。
// 对外接口签名不变（旧实现的读 / 写 / 删 / 批量 / 键枚举 / 清空六个入口），
// 偏好、账号元数据、屏蔽列表、各类磁盘缓存等
// 消费方零改动。
//
// 为什么落回统一 SQLite（tiebalite.db）的 kv 表，而不是 UserDefaults / 新开库：
// 1. 全 App 只留一个存储系统。kv 表本来就是这套键值层的家：2026-08-25 有过一次
//    「SQLite kv 表 → MMKV」的搬运（旧实现的 drainSqliteKvTableIntoMmkv…），
//    现在把方向反过来就行——表结构 / 迁移标记 / clear 语义全部沿用，不新增数据槽；
// 2. UserDefaults/plist 是第二个并行存储（无事务、无跨进程一致语义，还要再写一份
//    导入导出与清理逻辑），与「收敛到单一存储」的目标相悖；
// 3. 库文件与 TiebaSQLite 的异步连接打开的是同一个（$(Documents)/SQLite/tiebalite.db）：
//    search_history / visit_history 仍在同一库里，kv 只是其中一张表——不引入第二个
//    文件、第二套备份/清理路径。
//
// ⚠️ 因此本文件与 TiebaSQLite 的异步连接各持一条到同一文件的连接，靠三件事避免互相打脸：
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
//   地等导入完成（导入慢时会把同步调用卡在锁外等待上）。语义靠两条保证：
//   - 导入窗口内的写（set/remove/batchWrite）把键登记进「覆盖键集合」，后台导入
//     直接跳过这些键——旧值不会盖掉窗口内刚写的新值；
//   - 导入窗口内的 clear 登记「抑制前缀/全量抑制」，导入跳过对应旧值——清空后
//     旧数据不会复活（与原来"先等导入再清"的结果一致，但不再阻塞）。
//   只有确实需要「导入已落库」的异步逻辑（prewarm）才 await 完成信号；
//   lookup() 在导入未完成/失败时对缺失键报 .unavailable 而非 .missing，
//   防止把"还没导进来"当成"确证为空"（purgeOrphanedSession 据此会删凭据）。
//
// 并发：SQLite 系统库是 serialized 线程模式，这里再用一把 NSLock 串行化
// 「同一条连接上的语句执行」。同步接口在调用线程执行，读是主键索引点查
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

/// 对调用方可见的错误：throws 接口的 errorDescription 会成为调用方拿到的 message
/// （与 TiebaCookieError 同义，抛出统一走同一条路）。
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

/// 同步 KV。实例被多个线程的同步调用长期共享，故 @unchecked Sendable：
/// 全部可变状态是 SQLite 连接句柄、失败标记与导入状态，都归 `lock` 保护；
/// 其余存储属性是初始化后不变的 let。@unchecked 是如实的「手动串行化」声明。
final class TiebaKvStore: @unchecked Sendable {
  static let shared = TiebaKvStore()

  /// 库文件：与旧实现的库名一致（TiebaSQLite 的数据库名同源）。旧实现把相对
  /// 库名解析到 $(Documents)/SQLite/<name>（见其路径解析逻辑），本文件必须落在
  /// 同一个绝对路径上。
  /// 安全审计 S4：库目录的 iCloud/iTunes 备份排除与库文件数据保护统一由
  /// TiebaSQLiteCore.open（TiebaSQLite.swift）在建目录/开库时处理——本文件与
  /// TiebaSQLite 的异步连接都走同一路径，避免两处各设一遍。旧 MMKV 文件在库目录之外
  /// （Documents/mmkv），是导入成功后仍保留的历史遗留副本；本次收尾不删除、
  /// 也不扩范围给它加备份排除（见 K2 报告「残留风险」）。
  static let databaseDirectory = "SQLite"
  static let databaseName = "tiebalite.db"

  /// 旧 MMKV 实例（标识 "tiebalite.kv"）。旧库的平台上下文在
  /// Documents 下拼 "mmkv"，文件名就是该标识。
  static let legacyMmkvDirectory = "mmkv"
  static let legacyMmkvID = "tiebalite.kv"

  /// 一次性导入标记（存 kv 表自身）。内部记账键：调用方不感知，kvClear 全清时
  /// 强制保留——否则清空数据后下次启动会把旧 MMKV 文件重新灌回来（清空复活）。
  static let legacyImportFlagKey = "@tiebalite:mmkv_import_v1"

  /// 孤儿登录态清理标记（Keychain 凭据存活但沙盒被清空的卸载重装场景）：
  /// 与导入标记同理，属"一次性迁移标记"，清数据时同样必须保留。
  static let orphanPurgeFlagKey = "@tiebalite:orphan_purge_v1"

  /// 任何"全清/重置"都必须保留的内部标记键：删掉它们会让一次性迁移重新执行
  /// （旧 MMKV 复活、或重跑孤儿登录态清理）。
  static let internalMarkerKeys: [String] = [legacyImportFlagKey, orphanPurgeFlagKey]

  /// 旧 MMKV 后台导入完成通知（主队列投递）：启动早期读到默认偏好的页面/引导
  /// 可据此重新应用偏好；导入失败/无旧文件时不发。
  static let legacyImportDidFinishNotification = Notification.Name(
    "TiebaKvStoreLegacyImportDidFinish"
  )

  /// 关键事件日志（导入结果/降级警告；低频，不刷屏）。
  static let log = Logger(subsystem: "com.tiebalite.app", category: "kv")

  let lock = NSLock()
  var database: OpaquePointer?
  /// 最近一次打开失败的描述（**只作报错文案，不再当粘滞闸**）：写路径把它抛给
  /// 调用方，lookup() 回 .unavailable 的原因也读它。
  ///
  /// [B9] 旧实现失败一次就往这里赋值、`openLocked()` 见到非 nil 直接短路：锁屏
  /// 瞬间的 EPERM/EACCES 或一次瞬时锁竞争就能让本进程**永久**失去 KV（偏好/账号
  /// 元数据全程读空、写全抛），体验上就是"数据丢了"。现在失败可重试，只有可计数
  /// 的真失败才在 `openRetryNotBefore` 的退避窗口内不再撞磁盘（见 openLocked）。
  var openFailure: String?
  /// 打开失败后的退避截止时刻（`DispatchTime` 单调时钟，不受系统对时影响）。
  /// nil = 可立即重试。
  var openRetryNotBefore: DispatchTime?
  /// 当前退避时长（秒）：连续失败翻倍，上限 openRetryBackoffCap，打开成功清零。
  var openRetryBackoff: TimeInterval = 0
  /// 退避起点（秒）。数值选小：退避只为挡"每次 kv 调用都同步撞一遍 sqlite3_open"
  /// 的热路径浪费，不能挡住瞬时故障恢复后的正常读写 —— 0.5s 足够让一次瞬时故障
  /// 在下次交互前过去。
  static let openRetryBackoffInitial: TimeInterval = 0.5
  /// 退避上限（秒）：8s 后不再翻倍，仍持续重试（只降频、不放弃）。
  static let openRetryBackoffCap: TimeInterval = 8

  /// 连接级语句缓存（11-06 的三条语句 → 现在的 LRU，见 TiebaStatementCache）：
  /// `get`/`set`/`remove`/`scan`/`keys`/`clear` 这些热路径不再每次
  /// `prepare → step → finalize`，而是从缓存借还。与连接同生共死：开库成功后
  /// 登记到 `TiebaStatementCaches`，关闭入口（closeConnectionLocked）先 uninstall
  /// 再 close —— 语句内嵌指向连接，连接先关就是 use-after-free，而 close_v2
  /// 遇到未 finalize 的语句只会把关闭推迟、不报错。容量 12：本类用到的常量 SQL
  /// 共 7 条左右（clear/scan 的文本随参数个数变化），留一倍余量。
  let statementCache = TiebaStatementCache(capacity: 12, label: "kv")

  /// L1 进程内读写穿透缓存（归 `lock` 保护）：避免热点键（偏好/会话/客户端标识/头像缓存）
  /// 在主线程反复触发 SQLite 点查与 GZip 解压。上限 256 条，超限按写入顺序淘汰最旧条目
  /// （原实现整表清空，容易让热点键周期性集体回暖）；仅缓存明文解码后的值或确证缺失
  /// （.some(nil)），内存告警时清空。
  static let memoryCacheCapacity = 256
  var memoryCache: [String: String?] = [:]
  var memoryCacheOrder: [String] = []
  /// L1 失效世代：clear/连接作废时 +1；在途读回填前要求世代未变，避免锁外解码
  /// 期间已被清掉/重置的旧值又被写回缓存。
  var l1Epoch: UInt64 = 0

  /// 旧 MMKV 导入状态（见文件头）。idle → running → done / failed 单向流转；
  /// failed 本进程不重试（下次启动再来），但 lookup 会如实报 unavailable。
  enum LegacyImportState: Equatable {
    case idle
    case running
    case done
    case failed
  }

  var legacyImportState = LegacyImportState.idle
  /// [B5] 导入窗口内被写方动过的键：后台导入按文件顺序 apply 时跳过它们，
  /// 否则旧 MMKV 里的旧值会把窗口内刚写的新值盖回去（原实现靠"写等导入"避免，
  /// 但那种等法会在调用线程上阻塞）。锁保护，导入完成后清空。
  var legacyImportOverrides: Set<String> = []
  /// [B5] 导入窗口内发生过 clear：全清置 true，前缀清记前缀。导入跳过命中的旧值，
  /// 保证"清空不复活"与原来"先等导入再清"的结果一致。
  var legacyImportSuppressedAll = false
  var legacyImportSuppressedPrefixes: [String] = []
  /// [B5] 等导入完成的异步等待者（prewarm 等）。完成时在锁外 resume，
  /// 恢复的调用方可能立刻再调本类接口，持锁 resume 会撞不可重入的 NSLock。
  var legacyImportWaiters: [CheckedContinuation<Void, Never>] = []

  private init() {}

  // MARK: - 对外 API（全部同步；调用方在锁内收敛）

  /// 读一个键。不存在 → nil；库不可用/语句失败也 → nil。
  /// 读不抛错是刻意的：kv 读遍布启动链路（clientId / uid / 账号列表 / 偏好），
  /// 一次磁盘级故障不该把无关流程一起打断；写路径才抛错（写失败必须被看见）。
  func get(key: String) -> String? {
    enum Step {
      case cached(String?)
      case unavailable
      case raw(RawKeyReadOutcome, LegacyImportState, epoch: UInt64)
    }
    let step: Step = lock.withLock {
      if let cached = memoryCache[key] {
        return .cached(cached)
      }
      guard let db = openLocked() else { return .unavailable }
      return .raw(readRawKeyLocked(db, key: key), legacyImportState, epoch: l1Epoch)
    }
    switch step {
    case .cached(let value):
      return value
    case .unavailable:
      return nil
    case .raw(let outcome, let stateAtRead, let epochAtRead):
      // gzip/base64 解码在锁外做（大值解压不再阻塞全局 KV 锁）。
      let value: String?
      var provenMissing = false
      switch outcome {
      case .missing:
        value = nil
        provenMissing = true
      case .unreadable:
        // 行在但读不出来 ≠ 确证缺失：不写 L1（否则一次瞬时故障会被记成永久 nil）。
        value = nil
      case .raw(let raw):
        value = Self.decodeValue(raw)
      }
      return lock.withLock {
        // 解码期间并发写可能已把更新值放进 L1：以更新值为准，不用旧读结果倒退覆盖。
        if let cached = memoryCache[key] { return cached }
        // 解码期间清空/连接重建过：不把旧读结果写回新世代缓存。
        guard l1Epoch == epochAtRead else { return value }
        // 解码期间旧 MMKV 导入可能刚好完成：状态变化时不缓存这次可能过期的 miss。
        if legacyImportState == stateAtRead,
          value != nil || (provenMissing && (stateAtRead == .done || stateAtRead == .idle))
        {
          cacheMemoryValueLocked(key: key, value: value)
        }
        return value
      }
    }
  }

  /// 内存告警时释放 L1 缓存（纯可重建数据，下次读按需回填）。
  func clearMemoryCache() {
    lock.withLock {
      memoryCache.removeAll(keepingCapacity: true)
      memoryCacheOrder.removeAll(keepingCapacity: true)
    }
  }

  func cacheMemoryValueLocked(key: String, value: String?) {
    if memoryCache.index(forKey: key) == nil, memoryCache.count >= Self.memoryCacheCapacity {
      while memoryCache.count >= Self.memoryCacheCapacity,
        let oldest = memoryCacheOrder.first
      {
        memoryCacheOrder.removeFirst()
        memoryCache.removeValue(forKey: oldest)
      }
    }
    if let index = memoryCacheOrder.firstIndex(of: key) {
      memoryCacheOrder.remove(at: index)
    }
    memoryCacheOrder.append(key)
    memoryCache[key] = value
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
  /// 压缩/base64 在取全局锁前完成，避免大值编码期间阻塞所有 KV 读写。
  func set(key: String, value: String) throws {
    let encoded = Self.encodeValue(value)
    lock.lock()
    defer { lock.unlock() }
    let db = try writableHandleLocked()
    try upsertEncodedLocked(db, key: key, encodedValue: encoded)
    cacheMemoryValueLocked(key: key, value: value)
    recordLegacyImportOverridesLocked([key])
  }

  /// 删一个键。删不存在的键是 no-op（与 MMKV remove 一致）。失败抛错。
  func remove(key: String) throws {
    lock.lock()
    defer { lock.unlock() }
    let db = try writableHandleLocked()
    try deleteLocked(db, key: key)
    cacheMemoryValueLocked(key: key, value: nil)
    recordLegacyImportOverridesLocked([key])
  }

  /// 全部键（含内部标记键，与 MMKV getAllKeys 同形）。前缀过滤/排序由调用方
  /// 负责（旧实现键枚举后的过滤与排序），这里只管取全量。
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
    // 只在锁内取原始文本；base64/gzip 解码在锁外做（大值解压不再阻塞全局 KV 锁）。
    let rawRows: [(key: String, raw: String)] = lock.withLock {
      guard let db = openLocked() else { return [] }
      guard let statement = cachedStatementLocked(
        db,
        sql: "SELECT key, value FROM kv WHERE key GLOB ?1 ORDER BY key;"
      ) else { return [] }
      defer { Self.recycle(statement) }
      TiebaSQLiteCore.bind(statement, 1, prefix + "*")
      var result: [(key: String, raw: String)] = []
      while sqlite3_step(statement) == SQLITE_ROW {
        if let key = TiebaSQLiteCore.columnString(statement, 0),
          let raw = TiebaSQLiteCore.columnString(statement, 1)
        {
          result.append((key, raw))
        }
      }
      return result
    }
    var result: [(key: String, value: String)] = []
    result.reserveCapacity(rawRows.count)
    for row in rawRows {
      // 解不开的行直接跳过（scan 的契约是"可用的键值对"）。
      if let value = Self.decodeValue(row.raw) {
        result.append((row.key, value))
      }
    }
    return result
  }
}
