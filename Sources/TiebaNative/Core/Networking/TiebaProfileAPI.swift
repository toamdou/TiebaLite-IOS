// 用户主页 / 收藏页的数据访问：资料与用户帖子、收藏的吧、粉丝/关注列表、
// 收藏的帖子、关注/取关、拉黑。
//
// 两条既有通道复用，不新开第三条：proto 走 TiebaForumAPI.protoPost（强类型
// 编解码，不依赖运行时下发的描述符），表单走 TiebaSocialAPI 的签名通道
// （commonParams + st 参数 + sign）。行字典一律经
// TiebaViewModelMapper.mapProtoThread（与信息流/话题页同一份映射）。
import Foundation
import SwiftProtobuf

// MARK: - 视图模型

struct TiebaProfileDetail: Sendable {
  var uid = ""
  var name = ""
  var nameShow = ""
  var portrait = ""
  var sex = 0
  var intro = ""
  var fansNum = 0
  var concernNum = 0
  var totalAgreeNum = 0
  var postNum = 0
  var likedForumNum = 0
  var ipLocation = ""
  var tbAge = ""
  var tiebaUid = ""
  var bazhuDesc = ""
  var godFieldName = ""
  var godStatus = 0
  /// 已关注此用户（proto hasConcerned != 0）
  var isConcerned = false

  var displayName: String {
    if !nameShow.isEmpty { return nameShow }
    if !name.isEmpty { return name }
    return "用户"
  }

  var uidText: String { tiebaUid.isEmpty ? uid : tiebaUid }
}

struct TiebaProfileForum {
  var forumId = ""
  var forumName = ""
  var avatar = ""
  var levelName = ""
}

struct TiebaProfileSocialUser {
  var uid = ""
  var portrait = ""
  var userName = ""
  var nickName = ""

  var displayName: String {
    if !nickName.isEmpty { return nickName }
    if !userName.isEmpty { return userName }
    return uid
  }
}

enum TiebaProfileError: LocalizedError {
  case missingTbs
  case message(String)

  var errorDescription: String? {
    switch self {
    case .missingTbs: return "缺少 tbs，无法执行此操作，请刷新页面后重试"
    case .message(let text): return text
    }
  }
}

// MARK: - 数据访问

enum TiebaProfileAPI {
  static let postPageSize = 20
  private static let favoritePageSize = 50

  // MARK: 资料卡

  /// 用户资料：默认优先持久缓存（过期后台刷新）；网络失败回退最近缓存。
  /// 缓存值是原始 protobuf Data，命中后解析/投影都在 detached task 上执行。
  /// `preferCache: false` 用于用户主动刷新（跳过缓存直接走网络）。
  static func profile(uid: String, preferCache: Bool = true) async throws -> TiebaProfileDetail {
    guard let uid = validUID(uid) else { throw TiebaForumAPIError.invalidURL }
    let scope = TiebaPageCache.scope(kind: .user, pageKey: uid)
    if preferCache,
       let entry = await TiebaPageCache.shared.load(
         scope: scope,
         maxStale: TiebaPageCacheKind.user.maxStale
       ),
       TiebaPageCache.isScopeCurrent(scope),
       let cached = try? await decodeProfileData(entry.payload, uid: uid) {
      if entry.isFresh() == false {
        scheduleProfileRevalidate(scope: scope, uid: uid)
      }
      return cached
    }

    do {
      let data = try await fetchRawProfileData(uid: uid)
      let result = try await decodeProfileData(data, uid: uid)
      if TiebaPageCache.isScopeCurrent(scope) {
        TiebaPageCache.shared.storeInBackground(
          scope: scope,
          payload: data,
          ttl: TiebaPageCacheKind.user.freshTTL
        )
      }
      return result
    } catch {
      if TiebaPageCache.isScopeCurrent(scope),
         TiebaPageCache.shouldFallbackToCache(error),
         let entry = await TiebaPageCache.shared.load(
           scope: scope,
           maxStale: TiebaPageCacheKind.user.maxStale
         ),
         let cached = try? await decodeProfileData(entry.payload, uid: uid) {
        return cached
      }
      throw error
    }
  }

