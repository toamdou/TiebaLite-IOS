// F-F · 贴吧号精准搜人 + 吧内等级名片
//
// 两个端点（参考 aiotieba tieba_uid2user_info / get_user_forum_info）：
//   ① tieba_uid2user_info：proto 通道 cmd=309702 /c/u/user/getUserByTiebaUid。
//      本仓没有该 wrapper pb，但响应内嵌的 User 就是已生成的 Tieba_User，可直接
//      `Tieba_User(serializedBytes:)` 解码；请求体按 aiotieba proto 手写 wire。
//   ② user_forum_info：JSON signed POST /c/f/forum/getUserForumLevelInfo，
//      字段 forum_id + friend_portrait，返回该用户在指定吧的等级/经验/头衔。
//
// 用途：搜索框输入纯数字（≤20 位）时并行按 uid 查人；吧内点头像弹资料卡。
import Foundation
import SwiftProtobuf

enum TiebaUserCardAPIError: LocalizedError {
  case invalidTiebaUid(String)
  case invalidResultFormat

  var errorDescription: String? {
    switch self {
    case .invalidTiebaUid(let uid): return "贴吧号不合法: \(uid)"
    case .invalidResultFormat: return "用户资料返回格式异常"
    }
  }
}

enum TiebaUserCardAPI {
  /// tieba_uid → 用户（tieba_uid2user_info）。
  struct UidUser: Sendable, Equatable, Identifiable {
    let tiebaUid: String
    let userId: Int64
    let userName: String
    let nickName: String
    let portrait: String
    let intro: String
    let tbAge: String

    var id: String { tiebaUid.isEmpty ? String(userId) : tiebaUid }

    var displayName: String {
      if !nickName.isEmpty { return nickName }
      if !userName.isEmpty { return userName }
      return tiebaUid.isEmpty ? String(userId) : tiebaUid
    }

    var avatarURL: URL? { TiebaSimpleRowParser.avatarURL(portrait) }
  }

  /// 当前用户在指定吧的等级名片（user_forum_info）。
  struct ForumUserCard: Sendable, Equatable {
    let forumId: Int64
    let forumName: String
    let forumAvatar: String
    let userId: String
    let userName: String
    let nickName: String
    let portrait: String
    let isFollowed: Bool
    /// 吧内身份（如「吧主」「小吧主」），普通用户为空。
    let roleName: String
    let threadCount: Int
    let dayPostCount: Int
    let followDays: Int
    let signDays: Int
    let highLightSignDays: Int
    let levelId: Int
    /// 服务端下发的等级头衔（每吧可自定义），取不到时为空。
    let levelName: String
    let currentScore: Int
    let levelUpScore: Int
    /// 今日是否已签到（接口字段 day_sign_no，1=已签到；待抓包核对语义）。
    let daySignNo: Int

    var avatarURL: URL? { TiebaSimpleRowParser.avatarURL(portrait) }

    /// 升级还差多少经验（服务端未给 levelup_score 时为 nil）。
    var remainingScore: Int? {
      guard levelUpScore > 0, currentScore >= 0 else { return nil }
      return max(levelUpScore - currentScore, 0)
    }
  }

  // MARK: - BY tieba_uid

  /// 按贴吧号（tieba_uid）查用户。
  /// - Parameter tiebaUid: 纯数字贴吧号（≤20 位）。
  /// - Note: 服务端对非数字/不存在的 uid 返回空 user 或 error_code，本方法对空 user 抛 invalidTiebaUid。
  static func userByTiebaUid(_ tiebaUid: String) async throws -> UidUser {
    let trimmed = tiebaUid.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          trimmed.count <= 20,
          trimmed.allSatisfy({ $0.isNumber })
    else {
      throw TiebaUserCardAPIError.invalidTiebaUid(tiebaUid)
    }
    let uid = TiebaBackgroundSnapshot.shared.uid
    let data = try await TiebaProtoChannel.post(
      path: "/c/u/user/getUserByTiebaUid",
      cmd: "309702",
      coalescingKey: "tieba-uid|\(uid)|\(trimmed)"
    ) { common in
      var body: [UInt8] = []
      body += TiebaProtoWire.fieldString(2, trimmed)
      return TiebaProtoWire.requestEnvelope(common: common, body: body)
    }
    return try parseUidUser(data, requestedUid: trimmed)
  }

