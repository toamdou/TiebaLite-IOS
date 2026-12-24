// F-E · 账号级黑名单 / 反感吧云同步
//
// 四个端点（参考 aiotieba get_blacklist / set_blacklist / dislike_forum / get_dislike_forums）：
//   ① get_blacklist：JSON signed POST /c/u/user/userBlackPage（无业务字段），
//      响应键是 user_perm_list（不是 user_list）。已有 TiebaSocialAPI.blacklist() 的键名
//      与权限解析不完整，这里给出「严格版」，不改动 TiebaSocialAPI（由 root 决定是否切流）。
//   ② set_blacklist：proto 通道 cmd=309697 /c/c/user/setUserBlack（本仓无生成 pb，
//      手写 wire 编码，字段号见 aiotieba protocols/set_user_black.proto）。
//   ③ remove_blacklist：JSON signed POST /c/c/user/userMuteDel（沿用 TiebaSocialAPI 的线上验证路径）。
//   ④ get_dislike_forums / dislike_forum：拉取沿用 TiebaSocialAPI.dislikeForums（proto 309692，
//      失败自动回落 JSON），新增这样的吧用 JSON /c/c/excellent/submitDislike。
//
// 合并策略（本地为准）不在这里实现：调用方先本地过滤，再拿本文件的云端结果做 diff，
// 只新增不删除；本文件不写任何本地存储（TiebaBlockStore 由调用方负责）。
import Foundation
import SwiftProtobuf

enum TiebaAccountSyncAPIError: LocalizedError {
  case invalidUserID(String)
  case invalidForumID(Int64)
  case invalidResultFormat

  var errorDescription: String? {
    switch self {
    case .invalidUserID(let uid): return "用户 ID 不合法：\(uid)"
    case .invalidForumID(let fid): return "吧 ID 不合法：\(fid)"
    case .invalidResultFormat: return "云端返回格式异常"
    }
  }
}

enum TiebaAccountSyncAPI {
  /// 正数数字用户 ID 规范化（切号/脏输入不得进入请求体）。
  private static func positiveUserID(_ uid: String) -> Int64? {
    let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.allSatisfy(\.isNumber),
      let value = Int64(trimmed), value > 0
    else { return nil }
    return value
  }

  /// 拉黑权限位（对应服务端 perm_list，1=允许 2=禁止）。
  struct BlacklistPermission: OptionSet, Sendable, Hashable {
    let rawValue: Int

    static let follow = BlacklistPermission(rawValue: 1 << 0)
    static let interact = BlacklistPermission(rawValue: 1 << 1)
    static let chat = BlacklistPermission(rawValue: 1 << 2)
    static let all: BlacklistPermission = [.follow, .interact, .chat]

    /// 旧版 JSON 接口 tieba_social 的 btype 字符串（现有 TiebaSocialAPI 使用）。
    var apiNames: [String] {
      var names: [String] = []
      if contains(.follow) { names.append("FOLLOW") }
      if contains(.interact) { names.append("INTERACT") }
      if contains(.chat) { names.append("CHAT") }
      return names
    }

    var title: String {
      var parts: [String] = []
      if contains(.follow) { parts.append("关注") }
      if contains(.interact) { parts.append("互动") }
      if contains(.chat) { parts.append("私信") }
      return parts.isEmpty ? "全部" : parts.joined(separator: "、")
    }

    init(rawValue: Int) {
      self.rawValue = rawValue
    }

    /// 云端 perm_list → 权限位：值为 1（允许）的位置 0bFFF 的对应位。
    init(permList: [String: Any]?) {
      var permissions: BlacklistPermission = []
      if Self.isAllowed(permList?["follow"]) { permissions.insert(.follow) }
      if Self.isAllowed(permList?["interact"]) { permissions.insert(.interact) }
      if Self.isAllowed(permList?["chat"]) { permissions.insert(.chat) }
      self = permissions
    }

    private static func isAllowed(_ raw: Any?) -> Bool {
      if let number = raw as? NSNumber { return number.intValue == 1 }
      if let text = raw as? String, let value = Int(text) { return value == 1 }
      return false
    }
  }

  /// 账号黑名单条目（get_blacklist）。
  struct BlacklistEntry: Sendable, Equatable, Identifiable {
    let uid: String
    let userName: String
    let nickName: String
    let portrait: String
    let permissions: BlacklistPermission

    var id: String { uid }

    var displayName: String {
      if !nickName.isEmpty { return nickName }
      if !userName.isEmpty { return userName }
      return uid
    }

    var avatarURL: URL? { TiebaSimpleRowParser.avatarURL(portrait) }
  }

  /// 反感吧分页（get_dislike_forums）。
  struct DislikeForumPage: Sendable {
    let items: [TiebaSocialAPI.DislikeForum]
    let hasMore: Bool
    let page: Int

    static let empty = DislikeForumPage(items: [], hasMore: false, page: 1)
  }

  // MARK: - 黑名单

