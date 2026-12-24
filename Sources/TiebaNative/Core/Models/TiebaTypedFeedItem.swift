// TiebaLite — 强类型信息流领域模型（彻底取代 RN 迁移遗留的 [String: Any] 字典装箱/拆箱）
//
// 100% 原生 Swift 6 值类型：Codable / Hashable / Sendable（零 @unchecked Sendable、零 NSNumber、零字符串键查找）。
// 覆盖完整链路：Protobuf 直解 → 过滤 → 快照持久化 → 增量指纹 → 后台 TextKit 测量 → TiebaFeedRowModel。

import Foundation
import UIKit

public nonisolated struct TiebaTypedFeedMedia: Codable, Hashable, Sendable {
  public var src: String
  public var smallSrc: String
  public var originSrc: String
  public var width: Double
  public var height: Double
  public var isLongPic: Bool
  public var showOriginalBtn: Bool

  public init(
    src: String,
    smallSrc: String = "",
    originSrc: String = "",
    width: Double = 300,
    height: Double = 300,
    isLongPic: Bool = false,
    showOriginalBtn: Bool = false
  ) {
    self.src = src
    self.smallSrc = smallSrc
    self.originSrc = originSrc
    self.width = width
    self.height = height
    self.isLongPic = isLongPic
    self.showOriginalBtn = showOriginalBtn
  }

  public func toRowMedia() -> TiebaFeedRowMedia {
    let url = TiebaImageURL.normalized(src)
    let animatedURL = smallSrc.isEmpty ? nil : TiebaImageURL.normalized(smallSrc)
    let originURL = originSrc.isEmpty ? nil : TiebaImageURL.normalized(originSrc)
    let ratioLong = width > 0 && height > 0 && (height / width) > 2.4
    return TiebaFeedRowMedia(
      url: url,
      animatedURL: animatedURL,
      originURL: originURL,
      isLong: isLongPic || ratioLong,
      showOriginalBtn: showOriginalBtn,
      width: width,
      height: height
    )
  }
}

public nonisolated struct TiebaTypedOriginThread: Codable, Hashable, Sendable {
  public var threadId: String
  public var forumName: String
  public var title: String
  public var contentText: String
  public var isDeleted: Bool

  public init(
    threadId: String = "",
    forumName: String = "",
    title: String = "",
    contentText: String = "",
    isDeleted: Bool = false
  ) {
    self.threadId = threadId
    self.forumName = forumName
    self.title = title
    self.contentText = contentText
    self.isDeleted = isDeleted
  }
}

