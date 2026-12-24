// 帖子详情数据访问（pbPage 通道）。
// 与 TiebaForumAPI 同一条 v12 proto 传输；本文件解码生成类型后直接产出**类型化**
// 视图模型（原生页面不再需要 JSON 字典/描述符注册表，也就不再依赖运行时初始化）。
import Foundation
import SwiftProtobuf

// MARK: - 视图模型

enum TiebaThreadContentSegment: Sendable {
  case text(String)
  case emoji(String)
  case emoticon(name: String, src: String)
  case image(TiebaThreadImage)
  case video(TiebaThreadVideo)
  case audio(src: String, duration: Double)
  case link(text: String, url: String)
  case at(uid: String, text: String)
}

struct TiebaThreadImage: Sendable {
  /// 列表显示档（cdn_src，g=0 强制静态压缩）。
  var src = ""
  /// 大图档（big_cdn_src，w=1920 压缩、保留动图字节）：查看器默认档。
  var bigSrc = ""
  /// 原图档（origin_src）：查看器「查看原图」与保存/分享。
  var originSrc = ""
  var width = 0.0
  var height = 0.0
  var isLongPic = false
  var showOriginalBtn = false

  var aspect: Double {
    width > 0 && height > 0 ? width / height : 1
  }

  /// 竖长图（长宽比阈值 2.4）。
  var isTall: Bool {
    width > 0 && height > 0 && height / width > 2.4
  }
}

struct TiebaThreadVideo: Sendable {
  var src = ""
  var poster = ""
  var width = 280.0
  var height = 158.0

  var aspect: Double {
    width > 0 && height > 0 ? width / height : 16.0 / 9.0
  }
}

struct TiebaThreadSubPost: Sendable {
  var id = ""
  var authorId = ""
  var authorName = ""
  var authorNameShow = ""
  var authorPortrait = ""
  var authorLevel = 0
  var content: [TiebaThreadContentSegment] = []
  var createTimeMs = 0.0

  var displayName: String {
    authorNameShow.isEmpty ? authorName : authorNameShow
  }
}

// MARK: - 投票（ThreadInfo.poll_info）

/// 投票选项。`index` 是**从 1 开始的选项序号**（服务端 `options` 字段用的就是它，
/// 不是 `id`）；`num` 是该选项当前票数。
struct TiebaThreadPollOption: Sendable {
  var id = 0
  var num = 0
  var text = ""
  var image = ""
  var index = 0
}

/// 帖内投票（`ThreadInfo.poll_info` 的视图模型）。
///
/// 字段口径来自 `PollInfo.pb.swift`；`polled_value` 是逗号分隔的已选序号字符串
/// （如 "1" / "1,3"），这里解析成 `polledIndexes`。`type`/`status`/`lastTime` 的
/// 取值语义尚未抓包确认（只透传，UI 不据此禁用），截止判定只认 `endTime`。
struct TiebaThreadPoll: Sendable {
  var title = ""
  var type = 0
  var isMulti = false
  /// 参与人数（PollInfo.total_num；部分服务端只回 total_poll，取二者较大值）。
  var totalNum = 0
  var totalPoll = 0
  var isPolled = false
  /// 已投票的选项序号（1-based，来自 polledValue）。
  var polledIndexes: [Int] = []
  var tips = ""
  /// 截止时间（Unix 秒；0 = 无截止/未知）。
  var endTime: Int32 = 0
  var lastTime: UInt32 = 0
  var status = 0
  var options: [TiebaThreadPollOption] = []

  var displayTotal: Int {
    max(totalNum, totalPoll)
  }

  /// 是否已截止：只认 endTime（type/status 语义未确认，不参与判定）。
  var isClosed: Bool {
    endTime > 0 && Int(Date().timeIntervalSince1970) >= Int(endTime)
  }

  func hasVoted(_ index: Int) -> Bool {
    polledIndexes.contains(index)
  }

  /// 弹层/无障碍文案用的选项百分比（0…1；总票数为 0 时按 0）。
  func ratio(of option: TiebaThreadPollOption) -> Double {
    let total = max(displayTotal, 1)
    return min(1, max(0, Double(option.num) / Double(total)))
  }

  /// 投票成功的乐观结算：把 `indexes` 差额计进票数/总票数（服务端 addPollPost
  /// 不返回新计数，只能本地结算；失败时调用方整体回滚成旧值）。
  mutating func applyingVote(indexes: [Int]) {
    let old = Set(polledIndexes)
    let new = Set(indexes)
    for position in options.indices {
      let sequence = options[position].index
      if new.contains(sequence), !old.contains(sequence) {
        options[position].num += 1
      } else if !new.contains(sequence), old.contains(sequence) {
        options[position].num = max(0, options[position].num - 1)
      }
    }
    let added = new.subtracting(old).count
    let removed = old.subtracting(new).count
    totalNum = max(0, totalNum + added - removed)
    totalPoll = max(0, totalPoll + added - removed)
    polledIndexes = new.sorted()
    isPolled = true
  }
}

struct TiebaThreadPost: Sendable {
  var id = ""
  var floor = 0
  var authorId = ""
  var authorName = ""
  var authorNameShow = ""
  var authorPortrait = ""
  var authorLevel = 0
  /// 该吧等级头衔（User.level_name，服务端随作者一起下发，如「F2.8」）。
  var authorLevelName = ""
  var content: [TiebaThreadContentSegment] = []
  var createTimeMs = 0.0
  var ipLocation = ""
  var subPosts: [TiebaThreadSubPost] = []
  var subPostNum = 0
  var agreeNum = 0
  var isAgree = false
  /// 点踩数（PbPost.agree.disagree_num；(agree_type 语义待抓包确认)。
  var disagreeNum = 0
  /// 当前用户是否踩过这层：服务端无字段可判，只在会话内由本地乐观态维护（见映射层注释）。
  var isDisagree = false
  /// 帖内投票（只有首楼持有；来自 ThreadInfo.poll_info，见 makePage）。
  var poll: TiebaThreadPoll?

  var displayName: String {
    authorNameShow.isEmpty ? authorName : authorNameShow
  }

  var images: [TiebaThreadImage] {
    content.compactMap {
      if case .image(let image) = $0 { return image }
      return nil
    }
  }

  /// 正文纯文本：@ 段按服务端 text（自带前缀）补足，文本类段拼接，媒体段跳过。
  var plainText: String {
    content.map { segment in
      switch segment {
      case .text(let text), .emoji(let text), .emoticon(let text, _): return text
      case .at(_, let text): return TiebaViewModelMapper.atDisplayText(text)
      case .link(let text, _): return text
      case .image, .video, .audio: return ""
      }
    }.joined().tiebaWithoutReplacementCharacters
  }
}

