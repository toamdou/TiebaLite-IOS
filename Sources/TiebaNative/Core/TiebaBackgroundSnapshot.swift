import Foundation
import Security
import os

/// 后台快照（BDUSS/STOKEN/签到目标等）：任意调用线程写入、BGTask 与请求组装线程
/// 读取，按设计跨线程。
///
/// 2026-09-12（并发审查）：此前字段是裸 `var`，读方可能读到写了一半的字段组合
/// （String 非原子，撕裂读写是未定义行为，而且这是凭据）。
/// 现在**全部字段收进一个 Sendable 值类型，由 Mutex 保护**：单字段读走计算属性，
/// `save/load/clear` 在锁内整体替换，保证读到的一定是自洽的一份快照。
/// 并发安全集中在 TiebaMutex shim 一处（见 Core/TiebaMutex.swift）：
/// 本文件不再需要自己写 NSLock + @unchecked Sendable。
final class TiebaBackgroundSnapshot: Sendable {
  static let shared = TiebaBackgroundSnapshot()

  private static let log = Logger(
    subsystem: "com.tiebalite.app",
    category: "background-snapshot"
  )

  private let keychainService = "app"
  private let keychainAccount = "tiebalite.native.background_snapshot"

  /// 一份完整快照。值类型 + Sendable：读是整体拷贝、写是整体替换，
  /// 「字段组合自洽」由类型保证——不需要逐字段加锁，也不会读到半新半旧。
  private struct State: Sendable, Equatable {
    var bduss = ""
    var stoken = ""
    var cookie = ""
    var uid = ""
    var tbs = ""
    var zid = ""
    var clientId = ""
    var forumIds: [String] = []
    var forumNames: [String] = []
  }

  /// 保护整份 State：单字段读写与 save/load/clear 的整体替换互斥。
  private let state = TiebaMutex(State())

  /// 串行化「状态替换 + Keychain 落盘 + Keychain 读取装载」。只有 state 锁时两个
  /// 并发 persist 可能 A 编码旧快照、B 编码新快照、B 先写完、A 后写完——Keychain
  /// 后写覆盖先写，最新凭据被旧值盖掉；load 也可能读到旧 Keychain 后覆盖刚
  /// save/applySession 的新快照。锁顺序固定：先 persistLock 再 state/loadState/
  /// persistedFingerprint，反向不取锁。
  private let persistLock = TiebaMutex(0)

  /// 最近一次确认与 Keychain 内容一致（或刚成功写入）的快照：字段未变的 persist
  /// 直接跳过 Keychain IPC。归 persistLock 保护。
  private let persistedFingerprint = TiebaMutex<State?>(nil)

  /// 装载状态：单飞 + 一次尝试记忆化（包括确证无快照的负结果，避免每次 tab
  /// 出现都重复 Keychain IPC）。`inflight` 由 persistLock 内的流程清空。
  private struct LoadState: Sendable {
    var attempted = false
    var inflight: Task<Bool, Never>?
  }

  private let loadState = TiebaMutex(LoadState())

  /// 是否已尝试过从 Keychain 装载（成功、确证缺失或坏 payload 都算；锁屏等
  /// 瞬时不可读不算，允许后续重试）。
  var hasAttemptedLoad: Bool {
    loadState.withLock { $0.attempted }
  }

  var bduss: String {
    get { state.withLock { $0.bduss } }
    set { state.withLock { $0.bduss = newValue } }
  }
  var stoken: String {
    get { state.withLock { $0.stoken } }
    set { state.withLock { $0.stoken = newValue } }
  }
  var cookie: String {
    get { state.withLock { $0.cookie } }
    set { state.withLock { $0.cookie = newValue } }
  }
  var uid: String {
    get { state.withLock { $0.uid } }
    set { state.withLock { $0.uid = newValue } }
  }
  var tbs: String {
    get { state.withLock { $0.tbs } }
    set { state.withLock { $0.tbs = newValue } }
  }
  var zid: String {
    get { state.withLock { $0.zid } }
    set { state.withLock { $0.zid = newValue } }
  }
  var clientId: String {
    get { state.withLock { $0.clientId } }
    set { state.withLock { $0.clientId = newValue } }
  }
  var forumIds: [String] {
    get { state.withLock { $0.forumIds } }
    set { state.withLock { $0.forumIds = newValue } }
  }
  var forumNames: [String] {
    get { state.withLock { $0.forumNames } }
    set { state.withLock { $0.forumNames = newValue } }
  }

  private func markLoadAttemptedLocked() {
    loadState.withLock { $0.attempted = true }
  }

