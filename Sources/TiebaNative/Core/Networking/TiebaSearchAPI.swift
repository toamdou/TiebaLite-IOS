// 搜索数据访问（搜索专用 web 通道）：
// 三个 /mo/q/search/* 端点（贴/吧/人）与吧内搜索（混合接口 + fname 限定）。
// 行字典直接产出列表行（kind=feed / kind=simple），搜索历史走统一 SQLite。
import Foundation
import SQLite3

enum TiebaSearchAPI {
  struct ThreadHit: Sendable {
    var id = ""
    var keyword = ""
    var item: TiebaTypedFeedItem = TiebaTypedFeedItem()
  }

  struct ForumHit: Sendable {
    var name = ""
    var row = TiebaTypedSimpleRow(variant: .user)
  }

  struct UserHit: Sendable {
    var uid = ""
    var row = TiebaTypedSimpleRow(variant: .user)
  }

  struct PostHit: Sendable {
    var threadId = ""
    var postId = ""
    var floor = 0
    var isReply = false
    var row = TiebaTypedSimpleRow(variant: .message)
  }

  // MARK: - 输入联想（原 Kotlin searchSuggestionsFlow / /c/s/searchSug cmd=309438）

  /// 搜索框输入联想：返回服务端建议词（最多 10 条）。匿名可读（2026-09-17 实测）。
  /// isforum=0 = 关键词联想；返回的 forum_loc/forumList 本页不用。
  static func suggest(word: String) async throws -> [String] {
    let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }
    let uid = TiebaBackgroundSnapshot.shared.uid
    let data = try await TiebaForumAPI.protoPost(
      path: "/c/s/searchSug",
      cmd: "309438&format=protobuf",
      coalescingKey: "search-sug|\(uid)|\(trimmed)"
    ) { common in
      var body = Tieba_SearchSug_SearchSugRequestData()
      body.common = common
      body.word = trimmed
      body.isforum = "0"
      var request = Tieba_SearchSug_SearchSugRequest()
      request.data = body
      return request
    }
    let response = try Tieba_SearchSug_SearchSugResponse(serializedBytes: data)
    if response.hasError, response.error.errorCode != 0 {
      throw TiebaViewModelError(code: Double(response.error.errorCode), message: response.error.errorMsg)
    }
    guard response.hasData else { return [] }
    return response.data.list.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  }

  // MARK: - 贴 / 吧 / 人

  /// 搜索结果页的进程内缓存（issue #16 第 4 点：提升搜索页翻页/切 tab 速度）。
  /// 短 TTL（5 分钟）+ 只留 12 页：切回刚搜过的 tab 秒开，滚动时不重复整页重拉。
  private final class ThreadPageBox {
    let hits: [ThreadHit]
    let hasMore: Bool
    let storedAt: CFAbsoluteTime
    init(hits: [ThreadHit], hasMore: Bool) {
      self.hits = hits
      self.hasMore = hasMore
      self.storedAt = CFAbsoluteTimeGetCurrent()
    }
    var isFresh: Bool { CFAbsoluteTimeGetCurrent() - storedAt < 300 }
  }

  // NSCache 自身线程安全；这里只是把「静态存储」从 Swift 6 strict concurrency 的
  // 检查里显式豁免（与全仓 TiebaMutex 包裹的可变单例同一口径）。
  nonisolated(unsafe) private static let threadPageCache: NSCache<NSString, ThreadPageBox> = {
    let cache = NSCache<NSString, ThreadPageBox>()
    cache.countLimit = 12
    return cache
  }()

  /// 搜索缓存的作用域：账号变化时整表清空，清除数据/切号也会让代次 +1，
  /// 避免切号前发出的请求在切号后把旧账号结果写回缓存。
  private struct ThreadPageCacheState {
    var accountKey = ""
    var generation: UInt64 = 0
  }

  private static let threadPageCacheState = TiebaMutex(ThreadPageCacheState())

  static func clearThreadPageCache() {
    threadPageCacheState.withLock { state in
      state.generation &+= 1
      threadPageCache.removeAllObjects()
    }
  }

  private static func prepareThreadPageCache() -> (account: String, generation: UInt64) {
    let account = TiebaPageCache.currentAccountKey()
    return threadPageCacheState.withLock { state in
      if state.accountKey != account {
        state.accountKey = account
        state.generation &+= 1
        threadPageCache.removeAllObjects()
      }
      return (account, state.generation)
    }
  }

  private static func cacheThreadPageIfCurrent(
    _ box: ThreadPageBox,
    forKey key: NSString,
    account: String,
    generation: UInt64
  ) {
    threadPageCacheState.withLock { state in
      guard state.generation == generation,
        state.accountKey == account,
        TiebaPageCache.currentAccountKey() == account
      else { return }
      threadPageCache.setObject(box, forKey: key)
    }
  }

  static func threads(
    keyword: String,
    page: Int,
    order: Int
  ) async throws -> (hits: [ThreadHit], hasMore: Bool, cached: Bool) {
    let cacheContext = prepareThreadPageCache()
    let cacheKey = "\(cacheContext.account)\u{1F}\(keyword)\u{1F}\(page)\u{1F}\(order)" as NSString
    if let box = threadPageCache.object(forKey: cacheKey), box.isFresh,
      TiebaPageCache.currentAccountKey() == cacheContext.account
    {
      return (box.hits, box.hasMore, true)
    }
    let root = try await getJSON(
      path: "/mo/q/search/thread",
      query: [
        "word": keyword,
        "pn": String(page),
        "st": String(order),
        "tt": "1",
        "rn": "20",
        "ct": "1",
        "cv": "99.9.101",
      ],
      keyword: keyword
    )
    let data = (root["data"] as? [String: Any]) ?? root
    let list = (data["post_list"] as? [Any]) ?? (data["postList"] as? [Any]) ?? []
    let hits = list.compactMap { element -> ThreadHit? in
      guard let item = element as? [String: Any] else { return nil }
      let id = TiebaSimpleRowParser.string(item["tid"] ?? item["id"]) ?? ""
      guard !id.isEmpty else { return nil }
      let typed = typedThreadItem(item)
      return ThreadHit(id: id, keyword: keyword, item: typed)
    }
    let hasMore = (TiebaSimpleRowParser.double(data["has_more"] ?? data["hasMore"]) ?? 0) == 1
    cacheThreadPageIfCurrent(
      ThreadPageBox(hits: hits, hasMore: hasMore),
      forKey: cacheKey,
      account: cacheContext.account,
      generation: cacheContext.generation
    )
    return (hits, hasMore, false)
  }

  static func forums(keyword: String) async throws -> [ForumHit] {
    let root = try await getJSON(
      path: "/mo/q/search/forum",
      query: ["word": keyword],
      keyword: keyword
    )
    let data = (root["data"] as? [String: Any]) ?? root
    var items: [[String: Any]] = []
    if let exact = data["exact_match"] as? [String: Any] ?? data["exactMatch"] as? [String: Any] {
      items.append(exact)
    }
    items.append(contentsOf: array(data["fuzzy_match"] ?? data["fuzzyMatch"]) ?? [])
    if items.isEmpty { items = array(data) ?? [] }
    return items.compactMap { item in
      let name = TiebaSimpleRowParser.string(item["forum_name"] ?? item["forumName"]) ?? ""
      guard !name.isEmpty else { return nil }
      var hit = ForumHit()
      hit.name = name
      hit.row = forumRow(item)
      return hit
    }
  }

  static func users(keyword: String) async throws -> [UserHit] {
    let root = try await getJSON(
      path: "/mo/q/search/user",
      query: ["word": keyword],
      keyword: keyword
    )
    let data = (root["data"] as? [String: Any]) ?? root
    var items: [[String: Any]] = []
    if let exact = data["exact_match"] as? [String: Any] ?? data["exactMatch"] as? [String: Any] {
      items.append(exact)
    }
    items.append(
      contentsOf: array(data["fuzzy_match"] ?? data["fuzzyMatch"] ?? data["user_list"]) ?? []
    )
    if items.isEmpty { items = array(data) ?? [] }
    return items.compactMap { item in
      let uid = TiebaSimpleRowParser.string(item["id"] ?? item["user_id"] ?? item["userId"]) ?? ""
      guard !uid.isEmpty else { return nil }
      var hit = UserHit()
      hit.uid = uid
      hit.row = userRow(item)
      return hit
    }
  }

  // MARK: - 吧内搜索（st: 1 时间 / 2 相关性；tt: 1 仅主题贴 / 2 全部）

  static func posts(
    keyword: String,
    forumName: String,
    page: Int,
    sortType: Int,
    filterType: Int
  ) async throws -> (hits: [PostHit], hasMore: Bool) {
    let referer = "https://tieba.baidu.com/mo/q/hybrid-usergrow-search/searchGlobal"
      + "?entryPage=frs&forumName=\(escape(forumName))&_client_version=99.9.101&_client_type=2"
    let root = try await getJSON(
      path: "/mo/q/search/thread",
      query: [
        "word": keyword,
        "pn": String(page),
        "st": String(sortType),
        "tt": String(filterType),
        "rn": "30",
        "fname": forumName,
        "ct": "2",
        "cv": "99.9.101",
      ],
      keyword: keyword,
      referer: referer
    )
    let data = (root["data"] as? [String: Any]) ?? root
    let list = array(data["post_list"] ?? data["postList"] ?? data) ?? []
    let hits = list.compactMap { item -> PostHit? in
      let threadId = TiebaSimpleRowParser.string(item["tid"] ?? item["id"]) ?? ""
      guard !threadId.isEmpty else { return nil }
      let postInfo = item["post_info"] as? [String: Any] ?? item["postInfo"] as? [String: Any]
      var hit = PostHit()
      hit.threadId = threadId
      hit.postId = TiebaSimpleRowParser.string(item["pid"] ?? postInfo?["pid"]) ?? ""
      let rawFloor = TiebaSimpleRowParser.double(item["floor"] ?? postInfo?["floor"]) ?? 0
      let validFloor = rawFloor.isFinite && rawFloor >= 0 && rawFloor < Double(Int.max)
      hit.floor = validFloor ? Int(rawFloor) : 0
      hit.isReply = validFloor && rawFloor > 1
      hit.row = postRow(item)
      return hit
    }
    let hasMore = (TiebaSimpleRowParser.double(data["has_more"] ?? data["hasMore"]) ?? 0) == 1
      || (data["has_more"] == nil && data["hasMore"] == nil && hits.count >= 30)
    return (hits, hasMore)
  }

  // MARK: - 行字典

  /// 贴结果 → 纯强类型 `TiebaTypedFeedItem`（零 [String: Any] 行字典与 TiebaFeedRowBuilder）。
  private static func typedThreadItem(_ item: [String: Any]) -> TiebaTypedFeedItem {
    let user = item["user"] as? [String: Any] ?? [:]
    let mainPost = item["main_post"] as? [String: Any] ?? item["mainPost"] as? [String: Any] ?? [:]
    let media = array(item["media"]) ?? array(mainPost["media"]) ?? []
    let createSeconds = TiebaSimpleRowParser.double(item["modified_time"] ?? item["modifiedTime"] ?? item["time"]) ?? 0
    let forumInfoSnake = item["forum_info"] as? [String: Any]
    let forumInfoCamel = item["forumInfo"] as? [String: Any]
    let forumName = TiebaSimpleRowParser.string(
      item["forum_name"] ?? item["forumName"]
        ?? forumInfoCamel?["forum_name"] ?? forumInfoSnake?["forum_name"]
        ?? forumInfoCamel?["name"] ?? forumInfoSnake?["name"]
    ) ?? ""
    var forumAvatar = TiebaSimpleRowParser.string(
      forumInfoSnake?["avatar"] ?? forumInfoCamel?["avatar"]
    ) ?? ""
    if forumAvatar.isEmpty, !forumName.isEmpty,
      let key = TiebaForumAvatarCache.key(forumId: "", forumName: forumName)
    {
      forumAvatar = TiebaForumAvatarCache.shared.cached(key: key)
    }

    let ratio = TiebaPreferenceSnapshot.string("searchImageRatio")
      ?? (TiebaPreferenceSnapshot.bool("searchImagePortrait916", default: false)
        ? "portrait" : "original")
    let ratioFactor: Double? = ratio == "original" ? nil : (ratio == "square" ? 1.0 : 16.0 / 9.0)

    var medias: [TiebaTypedFeedMedia] = []
    medias.reserveCapacity(media.count)
    for raw in media {
      guard ((raw["type"] as? String) ?? "pic") != "video" else { continue }
      let big = TiebaSimpleRowParser.string(raw["big_pic"] ?? raw["bigPic"]) ?? ""
      let src = TiebaSimpleRowParser.string(raw["src"]) ?? ""
      let small = TiebaSimpleRowParser.string(raw["small_pic"] ?? raw["smallPic"]) ?? ""
      let compressed = small.isEmpty ? (src.isEmpty ? big : src) : small
      guard !compressed.isEmpty else { continue }
      let full = big.isEmpty ? (src.isEmpty ? small : src) : big
      let size = TiebaMediaDimensions.validated(
        TiebaSimpleRowParser.double(raw["width"]) ?? 0,
        TiebaSimpleRowParser.double(raw["height"]) ?? 0)
      let finalW = size.width
      let finalH = ratioFactor.map { size.width * $0 } ?? size.height
      medias.append(TiebaTypedFeedMedia(
        src: compressed,
        smallSrc: full,
        originSrc: full,
        width: finalW,
        height: finalH
      ))
    }

    let id = TiebaSimpleRowParser.string(item["tid"] ?? item["id"]) ?? ""
    return TiebaTypedFeedItem(
      id: id,
      threadId: id,
      title: TiebaSimpleRowParser.string(item["title"]) ?? "",
      abstractText: htmlToText(TiebaSimpleRowParser.string(item["content"]) ?? ""),
      forumName: forumName,
      forumAvatar: forumAvatar,
      authorId: TiebaSimpleRowParser.string(user["id"] ?? user["uid"] ?? user["user_id"] ?? user["userId"]) ?? "",
      authorName: TiebaSimpleRowParser.string(user["user_name"] ?? user["userName"]) ?? "",
      authorNameShow: TiebaSimpleRowParser.string(user["show_nickname"] ?? user["showNickname"]) ?? "",
      authorPortrait: TiebaSimpleRowParser.string(user["portrait"]) ?? "",
      authorIP: TiebaSimpleRowParser.string(
        user["ip_location"] ?? user["ipLocation"] ?? user["ip_address"] ?? user["ipAddress"]
      ) ?? "",
      replyNum: TiebaSimpleRowParser.double(item["post_num"] ?? item["postNum"]) ?? 0,
      createTime: createSeconds > 0 ? createSeconds * 1000 : 0,
      isVideo: media.contains { (($0["type"] as? String) ?? "pic") == "video" },
      mediaList: medias,
      zanNum: TiebaSimpleRowParser.double(item["like_num"] ?? item["likeNum"]) ?? 0,
      shareNum: TiebaSimpleRowParser.double(item["share_num"] ?? item["shareNum"]) ?? 0,
      hasAgree: false,
      showForumPill: true
    )
  }

  private static func forumRow(_ item: [String: Any]) -> TiebaTypedSimpleRow {
    let members = TiebaSimpleRowParser.double(
      item["concern_num_ori"] ?? item["concernNumOri"] ?? item["concern_num"]
        ?? item["member_num"] ?? item["memberNum"]
    ) ?? 0
    let threads = TiebaSimpleRowParser.double(
      item["post_num_ori"] ?? item["postNumOri"] ?? item["post_num"]
        ?? item["thread_num"] ?? item["threadNum"]
    ) ?? 0
    let liked = (TiebaSimpleRowParser.double(item["has_concerned"] ?? item["hasConcerned"]) ?? 0) == 1
    let subtitle = "\(TiebaForumFormat.count(members)) 关注 ·"
      + " \(TiebaForumFormat.count(threads)) 贴子\(liked ? " · 已关注" : "")"
    let name = TiebaSimpleRowParser.string(item["forum_name"] ?? item["forumName"]) ?? ""
    return TiebaTypedSimpleRow(
      variant: .user,
      title: name.isEmpty ? "" : "\(name)吧",
      subtitle: subtitle,
      avatar: TiebaSimpleRowParser.string(item["avatar"]) ?? "",
      avatarInitial: String(name.prefix(1)),
      showsChevron: true,
      marginH: 10,
      marginV: 6,
      paddingH: 14,
      paddingV: 14,
      gap: 12,
      radius: 20,
      borderWidth: 0.5,
      avatarSize: 44,
      subtitleMarginTop: 3,
      titleSize: 16,
      titleWeight: 600,
      titleLineHeight: 21,
      subtitleSize: 13,
      subtitleLineHeight: 18
    )
  }

  private static func userRow(_ item: [String: Any]) -> TiebaTypedSimpleRow {
    let name = TiebaSimpleRowParser.string(item["name"] ?? item["user_name"] ?? item["userName"]) ?? ""
    let nameShow = TiebaSimpleRowParser.string(item["show_nickname"] ?? item["name_show"] ?? item["nameShow"]) ?? ""
    let fans = TiebaSimpleRowParser.double(
      item["fans_num_ori"] ?? item["fansNumOri"] ?? item["fans_num"]
    ) ?? 0
    let intro = htmlToText(TiebaSimpleRowParser.string(item["intro"]) ?? "")
    var parts: [String] = []
    if !intro.isEmpty { parts.append(intro) }
    if fans > 0 { parts.append("\(TiebaForumFormat.count(fans)) 粉丝") }
    let displayName = nameShow.isEmpty ? name : nameShow
    return TiebaTypedSimpleRow(
      variant: .user,
      title: displayName,
      subtitle: parts.joined(separator: " · "),
      avatar: TiebaSimpleRowParser.string(item["portrait"]) ?? "",
      avatarInitial: String(displayName.prefix(1)),
      showsChevron: true,
      marginH: 10,
      marginV: 6,
      paddingH: 14,
      paddingV: 14,
      gap: 12,
      radius: 20,
      borderWidth: 0.5,
      avatarSize: 44,
      subtitleMarginTop: 2,
      titleSize: 16,
      titleWeight: 600,
      titleLineHeight: 21,
      subtitleSize: 13,
      subtitleLineHeight: 18
    )
  }

  private static func postRow(_ item: [String: Any]) -> TiebaTypedSimpleRow {
    let user = item["user"] as? [String: Any] ?? [:]
    let seconds = TiebaSimpleRowParser.double(item["modified_time"] ?? item["time"]) ?? 0
    let name = TiebaSimpleRowParser.string(user["user_name"] ?? user["userName"]) ?? ""
    let nameShow = TiebaSimpleRowParser.string(user["show_nickname"] ?? user["showNickname"]) ?? ""
    let displayName = nameShow.isEmpty ? name : nameShow
    return TiebaTypedSimpleRow(
      variant: .message,
      name: displayName,
      content: htmlToText(TiebaSimpleRowParser.string(item["content"]) ?? ""),
      threadTitle: TiebaSimpleRowParser.string(item["title"]) ?? "",
      time: seconds > 0 ? TiebaTimeText.relative(ms: seconds * 1000) : "",
      avatar: TiebaSimpleRowParser.string(user["portrait"]) ?? "",
      avatarInitial: String(displayName.prefix(1)),
      marginH: 10,
      marginV: 6,
      paddingH: 16,
      paddingV: 16,
      radius: 12,
      borderWidth: 0.5
    )
  }

  // MARK: - 传输

  private static let baiduIdKey = "@tiebalite:baiduid"

  private static func getJSON(
    path: String,
    query: [String: String],
    keyword: String,
    referer: String? = nil
  ) async throws -> [String: Any] {
    return try await TiebaHttpClient.withReadBudget(seconds: 35) {
      var components = URLComponents()
      components.scheme = "https"
      components.host = "tieba.baidu.com"
      components.path = path
      components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
      guard let url = components.url else { throw TiebaForumAPIError.invalidURL }

      let snapshot = TiebaBackgroundSnapshot.shared
      let cuid = TiebaForumAPI.cuidValue()
      var cookies = [
        "CUID=\(cuid)",
        "TBBRAND=SM-G9910",
        "cuid_galaxy2=\(cuid)",
        "SP_FW_VER=3.340.42",
        "SG_FW_VER=1.38.0",
      ]
      if !snapshot.bduss.isEmpty { cookies.append("BDUSS=\(snapshot.bduss)") }
      if !snapshot.stoken.isEmpty { cookies.append("STOKEN=\(snapshot.stoken)") }
      cookies.append("BAIDU_WISE_UID=\(snapshot.uid.isEmpty ? cuid : snapshot.uid)")
      cookies.append("USER_JUMP=-1")
      if !snapshot.bduss.isEmpty { cookies.append("BDUSS_BFESS=\(snapshot.bduss)") }
      if let baiduId = TiebaKvStore.shared.get(key: baiduIdKey), !baiduId.isEmpty {
        cookies.append("BAIDUID=\(baiduId)")
        cookies.append("BAIDUID_BFESS=\(baiduId)")
      }
      cookies.append("mo_originid=2")
      if !snapshot.zid.isEmpty { cookies.append("BAIDUZID=\(snapshot.zid)") }

      // Referer 去掉了毫秒时间戳 `_webview_time`：它是服务端可选的跟踪参数，保留会让
      // 同一搜索请求每次 headers 都不同、显式 coalescingKey 也无法复用。
      let refererValue = referer
        ?? "https://tieba.baidu.com/mo/q/hybrid/search?keyword=\(escape(keyword))"
      let queryKey = query.keys.sorted().map { key -> String in
        let value = query[key] ?? ""
        return "\(key.utf8.count):\(key)=\(value.utf8.count):\(value)"
      }.joined(separator: "\u{1F}")
      let coalescingKey = "search|\(snapshot.uid)|\(path)|\(queryKey)"
      let headers: [String: String] = [
        "User-Agent": "tieba/12.35.1.0 skin/default",
        "Pragma": "no-cache",
        "Cache-Control": "no-cache",
        "Accept": "application/json, text/plain, */*",
        "Accept-Language": "zh-CN,zh;q=0.9",
        "X-Requested-With": "com.baidu.tieba",
        "Referer": refererValue,
        "Cookie": cookies.joined(separator: "; "),
        TiebaHttpClient.coalescingKeyHeader: coalescingKey,
      ]
      let urlString = url.absoluteString
      let response = try await TiebaHttpClient.retryRead {
        let result = try await TiebaHttpClient.shared.send(
          urlString: urlString,
          method: "GET",
          headers: headers,
          body: nil,
          formParts: [],
          requestId: "native-search-\(UUID().uuidString)",
          timeoutMs: 15000
        )
        guard (200..<300).contains(result.status) else { throw TiebaForumAPIError.http(result.status) }
        return result
      }
      captureBaiduId(response.setCookies)
      try TiebaHttpClient.checkReadBudget()
      TiebaLoadTrace.current?.mark("decode")
      guard let object = try? JSONSerialization.jsonObject(with: response.bodyData) as? [String: Any]
      else { throw TiebaForumAPIError.invalidResponse }
      return object
    }
  }

  /// 搜索通道的唯一副作用：服务端回吐 BAIDUID 时落 KV（首次请求不带）。
  /// KV 写放到后台 detached，避免请求完成回调线程（可能主线程）被 SQLite 写阻塞。
  private static func captureBaiduId(_ setCookies: [String]) {
    for cookie in setCookies {
      guard let range = cookie.range(of: "BAIDUID=", options: .caseInsensitive) else { continue }
      let value = String(cookie[range.upperBound...].prefix { $0 != ";" })
      guard !value.isEmpty else { continue }
      Task.detached(priority: .utility) {
        try? TiebaKvStore.shared.set(key: baiduIdKey, value: value)
      }
      return
    }
  }

  private static func escape(_ raw: String) -> String {
    // [采用] 见 TiebaURLQueryValue：这是**单个参数值**的编码集，
    // .urlQueryAllowed 不转义 & 与 = ⇒ 值里含 & 时会丢参数。
    raw.addingPercentEncoding(withAllowedCharacters: .tiebaURLQueryValueAllowed) ?? raw
  }

  private static func array(_ value: Any?) -> [[String: Any]]? {
    if let list = value as? [[String: Any]] { return list }
    if let dict = value as? [String: Any] { return Array(dict.values.compactMap { $0 as? [String: Any] }) }
    return nil
  }

  /// 搜索摘要里的 HTML 去标签：块级标签留空格 + 实体解码。
  static func htmlToText(_ html: String) -> String {
    var text = html
    if html.contains("<") {
      text = replaceMatches(scriptStyleRegex, in: text, with: " ")
      text = replaceMatches(tagRegex, in: text, with: " ")
    }
    if text.contains("&") {
      for (key, value) in htmlEntities {
        text = text.replacingOccurrences(of: key, with: value, options: .caseInsensitive)
      }
    }
    text = text.components(separatedBy: hiddenControlCharacters).joined()
    return collapse(text)
  }

  private static let hiddenControlCharacters = CharacterSet(charactersIn:
    "\u{200B}\u{200C}\u{200D}\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}"
    + "\u{2060}\u{2061}\u{2062}\u{2063}\u{2064}\u{2066}\u{2067}\u{2068}\u{2069}\u{FEFF}")

  /// `&amp;` 必须最后解码：否则 `&amp;lt;` 会被二次解码成 `<`（摘要里直接露出标签）。
  private static let htmlEntities: [(String, String)] = [
    ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
    ("&#39;", "'"), ("&apos;", "'"), ("&hellip;", "…"), ("&mdash;", "—"), ("&ldquo;", "“"),
    ("&rdquo;", "”"), ("&middot;", "·"), ("&copy;", "©"), ("&amp;", "&"),
  ]

  // NSRegularExpression 不可变、匹配线程安全；预编译避免每次摘要解析重新编译正则。
  private static let scriptStyleRegex = try! NSRegularExpression(
    pattern: "<(script|style)[^>]*>[\\s\\S]*?</\\1>",
    options: [.caseInsensitive]
  )
  private static let tagRegex = try! NSRegularExpression(pattern: "<[^>]+>")
  private static let whitespaceRegex = try! NSRegularExpression(pattern: "\\s+")

  private static func replaceMatches(
    _ regex: NSRegularExpression,
    in text: String,
    with replacement: String
  ) -> String {
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
  }

  private static func collapse(_ text: String) -> String {
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    let collapsed = whitespaceRegex.stringByReplacingMatches(
      in: text,
      options: [],
      range: range,
      withTemplate: " "
    )
    return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

/// 搜索历史（统一 SQLite 的 search_history 表，与旧版本共用同一份数据/同键空间）。
enum TiebaSearchHistory {
  struct Item {
    var keyword = ""
    var timestamp = 0.0
  }

  private static let database = "tiebalite.db"
  private static let schema = """
    CREATE TABLE IF NOT EXISTS search_history (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      forum_id TEXT NOT NULL DEFAULT '',
      keyword TEXT NOT NULL,
      timestamp INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_search_history_scope_time
      ON search_history(forum_id, timestamp DESC, id DESC);
    """

  /// 同步读：`load` 仅保留给非主线程的旧调用点（见 `loadAsync` 的迁移说明）。
  static func load(forumId: String?, limit: Int) -> [Item] {
    let safeLimit = max(limit, 1)
    guard limit > 0 else { return [] }
    guard let rows = try? TiebaSQLite.shared.query(
      database: database,
      sql: "SELECT keyword, timestamp FROM search_history WHERE forum_id = ?"
        + " ORDER BY timestamp DESC, id DESC LIMIT ?",
      params: [["v": forumId ?? ""], ["v": safeLimit]]
    ) else {
      // 表尚未建（历史迁移未跑过）：补建放到串行 IO 队列（不在主线程同步 DDL），
      // 本次仍返回 []，与旧语义一致。
      TiebaSQLite.shared.enqueue(database: database) { db in
        _ = TiebaSQLiteCore.executeScript(db, schema)
      }
      return []
    }
    var seen = Set<String>()
    var items: [Item] = []
    for row in rows {
      let keyword = TiebaSimpleRowParser.string(row["keyword"]) ?? ""
      guard !keyword.isEmpty, seen.insert(keyword.lowercased()).inserted else { continue }
      items.append(Item(
        keyword: keyword,
        timestamp: TiebaSimpleRowParser.double(row["timestamp"]) ?? 0
      ))
      if items.count >= safeLimit { break }
    }
    return items
  }

  /// 写事务失败（只为把 SQLite 错误文本抛出来触发回滚；调用方 catch 后走兜底读）。
  private struct SearchHistoryWriteError: LocalizedError, Sendable {
    var detail: String
    var errorDescription: String? { detail }
  }

  /// 落一条：同 scope 下去重 → 插入 → 只保留最近 limit 条。
  ///
  /// 原行为对照：旧实现是「begin → DELETE 去重 → INSERT → DELETE 截断 → commit，
  /// 失败 rollback」+ 提交后再 load()——三条事务语句各自抢一次连接锁，别的线程的
  /// SQL 会挤进事务中间（回滚时被一起带走）。现在三写一读都在同一个 `writeAsync`
  /// 事务里：同一把锁内「读-改-写」，去重键（forum_id + lower(keyword)）、毫秒
  /// 时间戳、只留最近 limit 条的口径全部不变；返回值仍是提交后的最新列表。
  @discardableResult
  static func append(keyword: String, forumId: String?, limit: Int) async -> [Item] {
    guard limit > 0 else { return [] }
    let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return await loadAsync(forumId: forumId, limit: limit) }
    let scope = forumId ?? ""
    let timestamp = Int(Date().timeIntervalSince1970 * 1000)
    do {
      return try await TiebaSQLite.shared.writeAsync(database: database) { db in
        if let detail = TiebaSQLiteCore.execute(
          db,
          "DELETE FROM search_history WHERE forum_id = ? AND lower(keyword) = lower(?)",
          bind: { statement in
            TiebaSQLiteCore.bind(statement, 1, scope)
            TiebaSQLiteCore.bind(statement, 2, trimmed)
          }
        ) {
          throw SearchHistoryWriteError(detail: detail)
        }
        if let detail = TiebaSQLiteCore.execute(
          db,
          "INSERT INTO search_history (forum_id, keyword, timestamp) VALUES (?, ?, ?)",
          bind: { statement in
            TiebaSQLiteCore.bind(statement, 1, scope)
            TiebaSQLiteCore.bind(statement, 2, trimmed)
            sqlite3_bind_int64(statement, 3, Int64(timestamp))
          }
        ) {
          throw SearchHistoryWriteError(detail: detail)
        }
        if let detail = TiebaSQLiteCore.execute(
          db,
          "DELETE FROM search_history WHERE forum_id = ? AND id NOT IN ("
            + " SELECT id FROM search_history WHERE forum_id = ?"
            + " ORDER BY timestamp DESC, id DESC LIMIT ?)",
          bind: { statement in
            TiebaSQLiteCore.bind(statement, 1, scope)
            TiebaSQLiteCore.bind(statement, 2, scope)
            TiebaSQLiteCore.bind(statement, 3, limit)
          }
        ) {
          throw SearchHistoryWriteError(detail: detail)
        }
        // 同一事务内读回：与旧的「提交后再 load」看到同一份最新数据，且不用再排队。
        return historyItems(db, scope: scope, limit: limit)
      }
    } catch {
      // 表/索引尚未建（历史迁移未跑过）：旧实现回滚后由 load() 补建 schema 返回 []；
      // 这里同样补建一次 schema 再读，语义等价且不在调用线程上同步等库。
      await ensureSchema()
      return await loadAsync(forumId: forumId, limit: limit)
    }
  }

  /// 异步读（后台任务里要读列表时用；避免在主线程同步 query）。
  ///
  /// 原行为对照：语义与上面的 `load(forumId:limit:)` 完全相同（同 SQL、同去重、
  /// 同 limit），只是把语句放到 TiebaSQLite 的串行 IO 队列上执行。
  ///
  /// 主线程调用点（搜索页历史区）应迁移到本方法：`load` 的同步 query 会在主线程
  /// 等 TiebaSQLite 的连接锁，冷启动/后台写事务期间就是掉帧窗口。
  static func loadAsync(forumId: String?, limit: Int) async -> [Item] {
    let scope = forumId ?? ""
    do {
      return try await TiebaSQLite.shared.readAsync(database: database) { db in
        historyItems(db, scope: scope, limit: limit)
      }
    } catch {
      await ensureSchema()
      return (try? await TiebaSQLite.shared.readAsync(database: database) { db in
        historyItems(db, scope: scope, limit: limit)
      }) ?? []
    }
  }

  /// 补建表/索引（旧实现加载时建表的等价物，换成 IO 队列上的短事务）。
  private static func ensureSchema() async {
    _ = try? await TiebaSQLite.shared.writeAsync(database: database) { db in
      _ = TiebaSQLiteCore.executeScript(db, schema)
    }
  }

  /// 事务内/队列上的读：`SELECT keyword, timestamp` + 小写关键词去重 + limit。
  /// 与 `load(forumId:limit:)` 的过滤/去重/截断逐条等价，只是直接用句柄执行。
  private static func historyItems(_ db: OpaquePointer, scope: String, limit: Int) -> [Item] {
    guard limit > 0 else { return [] }
    guard let prepared = TiebaSQLiteCore.prepareCached(
      db,
      "SELECT keyword, timestamp FROM search_history WHERE forum_id = ?"
        + " ORDER BY timestamp DESC, id DESC LIMIT ?"
    ) else { return [] }
    defer { prepared.recycle() }
    let statement = prepared.statement
    TiebaSQLiteCore.bind(statement, 1, scope)
    TiebaSQLiteCore.bind(statement, 2, limit)
    var seen = Set<String>()
    var items: [Item] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      let keyword = TiebaSQLiteCore.columnString(statement, 0) ?? ""
      guard !keyword.isEmpty, seen.insert(keyword.lowercased()).inserted else { continue }
      items.append(Item(
        keyword: keyword,
        timestamp: sqlite3_column_double(statement, 1)
      ))
      if items.count >= limit { break }
    }
    return items
  }

  /// 删除一条历史并按同一 scope 读回列表。
  ///
  /// [同步版·过渡保留] 仅供后台线程或尚未迁移的旧调用点使用：它先 `run`（写锁）
  /// 再 `load`（读锁），两步之间别的写者可以插进来，返回值不是严格快照。
  /// 主线程/异步上下文请改用 `removeAsync(keyword:forumId:limit:)`。
  static func remove(keyword: String, forumId: String?, limit: Int) -> [Item] {
    _ = try? TiebaSQLite.shared.run(
      database: database,
      sql: "DELETE FROM search_history WHERE forum_id = ? AND lower(keyword) = lower(?)",
      params: [["v": forumId ?? ""], ["v": keyword.trimmingCharacters(in: .whitespacesAndNewlines)]]
    )
    return load(forumId: forumId, limit: limit)
  }

  /// 删除一条历史（`writeAsync` 单事务版）：DELETE 与读回在同一个连接锁/事务里，
  /// 期间没有别的线程能插队——消除旧实现「写一次锁、读一次锁」的跨锁窗口。
  static func removeAsync(keyword: String, forumId: String?, limit: Int) async -> [Item] {
    let scope = forumId ?? ""
    let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    do {
      return try await TiebaSQLite.shared.writeAsync(database: database) { db in
        _ = TiebaSQLiteCore.execute(
          db,
          "DELETE FROM search_history WHERE forum_id = ? AND lower(keyword) = lower(?)",
          bind: { statement in
            TiebaSQLiteCore.bind(statement, 1, scope)
            TiebaSQLiteCore.bind(statement, 2, trimmed)
          }
        )
        return historyItems(db, scope: scope, limit: limit)
      }
    } catch {
      // 与 append 的失败兜底同口径：表/索引不存在时补建一次 schema 再读。
      await ensureSchema()
      return await loadAsync(forumId: forumId, limit: limit)
    }
  }

  /// 清空某个 scope 的历史。
  ///
  /// [同步版·过渡保留] 同 `remove`：主线程/异步上下文请改用 `clearAsync(forumId:)`。
  static func clear(forumId: String?) {
    _ = try? TiebaSQLite.shared.run(
      database: database,
      sql: "DELETE FROM search_history WHERE forum_id = ?",
      params: [["v": forumId ?? ""]]
    )
  }

  /// 清空某个 scope（`writeAsync` 单事务版；失败兜底补建 schema）。
  static func clearAsync(forumId: String?) async {
    let scope = forumId ?? ""
    do {
      _ = try await TiebaSQLite.shared.writeAsync(database: database) { db in
        _ = TiebaSQLiteCore.execute(
          db,
          "DELETE FROM search_history WHERE forum_id = ?",
          bind: { statement in
            TiebaSQLiteCore.bind(statement, 1, scope)
          }
        )
      }
    } catch {
      await ensureSchema()
    }
  }
}
