// TiebaFeedAPI 的信息流过滤（自 TiebaFeedAPI.swift 按职责拆出，行为不变）。

import Foundation


/// 信息流过滤：广告/直播开关 + 屏蔽词/屏蔽用户。
enum TiebaFeedFilter {
  static func visible(_ items: [[String: Any]], filterAds: Bool) -> [[String: Any]] {
    // 一页一次：屏蔽词在这里预编译（此前逐行逐词现编 NSRegularExpression，
    // O(行×词) 次编译；正则只编一次）。
    // [算法审查 40 §4.E] 判据收敛：本页原来自己实现了一份「白名单放行 / 黑名单屏蔽 + 屏蔽用户」，
    // 现在直接用 TiebaPostBlockFilter（帖子行测量那条最热路径的同一张表）—— 同一规则一份实现。
    let filter = TiebaPostBlockFilter.load()
    return items.filter { item in
      guard let thread = item["threadInfo"] as? [String: Any] else { return true }
      if filterAds, TiebaViewModelMapper.isAdThreadInfo(thread) { return false }
      // 无效推荐卡（issue #14）：原帖/被推荐回复已被删除时，服务端仍把卡片下发，
      // 点进去只有「帖子已被删除」。这类卡对用户是无内容可看的噪声，默认隐藏；
      // 想看到服务端原样下发的卡片可在设置里关掉（filterDeletedThreads）。
      if TiebaPreferenceSnapshot.bool("filterDeletedThreads", default: true) {
        let origin = thread["originThreadInfo"] as? [String: Any]
        if (thread["isDeleted"] as? Bool) == true || (origin?["isDeleted"] as? Bool) == true {
          return false
        }
      }
      // 「回复：…」类推荐卡（推荐流把某条回复单独推出来）：卡片标题由服务端
      // 前缀「回复：」，点进去常只剩「帖子已被删除」（回复/原帖已删，服务端不填
      // is_deleted，上面的标记过滤抓不到）。issue #14 用户要求能过滤掉，做成开关
      // `filterReplyFeedCards`（默认开；关掉即恢复显示）。
      if TiebaPreferenceSnapshot.bool("filterReplyFeedCards", default: true) {
        let title = thread["title"] as? String ?? ""
        if title.hasPrefix("回复：") || title.hasPrefix("回复:") { return false }
      }
      if !filter.isEmpty {
        let text = "\(thread["title"] as? String ?? "") \(thread["abstract"] as? String ?? "")"
        if filter.isContentBlocked(text) { return false }
      }
      if !filter.users.isEmpty {
        let name = thread["authorName"] as? String ?? ""
        if filter.isUserBlocked(uid: thread["authorId"] as? String ?? "", name: name) {
          return false
        }
      }
      return true
    }
  }
}