struct TiebaThreadInfo: Sendable {
  var id = ""
  var title = ""
  var forumId = ""
  var forumName = ""
  var forumAvatar = ""
  var authorId = ""
  var authorName = ""
  var authorNameShow = ""
  var authorPortrait = ""
  var authorLevel = 0
  var authorIp = ""
  var replyNum = 0
  var viewNum = 0
  var zanNum = 0
  var hasAgree = false
  var createTimeMs = 0.0
  var firstPostId = ""
  /// 帖内投票（ThreadInfo.poll_info 的原样映射；首楼行会拷贝一份用于渲染）。
  var poll: TiebaThreadPoll?

  var displayName: String {
    authorNameShow.isEmpty ? authorName : authorNameShow
  }
}

struct TiebaThreadPage: Sendable {
  var thread: TiebaThreadInfo?
  var posts: [TiebaThreadPost] = []
  var current = 1
  var total = 0
  var hasMore = false
}

/// 楼中楼一页：floorPost = 目标楼层本体（nil = 服务端未下发）。
struct TiebaThreadFloorPage: Sendable {
  var floorPost: TiebaThreadPost?
  var subPosts: [TiebaThreadPost] = []
  var current = 1
  var total = 0
  var hasMore = false
}

// MARK: - 数据访问

enum TiebaThreadAPI {
  /// 帖子页：优先读持久缓存（SWR），成功写原始 protobuf Data，失败回退最近缓存。
  /// 缓存键含当前账号、thread/page/postId/seeLz/sort，切号或换排序不会串数据。
  ///
  /// `preferCache` 默认 true —— **每次进帖都该先拿缓存**。旧实现在这里有个
  /// 「本进程同一 scope 只 seed 一次」的闸门，导致退出再进（同一 threadId ⇒ 同一
  /// scope）第二次直接短路走网络，用户看到的就是「再进一次反而不能秒开」。
  /// 只有用户主动下拉刷新才传 false（他要的就是最新内容，不能被缓存挡住）。
  static func page(
    threadId: String,
    page: Int,
    postId: String?,
    seeLz: Bool,
    sort: TiebaThreadSort,
    preferCache: Bool = true,
    retryRead: Bool = true
  ) async throws -> TiebaThreadPage {
    guard threadId.isEmpty == false else { throw TiebaForumAPIError.invalidURL }
    let scope = cacheScope(
      threadId: threadId,
      page: page,
      postId: postId,
      seeLz: seeLz,
      sort: sort
    )
    if preferCache,
       let entry = await TiebaPageCache.shared.load(
         scope: scope,
         maxStale: TiebaPageCacheKind.thread.maxStale
       ),
       TiebaPageCache.isScopeCurrent(scope),
       let cached = try? await decodeCachedPage(
         entry: entry,
         scope: scope,
         threadId: threadId,
         page: page
       ) {
      if entry.isFresh() == false {
        scheduleRevalidate(
          scope: scope,
          threadId: threadId,
          page: page,
          postId: postId,
          seeLz: seeLz,
          sort: sort
        )
      }
      return cached
    }

    do {
      let data = try await fetchRawPageData(
        threadId: threadId,
        page: page,
        postId: postId,
        seeLz: seeLz,
        sort: sort,
        retryRead: retryRead
      )
      let result = try await decodePageData(data, threadId: threadId, page: page)
      if TiebaPageCache.isScopeCurrent(scope) {
        TiebaPageCache.shared.storeInBackground(
          scope: scope,
          payload: data,
          ttl: TiebaPageCacheKind.thread.freshTTL
        )
      }
      return result
    } catch {
      // preferCache 为 false 是用户显式触发的刷新/换档/强制重试：网络失败必须上抛，
      // 让页面保留旧内容并提示错误，不能拿旧缓存冒充刷新成功。
      if preferCache,
         TiebaPageCache.isScopeCurrent(scope),
         TiebaPageCache.shouldFallbackToCache(error),
         let entry = await TiebaPageCache.shared.load(
           scope: scope,
           maxStale: TiebaPageCacheKind.thread.maxStale
         ),
         let cached = try? await decodeCachedPage(
           entry: entry,
           scope: scope,
           threadId: threadId,
           page: page
         ) {
        return cached
      }
      throw error
    }
  }

  // MARK: - 已解码 L1（按 payload 身份缓存，避免重复反序列化）

  private struct DecodedPageCacheState {
    var generation = -1
    var entries: [String: TiebaThreadPage] = [:]
    var order: [String] = []
  }

  private static let decodedPageCapacity = 16
  private static let decodedPageCache = TiebaMutex<DecodedPageCacheState>(DecodedPageCacheState())

  private static func decodedCacheKey(
    scope: TiebaPageCacheScope,
    entry: TiebaPageCacheEntry
  ) -> String {
    // 轻量 FNV-1a：只用于区分 payload 内容，不做安全用途；与 storageKey + fetchedAt
    // 一起保证同一页的新旧数据不会误命中。
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    entry.payload.withUnsafeBytes { raw in
      for byte in raw {
        hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
      }
    }
    return "\(scope.storageKey)\u{1F}\(entry.fetchedAt)\u{1F}\(entry.payload.count)\u{1F}\(String(hash, radix: 16))"
  }

  private static func cachedDecodedPage(for key: String, generation: Int) -> TiebaThreadPage? {
    decodedPageCache.withLock { state in
      if state.generation != generation {
        state.generation = generation
        state.entries.removeAll(keepingCapacity: true)
        state.order.removeAll(keepingCapacity: true)
        return nil
      }
      guard let page = state.entries[key] else { return nil }
      state.order.removeAll { $0 == key }
      state.order.append(key)
      return page
    }
  }

  private static func storeDecodedPage(
    _ page: TiebaThreadPage,
    for key: String,
    generation: Int
  ) {
    decodedPageCache.withLock { state in
      if state.generation != generation {
        // 只允许向更新的代际迁移；捕获到旧代际的异步解码结果直接丢弃。
        guard generation > state.generation else { return }
        state.generation = generation
        state.entries.removeAll(keepingCapacity: true)
        state.order.removeAll(keepingCapacity: true)
      }
      state.entries[key] = page
      state.order.removeAll { $0 == key }
      state.order.append(key)
      while state.order.count > decodedPageCapacity {
        let evicted = state.order.removeFirst()
        state.entries.removeValue(forKey: evicted)
      }
    }
  }