  private static func scheduleProfileRevalidate(scope: TiebaPageCacheScope, uid: String) {
    guard TiebaPageCache.shared.beginRevalidation(scope: scope) else { return }
    Task.detached(priority: .utility) {
      defer { TiebaPageCache.shared.endRevalidation(scope: scope) }
      guard TiebaPageCache.isScopeCurrent(scope) else { return }
      // SWR 二次发布：记住旧 payload（touch:false 不扰动 LRU），回源成功后比较字节，
      // 只有内容真的变了才广播（与 ThreadAPI / ForumFeedAPI 同一约定）。
      let previousPayload = await TiebaPageCache.shared.load(
        scope: scope,
        maxStale: TiebaPageCacheKind.user.maxStale,
        touch: false
      )?.payload
      guard TiebaPageCache.isScopeCurrent(scope),
            let data = try? await fetchRawProfileData(uid: uid),
            (try? await validateProfileData(data)) != nil else { return }
      guard TiebaPageCache.isScopeCurrent(scope) else { return }
      TiebaPageCache.shared.store(
        scope: scope,
        payload: data,
        ttl: TiebaPageCacheKind.user.freshTTL
      )
      if let previousPayload, previousPayload != data {
        TiebaPageCache.postDidRevalidate(scope: scope)
      }
    }
  }

  private static func fetchRawProfileData(uid: String) async throws -> Data {
    let selfUid = TiebaBackgroundSnapshot.shared.uid
    let isSelf = selfUid.isEmpty || selfUid == uid
    return try await TiebaForumAPI.protoPost(
      path: "/c/u/user/profile",
      cmd: "303012&format=protobuf",
      coalescingKey: "profile|\(selfUid)|\(uid)"
    ) { common in
      var body = Tieba_Profile_ProfileRequestData()
      body.common = common
      body.uid = Int64(selfUid.isEmpty ? uid : selfUid) ?? Int64(uid) ?? 0
      body.friendUid = isSelf ? 0 : (Int64(uid) ?? 0)
      body.friendUidPortrait = ""
      body.hasPlist_p = 1
      body.isFromUsercenter = 1
      body.isGuest = isSelf ? 0 : 1
      body.needPostCount = 1
      body.page = 1
      body.pn = 1
      body.qType = 0
      body.rn = UInt32(postPageSize)
      body.scrW = 1170
      body.scrH = 2532
      body.scrDip = 3
      var wrapper = Tieba_Profile_ProfileRequest()
      wrapper.data = body
      return wrapper
    }
  }

