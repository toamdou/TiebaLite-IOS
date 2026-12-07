// TiebaFeedAPI 的行字典构造（自 TiebaFeedAPI.swift 按职责拆出，行为不变）。
// 只搬顶层类型；跨文件访问的 decoder / Sendable 盒子由 private 提升为 internal。

import Foundation
import SwiftProtobuf
import UIKit


/// 通用行字典的主题色（行字典的 colors 子字典只认 hex/rgba 串；映射与吧务页同）。
@MainActor
enum TiebaRowTheme {
  static func colors() -> [String: String] {
    let palette = TiebaSimpleRowPalette.default
    let dark = TiebaChromeTheme.current.dark
    let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)

    func hex(_ color: UIColor) -> String {
      let resolved = color.resolvedColor(with: traits)
      var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
      resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
      if a >= 0.999 {
        return String(
          format: "#%02X%02X%02X",
          Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())
        )
      }
      return String(
        format: "rgba(%d,%d,%d,%.2f)",
        Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()), a
      )
    }

    let tint = TiebaChromeTheme.current.tint
    return [
      "primary": hex(tint),
      "primarySoft": hex(tint.withAlphaComponent(0.12)),
      "card": hex(palette.base.card),
      "groupFill": hex(palette.groupFill),
      "surfaceSecondary": hex(palette.surfaceSecondary),
      "textTertiary": hex(palette.base.textTertiary),
      "textDisabled": hex(palette.textDisabled),
      "divider": hex(palette.divider),
      "chevronColor": hex(palette.textDisabled),
      "borderColor": hex(palette.divider),
    ]
  }
}

// MARK: - 上游列表直解（list feed / hot thread list）
//
// 旧实现（perf 审计「上游列表 6 段式解码」）：Wire → SwiftProtobuf → jsonUTF8Bytes()
// → JSONSerialization → TiebaProtoRegistry.normalize（递归加锁）→ TiebaViewModelMapper。
// 列表页只需要「行字典」这一个产物，上面每一层都在把已经强类型的数据反复装箱拆箱。
// 这里对三条列表路径（推荐 / 关注 / 热榜）直接读生成类型，并在 Task.detached 内完成
// 全部映射，主线程不再解码。
//
// 行字典字段与 TiebaViewModelMapper.mapProtoThread 逐字段对齐（见该函数旁注释）：
// 数字一律 NSNumber、布尔一律 Swift Bool、id 一律 String、媒体/引用列表一律
// [[String: Any]]；「键缺席 → 调用方默认值」的语义保持不变（空串/0 不会被写成 "0"）。
//
// 跨并发边界：[[String: Any]] 不是 Sendable，用创建后只读的 @unchecked Sendable
// 盒子搬运（与 TiebaForumFeedAPI.PageCacheBox 同法）。

enum TiebaFeedDirectDecoder {

  // MARK: 响应错误（对齐 TiebaViewModelMapper.assertProtoSuccess 的 proto error 段）

  static func assertSuccess(error: Tieba_Error, hasError: Bool) throws {
    guard hasError, error.errorCode != 0 else { return }
    let message = error.errorMsg.isEmpty
      ? "API error: \(error.errorCode)"
      : error.errorMsg
    throw TiebaViewModelError(code: Double(error.errorCode), message: message)
  }

  // MARK: 强类型直解（Protobuf → TiebaTypedFeedItem，零 [String: Any] 装箱）

  static func typedFeedItems(_ response: Tieba_PersonalizedResponse) -> [TiebaTypedFeedItem] {
    guard response.hasData else { return [] }
    return response.data.threadList.map { thread in
      var item = typedThread(thread)
      item.applyForumIdentity()
      return item
    }
  }

  static func typedUserLikePage(
    _ response: Tieba_UserLike_UserLikeResponse
  ) -> (items: [TiebaTypedFeedItem], pageTag: String, hasMore: Bool, requestUnix: Double) {
    guard response.hasData else { return ([], "", false, 0) }
    let data = response.data
    var items: [TiebaTypedFeedItem] = []
    items.reserveCapacity(data.threadInfo.count)
    for container in data.threadInfo {
      guard container.hasThreadList else { continue }
      let thread = container.threadList
      guard thread.id != 0 || thread.threadID != 0 || !thread.title.isEmpty else { continue }
      var item = typedThread(thread)
      item.applyForumIdentity()
      items.append(item)
    }
    return (items, data.pageTag, data.hasMore_p == 1, Double(data.requestUnix))
  }