  private static func decodeCachedPage(
    entry: TiebaPageCacheEntry,
    scope: TiebaPageCacheScope,
    threadId: String,
    page: Int
  ) async throws -> TiebaThreadPage {
    let generation = TiebaPageCache.shared.memoryGeneration
    let key = decodedCacheKey(scope: scope, entry: entry)
    if let cached = cachedDecodedPage(for: key, generation: generation) {
      return cached
    }
    let decoded = try await decodePageData(entry.payload, threadId: threadId, page: page)
    // 解码期间缓存被清/删除（代际变化）则不回填，避免旧数据进入派生 L1。
    if TiebaPageCache.shared.memoryGeneration == generation {
      storeDecodedPage(decoded, for: key, generation: generation)
    }
    return decoded
  }

  /// 进帖预热用：该页是否已有**未过期**缓存（不触发网络/不更新 LRU）。
  static func hasFreshCachedPage(
    threadId: String,
    page: Int = 1,
    postId: String? = nil,
    seeLz: Bool = false,
    sort: TiebaThreadSort
  ) async -> Bool {
    guard !threadId.isEmpty else { return false }
    let scope = cacheScope(
      threadId: threadId,
      page: page,
      postId: postId,
      seeLz: seeLz,
      sort: sort
    )
    guard let entry = await TiebaPageCache.shared.load(
      scope: scope,
      maxStale: TiebaPageCacheKind.thread.maxStale,
      touch: false
    ) else { return false }
    return entry.isFresh() && TiebaPageCache.isScopeCurrent(scope)
  }

  private static func cacheScope(
    threadId: String,
    page: Int,
    postId: String?,
    seeLz: Bool,
    sort: TiebaThreadSort
  ) -> TiebaPageCacheScope {
    let pageKey = [
      threadId,
      String(page),
      postId ?? "",
      seeLz ? "lz" : "all",
      String(sort.rawValue),
    ].joined(separator: "\u{1F}")
    return TiebaPageCache.scope(kind: .thread, pageKey: pageKey)
  }

  private static func scheduleRevalidate(
    scope: TiebaPageCacheScope,
    threadId: String,
    page: Int,
    postId: String?,
    seeLz: Bool,
    sort: TiebaThreadSort
  ) {
    guard TiebaPageCache.shared.beginRevalidation(scope: scope) else { return }
    Task.detached(priority: .utility) {
      defer { TiebaPageCache.shared.endRevalidation(scope: scope) }
      guard TiebaPageCache.isScopeCurrent(scope) else { return }
      // SWR 二次发布：先记住旧 payload（touch:false 不扰动 LRU），回源成功后比较字节。
      // 只有内容真的变了才广播 —— 否则在屏列表会被服务端计数抖动反复刷新（闪跳）。
      let previousPayload = await TiebaPageCache.shared.load(
        scope: scope,
        maxStale: TiebaPageCacheKind.thread.maxStale,
        touch: false
      )?.payload
      guard TiebaPageCache.isScopeCurrent(scope),
            let data = try? await fetchRawPageData(
        threadId: threadId,
        page: page,
        postId: postId,
        seeLz: seeLz,
        sort: sort
      ) else { return }
      guard TiebaPageCache.isScopeCurrent(scope),
            (try? await validatePageData(data)) != nil else { return }
      // L1 内存 + 后台落盘：用户等这页时直接内存命中。
      TiebaPageCache.shared.storeInBackground(
        scope: scope,
        payload: data,
        ttl: TiebaPageCacheKind.thread.freshTTL
      )
      // 过期旧值已经先返回给调用方；内容确有变化才广播一次，消费方在同 generation 内
      // 做局部更新（不重建列表、不重出骨架；不订阅也不影响旧值可用）。
      if let previousPayload, previousPayload != data {
        TiebaPageCache.postDidRevalidate(scope: scope)
      }
    }
  }

  private static func fetchRawPageData(
    threadId: String,
    page: Int,
    postId: String?,
    seeLz: Bool,
    sort: TiebaThreadSort,
    retryRead: Bool = true
  ) async throws -> Data {
    // 业务语义合并键：预热、SWR 回源与用户进帖拉的是同一页时必须合并在途
    // （commonRequest 的毫秒时间戳让 body 哈希必不同，不传键合并率恒 0）。
    let uid = TiebaBackgroundSnapshot.shared.uid
    let coalescingKey = "threadpage|\(uid)|\(threadId)|\(page)|\(postId ?? "")|\(seeLz ? "lz" : "all")|\(sort.rawValue)"
    let makeRequest: (Tieba_CommonRequest) -> Tieba_PbPage_PbPageRequest = { common in
      var request = Tieba_PbPage_PbPageRequestData()
      request.common = common
      request.kz = Int64(threadId) ?? 0
      if let postId, let pid = Int64(postId) { request.pid = pid }
      request.pn = Int32(clamping: max(page, 1))
      if let postId, let pid = Int64(postId) { request.pid = pid }
      // r = 排序档位（热门 2 / 正序 0 / 倒序 1），服务端自己在 pb_sort_info 里列的
      // 就是这三档（实测：热门档回的是按热度重排、不带楼层的列表）。
      request.r = Int32(sort.rawValue)
      request.lz = seeLz ? 1 : 0
      // 服务端要求的非零常量（其余保持 proto 默认 0）。
      request.rn = 15
      request.withFloor = 1
      // 楼中楼预览只取前 3 条（见 post() 的 subPosts.prefix(3)）；原来拉 4 条
      // 白丢 ~10% 响应体积（perf.txt: 冗余载荷）。
      request.floorRn = 3
      request.floorSortType = 1
      request.qType = 2
      request.sourceType = 2
      request.objParam1 = "10"
      request.scrW = 1170
      request.scrH = 2532
      request.scrDip = 3
      var wrapper = Tieba_PbPage_PbPageRequest()
      wrapper.data = request
      return wrapper
    }
    if retryRead {
      return try await TiebaForumAPI.protoPost(
        path: "/c/f/pb/page",
        cmd: "302001&format=protobuf",
        coalescingKey: coalescingKey,
        makeRequest: makeRequest
      )
    }
    // 预热等后台只读路径可显式关闭重试：一次失败就静默返回，不额外占用网络。
    let protoData = try makeRequest(TiebaForumAPI.commonRequest()).serializedData()
    return try await TiebaNativeClient.shared.postV12ProtoNoRetry(
      path: "/c/f/pb/page",
      cmd: "302001&format=protobuf",
      protoData: protoData,
      coalescingKey: coalescingKey
    )
  }

  /// SWR 回源校验：只扫描顶层错误信封与 data 字段是否存在，不完整解码响应
  /// 也不构造整页视图模型（避免后台刷新为了“验证一下”白跑一遍 protobuf 解码/映射）。
  private static func validatePageData(_ data: Data) async throws {
    try await Task.detached(priority: .utility) {
      var reader = TiebaProtoReader(data)
      var hasData = false
      while let field = try reader.nextField() {
        switch field.field {
        case 1 where field.wire == 2:
          try TiebaProtoChannel.throwIfError(try reader.readBytes())
        case 2 where field.wire == 2:
          hasData = true
          try reader.skip(wire: field.wire)
        default:
          try reader.skip(wire: field.wire)
        }
      }
      guard hasData else { throw TiebaForumAPIError.invalidResponse }
    }.value
  }

