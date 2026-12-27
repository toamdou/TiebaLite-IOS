// 吧页数据（吧信息 / 帖子列表 / 关注 / 签到）。frsPage 走 v12 proto，解码后
// 逐条构造成行字典（TiebaViewModelMapper.mapProtoThread，与信息流卡片同一契约）；
// 关注/签到走签名 JSON 表单通道（TiebaNativeClient.postForm）。
import Foundation

/// 吧名片数据（forum 字典 → 类型化）。
struct TiebaForumCard: Sendable, Codable {
  var forumId = ""
  var name = ""
  var avatar = ""
  var intro = ""
  var memberCount = 0
  var threadCount = 0
  var isLike = false
  var levelId = 0
  var levelName = ""
  var curScore = 0
  var levelupScore = 0
  var isSignIn = false
  var contSignNum = 0
  /// anti.tbs（关注/签到的写接口凭据）。
  var tbs = ""
}

struct TiebaForumClassify: Sendable, Codable {
  var id = ""
  var name = ""
}

struct TiebaForumFeedPage: Sendable {
  /// 纯强类型帖子列表（含置顶帖；广告帖已由直解剔除；零 [String: Any]）。
  var threads: [TiebaTypedFeedItem] = []
  var hasMore = false
  /// 仅 page == 1 且有 forum 时非空。
  var card: TiebaForumCard?
  var classifies: [TiebaForumClassify] = []
}

struct TiebaForumLikeResult {
  var memberSum: Int?
  var levelId: Int?
  var levelName: String?
  var curScore: Int?
  var levelupScore: Int?
}

struct TiebaForumSignResult {
  var isSuccess = false
  var exp = 0
  var errorCode: Int?
  var errorMessage = ""
}

enum TiebaForumFeedAPI {
  /// 吧帖子列表。sortType：-1 = 吧默认列表（热门/精品），0 = 按回复，1 = 按发帖（最新）。
  ///
  /// 持久缓存 + SWR：同一进程内每个 pageKey 第一次调用先给缓存（最多 24 小时），
  /// 过期则在后台 revalidate；同进程后续刷新/重进直接走网络，避免下拉刷新被
  /// 缓存挡住。网络成功写原始 protobuf Data，失败回退最近缓存。
  static func page(
    forumName: String,
    page: Int,
    sortType: Int,
    isGood: Bool,
    classifyId: String?,
    preferCache: Bool = true
  ) async throws -> TiebaForumFeedPage {
    return try await TiebaHttpClient.withReadBudget(seconds: 20) {
      let scope = cacheScope(
        forumName: forumName,
        page: page,
        sortType: sortType,
        isGood: isGood,
        classifyId: classifyId
      )
      // 与 TiebaThreadAPI.page 同口径：默认每次进吧/翻页都先给缓存（SWR），
      // 只有用户主动下拉/FAB 刷新才传 preferCache: false 直连网络。
      // 旧实现用 takeInitialSeed 进程级一次性闸门，退出再进同一吧时第二次反而
      // 不能秒开（与帖子页修过的同款问题）。
      if preferCache,
         let entry = await TiebaPageCache.shared.load(
           scope: scope,
           maxStale: TiebaPageCacheKind.forum.maxStale
         ),
         TiebaPageCache.isScopeCurrent(scope),
         let cached = try await decodeCachedPage(entry.payload, page: page, forumName: forumName),
         TiebaPageCache.isScopeCurrent(scope) {
        if entry.isFresh() == false {
          scheduleRevalidate(
            scope: scope,
            forumName: forumName,
            page: page,
            sortType: sortType,
            isGood: isGood,
            classifyId: classifyId
          )
        }
        return cached
      }

      do {
        let data = try await fetchRawPageData(
          forumName: forumName,
          page: page,
          sortType: sortType,
          isGood: isGood,
          classifyId: classifyId
        )
        let result = try await decodePageData(data, page: page, forumName: forumName)
        if TiebaPageCache.isScopeCurrent(scope) {
          TiebaPageCache.shared.storeInBackground(
            scope: scope,
            payload: data,
            ttl: TiebaPageCacheKind.forum.freshTTL
          )
        }
        return result
      } catch {
        try TiebaForumAPI.propagateReadTermination(error)
        // 与 TiebaThreadAPI.page 同口径：主动刷新/强制重试不走旧缓存兜底，
        // 失败交给页面提示并保留已展示内容（否则会误报刷新成功、甚至把空缓存当结果）。
        if preferCache,
           TiebaPageCache.isScopeCurrent(scope),
           TiebaPageCache.shouldFallbackToCache(error),
           let entry = await TiebaPageCache.shared.load(
             scope: scope,
             maxStale: TiebaPageCacheKind.forum.maxStale
           ),
           TiebaPageCache.isScopeCurrent(scope),
           let cached = try await decodeCachedPage(entry.payload, page: page, forumName: forumName),
           TiebaPageCache.isScopeCurrent(scope) {
          return cached
        }
        throw error
      }
    }
  }

