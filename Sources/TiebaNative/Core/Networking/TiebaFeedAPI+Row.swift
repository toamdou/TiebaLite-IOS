// TiebaFeedAPI 的行字典构造（自 TiebaFeedAPI.swift 按职责拆出，行为不变）。
// 只搬顶层类型；跨文件访问的 decoder / Sendable 盒子由 private 提升为 internal。

import Foundation
import SwiftProtobuf
import UIKit


/// 信息流行字典：ThreadInfo 映射输出 + 行级偏好（键名与 TiebaRowMetrics 的解析键对应）。
enum TiebaFeedRowBuilder {
  struct Options {
    var hideMedia = false
    var showIpLocation = true
    var showBothUsername = false
    var fontScale = 1.0
    var timestampStyle = "relative"
    var closeMenuOptions: [String] = ["block", "copy-title"]
    var imageContextMenu = false
    /// Issue #5：多图走网格（设置 → 习惯设置 → 多图网格）。
    var imageGridLayout = false
    /// 卡片长按菜单（分享帖子/复制帖子内容/不感兴趣/屏蔽作者）开关。
    /// 缺省关：四个动作都由页面执行，只有接线了的页面才该打开（见 TiebaFeedRowModel）。
    var cardContextMenu = false

    /// 每次出现现读偏好：过渡期原生只读共享偏好，不做订阅（见 TiebaPreferenceSnapshot）。
    static func current() -> Options {
      Options(
        hideMedia: TiebaPreferenceSnapshot.bool("hideMedia", default: false),
        showIpLocation: TiebaPreferenceSnapshot.bool("showIpLocation", default: true),
        showBothUsername: TiebaPreferenceSnapshot.bool("showBothUsername", default: false),
        // 正文级字号（两级体系；旧 fontScale 键由 TiebaTypography 迁移）
        fontScale: TiebaTypography.snapshot().bodyScale,
        timestampStyle: TiebaPreferenceSnapshot.string("timestampStyle") ?? "relative"
      )
      .withImageGrid(TiebaPreferenceSnapshot.bool("imageGridLayout", default: false))
    }

    func withImageGrid(_ enabled: Bool) -> Options {
      var copy = self
      copy.imageGridLayout = enabled
      return copy
    }
  }

  static func make(thread: [String: Any], options: Options, expanded: Bool = false) -> [String: Any] {
    var row = thread
    // 吧名/吧头像回填：forum_name → forumInfo.forum_name 逐键兜底；
    // 服务端 forumInfo 恒空，缺名会让度量把整块吧徽章判为不渲染。
    let forum = TiebaFeedRowFallback.resolve(thread)
    if !forum.name.isEmpty { row["forumName"] = forum.name }
    if !forum.avatar.isEmpty { row["forumAvatar"] = forum.avatar }
    row["kind"] = TiebaKindRowKind.feed.rawValue
    row["timeType"] = "create"
    row["expanded"] = expanded
    row["hideMedia"] = options.hideMedia
    // 动态页「吧身份」行会先把 showIpLocation 关掉（吧名不是用户，没有 IP 语义），
    // 这里不能无条件覆盖，否则 identity 开关失效、作者行又冒出「IP属地」。
    if row["showIpLocation"] == nil { row["showIpLocation"] = options.showIpLocation }
    row["showBothUsername"] = options.showBothUsername
    row["fontScale"] = options.fontScale
    row["timestampStyle"] = options.timestampStyle
    row["closeMenuOptions"] = options.closeMenuOptions
    row["imageContextMenu"] = options.imageContextMenu
    row["imageGridLayout"] = options.imageGridLayout
    row["cardContextMenu"] = options.cardContextMenu
    // 同上：动态页/关注流已声明「不要吧徽章」，只在没声明时给默认值。
    if row["showForumPill"] == nil { row["showForumPill"] = true }
    // 正文列与头像左对齐（issue #16 推广到所有帖子卡）：所有 thread 卡都从这里
    // 出字典（动态流/吧页/搜索/话题/个人页），页面无需各自标记；偏好
    // `cardContentFlush`（设置 → 内容）是总开关，关掉即回到旧版缩进排版。
    row["flushContent"] = true
    return row
  }
}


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

