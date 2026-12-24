// F-G · 消息中心补充：收到的赞 + 私信已读/私信列表
//
// 三个端点（参考 aiotieba get_agrees / set_msg_readed / get_group_msg）：
//   ① get_agrees：JSON signed POST /c/u/feed/agreeme（收到的赞，游标分页 id=上一条 agree_id）。
//   ② set_msg_readed：**WebSocket only**，cmd=205006。
//   ③ get_group_msg：**WebSocket only**，cmd=202003（私信会话消息，只读）。
//
// ⚠️ ②③ 无法在当前仓库直接发请求：贴吧私信/已读走 im.tieba.baidu.com:8000 的 WebSocket，
// 载荷需用「登录时上传的 31 字节 ws_sec_key」做 PBKDF2-HMAC-SHA1(盐 0xa40bc834d695f313,
// 5 次, 32B) + AES-128-ECB + PKCS7 加密，仓库里既没有 WebSocket 客户端也没有 ws_sec_key
// 上传链路（grep 确认）。因此这里只交付：请求/响应的 wire 编解码（字段号逐条对照
// aiotieba 生成的 descriptor）、9 字节帧头打包/解包，以及明确抛 unsupportedTransport 的
// 门面方法，供 UI 先降级隐藏；等 root 补齐 WS 传输层后可直接复用这些编解码。
import Foundation

enum TiebaMessageExtraAPIError: LocalizedError {
  case unsupportedTransport(String)
  case invalidResultFormat
  case truncatedFrame

  var errorDescription: String? {
    switch self {
    case .unsupportedTransport(let detail): return "该能力依赖贴吧 WebSocket 私信通道：\(detail)"
    case .invalidResultFormat: return "消息返回格式异常"
    case .truncatedFrame: return "WebSocket 帧数据不完整"
    }
  }
}

enum TiebaMessageExtraAPI {
  // MARK: - 收到的赞（JSON）

  /// 被点赞的对象类型（get_agrees · type：1 POST、2 COMMENT、3 THREAD）。
  enum AgreeObjectType: Int, Sendable {
    case post = 1
    case comment = 2
    case thread = 3

    var title: String {
      switch self {
      case .post: return "回复"
      case .comment: return "楼中楼"
      case .thread: return "主题帖"
      }
    }
  }

  /// 收到的赞条目。
  struct AgreeItem: Sendable, Equatable, Identifiable {
    let agreeId: Int64
    let userUid: String
    let userName: String
    let nickName: String
    let portrait: String
    let forumId: Int64
    let forumName: String
    let threadId: Int64
    let threadTitle: String
    /// 被点赞回复的 id（点赞对象是主题帖时为 0）。
    let postId: Int64
    /// 被点赞回复的文本（主题帖时为空）。
    let postText: String
    let objectType: AgreeObjectType
    let createTime: Date

    var id: Int64 { agreeId }

    var displayName: String {
      if !nickName.isEmpty { return nickName }
      if !userName.isEmpty { return userName }
      return userUid.isEmpty ? "贴吧用户" : userUid
    }

    var avatarURL: URL? { TiebaSimpleRowParser.avatarURL(portrait) }
  }

  /// 收到的赞分页结果（游标分页：`nextAgreeId` 传给下一次请求）。
  struct AgreesPage: Sendable, Equatable {
    let items: [AgreeItem]
    let hasMore: Bool
    let page: Int
    let nextAgreeId: Int64?

    static let empty = AgreesPage(items: [], hasMore: false, page: 1, nextAgreeId: nil)
  }

  /// 拉取「收到的赞」。
  /// - Parameters:
  ///   - lastAgreeId: 上一页最后一条的 agree_id；首页传 0。
  ///   - count: 每页条数（服务端通常 20~30）。
  ///   - page: 仅用于结果回显（该接口是游标分页，没有页码语义）。
  static func agrees(
    lastAgreeId: Int64 = 0,
    count: Int = 20,
    page: Int = 1
  ) async throws -> AgreesPage {
    let safeCount = min(max(count, 1), 50)
    let uid = TiebaBackgroundSnapshot.shared.uid
    let body = try await TiebaSocialAPI.signedPost(
      path: "/c/u/feed/agreeme",
      fields: [
        "id": String(lastAgreeId),
        "rn": String(safeCount),
      ],
      coalescingKey: "msg-agrees|\(lastAgreeId)|\(safeCount)|\(uid)",
      retryRead: true
    )
    let data = (body["data"] as? [String: Any]) ?? body
    let list = (data["agree_list"] as? [[String: Any]])
      ?? (body["agree_list"] as? [[String: Any]])
      ?? []
    let items = list.compactMap(parseAgreeItem)
    let hasMore = TiebaJSON.bool(data, "has_more", "hasMore")
      ?? TiebaJSON.bool(body, "has_more", "hasMore")
      ?? (list.count >= safeCount)
    return AgreesPage(
      items: items,
      hasMore: hasMore,
      page: max(page, 1),
      nextAgreeId: items.last?.agreeId
    )
  }