  static func cacheScope(
    forumName: String,
    page: Int,
    sortType: Int,
    isGood: Bool,
    classifyId: String?,
    accountKey: String? = nil
  ) -> TiebaPageCacheScope {
    let pageKey = [
      forumName,
      String(page),
      String(sortType),
      isGood ? "good" : "all",
      classifyId ?? "",
    ].joined(separator: "\u{1F}")
    let scope = TiebaPageCache.scope(kind: .forum, pageKey: pageKey)
    guard let accountKey, !accountKey.isEmpty else { return scope }
    return TiebaPageCacheScope(
      kind: scope.kind,
      accountKey: accountKey,
      pageKey: scope.pageKey
    )
  }

  /// 把已解码的吧首页结果归一化（应用关注缓存里的吧名片兜底），供 Bootstrap 合并请求复用。
  static func normalizedPage(from decoded: TiebaForumAPI.FrsPageDecoded) -> TiebaForumFeedPage {
    var page = decoded.page
    if var card = page.card {
      applyFollowedCacheFallback(
        to: &card,
        rawIsLike: decoded.rawIsLike,
        rawUserLevel: decoded.rawUserLevel,
        rawSignInKnown: decoded.rawSignIn != nil
      )
      page.card = card
    }
    return page
  }

  /// 冷启动 Bootstrap 请求同时拿到了板块/吧名片与第 1 页帖子流：
  /// 复用同一份原始 protobuf 数据归一化首页并播种页缓存，避免紧接着重复发一次 /c/f/frs/page。
  static func adoptBootstrapFirstPage(
    data: Data,
    decoded: TiebaForumAPI.FrsPageDecoded,
    scope: TiebaPageCacheScope
  ) -> TiebaForumFeedPage {
    let page = normalizedPage(from: decoded)
    if TiebaPageCache.isScopeCurrent(scope) {
      TiebaPageCache.shared.storeInBackground(
        scope: scope,
        payload: data,
        ttl: TiebaPageCacheKind.forum.freshTTL
      )
    }
    return page
  }

  private static func scheduleRevalidate(
    scope: TiebaPageCacheScope,
    forumName: String,
    page: Int,
    sortType: Int,
    isGood: Bool,
    classifyId: String?
  ) {
    guard TiebaPageCache.shared.beginRevalidation(scope: scope) else { return }
    Task.detached(priority: .utility) {
      defer { TiebaPageCache.shared.endRevalidation(scope: scope) }
      guard TiebaPageCache.isScopeCurrent(scope) else { return }
      // SWR 二次发布：先记住旧 payload（touch:false 不扰动 LRU），回源成功后比较字节。
      // 只有内容真的变了才广播 —— 否则在屏吧页会被计数抖动反复刷新（闪跳）。
      let previousPayload = await TiebaPageCache.shared.load(
        scope: scope,
        maxStale: TiebaPageCacheKind.forum.maxStale,
        touch: false
      )?.payload
      let data: Data
      do {
        data = try await TiebaHttpClient.withReadBudget(seconds: 20) {
          let response = try await fetchRawPageData(
            forumName: forumName, page: page, sortType: sortType,
            isGood: isGood, classifyId: classifyId
          )
          try TiebaForumAPI.validateFrsPageEnvelope(response)
          return response
        }
      } catch {
        return
      }
      guard TiebaPageCache.isScopeCurrent(scope) else { return }
      TiebaPageCache.shared.store(
        scope: scope,
        payload: data,
        ttl: TiebaPageCacheKind.forum.freshTTL
      )
      // 过期旧值已经先返回给调用方；内容确有变化才广播（消费方在同 generation 内
      // 局部更新，不重建列表、不重出骨架；不订阅也不影响旧值可用）。
      if let previousPayload, previousPayload != data {
        TiebaPageCache.postDidRevalidate(scope: scope)
      }
    }
  }

