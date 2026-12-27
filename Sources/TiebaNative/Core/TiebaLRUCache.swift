// 通用 LRU 缓存（Foundation-only，可单测）。
//
// 供消息页 / 广场页的进程内 SWR 页面缓存共用：最近访问的条目留在表内，
// 超出容量时按最久未使用顺序淘汰。内存告警监听与 @MainActor 隔离由各缓存
// 包装层负责（本文件不触碰 UIKit，也不做线程同步）。
import Foundation

struct TiebaLRUCache<Key: Hashable, Value> {
  /// 容量上限（至少 1）。
  let maxEntries: Int
  /// 键按「最久未使用 → 最近使用」排列。
  private(set) var order: [Key] = []
  private(set) var storage: [Key: Value] = [:]

  init(maxEntries: Int) {
    self.maxEntries = max(1, maxEntries)
  }

  var count: Int { storage.count }
  var isEmpty: Bool { storage.isEmpty }

  /// 读取并刷新最近使用顺序（不存在的键不改变顺序）。
  mutating func value(forKey key: Key) -> Value? {
    guard let value = storage[key] else { return nil }
    touch(key)
    return value
  }

  /// 只读查询（不刷新使用顺序）。
  func peek(_ key: Key) -> Value? { storage[key] }

  /// 写入并刷新使用顺序；超过容量时淘汰最久未使用的条目。
  mutating func insert(_ value: Value, forKey key: Key) {
    storage[key] = value
    touch(key)
    while storage.count > maxEntries, let oldest = order.first {
      order.removeFirst()
      storage.removeValue(forKey: oldest)
    }
  }

  /// 原地更新已存在条目（不改变使用顺序），返回是否命中。
  @discardableResult
  mutating func updateExisting(forKey key: Key, _ body: (inout Value) -> Void) -> Bool {
    guard var value = storage[key] else { return false }
    body(&value)
    storage[key] = value
    return true
  }

  mutating func removeValue(forKey key: Key) {
    guard storage.removeValue(forKey: key) != nil else { return }
    order.removeAll { $0 == key }
  }

  mutating func removeAll() {
    storage.removeAll()
    order.removeAll()
  }

  /// 删除满足条件的条目并保持其余条目的使用顺序。
  mutating func removeEntries(where shouldRemove: (Key) -> Bool) {
    guard !storage.isEmpty else { return }
    let removed = storage.keys.filter(shouldRemove)
    guard !removed.isEmpty else { return }
    for key in removed { storage.removeValue(forKey: key) }
    order.removeAll(where: shouldRemove)
  }

  private mutating func touch(_ key: Key) {
    if let index = order.firstIndex(of: key) {
      order.remove(at: index)
    }
    order.append(key)
  }
}
