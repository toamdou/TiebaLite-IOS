// TiebaProfileAPI 的纯强类型行构造（零 [String: Any] 装箱 / 零 mapProtoThread 中转）。
import Foundation
import SwiftProtobuf

extension TiebaProfileAPI {
  /// 单条用户帖子/回复（SwiftProtobuf `Tieba_PostInfoList`）→ 纯强类型 `TiebaTypedFeedItem`。
  static func typedPost(
    _ raw: Tieba_PostInfoList,
    uid: String,
    detail: TiebaProfileDetail?
  ) -> TiebaTypedFeedItem? {
    let threadRaw = raw.threadID == 0 ? raw.postID : raw.threadID
    guard threadRaw != 0 else { return nil }
    let title: String = {
      if !raw.title.isEmpty { return raw.title }
      return raw.content.flatMap { $0.postContent }.map(\.text).joined()
    }()
    let medias: [TiebaTypedFeedMedia] = raw.media.compactMap { media in
      let src = httpsMediaURL(firstNonEmpty(media.bigPic, media.srcPic, media.originPic, media.dynamicPic))
      guard !src.isEmpty else { return nil }
      let originSrc = httpsMediaURL(firstNonEmpty(media.originPic, media.bigPic))
      let smallSrc = (!media.srcPic.isEmpty && media.srcPic != media.bigPic)
        ? httpsMediaURL(media.srcPic)
        : ""
      return TiebaTypedFeedMedia(
        src: src,
        smallSrc: smallSrc,
        originSrc: originSrc,
        width: Double(media.width),
        height: Double(media.height),
        isLongPic: media.isLongPic == 1,
        showOriginalBtn: media.showOriginalBtn == 1
      )
    }
    let idStr = String(threadRaw)
    let authorName = raw.userName.isEmpty ? (detail?.name ?? "") : raw.userName
    let authorNameShow = raw.nameShow.isEmpty
      ? (raw.userName.isEmpty ? (detail?.displayName ?? "") : raw.userName)
      : raw.nameShow
    return TiebaTypedFeedItem(
      id: idStr,
      threadId: idStr,
      firstPostId: String(raw.postID),
      title: title,
      abstractText: raw.abstract,
      forumId: raw.forumID == 0 ? "" : String(raw.forumID),
      forumName: raw.forumName,
      authorId: raw.userID != 0 ? String(raw.userID) : uid,
      authorName: authorName,
      authorNameShow: authorNameShow,
      authorPortrait: raw.userPortrait.isEmpty ? (detail?.portrait ?? "") : raw.userPortrait,
      authorIP: raw.ip,
      replyNum: Double(raw.replyNum),
      createTime: toMillis(Double(raw.createTime)),
      mediaList: medias,
      showForumPill: true
    )
  }

  /// 收藏项（Web 表单 JSON）→ 纯强类型 `TiebaTypedFeedItem`。
  static func typedFavorite(_ raw: [String: Any]) -> TiebaTypedFeedItem {
    let tid = TiebaJSON.string(raw, "tid", "id", "thread_id") ?? ""
    let author = raw["author"] as? [String: Any] ?? [:]
    let replyNum = TiebaJSON.double(raw, "latest_reply_num", "latestReplyNum") ?? 0
    let updateMs = toMillis(TiebaJSON.double(raw, "update_time", "updateTime") ?? 0)
    let collectMs = toMillis(TiebaJSON.double(raw, "collect_time", "collectTime") ?? 0)
    if TiebaJSON.boolValue(raw["is_deleted"] ?? raw["isDeleted"] ?? raw["is_delete"]) == true {
      return TiebaTypedFeedItem(id: tid, threadId: tid, isDeleted: true,
        title: "帖子已失效", abstractText: "点按取消收藏", createTime: collectMs)
    }
    let authorName = TiebaJSON.string(author, "name_show", "name")
      ?? TiebaJSON.string(raw, "author_name", "authorName") ?? ""
    let authorPortrait = TiebaJSON.string(author, "user_portrait", "portrait")
      ?? TiebaJSON.string(raw, "author_portrait", "authorPortrait") ?? ""
    return TiebaTypedFeedItem(
      id: tid,
      threadId: tid,
      firstPostId: TiebaJSON.string(raw, "post_id", "postId", "pid") ?? "",
      title: TiebaJSON.string(raw, "title", "thread_title") ?? "",
      forumId: TiebaJSON.string(raw, "forum_id", "forumId", "fid") ?? "",
      forumName: TiebaJSON.string(raw, "forum_name", "forumName", "fname") ?? "",
      authorName: authorName,
      authorPortrait: authorPortrait,
      replyNum: replyNum,
      lastTime: updateMs > 0 ? updateMs : collectMs,
      createTime: collectMs,
      showForumPill: true
    )
  }

  private static func firstNonEmpty(_ values: String...) -> String {
    for value in values where !value.isEmpty { return value }
    return ""
  }

  private static func httpsMediaURL(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    return TiebaViewModelMapper.toHttpsImgUrl(trimmed)
  }
}
