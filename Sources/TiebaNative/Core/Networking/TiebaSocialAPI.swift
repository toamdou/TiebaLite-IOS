// 社交域数据访问：黑名单 / 解除 / 屏蔽吧。签名 JSON 通道（tiebac +
// common params + sign + st 参数）；屏蔽吧优先走 proto（cmd=309692），
// proto 失败或空结果时落 JSON form。
import Foundation

enum TiebaSocialAPI {
  struct BlacklistUser {
    var uid = ""
    var portrait = ""
    var userName = ""
    var nickName = ""
    /// "FOLLOW,INTERACT,CHAT"（原 perm_list 位转标签）
    var btype = ""

    var displayName: String {
      if !nickName.isEmpty { return nickName }
      if !userName.isEmpty { return userName }
      return uid
    }
  }

  struct DislikeForum {
    var fid = ""
    var fname = ""
    var memberNum = 0
    var postNum = 0
  }

  // MARK: - 云端黑名单

  static func blacklist() async throws -> [BlacklistUser] {
    let uid = TiebaBackgroundSnapshot.shared.uid
    let body = try await signedPost(
      path: "/c/u/user/userBlackPage",
      fields: [:],
      coalescingKey: "social-blacklist|\(uid)",
      retryRead: true
    )
    let data = (body["data"] as? [String: Any]) ?? body
    let list = TiebaJSON.list(data, ["user_perm_list", "user_list", "black_list", "list"])
    return list.map { raw in
      var user = BlacklistUser()
      user.uid = TiebaJSON.string(raw, "id", "uid", "user_id") ?? ""
      user.portrait = TiebaSimpleRowParser.cleanPortrait(TiebaJSON.string(raw, "portrait") ?? "")
      user.userName = TiebaJSON.string(raw, "name", "user_name") ?? ""
      user.nickName = TiebaJSON.string(raw, "name_show", "nick_name_new", "nickName") ?? ""
      let perm = raw["perm_list"] as? [String: Any]
      var types: [String] = []
      if TiebaJSON.int(perm, "follow") == 1 { types.append("FOLLOW") }
      if TiebaJSON.int(perm, "interact") == 1 { types.append("INTERACT") }
      if TiebaJSON.int(perm, "chat") == 1 { types.append("CHAT") }
      user.btype = types.joined(separator: ",")
      return user
    }
  }

  /// 解除黑名单（对齐 aiotieba del_blacklist_old：mute_user 字段）。
  static func removeBlacklist(uid: String) async throws {
    _ = try await signedPost(path: "/c/c/user/userMuteDel", fields: ["mute_user": uid])
  }

  // MARK: - 资料修改 / 头像上传

  /// 个人信息修改（字段：intro/sex/nick_name/stoken）。
  static func modifyProfile(intro: String, sex: Int, nickName: String) async throws {
    _ = try await signedPost(
      path: "/c/c/profile/modify",
      fields: [
        "intro": intro,
        "sex": String(sex),
        "nick_name": nickName,
        "stoken": TiebaBackgroundSnapshot.shared.stoken,
      ]
    )
  }

  /// 头像上传（multipart，upload 变体：不加 common/sign，只带 Cookie）。
  static func uploadPortrait(fileUri: String, tbs: String) async throws {
    let snapshot = TiebaBackgroundSnapshot.shared
    var headers: [String: String] = [
      "User-Agent": "tieba/22.6.5.1",
      "Accept-Language": "zh-CN,zh;q=0.9",
      "Accept": "application/json",
      "Charset": "UTF-8",
    ]
    var cookies: [String] = []
    if !snapshot.bduss.isEmpty { cookies.append("BDUSS=\(snapshot.bduss)") }
    if !snapshot.stoken.isEmpty { cookies.append("STOKEN=\(snapshot.stoken)") }
    if !cookies.isEmpty { headers["Cookie"] = cookies.joined(separator: "; ") }
    let response = try await TiebaHttpClient.shared.send(
      urlString: "https://tiebac.baidu.com/c/c/img/portrait",
      method: "POST",
      headers: headers,
      body: nil,
      formParts: [
        TiebaHttpFormPart(
          name: "portrait", value: nil, fileUri: fileUri,
          // mimeType 交给 TiebaHttpClient 按文件名扩展名派生（jpg → image/jpeg）：
          // 手写映射只会在"哪天文件名换了"的时候和真实字节不一致。
          fileName: "portrait.jpg", mimeType: nil
        ),
        TiebaHttpFormPart(name: "tbs", value: tbs, fileUri: nil, fileName: nil, mimeType: nil),
        TiebaHttpFormPart(
          name: "stoken", value: snapshot.stoken, fileUri: nil, fileName: nil, mimeType: nil
        ),
      ],
      requestId: "native-portrait-\(UUID().uuidString)",
      timeoutMs: 60000
    )
    guard (200..<300).contains(response.status) else { throw TiebaForumAPIError.http(response.status) }
    guard let object = try? JSONSerialization.jsonObject(with: response.bodyData) as? [String: Any]
    else { throw TiebaForumAPIError.invalidResponse }
    try assertNoError(object)
  }

