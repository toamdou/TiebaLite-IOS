// 账号同步（F-E）：黑名单 / 反感吧 的「以本地为准」合并引擎 + 上次同步时间。
//
// 为什么放在 Features/Square/：本批写域只给 Settings 下的两个既有文件与
// Explore/Search/Square 目录，同步引擎是新增逻辑，集中在一个新文件里比把
// 150 行+状态机塞进设置页文件更好维护（见报告「文件位置说明」）。
//
// 合并契约（FEATURES.md F-E）：
// - **以本地为准**：只把本地新增推到云端，云端多出来的不落本地、更不删本地；
// - 失败不影响本地：所有推送单条 try?，失败只体现在计数与 pill 文案；
// - 去重、上限 500：TiebaBlockStore.add(user:) 本身按 uid 去重，这里再兜一层；
// - 绝不自动删除本地数据；反感吧本地存储同样只增不删。
import Foundation

/// 反感吧的本地记录（Core/TiebaBlockStore 目前只有拉黑用户/屏蔽词，无反感情吧存储，
/// 见报告跨域需求：后续应迁进 TiebaBlockStore 统一管理）。
struct TiebaLocalDislikeForum: Codable, Equatable {
  var forumId: String
  var forumName: String
}

enum TiebaAccountSyncError: LocalizedError {
  case notLoggedIn
  case accountChanged

  var errorDescription: String? {
    switch self {
    case .notLoggedIn: return "请先登录后再同步"
    case .accountChanged: return "账号已切换，同步已取消"
    }
  }
}

@MainActor
enum TiebaAccountSyncService {
  enum Kind: Hashable, Sendable {
    case blacklist
    case dislikeForums

    /// 同步时间必须按账号隔离：切号后不能沿用上一个账号的「上次同步」时间。
    func lastSyncKey(uid: String) -> String {
      let base: String
      switch self {
      case .blacklist: base = "accountSync.blacklist.lastAt"
      case .dislikeForums: base = "accountSync.dislikeForums.lastAt"
      }
      return "\(base).\(uid.isEmpty ? "anon" : uid)"
    }

    var title: String {
      switch self {
      case .blacklist: return "账号黑名单"
      case .dislikeForums: return "反感吧"
      }
    }
  }

  struct Summary: Sendable {
    let kind: Kind
    /// 本次推到云端的条数。
    let pushed: Int
    /// 本次从云端补进本地的条数（反感吧有；黑名单按「以本地为准」不落本地）。
    let fetched: Int
    /// 同步后本地总量。
    let total: Int
    let syncedAt: Date
    /// 推送失败条数（失败不影响本地）。
    let failed: Int
  }

  /// 同账号同类型的在途同步任务：重复触发（连点/离页重进/多入口）合并
  /// 到同一趟，避免对同一账号并发推送同一条目或互相覆盖上次同步时间。
  private struct SyncKey: Hashable, Sendable {
    let kind: Kind
    let uid: String
  }
  private static var inFlight: [SyncKey: Task<Summary, Error>] = [:]

  /// 本地保留上限（FEATURES.md 要求的上限保护）。
  static let maxItems = 500
  private static let dislikeKeyPrefix = "@tiebalite:dislike_forum:"
  /// 反感吧进程内镜像：saveLocalDislikeForum 单次扫描后在此维护，
  /// 避免每次保存/计数都重新扫 KV；写库走串行后台队列，不阻塞主线程。
  private static var dislikeCache: [TiebaLocalDislikeForum]?
  private static let dislikeWriteQueue = DispatchQueue(
    label: "com.tiebalite.account-sync.dislike-writes",
    qos: .utility
  )

  // MARK: - 本地状态

  static var isLoggedIn: Bool { !TiebaBackgroundSnapshot.shared.bduss.isEmpty }

  static func localBlacklistCount() -> Int {
    min(TiebaBlockStore.users().count, maxItems)
  }

  static func localDislikeForums() -> [TiebaLocalDislikeForum] {
    if let dislikeCache { return dislikeCache }
    let loaded = scanLocalDislikeForums()
    dislikeCache = loaded
    return loaded
  }

