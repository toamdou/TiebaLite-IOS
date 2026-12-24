// TiebaLite — proto → view-model 映射层（Foundation-only）
//
// 输入是 protobuf 解码后归一化的 wire 字典/标量，输出 UI 直接消费的视图模型：
//   assertProtoSuccess / isAdThread / isAdThreadInfo / toMillis /
//   mapMediaList / mapProtoThread / 表情工具
//
// 设计约束：
//   - 只 import Foundation。输入 [String: Any] 是各解码器直接构造的 wire 字典
//     （生成类型字段 → 行字典/标量），输出 [String: Any] / [[String: Any]]；不依赖 SwiftProtobuf。
//   - 输出为 plist/JSON 可序列化形状：wire 上的 null/缺省用 NSNull 或「键缺席」
//     表达，调用方按无值读取。
//   - helper 层统一 wire 取值的类型抖动（同一语义字段不同端点可能给
//     字符串 "12" / 数字 12 / NSNumber(true)）：firstNonNil / firstTruthyValue /
//     stringValue / numberValue / isNumericOne 等。新代码优先用强类型解码，
//     不要继续扩散这一层。
//
// 畸形输入的处理（正常 wire 数据不会遇到，均在此登记）：
//   1. mapMediaList/mapProtoThread 对数组里的 null/非对象元素选择跳过，不让整页
//      失败（兜底 = 该元素未映射）。
//   2. numberFromString 不支持 "0b101" 二进制字面量（wire 数据不会出现）。
//   3. 输入无法区分「键缺席」与「值为 null」，二者一律按无值处理。
//   4. 表情名走 Dictionary 精确查找：只认 50 个真实表情名，不做特殊键匹配。
//   5. author 为非空数组时丢弃 userList 回退 —— 仅异常数据下可见；proto3
//      message 字段不会解码成数组。

import Foundation

/// 统一的服务端错误（code + 面向用户的中文 message）。
/// ⚠️ 必须实现 LocalizedError：调用方普遍按 `(error as? LocalizedError)?.errorDescription`
/// 取文案；只 conforms to Error 时 message 拿不出来、界面只剩兜底文案
///（2026-09-19 用户报"收藏失败"查不到真因就是这个）。
public struct TiebaViewModelError: Error, LocalizedError, Equatable {
  /// 服务端错误码：error.error_code 优先，其次顶层 error_code/errno/err_code。
  public let code: Double
  public let message: String

  public var errorDescription: String? { message }
}

/// proto → view-model 纯映射层。所有函数无状态、无 IO、只依赖 Foundation。
public enum TiebaViewModelMapper {

  // MARK: - 时间戳

  /// 秒级 → 毫秒；已是毫秒（>= 1e11）原样；0/NaN/Infinity → 0。
  public static func toMillis(_ v: Double) -> Double {
    if v == 0 || v.isNaN || v.isInfinite { return 0 }
    return v >= 100_000_000_000 ? v : v * 1000
  }

  // MARK: - @提及段（PbContent.type == 4）

  /// 服务端 type=4 段的 text **自带** "@" 前缀（线上实测：type=4 的 text = "@无字教科书："，
  /// 与同协议客户端 protos/Extensions.kt 的「4 -> append(it.text)」同口径），
  /// 客户端只在缺失时补一个 —— 两边都补就是「@@」。
  static func atDisplayText(_ raw: String) -> String {
    raw.hasPrefix("@") ? raw : "@" + raw
  }

  // MARK: - 响应错误检查

  /// 非零 error_code 或非法 code 时抛 TiebaViewModelError。
  /// 只负责判定与文案生成；NOT_LOGIN 的登出副作用由 Networking 调用方负责，
  /// 保持认证状态变更在单一出处。
  public static func assertProtoSuccess(_ decoded: Any?) throws {
    if let error = getTiebaError(decoded) { throw error }
  }