  func save(_ payload: [String: Any]) {
    // 先在锁外把 JSON 解成值，再一次性替换整份 State：锁窗口只有赋值，没有解析。
    var next = State()
    next.bduss = string(payload["bduss"])
    next.stoken = string(payload["stoken"])
    next.cookie = string(payload["cookie"])
    next.uid = string(payload["uid"])
    next.tbs = string(payload["tbs"])
    next.zid = string(payload["zid"])
    next.clientId = string(payload["clientId"])
    next.forumIds = payload["forumIds"] as? [String] ?? []
    next.forumNames = payload["forumNames"] as? [String] ?? []

    persistLock.withLock { _ in
      state.withLock { $0 = next }
      markLoadAttemptedLocked()
      writeCurrentSnapshotLocked()
    }
  }

  /// 把当前内存快照写回 Keychain。给"只改了字段"的调用方用
  /// （如 TiebaFollowedForums 刷新关注列表后同步 forumIds/forumNames
  /// ——后台自动签到按它工作；由旧的设置页入口同步进快照）。
  func persist() {
    persistLock.withLock { _ in
      // 尚未装载且内存为空时不要拿空快照覆盖 Keychain 里的有效凭据。
      let stateIsEmpty = state.withLock { $0 == State() }
      if stateIsEmpty, !loadState.withLock({ $0.attempted }) { return }
      writeCurrentSnapshotLocked()
    }
  }

  /// 用一份完整会话原子替换快照并落盘。给 TiebaSession.persist 用：
  /// 原实现逐字段调 setter（每个 setter 各拿一次锁），中途读方（BGTask、
  /// 请求参数组装）可能看到「新 BDUSS + 旧 uid」这类半新半旧的凭据组合。
  /// 这里在锁内一次改完所有字段，再整体写 Keychain。
  /// forumIds/forumNames 默认清空：新登录/切换账号时关注列表属于上一个账号。
  func applySession(
    bduss: String,
    stoken: String,
    cookie: String,
    uid: String,
    tbs: String,
    zid: String,
    clientId: String,
    forumIds: [String] = [],
    forumNames: [String] = []
  ) {
    var next = State()
    next.bduss = bduss
    next.stoken = stoken
    next.cookie = cookie
    next.uid = uid
    next.tbs = tbs
    next.zid = zid
    next.clientId = clientId
    next.forumIds = forumIds
    next.forumNames = forumNames

    persistLock.withLock { _ in
      state.withLock { $0 = next }
      markLoadAttemptedLocked()
      writeCurrentSnapshotLocked()
    }
  }

  /// UID 守卫生效的关注列表同步：账号不匹配 / 列表未变化时既不写内存也不写
  /// Keychain（避免旧账号的在途请求污染新账号、避免无变化时重复 Keychain 写）。
  /// 返回是否真的发生了变化并已落盘。
  @discardableResult
  func updateFollowedForums(
    forumIds: [String],
    forumNames: [String],
    expectedUid: String
  ) -> Bool {
    guard !expectedUid.isEmpty else { return false }
    return persistLock.withLock { _ in
      let changed = state.withLock { current -> Bool in
        guard current.uid == expectedUid else { return false }
        guard current.forumIds != forumIds || current.forumNames != forumNames else {
          return false
        }
        current.forumIds = forumIds
        current.forumNames = forumNames
        return true
      }
      guard changed else { return false }
      writeCurrentSnapshotLocked()
      return true
    }
  }

  /// 调方须持 persistLock：从 state 取整份快照、编码、写 Keychain 全程串行，
  /// 否则并发 persist 会让旧快照后写、盖掉新快照（Keychain 写入不是事务）。
  private func writeCurrentSnapshotLocked() {
    let snapshot = state.withLock { $0 }
    if persistedFingerprint.withLock({ $0 == snapshot }) { return }
    if let json = Self.jsonPayload(snapshot) {
      if writeKeychain(Self.encodePayload(json)) {
        persistedFingerprint.withLock { $0 = snapshot }
      }
    }
  }

  private static func jsonPayload(_ snapshot: State) -> Data? {
    let payload: [String: Any] = [
      "bduss": snapshot.bduss,
      "stoken": snapshot.stoken,
      "cookie": snapshot.cookie,
      "uid": snapshot.uid,
      "tbs": snapshot.tbs,
      "zid": snapshot.zid,
      "clientId": snapshot.clientId,
      "forumIds": snapshot.forumIds,
      "forumNames": snapshot.forumNames
    ]
    return try? JSONSerialization.data(withJSONObject: payload)
  }

  /// 只更新 tbs 的原子操作（tbs 续期用）：其它字段（含关注列表）保持不变，
  /// 在 persistLock 内一次替换 + 整份落盘。原来 Setter + persist() 是两次取锁，
  /// 与并发的整份 persist 交错时可能把旧 tbs 又写回 Keychain。
  func updateTbs(_ tbs: String) {
    persistLock.withLock { _ in
      state.withLock { $0.tbs = tbs }
      markLoadAttemptedLocked()
      writeCurrentSnapshotLocked()
    }
  }