  private static func decodePageData(
    _ data: Data,
    threadId: String,
    page: Int
  ) async throws -> TiebaThreadPage {
    let started = DispatchTime.now().uptimeNanoseconds
    let result = try await Task.detached(priority: .userInitiated) {
      let response = try Tieba_PbPage_PbPageResponse(serializedBytes: data)
      if response.hasError, response.error.errorCode != 0 {
        let message = response.error.errorMsg.trimmingCharacters(in: .whitespacesAndNewlines)
        throw TiebaViewModelError(
          code: Double(response.error.errorCode),
          message: message.isEmpty ? "帖子加载失败，请稍后重试" : response.error.errorMsg
        )
      }
      guard response.hasData else { throw TiebaForumAPIError.invalidResponse }
      return makePage(response.data, page: page)
    }.value
    TiebaPageCache.debugDidDecode(kind: .thread, pageKey: threadId, started: started)
    return result
  }

  /// 楼中楼（pbFloor，cmd=302002）：floorPost = 目标
  /// 楼层本体（楼中楼页顶部父楼的权威来源），subPosts 按时间升序分页。
  static func floor(
    threadId: String,
    postId: String,
    forumId: String,
    page: Int
  ) async throws -> TiebaThreadFloorPage {
    guard !threadId.isEmpty, !postId.isEmpty else { throw TiebaForumAPIError.invalidURL }
    let uid = TiebaBackgroundSnapshot.shared.uid
    let coalescingKey = "threadfloor|\(uid)|\(threadId)|\(postId)|\(forumId)|\(page)"
    let data = try await TiebaForumAPI.protoPost(
      path: "/c/f/pb/floor",
      cmd: "302002&format=protobuf",
      coalescingKey: coalescingKey
    ) { common in
      var request = Tieba_PbFloor_PbFloorRequestData()
      request.common = common
      request.kz = Int64(threadId) ?? 0
      request.pid = Int64(postId) ?? 0
      request.pn = Int32(clamping: max(page, 1))
      request.forumID = Int64(forumId) ?? 0
      // 服务端要求的非零常量（其余保持 proto 默认 0）。
      request.scrW = 1170
      request.scrH = 2532
      request.scrDip = 3
      request.isCommReverse = 0
      request.oriUgcType = 0
      var wrapper = Tieba_PbFloor_PbFloorRequest()
      wrapper.data = request
      return wrapper
    }
    // 解码下放：楼中楼页在主线程打开时会连父楼内容一起解，原实现同步解析
    //（perf.txt: 楼中楼解码阻塞点击）。detached + userInitiated 与 pbPage 同范式。
    let started = DispatchTime.now().uptimeNanoseconds
    let result = try await Task.detached(priority: .userInitiated) {
      let response = try Tieba_PbFloor_PbFloorResponse(serializedBytes: data)
      if response.hasError, response.error.errorCode != 0 {
        let message = response.error.errorMsg.trimmingCharacters(in: .whitespacesAndNewlines)
        throw TiebaViewModelError(
          code: Double(response.error.errorCode),
          message: message.isEmpty ? "加载失败，请稍后重试" : response.error.errorMsg
        )
      }
      guard response.hasData else { throw TiebaForumAPIError.invalidResponse }
      return makeFloorPage(response.data, page: page)
    }.value
    TiebaPageCache.debugDidDecode(kind: .thread, pageKey: "floor:\(threadId)", started: started)
    return result
  }

  // MARK: - 映射（pbPage 投影；本页直接读生成类型）

  private static func makePage(
    _ data: Tieba_PbPage_PbPageResponseData,
    page: Int
  ) -> TiebaThreadPage {
    var result = TiebaThreadPage()
    let users = userMap(data.userList)


    var posts = data.postList.map { post($0, users: users) }
    // firstFloorPost 恒并入头部（倒序时楼主楼可能只在这里下发）；按 id 去重。
    if data.hasFirstFloorPost, data.firstFloorPost.id != 0 || !data.firstFloorPost.content.isEmpty {
      let first = post(data.firstFloorPost, users: users)
      if first.id.isEmpty || !posts.contains(where: { $0.id == first.id }) {
        posts.insert(first, at: 0)
      }
    }
    result.posts = posts
    if data.hasThread {
      result.thread = thread(data.thread, forum: data.hasForum ? data.forum : nil)
      // 主贴图片兜底（"只有标题+图片"的帖子）：首楼正文里没有图片/视频段时，图片
      // 取线程级字段——信息流卡片读的就是 thread.media，列表看得见图、点进来必然
      // 也看得见（2026-09-15 用户报"外面有图、点进去没有"）。两个线程级字段服务端
      // 不保证都下发，故按 media → firstPostContent（首楼全文）顺序取第一个有图的。
      // 只补第一页的主贴（floor == 1，与详情页钉主贴同一判据）。
      // 投票挂在 ThreadInfo 上：首楼行才是渲染投票卡的那一行，这里把线程级数据
      // 拷进 floor == 1 的 post（标题楼也可能是 firstFloorPost 并进来的，同样命中）。
      // 不限 page：倒序/翻页时 firstFloorPost 仍可能带首楼，多挂一份无害。
      if let poll = result.thread?.poll,
         let index = result.posts.firstIndex(where: { $0.floor == 1 }) {
        result.posts[index].poll = poll
      }
      if page == 1, let index = result.posts.firstIndex(where: { $0.floor == 1 }) {
        appendMainPostImages(
          to: &result.posts[index],
          media: data.thread.media,
          firstPostContent: data.thread.firstPostContent
        )
      }
    }

    let current = max(1, data.page.currentPage > 0 ? Int(data.page.currentPage) : page)
    let total = data.page.totalPage > 0 ? Int(data.page.totalPage) : max(0, Int(data.page.totalCount))
    result.current = current
    result.total = total
    result.hasMore = total > 0 ? current < total : data.page.hasMore_p == 1
    return result
  }

  /// 首楼正文无图片/视频段时补图片段：先按线程级 media（含宽高，与信息流同源），
  /// 空则退 firstPostContent 里的图片段。正文里已有图片或视频就不补——视频贴的
  /// media 是同一支视频的封面，补上去会多出一张静止图。
  private static func appendMainPostImages(
    to post: inout TiebaThreadPost,
    media: [Tieba_Media],
    firstPostContent: [Tieba_PbContent]
  ) {
    let hasVisual = post.content.contains {
      switch $0 {
      case .image, .video: return true
      default: return false
      }
    }
    guard !hasVisual else { return }
    // media 优先（带宽高、与信息流卡片同一份数据）；它没图才退 firstPostContent。
    var images = media.compactMap(image)
    if images.isEmpty {
      images = content(firstPostContent).compactMap {
        if case .image(let image) = $0 { return image }
        return nil
      }
    }
    guard !images.isEmpty else { return }
    post.content.append(contentsOf: images.map { .image($0) })
  }

