import Foundation
import SwiftProtobuf
#if DEBUG
import os
private let tiebaProtoPerfLog = Logger(subsystem: "com.tiebalite.app", category: "proto-perf")
private let tiebaProtoSignposter = OSSignposter(subsystem: "com.tiebalite.app", category: "proto-perf")
#endif

/// SwiftProtobuf 完全替换层（2026-08-29）：
/// - wire 解码全部走 protoc 生成的强类型代码（tbclient 权威 schema，
///   src/services/api/protos_src），手写 wire 解码器与白名单投影器已删除——
///   "投影剥字段"（alaInfo/forumLoc）这类结构性 bug 不复存在。
/// - int64 输出保真：proto3 JSON 会把 int64 发成字符串，这里用
///   proto-descriptors.json 描述符做类型驱动归一化，输出与旧解码器
///   逐形状一致（数字），映射层零改动。（enum 归一化已随死分支删除，见下。）
/// - 2026-09-13：encodeJSON/renameKeysIn（JSON → wire，含键名规整）删除——全仓
///   0 调用方，请求方向一律用生成类型直接构造。
/// 跨 actor 移交 proto 解码结果的显式所有权容器。
///
/// [String: Any] 不是 Sendable，但这里的所有权契约很窄：字典只在 detached
/// 闭包里创建、返回后不再被解码器访问并由调用方独占消费；不把字典再丢回
/// 其他并发任务写。用 @unchecked 明确承接这一条，而不是把整个模型都标成
/// unchecked Sendable。
struct TiebaDecodedProtoObject: @unchecked Sendable {
  let value: [String: Any]

  init(value: [String: Any]) {
    self.value = value
  }
}

enum TiebaSwiftProto {
  /// wire bytes → proto3 JSON bytes
  private typealias DecodeJSON = (Data) throws -> Data

  private static func entry<T: SwiftProtobuf.Message>(_ type: T.Type) -> DecodeJSON {
    { data in try type.init(serializedData: data).jsonUTF8Bytes() }
  }

  /// messagePath（与 JS protoClient responseType 完全一致）→ 生成类型入口。
  ///
  /// nonisolated(unsafe)：字典类型（entry 闭包）不是 Sendable，但本表是**静态
  /// 初始化时构建一次、之后只读**——decode 一处查表，没有任何写入路径（本文件
  /// 也无 extension 扩容入口）。表内闭包全部由 entry(_:) 生成、无捕获（只包
  /// type.init），每次调用只操作各自的局部变量，跨线程并发调用安全。以后若要
  /// "运行时注册新 messagePath"，必须给本表加锁或换成 OSAllocatedUnfairLock
  /// 保护的容器，不能继续依赖这条注释。
  nonisolated(unsafe) private static let entries: [String: DecodeJSON] = [
    "tieba.frsPage.FrsPageRequest": entry(Tieba_FrsPage_FrsPageRequest.self),
    "tieba.frsPage.FrsPageResponse": entry(Tieba_FrsPage_FrsPageResponse.self),
    "tieba.pbPage.PbPageRequest": entry(Tieba_PbPage_PbPageRequest.self),
    "tieba.pbPage.PbPageResponse": entry(Tieba_PbPage_PbPageResponse.self),
    "tieba.pbFloor.PbFloorRequest": entry(Tieba_PbFloor_PbFloorRequest.self),
    "tieba.pbFloor.PbFloorResponse": entry(Tieba_PbFloor_PbFloorResponse.self),
    "tieba.profile.ProfileRequest": entry(Tieba_Profile_ProfileRequest.self),
    "tieba.profile.ProfileResponse": entry(Tieba_Profile_ProfileResponse.self),
    // ⚠️ personalized 包段与消息名重复，生成器折叠为 Tieba_PersonalizedRequest/Response
    "tieba.personalized.PersonalizedRequest": entry(Tieba_PersonalizedRequest.self),
    "tieba.personalized.PersonalizedResponse": entry(Tieba_PersonalizedResponse.self),
    "tieba.userLike.UserLikeRequest": entry(Tieba_UserLike_UserLikeRequest.self),
    "tieba.userLike.UserLikeResponse": entry(Tieba_UserLike_UserLikeResponse.self),
    "tieba.userPost.UserPostRequest": entry(Tieba_UserPost_UserPostRequest.self),
    "tieba.userPost.UserPostResponse": entry(Tieba_UserPost_UserPostResponse.self),
    "tieba.searchSug.SearchSugRequest": entry(Tieba_SearchSug_SearchSugRequest.self),
    "tieba.searchSug.SearchSugResponse": entry(Tieba_SearchSug_SearchSugResponse.self),
    "tieba.getBawuInfo.GetBawuInfoRequest": entry(Tieba_GetBawuInfo_GetBawuInfoRequest.self),
    "tieba.getBawuInfo.GetBawuInfoResponse": entry(Tieba_GetBawuInfo_GetBawuInfoResponse.self),
    "tieba.getMemberInfo.GetMemberInfoRequest": entry(Tieba_GetMemberInfo_GetMemberInfoRequest.self),
    "tieba.getMemberInfo.GetMemberInfoResponse": entry(Tieba_GetMemberInfo_GetMemberInfoResponse.self),
    "tieba.forumRuleDetail.ForumRuleDetailRequest": entry(Tieba_ForumRuleDetail_ForumRuleDetailRequest.self),
    "tieba.forumRuleDetail.ForumRuleDetailResponse": entry(Tieba_ForumRuleDetail_ForumRuleDetailResponse.self),
    "tieba.generalTabList.GeneralTabListRequest": entry(Tieba_GeneralTabList_GeneralTabListRequest.self),
    "tieba.generalTabList.GeneralTabListResponse": entry(Tieba_GeneralTabList_GeneralTabListResponse.self),
    "tieba.getDislikeList.GetDislikeListRequest": entry(Tieba_GetDislikeList_GetDislikeListRequest.self),
    "tieba.getDislikeList.GetDislikeListResponse": entry(Tieba_GetDislikeList_GetDislikeListResponse.self),
    "tieba.getForumDetail.GetForumDetailRequest": entry(Tieba_GetForumDetail_GetForumDetailRequest.self),
    "tieba.getForumDetail.GetForumDetailResponse": entry(Tieba_GetForumDetail_GetForumDetailResponse.self),
    "tieba.getUserInfo.GetUserInfoRequest": entry(Tieba_GetUserInfo_GetUserInfoRequest.self),
    "tieba.getUserInfo.GetUserInfoResponse": entry(Tieba_GetUserInfo_GetUserInfoResponse.self),
    "tieba.hotThreadList.HotThreadListRequest": entry(Tieba_HotThreadList_HotThreadListRequest.self),
    "tieba.hotThreadList.HotThreadListResponse": entry(Tieba_HotThreadList_HotThreadListResponse.self),
    "tieba.topicList.TopicListRequest": entry(Tieba_TopicList_TopicListRequest.self),
    "tieba.topicList.TopicListResponse": entry(Tieba_TopicList_TopicListResponse.self),
  ]

