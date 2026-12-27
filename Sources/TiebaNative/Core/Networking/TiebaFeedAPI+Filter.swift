// TiebaFeedAPI 的信息流过滤（纯强类型 TiebaTypedFeedItem，零 [String: Any]）
import Foundation

/// 信息流过滤：广告/直播开关 + 屏蔽词/屏蔽用户。
enum TiebaFeedFilter {
  static func visible(_ items: [TiebaTypedFeedItem], filterAds: Bool) -> [TiebaTypedFeedItem] {
    let filter = TiebaPostBlockFilter.load()
    let filterDeleted = TiebaPreferenceSnapshot.bool("filterDeletedThreads", default: true)
    let filterReply = TiebaPreferenceSnapshot.bool("filterReplyFeedCards", default: true)
    return items.compactMap { item in
      guard isVisible(item, filterAds: filterAds, filterDeleted: filterDeleted, filterReply: filterReply, filter: filter) else { return nil }
      return sanitized(item)
    }
  }

  static func sanitized(_ item: TiebaTypedFeedItem) -> TiebaTypedFeedItem {
    guard item.isDeleted || item.originThread?.isDeleted == true else { return item }
    var result = item
    result.mediaList = []
    result.videoPoster = ""
    result.isVideo = false
    result.originThread = item.isDeleted ? nil : TiebaTypedOriginThread(isDeleted: true)
    result.isShareThread = !item.isDeleted
    result.title = item.isDeleted ? "帖子已删除" : ""
    if item.isDeleted || result.abstractText == item.originThread?.contentText || result.abstractText == item.originThread?.title {
      result.abstractText = ""
    }
    return result
  }

  static func isVisible(
    _ item: TiebaTypedFeedItem,
    filterAds: Bool,
    filterDeleted: Bool = TiebaPreferenceSnapshot.bool("filterDeletedThreads", default: true),
    filterReply: Bool = TiebaPreferenceSnapshot.bool("filterReplyFeedCards", default: true),
    filter: TiebaPostBlockFilter = TiebaPostBlockFilter.load()
  ) -> Bool {
    if filterAds, item.isAd { return false }
    if filterDeleted, (item.isDeleted || item.originThread?.isDeleted == true) { return false }
    if filterReply, (item.title.hasPrefix("回复：") || item.title.hasPrefix("回复:")) { return false }
    if !filter.isEmpty {
      let text = "\(item.title) \(item.abstractText)"
      if filter.isContentBlocked(text) { return false }
      if let origin = item.originThread, filter.isContentBlocked("\(origin.title) \(origin.contentText)") { return false }
    }
    if !filter.users.isEmpty {
      if filter.isUserBlocked(uid: item.authorId, name: item.authorName) { return false }
      if let origin = item.originThread,
         filter.isUserBlocked(uid: origin.authorId ?? "", name: origin.authorName ?? "") { return false }
    }
    return true
  }
}