struct TiebaFeedItemsBox: @unchecked Sendable {
  let items: [[String: Any]]
}

struct TiebaFeedUserLikeBox: @unchecked Sendable {
  let items: [[String: Any]]
  let pageTag: String
  let hasMore: Bool
  let requestUnix: NSNumber
}

struct TiebaFeedHotBox: @unchecked Sendable {
  let topics: [TiebaFeedAPI.Hot.Topic]
  let tabs: [TiebaFeedAPI.Hot.Tab]
  let threads: [TiebaFeedAPI.Hot.Thread]
  let hasMoreTopics: Bool
}

enum TiebaFeedDirectDecoder {

  // MARK: 响应错误（对齐 TiebaViewModelMapper.assertProtoSuccess 的 proto error 段）

  static func assertSuccess(error: Tieba_Error, hasError: Bool) throws {
    guard hasError, error.errorCode != 0 else { return }
    let message = error.errorMsg.isEmpty
      ? "API error: \(error.errorCode)"
      : error.errorMsg
    throw TiebaViewModelError(code: Double(error.errorCode), message: message)
  }

  // MARK: 推荐（PersonalizedResponseData.threadList → feedThreadList 的 FeedItem[]）

  static func feedItems(_ response: Tieba_PersonalizedResponse) -> [[String: Any]] {
    guard response.hasData else { return [] }
    return response.data.threadList.map { thread in
      var info = threadRow(thread)
      applyForumIdentity(&info)
      return ["type": "thread", "threadInfo": info] as [String: Any]
    }
  }