  /// 后台执行 wire 解码 + JSON 归一化，避免调用方恰好位于 MainActor 时
  /// 把 protobuf 解析压在滚动/布局线程上。返回值的所有权契约见
  /// TiebaDecodedProtoObject；重活完全在 detached task 内完成。
  static func decodeOffMainThread(
    messagePath: String,
    bytes: Data
  ) async throws -> TiebaDecodedProtoObject {
    try await Task.detached(priority: .userInitiated) {
      TiebaDecodedProtoObject(value: try decode(messagePath: messagePath, bytes: bytes))
    }.value
  }

  /// wire bytes → 归一化后的字典（int64→Number、enum 名→值，对齐旧解码器输出形状）
  static func decode(messagePath: String, bytes: Data) throws -> [String: Any] {
#if DEBUG
    let started = DispatchTime.now().uptimeNanoseconds
    let signpostID = tiebaProtoSignposter.makeSignpostID()
    let interval = tiebaProtoSignposter.beginInterval("TiebaProtoDecode", id: signpostID)
    defer {
      tiebaProtoSignposter.endInterval("TiebaProtoDecode", interval)
      let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
      if elapsedMs >= 80 {
        tiebaProtoPerfLog.debug(
          "slow proto decode path=\(messagePath, privacy: .public) ms=\(elapsedMs, privacy: .public)"
        )
      }
    }
#endif
    guard let decode = entries[messagePath] else {
      throw TiebaProtoError.messageNotFound(messagePath)
    }
    let json = try decode(bytes)
    let obj = try JSONSerialization.jsonObject(with: json)
    return try normalize(obj, messagePath: messagePath) as? [String: Any] ?? [:]
  }

  // ── 描述符驱动归一化 ──
  // SwiftProtobuf 的 proto3 JSON：int64/uint64 → 字符串、enum → 值名、默认值字段省略；
  // 映射层要的是应用侧形状（数字、enum 数值），按描述符逐字段还原。

  private static let scalar64: Set<String> = [
    "int64", "uint64", "sint64", "fixed64", "sfixed64",
  ]
  private static let scalars: Set<String> = [
    "double", "float", "int32", "uint32", "sint32", "fixed32", "sfixed32",
    "bool", "string", "bytes",
  ]

  private static func normalize(_ value: Any, messagePath: String) throws -> Any {
    // 热路径：先走非抛出查表，未命中再构造错误（schema 漂移才发生）。
    guard let message = TiebaProtoRegistry.shared.messageIfPresent(path: messagePath) else {
      throw TiebaProtoError.messageNotFound(messagePath)
    }
    return normalizeObject(value, message: message)
  }

  private static func normalizeObject(_ obj: Any, message: TiebaProtoMessage) -> Any {
    guard let dict = obj as? [String: Any] else { return obj }
    var out: [String: Any] = [:]
    for (key, value) in dict {
      // SwiftProtobuf JSON 键 = ToJsonName 规则（"_client_type" → "ClientType"、
      // "_abstract" → "Abstract"），可能与 protos.json name 不一致。注册表已把
      // name / protoName / JSON 键按旧优先级预合并成一张表（fieldByAnyName），
      // 这里一次查找即可（旧实现三次可选链是每条消息逐字段的热点开销）。
      let field = message.fieldByAnyName[key]
      guard let field else {
        // 描述符外字段（生成的 JSON 不会产生，防御性透传）
        out[key] = value
        continue
      }
      if field.repeated, let array = value as? [Any] {
        out[field.name] = array.map { normalizeSingle($0, field: field, containingPath: message.path) }
      } else {
        out[field.name] = normalizeSingle(value, field: field, containingPath: message.path)
      }
    }
    return out
  }

  private static func normalizeSingle(_ value: Any, field: TiebaProtoField, containingPath: String) -> Any {
    if scalar64.contains(field.type) {
      if let s = value as? String, let v = Int64(s) {
        return NSNumber(value: v)
      }
      return value
    }
    if scalars.contains(field.type) {
      return value
    }
    // enum 分支已删除：本仓 schema（proto-descriptors.json）无任何 enum 节点、
    // 生成代码无 SwiftProtobuf.Enum → SwiftProtobuf JSON 永远不会输出枚举值名。
    // message：递归
    if let dict = value as? [String: Any],
       let msg = try? TiebaProtoRegistry.shared.resolveMessage(typeName: field.type, currentPath: containingPath) {
      return normalizeObject(dict, message: msg)
    }
    return value
  }
}
