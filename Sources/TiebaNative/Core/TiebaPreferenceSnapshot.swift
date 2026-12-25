// TiebaPreferenceSnapshot —— 原生偏好的类型化读/写门面（唯一落盘点）
//
// 为什么单独一份：偏好存在统一 SQLite 的 kv 表（TiebaKvStore），落盘格式沿用
// 旧实现偏好存储的持久化存储（既有数据不做迁移），
// 已经整体原生化的页面不新建任何中间层，直接按同一格式读写。
//
// 纪律：
//   - 原生页面**每次出现时现读**（不做订阅），永远拿到最新值——现读的代价由
//     进程内读缓存承担（见 cache 注释），SQLite 点查不再落在行构造路径上；
//   - 写只有 store 一条路径（落盘 + 更新缓存 + 广播 TiebaPreferenceChange），不手拼字面量。
//
// 落盘格式（与旧实现逐字节一致，读写都用 JSONEncoder/JSONDecoder 保证）：
//   - 现行：每键一条 `tiebalite_preferences:<key>`，值是该键的 JSON 编码
//     （布尔裸 `true`/`false`、字符串带引号、数字整型不带 `.0`）；
//   - 旧版：整份 JSON 存在 `tiebalite_preferences`（{preferences:{…}} 或裸对象），
//     现行 getItem 首次读取后拆成逐键并删除该键——这里保留同一条兼容读法。
//
// 读不到（键不存在/解析失败）→ nil / 调用方默认值：与旧实现的
// 坏值清洗逻辑同语义（坏值回滚默认，不猜、不抛）。
import Foundation
import os

enum TiebaPreferenceSnapshot {
  /// 旧实现偏好存储的持久化键（逐键存储 = 该键 + ":" + 偏好名）。
  private static let storageKey = "tiebalite_preferences"
  private static let keyPrefix = "tiebalite_preferences:"
  private static let storagePrefix = "tiebalite_preferences"
  private static let log = Logger(subsystem: "com.tiebalite.app", category: "preferences")

  /// 偏好 KV 持久化串行队列：主线程写偏好只同步更新 L1 缓存/刷新快照/广播，
  /// SQLite 写挪到后台队列（按调用顺序串行），避免撞 SQLite 写锁时卡主线程。
  private static let writeQueue = DispatchQueue(
    label: "com.tiebalite.preference-writes",
    qos: .utility
  )

  // MARK: - 进程内读缓存
  //
  // 偏好读遍布行构造路径（feed 行 Options.current() 每页 5 键、搜索每行 1 键、
  // 消息行时间标签逐行读），每键一次 SQLite 点查累计在页面构造上。缓存以
  // 「键 → 原始存储串或 .some(nil)（确证缺失，含旧整份 JSON 的 miss）」记忆化：
  //   - 写路径 store() 是唯一落盘点（文件头纪律），顺手更新缓存；
  //   - 全清/恢复默认（两个显式动作）调 invalidateCache()；
  //   - 本仓不存在绕过这里直写偏好键的路径；跨进程不适用（无扩展写共享库）。
  private static let cacheLock = NSLock()
  nonisolated(unsafe) private static var cache: [String: String?] = [:]
  /// 读缓存失效世代：使「锁外解析期间被清空」的在途读结果不再回填旧值。
  nonisolated(unsafe) private static var cacheEpoch: UInt64 = 0

  /// 清空读缓存（KV 层全清/偏好前缀清空后必须调用，否则旧值在进程内复活）。
  static func invalidateCache() {
    // 先把已排队但尚未落盘的偏好写刷完，避免清缓存后读到旧 KV 值（或在 reset
    // 之后被迟到的旧写盖回）。调用点都是显式重置/迁移收尾，等待很短。
    writeQueue.sync {}
    cacheLock.withLock {
      cache.removeAll()
      cacheEpoch &+= 1
    }
    // 读缓存清了，字号与外观档快照也必须重解析（否则"恢复默认"后停在旧档）。
    TiebaTypography.reload()
    TiebaListAppearance.reload()
  }

  /// 恢复默认偏好：清 KV 前缀与清读缓存必须在同一条持久化队列上串行，保证
  /// 之前排队的偏好写先落盘、之后的写排在本清空之后。
  static func resetAllStorage() throws {
    var failure: Error?
    writeQueue.sync {
      do {
        try TiebaKvStore.shared.clear(prefix: storagePrefix, preserveKeys: [])
      } catch {
        failure = error
      }
    }
    if let failure { throw failure }
    cacheLock.withLock {
      cache.removeAll()
      cacheEpoch &+= 1
    }
    TiebaTypography.reload()
    TiebaListAppearance.reload()
    // 全量恢复默认后广播刷新：在屏页面与派生偏好观察者按新值重读（空串 = 全量）。
    TiebaPreferenceChange.post("")
  }

  /// 取偏好键的原始存储串（JSON 字面量形态；逐键优先，旧整份 JSON 兜底）。
  /// 双查模式：锁内只查内存缓存，慢 I/O（SQLite 点查 / gzip 解码）在锁外做，
  /// 回填前校验世代与并发写，避免一次冷读把全进程偏好访问堵在 cacheLock 后面。
  static func rawValue(_ key: String) -> String? {
    let cached: String?? = cacheLock.withLock {
      cache.index(forKey: key).map { cache[$0].value }
    }
    if let cached { return cached }
    let epoch = cacheLock.withLock { cacheEpoch }
    let resolved = resolveRawValue(key)
    return cacheLock.withLock {
      if cacheEpoch != epoch { return resolved }
      if let index = cache.index(forKey: key) { return cache[index].value }
      cache[key] = resolved
      return resolved
    }
  }

