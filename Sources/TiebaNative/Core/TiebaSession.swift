// 原生会话层：替旧实现的状态层 / 认证服务 / SQLite 凭据存储 /
// 安全凭据存储的登录态面（login / logout / 切号 / 删号 / tbs 续期 / 账号列表）。
//
// ⚠️ 落盘必须与旧实现逐字节兼容（否则已登录用户会"掉登录"）：
//   - Keychain：tiebalite.account.<uid>.{bduss,stoken,cookie,tbs,zid} 与
//     tiebalite.active.{bduss,stoken,cookie,tbs,zid}（TiebaKeychain 的键布局）；
//   - KV（SQLite）：@tiebalite:{active_id,account_list,account:<uid>,current_meta}，
//     账号 JSON 与旧实现脱敏后的账号对象同形（无凭据字段）。
import Foundation
import os

private let sessionLog = Logger(subsystem: "com.tiebalite.app", category: "session")

struct TiebaAccount {
  var uid = ""
  var name = ""
  var nameShow = ""
  var portrait = ""
  var tbs = ""
  var bduss = ""
  var sToken = ""
  var cookie = ""
  var zid = ""
  var intro = ""
  var fansNum = 0
  var concernNum = 0
  var postNum = 0

  var displayName: String {
    let show = nameShow.isEmpty ? name : nameShow
    return show.isEmpty ? "贴吧用户" : show
  }

  var initials: String { String(displayName.prefix(1)) }
}

enum TiebaSessionError: LocalizedError {
  case cookieClearFailed
  case missingCredentials
  case missingBduss
  case missingTbs
  /// 登录态落盘失败（Keychain / KV 写失败）。必须让 activate 整体失败——写丢了
  /// 凭据却报"登录成功"，重启就是掉线（111）。
  case persistFailed(String)

  var errorDescription: String? {
    switch self {
    case .cookieClearFailed: return "清除原生 Cookie 失败，请重试"
    case .missingCredentials: return "该账号缺少登录凭据，请重新登录"
    case .missingBduss: return "缺少 BDUSS，无法完成登录"
    case .missingTbs: return "缺少 tbs，无法执行此操作，请刷新页面后重试"
    case .persistFailed: return "登录状态保存失败，请重试"
    }
  }
}

enum TiebaSession {
  /// 登录态变化（登录/切号/登出/删号）。原生消费方可观察；旧实现的内存态不随之更新。
  static let didChangeNotification = Notification.Name("TiebaSessionDidChange")

  private static let activeIdKey = "@tiebalite:active_id"
  private static let accountListKey = "@tiebalite:account_list"
  private static let accountPrefix = "@tiebalite:account:"
  private static let currentMetaKey = "@tiebalite:current_meta"
  private static let profileCacheKey = "@tiebalite:account_profile_cache_v1"
  private static let credentialFields = ["bduss", "stoken", "cookie", "tbs", "zid"]

  // MARK: - 状态

  static var isLoggedIn: Bool { !TiebaBackgroundSnapshot.shared.bduss.isEmpty }

  /// activeUid 的内存缓存条目：除 uid 外还记录读取时的快照 uid 作一致性哨兵。
  private struct ActiveUidCacheEntry {
    var uid: String
    var snapshotUid: String
  }

  /// activeUid 的内存缓存。旧实现每次访问都要抢 TiebaKvStore 的全局锁 + 一条
  /// SQLite 点查，而 activeUid 在启动、请求组装、账号页等路径被反复读取。
  /// 写入方只有本文件（active_id 是 private key），所以缓存 + 写入点显式失效安全。
  /// 会话变更世代：refreshProfile 等跨 await 的资料回填在写回前复检，防止登出/切号
  /// 后迟到的旧资料回写已删除或已切换账号的元数据。
  private static let sessionEpoch = TiebaMutex<UInt64>(0)
  private static var currentSessionEpoch: UInt64 { sessionEpoch.withLock { $0 } }
  private static func bumpSessionEpoch() { sessionEpoch.withLock { $0 &+= 1 } }
  /// 快照 uid 不一致时视为外部改动（如「清除全部数据」绕过本类型清 KV/快照），
  /// 自动失效重读，避免缓存给出过期 uid。
  private static let activeUidCache = TiebaMutex<ActiveUidCacheEntry?>(nil)