  private static func parseAgreeItem(_ raw: [String: Any]) -> AgreeItem? {
    let agreeer = raw["agreeer"] as? [String: Any] ?? [:]
    let thread = raw["thread_info"] as? [String: Any] ?? [:]
    let post = raw["post_info"] as? [String: Any] ?? [:]
    let rawUid = (TiebaJSON.string(agreeer, "id", "uid", "user_id") ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let uid = rawUid == "0" ? "" : rawUid
    let agreeId = max(int64(raw, "id", "agree_id"), 0)
    guard !uid.isEmpty || agreeId > 0 else { return nil }
    let postId = max(int64(post, "id", "pid"), 0)
    var text = ""
    if let fragments = post["content"] as? [[String: Any]] {
      text = fragments.compactMap { TiebaJSON.stringValue($0["text"]) }.joined()
    } else if let single = TiebaJSON.stringValue(post["content"]) {
      text = single
    }
    let ms = TiebaMessageAPI.normalizedMillis(raw["time"] ?? raw["create_time"])
    let type = AgreeObjectType(rawValue: TiebaJSON.int(raw, "type") ?? 0) ?? .thread
    return AgreeItem(
      agreeId: agreeId,
      userUid: uid,
      userName: TiebaJSON.string(agreeer, "name", "user_name") ?? "",
      nickName: TiebaJSON.string(agreeer, "name_show", "nameShow") ?? "",
      portrait: TiebaSimpleRowParser.cleanPortrait(TiebaJSON.string(agreeer, "portrait") ?? ""),
      forumId: max(int64(thread, "fid", "forum_id"), 0),
      forumName: TiebaJSON.string(thread, "fname", "forum_name") ?? "",
      threadId: max(int64(thread, "id", "tid"), 0),
      threadTitle: TiebaMessageAPI.plainSnippet(TiebaJSON.string(thread, "title") ?? ""),
      postId: postId,
      postText: TiebaMessageAPI.plainSnippet(text),
      objectType: type,
      createTime: Date(timeIntervalSince1970: ms > 0 ? ms / 1000 : 0)
    )
  }

  /// 数字/字符串 ID 容错（JSON 大整数可能是 NSNumber，不能只按 String 读）。
  private static func int64(_ object: [String: Any]?, _ keys: String...) -> Int64 {
    for key in keys {
      guard let raw = object?[key] else { continue }
      if let value = TiebaJSON.intValue(raw) { return Int64(value) }
    }
    return 0
  }

  // MARK: - 私信已读（WS only）

  /// 私信已读回执结果（CommitReceivedPmsgResIdl.DataRes）。
  struct SetMsgReadedResult: Sendable, Equatable {
    let readMsgId: Int64
    let groupId: Int64
    let toUid: Int64
    let toUserType: Int32
  }

  /// 私信消息（GetGroupMsgResIdl · MsgInfo）。
  struct PrivateMessage: Sendable, Equatable, Identifiable {
    let msgId: Int64
    let msgType: Int32
    let content: String
    let createTime: Date
    let userId: Int64
    let userName: String
    let portrait: String

    var id: Int64 { msgId }
    var avatarURL: URL? { TiebaSimpleRowParser.avatarURL(portrait) }
  }

  /// 私信会话消息组（GetGroupMsgResIdl · GroupMsg）。
  struct PrivateMessageGroup: Sendable, Equatable {
    let groupId: Int64
    let groupType: Int32
    let messages: [PrivateMessage]
  }

  /// 私信通道是否可用（当前仓库没有 WebSocket 传输层 / ws_sec_key，恒为 false）。
  static var isPrivateMessageTransportAvailable: Bool { false }

  /// 标记私信已读（WS cmd=205006）。
  /// - Note: 传输层缺失时抛 `TiebaMessageExtraAPIError.unsupportedTransport`；UI 应 catch 后跳过。
  static func markPrivateMessagesRead(
    groupId: Int64,
    peerUid: Int64,
    msgId: Int64
  ) async throws -> SetMsgReadedResult {
    _ = try encodeCommitReceivedPmsg(groupId: groupId, peerUid: peerUid, msgId: msgId)
    throw TiebaMessageExtraAPIError.unsupportedTransport(
      "需要 ws_sec_key（31B）与 im.tieba.baidu.com:8000 WebSocket 客户端，仓库尚未接入"
    )
  }

  /// 拉取私信会话消息（WS cmd=202003，只读）。
  /// - Note: 传输层缺失时抛 `TiebaMessageExtraAPIError.unsupportedTransport`。
  static func privateMessageGroups(
    groupIds: [Int64],
    lastMsgIds: [Int64],
    getType: Int32 = 1
  ) async throws -> [PrivateMessageGroup] {
    _ = try encodeGetGroupMsg(groupIds: groupIds, lastMsgIds: lastMsgIds, getType: getType)
    throw TiebaMessageExtraAPIError.unsupportedTransport(
      "需要 ws_sec_key（31B）与 im.tieba.baidu.com:8000 WebSocket 客户端，仓库尚未接入"
    )
  }

  // MARK: - WS 请求编码（字段号来自 aiotieba 生成 descriptor）

  /// CommitReceivedPmsgReqIdl：data=1{groupId=1, toUid=2, msgType=3(READED=22), msgId=4}。
  static func encodeCommitReceivedPmsg(
    groupId: Int64,
    peerUid: Int64,
    msgId: Int64
  ) throws -> Data {
    var data: [UInt8] = []
    data += TiebaProtoWire.fieldVarint(1, groupId)
    data += TiebaProtoWire.fieldVarint(2, peerUid)
    data += TiebaProtoWire.fieldVarint(3, Int64(22))
    data += TiebaProtoWire.fieldVarint(4, msgId)
    return Data(TiebaProtoWire.fieldMessage(1, data))
  }

  /// GetGroupMsgReqIdl：cuid=1(string, 可空)、data=2{groupMids=6[{groupId=1,lastMsgId=2}],
  /// gettype=7(string)}（gettype 由调用方传字符串，aiotieba 默认传 "1"）。
  static func encodeGetGroupMsg(
    groupIds: [Int64],
    lastMsgIds: [Int64],
    getType: Int32 = 1
  ) throws -> Data {
    var dataReq: [UInt8] = []
    for (index, groupId) in groupIds.enumerated() {
      let lastMsgId = index < lastMsgIds.count ? lastMsgIds[index] : 0
      var entry: [UInt8] = []
      entry += TiebaProtoWire.fieldVarint(1, groupId)
      entry += TiebaProtoWire.fieldVarint(2, lastMsgId)
      dataReq += TiebaProtoWire.fieldMessage(6, entry)
    }
    dataReq += TiebaProtoWire.fieldString(7, String(getType))
    return Data(TiebaProtoWire.fieldMessage(2, dataReq))
  }

  // MARK: - WS 响应解码

  /// CommitReceivedPmsgResIdl：error=1{...}、data=2{readMsgId=1, groupId=2, toUid=3, toUserType=4}。
  static func decodeCommitReceivedPmsgResponse(_ data: Data) throws -> SetMsgReadedResult {
    var outer = TiebaProtoReader(data)
    var result = SetMsgReadedResult(readMsgId: 0, groupId: 0, toUid: 0, toUserType: 0)
    while let field = try outer.nextField() {
      switch field.field {
      case 1:
        try TiebaProtoChannel.throwIfError(try outer.readBytes())
      case 2:
        let payload = try outer.readBytes()
        var readMsgId: Int64 = 0
        var groupId: Int64 = 0
        var toUid: Int64 = 0
        var toUserType: Int32 = 0
        var inner = TiebaProtoReader(payload)
        while let innerField = try inner.nextField() {
          switch innerField.field {
          case 1: readMsgId = try inner.readInt64()
          case 2: groupId = try inner.readInt64()
          case 3: toUid = try inner.readInt64()
          case 4: toUserType = try inner.readInt32()
          default: try inner.skip(wire: innerField.wire)
          }
        }
        result = SetMsgReadedResult(
          readMsgId: readMsgId,
          groupId: groupId,
          toUid: toUid,
          toUserType: toUserType
        )
      default:
        try outer.skip(wire: field.wire)
      }
    }
    return result
  }

  /// GetGroupMsgResIdl：error=1、data=2{groupInfo=1 repeated{
  ///   groupInfo=1{groupId=1, groupType=20}、msgList=2 repeated{
  ///     msgId=1, msgType=3, content=5, createTime=8, userInfo=10{userId=1, userName=2, portrait=4}}}}。
  static func decodeGroupMsgResponse(_ data: Data) throws -> [PrivateMessageGroup] {
    var outer = TiebaProtoReader(data)
    var groups: [PrivateMessageGroup] = []
    while let field = try outer.nextField() {
      switch field.field {
      case 1:
        try TiebaProtoChannel.throwIfError(try outer.readBytes())
      case 2:
        let payload = try outer.readBytes()
        var dataReader = TiebaProtoReader(payload)
        while let dataField = try dataReader.nextField() {
          if dataField.field == 1, dataField.wire == 2 {
            groups.append(try decodeGroupMsg(try dataReader.readBytes()))
          } else {
            try dataReader.skip(wire: dataField.wire)
          }
        }
      default:
        try outer.skip(wire: field.wire)
      }
    }
    return groups
  }

  private static func decodeGroupMsg(_ data: Data) throws -> PrivateMessageGroup {
    var groupId: Int64 = 0
    var groupType: Int32 = 0
    var messages: [PrivateMessage] = []
    var reader = TiebaProtoReader(data)
    while let field = try reader.nextField() {
      switch field.field {
      case 1:
        let payload = try reader.readBytes()
        var infoReader = TiebaProtoReader(payload)
        while let infoField = try infoReader.nextField() {
          switch infoField.field {
          case 1: groupId = try infoReader.readInt64()
          case 20: groupType = try infoReader.readInt32()
          default: try infoReader.skip(wire: infoField.wire)
          }
        }
      case 2:
        messages.append(try decodeMessage(try reader.readBytes()))
      default:
        try reader.skip(wire: field.wire)
      }
    }
    return PrivateMessageGroup(groupId: groupId, groupType: groupType, messages: messages)
  }

  private static func decodeMessage(_ data: Data) throws -> PrivateMessage {
    var msgId: Int64 = 0
    var msgType: Int32 = 0
    var content = ""
    var createTime: Int32 = 0
    var userId: Int64 = 0
    var userName = ""
    var portrait = ""
    var reader = TiebaProtoReader(data)
    while let field = try reader.nextField() {
      switch field.field {
      case 1: msgId = try reader.readInt64()
      case 3: msgType = try reader.readInt32()
      case 5: content = try reader.readString()
      case 8: createTime = try reader.readInt32()
      case 10:
        let payload = try reader.readBytes()
        var userReader = TiebaProtoReader(payload)
        while let userField = try userReader.nextField() {
          switch userField.field {
          case 1: userId = try userReader.readInt64()
          case 2: userName = try userReader.readString()
          case 4: portrait = try userReader.readString()
          default: try userReader.skip(wire: userField.wire)
          }
        }
      default:
        try reader.skip(wire: field.wire)
      }
    }
    return PrivateMessage(
      msgId: msgId,
      msgType: msgType,
      content: TiebaMessageAPI.plainSnippet(content),
      createTime: Date(timeIntervalSince1970: createTime > 0 ? TimeInterval(createTime) : 0),
      userId: userId,
      userName: userName,
      portrait: TiebaSimpleRowParser.cleanPortrait(portrait)
    )
  }

  // MARK: - WS 帧头（9 字节：flag(1) + cmd(4, BE) + reqId(4, BE) + payload）

  /// 贴吧 IM WebSocket 帧。当前只实现帧头打包/解包；
  /// 载荷加密需要 ws_sec_key（PBKDF2-HMAC-SHA1 → AES-128-ECB + PKCS7，见 TiebaProtoWire 注释）。
  struct WebSocketFrame: Sendable, Equatable {
    let flag: UInt8
    let cmd: Int
    let requestId: Int
    let payload: Data

    static let plainFlag: UInt8 = 0x08
    static let gzipMask: UInt8 = 0x40
    static let encryptedMask: UInt8 = 0x80

    /// 打包（不加密、不压缩，仅供本地联调/未来传输层使用）。
    static func encode(cmd: Int, requestId: Int, payload: Data) -> Data {
      var bytes = Data()
      bytes.append(Self.plainFlag)
      appendBigEndian(UInt32(truncatingIfNeeded: cmd), to: &bytes)
      appendBigEndian(UInt32(truncatingIfNeeded: requestId), to: &bytes)
      bytes.append(payload)
      return bytes
    }

    /// 解包帧头；payload 保持原样（加密时由上层解密）。
    static func decode(_ data: Data) throws -> WebSocketFrame {
      guard data.count >= 9 else { throw TiebaMessageExtraAPIError.truncatedFrame }
      let bytes = [UInt8](data)
      let flag = bytes[0]
      let cmd = Int(UInt32(bytes[1]) << 24 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 8 | UInt32(bytes[4]))
      let requestId = Int(UInt32(bytes[5]) << 24 | UInt32(bytes[6]) << 16 | UInt32(bytes[7]) << 8 | UInt32(bytes[8]))
      return WebSocketFrame(
        flag: flag,
        cmd: cmd,
        requestId: requestId,
        payload: Data(bytes[9...])
      )
    }

    private static func appendBigEndian(_ value: UInt32, to data: inout Data) {
      data.append(UInt8((value >> 24) & 0xFF))
      data.append(UInt8((value >> 16) & 0xFF))
      data.append(UInt8((value >> 8) & 0xFF))
      data.append(UInt8(value & 0xFF))
    }
  }
}
