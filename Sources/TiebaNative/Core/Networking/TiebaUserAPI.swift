// 账号与用户资料的数据访问：资料走 proto cmd=303012（固定请求形状）；
// 账号昵称/头像/计数从原生 KV 的档案缓存现读（旧安全凭据存储的
// 无凭据缓存，与旧版本同一份键），登录态看后台快照的 BDUSS。
import Foundation

/// 账号卡片数据（我的页 / 首页顶栏）。
struct TiebaAccountProfile {
  var uid = ""
  var name = ""
  var nameShow = ""
  var portrait = ""
  var intro = ""
  var fansNum = 0
  var concernNum = 0
  var postNum = 0

  var displayName: String {
    let show = nameShow.isEmpty ? name : nameShow
    return show.isEmpty ? "贴吧用户" : show
  }

  var initials: String {
    String(displayName.prefix(1))
  }
}

/// 用户资料（proto 应答里的字段子集；user/statue 两段压平到这里）。
struct TiebaUserProfile {
  var name = ""
  var nameShow = ""
  var portrait = ""
  var intro = ""
  var fansNum = 0
  var concernNum = 0
  var postNum = 0

  var displayName: String {
    let show = nameShow.isEmpty ? name : nameShow
    return show.isEmpty ? "贴吧用户" : show
  }
}

enum TiebaUserAPI {
  private static let accountCacheKey = "@tiebalite:account_profile_cache_v1"

  static var isLoggedIn: Bool { !TiebaBackgroundSnapshot.shared.bduss.isEmpty }

  static var uid: String { TiebaBackgroundSnapshot.shared.uid }

  /// 冷启动快照由启动引导在后台任务里异步装载（Keychain IPC/解压/解码均不在
  /// 主线程）——原生页先到时只触发一次后台单飞，不阻塞主线程；装载成功会广播
  /// TiebaSession.didChangeNotification 让在屏页面刷新。已尝试过（含确证未登录）
  /// 后直接 no-op，避免每次 tab 出现都重复 Keychain IPC。
  static func refreshLoginSnapshot() {
    let snapshot = TiebaBackgroundSnapshot.shared
    guard snapshot.bduss.isEmpty, !snapshot.hasAttemptedLoad else { return }
    snapshot.requestLoad()
  }

  /// 档案缓存 TTL：昵称/头像/简介可能被改（本机编辑资料、或别的设备改），
  /// 过期就当作没有缓存、让页面走网络拿新的。
  private static let accountCacheTTL: TimeInterval = 24 * 60 * 60

  /// 档案缓存解析结果 memo：KV 里 raw 字符串未变时避免每次主线程调用
  /// `cachedAccount()`（我的页等）都重复 JSONSerialization 解析；写入 profileCacheKey
  /// 会改变 raw，从而自动失效，无需维护跨模块失效通知。
  private struct CachedAccountEntry {
    let raw: String
    let profile: TiebaAccountProfile?
    let timestampMs: Double
  }
  private static let cachedAccountEntry = TiebaMutex<CachedAccountEntry?>(nil)

  /// 冷启动档案缓存：解析失败/缺 uid/过期 → nil（页面回落空态或走网络，不猜）。
  static func cachedAccount() -> TiebaAccountProfile? {
    guard let raw = TiebaKvStore.shared.get(key: accountCacheKey) else { return nil }
    let entry = cachedAccountEntry.withLock { box -> CachedAccountEntry in
      if let box, box.raw == raw { return box }
      let decoded = decodeAccountEntry(raw)
      box = decoded
      return decoded
    }
    guard let profile = entry.profile,
      entry.timestampMs.isFinite, entry.timestampMs > 0
    else { return nil }
    if Date().timeIntervalSince1970 * 1000 - entry.timestampMs > accountCacheTTL * 1000 { return nil }
    return profile
  }

  private static func decodeAccountEntry(_ raw: String) -> CachedAccountEntry {
    guard let data = raw.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return CachedAccountEntry(raw: raw, profile: nil, timestampMs: 0) }
    let ts = TiebaJSON.doubleValue(object["ts"]) ?? 0
    guard ts.isFinite, ts > 0 else {
      return CachedAccountEntry(raw: raw, profile: nil, timestampMs: ts)
    }
    var account = TiebaAccountProfile()
    account.uid = TiebaJSON.stringValue(object["uid"]) ?? ""
    account.name = TiebaJSON.stringValue(object["name"]) ?? ""
    account.nameShow = TiebaJSON.stringValue(object["nameShow"]) ?? ""
    account.portrait = TiebaSimpleRowParser.cleanPortrait(
      TiebaJSON.stringValue(object["portrait"]) ?? "")
    account.intro = TiebaJSON.stringValue(object["intro"]) ?? ""
    account.fansNum = max(TiebaJSON.intValue(object["fansNum"]) ?? 0, 0)
    account.concernNum = max(TiebaJSON.intValue(object["concernNum"]) ?? 0, 0)
    account.postNum = max(TiebaJSON.intValue(object["postNum"]) ?? 0, 0)
    return CachedAccountEntry(
      raw: raw,
      profile: account.uid.isEmpty ? nil : account,
      timestampMs: ts
    )
  }

  /// 当前账号：快照 uid + 档案缓存（缓存 uid 不一致时按快照兜底，切号窗口不串号）。
  static func currentAccount() -> TiebaAccountProfile? {
    let uid = TiebaBackgroundSnapshot.shared.uid
    guard !uid.isEmpty else { return nil }
    if let cached = cachedAccount(), cached.uid == uid {
      return cached
    }
    // 缓存属于另一个账号（切号窗口/旧缓存）：丢弃全部旧档案字段，只给快照 uid。
    var account = TiebaAccountProfile()
    account.uid = uid
    return account
  }

  /// 唯一实现在 TiebaProfileAPI.profile（proto 303012，参数逐字段同源）；
  /// 这里只投影成本页更窄的视图模型，不复制请求。
  static func profile(uid: String) async throws -> TiebaUserProfile {
    let detail = try await TiebaProfileAPI.profile(uid: uid)
    var profile = TiebaUserProfile()
    profile.name = detail.name
    profile.nameShow = detail.nameShow
    profile.portrait = detail.portrait
    profile.intro = detail.intro
    profile.fansNum = detail.fansNum
    profile.concernNum = detail.concernNum
    profile.postNum = detail.postNum
    return profile
  }

  /// 头像/昵称跳个人主页：未登录 → 登录页；登录但 uid 缺失 → 账号管理（旧页
  /// 顶栏头像的同一分支）。
  static func navigateToOwnProfile() {
    guard isLoggedIn else {
      TiebaAppHooks.navigate(.login)
      return
    }
    guard !uid.isEmpty else {
      TiebaAppHooks.navigate(.account)
      return
    }
    TiebaAppHooks.navigate(.user(uid: uid))
  }
}