  /// 活跃账号 uid：KV 的 active_id 优先，缺失回落后台快照（旧实现同判据）。
  static var activeUid: String {
    let snapshotUid = TiebaBackgroundSnapshot.shared.uid
    if let cached = activeUidCache.withLock({ $0 }), cached.snapshotUid == snapshotUid {
      return cached.uid
    }
    let stored = TiebaKvStore.shared.get(key: activeIdKey) ?? ""
    let resolved = stored.isEmpty ? snapshotUid : stored
    // 空值也缓存（uid=""），未登录/active_id 缺失时不必每次都回 KV 查一遍。
    activeUidCache.withLock { $0 = ActiveUidCacheEntry(uid: resolved, snapshotUid: snapshotUid) }
    return resolved
  }

  /// 失效 activeUid 缓存（任何写/删 active_id、切号、清快照的路径都要调用）。
  private static func invalidateActiveUidCache() {
    activeUidCache.withLock { $0 = nil }
  }

  /// 会话变化通知统一投递主线程：账号页等 selector 观察者在 posting thread 同步执行，
  /// 而 activate/logout/refreshProfile 是 nonisolated async，恢复执行时不在主线程。
  private static func postDidChange() {
    if Thread.isMainThread {
      NotificationCenter.default.post(name: didChangeNotification, object: nil)
    } else {
      DispatchQueue.main.async {
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
      }
    }
  }

  /// 该 uid 是否当前活跃账号：与 activeUid 同一判据（复用其带失效的缓存，少一次 KV 点查）。
  private static func isActiveAccount(uid: String) -> Bool {
    activeUid == uid
  }

  // MARK: - 账号读取

  /// 账号列表（KV 元数据，无凭据字段；顺序即旧实现账号列表键的顺序）。
  static func accounts() -> [TiebaAccount] {
    guard let raw = TiebaKvStore.shared.get(key: accountListKey),
      let list = TiebaJSON.list(from: raw)
    else { return [] }
    return list.map(account(fromJSON:)).filter { !$0.uid.isEmpty }
  }

  /// 单账号（元数据 + 该账号的 Keychain 凭据）。
  static func account(uid: String) -> TiebaAccount? {
    guard !uid.isEmpty else { return nil }
    guard let raw = TiebaKvStore.shared.get(key: accountPrefix + uid),
      let object = TiebaJSON.object(from: raw)
    else { return nil }
    var account = self.account(fromJSON: object)
    let credentials = credentials(uid: uid)
    account.bduss = credentials.bduss
    account.sToken = credentials.stoken
    account.cookie = credentials.cookie
    account.tbs = credentials.tbs
    account.zid = credentials.zid
    return account
  }

  static func currentAccount() -> TiebaAccount? { account(uid: activeUid) }

  /// Keychain 里的账号凭据（切号恢复用；缺失字段为 ""）。
  static func credentials(uid: String) -> (bduss: String, stoken: String, cookie: String, tbs: String, zid: String) {
    func read(_ field: String) -> String {
      TiebaKeychain.get(key: "tiebalite.account.\(uid).\(field)") ?? ""
    }
    return (read("bduss"), read("stoken"), read("cookie"), read("tbs"), read("zid"))
  }

  /// 删除本 App 在 Keychain 里的**全部**凭据（活跃 + 每账号），不依赖 KV。
  ///
  /// 「清除全部数据」会先把 KV 整表清掉，account_list 随之消失——靠它枚举账号会一个都
  /// 删不到，而 Keychain 不随卸载清除，凭据就永久残留（走查 D13-1）。这里改成按 Keychain
  /// 自己记录的 account 名枚举，所以与"先清 KV 还是先清凭据"无关。
  static func clearAllCredentials() {
    for key in TiebaKeychain.keys(prefix: "tiebalite.") {
      TiebaKeychain.delete(key: key)
    }
  }

  // MARK: - 僵尸会话清理

