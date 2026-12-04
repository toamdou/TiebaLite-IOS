// 搜索数据访问（搜索专用 web 通道）：
// 三个 /mo/q/search/* 端点（贴/吧/人）与吧内搜索（混合接口 + fname 限定）。
// 行字典直接产出列表行（kind=feed / kind=simple），搜索历史走统一 SQLite。
import Foundation
import SQLite3

enum TiebaSearchAPI {
  struct ThreadHit {
    var id = ""
    var row: [String: Any] = [:]
  }

  struct ForumHit {
    var name = ""
    var row: [String: Any] = [:]
  }

  struct UserHit {
    var uid = ""
    var row: [String: Any] = [:]
  }

  struct PostHit {
    var threadId = ""
    var postId = ""
    var floor = 0
    /// 命中落点在第几楼就决定去哪：第 1 楼 = 主贴本体 → 帖子页；第 2 楼起的回复
    /// → 楼中楼。引擎的 type/main_post 标签不可靠——实测第 1 楼的命中也会带
    ///（用户实证：主贴结果被套进"第 1 楼回复"）。
    var isReply = false
    var row: [String: Any] = [:]
  }

  // MARK: - 输入联想（原 Kotlin searchSuggestionsFlow / /c/s/searchSug cmd=309438）

  /// 搜索框输入联想：返回服务端建议词（最多 10 条）。匿名可读（2026-09-17 实测）。
  /// isforum=0 = 关键词联想；返回的 forum_loc/forumList 本页不用。
  static func suggest(word: String) async throws -> [String] {
    let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }
    let data = try await TiebaForumAPI.protoPost(
      path: "/c/s/searchSug", cmd: "309438&format=protobuf"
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

  static func clearThreadPageCache() {
    threadPageCache.removeAllObjects()
  }

  static func threads(
    keyword: String,
    page: Int,
    order: Int
  ) async throws -> (hits: [ThreadHit], hasMore: Bool) {
    let cacheKey = "\(keyword)\u{1F}\(page)\u{1F}\(order)" as NSString
    if let box = threadPageCache.object(forKey: cacheKey), box.isFresh {
      return (box.hits, box.hasMore)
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
      var hit = ThreadHit()
      hit.id = id
      hit.row = threadRow(item, keyword: keyword)
      return hit.row.isEmpty ? nil : hit
    }
    let hasMore = (TiebaSimpleRowParser.double(data["has_more"] ?? data["hasMore"]) ?? 0) == 1
    threadPageCache.setObject(ThreadPageBox(hits: hits, hasMore: hasMore), forKey: cacheKey)
    return (hits, hasMore)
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
      hit.floor = Int(TiebaSimpleRowParser.double(item["floor"] ?? postInfo?["floor"]) ?? 0)
      hit.isReply = (TiebaSimpleRowParser.double(item["floor"] ?? postInfo?["floor"]) ?? 0) > 1
      hit.row = postRow(item)
      return hit
    }
    let hasMore = (TiebaSimpleRowParser.double(data["has_more"] ?? data["hasMore"]) ?? 0) == 1
      || (data["has_more"] == nil && data["hasMore"] == nil && hits.count >= 30)
    return (hits, hasMore)
  }

  // MARK: - 行字典