  private static func fetchRawPageData(
    forumName: String,
    page: Int,
    sortType: Int,
    isGood: Bool,
    classifyId: String?
  ) async throws -> Data {
    let encodedKw = urlEncoded(forumName)
    // 业务语义合并键：首屏/翻页/SWR 回源/预热拉同一吧同一页时合并在途，
    // 不受 commonRequest 毫秒时间戳影响（否则 body 哈希必不同、合并率 0）。
    // 必须带账号：吧名片关注/签到/等级与帖子已赞态随账号不同，切号后在途的
    // 旧账号请求绝不能被新账号请求合并复用。
    let account = TiebaPageCache.currentAccountKey()
    let coalescingKey = "forumpage|\(account)|\(encodedKw)|\(page)|\(sortType)|\(isGood ? "good" : "all")|\(classifyId ?? "")"
    return try await TiebaForumAPI.protoPost(
      path: "/c/f/frs/page",
      cmd: "301001&format=protobuf",
      extraHeaders: ["forum_name": encodedKw],
      // ⚠️ 必须用旧版本号：声明 ≥ 20.0 时服务端对部分吧（deepseek/steam 等）返回的
      // 响应**不含 thread_list**，列表整屏空白（2026-09-18 逐版本实探，见
      // TiebaForumAPI.forumListClientVersion 的注释）。
      clientVersion: TiebaForumAPI.forumListClientVersion,
      coalescingKey: coalescingKey
    ) { common in
      var request = Tieba_FrsPage_FrsPageRequestData()
      request.common = common
      request.kw = encodedKw
      request.pn = Int32(clamping: page)
      // rn = 服务端**最多**返回多少楼；rnNeed = 至少需要多少（官方客户端 90/30，
      // 沿用同一组取值）。首屏只需要铺满一屏（~6 条）+ 一段滚动缓冲，90 对首屏
      // 是纯浪费（多传输 + 多解码，弱网下直接反映在"进吧要等"）——所以第 1 页
      // 砍到 45，翻页仍是 90（深度滚动不多发请求）。
      // rnNeed 不动：响应缺 page 字段时 hasMore 的兜底判据是 threads.count >= 20，
      // 把它降到 20 会让"刚好 20 条"的边界误判成没有更多。
      request.rn = page <= 1 ? 45 : 90
      request.rnNeed = 30
      request.qType = 2
      request.sortType = Int32(clamping: sortType)
      request.stType = "recom_flist"
      request.withGroup = 1
      request.loadType = page == 1 ? 1 : 2
      request.isGood = isGood ? 1 : 0
      request.cid = Int32(classifyId ?? "") ?? 0
      request.scrW = 1170
      request.scrH = 2532
      request.scrDip = 3
      request.callFrom = 0
      var wrapper = Tieba_FrsPage_FrsPageRequest()
      wrapper.data = request
      return wrapper
    }
  }

  private static func decodeCachedPage(
    _ data: Data, page: Int, forumName: String
  ) async throws -> TiebaForumFeedPage? {
    do {
      return try await decodePageData(data, page: page, forumName: forumName)
    } catch {
      try TiebaForumAPI.propagateReadTermination(error)
      return nil
    }
  }

  private static func decodePageData(
    _ data: Data,
    page: Int,
    forumName: String
  ) async throws -> TiebaForumFeedPage {
    let started = DispatchTime.now().uptimeNanoseconds
    let result = try await TiebaForumAPI.decodeRead { () throws -> TiebaForumFeedPage in
      var decoded = try TiebaForumAPI.decodeFrsPageTyped(
        data: data,
        page: page,
        forumName: forumName
      )
      if var card = decoded.page.card {
        applyFollowedCacheFallback(
          to: &card,
          rawIsLike: decoded.rawIsLike,
          rawUserLevel: decoded.rawUserLevel,
          rawSignInKnown: decoded.rawSignIn != nil
        )
        decoded.page.card = card
      }
      return decoded.page
    }
    TiebaPageCache.debugDidDecode(kind: .forum, pageKey: forumName, started: started)
    return result
  }

  // MARK: - 关注 / 取消关注