  /// 卸载重装时 Keychain 存活、沙盒（KV/账号元数据）被清空 —— 快照里仍有凭据，
  /// 于是以"已登录"启动却没有昵称/头像，且所有请求都带着失效凭据。健康登录一定
  /// 同时写下 KV 账号元数据（persist → saveMetadata），元数据缺失即孤儿凭据。
  ///
  /// ⚠️ 这是一次性迁移，**不是每次启动都跑的规则**：只有装标记（orphanPurgeFlagKey）
  /// 不在时评估一次，评估完就落标记。否则任何"元数据暂时读不到"（旧版升级、
  /// 写入失败、库损坏）都会把还能用的登录信息删掉——用户无法登录正是这条路径。
  static func purgeOrphanedSession() {
    let kv = TiebaKvStore.shared
    // 标记态：读过（.value）= 本安装已评估过；读不到（.unavailable）= 库有问题，
    // 保持原样下次再说（不写标记，避免"没评估成功也当评估过"）。
    switch kv.lookup(key: TiebaKvStore.orphanPurgeFlagKey) {
    case .value:
      return
    case .unavailable(let reason):
      sessionLog.error("跳过孤儿会话清理：标记不可读（\(reason, privacy: .public)）")
      return
    case .missing:
      break
    }
    let snapshot = TiebaBackgroundSnapshot.shared
    guard !snapshot.bduss.isEmpty else {
      // 没凭据 = 不可能有孤儿登录态：记一笔标记收工（本次安装不再评估）。
      writePurgeFlag()
      return
    }
    // 只有**确证** account_list 为空（键不存在 / 解析出空数组）才清理：读失败、
    // 解析失败、旧 MMKV 导入未完成都不动凭据——一次磁盘故障不该把用户永久登出，
    // 误判"没有账号元数据"而删 active 凭据正是这条路径最贵的错误（112）。
    switch kv.lookup(key: accountListKey) {
    case .unavailable(let reason):
      sessionLog.error("跳过孤儿会话清理：账号列表不可读（\(reason, privacy: .public)）")
      return
    case .value(let raw):
      guard let list = TiebaJSON.list(from: raw), list.isEmpty else {
        writePurgeFlag()
        return
      }
    case .missing:
      break
    }
    // 沙盒被清空的旁证：除了内部标记，kv 表里没有别的键。表里还有别的数据说明
    // KV 是健康的（只是账号元数据不在），此时"元数据缺失"更可能是旧版键名差异
    // 或写入失败——保留凭据，让用户自己登出，绝不代删（用户要求：不许把还能用的
    // 登录信息删掉）。
    let userKeys = TiebaKvStore.shared.allKeys()
      .filter { !TiebaKvStore.internalMarkerKeys.contains($0) }
    guard userKeys.isEmpty else {
      writePurgeFlag()
      return
    }
    sessionLog.info("孤儿登录态已清理（Keychain 有凭据但沙盒已清空）")
    snapshot.clear()
    invalidateActiveUidCache()
    // 按 Keychain 自带的键名枚举删除：沙盒已清空、account_list 不可用，
    // 这里要连每账号孤儿凭据（tiebalite.account.<uid>.*）一并清掉。
    clearAllCredentials()
    do {
      try kv.remove(key: currentMetaKey)
    } catch {
      sessionLog.error("清理 current_meta 失败：\(error.localizedDescription, privacy: .public)")
    }
    writePurgeFlag()
  }

  /// 落一次性标记。写失败只记日志：下次启动会重新评估，而重新评估的判据同样
  /// 严格（确证读到空），不会因为"多评估一次"删掉有效凭据。
  private static func writePurgeFlag() {
    do {
      try TiebaKvStore.shared.set(key: TiebaKvStore.orphanPurgeFlagKey, value: "1")
    } catch {
      sessionLog.error("写孤儿清理标记失败：\(error.localizedDescription, privacy: .public)")
    }
  }

  // MARK: - 激活序列（旧实现激活账号流程的原生等价）

  /// 登录/切号单点入口：Cookie 先行（可失败则中止且零持久化副作用），
  /// 再写 Keychain + KV、原生后台快照、冷启动档案缓存。
  @discardableResult
  static func activate(_ raw: TiebaAccount) async throws -> TiebaAccount {
    var account = raw
    if account.uid.isEmpty { throw TiebaSessionError.missingBduss }
    if account.bduss.isEmpty { throw TiebaSessionError.missingBduss }
    bumpSessionEpoch()
    if account.nameShow.isEmpty { account.nameShow = account.name }
    if account.cookie.isEmpty {
      account.cookie =
        "BDUSS=\(account.bduss); Path=/; Max-Age=315360000; Domain=.baidu.com; Httponly"
    }
    try await syncCookies(account)
    try persist(account)
    await saveSnapshot(account)
    saveProfileCache(account)
    // 换号清关注吧缓存（内存 + 磁盘，缓存不分账号，不清会短时串号）。
    TiebaFollowedForums.invalidate()
    postDidChange()
    return account
  }