  /// 拉取账号黑名单（云端为准，但调用方应只做「新增」合并）。
  ///
  /// 现有 `TiebaSocialAPI.blacklist()` 读的是 user_list/black_list/list，而线上响应键是
  /// `user_perm_list`，且没解析 perm_list；此实现按真实响应修复，并保留旧键名兜底。
  static func blacklist() async throws -> [BlacklistEntry] {
    let uid = TiebaBackgroundSnapshot.shared.uid
    let body = try await TiebaSocialAPI.signedPost(
      path: "/c/u/user/userBlackPage",
      fields: [:],
      coalescingKey: "account-blacklist|\(uid)",
      retryRead: true
    )
    let data = (body["data"] as? [String: Any]) ?? body
    let list = TiebaJSON.list(data, ["user_perm_list", "user_list", "black_list", "list"])
    return list.compactMap { item -> BlacklistEntry? in
      let uid = (TiebaJSON.string(item, "uid", "user_id", "id") ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !uid.isEmpty, uid != "0" else { return nil }
      let portrait = TiebaSimpleRowParser.cleanPortrait(TiebaJSON.string(item, "portrait") ?? "")
      let permissions = BlacklistPermission(permList: item["perm_list"] as? [String: Any])
      return BlacklistEntry(
        uid: uid,
        userName: TiebaJSON.string(item, "user_name", "name") ?? "",
        nickName: TiebaJSON.string(item, "name_show", "nameShow") ?? "",
        portrait: portrait,
        permissions: permissions
      )
    }
  }

  /// 写入账号黑名单（proto 通道，uid + 权限位）。
  /// - Note: 与现有 TiebaSocialAPI 的 JSON `setBlacklist` 语义一致，但字段更完整（跟随/互动/私信）。
  static func setBlacklist(
    uid: String,
    permissions: BlacklistPermission = .all
  ) async throws {
    guard let blackUid = Self.positiveUserID(uid) else { throw TiebaAccountSyncAPIError.invalidUserID(uid) }
    // 写操作不走 protoPost 的只读重试/合并：手工构造请求体后走 no-retry 通道。
    let commonBytes = [UInt8](try TiebaForumAPI.commonRequest().serializedData())
    var permList: [UInt8] = []
    permList += TiebaProtoWire.fieldVarint(1, Int64(permissions.contains(.follow) ? 1 : 2))
    permList += TiebaProtoWire.fieldVarint(2, Int64(permissions.contains(.interact) ? 1 : 2))
    permList += TiebaProtoWire.fieldVarint(3, Int64(permissions.contains(.chat) ? 1 : 2))
    var body: [UInt8] = []
    body += TiebaProtoWire.fieldVarint(2, blackUid)
    body += TiebaProtoWire.fieldMessage(3, permList)
    let payload = TiebaProtoWire.requestEnvelope(common: commonBytes, body: body)
    let data = try await TiebaNativeClient.shared.postV12ProtoNoRetry(
      path: "/c/c/user/setUserBlack",
      cmd: "309697",
      protoData: Data(payload)
    )
    try TiebaProtoChannel.throwIfError(inResponse: data)
  }

  /// 拉黑（全部权限）的便捷入口。
  static func addBlacklist(uid: String) async throws {
    try await setBlacklist(uid: uid, permissions: .all)
  }

  /// 取消拉黑（JSON 通道，与现有 TiebaSocialAPI.removeBlacklist 同路径）。
  static func removeBlacklist(uid: String) async throws {
    guard let blackUid = Self.positiveUserID(uid) else {
      throw TiebaAccountSyncAPIError.invalidUserID(uid)
    }
    _ = try await TiebaSocialAPI.signedPost(
      path: "/c/c/user/userMuteDel",
      fields: ["mute_user": String(blackUid)]
    )
  }

  // MARK: - 反感吧

  /// 拉取反感吧列表（复用 TiebaSocialAPI 的 proto→JSON 回落实现）。
  static func dislikeForums(page: Int = 1, count: Int = 100) async throws -> DislikeForumPage {
    let safePage = max(page, 1)
    let safeCount = min(max(count, 1), 100)
    let items = try await TiebaSocialAPI.dislikeForums(pn: safePage, rn: safeCount)
    // 该接口不返回 has_more：以「本页是否满一页」推断。
    return DislikeForumPage(items: items, hasMore: items.count >= safeCount, page: safePage)
  }

  /// 把某个吧加入反感列表（JSON signed，非 aiotieba 的 web 表单通道）。
  static func dislikeForum(forumId: Int64) async throws {
    guard forumId > 0 else { throw TiebaAccountSyncAPIError.invalidForumID(forumId) }
    let clickTime = Int(Date().timeIntervalSince1970 * 1000)
    let payload: [[String: Any]] = [[
      "tid": 1,
      "dislike_ids": 7,
      "fid": forumId,
      "click_time": clickTime,
    ]]
    guard JSONSerialization.isValidJSONObject(payload),
          let payloadData = try? JSONSerialization.data(withJSONObject: payload),
          let json = String(data: payloadData, encoding: .utf8)
    else {
      throw TiebaAccountSyncAPIError.invalidResultFormat
    }
    _ = try await TiebaSocialAPI.signedPost(
      path: "/c/c/excellent/submitDislike",
      fields: ["dislike": json, "dislike_from": "homepage"]
    )
  }
}
