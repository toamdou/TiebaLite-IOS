// 消息根屏（TiebaNotificationsViewController）的分页契约。
//
// F-G：消息中心三段 = 回复我的 / 提到我的 / 收到的赞。前两段是
// TiebaMessageListViewController（页码分页），第三段是 TiebaAgreesViewController
// （get_agrees 游标分页，TiebaMessageExtraAPI）。根屏只依赖本协议，不再把页写死成
// 具体类型，后续再加只读私信页等同样套路。
import UIKit

@MainActor
protocol TiebaMessagePage: UIViewController {
  /// 首次加载 / 段切回前台时补拉。
  func loadIfNeeded()
  /// 段切到前台：陈旧判断 + 页度量被挤出时重推。
  func handleBecameVisible()
  /// 底栏重复点击 / tab 重按：回顶并刷新。
  func refreshFromReselect()
  /// trackedScrollView 解析（根屏把唯一滚动名额交给当前页）。
  func resolvedTrackedScrollView() -> UIScrollView?
  /// 主题切换（跟随系统时实时生效）：页内自绘色需重取重刷。
  func screenThemeDidChange()
}

extension TiebaMessageListViewController: TiebaMessagePage {}

/// 消息页进程内 SWR 缓存（按当前登录 uid + tab/页隔离，仅主线程读写）。
@MainActor
final class TiebaMessagePageCache<Item> {
  struct Entry {
    var items: [Item]
    var hasMore: Bool
    var nextPage: Int
    var cursor: Int64
    var lastLoadedAt: Date
    var offsetY: CGFloat?
  }

  private var storage: [String: Entry] = [:]

  static func key(uid: String, tab: String) -> String {
    (uid.isEmpty ? "anon" : uid) + "\u{1F}" + tab
  }

  func entry(for key: String) -> Entry? { storage[key] }

  func store(_ entry: Entry, for key: String) { storage[key] = entry }

  func updateOffset(_ offsetY: CGFloat, for key: String) {
    guard var entry = storage[key] else { return }
    entry.offsetY = offsetY
    storage[key] = entry
  }

  func removeAll() { storage.removeAll() }
}

@MainActor
enum TiebaMessageCaches {
  static let list = TiebaMessagePageCache<TiebaMessageItem>()
  static let agrees = TiebaMessagePageCache<TiebaMessageExtraAPI.AgreeItem>()

  static func currentUID() -> String { TiebaBackgroundSnapshot.shared.uid }

  /// 清除全部数据时调用（设置页「清除全部数据」）。
  static func clearAll() {
    list.removeAll()
    agrees.removeAll()
  }
}