  static func getTiebaError(_ data: Any?) -> TiebaViewModelError? {
    // 空值/非字典：没有错误体，直接视为成功。
    guard isTruthy(data), let obj = dict(data) else { return nil }

    let protoError = dict(obj["error"])
    let protoErrorCode = firstNonNil(protoError?["error_code"], protoError?["errorCode"])
    let rawErrorCode = firstNonNil(obj["error_code"], obj["errno"], obj["err_code"])
    let errorCode = numberValue(firstNonNil(protoErrorCode, rawErrorCode, 0))
    if errorCode != 0 {
      let protoErrorMsg = firstNonNil(protoError?["error_msg"], protoError?["errorMsg"])
      // 文案优先级：error_msg → error（仅字符串）→ msg → proto error 的 error_msg。
      let errorMsg = firstNonNil(obj["error_msg"], obj["error"] as? String, obj["msg"], protoErrorMsg)
      let message = errorMsg.map { stringValue($0) } ?? "API error: \(numberText(errorCode))"
      return TiebaViewModelError(code: errorCode, message: message)
    }

    // 顶层 code 存在时：0/1 视为成功，其余视为业务错误。
    if let rawCode = obj["code"], !isAbsentOrNull(rawCode) {
      let code = numberValue(rawCode)
      if code != 0 && code != 1 {
        let msg = firstNonNil(obj["message"], obj["msg"])
        let message = msg.map { stringValue($0) } ?? "API returned code: \(numberText(code))"
        return TiebaViewModelError(code: code, message: message)
      }
    }
    return nil
  }

  // MARK: - 广告判定

  /// `ala_info`（ThreadInfo 字段 113）在 wire 上存在（非 null）即广告/直播卡。
  public static func isAdThread(_ raw: Any?) -> Bool {
    guard isTruthy(raw), let rd = dict(raw) else { return false }
    return !isAbsentOrNull(firstNonNil(rd["alaInfo"], rd["ala_info"]))
  }

  /// 已映射 ThreadInfo 的广告判定：带 isAd 标记直接命中，否则按原始键回退。
  /// isAd 只认真正的布尔 true（数字 1 不算广告标记）。
  public static func isAdThreadInfo(_ t: Any?) -> Bool {
    guard isTruthy(t), let td = dict(t) else { return false }
    if let n = td["isAd"] as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID(), n.boolValue {
      return true
    }
    return isAdThread(t)
  }

  // MARK: - 媒体列表

  public static func mapMediaList(_ raw: Any?) -> [[String: Any]] {
    // 取 media / media_list 里第一个数组；都没有时 raw 本身是数组则用 raw。
    var list: [Any] = []
    if let rd = dict(raw) {
      // 空数组也算命中：media 存在但为空时不再回退 media_list。
      if let media = rd["media"] as? [Any] {
        list = media
      } else if let mediaList = rd["media_list"] as? [Any] {
        list = mediaList
      }
    } else if let arr = raw as? [Any] {
      list = arr
    }
    // raw 是字典但两个键都不是数组时结果为空列表（字典本身不是数组，不回退）。

    var result: [[String: Any]] = []
    for item in list {
      // 非对象元素跳过，不让整页失败。
      guard let m = dict(item) else { continue }

      let mediaType = stringValue(firstNonNil(m["type"], ""))
      // 只有显式视频类型/字段才算视频（数字 type 1/2/3 是图片类型）。
      let isVideo = mediaType == "video"
        || isTruthy(firstNonNil(m["vsrc"], m["video_src"], m["videoSrc"], m["video"]))

      let src = toHttpsImgUrl(stringValue(firstNonNil(
        m["bigPic"], m["big_pic"], m["bigSrc"], m["big_src"],
        m["srcPic"], m["src_pic"], m["src"],
        m["originPic"], m["origin_pic"], m["originSrc"], m["origin_src"], ""
      )))
      if src.isEmpty { continue }

      let smallRaw = stringValue(firstNonNil(m["srcPic"], m["src_pic"], ""))

      var out: [String: Any] = [:]
      out["type"] = isVideo ? "video" : "image"
      out["src"] = src

      // originSrc: 原图档（查看原图/保存）。GIF 无元数据标记（判定/播放走
      // TiebaNuke 的字节嗅探三档），这里不再做 .gif 后缀猜测链。
      let originSrc = toHttpsImgUrl(stringValue(firstNonNil(
        m["originPic"], m["origin_pic"], m["originSrc"], m["origin_src"], m["bigPic"], m["big_pic"], ""
      )))
      if !originSrc.isEmpty { out["originSrc"] = originSrc }

      // smallSrc 仅在存在且不同于 bigPic 时输出。
      let bigPicRaw = stringValue(firstNonNil(m["bigPic"], m["big_pic"], ""))
      if !smallRaw.isEmpty && smallRaw != bigPicRaw {
        let small = toHttpsImgUrl(smallRaw)
        if !small.isEmpty { out["smallSrc"] = small }
      }

      // poster：显式海报优先，视频缺省时用视频源地址。
      let posterRaw = stringValue(firstNonNil(m["poster"], m["video_poster"], m["videoPoster"], ""))
      let poster = toHttpsImgUrl(posterRaw)
      if !poster.isEmpty {
        out["poster"] = poster
      } else if isVideo {
        out["poster"] = src
      }

      let width = numberValue(firstNonNil(m["width"], 0))
      let height = numberValue(firstNonNil(m["height"], 0))
      out["width"] = optionalNumber((width == 0 || width.isNaN) ? 300 : width)
      out["height"] = optionalNumber((height == 0 || height.isNaN) ? 300 : height)
      out["isLongPic"] = isNumericOne(firstNonNil(m["isLongPic"], m["is_long_pic"]))
      out["showOriginalBtn"] = isNumericOne(firstNonNil(m["showOriginalBtn"], m["show_original_btn"]))
      if let duration = m["duration"], !isAbsentOrNull(duration) {
        out["duration"] = optionalNumber(numberValue(duration))
      }
      result.append(out)
    }
    return result
  }

