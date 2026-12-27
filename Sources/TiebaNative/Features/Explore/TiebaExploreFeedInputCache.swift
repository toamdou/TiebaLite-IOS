// 发现流控制器 · 增量行输入缓存（审计 §8.2）
//
// 缓存与 `TiebaExploreFeedViewController.items` 按索引一一对应：
//   · 翻页追加只构造新增尾部，复用既有前缀输入；
//   · 展开 / 已读 / 点赞只改受影响行的输入字段，不重建整表；
//   · 全局偏好、筛选替换、reload/seed/reset 由控制器显式失效后重建。
// 仅主线程（@MainActor 控制器）读写；值类型本身无共享状态，声明 Sendable 便于 Swift 6 检查。
import Foundation

nonisolated struct TiebaExploreFeedInputCache: Sendable {
  /// 与控制器 `items` 同序同长的行输入。
  private(set) var inputs: [TiebaTypedFeedRowInput] = []
  /// 最近一次构造输入时的全局选项/样式；变化即整表重建，避免旧偏好残留。
  private(set) var options: TiebaTypedFeedRowOptions?
  private(set) var forumStyle: Bool?
  /// 对齐时的 `itemsRevision`；任何未走缓存的 items 变更都会让此值失配并触发重建。
  private(set) var sourceRevision: UInt64?

  /// 单行状态更新的 O(1) 定位索引，避免每次展开/已读/点赞都线性扫描全部行。
  private var indicesByItemId: [String: [Int]] = [:]
  private var indicesByThreadTarget: [String: [Int]] = [:]

  var isEmpty: Bool { inputs.isEmpty }

  /// 丢弃全部缓存（全局变更 / 结构失配时调用）。
  mutating func invalidate() {
    inputs.removeAll(keepingCapacity: false)
    options = nil
    forumStyle = nil
    sourceRevision = nil
    indicesByItemId.removeAll(keepingCapacity: false)
    indicesByThreadTarget.removeAll(keepingCapacity: false)
  }

  /// O(1) 校验：数量、首尾 id、对齐代际与全局选项全部一致才复用缓存。
  func canReuse(
    itemCount: Int,
    firstItemId: String?,
    lastItemId: String?,
    sourceRevision: UInt64,
    options: TiebaTypedFeedRowOptions,
    forumStyle: Bool
  ) -> Bool {
    inputs.count == itemCount
      && self.sourceRevision == sourceRevision
      && inputs.first?.item.id == firstItemId
      && inputs.last?.item.id == lastItemId
      && self.options == options
      && self.forumStyle == forumStyle
  }

  /// 仅校验结构对齐（缓存增量更新前的守卫）：不改偏好，但若 items 发生未同步变更则拒绝写缓存。
  func isStructurallyAligned(
    itemCount: Int,
    firstItemId: String?,
    lastItemId: String?,
    sourceRevision: UInt64
  ) -> Bool {
    inputs.count == itemCount
      && self.sourceRevision == sourceRevision
      && inputs.first?.item.id == firstItemId
      && inputs.last?.item.id == lastItemId
  }

  mutating func markAligned(to revision: UInt64) {
    guard options != nil else { return }
    sourceRevision = revision
  }

  /// 全局重建：输入构造口径与旧 `makeTypedInputs()` 逐字段一致。
  mutating func replaceAll(
    items: [TiebaTypedFeedItem],
    options: TiebaTypedFeedRowOptions,
    forumStyle: Bool,
    scene: TiebaFeedScene,
    expandedIds: Set<String>,
    openedThreadIds: Set<String>,
    sourceRevision: UInt64
  ) {
    var built: [TiebaTypedFeedRowInput] = []
    built.reserveCapacity(items.count)
    var idMap: [String: [Int]] = [:]
    var targetMap: [String: [Int]] = [:]
    for (index, item) in items.enumerated() {
      let targetId = item.resolvedThreadTarget().threadId
      built.append(
        TiebaTypedFeedRowInput(
          item: item,
          options: options,
          expanded: expandedIds.contains(item.id),
          timeType: scene.timeType(read: openedThreadIds.contains(targetId)),
          forumStyle: forumStyle
        ))
      if !item.id.isEmpty {
        idMap[item.id, default: []].append(index)
      }
      if !targetId.isEmpty {
        targetMap[targetId, default: []].append(index)
      }
    }
    inputs = built
    indicesByItemId = idMap
    indicesByThreadTarget = targetMap
    self.options = options
    self.forumStyle = forumStyle
    self.sourceRevision = sourceRevision
  }

  /// 翻页追加：只为新增尾部构造输入，旧前缀直接复用。
  mutating func append(
    items newItems: [TiebaTypedFeedItem],
    options: TiebaTypedFeedRowOptions,
    forumStyle: Bool,
    scene: TiebaFeedScene,
    expandedIds: Set<String>,
    openedThreadIds: Set<String>,
    sourceRevision: UInt64
  ) {
    defer { self.sourceRevision = sourceRevision }
    guard !newItems.isEmpty else { return }
    let base = inputs.count
    inputs.reserveCapacity(base + newItems.count)
    for (offset, item) in newItems.enumerated() {
      let index = base + offset
      let targetId = item.resolvedThreadTarget().threadId
      inputs.append(
        TiebaTypedFeedRowInput(
          item: item,
          options: options,
          expanded: expandedIds.contains(item.id),
          timeType: scene.timeType(read: openedThreadIds.contains(targetId)),
          forumStyle: forumStyle
        ))
      if !item.id.isEmpty {
        indicesByItemId[item.id, default: []].append(index)
      }
      if !targetId.isEmpty {
        indicesByThreadTarget[targetId, default: []].append(index)
      }
    }
    self.options = options
    self.forumStyle = forumStyle
  }

  /// 展开状态切换：更新所有同 item.id 的输入（重复 id 也一并覆盖）。
  mutating func setExpanded(itemId: String, expanded: Bool) {
    guard let indices = indicesByItemId[itemId] else { return }
    for index in indices where inputs.indices.contains(index) {
      inputs[index].expanded = expanded
    }
  }

  /// 帖子打开（已读）：更新所有共享同一 thread target 的行输入 timeType。
  mutating func setTimeType(threadId: String, timeType: String) {
    guard let indices = indicesByThreadTarget[threadId] else { return }
    for index in indices where inputs.indices.contains(index) {
      inputs[index].timeType = timeType
    }
  }

  /// 点赞/取消/回滚：只改共享同一 thread target 的行 item 点赞字段，保留其余输入字段与选项。
  /// 返回发生变化的索引，调用方据此同步 `items` 中对应条目。
  @discardableResult
  mutating func applyThreadLikeChange(
    threadId: String,
    liked: Bool,
    count: Double
  ) -> [Int] {
    guard let indices = indicesByThreadTarget[threadId] else { return [] }
    var changed: [Int] = []
    for index in indices where inputs.indices.contains(index) {
      let item = inputs[index].item
      guard item.hasAgree != liked || item.zanNum != count else { continue }
      inputs[index].item.hasAgree = liked
      inputs[index].item.zanNum = count
      changed.append(index)
    }
    return changed
  }

  /// 单行 item 变更：只替换 item 内容，保留 options / expanded / timeType / forumStyle。
  mutating func updateItem(at index: Int, item: TiebaTypedFeedItem) {
    guard inputs.indices.contains(index) else { return }
    let oldItem = inputs[index].item
    let oldTarget = oldItem.resolvedThreadTarget().threadId
    let newTarget = item.resolvedThreadTarget().threadId
    inputs[index].item = item
    if oldItem.id != item.id || oldTarget != newTarget {
      rebuildIndexMaps()
    }
  }

  /// 删除行：从缓存中同步剔除对应输入（不重算其余输入）。
  mutating func removeItems(where predicate: (TiebaTypedFeedItem) -> Bool) {
    guard !inputs.isEmpty else { return }
    let previousCount = inputs.count
    inputs.removeAll { predicate($0.item) }
    guard inputs.count != previousCount else { return }
    rebuildIndexMaps()
  }

  private mutating func rebuildIndexMaps() {
    indicesByItemId.removeAll(keepingCapacity: true)
    indicesByThreadTarget.removeAll(keepingCapacity: true)
    for (index, input) in inputs.enumerated() {
      if !input.item.id.isEmpty {
        indicesByItemId[input.item.id, default: []].append(index)
      }
      let targetId = input.item.resolvedThreadTarget().threadId
      if !targetId.isEmpty {
        indicesByThreadTarget[targetId, default: []].append(index)
      }
    }
  }
}
