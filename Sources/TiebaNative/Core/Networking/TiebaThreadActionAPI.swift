// 帖级写操作：签名表单 POST，传输统一走 TiebaSocialAPI.signedPost
// （同一份 common params + st 参数 + sign + 头；op_type 与 UI 语义相反：
// UI 1=赞 → 服务端 0）。
import Foundation
import SwiftProtobuf

enum TiebaThreadActionAPI {
  /// 点赞/取消（obj_type=3 帖级，post_id 用首楼 id；obj_type=1 楼级，post_id 用楼层 id）。
  /// 服务端 op_type 与 UI 语义相反：赞 = 0、取消 = 1。
  /// `agreeType` 保持原默认 2（赞）；点踩走下面的 setDisagree（aiotieba agree 的 5）。
  static func setAgree(
    threadId: String,
    postId: String,
    agree: Bool,
    objType: Int = 3,
    agreeType: Int = 2
  ) async throws {
    try await opAgree(threadId: threadId, postId: postId, active: agree, agreeType: agreeType, objType: objType)
  }

  /// 点踩 / 取消点踩（aiotieba `agree` 同一条 opAgree 通道：只为 agree_type=5，
  /// op_type 与点赞同翻转——踩 = 0、取消踩 = 1）。
  /// 服务端把「赞/踩」当同一互斥状态机：赞过再踩会先撤赞（实测未抓包，401/业务错
  /// 由调用方回滚），因此 UI 侧点击前先把赞的乐观态撤掉。
  /// - Parameters:
  ///   - postId: 楼层 id（objType=1）或首楼 id（objType=3 帖级）。
  ///   - disagree: true = 点踩，false = 取消点踩。
  static func setDisagree(
    threadId: String,
    postId: String,
    disagree: Bool,
    objType: Int = 3
  ) async throws {
    try await opAgree(threadId: threadId, postId: postId, active: disagree, agreeType: 5, objType: objType)
  }

  /// opAgree 的共用实现（赞/踩只差 agree_type；字段与 aiotieba agree 逐项对齐）。
  private static func opAgree(
    threadId: String,
    postId: String,
    active: Bool,
    agreeType: Int,
    objType: Int
  ) async throws {
    guard !threadId.isEmpty, !postId.isEmpty else { throw TiebaForumAPIError.invalidResponse }
    let snapshot = TiebaBackgroundSnapshot.shared
    // tbs 缺失就续期（TiebaSession.requireTbs → /c/s/login，路径固定；
    // 续期失败才抛"缺少 tbs"）。
    var fields: [String: String] = [
      "thread_id": threadId,
      "post_id": postId,
      "agree_type": String(agreeType),
      "obj_type": String(objType),
      "op_type": active ? "0" : "1",
      "tbs": try await TiebaSession.requireTbs(),
    ]
    if !snapshot.stoken.isEmpty { fields["stoken"] = snapshot.stoken }
    _ = try await TiebaSocialAPI.signedPost(path: "/c/c/agree/opAgree", fields: fields)
  }

  // MARK: - 帖内投票（cmd=309006，aiotieba add_poll 同形）

  /// 投票/改票。`optionIndexes` 是**选项序号（从 1 开始）**集合，服务端以逗号串接收
  /// （多选题一次提交全选集合；单选传一个）。
  ///
  /// 通道：官方 v12 protobuf（aiotieba `pack_proto` 同形）——
  /// `POST /c/c/post/addPollPost?cmd=309006&format=protobuf`，
  /// `AddPollReqIdl { data: { thread_id=1, options=2, common=3, forum_id=4 } }`；
  /// 本仓生成 proto 缺 AddPoll* 消息，故用 TiebaProtoWire 手工编码（同 F-D/F-E 兜底）。
  /// 响应 `AddPollResIdl { error = 1 }`（Error{errorno=1, errmsg=2}）；Android 客户端
  /// 的手写 pb 把错误放在 data=1 的 error_code/error_msg，两个位置都解一次兜底。
  ///
  /// 写操作：走 no-retry 的 v12 proto 通道，避免服务端已处理请求但回 5xx 时重复投票。
  static func votePoll(threadId: String, optionIndexes: [Int]) async throws {
    // 选项序号从 1 开始；去重/排序/剔除非法值，避免把 0/负序号发给服务端。
    let indexes = Array(Set(optionIndexes.filter { $0 > 0 })).sorted()
    let trimmedThreadId = threadId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let threadIdValue = UInt64(trimmedThreadId), threadIdValue != 0,
          !indexes.isEmpty
    else {
      throw TiebaForumAPIError.invalidResponse
    }
    let options = indexes.map(String.init).joined(separator: ",")
    // 写操作不走 protoPost 的只读重试/合并：手工构造请求体后走 no-retry 通道。
    let commonBytes = [UInt8](try TiebaForumAPI.commonRequest().serializedData())
    var body: [UInt8] = []
    body += TiebaProtoWire.fieldVarint(1, threadIdValue) // thread_id
    body += TiebaProtoWire.fieldString(2, options) // options "1,2"
    // forum_id：aiotieba pack_proto 恒发常量 6（不是吧 id）；服务端疑似只校验
    // "存在"，语义未确认，按参考实现原样照发。
    body += TiebaProtoWire.fieldVarint(4, UInt64(6))
    // AddPoll 的 common 在 DataReq 的 3 号位（不是多数接口的 1/2 号位）。
    let payload = TiebaProtoWire.requestEnvelope(common: commonBytes, body: body, commonField: 3)
    let data = try await TiebaNativeClient.shared.postV12ProtoNoRetry(
      path: "/c/c/post/addPollPost",
      cmd: "309006&format=protobuf",
      protoData: Data(payload)
    )
    try TiebaProtoChannel.throwIfError(inResponse: data, errorField: 1)
    // Android 手写 pb 口径：AddPollPostReponse { data(=1){error_code,error_msg}, error(=2) }。
    try TiebaProtoChannel.throwIfError(inResponse: data, errorField: 2)
  }