  static func like(forumId: String, forumName: String, tbs: String) async throws -> TiebaForumLikeResult {
    guard !tbs.isEmpty else {
      throw TiebaForumAPIError.api(code: 400, message: "缺少 tbs，无法关注贴吧")
    }
    let body = try await postForm(
      path: "/c/c/forum/like",
      fields: ["fid": forumId, "kw": forumName, "tbs": tbs],
      requestId: "native-forum-like"
    )
    try TiebaViewModelMapper.assertProtoSuccess(body)
    guard let info = body["info"] as? [String: Any] else { return TiebaForumLikeResult() }
    func int(_ keys: String...) -> Int? {
      for key in keys {
        if let value = TiebaSimpleRowParser.double(info[key]),
           let parsed = safeInt(value)
        {
          return max(0, parsed)
        }
      }
      return nil
    }
    return TiebaForumLikeResult(
      memberSum: int("member_sum", "memberSum"),
      levelId: int("level_id", "levelId"),
      levelName: TiebaSimpleRowParser.nonEmpty(info["level_name"] ?? info["levelName"]),
      curScore: int("cur_score", "curScore"),
      levelupScore: int("levelup_score", "levelUpScore")
    )
  }

  static func unlike(forumId: String, forumName: String, tbs: String) async throws {
    guard !tbs.isEmpty else {
      throw TiebaForumAPIError.api(code: 400, message: "缺少 tbs，无法取消关注贴吧")
    }
    let body = try await postForm(
      path: "/c/c/forum/unfavolike",
      fields: ["fid": forumId, "kw": forumName, "tbs": tbs],
      requestId: "native-forum-unlike"
    )
    try TiebaViewModelMapper.assertProtoSuccess(body)
  }

  // MARK: - 签到

  static func sign(forumName: String, tbs: String, forumId: String) async throws -> TiebaForumSignResult {
    guard !tbs.isEmpty else {
      throw TiebaForumAPIError.api(code: 400, message: "缺少 tbs，无法签到")
    }
    var fields = ["kw": forumName, "tbs": tbs]
    if !forumId.isEmpty { fields["fid"] = forumId }
    let body = try await postForm(
      path: "/c/c/forum/sign",
      fields: fields,
      requestId: "native-forum-sign"
    )
    // 顶层 1101（今日已签到）历史上被统一错误层抛出（TiebaApiError code 1101），
    // 页面按"已签到"消费——这里等价归一为 SignResult（isSuccess=false + errorCode=1101）。
    let topError = TiebaViewModelMapper.getTiebaError(body)
    if let topError, topError.code == 1101 {
      let fallback = signFields(in: body["data"] as? [String: Any] ?? [:])
      return TiebaForumSignResult(
        isSuccess: false,
        exp: fallback.exp,
        errorCode: 1101,
        errorMessage: fallback.errorMessage
      )
    }
    if let topError { throw topError }
    let raw = body["data"] as? [String: Any] ?? [:]
    let parsed = signFields(in: raw)
    // 内层 error_code 由 getTiebaError 判定（isSuccess = 无错误）。
    let innerError = TiebaViewModelMapper.getTiebaError(raw)
    return TiebaForumSignResult(
      isSuccess: innerError == nil,
      exp: parsed.exp,
      errorCode: innerError.flatMap { safeInt($0.code) },
      errorMessage: innerError?.message ?? parsed.errorMessage
    )
  }

  /// `raw.exp ?? user_info.sign_bonus_point`（双键兜底，否则"经验+0"）。
  private static func signFields(in raw: [String: Any]) -> (exp: Int, errorMessage: String) {
    let userInfo = (raw["user_info"] ?? raw["userInfo"]) as? [String: Any] ?? [:]
    let exp = TiebaSimpleRowParser.double(raw["exp"])
      ?? TiebaSimpleRowParser.double(userInfo["sign_bonus_point"] ?? userInfo["signBonusPoint"])
      ?? 0
    let message = TiebaSimpleRowParser.string(raw["error_msg"] ?? raw["errorMsg"]) ?? ""
    return (max(0, safeInt(exp) ?? 0), message)
  }

  /// JSON/缓存里的数值 → Int：拒绝 NaN/∞/越界，避免 `Int(Double)` 运行时陷阱。
  private static func safeInt(_ value: Double) -> Int? {
    guard value.isFinite else { return nil }
    let clamped = min(max(value, -9_000_000_000_000_000_000), 9_000_000_000_000_000_000)
    return Int(clamped)
  }

  // MARK: - 已关注吧缓存兜底

  /// 关注列表缓存（与 TiebaFollowedForums 同口径：按登录 uid 隔离的
  /// `followed_forums_cache_v2_<uid>`，TTL 24h）。旧版 v1 不分账号且已停写/清理，
  /// 这里不再读取，避免跨账号串数据。
  /// 只补服务端没下发的字段：is_like 缺失 → 视为已关注；等级缺失 → 补等级；
  /// 签到态取并集。绝不覆盖服务端明确给出的字段（rawIsLike/rawUserLevel/rawSignIn 已知即跳过）。
  private struct FollowedForumEntry: Sendable {
    let levelId: Int
    let levelName: String
    let isSign: Bool
    let signCount: Int
  }

