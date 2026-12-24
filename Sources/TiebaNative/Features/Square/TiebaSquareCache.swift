// 广场两页（找吧 / 签到榜）的进程内 SWR 缓存。
//
// 按「当前登录 uid + 分类/目录/周期」隔离；仅主线程读写。缓存只保留最近一次成功
// 列表结果与滚动位置，用于切回/重进时先铺内容再后台回源，避免每次切换都回到骨架屏。
import UIKit

@MainActor
final class TiebaSquarePageCache<Item> {
  struct Entry {
    var items: [Item]
    var hasMore: Bool
    var page: Int
    var lastLoadedAt: Date
    var offsetY: CGFloat?
  }

  private let maxEntries = 48
  private var storage: [String: Entry] = [:]
  private var order: [String] = []

  func entry(for key: String) -> Entry? {
    guard let entry = storage[key] else { return nil }
    touch(key)
    return entry
  }

  func store(_ entry: Entry, for key: String) {
    storage[key] = entry
    touch(key)
    while storage.count > maxEntries, let oldest = order.first {
      order.removeFirst()
      storage.removeValue(forKey: oldest)
    }
  }

  func updateOffset(_ offsetY: CGFloat, for key: String) {
    guard var entry = storage[key] else { return }
    entry.offsetY = offsetY
    storage[key] = entry
  }

  func removeAll() {
    storage.removeAll()
    order.removeAll()
  }

  private func touch(_ key: String) {
    if let index = order.firstIndex(of: key) { order.remove(at: index) }
    order.append(key)
  }
}

@MainActor
enum TiebaSquareCaches {
  static let forums = TiebaSquarePageCache<TiebaSquareAPI.SquareForum>()
  static let rank = TiebaSquarePageCache<TiebaSquareAPI.RankForum>()

  static func currentUID() -> String {
    TiebaBackgroundSnapshot.shared.uid
  }

  static func key(uid: String, scope: String) -> String {
    (uid.isEmpty ? "anon" : uid) + "\u{1F}" + scope
  }

  /// 清除全部数据时调用（设置页「清除全部数据」）。
  static func clearAll() {
    forums.removeAll()
    rank.removeAll()
  }
}