  /// 贴结果 → 信息流行（旧实现搜索结果列表的投影）。
  private static func threadRow(_ item: [String: Any], keyword: String) -> [String: Any] {
    let user = item["user"] as? [String: Any] ?? [:]
    let mainPost = item["main_post"] as? [String: Any] ?? item["mainPost"] as? [String: Any] ?? [:]
    let media = array(item["media"]) ?? array(mainPost["media"]) ?? []
    let createSeconds = TiebaSimpleRowParser.double(item["modified_time"] ?? item["modifiedTime"] ?? item["time"]) ?? 0
    // 吧名兜底：forum_name → forumInfo.forum_name；头像 forum_info.avatar
    // ?? forumInfo.avatar（逐键兜底，不能整体取一个字典）。缺名会让左下角
    // 吧徽章整块不渲染（用户反馈）。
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
      // 旧实现的搜索结果列表：服务端不带头像时按吧名读全站吧头像 KV 缓存
      //（forum_avatars_v1，只读；搜索帖 forumId 恒空 → n:<吧名> 键）。
      forumAvatar = TiebaForumAvatarCache.shared.cached(key: key)
    }
    var thread: [String: Any] = [
      "id": TiebaSimpleRowParser.string(item["tid"]) ?? "",
      "title": TiebaSimpleRowParser.string(item["title"]) ?? "",
      "forumName": forumName,
      "forumAvatar": forumAvatar,
      // 屏蔽作者要用 uid：搜索结果的行内菜单里有「屏蔽」项，而 blockAuthor 读的正是 row["authorId"]
      // （Features/Search/TiebaSearchViewController.swift 的 guard !uid.isEmpty）。这里不补这个键，
      // 菜单项就是可见可点但永无效果的静默死动作。别名顺序照本文件既有习惯（先 id 再 uid/user_id）。
      "authorId": TiebaSimpleRowParser.string(user["id"] ?? user["uid"] ?? user["user_id"] ?? user["userId"]) ?? "",
      "authorName": TiebaSimpleRowParser.string(user["user_name"] ?? user["userName"]) ?? "",
      "authorNameShow": TiebaSimpleRowParser.string(user["show_nickname"] ?? user["showNickname"]) ?? "",
      "authorPortrait": TiebaSimpleRowParser.string(user["portrait"]) ?? "",
      "authorIP": TiebaSimpleRowParser.string(
        user["ip_location"] ?? user["ipLocation"] ?? user["ip_address"] ?? user["ipAddress"]
      ) ?? "",
      "replyNum": TiebaSimpleRowParser.double(item["post_num"] ?? item["postNum"]) ?? 0,
      "zanNum": TiebaSimpleRowParser.double(item["like_num"] ?? item["likeNum"]) ?? 0,
      "shareNum": TiebaSimpleRowParser.double(item["share_num"] ?? item["shareNum"]) ?? 0,
      "createTime": createSeconds > 0 ? createSeconds * 1000 : 0,
      "isVideo": media.contains { (($0["type"] as? String) ?? "pic") == "video" },
      "abstract": htmlToText(TiebaSimpleRowParser.string(item["content"]) ?? ""),
      "hasAgree": false,
    ]
    thread["mediaList"] = media.enumerated().map { index, raw -> [String: Any] in
      let big = TiebaSimpleRowParser.string(raw["big_pic"] ?? raw["bigPic"]) ?? ""
      let src = TiebaSimpleRowParser.string(raw["src"]) ?? ""
      let small = TiebaSimpleRowParser.string(raw["small_pic"] ?? raw["smallPic"]) ?? ""
      // 契约对齐 TiebaRowMetrics.parseMedia（搜索 API 无 proto 三档——只有
      // pic/item 原图与 crop 压缩两档）：src=压缩档（卡片，等价于 feed 的 g=0
      // 静态档位；对 GIF 仍为动图字节，服务端没给静态档）、smallSrc=原图档
      // （GIF 探测/查看器大图档）、originSrc=原图（保存/查看原图）。
      let compressed = small.isEmpty ? (src.isEmpty ? big : src) : small
      let full = big.isEmpty ? (src.isEmpty ? small : src) : big
      return [
        "type": ((raw["type"] as? String) ?? "pic") == "video" ? "video" : "image",
        "src": compressed,
        "smallSrc": full,
        "originSrc": full,
        "width": TiebaSimpleRowParser.double(raw["width"]) ?? 300,
        "height": TiebaSimpleRowParser.double(raw["height"]) ?? 300,
        "index": index,
      ]
    }
    // issue #16 第 5 点：搜索结果卡图片比例三档（原始 / 1:1 / 9:16）。
    // 行度量只读宽高比，改 height = width × factor 即可，**不下载任何额外字节**。
    // 兼容旧键：searchImageRatio 未设置时读 searchImagePortrait916 决定默认档。
    let ratio = TiebaPreferenceSnapshot.string("searchImageRatio")
      ?? (TiebaPreferenceSnapshot.bool("searchImagePortrait916", default: false)
        ? "portrait" : "original")
    if ratio != "original", var mediaList = thread["mediaList"] as? [[String: Any]] {
      let factor: Double = ratio == "square" ? 1.0 : 16.0 / 9.0
      for index in mediaList.indices {
        let width = TiebaSimpleRowParser.double(mediaList[index]["width"]) ?? 0
        let base = width > 0 ? width : 300
        mediaList[index]["width"] = base
        mediaList[index]["height"] = base * factor
      }
      thread["mediaList"] = mediaList
    }
    var options = TiebaFeedRowBuilder.Options.current()
    options.imageContextMenu = true
    // 搜索结果也走「不感兴趣」三件套（面板 + 上报 + 折叠退场），与动态流同一套菜单项；
    // 搜索卡渲染 ×（不感兴趣）按钮，属用户新增要求。
    options.closeMenuOptions = ["dislike", "block", "copy-title"]
    var row = TiebaFeedRowBuilder.make(thread: thread, options: options)
    // issue #16：搜索卡标记 —— 行排版据此走「两行作者区 + 正文与头像左对齐」。
    // 是否生效由偏好 searchCardTwoLine 决定（默认开；关掉即回旧版单行头部）。
    row["searchCard"] = true
    // 关键词高亮（只影响渲染层）：行模型据此给标题/摘要命中处上色；网络结构与
    // 分页缓存键（本已按 keyword 分桶）都不变。
    if !keyword.isEmpty {
      row["highlightQuery"] = keyword
    }
    return row
  }

  /// 吧结果 → 通用行（旧实现的吧结果卡片：padding 14 / 头像 44 / 标题
  /// calloutBold 16-21 / 副标题 footnote 13-18 / 卡内 gap 3，距屏水平 10）。
  /// user 变体默认（粉丝关注行）是 40 头像 + 14/11 字号，必须逐项覆盖。
  private static func forumRow(_ item: [String: Any]) -> [String: Any] {
    let members = TiebaSimpleRowParser.double(
      item["concern_num_ori"] ?? item["concernNumOri"] ?? item["concern_num"]
        ?? item["member_num"] ?? item["memberNum"]
    ) ?? 0
    let threads = TiebaSimpleRowParser.double(
      item["post_num_ori"] ?? item["postNumOri"] ?? item["post_num"]
        ?? item["thread_num"] ?? item["threadNum"]
    ) ?? 0
    let liked = (TiebaSimpleRowParser.double(item["has_concerned"] ?? item["hasConcerned"]) ?? 0) == 1
    let subtitle = "\(TiebaForumFormat.count(Int(members))) 关注 ·"
      + " \(TiebaForumFormat.count(Int(threads))) 贴子\(liked ? " · 已关注" : "")"
    let name = TiebaSimpleRowParser.string(item["forum_name"] ?? item["forumName"]) ?? ""
    return [
      "kind": "simple",
      "variant": "user",
      "avatar": TiebaSimpleRowParser.string(item["avatar"]) ?? "",
      "avatarInitial": String(name.prefix(1)),
      "avatarSize": 44,
      "title": name.isEmpty ? "" : "\(name)吧",
      "titleSize": 16,
      "titleWeight": 600,
      "titleLineHeight": 21,
      "subtitle": subtitle,
      "subtitleSize": 13,
      "subtitleLineHeight": 18,
      "chevron": true,
      "marginH": 10,
      "marginV": 6,
      "paddingH": 14,
      "paddingV": 14,
      "gap": 12,
      "radius": 20,
      "borderWidth": 0.5,
      "subtitleMarginTop": 3,
    ]
  }

  /// 人结果 → 通用行（旧实现的用户结果卡片：同横排卡 / 头像 44 / 昵称
  /// calloutBold 16-21 / 简介 footnote 13-18（HTML 去标签）/ 粉丝 caption1，
  /// 卡内 gap 2；fansNum = 0 不显示粉丝行）。
  private static func userRow(_ item: [String: Any]) -> [String: Any] {
    let name = TiebaSimpleRowParser.string(item["name"] ?? item["user_name"] ?? item["userName"]) ?? ""
    let nameShow = TiebaSimpleRowParser.string(item["show_nickname"] ?? item["name_show"] ?? item["nameShow"]) ?? ""
    let fans = TiebaSimpleRowParser.double(
      item["fans_num_ori"] ?? item["fansNumOri"] ?? item["fans_num"]
    ) ?? 0
    let intro = htmlToText(TiebaSimpleRowParser.string(item["intro"]) ?? "")
    var parts: [String] = []
    if !intro.isEmpty { parts.append(intro) }
    if fans > 0 { parts.append("\(TiebaForumFormat.count(Int(fans))) 粉丝") }
    let displayName = nameShow.isEmpty ? name : nameShow
    return [
      "kind": "simple",
      "variant": "user",
      "avatar": TiebaSimpleRowParser.string(item["portrait"]) ?? "",
      "avatarInitial": String(displayName.prefix(1)),
      "avatarSize": 44,
      "title": displayName,
      "titleSize": 16,
      "titleWeight": 600,
      "titleLineHeight": 21,
      "subtitle": parts.joined(separator: " · "),
      "subtitleSize": 13,
      "subtitleLineHeight": 18,
      "chevron": true,
      "marginH": 10,
      "marginV": 6,
      "paddingH": 14,
      "paddingV": 14,
      "gap": 12,
      "radius": 20,
      "borderWidth": 0.5,
      "subtitleMarginTop": 2,
    ]
  }

  /// 吧内搜索的单条回复 → 消息行（头像 + 昵称 + 正文 + 原贴标题 + 时间）。
  private static func postRow(_ item: [String: Any]) -> [String: Any] {
    let user = item["user"] as? [String: Any] ?? [:]
    let seconds = TiebaSimpleRowParser.double(item["modified_time"] ?? item["time"]) ?? 0
    let name = TiebaSimpleRowParser.string(user["user_name"] ?? user["userName"]) ?? ""
    let nameShow = TiebaSimpleRowParser.string(user["show_nickname"] ?? user["showNickname"]) ?? ""
    return [
      "kind": "simple",
      "variant": "message",
      "avatar": TiebaSimpleRowParser.string(user["portrait"]) ?? "",
      "avatarInitial": String((nameShow.isEmpty ? name : nameShow).prefix(1)),
      "name": nameShow.isEmpty ? name : nameShow,
      "content": htmlToText(TiebaSimpleRowParser.string(item["content"]) ?? ""),
      "threadTitle": TiebaSimpleRowParser.string(item["title"]) ?? "",
      "time": seconds > 0 ? TiebaTimeText.relative(ms: seconds * 1000) : "",
      "replyNum": TiebaSimpleRowParser.double(item["post_num"] ?? item["postNum"]) ?? 0,
      "marginH": 10,
      "marginV": 6,
      "paddingH": 16,
      "paddingV": 16,
      "radius": 12,
      "borderWidth": 0.5,
    ]
  }

  // MARK: - 传输

  private static let baiduIdKey = "@tiebalite:baiduid"

  private static func getJSON(
    path: String,
    query: [String: String],
    keyword: String,
    referer: String? = nil
  ) async throws -> [String: Any] {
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

    let refererValue = referer
      ?? "https://tieba.baidu.com/mo/q/hybrid/search?keyword=\(escape(keyword))"
        + "&_webview_time=\(Int(Date().timeIntervalSince1970 * 1000))"
    let response = try await TiebaHttpClient.shared.send(
      urlString: url.absoluteString,
      method: "GET",
      headers: [
        "User-Agent": "tieba/12.35.1.0 skin/default",
        "Pragma": "no-cache",
        "Cache-Control": "no-cache",
        "Accept": "application/json, text/plain, */*",
        "Accept-Language": "zh-CN,zh;q=0.9",
        "X-Requested-With": "com.baidu.tieba",
        "Referer": refererValue,
        "Cookie": cookies.joined(separator: "; "),
      ],
      body: nil,
      formParts: [],
      requestId: "native-search-\(UUID().uuidString)",
      timeoutMs: 15000
    )
    guard (200..<300).contains(response.status) else { throw TiebaForumAPIError.http(response.status) }
    captureBaiduId(response.setCookies)
    guard let object = try? JSONSerialization.jsonObject(with: response.bodyData) as? [String: Any]
    else { throw TiebaForumAPIError.invalidResponse }
    return object
  }

  /// 搜索通道的唯一副作用：服务端回吐 BAIDUID 时落 KV（首次请求不带）。
  private static func captureBaiduId(_ setCookies: [String]) {
    for cookie in setCookies {
      guard let range = cookie.range(of: "BAIDUID=", options: .caseInsensitive) else { continue }
      let value = cookie[range.upperBound...].prefix { $0 != ";" }
      guard !value.isEmpty else { continue }
      try? TiebaKvStore.shared.set(key: baiduIdKey, value: String(value))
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
    guard html.contains("<") else { return collapse(html) }
    var text = html
    for raw in ["script", "style"] {
      text = text.replacingOccurrences(
        of: "<\(raw)[^>]*>[\\s\\S]*?</\(raw)>",
        with: " ",
        options: [.regularExpression, .caseInsensitive]
      )
    }
    text = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
    let entities = [
      "&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"",
      "&#39;": "'", "&apos;": "'", "&hellip;": "…", "&mdash;": "—", "&ldquo;": "“",
      "&rdquo;": "”", "&middot;": "·", "&copy;": "©",
    ]
    for (key, value) in entities {
      text = text.replacingOccurrences(of: key, with: value, options: .caseInsensitive)
    }
    return collapse(text)
  }

  private static func collapse(_ text: String) -> String {
    text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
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
    guard let rows = try? TiebaSQLite.shared.query(
      database: database,
      sql: "SELECT keyword, timestamp FROM search_history WHERE forum_id = ?"
        + " ORDER BY timestamp DESC, id DESC",
      params: [["v": forumId ?? ""]]
    ) else {
      // 表尚未建（历史迁移未跑过）：补建，不改动已有数据。
      try? TiebaSQLite.shared.exec(database: database, sql: schema)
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
      if items.count >= limit { break }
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
    guard let prepared = TiebaSQLiteCore.prepareCached(
      db,
      "SELECT keyword, timestamp FROM search_history WHERE forum_id = ?"
        + " ORDER BY timestamp DESC, id DESC"
    ) else { return [] }
    defer { prepared.recycle() }
    let statement = prepared.statement
    TiebaSQLiteCore.bind(statement, 1, scope)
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
