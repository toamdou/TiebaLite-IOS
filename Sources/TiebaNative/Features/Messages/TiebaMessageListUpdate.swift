// 消息域列表（消息 tab 两页 / 收到的赞 / 私信会话）共用的增量行更新计划：
// 仅在行身份可一一对应且相对顺序不变时产出 delete/insert/reload；
// 身份重复、顺序重排、整表替换等情况返回 nil，由调用方退回 reloadData。
import UIKit

struct TiebaMessageRowChange: Sendable, Equatable {
  var deletes: [Int] = []
  var inserts: [Int] = []
  var reloads: [Int] = []

  var isEmpty: Bool {
    deletes.isEmpty && inserts.isEmpty && reloads.isEmpty
  }
}

@MainActor
enum TiebaMessageListUpdate {
  /// 计算 old -> new 的批量行变化。
  /// - 旧/新任一侧为空、行身份重复、旧行相对顺序改变、或旧行全部被替换时返回 nil
  ///   （调用方应执行整表 reloadData；首屏/空态/切号等本来就走整表路径）。
  /// - 保留下来的行若内容变化则放入 reloads（新下标）；首/末行换人时补齐卡片圆角/发丝线
  ///   需要重配的边界行（新下标），且不会与 inserts 重叠。
  static func diff<Item>(
    from oldItems: [Item],
    to newItems: [Item],
    key: (Item) -> String,
    isEqual: (Item, Item) -> Bool
  ) -> TiebaMessageRowChange? {
    guard !oldItems.isEmpty, !newItems.isEmpty else { return nil }

    var oldIndexByKey: [String: Int] = [:]
    oldIndexByKey.reserveCapacity(oldItems.count)
    for (index, item) in oldItems.enumerated() {
      if oldIndexByKey.updateValue(index, forKey: key(item)) != nil { return nil }
    }
    var newIndexByKey: [String: Int] = [:]
    newIndexByKey.reserveCapacity(newItems.count)
    for (index, item) in newItems.enumerated() {
      if newIndexByKey.updateValue(index, forKey: key(item)) != nil { return nil }
    }

    var change = TiebaMessageRowChange()
    var lastKeptNewIndex = -1
    for (oldIndex, oldItem) in oldItems.enumerated() {
      let itemKey = key(oldItem)
      guard let newIndex = newIndexByKey[itemKey] else {
        change.deletes.append(oldIndex)
        continue
      }
      // 保留行必须保持原有相对顺序，否则 batch delete/insert 无法保持语义。
      guard newIndex > lastKeptNewIndex else { return nil }
      lastKeptNewIndex = newIndex
      if !isEqual(oldItem, newItems[newIndex]) {
        change.reloads.append(newIndex)
      }
    }
    // 旧行全部被替换（如切换会话/筛选集合完全不相交）：整表重载更稳妥。
    guard change.deletes.count < oldItems.count else { return nil }

    for (newIndex, newItem) in newItems.enumerated() {
      if oldIndexByKey[key(newItem)] == nil {
        change.inserts.append(newIndex)
      }
    }

    // 首/末行的卡片圆角与发丝线随位置变化：边界身份变化时重配受影响行。
    let oldFirstKey = key(oldItems[0])
    let newFirstKey = key(newItems[0])
    if oldFirstKey != newFirstKey {
      if let oldFirstNewIndex = newIndexByKey[oldFirstKey],
        oldIndexByKey[oldFirstKey] != nil
      {
        change.reloads.append(oldFirstNewIndex)
      }
      if oldIndexByKey[newFirstKey] != nil {
        change.reloads.append(0)
      }
    }
    let oldLastKey = key(oldItems[oldItems.count - 1])
    let newLastKey = key(newItems[newItems.count - 1])
    if oldLastKey != newLastKey {
      if let oldLastNewIndex = newIndexByKey[oldLastKey],
        oldIndexByKey[oldLastKey] != nil
      {
        change.reloads.append(oldLastNewIndex)
      }
      if oldIndexByKey[newLastKey] != nil {
        change.reloads.append(newItems.count - 1)
      }
    }

    change.deletes.sort()
    change.inserts.sort()
    change.reloads = Array(Set(change.reloads)).sorted()
    return change
  }

  /// 校验前后行数、下标与表格当前行数一致后执行批量更新；
  /// 任一校验失败返回 false（调用方必须退回整表 reloadData），避免 data source 下标错位。
  @discardableResult
  static func apply(
    _ change: TiebaMessageRowChange,
    from previousCount: Int,
    to newCount: Int,
    on tableView: UITableView
  ) -> Bool {
    guard previousCount > 0, newCount > 0 else { return false }
    guard previousCount - change.deletes.count + change.inserts.count == newCount else {
      return false
    }

    let deleteSet = Set(change.deletes)
    let insertSet = Set(change.inserts)
    let reloadSet = Set(change.reloads)
    guard deleteSet.count == change.deletes.count,
      insertSet.count == change.inserts.count,
      reloadSet.count == change.reloads.count
    else { return false }
    guard change.deletes.allSatisfy({ $0 >= 0 && $0 < previousCount }),
      change.inserts.allSatisfy({ $0 >= 0 && $0 < newCount }),
      change.reloads.allSatisfy({
        $0 >= 0 && $0 < newCount && !insertSet.contains($0)
      })
    else { return false }
    guard tableView.numberOfRows(inSection: 0) == previousCount else { return false }
    if change.isEmpty { return true }

    let deletePaths = change.deletes.map { IndexPath(row: $0, section: 0) }
    let insertPaths = change.inserts.map { IndexPath(row: $0, section: 0) }
    // 同批 reload 和 delete 使用旧坐标，insert 使用新坐标。按保留行的相对顺序逆映射。
    var reloadPaths: [IndexPath] = []
    if deleteSet.isEmpty && insertSet.isEmpty {
      reloadPaths = change.reloads.map { IndexPath(row: $0, section: 0) }
    } else if !reloadSet.isEmpty {
      var oldRow = 0
      for newRow in 0..<newCount where !insertSet.contains(newRow) {
        while deleteSet.contains(oldRow) { oldRow += 1 }
        if reloadSet.contains(newRow) {
          reloadPaths.append(IndexPath(row: oldRow, section: 0))
        }
        oldRow += 1
      }
    }
    UIView.performWithoutAnimation {
      tableView.performBatchUpdates({
        if !deletePaths.isEmpty {
          tableView.deleteRows(at: deletePaths, with: .none)
        }
        if !insertPaths.isEmpty {
          tableView.insertRows(at: insertPaths, with: .none)
        }
        if !reloadPaths.isEmpty {
          tableView.reloadRows(at: reloadPaths, with: .none)
        }
      }, completion: nil)
    }
    return true
  }
}
