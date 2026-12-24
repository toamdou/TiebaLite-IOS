// 消息中心数据访问：
// /c/s/msg 计数 + replyme / atme / agreeme 三类列表（signed 通道，pn 从 0 起）。
// 行字典 = TiebaSimpleRows 的 message 变体（键名与旧 MessageRow 同源）。
import Foundation
import UIKit
import UserNotifications

struct TiebaNotificationCounts {
  var reply = 0
  var at = 0
  var agree = 0
  var total: Int { reply + at + agree }
}

enum TiebaMessageTab: String, CaseIterable {
  case reply
  case at
  case agree

  var title: String {
    switch self {
    case .reply: return "回复我的"
    case .at: return "提到我的"
    case .agree: return "赞我的"
    }
  }

  var path: String {
    switch self {
    case .reply: return "/c/u/feed/replyme"
    case .at: return "/c/u/feed/atme"
    case .agree: return "/c/u/feed/agreeme"
    }
  }

  var emptyTitle: String {
    switch self {
    case .reply: return "暂无回复"
    case .at: return "暂无@提到我"
    case .agree: return "暂无收到的赞"
    }
  }

  var emptyDescription: String {
    switch self {
    case .reply: return "还没有人回复你的贴子"
    case .at: return "暂时没有 @你 的内容"
    case .agree: return "你收到的赞会显示在这里"
    }
  }
}

struct TiebaMessageItem {
  var id = ""
  var tab: TiebaMessageTab = .reply
  var fromUserId = ""
  var fromUserName = ""
  var fromUserPortrait = ""
  var threadId = ""
  var threadTitle = ""
  var postId = ""
  var content = ""
  /// 毫秒（服务端秒级 ×1000，已是毫秒原样）。
  var createTime: Double = 0
  var isRead = false
}

enum TiebaMessageAPI {
  /// 未读计数：POST /c/s/msg（bookmark=1）。计数在顶层 message 对象
  /// （replyme/atme/agreeme），兼容 data 包装与平铺三种形状。
  static func counts() async throws -> TiebaNotificationCounts {
    let uid = TiebaBackgroundSnapshot.shared.uid
    let response = try await TiebaNativeClient.shared.postForm(
      urlString: "https://c.tieba.baidu.com/c/s/msg",
      fields: ["bookmark": "1"],
      includeCommon: true,
      includeSign: true,
      requestId: "native-msg-\(UUID().uuidString)",
      timeout: 15,
      coalescingKey: "msg-counts|\(uid)",
      retryRead: true
    )
    // postForm 只解 JSON、不判错误信封：失败/未登录响应若当成功解析会把计数当 0，
    // 随后 markSeen 清掉角标与未读基线。先按统一错误层判错（与签名 JSON 通道一致）。
    try TiebaViewModelMapper.assertProtoSuccess(response)
    let raw = (response["message"] as? [String: Any])
      ?? (response["data"] as? [String: Any])
      ?? response
    func count(_ key: String, _ alt: String) -> Int {
      max(TiebaJSON.intValue(raw[key] ?? raw[alt]) ?? 0, 0)
    }
    var counts = TiebaNotificationCounts()
    counts.reply = count("replyme", "reply")
    counts.at = count("atme", "at")
    counts.agree = count("agreeme", "agree")
    return counts
  }

  /// 分类列表：pn 从 0 起（hasMore 只反映当前分类）。
  static func list(tab: TiebaMessageTab, pn: Int) async throws -> (items: [TiebaMessageItem], hasMore: Bool) {
    let safePn = max(pn, 0)
    let uid = TiebaBackgroundSnapshot.shared.uid
    let response = try await TiebaNativeClient.shared.postForm(
      urlString: "https://c.tieba.baidu.com\(tab.path)",
      fields: ["pn": String(safePn)],
      includeCommon: true,
      includeSign: true,
      requestId: "native-msg-\(tab.rawValue)-\(UUID().uuidString)",
      timeout: 15,
      coalescingKey: "msg-list|\(tab.rawValue)|\(safePn)|\(uid)",
      retryRead: true
    )
    // 同上：错误信封不能当成空列表/无更多页（否则错误被显示成「暂无回复」）。
    try TiebaViewModelMapper.assertProtoSuccess(response)
    let data = (response["data"] as? [String: Any]) ?? response
    let key = tab == .reply ? "reply_list" : (tab == .at ? "at_list" : "agree_list")
    let list = (data[key] as? [[String: Any]]) ?? (response[key] as? [[String: Any]]) ?? []
    return (list.map { mapItem($0, tab: tab) }, hasMore(response))
  }