  // MARK: - 帖子

  /// 单个 thread 原始对象 → UI 可直接消费的 ThreadInfo 字典。
  /// forum/userList/forumName 是调用方已知的上下文（吧信息、本页用户列表）。
  /// prebuiltUserMap：批量映射（一页 N 条线程共享同一份 userList）时由调用方
  /// 建一次传入——每线程重建同一张哈希表是 O(线程数×用户数) 的纯重复（90 线
  /// 翻页 ≈ 4500 次无效字典插入）。
  public static func mapProtoThread(
    _ raw: Any?,
    forum: Any? = nil,
    userList: Any? = nil,
    forumName: Any? = nil,
    prebuiltUserMap: [String: [String: Any]]? = nil
  ) -> [String: Any] {
    // 空值/0/false 等无意义输入直接返回空字典。
    guard isTruthy(raw) else { return [:] }
    // 非对象值没有可读字段，一律按空字典处理（走默认值）。
    let rd = dict(raw) ?? [:]

    let userMap = prebuiltUserMap
      ?? buildUserMap(userList, keyOf: { u in firstNonNil(u["id"], u["uid"], u["user_id"]) })
    // raw.author 只解析一次：authorId 与 author 复用同一个字典。
    // raw.author 可能是"存在但为空对象 {}"（proto3 解码产物）：有键才用内嵌。
    let rawAuthor = nonEmptyDict(rd["author"])
    let authorId = stringValue(firstNonNil(rd["authorId"], rd["author_id"], rawAuthor?["id"], ""))
    let author = rawAuthor ?? userMap[authorId] ?? [:]
    let forumDict = dict(forum) ?? [:]
    let forumInfo = dict(firstNonNil(rd["forumInfo"], rd["forum_info"]))
    let resolvedForumName = firstNonNil(
      forumName,
      rd["forumName"], rd["forum_name"],
      forumInfo?["name"],
      forumDict["name"],
      ""
    )!

    let abstractRaw = firstNonNil(rd["_abstract"], rd["abstract"])
    let abstract: String
    if let arr = abstractRaw as? [Any] {
      abstract = arr.map { element -> String in
        if let s = element as? String { return s }
        if let ed = dict(element) { return stringValue(firstNonNil(ed["text"], ed["txt"], ed["content"], "")) }
        return ""
      }.joined()
    } else {
      abstract = stringValue(firstNonNil(abstractRaw, ""))
    }

    let originRaw = firstNonNil(rd["originThreadInfo"], rd["origin_thread_info"])
    let mediaList = mapMediaList(rd)

    var out: [String: Any] = [:]
    out["id"] = stringValue(firstNonNil(rd["id"], rd["threadId"], rd["thread_id"], ""))
    // rd 已是 [String: Any]，直接按 ala_info 判定，无需再走 isAdThread。
    out["isAd"] = isAbsentOrNull(firstNonNil(rd["alaInfo"], rd["ala_info"])) == false
    // ⚠️ **不能拿 id 兜 threadId**：回复类推荐卡的 id(1) 是**回复 pid**、threadId(2) 才是帖子本体
    //（见下面 postId 的注释）。若这里兜 rd["id"]，"回复卡没有 threadId 字段"时
    // threadId 被填成 pid → 点卡导航按 pid 请求帖子 → 服务端回"帖子不存在"→ 界面显示
    // "帖子已被删除"（用户实证）。宁可留空（导航侧会拒绝），也不能填成**另一个对象的 id**。
    out["threadId"] = stringValue(firstNonNil(rd["threadId"], rd["thread_id"], ""))
    out["firstPostId"] = stringValue(firstNonNil(rd["firstPostId"], rd["first_post_id"], ""))
    // 被推荐的那条回复（"回复了xxx"类卡片）：ThreadInfo.post_id(52) = 回复 pid。
    // 这类卡上 id(1) 不是帖子 id、threadId(2) 才是 —— 导航用 threadId + 这个 pid。
    out["postId"] = stringValue(firstNonNil(rd["postId"], rd["post_id"], ""))
    // 帖子/回复已被删除标记（ThreadInfo.is_deleted(181)）。推荐流会把原帖已删的
    // 卡片继续下发，点进去只剩「帖子已被删除」（issue #14）；feed 过滤要这两个标记。
    out["isDeleted"] = numberValue(firstNonNil(rd["isDeleted"], rd["is_deleted"], 0)) != 0
    out["title"] = firstNonNil(rd["title"], "")!
    out["forumId"] = stringValue(firstNonNil(rd["forumId"], rd["forum_id"], rd["fid"], forumInfo?["id"], forumDict["id"], ""))
    out["forumName"] = firstTruthyValue(resolvedForumName, rd["fname"], "")!
    out["forumAvatar"] = firstNonNil(forumInfo?["avatar"], forumDict["avatar"], rd["forumAvatar"], rd["forum_avatar"], "")!
    out["authorId"] = authorId
    out["authorName"] = firstNonNil(author["name"], author["userName"], author["user_name"], "")!
    out["authorNameShow"] = firstNonNil(author["nameShow"], author["name_show"], author["showNickname"], author["show_nickname"], author["name"], "")!
    out["authorPortrait"] = firstNonNil(author["portrait"], "")!
    out["authorLevelId"] = optionalNumber(numberValue(firstNonNil(author["levelId"], author["level_id"], 0)))
    // authorIP 多源兜底（author.location.addr / 顶层 ip 键 / userMap 项同含 ip）。
    out["authorIP"] = firstNonNil(
      rd["ipLocation"], rd["ip_location"],
      author["ipLocation"], author["ip_location"],
      author["ipAddress"], author["ip_address"],
      dict(author["location"])?["addr"],
      author["ip"],
      ""
    )!
    out["replyNum"] = optionalNumber(numberValue(firstNonNil(rd["replyNum"], rd["reply_num"], 0)))
    out["viewNum"] = optionalNumber(numberValue(firstNonNil(rd["viewNum"], rd["view_num"], 0)))
    out["lastTime"] = optionalNumber(toMillis(numberValue(firstNonNil(rd["lastTimeInt"], rd["last_time_int"], rd["lastTime"], rd["last_time"], 0))))
    out["createTime"] = optionalNumber(toMillis(numberValue(firstNonNil(rd["createTime"], rd["create_time"], 0))))
    out["isTop"] = isNumericOne(firstNonNil(rd["isTop"], rd["is_top"], 0))
    out["isGood"] = isNumericOne(firstNonNil(rd["isGood"], rd["is_good"], 0))
    out["isVideo"] = isNumericOne(firstNonNil(rd["isVideo"], rd["is_video"], 0))
      || isTruthy(rd["videoInfo"]) || isTruthy(rd["video_info"])
      || mediaList.contains { ($0["type"] as? String) == "video" }
    out["mediaList"] = mediaList
    out["abstract"] = abstract
    // agree 子对象只解析一次，参与两组字段兜底。
    let agree = dict(rd["agree"])
    out["zanNum"] = optionalNumber(numberValue(firstNonNil(
      rd["agreeNum"], rd["agree_num"],
      agree?["agreeNum"], agree?["agree_num"],
      0
    )))
    out["shareNum"] = optionalNumber(numberValue(firstNonNil(rd["shareNum"], rd["share_num"], 0)))
    out["hasAgree"] = isNumericOne(firstNonNil(
      agree?["hasAgree"], agree?["has_agree"],
      rd["hasAgree"], rd["has_agree"], 0
    ))
    out["isShareThread"] = isNumericOne(firstNonNil(rd["isShareThread"], rd["is_share_thread"], 0))
    if isTruthy(originRaw) {
      let od = dict(originRaw) ?? [:]
      out["originThreadInfo"] = [
        "title": firstNonNil(od["title"], "")!,
        "content": firstNonNil(od["content"], "")!,
        "forumName": firstNonNil(od["fname"], od["forumName"], "")!,
        // 原帖 thread id（proto tid）：引用卡点击跳原帖用；服务端不回就空串。
        "threadId": firstNonNil(od["tid"], od["threadId"], od["thread_id"], "")!,
        // 被引用的原帖是否已删（OriginThreadInfo.is_deleted(9)）。
        "isDeleted": numberValue(firstNonNil(od["isDeleted"], od["is_deleted"], 0)) != 0,
        "media": mapMediaList(originRaw),
      ] as [String: Any]
    }
    return out
  }