  // MARK: - 成长签到（sign_growth）

  /// 成长任务每日签到（aiotieba `sign_growth` 的 request_web 同形）。
  ///
  /// 通道：网页端表单 `POST https://tieba.baidu.com/mo/q/usergrowth/commitUGTaskInfo`，
  /// 字段只有 `tbs` / `act_type=page_sign` / `cuid=-`；鉴权只靠 Cookie（BDUSS/STOKEN），
  /// **不签名、不带 app common params**——与 app 通道
  /// `/c/c/user/commitUGTaskInfo`（BDUSS/act_type/cuid/tbs + app 头）是两条路，
  /// 这里按 aiotieba 选 web 通道（它的 client.sign_growth 默认走 web）。
  ///
  /// 响应只有 `no`（0 = 成功）/`error`，没有经验数字段：返回值按 aiotieba 口径
  /// 能拿到就带（部分灰度版本有 exp/experience），拿不到返回 0，
  /// 由调用方决定提示文案（现有签到链路用「成长经验 +N」，0 时可只说"已签到"）。
  /// 失败时抛 `TiebaForumAPIError.api`，普通签到链路应 catch 后忽略（成长签到失败
  /// 不能影响吧签到结果）。
  static func signGrowth() async throws -> Int {
    let snapshot = TiebaBackgroundSnapshot.shared
    var headers: [String: String] = [
      "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
      "Accept-Language": "zh-CN,zh;q=0.9",
      "Accept": "application/json",
      "Charset": "UTF-8",
      "Content-Type": "application/x-www-form-urlencoded",
    ]
    var cookies: [String] = []
    if !snapshot.bduss.isEmpty { cookies.append("BDUSS=\(snapshot.bduss)") }
    if !snapshot.stoken.isEmpty { cookies.append("STOKEN=\(snapshot.stoken)") }
    if !cookies.isEmpty { headers["Cookie"] = cookies.joined(separator: "; ") }

    let body = TiebaRoutePath.formBody([
      "tbs": try await TiebaSession.requireTbs(),
      "act_type": "page_sign",
      // aiotieba 原样发 "-"（网页端占位 cuid）。
      "cuid": "-",
    ])
    let response = try await TiebaHttpClient.shared.send(
      urlString: "https://tieba.baidu.com/mo/q/usergrowth/commitUGTaskInfo",
      method: "POST",
      headers: headers,
      body: body,
      formParts: [],
      requestId: "native-sign-growth-\(UUID().uuidString)",
      timeoutMs: 15000
    )
    guard (200..<300).contains(response.status) else { throw TiebaForumAPIError.http(response.status) }
    guard let object = try? JSONSerialization.jsonObject(with: response.bodyData) as? [String: Any]
    else { throw TiebaForumAPIError.invalidResponse }
    let code = TiebaJSON.int(object, "no") ?? 0
    if code != 0 {
      throw TiebaForumAPIError.api(
        code: Int32(code),
        message: TiebaJSON.string(object, "error", "error_msg", "msg") ?? "成长签到失败"
      )
    }
    return TiebaJSON.int(object, "exp", "experience", "score") ?? 0
  }

  // MARK: - 屏蔽吧