  /// SWR 回源校验：只扫描顶层错误信封与 data 字段是否存在，不完整解码响应
  /// （避免后台刷新为了“验证一下”白跑一遍映射）。
  private static func validateProfileData(_ data: Data) async throws {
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

  private static func decodeProfileData(_ data: Data, uid: String) async throws -> TiebaProfileDetail {
    let started = DispatchTime.now().uptimeNanoseconds
    let detail = try await Task.detached(priority: .userInitiated) {
      let response = try Tieba_Profile_ProfileResponse(serializedBytes: data)
      if response.hasError, response.error.errorCode != 0 {
        throw TiebaViewModelError(
          code: Double(response.error.errorCode),
          message: response.error.errorMsg
        )
      }
      guard response.hasData else { throw TiebaForumAPIError.invalidResponse }
      let user = response.data.user

      var detail = TiebaProfileDetail()
      let rawUid = String(user.id)
      detail.uid = rawUid == "0" ? uid : rawUid
      detail.name = user.name
      detail.nameShow = user.nameShow
      detail.portrait = TiebaSimpleRowParser.cleanPortrait(user.portrait)
      detail.sex = Int(user.sex)
      detail.intro = user.intro
      detail.fansNum = max(Int(user.fansNum), 0)
      detail.concernNum = max(Int(user.concernNum), 0)
      detail.totalAgreeNum = max(Int(user.totalAgreeNum), 0)
      detail.postNum = max(Int(user.postNum), 0)
      detail.likedForumNum = max(Int(user.myLikeNum), 0)
      detail.ipLocation = user.ipAddress
      detail.tbAge = user.tbAge
      detail.tiebaUid = user.tiebaUid.isEmpty ? detail.uid : user.tiebaUid
      detail.isConcerned = user.hasConcerned_p != 0
      if user.hasBazhuGrade { detail.bazhuDesc = user.bazhuGrade.desc }
      if user.hasNewGodData {
        detail.godStatus = Int(user.newGodData.status)
        detail.godFieldName = user.newGodData.fieldName
      }
      return detail
    }.value
    TiebaPageCache.debugDidDecode(kind: .user, pageKey: uid, started: started)
    return detail
  }

  // MARK: 用户帖子 / 回复

  /// hasMore 判据与旧页一致：整页 20 条即认为还有下一页。
  static func posts(
    uid: String,
    page: Int,
    isThread: Bool,
    detail: TiebaProfileDetail?
  ) async throws -> (items: [TiebaTypedFeedItem], hasMore: Bool) {
    guard uid.isEmpty == false else { return ([], false) }
    guard let uid = validUID(uid) else { throw TiebaForumAPIError.invalidURL }
    let safePage = max(page, 1)
    let selfUid = TiebaBackgroundSnapshot.shared.uid
    let coalescingKey = "profile-posts|\(selfUid)|\(uid)|\(safePage)|\(isThread ? "thread" : "post")"
    let makeRequest: (Tieba_CommonRequest) -> Tieba_UserPost_UserPostRequest = { common in
      var body = Tieba_UserPost_UserPostRequestData()
      body.common = common
      body.uid = Int64(uid) ?? 0
      body.rn = UInt32(postPageSize)
      body.isThread = isThread ? 1 : 0
      body.needContent = 1
      body.pn = UInt32(clamping: safePage)
      body.scrW = 1170
      body.scrH = 2532
      body.scrDip = 3
      body.qType = 0
      body.isViewCard = isThread ? 1 : 0
      body.subtype = 0
      var wrapper = Tieba_UserPost_UserPostRequest()
      wrapper.data = body
      return wrapper
    }
    let data: Data
    if TiebaHiddenFeature.legacyUserPostEnabled {
      data = try await TiebaForumAPI.protoPost(
        path: "/c/u/feed/userpost",
        cmd: "303002&format=protobuf",
        clientVersion: "8.0.0",
        coalescingKey: "\(coalescingKey)|legacy",
        makeRequest: makeRequest
      )
    } else {
      data = try await TiebaForumAPI.protoPost(
        path: "/c/u/feed/userpost",
        cmd: "303002&format=protobuf",
        coalescingKey: coalescingKey,
        makeRequest: makeRequest
      )
    }
    return try await Task.detached(priority: .userInitiated) {
      let response = try Tieba_UserPost_UserPostResponse(serializedBytes: data)
      if response.hasError, response.error.errorCode != 0 {
        throw TiebaViewModelError(
          code: Double(response.error.errorCode),
          message: response.error.errorMsg
        )
      }
      guard response.hasData else { throw TiebaForumAPIError.invalidResponse }
      let list = response.data.postList
      let items = list.compactMap { typedPost($0, uid: uid, detail: detail) }
      return (items: items, hasMore: list.count >= postPageSize)
    }.value
  }

  // MARK: 关注的吧

  static func likedForums(
    uid: String,
    page: Int
  ) async throws -> (items: [TiebaProfileForum], hasMore: Bool) {
    let myUid = TiebaBackgroundSnapshot.shared.uid
    let isSelf = myUid.isEmpty || myUid == uid
    let safePage = max(page, 1)
    var fields = ["page_no": String(safePage), "page_size": "50"]
    if !myUid.isEmpty { fields["uid"] = myUid }
    if !isSelf {
      fields["friend_uid"] = uid
      fields["is_guest"] = "1"
    }
    let body: [String: Any]
    do {
      body = try await TiebaSocialAPI.signedPost(
        path: "/c/f/forum/like",
        fields: fields,
        coalescingKey: "profile-liked-forums|\(myUid)|\(uid)|\(safePage)",
        retryRead: true
      )
    } catch TiebaForumAPIError.api(let code, _) where code == 110001 {
      // 服务端对「未登录」与「对方隐私设置」都回 110001：按登录态给可读提示。
      throw TiebaProfileError.message(
        myUid.isEmpty ? "请先登录后查看 TA 关注的吧" : "由于对方的隐私设置，无法查看 TA 关注的吧"
      )
    }
    let data = (body["data"] as? [String: Any]) ?? body
    let list = (data["forum_list"] as? [[String: Any]])
      ?? (body["forum_list"] as? [[String: Any]])
      ?? []
    let items = list.map { raw -> TiebaProfileForum in
      var forum = TiebaProfileForum()
      forum.forumId = (TiebaJSON.string(raw, "forum_id", "forumId", "fid") ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      forum.forumName = (TiebaJSON.string(raw, "forum_name", "forumName") ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      forum.avatar = TiebaJSON.string(raw, "avatar") ?? ""
      forum.levelName = TiebaJSON.string(raw, "level_name", "levelName") ?? ""
      return forum
    }.filter { !$0.forumName.isEmpty }
    return (items, TiebaJSON.bool(data, "has_more", "hasMore") ?? false)
  }

  // MARK: 粉丝 / 关注

  static func socialList(
    uid: String,
    fans: Bool,
    page: Int
  ) async throws -> (items: [TiebaProfileSocialUser], hasMore: Bool) {
    let myUid = TiebaBackgroundSnapshot.shared.uid
    let target = uid.isEmpty ? myUid : uid
    let safePage = max(page, 1)
    let body = try await TiebaSocialAPI.signedPost(
      path: fans ? "/c/u/fans/page" : "/c/u/follow/followList",
      fields: ["pn": String(safePage), "uid": target],
      coalescingKey: "profile-social|\(myUid)|\(target)|\(fans ? "fans" : "follow")|\(safePage)",
      retryRead: true
    )
    let data = (body["data"] as? [String: Any]) ?? body
    let list = (data["user_list"] as? [[String: Any]])
      ?? (data["users"] as? [[String: Any]])
      ?? (data["list"] as? [[String: Any]])
      ?? []
    let items = list.map { raw -> TiebaProfileSocialUser in
      var user = TiebaProfileSocialUser()
      user.uid = (TiebaJSON.string(raw, "id", "uid") ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      user.portrait = TiebaSimpleRowParser.cleanPortrait(TiebaJSON.string(raw, "portrait") ?? "")
      user.userName = TiebaJSON.string(raw, "name", "user_name") ?? ""
      user.nickName = TiebaJSON.string(raw, "name_show", "nick_name_new", "nickName") ?? ""
      return user
    }.filter { !$0.uid.isEmpty && $0.uid != "0" }
    return (items, TiebaJSON.bool(data, "has_more", "hasMore") ?? false)
  }

  // MARK: 收藏

  static func favorites(page: Int) async throws -> (items: [TiebaTypedFeedItem], hasMore: Bool) {
    let safePage = max(page, 1)
    let offset = (safePage - 1) * favoritePageSize
    let uid = TiebaBackgroundSnapshot.shared.uid
    let body = try await TiebaSocialAPI.signedPost(
      path: "/c/f/post/threadstore",
      fields: [
        "rn": String(favoritePageSize),
        "offset": String(offset),
        "user_id": uid,
      ],
      coalescingKey: "profile-favorites|\(uid)|\(safePage)",
      retryRead: true
    )
    let data = (body["data"] as? [String: Any]) ?? body
    let list = (data["store_list"] as? [[String: Any]])
      ?? (body["store_list"] as? [[String: Any]])
      ?? (body["store_thread"] as? [[String: Any]])
      ?? []
    let items = list.map(typedFavorite).filter { !$0.threadId.isEmpty }
    return (items, TiebaJSON.bool(data, "has_more", "hasMore") ?? false)
  }

  static func removeFavorite(tid: String) async throws {
    try await TiebaThreadActionAPI.setStore(threadId: tid, firstPostId: "", store: false)
  }

  // MARK: 关注 / 拉黑

  static func follow(portrait: String, follow: Bool) async throws {
    let portrait = TiebaSimpleRowParser.cleanPortrait(portrait)
    guard !portrait.isEmpty else { throw TiebaForumAPIError.invalidURL }
    let tbs = TiebaBackgroundSnapshot.shared.tbs
    guard !tbs.isEmpty else { throw TiebaProfileError.missingTbs }
    var fields = [
      "portrait": portrait, "tbs": tbs,
      "from_type": "2", "in_live": "0", "authsid": "null",
    ]
    if !follow { fields["timestamp"] = String(Int(Date().timeIntervalSince1970 * 1000)) }
    _ = try await TiebaSocialAPI.signedPost(
      path: follow ? "/c/c/user/follow" : "/c/c/user/unfollow",
      fields: fields
    )
  }

  static func setBlack(uid: String, black: Bool) async throws {
    guard let uid = validUID(uid) else { throw TiebaForumAPIError.invalidURL }
    let tbs = TiebaBackgroundSnapshot.shared.tbs
    guard !tbs.isEmpty else { throw TiebaProfileError.missingTbs }
    _ = try await TiebaSocialAPI.signedPost(
      path: "/c/c/user/setUserBlack",
      fields: ["black_uid": uid, "tbs": tbs, "perm_list": black ? "1,2,3" : ""]
    )
  }

  // MARK: 辅助

  /// 正数数字用户 ID（贴吧 uid 恒为数字；拒绝空串/非数字/非正数，避免回落 uid=0 或拼进缓存键）。
  private static func validUID(_ uid: String) -> String? {
    let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.allSatisfy(\.isNumber),
      let value = Int64(trimmed), value > 0
    else { return nil }
    return trimmed
  }

  /// 服务端时间戳容错：秒 → 毫秒（旧实现时间戳换算同判据）。
  static func toMillis(_ raw: Double) -> Double {
    guard raw.isFinite, raw > 0 else { return 0 }
    let ms = raw >= 1e11 ? raw : raw * 1000
    return ms.isFinite && ms > 0 && ms < 32_503_680_000_000 ? ms : 0
  }

}