  // MARK: - wire 字典取值 helpers（内部）

  /// 无值判定：nil 与 NSNull 同义（wire 上 null 与键缺席共用这一表示）。
  static func isAbsentOrNull(_ v: Any?) -> Bool {
    guard let v else { return true }
    return v is NSNull
  }

  /// 返回首个非空值（nil/NSNull 视为空），可按优先级给多个兜底来源。
  static func firstNonNil(_ values: Any?...) -> Any? {
    for value in values where !isAbsentOrNull(value) { return value }
    return nil
  }

  /// 取首个真值（见 isTruthy）；全为假值时返回最后一个操作数（可能是 ""/0，不会是 nil）。
  static func firstTruthyValue(_ values: Any?...) -> Any? {
    var last: Any?
    for value in values {
      last = value
      if isTruthy(value) { return value }
    }
    return last
  }

  /// 真值判定：nil/NSNull/""/0/NaN/false → false，其余 → true。
  static func isTruthy(_ v: Any?) -> Bool {
    guard let v, !(v is NSNull) else { return false }
    if let n = v as? NSNumber {
      if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue }
      let d = n.doubleValue
      return d != 0 && !d.isNaN
    }
    if let s = v as? String { return !s.isEmpty }
    return true
  }

  /// 数值严格等于 1：布尔 true 不算，字符串 "1" 也不算。
  static func isNumericOne(_ v: Any?) -> Bool {
    guard let v, !(v is NSNull), let n = v as? NSNumber else { return false }
    if CFGetTypeID(n) == CFBooleanGetTypeID() { return false }
    return n.doubleValue == 1
  }

  /// 字符串化 wire 值：nil/NSNull → ""，数组逗号连接，字典固定 "[object Object]"。
  static func stringValue(_ v: Any?) -> String {
    guard let v, !(v is NSNull) else { return "" }
    if let s = v as? String { return s }
    if let n = v as? NSNumber {
      if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
      // 整型 NSNumber 转 Int64 保精度；浮点交给 numberText 的格式化规则。
      let d = n.doubleValue
      if !d.isNaN && !d.isInfinite && d == d.rounded() && abs(d) < 9_007_199_254_740_992 {
        return String(Int64(d))
      }
      return numberText(d)
    }
    if let a = v as? [Any] {
      // 数组按逗号拼接（[1,2] → "1,2"），嵌套数组递归展开，nil/NSNull → ""。
      return a.map { element -> String in
        if let nested = element as? [Any] { return stringValue(nested) }
        return stringValue(element)
      }.joined(separator: ",")
    }
    if v is [String: Any] { return "[object Object]" }
    return String(describing: v)
  }

  /// 数值化：nil/NSNull → 0，布尔 → 0/1，字符串按 numberFromString，其余 NaN。
  static func numberValue(_ v: Any?) -> Double {
    guard let v, !(v is NSNull) else { return 0 }
    if let n = v as? NSNumber { return n.doubleValue }
    if let s = v as? String { return numberFromString(s) }
    if let a = v as? [Any] {
      if a.isEmpty { return 0 }
      if a.count == 1 { return numberValue(a[0]) }
      return .nan
    }
    return .nan
  }

  /// 解析数值字符串：trim 后空串为 0，支持 Infinity / 0x 十六进制 / 十进制。
  static func numberFromString(_ raw: String) -> Double {
    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.isEmpty { return 0 }
    if s == "Infinity" || s == "+Infinity" { return .infinity }
    if s == "-Infinity" { return -.infinity }
    var body = Substring(s)
    var sign = 1.0
    if body.hasPrefix("+") { body = body.dropFirst() }
    else if body.hasPrefix("-") { sign = -1; body = body.dropFirst() }
    if body.hasPrefix("0x") || body.hasPrefix("0X") {
      let hex = String(body.dropFirst(2))
      if !hex.isEmpty, let v = UInt64(hex, radix: 16) { return sign * Double(v) }
      return .nan
    }
    return Double(s) ?? .nan
  }

  /// Double → String：最短往返，整数不带 ".0"，NaN/Infinity 用字面量。
  static func numberText(_ d: Double) -> String {
    if d.isNaN { return "NaN" }
    if d.isInfinite { return d > 0 ? "Infinity" : "-Infinity" }
    if d == 0 { return "0" }
    if d == d.rounded() && abs(d) < 1e15 { return String(Int64(d)) }
    return String(d)
  }

  /// NaN/Infinity 不可序列化，统一写 NSNull（调用方按「无值」读取）。
  static func optionalNumber(_ d: Double) -> Any {
    if d.isNaN || d.isInfinite { return NSNull() }
    return NSNumber(value: d)
  }

  /// 字典化：[String: Any] 原样返回（nil/NSNull → nil），键缺席由 Optional 表达。
  static func dict(_ v: Any?) -> [String: Any]? {
    guard let v, !(v is NSNull) else { return nil }
    return v as? [String: Any]
  }

  /// 非空字典：nil/NSNull/非字典/空字段返回 nil。
  static func nonEmptyDict(_ v: Any?) -> [String: Any]? {
    guard let d = dict(v), !d.isEmpty else { return nil }
    return d
  }

  /// 由用户列表建 id → 用户字典的索引：keyOf 为空串的条目不收录，重复键后者覆盖。
  static func buildUserMap(_ userList: Any?, keyOf: ([String: Any]) -> Any?) -> [String: [String: Any]] {
    var map: [String: [String: Any]] = [:]
    guard let list = userList as? [Any] else { return map }
    for element in list {
      guard let u = dict(element) else { continue }
      let uid = stringValue(firstNonNil(keyOf(u), ""))
      if !uid.isEmpty { map[uid] = u }
    }
    return map
  }

  /// 图片 URL 归一：http:// 与协议相对 // → https（scheme 大小写不敏感）；
  /// 显式非 http(s) scheme（data:/javascript:/file: 等）一律丢弃，避免服务端数据
  /// 把图片/媒体加载器导到非网络协议或本地文件。
  static func toHttpsImgUrl(_ url: String) -> String {
    let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    var value = trimmed
    if value.lowercased().hasPrefix("https://") {
      value = "https://" + value.dropFirst("https://".count)
    } else if value.lowercased().hasPrefix("http://") {
      value = "https://" + value.dropFirst("http://".count)
    } else if value.hasPrefix("//") {
      value = "https:" + value
    }
    if let colon = value.firstIndex(of: ":") {
      let prefix = value[..<colon]
      if !prefix.contains("/") && !prefix.contains("?") && !prefix.contains("#") {
        guard prefix.lowercased() == "https" else { return "" }
      }
    }
    return value
  }

  // MARK: - 表情

  static let emoticonNameMap: [String: Int] = [
    "呵呵": 1, "哈哈": 2, "吐舌": 3, "啊": 4, "酷": 5, "怒": 6,
    "开心": 7, "汗": 8, "泪": 9, "黑线": 10, "鄙视": 11, "不高兴": 12,
    "真棒": 13, "钱": 14, "疑问": 15, "阴险": 16, "吐": 17, "咦": 18,
    "委屈": 19, "花心": 20, "呼~": 21, "笑眼": 22, "笑脸": 22, "冷": 23, "太开心": 24,
    "滑稽": 25, "勉强": 26, "狂汗": 27, "乖": 28, "睡觉": 29, "惊哭": 30,
    "生气": 31, "惊讶": 32, "喷": 33, "爱心": 34, "心碎": 35, "玫瑰": 36,
    "礼物": 37, "彩虹": 38, "星星月亮": 39, "太阳": 40, "钱币": 41,
    "灯泡": 42, "茶杯": 43, "蛋糕": 44, "音乐": 45, "haha": 46,
    "胜利": 47, "大拇指": 48, "弱": 49, "OK": 50,
  ]

  static func emoticonNumber(named name: String) -> Int? {
    emoticonNameMap[name]
  }

  /// text 形如 "image_emoticon{N}" 时返回 N，否则 nil。
  static func imageEmoticonNumber(_ text: String) -> Int? {
    let prefix = "image_emoticon"
    guard text.hasPrefix(prefix) else { return nil }
    let digits = String(text.dropFirst(prefix.count))
    guard !digits.isEmpty, digits.allSatisfy({ $0.isNumber && $0.isASCII }) else { return nil }
    return Int(digits)
  }

  static func buildEmoticonSrc(_ num: Int) -> String {
    "https://tb1.bdstatic.com/tb/editor/images/client/image_emoticon\(num).png"
  }
}