  /// 页面出现时把当前计数写成通知基线（旧实现的重置基线：避免
  /// 已读过的增量再次提醒）+ 同步应用角标。
  static func markSeen(counts: TiebaNotificationCounts) {
    let uid = TiebaBackgroundSnapshot.shared.uid
    guard !uid.isEmpty else { return }
    // 后台轮询与前台共用这一份 UserDefaults 计数基线：上次已读计数被覆盖后，
    // 系统后台任务不会再为已看过的增量重复提醒，前台角标也据此重算。
    TiebaBackgroundSync.shared.setNotificationCounts(
      uid: uid,
      reply: counts.reply,
      at: counts.at,
      agree: counts.agree,
      total: counts.total
    )
    TiebaAppHooks.setTabBadge(index: TiebaTabIndex.notifications, text: counts.total > 99 ? "99+" : (counts.total > 0 ? String(counts.total) : ""))
    Task { try? await UNUserNotificationCenter.current().setBadgeCount(counts.total) }
  }

  /// 行字典（TiebaSimpleRows 的 message 变体；字号/色板键与旧 MessageRow 一致）。
  static func rowColors(
    tab: TiebaMessageTab,
    palette: TiebaSimpleRowPalette
  ) -> TiebaTypedSimpleRowColors {
    let icon = typeIcon(tab, palette: palette)
    let card = palette.base.card
    return TiebaTypedSimpleRowColors(
      bg: hex(card),
      unreadDotColor: hex(accessibleColor(palette.base.primary, on: card)),
      iconColor: hex(accessibleColor(icon.color, on: card))
    )
  }

  static func typedRow(for item: TiebaMessageItem, palette: TiebaSimpleRowPalette) -> TiebaTypedSimpleRow {
    typedRow(for: item, colors: rowColors(tab: item.tab, palette: palette))
  }

  static func typedRow(
    for item: TiebaMessageItem,
    colors: TiebaTypedSimpleRowColors
  ) -> TiebaTypedSimpleRow {
    let icon = typeIconName(item.tab)
    let unreadPrefix = item.isRead ? "" : "未读，"
    let displayName = item.fromUserName.isEmpty ? "贴吧用户" : item.fromUserName
    let displayContent = item.content.isEmpty ? "…" : item.content
    let time = TiebaTimeText.label(ms: item.createTime)
    let timeSuffix = time.isEmpty ? "" : "，\(time)"
    return TiebaTypedSimpleRow(
      variant: .message,
      a11y: "\(unreadPrefix)\(item.tab.title)，\(displayName)：\(displayContent)\(timeSuffix)",
      name: displayName,
      content: displayContent,
      threadTitle: item.threadTitle.isEmpty ? "" : "原帖：\(item.threadTitle)",
      time: time,
      avatar: TiebaSimpleRowParser.avatarURL(item.fromUserPortrait)?.absoluteString ?? "",
      avatarInitial: String(displayName.prefix(1)),
      icon: icon,
      isUnread: !item.isRead,
      iconSize: 13,
      contentLines: 2,
      nameSize: 15,
      nameWeight: 600,
      nameLineHeight: 20,
      contentSize: 15,
      contentWeight: 400,
      contentLineHeight: 20,
      threadTitleSize: 12,
      threadTitleWeight: 400,
      threadTitleLineHeight: 16,
      timeSize: 11,
      timeWeight: 400,
      timeLineHeight: 13,
      colors: colors
    )
  }

  private static func typeIconName(_ tab: TiebaMessageTab) -> String {
    switch tab {
    case .reply: return "arrowshape.turn.up.left.fill"
    case .at: return "at"
    case .agree: return "hand.thumbsup.fill"
    }
  }

  private static func typeIcon(_ tab: TiebaMessageTab, palette: TiebaSimpleRowPalette) -> (name: String, color: UIColor) {
    switch tab {
    case .reply: return (typeIconName(tab), palette.base.primary)
    case .at: return (typeIconName(tab), palette.base.warning)
    case .agree: return (typeIconName(tab), palette.success)
    }
  }

  /// 色板色在卡片底上的对比安全版本（小图标/未读点不再靠低对比系统色硬撑）。
  static func accessibleColor(_ color: UIColor, on background: UIColor) -> UIColor {
    let traits = UITraitCollection(
      userInterfaceStyle: TiebaChromeTheme.current.dark ? .dark : .light)
    return TiebaChromeTheme.accessibleForeground(
      from: color.resolvedColor(with: traits),
      on: background.resolvedColor(with: traits)
    )
  }