  /// 动态页（推荐/关注）的卡片作者区改成「吧头像 + 吧名」：
  /// 用户反馈「动态页把发帖人换成吧头像与吧名，点它们进吧，并删掉卡片底部的吧徽章」。
  /// 只改这三个展示字段与两个开关，行字典其余字段（forumId/forumName）保持原样，
  /// 供 rowTap 里跳吧与搜索/调试复用。
  static func applyForumIdentity(_ info: inout [String: Any]) {
    let name = (info["forumName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return }
    let display = name.hasSuffix("吧") ? name : name + "吧"
    info["authorName"] = display
    info["authorNameShow"] = display
    // 吧头像服务端多为空（forumInfo 恒空）：回落到与列表行同一条兜底链
    // （吧名缓存头像/占位色块），否则作者行只剩一个字色块。
    let avatar = (info["forumAvatar"] as? String ?? "")
    let fallbackAvatar = TiebaFeedRowFallback.resolve(info).avatar
    info["authorPortrait"] = avatar.isEmpty ? fallbackAvatar : avatar
    // 底部吧徽章删除；作者行不再显示 IP（吧身份没有 IP 语义）。
    info["showForumPill"] = false
    info["showIpLocation"] = false
    info["forumIdentity"] = true
  }

  // MARK: 关注（UserLikeResponseData → {items,pageTag,hasMore,requestUnix}）

  static func userLikePage(_ response: Tieba_UserLike_UserLikeResponse) -> TiebaFeedUserLikeBox {
    guard response.hasData else {
      return TiebaFeedUserLikeBox(
        items: [],
        pageTag: "",
        hasMore: false,
        requestUnix: NSNumber(value: 0)
      )
    }
    let data = response.data
    var items: [[String: Any]] = []
    for container in data.threadInfo {
      // threadList 优先；容器本身没有 id/title（ConcernData 只有
      // postData/recommendUserList），缺 threadList 的分支必然被
      // 「tid 与 title 双空」跳过 —— 这里同判，不产出空卡。
      guard container.hasThreadList else { continue }
      let thread = container.threadList
      guard thread.id != 0 || thread.threadID != 0 || !thread.title.isEmpty else { continue }
      // author 取首个有值的来源：ConcernData 无 author 字段，
      // 取到的就是 thread 自带的 author，因此行字典无需二次覆盖。
      var row = threadRow(thread)
      // 公开动态（关注页/动态页）同样用「吧头像 + 吧名」，与推荐流一致。
      applyForumIdentity(&row)
      let type = (row["isVideo"] as? Bool) == true ? "video_thread" : "thread"
      items.append(["type": type, "threadInfo": row])
    }
    return TiebaFeedUserLikeBox(
      items: items,
      pageTag: data.pageTag,
      hasMore: data.hasMore_p == 1,
      requestUnix: NSNumber(value: Double(data.requestUnix))
    )
  }

  // MARK: 热榜（HotThreadListResponseData → 话题 / 分类 tab / 帖子）

  static func hotList(_ response: Tieba_HotThreadList_HotThreadListResponse) -> TiebaFeedHotBox {
    guard response.hasData else {
      return TiebaFeedHotBox(topics: [], tabs: [], threads: [], hasMoreTopics: false)
    }
    let root = response.data

    var topics: [TiebaFeedAPI.Hot.Topic] = []
    for item in root.topicList {
      // 旧实现：topicId 缺省（0）时 String 得 ""，再被 !id.isEmpty 过滤 —— 同判。
      guard item.topicID != 0, !item.topicName.isEmpty else { continue }
      topics.append(TiebaFeedAPI.Hot.Topic(id: String(item.topicID), name: item.topicName))
    }

    var tabs: [TiebaFeedAPI.Hot.Tab] = []
    for item in root.hotThreadTabInfo {
      guard !item.tabCode.isEmpty, !item.tabName.isEmpty else { continue }
      tabs.append(TiebaFeedAPI.Hot.Tab(code: item.tabCode, name: item.tabName))
    }

    var threads: [TiebaFeedAPI.Hot.Thread] = []
    for item in root.threadInfo {
      var row = threadRow(item)
      guard !row.isEmpty else { continue }
      // 吧名/吧头像兜底（同 TiebaFeedRowBuilder.make：热榜行同样缺 avatar）。
      let forum = TiebaFeedRowFallback.resolve(row)
      if !forum.name.isEmpty { row["forumName"] = forum.name }
      if !forum.avatar.isEmpty { row["forumAvatar"] = forum.avatar }
      var thread = TiebaFeedAPI.Hot.Thread(row: row)
      thread.hotNum = Double(item.hotNum)
      thread.agreeNum = zanValue(item)
      threads.append(thread)
    }
    // 话题只展示前 8 个（与旧页 slice(0, 8) 同）。
    return TiebaFeedHotBox(
      topics: topics,
      tabs: tabs,
      threads: threads,
      hasMoreTopics: topics.count > 8
    )
  }

  // MARK: - ThreadInfo → 行字典（逐字段对齐 mapProtoThread）

  static func threadRow(_ thread: Tieba_ThreadInfo) -> [String: Any] {
    var out: [String: Any] = [:]
    let hasAuthor = thread.hasAuthor
    let author = thread.author
    out["id"] = thread.id != 0 ? String(thread.id) : idString(thread.threadID)
    out["isAd"] = thread.hasAlaInfo
    // 不能拿 id 兜 threadId（推荐里的回复卡 id 是回复 pid，见 mapper 注释）。
    out["threadId"] = idString(thread.threadID)
    out["firstPostId"] = idString(thread.firstPostID)
    out["postId"] = idString(thread.postID)
    out["isDeleted"] = thread.isDeleted != 0
    out["title"] = thread.title
    out["forumId"] = forumId(thread)
    out["forumName"] = forumName(thread)
    out["forumAvatar"] = thread.hasForumInfo ? thread.forumInfo.avatar : ""
    out["authorId"] = thread.authorID != 0
      ? String(thread.authorID)
      : (hasAuthor ? idString(author.id) : "")
    out["authorName"] = hasAuthor ? author.name : ""
    out["authorNameShow"] = hasAuthor ? (author.nameShow.isEmpty ? author.name : author.nameShow) : ""
    out["authorPortrait"] = hasAuthor ? author.portrait : ""
    out["authorLevelId"] = NSNumber(value: Double(hasAuthor ? author.levelID : 0))
    // ThreadInfo 无 ipLocation 字段，顶层兜底恒空，唯一来源是 author.ip。
    out["authorIP"] = hasAuthor ? author.ip : ""
    out["replyNum"] = NSNumber(value: Double(thread.replyNum))
    out["viewNum"] = NSNumber(value: Double(thread.viewNum))
    out["lastTime"] = NSNumber(value: lastTimeMillis(thread))
    out["createTime"] = NSNumber(value: TiebaViewModelMapper.toMillis(Double(thread.createTime)))
    out["isTop"] = thread.isTop == 1
    out["isGood"] = thread.isGood == 1
    // 历史实现还看 mediaList 里 type == "video"；生成类型的 Media.type 是数字图片
    // 类型、无 vsrc 字段，mapMediaList 对同一份 JSON 也判不出视频 —— 视频只由
    // videoInfo 消息表达，两边等价。
    out["isVideo"] = thread.hasVideoInfo
    out["mediaList"] = mediaRows(thread.media)
    out["abstract"] = thread.abstract.map(\.text).joined()
    out["zanNum"] = NSNumber(value: zanValue(thread))
    out["shareNum"] = NSNumber(value: Double(thread.shareNum))
    out["hasAgree"] = thread.hasAgree && thread.agree.hasAgree_p == 1
    out["isShareThread"] = thread.isShareThread == 1
    if thread.hasOriginThreadInfo {
      out["originThreadInfo"] = originRow(thread.originThreadInfo)
    }
    return out
  }

  /// 原帖引用卡字典：content 空时退化成 ""（与服务端缺键同形），
  /// 非空时原样透传 PbContent 数组（数字 type 保持服务端原样，不改写类型）。
  private static func originRow(_ origin: Tieba_OriginThreadInfo) -> [String: Any] {
    var row: [String: Any] = [:]
    row["title"] = origin.title
    if origin.content.isEmpty {
      row["content"] = ""
    } else {
      row["content"] = origin.content.map(contentRow)
    }
    row["forumName"] = origin.fname
    row["threadId"] = origin.tid
    row["isDeleted"] = origin.isDeleted != 0
    row["media"] = mediaRows(origin.media)
    return row
  }

  private static func contentRow(_ segment: Tieba_PbContent) -> [String: Any] {
    var row: [String: Any] = [:]
    // proto 默认值字段不写键（保持与服务端缺键形状一致）。
    if segment.type != 0 { row["type"] = NSNumber(value: segment.type) }
    if !segment.text.isEmpty { row["text"] = segment.text }
    if !segment.c.isEmpty { row["c"] = segment.c }
    return row
  }

  // MARK: - 媒体（proto 字段子集）

  static func mediaRows(_ medias: [Tieba_Media]) -> [[String: Any]] {
    var rows: [[String: Any]] = []
    for media in medias {
      // src 的兜底顺序：bigPic → srcPic → originPic（proto 无 bigSrc/src 字段）。
      let src = httpsURL(firstNonEmpty(media.bigPic, media.srcPic, media.originPic))
      guard !src.isEmpty else { continue }
      var row: [String: Any] = [:]
      row["type"] = "image"
      row["src"] = src
      let originSrc = httpsURL(firstNonEmpty(media.originPic, media.bigPic))
      if !originSrc.isEmpty { row["originSrc"] = originSrc }
      if !media.srcPic.isEmpty, media.srcPic != media.bigPic {
        let small = httpsURL(media.srcPic)
        if !small.isEmpty { row["smallSrc"] = small }
      }
      // 宽高 0/NaN → 300（占位宽高，避免布局按 0 塌陷）。
      row["width"] = NSNumber(value: media.width == 0 ? 300 : Double(media.width))
      row["height"] = NSNumber(value: media.height == 0 ? 300 : Double(media.height))
      row["isLongPic"] = media.isLongPic == 1
      row["showOriginalBtn"] = media.showOriginalBtn == 1
      rows.append(row)
    }
    return rows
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