  private static func parseUidUser(_ data: Data, requestedUid: String) throws -> UidUser {
    var outer = TiebaProtoReader(data)
    var user: Tieba_User?
    while let field = try outer.nextField() {
      switch field.field {
      case 1:
        try TiebaProtoChannel.throwIfError(try outer.readBytes())
      case 2:
        let payload = try outer.readBytes()
        var inner = TiebaProtoReader(payload)
        while let innerField = try inner.nextField() {
          if innerField.field == 1, innerField.wire == 2 {
            user = try Tieba_User(serializedBytes: try inner.readBytes())
          } else {
            try inner.skip(wire: innerField.wire)
          }
        }
      default:
        try outer.skip(wire: field.wire)
      }
    }
    guard let user, user.id != 0 || !user.name.isEmpty else {
      throw TiebaUserCardAPIError.invalidTiebaUid(requestedUid)
    }
    return UidUser(
      tiebaUid: user.tiebaUid.isEmpty ? requestedUid : user.tiebaUid,
      userId: user.id,
      userName: user.name,
      nickName: user.nameShow,
      portrait: TiebaSimpleRowParser.cleanPortrait(user.portrait),
      intro: user.intro,
      tbAge: user.tbAge
    )
  }

  // MARK: - FORUM CARD

  /// 拉取用户在指定吧的等级名片。
  /// - Parameters:
  ///   - forumId: 吧 id（数值或字符串形式均可）。
  ///   - portrait: 用户头像串（可带 `?` 之后的参数，内部会清洗）。
  static func userForumInfo(forumId: Int64, portrait: String) async throws -> ForumUserCard {
    let cleanPortrait = TiebaSimpleRowParser.cleanPortrait(portrait)
    guard !cleanPortrait.isEmpty else {
      throw TiebaUserCardAPIError.invalidResultFormat
    }
    let uid = TiebaBackgroundSnapshot.shared.uid
    let body = try await TiebaSocialAPI.signedPost(
      path: "/c/f/forum/getUserForumLevelInfo",
      fields: [
        "forum_id": String(forumId),
        "friend_portrait": cleanPortrait,
      ],
      coalescingKey: "usercard-forum|\(uid)|\(forumId)|\(cleanPortrait)",
      retryRead: true
    )
    guard let data = body["data"] as? [String: Any] else {
      throw TiebaUserCardAPIError.invalidResultFormat
    }
    return parseForumUserCard(data, forumId: forumId)
  }

  /// 网络 JSON 的 Double → Int 安全转换：NaN/Inf/越界直接回 nil，避免 Int(Double) 陷阱。
  /// 以 IEEE-754 可精确表示的整数区间（±9_007_199_254_740_991）为上界，确保永不溢出。
  private static func safeInt(_ value: Double) -> Int? {
    guard value.isFinite,
      value >= -9_007_199_254_740_992.0,
      value <= 9_007_199_254_740_991.0
    else { return nil }
    return Int(value)
  }

  private static func parseForumUserCard(_ data: [String: Any], forumId: Int64) -> ForumUserCard {
    let userInfo = data["user_info"] as? [String: Any] ?? [:]
    let forumInfo = data["forum_info"] as? [String: Any] ?? [:]
    let levelInfo = data["user_forum_info"] as? [String: Any] ?? [:]
    func int(_ object: [String: Any], _ keys: String...) -> Int {
      for key in keys {
        if let raw = TiebaSimpleRowParser.double(object[key]),
          let value = Self.safeInt(raw)
        {
          return value
        }
      }
      return 0
    }
    let portrait = TiebaSimpleRowParser.cleanPortrait(
      TiebaJSON.string(userInfo, "portrait") ?? ""
    )
    return ForumUserCard(
      forumId: forumId,
      forumName: TiebaJSON.string(forumInfo, "forum_name", "forumName") ?? "",
      forumAvatar: TiebaJSON.string(forumInfo, "forum_avatar", "forumAvatar") ?? "",
      userId: TiebaJSON.string(userInfo, "id", "user_id", "uid") ?? "",
      userName: TiebaJSON.string(userInfo, "name", "user_name") ?? "",
      nickName: TiebaJSON.string(userInfo, "name_show", "nameShow") ?? "",
      portrait: portrait,
      isFollowed: int(levelInfo, "is_follow", "isFollow") != 0,
      roleName: TiebaJSON.string(levelInfo, "role_name", "roleName") ?? "",
      threadCount: int(levelInfo, "thread_num", "threadNum"),
      dayPostCount: int(levelInfo, "day_post_num", "dayPostNum"),
      followDays: int(levelInfo, "follow_days", "followDays"),
      signDays: int(levelInfo, "sign_days", "signDays"),
      highLightSignDays: int(levelInfo, "high_light_sign_days", "highLightSignDays"),
      levelId: int(levelInfo, "level_id", "levelId"),
      levelName: TiebaJSON.string(levelInfo, "level_name", "levelName") ?? "",
      currentScore: int(levelInfo, "cur_score", "curScore"),
      levelUpScore: int(levelInfo, "levelup_score", "levelUpScore"),
      daySignNo: int(levelInfo, "day_sign_no", "daySignNo")
    )
  }
}