  /// 登出：清 Cookie → 删当前账号 → 有剩余账号则切首个仍有 BDUSS 的，否则彻底清会话。
  static func logout() async throws -> TiebaAccount? {
    bumpSessionEpoch()
    let cleared = await TiebaCookieStore.clearAll()
    guard cleared else { throw TiebaSessionError.cookieClearFailed }
    let uid = activeUid
    if !uid.isEmpty { deleteAccountData(uid: uid) }
    for meta in accounts() {
      let credentials = credentials(uid: meta.uid)
      guard !credentials.bduss.isEmpty else { continue }
      var next = meta
      next.bduss = credentials.bduss
      next.sToken = credentials.stoken
      next.cookie = credentials.cookie
      next.tbs = credentials.tbs
      next.zid = credentials.zid
      return try await activate(next)
    }
    TiebaBackgroundSnapshot.shared.clear()
    invalidateActiveUidCache()
    TiebaFollowedForums.invalidate()
    // 彻底清会话：即使 active_id 缺失也要清活跃凭据与档案缓存，避免下次启动/水印
    // 复用上一个账号的残留（内容缓存键无凭据，靠活跃凭据判断归属）。
    for field in credentialFields {
      TiebaKeychain.delete(key: "tiebalite.active.\(field)")
    }
    try? TiebaKvStore.shared.remove(key: activeIdKey)
    try? TiebaKvStore.shared.remove(key: currentMetaKey)
    try? TiebaKvStore.shared.remove(key: profileCacheKey)
    postDidChange()
    return nil
  }

  static func switchAccount(uid: String) async throws {
    guard let target = account(uid: uid), !target.bduss.isEmpty else {
      throw TiebaSessionError.missingCredentials
    }
    try await activate(target)
  }

  /// 删除账号（账号页「移除账号」的非当前账号路径；当前账号走 logout）。
  /// 若调用方直接删当前账号：同步清快照/缓存并清 Cookie，避免留着旧凭据的登录态。
  static func deleteAccount(uid: String) {
    guard !uid.isEmpty else { return }
    bumpSessionEpoch()
    let wasActive = isActiveAccount(uid: uid)
    deleteAccountData(uid: uid)
    if wasActive {
      TiebaBackgroundSnapshot.shared.clear()
      invalidateActiveUidCache()
      TiebaFollowedForums.invalidate()
      try? TiebaKvStore.shared.remove(key: profileCacheKey)
      Task { @MainActor in _ = await TiebaCookieStore.clearAll() }
    }
    postDidChange()
  }

  // MARK: - tbs

  /// 续期 tbs：网络失败回落""（requireTbs 统一转 missingTbs 文案），但**落盘
  /// 失败必须抛**——Keychain 没写下 tbs，用户下次操作还是失败。
  static func refreshTbs() async throws -> String {
    let bduss = TiebaBackgroundSnapshot.shared.bduss
    guard !bduss.isEmpty else { return "" }
    let tbs = (try? await fetchTbs(bduss: bduss)) ?? ""
    if !tbs.isEmpty { try persistTbs(tbs) }
    return tbs
  }

  static func requireTbs() async throws -> String {
    let tbs = TiebaBackgroundSnapshot.shared.tbs
    if !tbs.isEmpty { return tbs }
    let refreshed = try await refreshTbs()
    if !refreshed.isEmpty { return refreshed }
    throw TiebaSessionError.missingTbs
  }

  private static func persistTbs(_ tbs: String) throws {
    let uid = activeUid
    if !uid.isEmpty {
      try setSecure("tiebalite.account.\(uid).tbs", tbs)
    }
    try setSecure("tiebalite.active.tbs", tbs)
    if !uid.isEmpty {
      guard let meta = TiebaJSON.stringify(["uid": uid]) else {
        throw TiebaSessionError.persistFailed("current_meta encode failed")
      }
      try TiebaKvStore.shared.set(key: currentMetaKey, value: meta)
    }
    // [B6] 快照里只改 tbs：整份替换 + Keychain 落盘在同一把锁内完成（updateTbs），
    // 不再 setter 和 persist 各取一次锁（与并发整份 persist 交错会把旧 tbs 写回去）。
    TiebaBackgroundSnapshot.shared.updateTbs(tbs)
  }