  private static func scanLocalDislikeForums() -> [TiebaLocalDislikeForum] {
    let store = TiebaKvStore.shared
    let prefix = dislikeKeyPrefix
    var out: [TiebaLocalDislikeForum] = []
    var seen: Set<String> = []
    for (key, value) in store.scan(prefix: prefix) {
      let forumId = String(key.dropFirst(prefix.count))
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !forumId.isEmpty, !seen.contains(forumId) else { continue }
      seen.insert(forumId)
      if let data = value.data(using: .utf8),
         let forum = try? JSONDecoder().decode(TiebaLocalDislikeForum.self, from: data),
         !forum.forumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        // 键后缀才是权威 ID：落库 JSON 里的 forumId 缺失/被改不影响归属与去重。
        out.append(TiebaLocalDislikeForum(forumId: forumId, forumName: forum.forumName))
      } else {
        out.append(TiebaLocalDislikeForum(forumId: forumId, forumName: forumId))
      }
    }
    return Array(out.sorted { $0.forumId < $1.forumId }.prefix(maxItems))
  }

  static func localDislikeCount() -> Int { min(localDislikeForums().count, maxItems) }

  private static func ensureAccountUnchanged(_ accountUid: String) throws {
    guard TiebaBackgroundSnapshot.shared.uid == accountUid else {
      throw TiebaAccountSyncError.accountChanged
    }
  }

  /// 清除全部数据后调用：丢弃进程内镜像并等待在途写完成，避免旧数据回写。
  static func resetLocalCache() {
    dislikeCache = nil
  }

  /// 等待在途的反感吧 KV 写入完成（清除全部数据前调用）。
  static func flushPendingWrites() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      // 串行队列上的空任务排在所有已入队写入之后，resume 即表示全部落盘。
      dislikeWriteQueue.async {
        continuation.resume()
      }
    }
  }

  static func lastSyncDate(_ kind: Kind) -> Date? {
    let key = kind.lastSyncKey(uid: TiebaBackgroundSnapshot.shared.uid)
    let value = TiebaPreferences.number(key, default: 0)
    guard value.isFinite, value > 0, value < 32_503_680_000 else { return nil }
    return Date(timeIntervalSince1970: value)
  }

  /// 设置页 subtitle 用文案：「上次同步：08-15 21:03 · 本地 3 条」/「尚未同步」。
  static func statusText(_ kind: Kind) -> String {
    let count = kind == .blacklist ? localBlacklistCount() : localDislikeCount()
    let local = "本地 \(count) 条"
    guard let date = lastSyncDate(kind) else { return "尚未同步 · \(local)" }
    return "上次同步：\(formatter.string(from: date)) · \(local)"
  }

  private static let formatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "zh_CN")
    formatter.timeZone = .current
    formatter.dateFormat = "MM-dd HH:mm"
    return formatter
  }()

  // MARK: - 同步

  /// 单飞入口：校验登录与账号归属，同账号同类型复用在途任务。
  private static func runSync(_ kind: Kind) async throws -> Summary {
    let accountUid = TiebaBackgroundSnapshot.shared.uid
    guard isLoggedIn, !accountUid.isEmpty else {
      throw TiebaAccountSyncError.notLoggedIn
    }
    let key = SyncKey(kind: kind, uid: accountUid)
    if let existing = Self.inFlight[key] {
      return try await existing.value
    }
    let task = Task<Summary, Error> { @MainActor in
      defer { Self.inFlight[key] = nil }
      switch kind {
      case .blacklist: return try await Self.performSyncBlacklist(accountUid: accountUid)
      case .dislikeForums: return try await Self.performSyncDislikeForums(accountUid: accountUid)
      }
    }
    Self.inFlight[key] = task
    return try await task.value
  }

  /// 黑名单：本地 → 云端（只新增）。云端多出来的条目**不**落本地（以本地为准）。
  static func syncBlacklist() async throws -> Summary {
    try await runSync(.blacklist)
  }

  private static func performSyncBlacklist(accountUid: String) async throws -> Summary {
    let localUsers = TiebaBlockStore.users().prefix(maxItems)
    let remote = try await TiebaAccountSyncAPI.blacklist()
    try ensureAccountUnchanged(accountUid)
    var remoteUids = Set(remote.map(\.uid))
    var pushed = 0
    var failed = 0
    for user in localUsers {
      let uid = user.uid.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !uid.isEmpty, uid.allSatisfy(\.isNumber) else { continue }
      if remoteUids.contains(uid) { continue }
      try ensureAccountUnchanged(accountUid)
      do {
        try await TiebaAccountSyncAPI.addBlacklist(uid: uid)
        remoteUids.insert(uid)
        pushed += 1
      } catch {
        // 请求在途切号：不能把旧账号的条目继续推到新账号名下。
        try ensureAccountUnchanged(accountUid)
        failed += 1
      }
    }
    try ensureAccountUnchanged(accountUid)
    let syncedAt = Date()
    _ = TiebaPreferences.set(
      Kind.blacklist.lastSyncKey(uid: accountUid), number: syncedAt.timeIntervalSince1970
    )
    return Summary(
      kind: .blacklist, pushed: pushed, fetched: 0,
      total: localBlacklistCount(), syncedAt: syncedAt, failed: failed
    )
  }

  /// 反感吧：双向但**只增不删**——云端已有的补进本地，本地已有的推去云端。
  static func syncDislikeForums() async throws -> Summary {
    try await runSync(.dislikeForums)
  }

  private static func performSyncDislikeForums(accountUid: String) async throws -> Summary {
    let local = localDislikeForums()
    var localIds = Set(local.map(\.forumId))
    // 拉云端（分页，最多 5 页 = 上限 500 条）
    var remote: [TiebaSocialAPI.DislikeForum] = []
    var page = 1
    while page <= 5 {
      try ensureAccountUnchanged(accountUid)
      let result = try await TiebaAccountSyncAPI.dislikeForums(page: page, count: 100)
      try ensureAccountUnchanged(accountUid)
      remote.append(contentsOf: result.items)
      guard result.hasMore, !result.items.isEmpty else { break }
      page += 1
    }
    try ensureAccountUnchanged(accountUid)
    var remoteFids = Set(remote.map(\.fid))
    // 云端 → 本地（只新增）
    var fetched = 0
    for forum in remote where !localIds.contains(forum.fid) {
      guard !forum.fid.isEmpty else { continue }
      if saveLocalDislikeForum(
        TiebaLocalDislikeForum(forumId: forum.fid, forumName: forum.fname)
      ) {
        fetched += 1
      }
      localIds.insert(forum.fid)
    }
    // 本地 → 云端（只新增）
    var pushed = 0
    var failed = 0
    for forum in local where !remoteFids.contains(forum.forumId) {
      guard let forumId = Int64(forum.forumId), forumId > 0 else { continue }
      try ensureAccountUnchanged(accountUid)
      do {
        try await TiebaAccountSyncAPI.dislikeForum(forumId: forumId)
        remoteFids.insert(forum.forumId)
        pushed += 1
      } catch {
        try ensureAccountUnchanged(accountUid)
        failed += 1
      }
    }
    try ensureAccountUnchanged(accountUid)
    let syncedAt = Date()
    _ = TiebaPreferences.set(
      Kind.dislikeForums.lastSyncKey(uid: accountUid), number: syncedAt.timeIntervalSince1970
    )
    return Summary(
      kind: .dislikeForums, pushed: pushed, fetched: fetched,
      total: localDislikeCount(), syncedAt: syncedAt, failed: failed
    )
  }

  // MARK: - 供其它页面调用的推送入口（跨域）

  /// 本地新增拉黑后异步推送云端（失败静默，不影响本地拉黑）。
  /// 供帖子详情/我的/用户主页等页面在 `TiebaBlockStore.add(user:)` 成功后调用。
  static func pushBlacklist(uid: String) async {
    let uid = uid.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !uid.isEmpty, uid.allSatisfy(\.isNumber), isLoggedIn else { return }
    try? await TiebaAccountSyncAPI.addBlacklist(uid: uid)
  }

  /// 本地新增反感吧后异步推送云端（失败静默）。
  static func pushDislikeForum(forumId: Int64, forumName: String) async {
    guard isLoggedIn, !TiebaBackgroundSnapshot.shared.uid.isEmpty, forumId > 0 else { return }
    // 本地落库失败（满 500/编码失败）时不推云端，守住「以本地为准」契约。
    guard saveLocalDislikeForum(
      TiebaLocalDislikeForum(forumId: "\(forumId)", forumName: forumName)
    ) else { return }
    try? await TiebaAccountSyncAPI.dislikeForum(forumId: forumId)
  }

  // MARK: - 本地写

  @discardableResult
  private static func saveLocalDislikeForum(_ input: TiebaLocalDislikeForum) -> Bool {
    let forumId = input.forumId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !forumId.isEmpty else { return false }
    let name = input.forumName.trimmingCharacters(in: .whitespacesAndNewlines)
    let forum = TiebaLocalDislikeForum(forumId: forumId, forumName: name.isEmpty ? forumId : input.forumName)
    var existing = localDislikeForums()
    if let index = existing.firstIndex(where: { $0.forumId == forum.forumId }) {
      guard existing[index] != forum else { return true }
      existing[index] = forum
    } else {
      guard existing.count < maxItems else { return false }
      existing.append(forum)
      existing.sort { $0.forumId < $1.forumId }
    }
    guard let data = try? JSONEncoder().encode(forum),
          let text = String(data: data, encoding: .utf8) else { return false }
    dislikeCache = existing
    let key = dislikeKeyPrefix + forum.forumId
    let store = TiebaKvStore.shared
    // 串行队列直接入队（按调用顺序落库，不占协作线程、不持有无界 Task 列表）。
    dislikeWriteQueue.async {
      _ = try? store.set(key: key, value: text)
    }
    return true
  }
}