  private struct FollowedCacheSnapshot: Sendable {
    let key: String
    let raw: String
    let expiresAtMs: Double
    let day: String
    let forums: [String: FollowedForumEntry]
  }

  /// 按原始 KV 字符串 memoize 解析结果：decodePageData 在后台任务里每页调用，
  /// 旧实现每次都整段 JSONSerialization 解析关注列表（可能上百个吧）。
  private static let followedCacheMemo = TiebaMutex<FollowedCacheSnapshot?>(nil)

  private static func followedCacheSnapshot() -> FollowedCacheSnapshot? {
    let uid = TiebaBackgroundSnapshot.shared.uid
    let key = "followed_forums_cache_v2_" + (uid.isEmpty ? "anon" : uid)
    guard let raw = TiebaKvStore.shared.get(key: key), !raw.isEmpty else {
      return nil
    }
    if let memo = followedCacheMemo.withLock({ $0 }), memo.key == key, memo.raw == raw {
      return memo
    }
    guard let data = raw.data(using: .utf8),
          let cache = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let forums = cache["forums"] as? [[String: Any]]
    else { return nil }
    if let storedUid = cache["uid"] as? String, storedUid != uid { return nil }
    let expiresAt = TiebaSimpleRowParser.double(cache["expiresAt"]) ?? 0
    let day = TiebaSimpleRowParser.string(cache["day"]) ?? ""
    var map: [String: FollowedForumEntry] = [:]
    map.reserveCapacity(forums.count)
    for entry in forums {
      guard let forumId = TiebaSimpleRowParser.string(entry["forumId"]), !forumId.isEmpty else { continue }
      map[forumId] = FollowedForumEntry(
        levelId: max(0, safeInt(TiebaSimpleRowParser.double(entry["levelId"]) ?? 0) ?? 0),
        levelName: TiebaSimpleRowParser.string(entry["levelName"]) ?? "",
        isSign: TiebaSimpleRowParser.bool(entry["isSign"]) == true,
        signCount: max(0, safeInt(TiebaSimpleRowParser.double(entry["signCount"]) ?? 0) ?? 0)
      )
    }
    let snapshot = FollowedCacheSnapshot(
      key: key,
      raw: raw,
      expiresAtMs: expiresAt,
      day: day,
      forums: map
    )
    followedCacheMemo.withLock { $0 = snapshot }
    return snapshot
  }

  private static func applyFollowedCacheFallback(
    to card: inout TiebaForumCard,
    rawIsLike: Bool?,
    rawUserLevel: Int?,
    rawSignInKnown: Bool
  ) {
    guard !card.forumId.isEmpty,
          let snapshot = followedCacheSnapshot(),
          snapshot.expiresAtMs > Date().timeIntervalSince1970 * 1000
    else { return }
    // 签到态只信当天：缓存里的 isSign 属于被缓存的那一天，跨天兜底会把吧页头钉在
    // 「今天已经签到过了」并拦掉签到按钮（用户 2026-09-15 报）。等级/关注兜底照旧。
    let signFallbackTrusted = snapshot.day == TiebaFollowedForums.today()
    guard let entry = snapshot.forums[card.forumId] else { return }

    let isLikeKnown = rawIsLike != nil
    let levelKnown = rawUserLevel != nil
    if !isLikeKnown, !card.isLike { card.isLike = true }
    if !levelKnown, card.levelId == 0, entry.levelId > 0 {
      card.levelId = entry.levelId
      if card.levelName.isEmpty {
        card.levelName = entry.levelName
      }
    }
    if !rawSignInKnown, signFallbackTrusted, !card.isSignIn, entry.isSign {
      card.isSignIn = true
      card.contSignNum = entry.signCount
    }
  }

  // MARK: - 传输

  /// 签名 JSON 表单（common params + sign）。
  private static func postForm(
    path: String,
    fields: [String: String],
    requestId: String
  ) async throws -> [String: Any] {
    try await TiebaNativeClient.shared.postForm(
      urlString: "https://c.tieba.baidu.com\(path)",
      fields: fields,
      includeCommon: true,
      includeSign: true,
      requestId: "\(requestId)-\(UUID().uuidString)",
      timeout: 15
    )
  }

  /// URL 编码等价集合（unreserved + 不转义的 `!*'()`）。
  private static func urlEncoded(_ value: String) -> String {
    let allowed = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"
    )
    return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
  }
}