  private static func resolveRawValue(_ key: String) -> String? {
    if let perKey = TiebaKvStore.shared.get(key: keyPrefix + key) {
      return perKey
    }
    return legacyValue(key)
  }

  /// 字符串偏好。快路径：无转义字符的 JSON 字面量直接切片剥引号（零 JSONDecoder / Data 分配）；
  /// 含反斜杠转义时再回落 JSONDecoder，解析失败（历史裸串）原样返回。
  static func string(_ key: String) -> String? {
    guard let raw = rawValue(key) else { return nil }
    let utf8 = raw.utf8
    if utf8.count >= 2, utf8.first == 0x22, utf8.last == 0x22 {
      if !utf8.contains(0x5c) {
        return String(raw.dropFirst().dropLast())
      }
      if let data = raw.data(using: .utf8),
        let decoded = try? JSONDecoder().decode(String.self, from: data)
      {
        return decoded
      }
    }
    return raw
  }

  /// 布尔偏好。直判字面量，零 JSONDecoder / Data 堆分配。
  static func bool(_ key: String) -> Bool? {
    guard let raw = rawValue(key) else { return nil }
    if raw == "true" { return true }
    if raw == "false" { return false }
    return nil
  }

  /// 布尔偏好 + 默认值（调用面最广的签名）。坏值/缺失 → fallback。
  static func bool(_ key: String, default fallback: Bool) -> Bool {
    bool(key) ?? fallback
  }

  /// 数字偏好：直接由 Double(_:) 解析纯数字字面量，零 JSONDecoder 分配。
  static func number(_ key: String) -> Double? {
    guard let raw = rawValue(key), !raw.isEmpty else { return nil }
    let first = raw.utf8.first
    guard first != 0x22, let value = Double(raw), value.isFinite else { return nil }
    return value
  }

  // MARK: - 写（类型化：唯一落盘点 + 唯一广播点）

  /// 写布尔：落盘裸 `true`/`false`。
  static func write(_ key: String, bool value: Bool) throws {
    try store(key, JSONEncoder().encode(value))
  }

  /// 写字符串：落盘带引号的 JSON 串。
  static func write(_ key: String, string value: String) throws {
    try store(key, JSONEncoder().encode(value))
  }

  /// 写数字：JSONEncoder 的 Double 形态——整型值输出 `400`（不带 `.0`）、小数
  /// 输出最短往返表示，与旧实现的 JSON 序列化逐字节一致（手写 numberLiteral 不再
  /// 参与写入；它只服务表单显示值）。非有限值 encode 抛错，不落坏字面量。
  static func write(_ key: String, number value: Double) throws {
    try store(key, JSONEncoder().encode(value))
  }

  /// 落盘 + 广播：L1 缓存/派生快照/广播同步完成，KV 落盘排到后台串行队列。
  /// 键布局 `tiebalite_preferences:<key>`，值 = JSON 字面量字节。
  private static func store(_ key: String, _ encoded: Data) throws {
    // JSONEncoder 输出恒为 UTF-8：String(decoding:) 不产生第二错误分支。
    let value = String(decoding: encoded, as: UTF8.self)
    let kvKey = keyPrefix + key
    // 同一临界区完成「L1 赋值 + 入队」：并发写同一键时，落盘顺序与内存值顺序一致，
    // 不会出现 A 后写缓存却先入队、最终磁盘落在 v1 而内存是 v2。
    cacheLock.withLock {
      cache[key] = value
      writeQueue.async {
        do {
          try TiebaKvStore.shared.set(key: kvKey, value: value)
        } catch {
          log.error(
            "preference write failed \(key, privacy: .public): \(String(describing: error), privacy: .public)"
          )
        }
      }
    }
    // 字号 / 外观档键：**先**刷新快照（世代 +1）再广播。顺序不能反——广播是同步的，
    // 订阅者在回调里读 TiebaTypography / TiebaListAppearance 时必须已经拿到新值与新
    // 世代（见两处文件头）。顺序与字号同款。
    if TiebaTypography.isTypographyKey(key) { TiebaTypography.reload() }
    if TiebaListAppearance.isAppearanceKey(key) { TiebaListAppearance.reload() }
    // 唯一写入点即广播点：在屏页面订阅后立刻刷新（不再等"下次出现时现读"）。
    TiebaPreferenceChange.post(key)
  }

  // MARK: - 旧整份 JSON（{preferences:{…}} 或裸对象）

  private static func legacyValue(_ key: String) -> String? {
    guard let legacy = TiebaKvStore.shared.get(key: storageKey),
      let data = legacy.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data),
      let root = object as? [String: Any]
    else { return nil }
    let preferences = (root["preferences"] as? [String: Any]) ?? root
    guard let value = preferences[key] else { return nil }
    // 归一成"逐键存储那种 JSON 字面量"，让上面的解析只有一条路径。
    if let encoded = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
      let text = String(data: encoded, encoding: .utf8)
    {
      return text
    }
    return nil
  }
}