  static func typedThread(_ thread: Tieba_ThreadInfo) -> TiebaTypedFeedItem {
    let hasAuthor = thread.hasAuthor
    let author = thread.author
    let origin: TiebaTypedOriginThread? = thread.hasOriginThreadInfo
      ? TiebaTypedOriginThread(
          threadId: thread.originThreadInfo.tid,
          forumName: thread.originThreadInfo.fname,
          title: thread.originThreadInfo.title,
          contentText: thread.originThreadInfo.content.map { $0.text.isEmpty ? $0.c : $0.text }.joined(),
          isDeleted: thread.originThreadInfo.isDeleted != 0
        )
      : nil
    let medias: [TiebaTypedFeedMedia] = thread.media.compactMap { media in
      let src = httpsURL(firstNonEmpty(media.bigPic, media.srcPic, media.originPic))
      guard !src.isEmpty else { return nil }
      let originSrc = httpsURL(firstNonEmpty(media.originPic, media.bigPic))
      let smallSrc = (!media.srcPic.isEmpty && media.srcPic != media.bigPic)
        ? httpsURL(media.srcPic)
        : ""
      return TiebaTypedFeedMedia(
        src: src,
        smallSrc: smallSrc,
        originSrc: originSrc,
        width: media.width == 0 ? 300 : Double(media.width),
        height: media.height == 0 ? 300 : Double(media.height),
        isLongPic: media.isLongPic == 1,
        showOriginalBtn: media.showOriginalBtn == 1
      )
    }
    return TiebaTypedFeedItem(
      id: thread.id != 0 ? String(thread.id) : idString(thread.threadID),
      threadId: idString(thread.threadID),
      firstPostId: idString(thread.firstPostID),
      postId: idString(thread.postID),
      isAd: thread.hasAlaInfo,
      isDeleted: thread.isDeleted != 0,
      title: thread.title,
      abstractText: thread.abstract.map(\.text).joined(),
      forumId: forumId(thread),
      forumName: forumName(thread),
      forumAvatar: thread.hasForumInfo ? thread.forumInfo.avatar : "",
      authorId: thread.authorID != 0
        ? String(thread.authorID)
        : (hasAuthor ? idString(author.id) : ""),
      authorName: hasAuthor ? author.name : "",
      authorNameShow: hasAuthor ? (author.nameShow.isEmpty ? author.name : author.nameShow) : "",
      authorPortrait: hasAuthor ? author.portrait : "",
      authorLevelId: Double(hasAuthor ? author.levelID : 0),
      authorIP: hasAuthor ? author.ip : "",
      replyNum: Double(thread.replyNum),
      viewNum: Double(thread.viewNum),
      lastTime: lastTimeMillis(thread),
      createTime: TiebaViewModelMapper.toMillis(Double(thread.createTime)),
      isTop: thread.isTop == 1,
      isGood: thread.isGood == 1,
      isVideo: thread.hasVideoInfo,
      videoPoster: "",
      mediaList: medias,
      zanNum: zanValue(thread),
      shareNum: Double(thread.shareNum),
      hasAgree: thread.hasAgree && thread.agree.hasAgree_p == 1,
      isShareThread: thread.isShareThread == 1,
      originThread: origin
    )
  }

  // MARK: 热榜（纯强类型直解，零 [String: Any]）

  static func typedHotList(_ response: Tieba_HotThreadList_HotThreadListResponse) -> TiebaFeedAPI.Hot {
    guard response.hasData else { return TiebaFeedAPI.Hot() }
    let root = response.data

    var topics: [TiebaFeedAPI.Hot.Topic] = []
    topics.reserveCapacity(root.topicList.count)
    for item in root.topicList {
      guard item.topicID != 0, !item.topicName.isEmpty else { continue }
      topics.append(TiebaFeedAPI.Hot.Topic(id: String(item.topicID), name: item.topicName))
    }

    var tabs: [TiebaFeedAPI.Hot.Tab] = []
    tabs.reserveCapacity(root.hotThreadTabInfo.count)
    for item in root.hotThreadTabInfo {
      guard !item.tabCode.isEmpty, !item.tabName.isEmpty else { continue }
      tabs.append(TiebaFeedAPI.Hot.Tab(code: item.tabCode, name: item.tabName))
    }

    var threads: [TiebaFeedAPI.Hot.Thread] = []
    threads.reserveCapacity(root.threadInfo.count)
    for raw in root.threadInfo {
      var item = typedThread(raw)
      guard !item.id.isEmpty || !item.title.isEmpty else { continue }
      let avatar = item.resolvedForumAvatar()
      if !avatar.isEmpty { item.forumAvatar = avatar }
      threads.append(TiebaFeedAPI.Hot.Thread(
        item: item,
        hotNum: Double(raw.hotNum),
        agreeNum: zanValue(raw)
      ))
    }
    return TiebaFeedAPI.Hot(
      topics: topics,
      tabs: tabs,
      threads: threads,
      hasMoreTopics: topics.count > 8
    )
  }

  // MARK: - 字段小工具

  /// Int64 id → 字符串；0 视为缺省（退到下一来源或空串）。
  private static func idString(_ value: Int64) -> String {
    value == 0 ? "" : String(value)
  }

  private static func forumId(_ thread: Tieba_ThreadInfo) -> String {
    if thread.forumID != 0 { return String(thread.forumID) }
    if thread.hasForumInfo, thread.forumInfo.id != 0 { return String(thread.forumInfo.id) }
    return ""
  }

  private static func forumName(_ thread: Tieba_ThreadInfo) -> String {
    if !thread.forumName.isEmpty { return thread.forumName }
    if thread.hasForumInfo, !thread.forumInfo.name.isEmpty { return thread.forumInfo.name }
    return ""
  }

  /// lastTimeInt 秒/毫秒混用：非 0 优先，否则回退 lastTime 字符串（同旧实现）。
  private static func lastTimeMillis(_ thread: Tieba_ThreadInfo) -> Double {
    if thread.lastTimeInt != 0 {
      return TiebaViewModelMapper.toMillis(Double(thread.lastTimeInt))
    }
    return TiebaViewModelMapper.toMillis(Double(thread.lastTime) ?? 0)
  }

  /// zanNum/热榜 agreeNum 共同口径：agreeNum 优先，缺省回退 agree.agreeNum。
  private static func zanValue(_ thread: Tieba_ThreadInfo) -> Double {
    if thread.agreeNum != 0 { return Double(thread.agreeNum) }
    if thread.hasAgree { return Double(thread.agree.agreeNum) }
    return 0
  }

  private static func firstNonEmpty(_ values: String...) -> String {
    for value in values where !value.isEmpty { return value }
    return ""
  }

  private static func httpsURL(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    return TiebaViewModelMapper.toHttpsImgUrl(trimmed)
  }
}