  /// 线程级 media → 图片段。三档：src=显示（列表静图）、bigSrc=查看器默认、
  /// originSrc=查看原图。
  private static func image(_ media: Tieba_Media) -> TiebaThreadImage? {
    let display = mediaURL(firstNonEmpty(media.bigPic, media.srcPic, media.originPic, media.dynamicPic))
    guard !display.isEmpty else { return nil }
    var image = TiebaThreadImage()
    image.src = display
    let big = mediaURL(firstNonEmpty(media.srcPic, media.bigPic, media.originPic, media.dynamicPic))
    let origin = mediaURL(firstNonEmpty(media.originPic, media.bigPic, media.srcPic, media.dynamicPic))
    image.bigSrc = big.isEmpty ? display : big
    image.originSrc = origin.isEmpty ? display : origin
    image.width = media.width == 0 ? 300 : Double(media.width)
    image.height = media.height == 0 ? 300 : Double(media.height)
    image.isLongPic = media.isLongPic != 0
    image.showOriginalBtn = media.showOriginalBtn != 0
    return image
  }

  private static func makeFloorPage(
    _ data: Tieba_PbFloor_PbFloorResponseData,
    page: Int
  ) -> TiebaThreadFloorPage {
    var result = TiebaThreadFloorPage()
    // 楼层本体：用户表不随本响应下发，author 只从内嵌对象取。
    if data.hasPost, data.post.id != 0 || !data.post.content.isEmpty {
      result.floorPost = post(data.post, users: [:])
    }
    result.subPosts = data.subpostList.compactMap(subPost)
    let current = max(1, data.page.currentPage > 0 ? Int(data.page.currentPage) : page)
    let total = data.page.totalPage > 0 ? Int(data.page.totalPage) : max(0, Int(data.page.totalCount))
    result.current = current
    result.total = total
    result.hasMore = total > 0 ? current < total : data.page.hasMore_p == 1
    return result
  }

  /// 楼中楼行：与主帖共用同一套内容解码；楼层/属地不适用（旧页行只显示时间）。
  private static func subPost(_ raw: Tieba_SubPostList) -> TiebaThreadPost? {
    guard raw.id != 0 || !raw.content.isEmpty else { return nil }
    var post = TiebaThreadPost()
    post.id = raw.id != 0 ? String(raw.id) : ""
    post.createTimeMs = TiebaViewModelMapper.toMillis(Double(raw.time))
    post.content = content(raw.content)
    post.agreeNum = max(0, Int(raw.agree.agreeNum))
    post.isAgree = raw.agree.hasAgree_p == 1
    let authorId = raw.authorID != 0 ? raw.authorID : raw.author.id
    let author = raw.hasAuthor ? raw.author : Tieba_User()
    post.authorId = authorId != 0 ? String(authorId) : ""
    applyAuthor(author, to: &post)
    post.authorLevelName = author.levelName
      .tiebaWithoutReplacementCharacters
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return post
  }

  private static func userMap(_ users: [Tieba_User]) -> [String: Tieba_User] {
    var map: [String: Tieba_User] = [:]
    for user in users where user.id != 0 {
      map[String(user.id)] = user
    }
    return map
  }

  /// IP 属地：服务端下发的是 ip_address(127)，ip(28) 多为空；兜底链先取
  /// ipAddress 再落回 ip。
  private static func authorIp(_ author: Tieba_User) -> String {
    firstNonEmpty(author.ipAddress, author.ip)
  }

  private static func authorName(_ author: Tieba_User) -> (name: String, nameShow: String) {
    let name = author.name.tiebaWithoutReplacementCharacters
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let show = author.nameShow.tiebaWithoutReplacementCharacters
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return (name, show.isEmpty ? name : show)
  }

  private static func applyAuthor(_ author: Tieba_User, to post: inout TiebaThreadPost) {
    let resolved = authorName(author)
    post.authorName = resolved.name
    post.authorNameShow = resolved.nameShow
    post.authorPortrait = author.portrait.trimmingCharacters(in: .whitespacesAndNewlines)
    post.authorLevel = max(0, Int(author.levelID))
  }

  /// 投票映射（PollInfo.pb：type/isMulti/totalNum/isPolled/polledValue/tips/endTime/
  /// options/totalPoll/status/title/lastTime）。选项序号取数组下标 + 1（服务端
  /// addPollPost 的 options 参数就是这个序号，不是 option.id）。
  private static func poll(_ raw: Tieba_PollInfo) -> TiebaThreadPoll {
    var poll = TiebaThreadPoll()
    poll.title = raw.title.tiebaWithoutReplacementCharacters
      .trimmingCharacters(in: .whitespacesAndNewlines)
    poll.type = Int(raw.type)
    poll.isMulti = raw.isMulti == 1
    poll.totalNum = max(0, Int(raw.totalNum))
    poll.totalPoll = max(0, Int(raw.totalPoll))
    poll.isPolled = raw.isPolled == 1
    var seenIndexes = Set<Int>()
    poll.polledIndexes = raw.polledValue
      .split(separator: ",")
      .compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
      .filter { $0 > 0 && seenIndexes.insert($0).inserted }
    poll.tips = raw.tips.tiebaWithoutReplacementCharacters
    poll.endTime = max(0, raw.endTime)
    poll.lastTime = raw.lastTime
    poll.status = Int(raw.status)
    poll.options = raw.options.enumerated().map { offset, option in
      var item = TiebaThreadPollOption()
      item.id = Int(option.id)
      item.num = max(0, Int(option.num))
      item.text = option.text.tiebaWithoutReplacementCharacters
      item.image = mediaURL(option.image)
      item.index = offset + 1
      return item
    }
    return poll
  }