  /// 解析帖级写操作（点赞/收藏）真正的首楼 post id。
  ///
  /// 服务端帖级接口（obj_type=3）要求 `post_id` 是**首楼的 post id**，不是帖子 id：
  /// 拿帖子 id 顶上会回"该楼层不存在"。但推荐流/列表卡的 ThreadInfo 不回
  /// first_post_id(40)，映射层又不做兜底——卡片的 firstPostId 基本恒为空，
  /// 旧实现用帖子 id 兜底，点赞就 100% 失败（issue #13：分享按钮右侧红心；
  /// 帖子页底栏之所以成功，是因为 mainPost.id 就是真首楼 pid）。
  ///
  /// 这里按需拉一次帖子第 1 页，从 floor == 1 的楼里取 pid。`known` 不是真首楼 pid
  /// （空/"0"/等于帖子 id）时一律视为缺失。帖子页数据本身走 TiebaPageCache（SWR），
  /// 已经打开过的帖子直接命中缓存，不会重复请求。
  static func resolveThreadFirstPostId(threadId: String, known: String = "") async -> String? {
    let tid = threadId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !tid.isEmpty else { return nil }
    let trimmedKnown = known.trimmingCharacters(in: .whitespacesAndNewlines)
    if isUsableFirstFloorPostId(trimmedKnown, threadId: tid) { return trimmedKnown }
    guard let page = try? await TiebaThreadAPI.page(
      threadId: tid,
      page: 1,
      postId: nil,
      seeLz: false,
      sort: .asc
    ) else { return nil }
    if let first = page.posts.first(where: { $0.floor == 1 })?.id {
      let value = first.trimmingCharacters(in: .whitespacesAndNewlines)
      if isUsableFirstFloorPostId(value, threadId: tid) { return value }
    }
    if let fromThread = page.thread?.firstPostId {
      let value = fromThread.trimmingCharacters(in: .whitespacesAndNewlines)
      if isUsableFirstFloorPostId(value, threadId: tid) { return value }
    }
    return nil
  }

  /// 真首楼 pid 判据：非空、非 "0"、且不等于帖子 id（等于帖子 id 说明是映射层兜底值）。
  private static func isUsableFirstFloorPostId(_ value: String, threadId: String) -> Bool {
    let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
    let tid = threadId.trimmingCharacters(in: .whitespacesAndNewlines)
    return !v.isEmpty && v != "0" && v != tid
  }

  /// 收藏 / 取消收藏（fid=null 时按 user_id 删）。
  /// addstore 带 tbs（协议权威 `(data, tbs, stoken)`；历史上曾漏传，出现的
  /// "伪成功"即缺 tbs 的表现）。tbs 缺失一律走续期，见 requireTbs 的说明。
  /// stoken 两个分支都带（Kotlin 两个接口都有该 @Field）；非 stoken 用户本来就没有，
  /// 缺失即不带，不阻断。
  static func setStore(threadId: String, firstPostId: String, store: Bool) async throws {
    guard !threadId.isEmpty else { throw TiebaForumAPIError.invalidResponse }
    let snapshot = TiebaBackgroundSnapshot.shared
    let epoch = TiebaSession.currentSessionEpoch
    let uid = snapshot.uid
    let tbs = try await TiebaSession.requireTbs()
    try Task.checkCancellation()
    guard epoch == TiebaSession.currentSessionEpoch, !uid.isEmpty, uid == snapshot.uid,
      uid == TiebaSession.activeUid else { throw CancellationError() }
    if store {
      // JSON 序列化避免 tid/pid 里的引号/反斜杠破坏 data 字段（防注入）。
      let items: [[String: Any]] = [[
        "tid": threadId,
        "pid": firstPostId.isEmpty ? "0" : firstPostId,
        "status": 1,
      ]]
      guard let payload = try? JSONSerialization.data(withJSONObject: items),
        let data = String(data: payload, encoding: .utf8)
      else { throw TiebaForumAPIError.invalidResponse }
      var fields = ["data": data, "tbs": tbs]
      if !snapshot.stoken.isEmpty { fields["stoken"] = snapshot.stoken }
      _ = try await TiebaSocialAPI.signedPost(path: "/c/c/post/addstore", fields: fields)
    } else {
      var fields = ["tid": threadId, "fid": "null", "tbs": tbs, "user_id": snapshot.uid]
      if !snapshot.stoken.isEmpty { fields["stoken"] = snapshot.stoken }
      _ = try await TiebaSocialAPI.signedPost(path: "/c/c/post/rmstore", fields: fields)
    }
  }

  /// 删除帖子（postId 空）或楼层（isfloor=1）。
  static func delete(
    threadId: String,
    forumId: String,
    forumName: String,
    postId: String?
  ) async throws {
    guard !threadId.isEmpty else { throw TiebaForumAPIError.invalidResponse }
    let tbs = try await TiebaSession.requireTbs()
    if let postId, !postId.isEmpty {
      _ = try await TiebaSocialAPI.signedPost(path: "/c/c/bawu/delpost", fields: [
        "fid": forumId, "word": forumName, "z": threadId, "pid": postId,
        "isfloor": "1", "src": "1", "is_vipdel": "0", "delete_my_post": "1",
        "tbs": tbs,
      ])
    } else {
      _ = try await TiebaSocialAPI.signedPost(path: "/c/c/bawu/delthread", fields: [
        "fid": forumId, "word": forumName, "z": threadId,
        "src": "1", "is_vipdel": "0", "delete_my_thread": "1", "tbs": tbs,
      ])
    }
  }
}
