// TiebaLite — O(1) LRU 核心（Foundation-only，可单测）
//
// 高频行/页缓存专用：Dictionary（键 → 节点）+ 双向链表（仅未 pin 节点参与淘汰），
// 查询 / 写入 / 读取刷新 / 淘汰 / trim 全部均摊 O(1)；**不维护顺序数组**，不调用
// firstIndex / removeFirst / sort / min，也避免在容量满后每次插入扫描全表。
//
// 约束与契约：
//   - 数量上限 `maxCount` + 可选成本上限 `maxCost` 联合限制；成本只做记账/淘汰，
//     不关心 Value 是什么类型（UI 模型或轻量页记录均可）。
//   - pin/unpin/setPinnedKeys：被 pin 的键永不参与淘汰；未 pin 可用条目不足时允许
//     暂时超过上限（宁可多留，不可删正在显示的内容）。pin 是键级登记，允许先 pin
//     再 insert（供可见窗口在后台测量完成前声明保护），unpin 后回到未 pin 链表 MRU。
//   - 插入 / trim / removeAll 会**返回被移出缓存的 (key, value) 对**（含同键覆盖时
//     被替换的旧值），调用方应在释放锁之后再丢弃返回值，避免持锁销毁大型模型。
//   - 本类型不做线程同步；由调用方（TiebaRowStore / TiebaPageStore）在锁内使用。
//     因此也不声明 Sendable。
import Foundation

/// 双向链表节点：仅在未 pin 时挂在 LRU 链表上（head = MRU，tail = LRU 淘汰位）。
/// prev 用 weak 断开环，避免链表自持；next 强持有保证从 head 可遍历整条链。
private final class TiebaO1LRUNode<Key: Hashable, Value> {
  let key: Key
  var value: Value
  var cost: Int
  var isPinned: Bool
  weak var prev: TiebaO1LRUNode<Key, Value>?
  var next: TiebaO1LRUNode<Key, Value>?

  init(key: Key, value: Value, cost: Int, isPinned: Bool) {
    self.key = key
    self.value = value
    self.cost = cost
    self.isPinned = isPinned
  }
}

public final class TiebaO1LRUCache<Key: Hashable, Value> {
  /// 数量上限（≥ 0；为 0 时未 pin 条目插入即被淘汰）。
  public let maxCount: Int
  /// 成本上限（nil = 不限制）。
  public let maxCost: Int?

  private var entries: [Key: TiebaO1LRUNode<Key, Value>] = [:]
  /// 未 pin 条目的 MRU 端 / LRU 端。
  private var head: TiebaO1LRUNode<Key, Value>?
  private var tail: TiebaO1LRUNode<Key, Value>?
  /// 键级 pin 登记（可比 entries 多：允许先 pin 再插入）。
  private var pinnedKeys: Set<Key> = []
  /// 当前**已存入**且被 pin 的条目数（不含仅登记的缺席键）。
  private var pinnedEntryCount = 0
  private var costSum = 0

  public init(maxCount: Int, maxCost: Int? = nil) {
    self.maxCount = max(0, maxCount)
    self.maxCost = maxCost.map { max(0, $0) }
  }

  // MARK: - 读

  public var count: Int { entries.count }
  public var isEmpty: Bool { entries.isEmpty }
  /// 已存入且被 pin 的条目数（用于容量核算；不等于仅登记键数）。
  public var pinnedCount: Int { pinnedEntryCount }
  public var totalCost: Int { costSum }
  /// 当前所有键（字典序，仅供内外自省/同步 pin 状态；不承诺顺序）。
  public var keys: [Key] { Array(entries.keys) }

  /// 只读探测：不刷新使用顺序。
  public func peek(_ key: Key) -> Value? {
    entries[key]?.value
  }

  /// 读取并刷新使用顺序（read-touch）；不存在的键不改变状态。
  public func value(forKey key: Key) -> Value? {
    guard let node = entries[key] else { return nil }
    if !node.isPinned {
      moveToHead(node)
    }
    return node.value
  }

  public func isPinned(_ key: Key) -> Bool {
    pinnedKeys.contains(key)
  }

  public func cost(forKey key: Key) -> Int? {
    entries[key]?.cost
  }

  // MARK: - pin / unpin

  /// 标记键为受保护（若条目已存在则立刻移出可淘汰链表；不存在也登记，后续 insert 生效）。
  public func pin(_ key: Key) {
    pinnedKeys.insert(key)
    guard let node = entries[key], !node.isPinned else { return }
    detachUnpinned(node)
    node.isPinned = true
    pinnedEntryCount += 1
  }

  /// 解除保护；若条目已存在则回到未 pin 链表 MRU 端（保留值，之后可正常淘汰）。
  public func unpin(_ key: Key) {
    pinnedKeys.remove(key)
    guard let node = entries[key], node.isPinned else { return }
    node.isPinned = false
    pinnedEntryCount -= 1
    insertAtHead(node)
  }

  /// 整体替换受保护键集合（新增的 pin、缺席的 unpin；保留既有条目与值）。
  public func setPinnedKeys<S: Sequence>(_ keys: S) where S.Element == Key {
    let next = Set(keys)
    let removed = pinnedKeys.subtracting(next)
    for key in removed {
      unpin(key)
    }
    for key in next where !pinnedKeys.contains(key) {
      pin(key)
    }
    pinnedKeys = next
  }