  private static func thread(_ raw: Tieba_ThreadInfo, forum: Tieba_SimpleForum?) -> TiebaThreadInfo {
    var info = TiebaThreadInfo()
    let resolvedId = raw.id != 0 ? raw.id : raw.threadID
    info.id = resolvedId != 0 ? String(resolvedId) : ""
    info.title = raw.title.tiebaWithoutReplacementCharacters
    let forumInfo = raw.hasForumInfo ? raw.forumInfo : nil
    let rawForumId = raw.forumID != 0 ? raw.forumID : (forum?.id ?? forumInfo?.id ?? 0)
    info.forumId = rawForumId != 0 ? String(rawForumId) : ""
    let forumName = firstNonEmpty(raw.forumName, forum?.name ?? "", forumInfo?.name ?? "")
    info.forumName = forumName.tiebaWithoutReplacementCharacters
    let avatarRaw = firstNonEmpty(forumInfo?.avatar ?? "", forum?.avatar ?? "")
    info.forumAvatar = TiebaRowDict.avatarURL(avatarRaw)?.absoluteString ?? avatarRaw
    let author = raw.hasAuthor ? raw.author : Tieba_User()
    let resolvedAuthorId = author.id != 0 ? author.id : raw.authorID
    info.authorId = resolvedAuthorId != 0 ? String(resolvedAuthorId) : ""
    let resolvedAuthor = authorName(author)
    info.authorName = resolvedAuthor.name
    info.authorNameShow = resolvedAuthor.nameShow
    info.authorPortrait = author.portrait.trimmingCharacters(in: .whitespacesAndNewlines)
    info.authorLevel = max(0, Int(author.levelID))
    info.authorIp = authorIp(author)
    info.replyNum = max(0, Int(raw.replyNum))
    info.viewNum = max(0, Int(raw.viewNum))
    info.zanNum = max(0, Int(raw.agreeNum))
    info.hasAgree = raw.agree.hasAgree_p == 1
    info.createTimeMs = raw.createTime > 0
      ? TiebaViewModelMapper.toMillis(Double(raw.createTime))
      : 0
    // 服务端实测从不回 first_post_id(40)（连查四帖皆缺）⇒ 这里实际总是兜底成**帖子
    // id**。帖级写接口的 post_id 要的是首楼 post id，把帖子 id 发过去服务端按"楼层
    // 不存在"回错（"点收藏永远失败"）。消费方必须先认这个兜底值：
    // 见 TiebaThreadViewController.firstFloorPostId。
    let resolvedFirstPostId = raw.firstPostID != 0 ? raw.firstPostID : raw.id
    info.firstPostId = resolvedFirstPostId != 0 ? String(resolvedFirstPostId) : ""
    if raw.hasPollInfo {
      info.poll = poll(raw.pollInfo)
    }
    return info
  }

  private static func post(
    _ raw: Tieba_Post,
    users: [String: Tieba_User]
  ) -> TiebaThreadPost {
    var post = TiebaThreadPost()
    post.id = raw.id != 0 ? String(raw.id) : ""
    post.floor = Int(raw.floor)
    post.createTimeMs = TiebaViewModelMapper.toMillis(Double(raw.time))
    post.content = content(raw.content)
    post.subPostNum = max(0, Int(raw.subPostNumber))
    post.agreeNum = max(0, Int(raw.agree.agreeNum))
    post.isAgree = raw.agree.hasAgree_p == 1
    // 踩：aiotieba agree_type 语义 2=赞 / 5=踩（opAgree 的 agree_type），PbPost 里
    // 服务端回显的 agree_type 未抓包核对，先按「非 0 且非赞」当踩，计数仍以
    // disagree_num 为准（客户端乐观翻转后由 patched post 覆盖）。
    post.disagreeNum = max(0, Int(raw.agree.disagreeNum))
    // Agree.proto（官方/安卓/aiotieba 三处一致）只有 agree_num/has_agree/agree_type/
    // disagree_num/diff_agree_num —— **没有** has_disagree，也没有可判"我踩过"的字段；
    // agree_type 在响应里的取值域未抓包（不能把 2/5 当成踩态，否则会大面积误标已踩）。
    // 因此服务端只认计数，踩的选中态只在本次会话内由本地乐观更新维持（失败回滚），
    // 重新进页不恢复已踩高亮 —— 列在报告「未确认字段」里。
    post.isDisagree = false

    let authorId = raw.authorID != 0 ? raw.authorID : raw.author.id
    let author = raw.hasAuthor ? raw.author : (users[String(authorId)] ?? Tieba_User())
    post.authorId = authorId != 0 ? String(authorId) : ""
    applyAuthor(author, to: &post)
    post.authorLevelName = author.levelName
      .tiebaWithoutReplacementCharacters
      .trimmingCharacters(in: .whitespacesAndNewlines)
    post.ipLocation = authorIp(author)

    // UI 预览最多 3 条楼中楼（完整楼中楼走楼中楼页）。
    let subPosts = raw.hasSubPostList ? raw.subPostList.subPostList : []
    post.subPosts = subPosts.filter { $0.id != 0 || !$0.content.isEmpty }.prefix(3).map { sub in
      var item = TiebaThreadSubPost()
      item.id = sub.id != 0 ? String(sub.id) : ""
      let subAuthorId = sub.authorID != 0 ? sub.authorID : sub.author.id
      let subAuthor = sub.hasAuthor ? sub.author : (users[String(subAuthorId)] ?? Tieba_User())
      item.authorId = subAuthorId != 0 ? String(subAuthorId) : ""
      let resolvedSubAuthor = authorName(subAuthor)
      item.authorName = resolvedSubAuthor.name
      item.authorNameShow = resolvedSubAuthor.nameShow
      item.authorPortrait = subAuthor.portrait.trimmingCharacters(in: .whitespacesAndNewlines)
      item.authorLevel = max(0, Int(subAuthor.levelID))
      item.content = content(sub.content)
      item.createTimeMs = TiebaViewModelMapper.toMillis(Double(sub.time))
      return item
    }
    return post
  }

  /// 楼中楼回复前缀的损坏昵称兜底：服务端实测把「回复 <被回复者> : 正文」拆成
  /// 多个 PbContent，被回复者昵称单独落成一段只含 U+FFFD 的 text（例如
  /// `" 回复 "` + `"\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}"` + `" :我怎么 了"`）。
  /// 逐段清洗会把昵称整段抹掉，只剩「回复 :」；这里按前缀上下文补回「吧友」。
  private static let damagedReplyPrefixRegex = try! NSRegularExpression(
    pattern: "(回复)\\s*\u{FFFD}+\\s*([:：])?"
  )

  private static func cleaningReplyDamage(_ raw: String) -> String {
    guard raw.contains("\u{FFFD}") else { return raw }
    let range = NSRange(raw.startIndex..., in: raw)
    let replaced = damagedReplyPrefixRegex.stringByReplacingMatches(
      in: raw, range: range, withTemplate: "$1吧友$2")
    return replaced.replacingOccurrences(of: "\u{FFFD}", with: "")
  }

