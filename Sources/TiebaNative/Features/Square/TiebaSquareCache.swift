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

  private var cache = TiebaLRUCache<String, Entry>(maxEntries: 48)
  private var memoryWarningObserver: NSObjectProtocol?

  init() {
    // 内存告警：页面列表缓存可重建，主动释放避免大列表常驻。
    memoryWarningObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didReceiveMemoryWarningNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.removeAll() }
    }
  }

  isolated deinit {
    if let memoryWarningObserver {
      NotificationCenter.default.removeObserver(memoryWarningObserver)
    }
  }

  func entry(for key: String) -> Entry? {
    cache.value(forKey: key)
  }

  func store(_ entry: Entry, for key: String) {
    cache.insert(entry, forKey: key)
  }

  func updateOffset(_ offsetY: CGFloat, for key: String) {
    _ = cache.updateExisting(forKey: key) { $0.offsetY = offsetY }
  }

  func removeAll() {
    cache.removeAll()
  }

  /// 删掉满足条件的条目（切号/登出后清掉其它账号缓存）。
  func removeEntries(where shouldRemove: (String) -> Bool) {
    cache.removeEntries(where: shouldRemove)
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

  /// 只保留指定账号的缓存（空串 = 未登录）；切号/登出时调用。
  static func discardAccounts(except uid: String) {
    let prefix = (uid.isEmpty ? "anon" : uid) + "\u{1F}"
    forums.removeEntries { !$0.hasPrefix(prefix) }
    rank.removeEntries { !$0.hasPrefix(prefix) }
  }
}
