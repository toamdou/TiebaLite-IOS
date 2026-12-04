// TiebaProfileAPI 的行字典构造（自 TiebaProfileAPI.swift 按职责拆出，行为不变）。
// 只搬方法：postRow/mapperInput/mediaRows/favoriteRow 与行偏好键；
// 跨文件调用（posts/favorites）需要的 private static 提升为 internal。

import Foundation
import SwiftProtobuf

extension TiebaProfileAPI {
  /// 单条用户内容 → 信息流行字典。直读生成类型（不再走 jsonUTF8Data →
  /// JSONSerialization → mapper 按 JSON 键猜字段）；行 shape 仍由 mapProtoThread
  /// 产出，与信息流/话题页同一份映射。
  static func postRow(
    _ raw: Tieba_PostInfoList,
    uid: String,
    detail: TiebaProfileDetail?
  ) -> [String: Any]? {
    let threadRaw = raw.threadID == 0 ? raw.postID : raw.threadID
    guard threadRaw != 0 else { return nil }
    var row = TiebaViewModelMapper.mapProtoThread(mapperInput(raw))
    guard !row.isEmpty else { return nil }
    // 行 key 与跳转都用 threadId（回复行共享同一主题帖；postId 只作首楼锚点）。
    row["id"] = String(threadRaw)
    row["threadId"] = String(threadRaw)
    row["firstPostId"] = String(raw.postID)
    if TiebaSimpleRowParser.nonEmpty(row["title"]) == nil {
      row["title"] = raw.content.flatMap { $0.postContent }.map(\.text).joined()
    }
    row["authorId"] = raw.userID != 0 ? String(raw.userID) : uid
    row["authorName"] = raw.userName.isEmpty ? (detail?.name ?? "") : raw.userName
    row["authorNameShow"] = raw.nameShow.isEmpty
      ? (raw.userName.isEmpty ? (detail?.displayName ?? "") : raw.userName)
      : raw.nameShow
    row["authorPortrait"] = raw.userPortrait.isEmpty
      ? (detail?.portrait ?? "")
      : raw.userPortrait
    row["authorIP"] = raw.ip
    return row
  }

  /// Tieba_PostInfoList → mapProtoThread 的输入字典。键取生成类型字段，
  /// 不再经过 proto3 JSON 往返（省一次序列化 + 键名反查）。
  static func mapperInput(_ raw: Tieba_PostInfoList) -> [String: Any] {
    var input: [String: Any] = [
      "id": String(raw.threadID != 0 ? raw.threadID : raw.postID),
      "threadId": String(raw.threadID),
      "firstPostId": String(raw.postID),
      "title": raw.title,
      "forumId": raw.forumID == 0 ? "" : String(raw.forumID),
      "forumName": raw.forumName,
      "replyNum": Int(raw.replyNum),
      "createTime": Int(raw.createTime),
      "abstract": raw.abstract,
      "media": mediaRows(raw.media),
    ]
    var author: [String: Any] = [
      "name": raw.userName,
      "portrait": raw.userPortrait,
      "ip": raw.ip,
    ]
    if !raw.nameShow.isEmpty { author["nameShow"] = raw.nameShow }
    if raw.userID != 0 { author["id"] = String(raw.userID) }
    input["author"] = author
    return input
  }

  /// Tieba_Media → mapMediaList 输入（键名与 proto3 JSON 同形，mapper 的
  /// 兜底链原样生效；userPost 的 media 只有图片类型）。
  static func mediaRows(_ media: [Tieba_Media]) -> [[String: Any]] {
    media.map { item in
      [
        "type": Int(item.type),
        "bigPic": item.bigPic,
        "srcPic": item.srcPic,
        "originPic": item.originPic,
        "dynamicPic": item.dynamicPic,
        "width": Int(item.width),
        "height": Int(item.height),
        "isLongPic": Int(item.isLongPic),
        "showOriginalBtn": Int(item.showOriginalBtn),
      ]
    }
  }

  /// 收藏项 → 信息流行字典（旧实现的收藏项投影：服务端 store_list 不带图，
  /// mediaList 由本地快照合并；尺寸缺失走 300×300 方图兜底而非 1×1）。
  static func favoriteRow(_ raw: [String: Any]) -> [String: Any] {
    let tid = TiebaJSON.string(raw, "tid", "id", "thread_id") ?? ""
    let author = raw["author"] as? [String: Any] ?? [:]
    let replyNum = TiebaJSON.double(raw, "latest_reply_num", "latestReplyNum") ?? 0
    let updateMs = toMillis(TiebaJSON.double(raw, "update_time", "updateTime") ?? 0)
    let collectMs = toMillis(TiebaJSON.double(raw, "collect_time", "collectTime") ?? 0)
    var row: [String: Any] = [
      "kind": TiebaKindRowKind.feed.rawValue,
      "id": tid,
      "threadId": tid,
      "firstPostId": TiebaJSON.string(raw, "post_id", "postId", "pid") ?? "",
      "title": TiebaJSON.string(raw, "title", "thread_title") ?? "",
      "forumId": TiebaJSON.string(raw, "forum_id", "forumId", "fid") ?? "",
      "forumName": TiebaJSON.string(raw, "forum_name", "forumName", "fname") ?? "",
      "forumAvatar": "",
      "authorId": "",
      "authorName": TiebaJSON.string(author, "name_show", "name")
        ?? TiebaJSON.string(raw, "author_name", "authorName") ?? "",
      "authorNameShow": "",
      "authorPortrait": TiebaJSON.string(author, "user_portrait", "portrait")
        ?? TiebaJSON.string(raw, "author_portrait", "authorPortrait") ?? "",
      "authorIP": "",
      "replyNum": replyNum,
      "viewNum": 0,
      "zanNum": 0,
      "shareNum": 0,
      "hasAgree": false,
      "lastTime": updateMs > 0 ? updateMs : collectMs,
      "createTime": collectMs,
      "isVideo": false,
      "mediaList": [],
      "abstract": "",
      "expanded": false,
      "isShareThread": false,
      "timeType": "last",
      "showForumPill": true,
      // 正文列与头像左对齐（与动态流/搜索同一档；偏好 cardContentFlush 是总开关）
      "flushContent": true,
      "hideActions": true,
      "imageContextMenu": true,
      // 旧实现未传 onMenuAction → 不渲染右上角的更多钮。
      "closeMenuOptions": [] as [String],
    ]
    row.merge(TiebaFeedRowPreferences.current()) { _, new in new }
    return row
  }
}

/// 信息流行字典下发的偏好键（TiebaFeedRowBuilder.make 只在已有 ThreadInfo 时
/// 可用；本文件的行来自表单 JSON，需要同一组键）。
enum TiebaFeedRowPreferences {
  static func current() -> [String: Any] {
    [
      "hideMedia": TiebaPreferenceSnapshot.bool("hideMedia", default: false),
      "showIpLocation": TiebaPreferenceSnapshot.bool("showIpLocation", default: true),
      "showBothUsername": TiebaPreferenceSnapshot.bool("showBothUsername", default: false),
      // 正文级字号倍率（两级体系；旧 fontScale 键由 TiebaTypography 迁移）
      "fontScale": TiebaTypography.snapshot().bodyScale,
      "timestampStyle": TiebaPreferenceSnapshot.string("timestampStyle") ?? "relative",
    ]
  }
}