  // MARK: - 登录 wire（对齐 aiotieba /c/s/login；原登录接口）

  /// 用 BDUSS 换取账号信息（uid/name/portrait + anti.tbs）。
  static func fetchLoginAccount(bduss: String) async throws -> TiebaAccount {
    let response = try await loginRequest(bduss: bduss)
    guard let body = TiebaJSON.object(from: response.body) else {
      throw TiebaForumAPIError.invalidResponse
    }
    if let code = TiebaJSON.int(body, "error_code"), code != 0 {
      throw TiebaForumAPIError.api(code: Int32(code), message: TiebaJSON.string(body, "error_msg") ?? "")
    }
    if let code = TiebaJSON.int(body, "code"), code != 0 {
      throw TiebaForumAPIError.api(code: Int32(code), message: TiebaJSON.string(body, "message") ?? "")
    }
    let nested = body["data"] as? [String: Any]
    let user = (body["user"] as? [String: Any]) ?? (nested?["user"] as? [String: Any]) ?? [:]
    let uid = TiebaJSON.string(user, "id", "uid", "user_id") ?? ""
    guard !uid.isEmpty else { throw TiebaForumAPIError.invalidResponse }
    let anti = (body["anti"] as? [String: Any]) ?? (nested?["anti"] as? [String: Any])
    var tbs = TiebaJSON.string(anti, "tbs") ?? (nested.flatMap { TiebaJSON.string($0, "tbs") }) ?? ""
    if tbs.isEmpty { tbs = (try? await fetchTbs(bduss: bduss)) ?? "" }
    var account = TiebaAccount()
    account.uid = uid
    account.name = TiebaJSON.string(user, "name") ?? ""
    account.nameShow = TiebaJSON.string(user, "name_show", "nameShow") ?? account.name
    account.portrait = TiebaJSON.string(user, "portrait") ?? ""
    account.bduss = bduss
    account.tbs = tbs
    return account
  }

  static func fetchTbs(bduss: String) async throws -> String {
    let response = try await loginRequest(bduss: bduss)
    guard (200..<300).contains(response.status),
      let body = TiebaJSON.object(from: response.body)
    else { throw TiebaForumAPIError.invalidResponse }
    let nested = body["data"] as? [String: Any]
    let anti = (body["anti"] as? [String: Any]) ?? (nested?["anti"] as? [String: Any])
    return TiebaJSON.string(anti, "tbs") ?? (nested.flatMap { TiebaJSON.string($0, "tbs") }) ?? ""
  }

  private static func loginRequest(bduss: String) async throws -> TiebaHttpRawResponse {
    let version = "22.6.5.1"
    let sign = TiebaSigner.signParams(["_client_version": version, "bdusstoken": bduss])
    let body = "_client_version=\(TiebaRoutePath.segment(version))&bdusstoken=\(TiebaRoutePath.segment(bduss))&sign=\(sign)"
    let response = try await TiebaHttpClient.shared.send(
      urlString: "https://tiebac.baidu.com/c/s/login",
      method: "POST",
      headers: [
        "Content-Type": "application/x-www-form-urlencoded",
        "User-Agent": "bdtb for Android \(version)",
      ],
      body: body,
      formParts: [],
      requestId: "native-login-\(UUID().uuidString)",
      timeoutMs: 15000
    )
    guard (200..<300).contains(response.status) else { throw TiebaForumAPIError.http(response.status) }
    return response
  }

  /// 登录后 best-effort 回填资料（nameShow/portrait/intro/计数到 KV 档案缓存）。
  /// 元数据落盘失败返回 nil（调用点外部文件不接受 throws，不能谎报回填成功）。
  @discardableResult
  static func refreshProfile(uid: String) async -> TiebaAccount? {
    let epoch = currentSessionEpoch
    guard !uid.isEmpty, let profile = try? await TiebaUserAPI.profile(uid: uid) else { return nil }
    guard epoch == currentSessionEpoch, activeUid == uid else { return nil }
    guard var account = currentAccount() ?? account(uid: uid) else { return nil }
    if !profile.name.isEmpty { account.name = profile.name }
    if !profile.nameShow.isEmpty { account.nameShow = profile.nameShow }
    if !profile.portrait.isEmpty { account.portrait = profile.portrait }
    if !profile.intro.isEmpty { account.intro = profile.intro }
    account.fansNum = profile.fansNum
    account.concernNum = profile.concernNum
    account.postNum = profile.postNum
    guard epoch == currentSessionEpoch, activeUid == uid else { return nil }
    do {
      try saveMetadata(account)
    } catch {
      sessionLog.error("资料回填持久化失败：\(error.localizedDescription, privacy: .public)")
      return nil
    }
    saveProfileCache(account)
    postDidChange()
    return account
  }

