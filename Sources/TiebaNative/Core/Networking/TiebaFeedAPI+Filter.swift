// TiebaFeedAPI 的信息流过滤（纯强类型 TiebaTypedFeedItem，零 [String: Any]）
import Foundation

/// 信息流过滤：广告/直播开关 + 屏蔽词/屏蔽用户。
enum TiebaFeedFilter {
  static func visible(_ items: [TiebaTypedFeedItem], filterAds: Bool) -> [TiebaTypedFeedItem] {
    let filter = TiebaPostBlockFilter.load()
    let filterDeleted = TiebaPreferenceSnapshot.bool("filterDeletedThreads", default: true)
    let filterReply = TiebaPreferenceSnapshot.bool("filterReplyFeedCards", default: true)
    return items.filter { item in
      isVisible(item, filterAds: filterAds, filterDeleted: filterDeleted, filterReply: filterReply, filter: filter)
    }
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
    }
    if !filter.users.isEmpty {
      if filter.isUserBlocked(uid: item.authorId, name: item.authorName) { return false }
    }
    return true
  }
}