  static func dislikeForums(pn: Int, rn: Int) async throws -> [DislikeForum] {
    if let proto = try? await protoDislikeForums(pn: pn, rn: rn),
      !proto.items.isEmpty || proto.hasMore || proto.curPage != 0
    {
      return proto.items
    }
    let uid = TiebaBackgroundSnapshot.shared.uid
    let body = try await signedPost(
      path: "/c/u/user/getDislikeList",
      fields: ["pn": String(pn), "rn": String(rn)],
      coalescingKey: "social-dislike-json|\(uid)|\(pn)|\(rn)",
      retryRead: true
    )
    let data = (body["data"] as? [String: Any]) ?? body
    return TiebaJSON.list(data, ["forum_list", "dislike_list", "list"]).map { raw in
      var forum = DislikeForum()
      forum.fid = TiebaJSON.string(raw, "forumId", "forum_id", "fid") ?? ""
      forum.fname = TiebaJSON.string(raw, "forumName", "forum_name", "fname") ?? ""
      forum.memberNum = TiebaJSON.int(raw, "memberCount", "member_count") ?? 0
      forum.postNum = TiebaJSON.int(raw, "postNum", "post_num") ?? 0
      return forum
    }
  }

  private static func protoDislikeForums(
    pn: Int,
    rn: Int
  ) async throws -> (items: [DislikeForum], hasMore: Bool, curPage: Int) {
    let uidString = TiebaBackgroundSnapshot.shared.uid
    let uid = Int64(uidString) ?? 0
    let data = try await TiebaForumAPI.protoPost(
      path: "/c/u/user/getDislikeList",
      cmd: "309692",
      coalescingKey: "social-dislike-proto|\(uidString)|\(pn)|\(rn)"
    ) { common in
      var request = Tieba_GetDislikeList_GetDislikeListRequestData()
      request.common = common
      request.userID = uid
      request.pn = Int32(pn)
      request.rn = Int32(rn)
      var wrapper = Tieba_GetDislikeList_GetDislikeListRequest()
      wrapper.data = request
      return wrapper
    }
    let response = try Tieba_GetDislikeList_GetDislikeListResponse(serializedBytes: data)
    if response.hasError, response.error.errorCode != 0 {
      throw TiebaForumAPIError.api(code: response.error.errorCode, message: response.error.errorMsg)
    }
    guard response.hasData else { return ([], false, 0) }
    let items = response.data.forumList.map { raw -> DislikeForum in
      var forum = DislikeForum()
      forum.fid = String(raw.forumID)
      forum.fname = raw.forumName
      forum.memberNum = Int(raw.memberCount)
      forum.postNum = Int(raw.postNum)
      return forum
    }
    return (items, response.data.hasMore_p == 1, Int(response.data.curPage))
  }

  // MARK: - 签名 JSON 通道

  /// 签名 JSON 通道（tiebac）。非 private：TiebaFeedAPI 的不感兴趣上报复用同一份
  /// common params / sign / st 参数（签名链与表单通道同值）。
  ///
  /// 只读调用可传 `coalescingKey` + `retryRead: true`；写调用（点赞/关注/签到/
  /// 拉黑等）保持默认（不合并、不重试）。
  static func signedPost(
    path: String,
    fields: [String: String],
    coalescingKey: String? = nil,
    retryRead: Bool = false
  ) async throws -> [String: Any] {
    return try await TiebaHttpClient.withReadBudget(seconds: retryRead ? 35 : .infinity) {
      var params = commonParams()
      params.merge(stParams()) { _, new in new }
      params.merge(fields) { _, new in new }
      params["sign"] = TiebaSigner.signParams(params)
      let body = TiebaRoutePath.formBody(params)

      let snapshot = TiebaBackgroundSnapshot.shared
      var headers: [String: String] = [
        "User-Agent": "tieba/22.6.5.1",
        "Accept-Language": "zh-CN,zh;q=0.9",
        "Accept": "application/json",
        "Charset": "UTF-8",
        "Content-Type": "application/x-www-form-urlencoded",
        "force_login": "true",
      ]
      if let coalescingKey, !coalescingKey.isEmpty {
        headers[TiebaHttpClient.coalescingKeyHeader] = coalescingKey
      }
      if !snapshot.uid.isEmpty { headers["client_user_token"] = snapshot.uid }
      var cookies: [String] = []
      if !snapshot.bduss.isEmpty { cookies.append("BDUSS=\(snapshot.bduss)") }
      if !snapshot.stoken.isEmpty { cookies.append("STOKEN=\(snapshot.stoken)") }
      if !cookies.isEmpty { headers["Cookie"] = cookies.joined(separator: "; ") }

      let urlString = "https://tiebac.baidu.com\(path)"
      let response: TiebaHttpRawResponse
      if retryRead {
        response = try await TiebaHttpClient.retryRead {
          let result = try await TiebaHttpClient.shared.send(
            urlString: urlString,
            method: "POST",
            headers: headers,
            body: body,
            formParts: [],
            requestId: "native-social-\(UUID().uuidString)",
            timeoutMs: 15000
          )
          guard (200..<300).contains(result.status) else {
            throw TiebaForumAPIError.http(result.status)
          }
          return result
        }
      } else {
        response = try await TiebaHttpClient.shared.send(
          urlString: urlString,
          method: "POST",
          headers: headers,
          body: body,
          formParts: [],
          requestId: "native-social-\(UUID().uuidString)",
          timeoutMs: 15000
        )
        guard (200..<300).contains(response.status) else { throw TiebaForumAPIError.http(response.status) }
      }
      if retryRead { try TiebaHttpClient.checkReadBudget() }
      TiebaLoadTrace.current?.mark("decode")
      guard let object = try? JSONSerialization.jsonObject(with: response.bodyData) as? [String: Any]
      else { throw TiebaForumAPIError.invalidResponse }
      try assertNoError(object)
      return object
    }
  }