  // MARK: - 持久化（旧实现保存 / 删除账号的落盘形态一致）

  /// 凭据 + 元数据全量落盘。任何一步失败都抛出 → activate 整体失败（111）。
  ///
  /// [B6] 写入顺序：先把 Keychain 写入序列与 KV 写入计划**全部构造好**（JSON 编码
  /// 失败在零写入时抛出，不会留下「Keychain 已换新凭据、元数据还是旧账号」的半截
  /// 状态），再写 Keychain，最后用一个 KV 事务把 active_id/账号列表整体翻转。
  /// 活跃凭据后写、KV 最后翻：读者按 active_id 找凭据，尽量让它先看到旧账号全套
  /// （Keychain 与 SQLite 之间没有跨存储事务，只剩这一小段无法消除的窗口，见报告风险）。
  private static func persist(_ account: TiebaAccount) throws {
    var keychainWrites: [(key: String, value: String)] = []
    for field in credentialFields {
      keychainWrites.append(
        ("tiebalite.account.\(account.uid).\(field)", credentialValue(account, field: field))
      )
    }
    // 活跃凭据（bduss/stoken/cookie 非空写、空删；tbs/zid 同 persistMeta）
    keychainWrites.append(("tiebalite.active.bduss", account.bduss))
    keychainWrites.append(("tiebalite.active.stoken", account.sToken))
    keychainWrites.append(("tiebalite.active.cookie", account.cookie))
    keychainWrites.append(("tiebalite.active.tbs", account.tbs))
    keychainWrites.append(("tiebalite.active.zid", account.zid))
    // 先把元数据全部编码好：编码失败在这里抛出时 Keychain 一个字都还没动。
    let accountMetadata = try metadataWrites(for: account)
    for write in keychainWrites {
      try setSecure(write.key, write.value)
    }
    // 身份切换的最后一步：账号 JSON / 列表 / active_id / current_meta 同事务。
    try TiebaKvStore.shared.batchWrite(accountMetadata)
    invalidateActiveUidCache()
  }

  /// 账号 JSON + 列表 upsert（保留既有的 levelId/levelName 等档案字段）的完整
  /// 写入计划。只编码不落盘：调用方可以先把整批内容准备好，编码失败时零副作用
  /// （persist 据此保证不会出现「凭据写了、元数据没写」）。
  /// 编码失败抛出：登录"成功"但元数据没落盘 = 重启后掉线（111）。
  private static func metadataWrites(
    for account: TiebaAccount
  ) throws -> [(key: String, value: String?)] {
    var record = rawAccount(uid: account.uid)
    record["id"] = 0
    record["uid"] = account.uid
    record["name"] = account.name
    record["nameShow"] = account.nameShow
    record["portrait"] = account.portrait
    record["uuid"] = account.uid
    if !account.intro.isEmpty { record["intro"] = account.intro }
    if account.fansNum > 0 { record["fansNum"] = account.fansNum }
    if account.concernNum > 0 { record["concernNum"] = account.concernNum }
    if account.postNum > 0 { record["postNum"] = account.postNum }

    guard let recordText = TiebaJSON.stringify(record) else {
      throw TiebaSessionError.persistFailed("account encode failed")
    }
    var list = rawAccountList().filter { TiebaJSON.string($0, "uid") != account.uid }
    list.append(record)
    guard let listText = TiebaJSON.stringify(list) else {
      throw TiebaSessionError.persistFailed("account list encode failed")
    }
    guard let metaText = TiebaJSON.stringify(["uid": account.uid]) else {
      throw TiebaSessionError.persistFailed("current_meta encode failed")
    }
    // 账号 JSON / 账号列表 / active_id / current_meta 一次事务落盘：旧实现是
    // 3–4 条独立事务，中途失败会留下「列表已写、active_id 没写」的半截状态
    // （登录成功但重启掉线的 111 家族）。失败整批回滚并抛出，activate 整体失败。
    return [
      (accountPrefix + account.uid, recordText),
      (accountListKey, listText),
      (activeIdKey, account.uid),
      (currentMetaKey, metaText),
    ]
  }