  // MARK: - 写 / 淘汰

  /// 写入并刷新使用顺序；超过数量/成本上限时从 LRU 端淘汰未 pin 条目。
  ///
  /// 返回本次从缓存中移出的 `(key, value)`：若同键被覆盖，第一项是旧值（同 key，
  /// 随后缓存里仍是新值）；之后是容量/成本淘汰的条目。调用方可在解锁后统一丢弃。
  @discardableResult
  public func insert(
    _ value: Value,
    forKey key: Key,
    cost: Int = 1,
    pinned: Bool = false
  ) -> [(key: Key, value: Value)] {
    let safeCost = max(0, cost)
    var displaced: [(key: Key, value: Value)] = []
    if let node = entries[key] {
      displaced.append((key, node.value))
      costSum -= node.cost
      node.value = value
      node.cost = safeCost
      costSum += safeCost
      if pinned {
        pinnedKeys.insert(key)
        if !node.isPinned {
          detachUnpinned(node)
          node.isPinned = true
          pinnedEntryCount += 1
        }
      }
      if !node.isPinned {
        moveToHead(node)
      }
    } else {
      let shouldPin = pinned || pinnedKeys.contains(key)
      if pinned {
        pinnedKeys.insert(key)
      }
      let node = TiebaO1LRUNode(
        key: key,
        value: value,
        cost: safeCost,
        isPinned: shouldPin
      )
      entries[key] = node
      costSum += safeCost
      if shouldPin {
        pinnedEntryCount += 1
      } else {
        insertAtHead(node)
      }
    }
    evictOverflow(into: &displaced)
    return displaced
  }

  /// 原地更新已有条目（不改使用顺序、不改 pin 状态）；命中返回 true。
  @discardableResult
  public func updateExisting(forKey key: Key, _ body: (inout Value) -> Void) -> Bool {
    guard let node = entries[key] else { return false }
    body(&node.value)
    return true
  }

  /// 移除指定键（同时清除其 pin 登记）；返回被移出的值。
  @discardableResult
  public func removeValue(forKey key: Key) -> Value? {
    pinnedKeys.remove(key)
    guard let node = entries[key] else { return nil }
    return removeNode(node).value
  }

  /// 清空全部条目，返回被移出的 `(key, value)`。默认同时清除 pin 登记；
  /// `keepingPins: true` 时保留键级 pin（可见窗口在整表重测期间仍受保护）。
  @discardableResult
  public func removeAll(keepingPins: Bool = false) -> [(key: Key, value: Value)] {
    var displaced: [(key: Key, value: Value)] = []
    displaced.reserveCapacity(entries.count)
    for (key, node) in entries {
      displaced.append((key, node.value))
      node.prev = nil
      node.next = nil
      node.isPinned = false
    }
    entries.removeAll()
    head = nil
    tail = nil
    costSum = 0
    pinnedEntryCount = 0
    if !keepingPins {
      pinnedKeys.removeAll()
    }
    return displaced
  }

  /// 裁到最多 `limit` 条：从 LRU 端淘汰未 pin 条目；pin 条目全部保留
  /// （pin 条目比 limit 多时允许暂时超上限）。返回被淘汰的 `(key, value)`。
  @discardableResult
  public func trim(toCount limit: Int) -> [(key: Key, value: Value)] {
    let target = max(0, limit)
    var evicted: [(key: Key, value: Value)] = []
    while entries.count > target, let victim = tail {
      evicted.append(removeNode(victim))
    }
    return evicted
  }

  /// 裁到总成本不超过 `limit`：同上，pin 条目不参与淘汰。
  @discardableResult
  public func trim(toCost limit: Int) -> [(key: Key, value: Value)] {
    let target = max(0, limit)
    var evicted: [(key: Key, value: Value)] = []
    while costSum > target, let victim = tail {
      evicted.append(removeNode(victim))
    }
    return evicted
  }

  // MARK: - 链表与淘汰（全部 O(1)）

  private func evictOverflow(into evicted: inout [(key: Key, value: Value)]) {
    while entries.count > maxCount || (maxCost.map { costSum > $0 } ?? false) {
      guard let victim = tail else { break }
      evicted.append(removeNode(victim))
    }
  }

  private func removeNode(_ node: TiebaO1LRUNode<Key, Value>) -> (key: Key, value: Value) {
    if node.isPinned {
      node.isPinned = false
      pinnedEntryCount -= 1
    } else {
      detachUnpinned(node)
    }
    entries.removeValue(forKey: node.key)
    costSum -= node.cost
    let removed = (key: node.key, value: node.value)
    node.prev = nil
    node.next = nil
    return removed
  }

  private func insertAtHead(_ node: TiebaO1LRUNode<Key, Value>) {
    node.prev = nil
    node.next = head
    head?.prev = node
    head = node
    if tail == nil {
      tail = node
    }
  }

  private func detachUnpinned(_ node: TiebaO1LRUNode<Key, Value>) {
    let previous = node.prev
    let next = node.next
    previous?.next = next
    next?.prev = previous
    if head === node {
      head = next
    }
    if tail === node {
      tail = previous
    }
    node.prev = nil
    node.next = nil
  }

  private func moveToHead(_ node: TiebaO1LRUNode<Key, Value>) {
    guard head !== node else { return }
    detachUnpinned(node)
    insertAtHead(node)
  }
}