  /// 消息项映射：replyer 子对象优先，unread 是未读权威。
  private static func mapItem(_ raw: [String: Any], tab: TiebaMessageTab) -> TiebaMessageItem {
    var item = TiebaMessageItem()
    item.tab = tab
    let replyer = (raw["replyer"] as? [String: Any]) ?? (raw["replyer_info"] as? [String: Any]) ?? [:]
    let threadId = idText(raw["thread_id"] ?? raw["threadId"] ?? raw["tid"])
    let postId = idText(raw["post_id"] ?? raw["postId"] ?? raw["pid"])
    item.threadId = threadId
    item.postId = postId
    item.id = idText(raw["id"] ?? raw["reply_id"] ?? raw["msg_id"])
    if item.id.isEmpty {
      item.id = postId.isEmpty ? threadId : "\(threadId)_\(postId)"
    }
    item.fromUserId = idText(
      replyer["id"] ?? raw["user_id"] ?? raw["userId"] ?? raw["from_user_id"] ?? raw["fromUserId"] ?? raw["uid"]
    )
    item.fromUserName = text(
      replyer["name_show"] ?? replyer["name"] ?? raw["user_name"] ?? raw["userName"] ?? raw["name"]
    )
    item.fromUserPortrait = TiebaSimpleRowParser.cleanPortrait(text(
      replyer["portrait"] ?? raw["user_portrait"] ?? raw["userPortrait"] ?? raw["portrait"]
    ))
    item.threadTitle = plainSnippet(text(raw["thread_title"] ?? raw["threadTitle"] ?? raw["title"]))
    item.content = plainSnippet(text(raw["content"] ?? raw["reply_content"] ?? raw["replyContent"] ?? raw["summary"]))
    item.createTime = normalizedMillis(
      raw["time"] ?? raw["create_time"] ?? raw["createTime"] ?? raw["reply_time"] ?? raw["agree_time"]
    )
    // unread=true 表示未读；is_read/isRead=true 表示已读，两者语义相反，不能共用一个取反。
    if let unread = TiebaJSON.boolValue(raw["unread"]) {
      item.isRead = !unread
    } else if let isRead = TiebaJSON.boolValue(raw["is_read"] ?? raw["isRead"]) {
      item.isRead = isRead
    } else {
      item.isRead = true
    }
    return item
  }

  /// 服务端时间戳容错：秒归一为毫秒，非有限/非正/明显越界值归零（避免显示成刚发）。
  static func normalizedMillis(_ value: Any?) -> Double {
    guard let time = TiebaJSON.doubleValue(value), time.isFinite, time > 0 else { return 0 }
    let ms = time >= 100_000_000_000 ? time : time * 1000
    guard ms.isFinite, ms > 0, ms < 32_503_680_000_000 else { return 0 }
    return ms
  }

  /// 摘要/正文里的 HTML 标签与常见实体清理（保留原始空白，仅去除真正闭合的标签）。
  static func plainSnippet(_ raw: String) -> String {
    guard raw.contains("<") || raw.contains("&") else { return raw }
    var output = ""
    output.reserveCapacity(raw.count)
    var index = raw.startIndex
    while index < raw.endIndex {
      let character = raw[index]
      if character == "<", let close = raw[index...].firstIndex(of: ">") {
        let next = raw.index(after: index)
        if next < close {
          let head = raw[next]
          if head.isASCII, head.isLetter || head == "/" || head == "!" || head == "?" {
            index = raw.index(after: close)
            continue
          }
        }
      }
      output.append(character)
      index = raw.index(after: index)
    }
    guard output.contains("&") else { return output }
    for (entity, replacement) in snippetEntities {
      output = output.replacingOccurrences(
        of: entity, with: replacement, options: .caseInsensitive)
    }
    return output
  }

  private static let snippetEntities: [(String, String)] = [
    ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
    ("&#39;", "'"), ("&apos;", "'"), ("&hellip;", "…"), ("&mdash;", "—"),
    ("&ldquo;", "“"), ("&rdquo;", "”"), ("&middot;", "·"), ("&copy;", "©"),
    ("&amp;", "&"),
  ]

  /// 非空且非 0 的 ID 字段（字符串或数字）。
  private static func idText(_ value: Any?) -> String {
    let trimmed = text(value).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    if let numeric = Int64(trimmed), numeric <= 0 { return "" }
    return trimmed
  }

  private static func hasMore(_ raw: [String: Any]) -> Bool {
    let data = raw["data"] as? [String: Any]
    let value = (data?["page"] as? [String: Any])?["has_more"]
      ?? (raw["page"] as? [String: Any])?["has_more"]
      ?? data?["has_more"]
      ?? raw["has_more"]
    return TiebaJSON.boolValue(value) ?? false
  }

  /// 单值 → 非空串（列/字段可能是 text 或 number，统一走 TiebaJSON）。
  private static func text(_ value: Any?) -> String {
    TiebaJSON.stringValue(value) ?? ""
  }

  static func hex(_ color: UIColor) -> String {
    let traits = UITraitCollection(userInterfaceStyle: TiebaChromeTheme.current.dark ? .dark : .light)
    let resolved = color.resolvedColor(with: traits)
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
    if a >= 0.999 {
      return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }
    return String(format: "rgba(%d,%d,%d,%.2f)", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()), a)
  }
}