  // MARK: - 装载（Keychain IPC / 解压 / JSON 解码均不得在主线程执行）

  /// 同步装载入口（兼容旧调用）。在主线程调用时绝不阻塞：自动转后台单飞，
  /// 完成且登录态由空变为非空时在主线程广播 TiebaSession.didChangeNotification。
  /// 非主线程调用直接在当前线程执行一次（受 persistLock 串行 + 记忆化保护）。
  func load() {
    if Thread.isMainThread {
      requestLoad()
      return
    }
    _ = loadSyncIfNeeded()
  }

  /// 触发后台单飞装载（不等待）。已尝试过 / 已在途时不会重复读 Keychain。
  func requestLoad() {
    _ = startOrJoinLoad()
  }

  /// 异步装载（启动、BGTask 等异步入口用）：读 Keychain + gzip 解压 + JSON
  /// 解码全部在后台 utility 任务里完成；并发调用共享同一个 Task。
  func loadIfNeededAsync() async {
    guard let task = startOrJoinLoad() else { return }
    _ = await task.value
  }

  private func startOrJoinLoad() -> Task<Bool, Never>? {
    loadState.withLock { state in
      if state.attempted { return nil }
      if let inflight = state.inflight { return inflight }
      let task = Task.detached(priority: .utility) { [self] in
        self.loadSyncIfNeeded()
      }
      state.inflight = task
      return task
    }
  }

  private enum KeychainReadOutcome {
    case data(Data)
    case notFound
    case failure(OSStatus)
  }