  private static func residualAfterRemovingDamaged(_ raw: String) -> String {
    raw.replacingOccurrences(of: "\u{FFFD}", with: "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// 楼中楼回复前缀归一：统一成「回复 目标：正文」（单个空格 + 全角冒号，冒号两侧不留空格）。
  private static let replyPrefixRegex = try! NSRegularExpression(
    pattern: "^\\s*回复(?:\\s+|(?=[:：@])|(?=吧友))\\s*([^:：\\n]*?)\\s*[:：]\\s*"
  )
  private static let trailingColonRegex = try! NSRegularExpression(
    pattern: "\\s*[:：]+\\s*$"
  )
  private static let leadingReplyColonRegex = try! NSRegularExpression(
    pattern: "^\\s*([:：])?\\s*"
  )

  /// 纯文本回复前缀（含整段文本里的「回复 <目标> : 正文」）归一；不是回复前缀返回 nil。
  private static func normalizedReplyText(_ raw: String) -> String? {
    let ns = raw as NSString
    let full = NSRange(location: 0, length: ns.length)
    guard let match = replyPrefixRegex.firstMatch(in: raw, range: full),
      match.range.location == 0
    else { return nil }
    var target = ns.substring(with: match.range(at: 1))
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if target.isEmpty || target == "@" { target = "吧友" }
    let body = ns.substring(from: match.range.location + match.range.length)
    return "回复 \(target)：\(body)"
  }

  /// @ 提及段的被回复者昵称：去掉首尾空白与尾冒号；冒号是否由 at 段自带一并返回。
  private static func normalizedAtReplyTarget(_ raw: String) -> (text: String, hadColon: Bool) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let full = NSRange(location: 0, length: (trimmed as NSString).length)
    let hadColon = trailingColonRegex.firstMatch(in: trimmed, range: full) != nil
    var target = hadColon
      ? trailingColonRegex.stringByReplacingMatches(in: trimmed, range: full, withTemplate: "")
      : trimmed
    target = target.trimmingCharacters(in: .whitespacesAndNewlines)
    if target.isEmpty || target == "@" { target = "吧友" }
    return (hadColon ? target + "：" : target, hadColon)
  }

  /// at 段之后紧跟的文本：收掉前导冒号/空格，按需补一个全角冒号。
  private static func normalizedReplyBodyAfterAt(_ raw: String, hadColon: Bool) -> String {
    let ns = raw as NSString
    let full = NSRange(location: 0, length: ns.length)
    guard let match = leadingReplyColonRegex.firstMatch(in: raw, range: full) else { return raw }
    let body = ns.substring(from: match.range.location + match.range.length)
    if hadColon { return body }
    if body.isEmpty { return "" }
    return "：" + body
  }

  /// 只处理开头连续的 text 段（以及其后的 at 目标段），正文中部的「回复」保持原样。
  private static func normalizeReplyPrefix(_ segments: inout [TiebaThreadContentSegment]) {
    guard !segments.isEmpty else { return }
    var textCount = 0
    var leading = ""
    while textCount < segments.count {
      guard case .text(let text) = segments[textCount] else { break }
      leading += text
      textCount += 1
    }
    guard textCount > 0 else { return }
    if let normalized = normalizedReplyText(leading) {
      segments.replaceSubrange(
        0..<textCount,
        with: [TiebaThreadContentSegment.text(normalized)]
      )
      return
    }
    let trimmed = leading.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed == "回复", textCount < segments.count,
      case .at(let uid, let rawTarget) = segments[textCount]
    else { return }
    let target = normalizedAtReplyTarget(rawTarget)
    var result: [TiebaThreadContentSegment] = [
      .text("回复 "),
      .at(uid: uid, text: target.text),
    ]
    let restStart = textCount + 1
    if restStart < segments.count {
      if case .text(let nextText) = segments[restStart] {
        let body = normalizedReplyBodyAfterAt(nextText, hadColon: target.hadColon)
        if !body.isEmpty { result.append(.text(body)) }
        result.append(contentsOf: segments.dropFirst(restStart + 1))
      } else {
        if !target.hadColon { result.append(.text("：")) }
        result.append(contentsOf: segments.dropFirst(restStart))
      }
    }
    segments = result
  }

  private static func content(_ raw: [Tieba_PbContent]) -> [TiebaThreadContentSegment] {
    var segments: [TiebaThreadContentSegment] = []
    segments.reserveCapacity(raw.count)
    var expectingReplyTarget = false
    var replyPrefixIndex: Int?
    var trimReplyFallbackColon = false
    for element in raw {
      switch element.type {
      case 3, 20:
        expectingReplyTarget = false
        trimReplyFallbackColon = false
        var image = TiebaThreadImage()
        var width = Double(element.width)
        var height = Double(element.height)
        if width <= 0 || height <= 0 {
          let parts = element.bsize.split(separator: ",")
          if parts.count == 2 {
            let parsedW = Double(parts[0].trimmingCharacters(in: .whitespaces))
            let parsedH = Double(parts[1].trimmingCharacters(in: .whitespaces))
            if width <= 0, let parsedW, parsedW.isFinite, parsedW > 0 { width = parsedW }
            if height <= 0, let parsedH, parsedH.isFinite, parsedH > 0 { height = parsedH }
          }
        }
        image.width = width.isFinite && width > 0 ? width : 300
        image.height = height.isFinite && height > 0 ? height : 300
        // 三档（实测口径见 TiebaNuke「GIF 三档」注）：cdn_src=g=0 强制静态压缩
        // （列表显示）；big_cdn_src=w=1920 保留动图字节（查看器默认/播放）；
        // origin_src=原图（查看原图）。cdn_src_active 是 w=720 动图档，与
        // big_cdn_src 同字节但更大（CDN 对 GIF 不重采样反膨胀），不用。
        let display = mediaURL(firstNonEmpty(element.cdnSrc, element.bigCdnSrc, element.cdnSrcActive, element.src))
        let big = mediaURL(firstNonEmpty(element.bigCdnSrc, element.cdnSrcActive, element.bigSrc, element.src))
        let origin = mediaURL(firstNonEmpty(
          element.originSrc, element.bigSrc, element.bigCdnSrc, element.cdnSrcActive, element.src
        ))
        guard !display.isEmpty || !big.isEmpty || !origin.isEmpty else { continue }
        let primary = !display.isEmpty ? display : (!big.isEmpty ? big : origin)
        image.src = primary
        image.bigSrc = big.isEmpty ? primary : big
        image.originSrc = origin.isEmpty ? primary : origin
        image.isLongPic = element.isLongPic != 0
        image.showOriginalBtn = element.showOriginalBtn != 0
        segments.append(.image(image))

      case 2:
        expectingReplyTarget = false
        trimReplyFallbackColon = false
        let name = element.c
        if !name.isEmpty, let number = TiebaViewModelMapper.emoticonNumber(named: name) {
          segments.append(.emoticon(name: name, src: TiebaViewModelMapper.buildEmoticonSrc(number)))
          continue
        }
        let text = element.text
        if let number = TiebaViewModelMapper.imageEmoticonNumber(text) {
          segments.append(.emoticon(name: text, src: TiebaViewModelMapper.buildEmoticonSrc(number)))
          continue
        }
        if text.hasPrefix("(#"), text.hasSuffix(")"), text.count > 3 {
          let stripped = String(text.dropFirst(2).dropLast(1))
          if !stripped.isEmpty, let number = TiebaViewModelMapper.emoticonNumber(named: stripped) {
            segments.append(.emoticon(name: stripped, src: TiebaViewModelMapper.buildEmoticonSrc(number)))
            continue
          }
        }
        if let number = TiebaViewModelMapper.emoticonNumber(named: text) {
          segments.append(.emoticon(name: text, src: TiebaViewModelMapper.buildEmoticonSrc(number)))
          continue
        }
        let resolved = name.isEmpty ? text : name
        if !resolved.isEmpty { segments.append(.emoji(resolved)) }

      case 1:
        expectingReplyTarget = false
        trimReplyFallbackColon = false
        let linkText = element.text.isEmpty ? element.link : element.text
        let linkURL = element.link.isEmpty ? element.text : element.link
        if !linkText.isEmpty || !linkURL.isEmpty {
          segments.append(.link(text: linkText, url: linkURL))
        }

      case 5:
        expectingReplyTarget = false
        trimReplyFallbackColon = false
        let videoSrc = mediaURL(firstNonEmpty(element.link, element.src))
        guard !videoSrc.isEmpty else { continue }
        segments.append(.video(TiebaThreadVideo(
          src: videoSrc,
          poster: mediaURL(firstNonEmpty(element.cdnSrc, element.bigCdnSrc, element.src)),
          width: element.width == 0 ? 280 : Double(element.width),
          height: element.height == 0 ? 158 : Double(element.height)
        )))

      case 9:
        expectingReplyTarget = false
        trimReplyFallbackColon = false
        let md5 = element.voiceMd5.trimmingCharacters(in: .whitespacesAndNewlines)
        let audioSrc: String
        if md5.isEmpty {
          audioSrc = mediaURL(element.src)
        } else {
          let encoded = md5.addingPercentEncoding(withAllowedCharacters: .tiebaURLQueryValueAllowed) ?? md5
          audioSrc = "https://tiebac.baidu.com/c/p/voice?voice_md5=\(encoded)&play_from=pb_voice_play"
        }
        guard !audioSrc.isEmpty else { continue }
        segments.append(.audio(src: audioSrc, duration: Double(element.duringTime)))

      case 10:
        expectingReplyTarget = false
        trimReplyFallbackColon = false
        replyPrefixIndex = nil
        segments.append(.text("\n"))

      case 4:
        let rawText = element.text
        let cleaned = cleaningReplyDamage(rawText)
        var target = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if rawText.contains("\u{FFFD}"),
          residualAfterRemovingDamaged(rawText).isEmpty || residualAfterRemovingDamaged(rawText) == "@"
        {
          target = "吧友"
        } else if expectingReplyTarget, target.isEmpty {
          target = "吧友"
        }
        expectingReplyTarget = false
        trimReplyFallbackColon = false
        replyPrefixIndex = nil
        segments.append(.at(uid: String(element.uid), text: target.isEmpty ? "吧友" : target))

      default:
        let rawText = element.text.isEmpty ? element.c : element.text
        if expectingReplyTarget {
          let hasDamage = rawText.contains("\u{FFFD}")
          let residual = hasDamage
            ? residualAfterRemovingDamaged(rawText)
            : cleaningReplyDamage(rawText)
          let trimmedResidual = residual.trimmingCharacters(in: .whitespacesAndNewlines)
          let hasMissingTarget = (hasDamage && trimmedResidual.isEmpty)
            || trimmedResidual.hasPrefix(":") || trimmedResidual.hasPrefix("：")
          if hasMissingTarget {
            // 跨段损坏/缺失昵称：与 TiebaEmoji 整串归一化同口径，收掉「回复」后
            // 空格与冒号前空格（"回复 吧友 :正文" → "回复吧友:正文"）。
            if let index = replyPrefixIndex, segments.indices.contains(index),
              case .text(let prefix) = segments[index]
            {
              segments[index] = .text(
                prefix.replacingOccurrences(
                  of: "\\s+$", with: "", options: .regularExpression))
              trimReplyFallbackColon = true
            }
            if trimmedResidual.hasPrefix(":") || trimmedResidual.hasPrefix("：") {
              let colonAndRest = String(residual.drop(while: { $0.isWhitespace }))
              segments.append(.text("吧友" + colonAndRest))
              trimReplyFallbackColon = false
            } else {
              segments.append(.text("吧友"))
            }
            expectingReplyTarget = false
            replyPrefixIndex = nil
            continue
          }
          if hasDamage {
            trimReplyFallbackColon = false
            segments.append(.text(residual))
            expectingReplyTarget = false
            replyPrefixIndex = nil
            continue
          }
        }
        var cleaned = cleaningReplyDamage(rawText)
        if trimReplyFallbackColon, !cleaned.isEmpty {
          cleaned = cleaned.replacingOccurrences(
            of: "^\\s+([:：])", with: "$1", options: .regularExpression)
          trimReplyFallbackColon = false
        }
        segments.append(.text(cleaned))
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        expectingReplyTarget = trimmed == "回复"
        replyPrefixIndex = expectingReplyTarget ? segments.count - 1 : nil
      }
    }
    normalizeReplyPrefix(&segments)
    return segments
  }

  private static func firstNonEmpty(_ values: String...) -> String {
    for value in values {
      let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty { return trimmed }
    }
    return ""
  }

  /// 图/视频/音频 URL 归一：协议相对 // 与 http:// 统一升级 https（ATS 禁明文）；
  /// 非 http(s) scheme（data:/javascript:/file: 等）一律丢弃，避免正文内容把媒体
  /// 加载器导到非网络协议或本地文件。
  private static func mediaURL(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    var normalized = trimmed
    if trimmed.lowercased().hasPrefix("http://") {
      normalized = "https://" + trimmed.dropFirst("http://".count)
    } else if trimmed.hasPrefix("//") {
      normalized = "https:" + trimmed
    } else {
      normalized = TiebaViewModelMapper.toHttpsImgUrl(trimmed)
    }
    return isAllowedMediaURL(normalized) ? normalized : ""
  }

  private static func isAllowedMediaURL(_ value: String) -> Bool {
    guard let colon = value.firstIndex(of: ":") else { return true }
    let prefix = value[..<colon]
    if prefix.contains("/") || prefix.contains("?") || prefix.contains("#") { return true }
    let scheme = prefix.lowercased()
    return scheme == "https" || scheme == "http"
  }
}