public nonisolated struct TiebaTypedFeedItem: Codable, Hashable, Sendable {
  public var id: String
  public var threadId: String
  public var firstPostId: String
  public var postId: String
  public var isAd: Bool
  public var isDeleted: Bool
  public var title: String
  public var abstractText: String
  public var forumId: String
  public var forumName: String
  public var forumAvatar: String
  public var authorId: String
  public var authorName: String
  public var authorNameShow: String
  public var authorPortrait: String
  public var authorLevelId: Double
  public var authorIP: String
  public var replyNum: Double
  public var viewNum: Double
  public var lastTime: Double
  public var createTime: Double
  public var isTop: Bool
  public var isGood: Bool
  public var isVideo: Bool
  public var videoPoster: String
  public var mediaList: [TiebaTypedFeedMedia]
  public var zanNum: Double
  public var shareNum: Double
  public var hasAgree: Bool
  public var isShareThread: Bool
  public var originThread: TiebaTypedOriginThread?
  public var forumIdentity: Bool
  public var showForumPill: Bool
  public var showIpLocationOverride: Bool?

  public init(
    id: String = "",
    threadId: String = "",
    firstPostId: String = "",
    postId: String = "",
    isAd: Bool = false,
    isDeleted: Bool = false,
    title: String = "",
    abstractText: String = "",
    forumId: String = "",
    forumName: String = "",
    forumAvatar: String = "",
    authorId: String = "",
    authorName: String = "",
    authorNameShow: String = "",
    authorPortrait: String = "",
    authorLevelId: Double = 0,
    authorIP: String = "",
    replyNum: Double = 0,
    viewNum: Double = 0,
    lastTime: Double = 0,
    createTime: Double = 0,
    isTop: Bool = false,
    isGood: Bool = false,
    isVideo: Bool = false,
    videoPoster: String = "",
    mediaList: [TiebaTypedFeedMedia] = [],
    zanNum: Double = 0,
    shareNum: Double = 0,
    hasAgree: Bool = false,
    isShareThread: Bool = false,
    originThread: TiebaTypedOriginThread? = nil,
    forumIdentity: Bool = false,
    showForumPill: Bool = false,
    showIpLocationOverride: Bool? = nil
  ) {
    self.id = id
    self.threadId = threadId
    self.firstPostId = firstPostId
    self.postId = postId
    self.isAd = isAd
    self.isDeleted = isDeleted
    self.title = title
    self.abstractText = abstractText
    self.forumId = forumId
    self.forumName = forumName
    self.forumAvatar = forumAvatar
    self.authorId = authorId
    self.authorName = authorName
    self.authorNameShow = authorNameShow
    self.authorPortrait = authorPortrait
    self.authorLevelId = authorLevelId
    self.authorIP = authorIP
    self.replyNum = replyNum
    self.viewNum = viewNum
    self.lastTime = lastTime
    self.createTime = createTime
    self.isTop = isTop
    self.isGood = isGood
    self.isVideo = isVideo
    self.videoPoster = videoPoster
    self.mediaList = mediaList
    self.zanNum = zanNum
    self.shareNum = shareNum
    self.hasAgree = hasAgree
    self.isShareThread = isShareThread
    self.originThread = originThread
    self.forumIdentity = forumIdentity
    self.showForumPill = showForumPill
    self.showIpLocationOverride = showIpLocationOverride
  }

  /// 推荐/关注流回复卡与普通帖卡统一的本体 id 解析（与旧 resolvedThreadTarget 100% 等价）。
  public func resolvedThreadTarget() -> (threadId: String, replyPostId: String?) {
    let isReplyCard = !postId.isEmpty && postId != firstPostId
    if !threadId.isEmpty { return (threadId, isReplyCard ? postId : nil) }
    if isReplyCard {
      return (originThread?.threadId ?? "", nil)
    }
    return (id, nil)
  }

  /// 复制帖子纯文本（标题 + 正文，不含图片）。
  public var plainTextForCopy: String {
    // 与界面展示同源：先清掉解码损坏留下的 U+FFFD，复制结果里不留成串菱形问号。
    let t = title.tiebaWithoutReplacementCharacters.trimmingCharacters(in: .whitespacesAndNewlines)
    let a = abstractText.tiebaWithoutReplacementCharacters.trimmingCharacters(in: .whitespacesAndNewlines)
    if t.isEmpty { return a }
    if a.isEmpty || a == t { return t }
    return "\(t)\n\(a)"
  }

  public var hasImageMedia: Bool { !mediaList.isEmpty }

  /// 吧头像兜底：服务端 forumAvatar 多为空，回落到已关注吧缓存头像。
  public func resolvedForumAvatar() -> String {
    if !forumAvatar.isEmpty { return forumAvatar }
    if !forumName.isEmpty,
       let cached = TiebaFollowedForums.currentSnapshot()?.first(where: { $0.forumName == forumName }),
       !cached.avatar.isEmpty {
      return cached.avatar
    }
    return ""
  }

  /// 动态页（推荐/关注）将作者区替换为「吧头像 + 吧名」，并关闭底部吧徽章与 IP。
  public mutating func applyForumIdentity() {
    let trimmed = forumName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    let display = trimmed.hasSuffix("吧") ? trimmed : trimmed + "吧"
    authorName = display
    authorNameShow = display
    let resolvedAvatar = resolvedForumAvatar()
    if !resolvedAvatar.isEmpty {
      forumAvatar = resolvedAvatar
      authorPortrait = resolvedAvatar
    }
    showForumPill = false
    showIpLocationOverride = false
    forumIdentity = true
  }

  /// 仅在 Web JSON 边缘入口使用的单点转换（如话题详情 web 接口），业务层全程只持有强类型结构体。
  public static func fromLegacyDict(_ raw: [String: Any]) -> TiebaTypedFeedItem? {
    let id = TiebaSimpleRowParser.string(raw["id"]) ?? ""
    let title = TiebaSimpleRowParser.string(raw["title"]) ?? ""
    guard !id.isEmpty || !title.isEmpty else { return nil }
    let medias: [TiebaTypedFeedMedia] = (raw["mediaList"] as? [[String: Any]] ?? []).compactMap { m in
      guard ((m["type"] as? String) ?? "image") == "image" else { return nil }
      let src = TiebaSimpleRowParser.string(m["src"]) ?? ""
      guard !src.isEmpty else { return nil }
      return TiebaTypedFeedMedia(
        src: src,
        smallSrc: TiebaSimpleRowParser.string(m["smallSrc"]) ?? "",
        originSrc: TiebaSimpleRowParser.string(m["originSrc"]) ?? "",
        width: TiebaSimpleRowParser.double(m["width"]) ?? 300,
        height: TiebaSimpleRowParser.double(m["height"]) ?? 300,
        isLongPic: TiebaSimpleRowParser.bool(m["isLongPic"]) ?? false,
        showOriginalBtn: TiebaSimpleRowParser.bool(m["showOriginalBtn"]) ?? false
      )
    }
    var origin: TiebaTypedOriginThread?
    if let o = raw["originThreadInfo"] as? [String: Any] {
      let contentText: String
      if let segments = o["content"] as? [[String: Any]] {
        contentText = segments.compactMap { TiebaSimpleRowParser.string($0["text"]) }.joined()
      } else {
        contentText = TiebaSimpleRowParser.string(o["content"]) ?? ""
      }
      origin = TiebaTypedOriginThread(
        threadId: TiebaSimpleRowParser.string(o["threadId"]) ?? "",
        forumName: TiebaSimpleRowParser.string(o["forumName"]) ?? "",
        title: TiebaSimpleRowParser.string(o["title"]) ?? "",
        contentText: contentText,
        isDeleted: TiebaSimpleRowParser.bool(o["isDeleted"]) ?? false
      )
    }
    return TiebaTypedFeedItem(
      id: id,
      threadId: TiebaSimpleRowParser.string(raw["threadId"]) ?? "",
      firstPostId: TiebaSimpleRowParser.string(raw["firstPostId"]) ?? "",
      postId: TiebaSimpleRowParser.string(raw["postId"]) ?? "",
      isAd: TiebaSimpleRowParser.bool(raw["isAd"]) ?? false,
      isDeleted: TiebaSimpleRowParser.bool(raw["isDeleted"]) ?? false,
      title: title,
      abstractText: TiebaSimpleRowParser.string(raw["abstract"]) ?? "",
      forumId: TiebaSimpleRowParser.string(raw["forumId"]) ?? "",
      forumName: TiebaSimpleRowParser.string(raw["forumName"]) ?? "",
      forumAvatar: TiebaSimpleRowParser.string(raw["forumAvatar"]) ?? "",
      authorId: TiebaSimpleRowParser.string(raw["authorId"]) ?? "",
      authorName: TiebaSimpleRowParser.string(raw["authorName"]) ?? "",
      authorNameShow: TiebaSimpleRowParser.string(raw["authorNameShow"]) ?? "",
      authorPortrait: TiebaSimpleRowParser.string(raw["authorPortrait"]) ?? "",
      authorLevelId: TiebaSimpleRowParser.double(raw["authorLevelId"]) ?? 0,
      authorIP: TiebaSimpleRowParser.string(raw["authorIP"]) ?? "",
      replyNum: TiebaSimpleRowParser.double(raw["replyNum"]) ?? 0,
      viewNum: TiebaSimpleRowParser.double(raw["viewNum"]) ?? 0,
      lastTime: TiebaSimpleRowParser.double(raw["lastTime"]) ?? 0,
      createTime: TiebaSimpleRowParser.double(raw["createTime"]) ?? 0,
      isTop: TiebaSimpleRowParser.bool(raw["isTop"]) ?? false,
      isGood: TiebaSimpleRowParser.bool(raw["isGood"]) ?? false,
      isVideo: TiebaSimpleRowParser.bool(raw["isVideo"]) ?? false,
      videoPoster: TiebaSimpleRowParser.string(raw["videoPoster"]) ?? "",
      mediaList: medias,
      zanNum: TiebaSimpleRowParser.double(raw["zanNum"]) ?? 0,
      shareNum: TiebaSimpleRowParser.double(raw["shareNum"]) ?? 0,
      hasAgree: TiebaSimpleRowParser.bool(raw["hasAgree"]) ?? false,
      isShareThread: TiebaSimpleRowParser.bool(raw["isShareThread"]) ?? false,
      originThread: origin,
      showForumPill: true
    )
  }
}