  /// 只重写账号元数据（档案回填时用）：复用 metadataWrites 的编码与整批事务。
  private static func saveMetadata(_ account: TiebaAccount) throws {
    let writes = try metadataWrites(for: account)
    try TiebaKvStore.shared.batchWrite(writes)
    invalidateActiveUidCache()
  }

  /// 删除账号（非当前账号路径也走这里）。列表重写前必须确证 account_list 读到了：
  /// 读失败/解析失败时按空列表写回 = 其余账号元数据被清（同 112 的教训）。
  /// 所有 KV 删除/重写合并成一次事务：旧实现逐键 remove，中途失败会留下
  /// 「账号已删、列表没删 / active_id 还在」的半截状态。
  private static func deleteAccountData(uid: String) {
    Task {
      do { try await TiebaLocalDraftFiles.shared.removeAccount(uid) }
      catch { sessionLog.error("清理本地草稿失败") }
    }
    var writes: [(key: String, value: String?)] = [(accountPrefix + uid, nil)]
    let existing: [[String: Any]]?
    switch TiebaKvStore.shared.lookup(key: accountListKey) {
    case .unavailable(let reason):
      sessionLog.error("账号列表不可读，跳过列表重写：\(reason, privacy: .public)")
      existing = nil
    case .missing:
      existing = []
    case .value(let raw):
      existing = TiebaJSON.list(from: raw)
      if existing == nil {
        sessionLog.error("账号列表解析失败，跳过列表重写")
      }
    }
    if let existing, let text = TiebaJSON.stringify(existing.filter { TiebaJSON.string($0, "uid") != uid }) {
      writes.append((accountListKey, text))
    }
    // 删的是当前账号：活跃凭据与 current_meta 一并清（旧实现清空全部登录态）。
    let isActive = isActiveAccount(uid: uid)
    if isActive {
      writes.append((activeIdKey, nil))
      writes.append((currentMetaKey, nil))
    }
    do {
      try TiebaKvStore.shared.batchWrite(writes)
    } catch {
      sessionLog.error("删除账号元数据失败：\(error.localizedDescription, privacy: .public)")
    }
    if isActive { invalidateActiveUidCache() }
    for field in credentialFields {
      TiebaKeychain.delete(key: "tiebalite.account.\(uid).\(field)")
    }
    if isActive {
      for field in credentialFields {
        TiebaKeychain.delete(key: "tiebalite.active.\(field)")
      }
    }
    TiebaBackgroundSync.shared.clearAccountState(uid: uid)
  }

  // MARK: - Cookie / 快照

  /// Cookie 同步（旧实现写入原生 cookie 的行为相同：只写 Foundation 存储；WK 存储在
  /// 打开 WebView 前由该页自己灌——见 TiebaWebViewController.load）。
  private static func syncCookies(_ account: TiebaAccount) async throws {
    var entries: [String: String] = [:]
    if !account.bduss.isEmpty { entries["BDUSS"] = account.bduss }
    if !account.sToken.isEmpty { entries["STOKEN"] = account.sToken }
    for part in account.cookie.split(separator: ";") {
      guard let eq = part.firstIndex(of: "="), eq != part.startIndex else { continue }
      let name = part[..<eq].trimmingCharacters(in: .whitespaces).uppercased()
      let value = part[part.index(after: eq)...].trimmingCharacters(in: .whitespaces)
      if !name.isEmpty, !value.isEmpty, entries[name] == nil { entries[name] = value }
    }
    for (name, value) in entries {
      try await TiebaCookieStore.set(
        urlString: "https://tieba.baidu.com/",
        name: name,
        value: value,
        domain: ".baidu.com",
        path: "/",
        secure: true,
        httpOnly: name == "BDUSS" || name == "STOKEN",
        maxAge: 315_360_000,
        webKit: false
      )
    }
  }