  /// 真正的装载工作。调用方不得持有 state/persistLock/loadState。
  @discardableResult
  private func loadSyncIfNeeded() -> Bool {
    var didApply = false
    var shouldNotify = false
    persistLock.withLock { _ in
      let alreadyAttempted = loadState.withLock { $0.attempted }
      if alreadyAttempted {
        loadState.withLock { $0.inflight = nil }
        return
      }
      // 读 Keychain + 解压 + JSON 解析全程在 persistLock 内：与 save/applySession
      // 串行，旧 Keychain 内容不可能覆盖刚写入的新快照。
      let outcome = readKeychainOutcome()
      var next: State?
      var definitive = true
      switch outcome {
      case .data(let stored):
        if let json = Self.decodePayload(stored),
          let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any]
        {
          next = stateFromJSON(object)
        } else {
          Self.log.error("background snapshot payload decode failed")
        }
      case .notFound:
        break
      case .failure(let status):
        // 锁屏等瞬时不可读：不记为已尝试，后续 UI 出现时还可重试。
        Self.log.error("background snapshot keychain read failed: OSStatus \(status, privacy: .public)")
        definitive = false
      }

      if let next {
        let wasEmpty = state.withLock { $0.bduss.isEmpty }
        state.withLock { $0 = next }
        persistedFingerprint.withLock { $0 = next }
        didApply = true
        shouldNotify = wasEmpty && !next.bduss.isEmpty
      } else if definitive {
        // 确证没有快照（或内容损坏）：记下空指纹，后续无变化的 persist 不再写空。
        persistedFingerprint.withLock { $0 = State() }
      }
      loadState.withLock { state in
        if definitive { state.attempted = true }
        state.inflight = nil
      }
    }
    if shouldNotify {
      DispatchQueue.main.async {
        NotificationCenter.default.post(
          name: TiebaSession.didChangeNotification,
          object: nil
        )
      }
    }
    return didApply
  }

  private func stateFromJSON(_ object: [String: Any]) -> State {
    var next = State()
    next.bduss = string(object["bduss"])
    next.stoken = string(object["stoken"])
    next.cookie = string(object["cookie"])
    next.uid = string(object["uid"])
    next.tbs = string(object["tbs"])
    next.zid = string(object["zid"])
    next.clientId = string(object["clientId"])
    next.forumIds = object["forumIds"] as? [String] ?? []
    next.forumNames = object["forumNames"] as? [String] ?? []
    return next
  }

  func clear() {
    persistLock.withLock { _ in
      state.withLock { $0 = State() }
      persistedFingerprint.withLock { $0 = State() }
      deleteKeychain()
      markLoadAttemptedLocked()
      loadState.withLock { $0.inflight = nil }
    }
  }

  // MARK: - 落盘编码（Keychain 里的 payload）

  /// 快照 JSON 的落盘编码：大快照（关注列表动辄几十上百个吧）压 gzip，
  /// 压不小就原样存——小 payload 套 gzip 头反而更大。
  /// 读取端按 gzip 魔数识别，所以**旧版本写的明文 JSON 仍然读得出来**；
  /// 反向不兼容（新版写的 gzip 旧版本读不了）已在 22-接线报告里注明。
  nonisolated static func encodePayload(_ json: Data) -> Data {
    guard let compressed = TiebaGZip.compress(json), compressed.count < json.count else {
      return json
    }
    return compressed
  }

  nonisolated static func decodePayload(_ data: Data) -> Data? {
    // 安全审计 S8：gzip 解压必须给上限（压缩炸弹：几百字节压出 GB 级内存）。这里是
    // 自己的 Keychain 快照，正常几百 KB；16 MiB 足够容纳超大快照，同时挡住异常 payload。
    // 旧实现用默认 sizeLimit=0（无上限）。
    TiebaGZip.isGzipped(data) ? TiebaGZip.decompress(data, sizeLimit: 16 * 1024 * 1024) : data
  }

  /// event_day 格式固定 en_US_POSIX + Gregorian：不受用户地区/非公历日历设置影响
  ///（否则出现 12 小时制错位/佛历年份等脏数据）。**静态**——每个签名请求都要它，
  /// 每请求新建 DateFormatter 是热路径上的纯浪费（同 TiebaForumAPI.eventDay）。
  private static let eventDayFormatter: DateFormatter = TiebaDateFormats.fixed("yyyyMdd")

  func commonParams() -> [String: String] {
    // 一次取整份：同一批请求参数必须来自同一份快照（否则可能 BDUSS 是新的、
    // clientId 还是旧的，服务端侧对不上）。
    // ⚠️ timestamp 必须是墙钟（服务端契约），不能用跨重启单调时钟。
    let snapshot = state.withLock { $0 }
    let now = Int(Date().timeIntervalSince1970 * 1000)
    let eventDay = Self.eventDayFormatter.string(from: Date())
    let id = snapshot.clientId.isEmpty ? "00000000-0000-4000-8000-000000000000" : snapshot.clientId
    var params = [
      "BDUSS": snapshot.bduss,
      "_client_id": id,
      "_client_type": "2",
      "_os_version": "31",
      "model": "SM-G9910",
      "net_type": "1",
      "_phone_imei": id,
      "timestamp": String(now),
      "active_timestamp": String(now),
      "android_id": "",
      "baiduid": "",
      "brand": "samsung",
      "c3_aid": id,
      "cmode": "1",
      "cuid": id,
      "cuid_galaxy2": id,
      "cuid_gid": "",
      "event_day": eventDay,
      "extra": "",
      "first_install_time": String(now - 86400_000 * 30),
      "framework_ver": "3340042",
      "from": "tieba",
      "is_teenager": "0",
      "last_update_time": String(now - 86400_000),
      "mac": "02:00:00:00:00:00",
      "oaid": "{\"id\":\"\",\"oaid\":\"\",\"aaid\":\"\",\"vaid\":\"\"}",
      "sample_id": id,
      "sdk_ver": "2.34.0",
      "start_scheme": "",
      "start_type": "1",
      "swan_game_ver": "1038000",
      "_client_version": "12.41.7.1",
      "naws_game_ver": "1038000",
      "personalized_rec_switch": "1",
      "z_id": ""
    ]
    if !snapshot.stoken.isEmpty {
      params["stoken"] = snapshot.stoken
    }
    params["device_score"] = "50"
    return params
  }

  private func string(_ value: Any?) -> String {
    if let string = value as? String {
      return string
    }
    if let number = value as? NSNumber {
      return number.stringValue
    }
    return ""
  }

  /// update 优先的 upsert：已存在条目只花一次 Keychain IPC（原 delete+add 两次）。
  /// 返回是否成功；失败不更新指纹，后续 persist 仍会重试。
  private func writeKeychain(_ value: Data) -> Bool {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: keychainAccount
    ]
    let attributes: [String: Any] = [kSecValueData as String: value]

    func update() -> OSStatus {
      SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }
    func add() -> OSStatus {
      var addQuery = query
      addQuery[kSecValueData as String] = value
      addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      return SecItemAdd(addQuery as CFDictionary, nil)
    }

    var status = update()
    if status == errSecItemNotFound {
      status = add()
      if status == errSecDuplicateItem {
        status = update()
      }
    }
    if status != errSecSuccess {
      Self.log.error("background snapshot keychain write failed: OSStatus \(status, privacy: .public)")
      return false
    }
    return true
  }

  private func readKeychainOutcome() -> KeychainReadOutcome {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: keychainAccount,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecSuccess, let data = item as? Data {
      return .data(data)
    }
    if status == errSecSuccess || status == errSecItemNotFound {
      return .notFound
    }
    return .failure(status)
  }

  private func deleteKeychain() {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: keychainAccount
    ]
    SecItemDelete(query as CFDictionary)
  }
}