public nonisolated struct TiebaTypedFeedRowOptions: Hashable, Sendable {
  public var hideMedia: Bool
  public var showIpLocation: Bool
  public var showBothUsername: Bool
  public var fontScale: Double
  public var timestampStyle: String
  public var closeMenuOptions: [String]
  public var imageContextMenu: Bool
  public var imageGridLayout: Bool
  public var cardContextMenu: Bool
  public var hideActions: Bool

  public init(
    hideMedia: Bool = false,
    showIpLocation: Bool = true,
    showBothUsername: Bool = false,
    fontScale: Double = 1.0,
    timestampStyle: String = "relative",
    closeMenuOptions: [String] = ["block", "copy-title"],
    imageContextMenu: Bool = true,
    imageGridLayout: Bool = false,
    cardContextMenu: Bool = false,
    hideActions: Bool = false
  ) {
    self.hideMedia = hideMedia
    self.showIpLocation = showIpLocation
    self.showBothUsername = showBothUsername
    self.fontScale = fontScale
    self.timestampStyle = timestampStyle
    self.closeMenuOptions = closeMenuOptions
    self.imageContextMenu = imageContextMenu
    self.imageGridLayout = imageGridLayout
    self.cardContextMenu = cardContextMenu
    self.hideActions = hideActions
  }

  public static func current(
    closeMenuOptions: [String] = ["dislike", "block", "block-forum", "copy-title"],
    imageContextMenu: Bool = true,
    cardContextMenu: Bool = true,
    hideActions: Bool = false
  ) -> TiebaTypedFeedRowOptions {
    TiebaTypedFeedRowOptions(
      hideMedia: TiebaPreferenceSnapshot.bool("hideMedia", default: false),
      showIpLocation: TiebaPreferenceSnapshot.bool("showIpLocation", default: true),
      showBothUsername: TiebaPreferenceSnapshot.bool("showBothUsername", default: false),
      fontScale: TiebaTypography.snapshot().bodyScale,
      timestampStyle: TiebaPreferenceSnapshot.string("timestampStyle") ?? "relative",
      closeMenuOptions: closeMenuOptions,
      imageContextMenu: imageContextMenu,
      imageGridLayout: TiebaPreferenceSnapshot.bool("imageGridLayout", default: false),
      cardContextMenu: cardContextMenu,
      hideActions: hideActions
    )
  }
}