  /// 公共参数（_client_version 22.6.5.1 一组，与 proto 通道的
  /// 12.64.1.1 不同）——服务端对旧版本号回 110001。
  private static func commonParams() -> [String: String] {
    let now = Int(Date().timeIntervalSince1970 * 1000)
    let snapshot = TiebaBackgroundSnapshot.shared
    let clientId = TiebaForumAPI.clientIdValue()
    let cuid = TiebaForumAPI.cuidValue()
    var params: [String: String] = [
      "BDUSS": snapshot.bduss,
      "_client_id": clientId,
      "_client_type": "2",
      "_os_version": "31",
      "model": "SM-G9910",
      "net_type": "1",
      "_phone_imei": clientId,
      "timestamp": String(now),
      "active_timestamp": String(now),
      "android_id": "",
      "baiduid": "",
      "brand": "samsung",
      "c3_aid": cuid,
      "cmode": "1",
      "cuid": cuid,
      "cuid_galaxy2": cuid,
      "cuid_gid": "",
      "event_day": TiebaForumAPI.eventDay(),
      "extra": "",
      "first_install_time": String(now - 86_400_000 * 30),
      "framework_ver": "3340042",
      "from": "tieba",
      "is_teenager": "0",
      "last_update_time": String(now - 86_400_000),
      "mac": "02:00:00:00:00:00",
      "oaid": "{\"id\":\"\",\"oaid\":\"\",\"aaid\":\"\",\"vaid\":\"\"}",
      "sample_id": clientId,
      "sdk_ver": "2.34.0",
      "start_scheme": "",
      "start_type": "1",
      "naws_game_ver": "1038000",
      "_client_version": "22.6.5.1",
      "personalized_rec_switch": "1",
      "z_id": "",
      "device_score": "50",
    ]
    if !snapshot.stoken.isEmpty { params["stoken"] = snapshot.stoken }
    return params
  }

  /// 签名 st 参数：100..850 的随机 stTime（100..120 段全空）。
  private static func stParams() -> [String: String] {
    let number = Int.random(in: 100...850)
    if number <= 120 { return ["stErrorNums": "0"] }
    return [
      "stErrorNums": "1",
      "stMethod": "1",
      "stMode": "1",
      "stTimesNum": "1",
      "stTime": String(number),
      "stSize": String(Int((Double.random(in: 0.4...8.4) * Double(number)).rounded())),
    ]
  }

  /// 错误判定：proto error.error_code / error_code|errno|err_code，以及
  /// 顶层 code（0/1 视为成功）。
  private static func assertNoError(_ object: [String: Any]) throws {
    let protoError = object["error"] as? [String: Any]
    let code = TiebaJSON.int(protoError, "error_code", "errorCode")
      ?? TiebaJSON.int(object, "error_code", "errno", "err_code")
      ?? 0
    if code != 0 {
      let message = TiebaJSON.string(object, "error_msg", "msg")
        ?? TiebaJSON.string(protoError, "error_msg", "errorMsg")
        ?? "API error: \(code)"
      throw TiebaForumAPIError.api(code: Int32(code), message: message)
    }
    if let raw = TiebaJSON.int(object, "code"), raw != 0, raw != 1 {
      throw TiebaForumAPIError.api(code: Int32(raw), message: TiebaJSON.string(object, "message", "msg") ?? "API returned code: \(raw)")
    }
  }
}
