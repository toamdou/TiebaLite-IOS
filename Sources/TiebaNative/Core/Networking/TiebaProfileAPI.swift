// 用户主页 / 收藏页的数据访问：资料与用户帖子、收藏的吧、粉丝/关注列表、
// 收藏的帖子、关注/取关、拉黑。
//
// 两条既有通道复用，不新开第三条：proto 走 TiebaForumAPI.protoPost（强类型
// 编解码，不依赖运行时下发的描述符），表单走 TiebaSocialAPI 的签名通道
// （commonParams + st 参数 + sign）。行字典一律经
// TiebaViewModelMapper.mapProtoThread（与信息流/话题页同一份映射）。
import Foundation
import SwiftProtobuf
import os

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

  /// 用户资料：首次进入优先持久缓存，过期后台刷新；网络失败回退最近缓存。
  /// 缓存值是原始 protobuf Data，命中后解析/投影都在 detached task 上执行。
  static func profile(uid: String) async throws -> TiebaProfileDetail {
    guard uid.isEmpty == false else { throw TiebaForumAPIError.invalidURL }
    let scope = TiebaPageCache.scope(kind: .user, pageKey: uid)
    if TiebaPageCache.shared.takeInitialSeed(scope: scope),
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
      guard TiebaPageCache.isScopeCurrent(scope),
            let data = try? await fetchRawProfileData(uid: uid),
            (try? await decodeProfileData(data, uid: uid)) != nil else { return }
      TiebaPageCache.shared.store(
        scope: scope,
        payload: data,
        ttl: TiebaPageCacheKind.user.freshTTL
      )
    }
  }

  private static func fetchRawProfileData(uid: String) async throws -> Data {
    let selfUid = TiebaBackgroundSnapshot.shared.uid
    let isSelf = selfUid.isEmpty || selfUid == uid
    return try await TiebaForumAPI.protoPost(
      path: "/c/u/user/profile",
      cmd: "303012&format=protobuf"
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
      detail.portrait = user.portrait
      detail.sex = Int(user.sex)
      detail.intro = user.intro
      detail.fansNum = Int(user.fansNum)
      detail.concernNum = Int(user.concernNum)
      detail.totalAgreeNum = Int(user.totalAgreeNum)
      detail.postNum = Int(user.postNum)
      detail.likedForumNum = Int(user.myLikeNum)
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
    guard !uid.isEmpty else { return ([], false) }
    let data = try await TiebaForumAPI.protoPost(
      path: "/c/u/feed/userpost",
      cmd: "303002&format=protobuf"
    ) { common in
      var body = Tieba_UserPost_UserPostRequestData()
      body.common = common
      body.uid = Int64(uid) ?? 0
      body.rn = UInt32(postPageSize)
      body.isThread = isThread ? 1 : 0
      body.needContent = 1
      body.pn = UInt32(clamping: page)
      body.scrW = 1170
      body.scrH = 2532
      body.scrDip = 3
      body.qType = 0
      body.isViewCard = 0
      body.subtype = 0
      var wrapper = Tieba_UserPost_UserPostRequest()
      wrapper.data = body
      return wrapper
    }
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
    return (items, list.count >= postPageSize)
  }

  // MARK: 关注的吧

  static func likedForums(
    uid: String,
    page: Int
  ) async throws -> (items: [TiebaProfileForum], hasMore: Bool) {
    let myUid = TiebaBackgroundSnapshot.shared.uid
    let isSelf = myUid.isEmpty || myUid == uid
    var fields = ["page_no": String(page), "page_size": "50"]
    if !myUid.isEmpty { fields["uid"] = myUid }
    if !isSelf {
      fields["friend_uid"] = uid
      fields["is_guest"] = "1"
    }
    let body: [String: Any]
    do {
      body = try await TiebaSocialAPI.signedPost(path: "/c/f/forum/like", fields: fields)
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
      forum.forumId = TiebaJSON.string(raw, "forum_id", "forumId", "fid") ?? ""
      forum.forumName = TiebaJSON.string(raw, "forum_name", "forumName") ?? ""
      forum.avatar = TiebaJSON.string(raw, "avatar") ?? ""
      forum.levelName = TiebaJSON.string(raw, "level_name", "levelName") ?? ""
      return forum
    }.filter { !$0.forumName.isEmpty }
    return (items, TiebaJSON.int(data, "has_more", "hasMore") == 1)
  }

  // MARK: 粉丝 / 关注

  static func socialList(
    uid: String,
    fans: Bool,
    page: Int
  ) async throws -> (items: [TiebaProfileSocialUser], hasMore: Bool) {
    let target = uid.isEmpty ? TiebaBackgroundSnapshot.shared.uid : uid
    let body = try await TiebaSocialAPI.signedPost(
      path: fans ? "/c/u/fans/page" : "/c/u/follow/followList",
      fields: ["pn": String(page), "uid": target]
    )
    let data = (body["data"] as? [String: Any]) ?? body
    let list = (data["user_list"] as? [[String: Any]])
      ?? (data["users"] as? [[String: Any]])
      ?? (data["list"] as? [[String: Any]])
      ?? []
    let items = list.map { raw -> TiebaProfileSocialUser in
      var user = TiebaProfileSocialUser()
      user.uid = TiebaJSON.string(raw, "id", "uid") ?? ""
      user.portrait = TiebaSimpleRowParser.cleanPortrait(TiebaJSON.string(raw, "portrait") ?? "")
      user.userName = TiebaJSON.string(raw, "name", "user_name") ?? ""
      user.nickName = TiebaJSON.string(raw, "name_show", "nick_name_new", "nickName") ?? ""
      return user
    }.filter { !$0.uid.isEmpty }
    return (items, TiebaJSON.int(data, "has_more", "hasMore") == 1)
  }

  // MARK: 收藏

  static func favorites(page: Int) async throws -> (items: [TiebaTypedFeedItem], hasMore: Bool) {
    let offset = max(0, page - 1) * favoritePageSize
    let body = try await TiebaSocialAPI.signedPost(
      path: "/c/f/post/threadstore",
      fields: [
        "rn": String(favoritePageSize),
        "offset": String(offset),
        "user_id": TiebaBackgroundSnapshot.shared.uid,
      ]
    )
    let data = (body["data"] as? [String: Any]) ?? body
    let list = (data["store_list"] as? [[String: Any]])
      ?? (body["store_list"] as? [[String: Any]])
      ?? (body["store_thread"] as? [[String: Any]])
      ?? []
    return (list.map(typedFavorite), TiebaJSON.int(data, "has_more", "hasMore") == 1)
  }

  static func removeFavorite(tid: String) async throws {
    try await TiebaThreadActionAPI.setStore(threadId: tid, firstPostId: "", store: false)
  }

  // MARK: 关注 / 拉黑

  static func follow(portrait: String, follow: Bool) async throws {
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
    guard !uid.isEmpty else { throw TiebaForumAPIError.invalidURL }
    let tbs = TiebaBackgroundSnapshot.shared.tbs
    guard !tbs.isEmpty else { throw TiebaProfileError.missingTbs }
    _ = try await TiebaSocialAPI.signedPost(
      path: "/c/c/user/setUserBlack",
      fields: ["black_uid": uid, "tbs": tbs, "perm_list": black ? "1,2,3" : ""]
    )
  }

  // MARK: 辅助

  /// 服务端时间戳容错：秒 → 毫秒（旧实现时间戳换算同判据）。
  static func toMillis(_ raw: Double) -> Double {
    guard raw.isFinite, raw > 0 else { return 0 }
    return raw >= 1e11 ? raw : raw * 1000
  }

}