  private static func saveSnapshot(_ account: TiebaAccount) async {
    let snapshot = TiebaBackgroundSnapshot.shared
    // 冷启动未 load 时先取回持久化的 clientId（旧实现后台快照的载荷同键）。
    // 装载在后台任务里做，避免登录路径在主线程做 Keychain IPC/解压。
    if snapshot.bduss.isEmpty { await snapshot.loadIfNeededAsync() }
    // [B6] 一次锁内整体替换 + 整份落盘：原实现逐字段赋值（每个 setter 各拿一次锁），
    // 并发读方（BGTask / 请求参数组装）可能看到「新 BDUSS + 旧 uid」的半新半旧快照。
    snapshot.applySession(
      bduss: account.bduss,
      stoken: account.sToken,
      cookie: account.cookie,
      uid: account.uid,
      tbs: account.tbs,
      zid: account.zid,
      clientId: resolvedClientId(),
      forumIds: [],
      forumNames: []
    )
  }

  private static func resolvedClientId() -> String {
    if let stored = TiebaKvStore.shared.get(key: "@tiebalite:client_id"), !stored.isEmpty {
      return stored
    }
    let existing = TiebaBackgroundSnapshot.shared.clientId
    if !existing.isEmpty { return existing }
    let generated = UUID().uuidString.lowercased()
    do {
      try TiebaKvStore.shared.set(key: "@tiebalite:client_id", value: generated)
    } catch {
      sessionLog.error("client_id 落盘失败：\(error.localizedDescription, privacy: .public)")
    }
    return generated
  }

  private static func saveProfileCache(_ account: TiebaAccount) {
    var record = rawAccount(uid: account.uid)
    record["uid"] = account.uid
    record["name"] = account.name
    record["nameShow"] = account.nameShow
    record["portrait"] = account.portrait
    // TiebaUserAPI.cachedAccount 的 24h TTL 判据：缺 ts 会被当成永不过期。
    record["ts"] = Int(Date().timeIntervalSince1970 * 1000)
    if !account.intro.isEmpty { record["intro"] = account.intro }
    if account.fansNum > 0 { record["fansNum"] = account.fansNum }
    if account.concernNum > 0 { record["concernNum"] = account.concernNum }
    if account.postNum > 0 { record["postNum"] = account.postNum }
    guard let text = TiebaJSON.stringify(record) else { return }
    do {
      try TiebaKvStore.shared.set(key: profileCacheKey, value: text)
    } catch {
      sessionLog.error("档案缓存落盘失败：\(error.localizedDescription, privacy: .public)")
    }
  }

  // MARK: - Keychain / JSON 辅助

  private static func credentialValue(_ account: TiebaAccount, field: String) -> String {
    switch field {
    case "bduss": return account.bduss
    case "stoken": return account.sToken
    case "cookie": return account.cookie
    case "tbs": return account.tbs
    default: return account.zid
    }
  }

  /// 非空写 / 空删（空值不落 Keychain，读回同为 ""）。写失败**必须抛**：
  /// persist 的凭据全部走它，吞掉 = 登录成功但重启掉线（111）。
  private static func setSecure(_ key: String, _ value: String) throws {
    if value.isEmpty {
      TiebaKeychain.delete(key: key)
    } else {
      try TiebaKeychain.set(key: key, value: value)
    }
  }

  private static func account(fromJSON object: [String: Any]) -> TiebaAccount {
    var account = TiebaAccount()
    account.uid = TiebaJSON.string(object, "uid") ?? ""
    account.name = TiebaJSON.string(object, "name") ?? ""
    account.nameShow = TiebaJSON.string(object, "nameShow", "name_show") ?? ""
    account.portrait = TiebaJSON.string(object, "portrait") ?? ""
    account.intro = TiebaJSON.string(object, "intro") ?? ""
    account.fansNum = TiebaJSON.int(object, "fansNum") ?? 0
    account.concernNum = TiebaJSON.int(object, "concernNum") ?? 0
    account.postNum = TiebaJSON.int(object, "postNum") ?? 0
    return account
  }

  private static func rawAccount(uid: String) -> [String: Any] {
    guard let raw = TiebaKvStore.shared.get(key: accountPrefix + uid),
      let object = TiebaJSON.object(from: raw)
    else { return [:] }
    return object
  }

  private static func rawAccountList() -> [[String: Any]] {
    guard let raw = TiebaKvStore.shared.get(key: accountListKey),
      let list = TiebaJSON.list(from: raw)
    else { return [] }
    return list
  }
}