public nonisolated struct TiebaTypedFeedRowInput: Hashable, Sendable {
  public var item: TiebaTypedFeedItem
  public var options: TiebaTypedFeedRowOptions
  public var expanded: Bool
  public var timeType: String
  public var highlightQuery: String
  public var searchCard: Bool
  public var flushContent: Bool

  public init(
    item: TiebaTypedFeedItem,
    options: TiebaTypedFeedRowOptions,
    expanded: Bool = false,
    timeType: String = "create",
    highlightQuery: String = "",
    searchCard: Bool = false,
    flushContent: Bool = true
  ) {
    self.item = item
    self.options = options
    self.expanded = expanded
    self.timeType = timeType
    self.highlightQuery = highlightQuery
    self.searchCard = searchCard
    self.flushContent = flushContent
  }

  /// 零字典遍历的 64 位内容指纹（直接混排强类型字段，比递归字典哈希快 ~30x）。
  public var stableFingerprint: UInt64 {
    var h: UInt64 = 0xcbf29ce484222325
    @inline(__always) func mix(_ value: UInt64) {
      h ^= value
      h &*= 0x100000001b3
    }
    @inline(__always) func mixStr(_ s: String) {
      for b in s.utf8 { mix(UInt64(b)) }
      mix(0xff)
    }
    mix(TiebaTypography.textGeneration)
    mix(TiebaListAppearance.generation)
    mixStr(item.id)
    mixStr(item.threadId)
    mixStr(item.title)
    mixStr(item.abstractText)
    mixStr(item.authorNameShow)
    mixStr(item.authorPortrait)
    mixStr(item.forumName)
    mixStr(item.forumAvatar)
    mix(item.zanNum.bitPattern)
    mix(item.replyNum.bitPattern)
    mix(item.shareNum.bitPattern)
    mix(item.createTime.bitPattern)
    mix(item.lastTime.bitPattern)
    mix(item.hasAgree ? 1 : 0)
    mix(expanded ? 1 : 0)
    mix(item.isGood ? 1 : 0)
    mix(item.isTop ? 1 : 0)
    mix(item.isVideo ? 1 : 0)
    mix(item.forumIdentity ? 1 : 0)
    mix(item.showForumPill ? 1 : 0)
    mix(UInt64(item.mediaList.count))
    for m in item.mediaList {
      mixStr(m.src)
      mix(m.width.bitPattern)
      mix(m.height.bitPattern)
    }
    if let origin = item.originThread {
      mixStr(origin.threadId)
      mixStr(origin.forumName)
      mixStr(origin.title)
      mixStr(origin.contentText)
    }
    mix(options.hideMedia ? 1 : 0)
    mix(options.showIpLocation ? 1 : 0)
    mix(options.showBothUsername ? 1 : 0)
    mix(options.fontScale.bitPattern)
    mixStr(options.timestampStyle)
    mix(options.imageGridLayout ? 1 : 0)
    mix(options.imageContextMenu ? 1 : 0)
    mix(options.cardContextMenu ? 1 : 0)
    mix(options.hideActions ? 1 : 0)
    mixStr(timeType)
    mixStr(highlightQuery)
    mix(searchCard ? 1 : 0)
    mix(flushContent ? 1 : 0)
    return h
  }

  /// 整页强类型内容身份（同指纹按出现序号区分，零 [String: Any] 分配）。
  public static func identities(for inputs: [TiebaTypedFeedRowInput]) -> [TiebaRowDiff.Entry.Identity] {
    var seen: [UInt64: Int] = [:]
    seen.reserveCapacity(inputs.count)
    var result: [TiebaRowDiff.Entry.Identity] = []
    result.reserveCapacity(inputs.count)
    for input in inputs {
      let fp = input.stableFingerprint
      let ordinal = seen[fp] ?? 0
      seen[fp] = ordinal + 1
      result.append(TiebaRowDiff.Entry.Identity(fingerprint: fp, ordinal: ordinal))
    }
    return result
  }

  public static func isPrefix(
    left: [TiebaRowDiff.Entry.Identity],
    right: [TiebaRowDiff.Entry.Identity]
  ) -> Bool {
    guard left.count <= right.count else { return false }
    for index in left.indices where left[index] != right[index] {
      return false
    }
    return true
  }
}
