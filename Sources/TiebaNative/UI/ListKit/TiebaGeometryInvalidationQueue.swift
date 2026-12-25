// 几何失效事务队（TiebaGeometryInvalidationQueue）
//
// 把散落在列表视图各处的 layout 失效收成一条队：同一次 runloop 内的 N 次请求只落成
// 一次真正的失效（入队去重）。移植口径见
// docs/uikit-migration/00-总览与结论.md §4.1 第 3 点（上游 上游：
// Display/Source/ListViewTransactionQueue.swift:14-66 +
// ListView.swift:4607-4631 的 enqueueUpdateVisibleItems 去重）。
//
// 为什么用 DispatchQueue.main.async，而不是 CFRunLoopObserver(.beforeWaiting)：
// 1. 入队本身就是一次唤醒源（主队列的 mach port 被 signal）。观察者是"搭车"型：
//    在 runloop 已经走完 beforeWaiting 之后才 AddObserver（典型 = 在 layoutSubviews
//    里入队，此刻正处在 CA 的 commit 观察者内部）既不唤醒 runloop、本轮也不会再跑
//    观察者，失效得等下一次无关事件才落地，中间那帧就是旧几何；主队列入队则保证
//    下一轮循环立刻开始。
// 2. 主队列 drain 发生在 runloop 的 source 段，早于 CA 的 commit 观察者
//    （order 2000000）：合并后的失效仍落在当帧——一次变更 = 一次真失效，不多一帧。
// 3. 没有 observer 的生命周期问题：CFRunLoopAddObserver 会让 runloop 强持有
//    observer，队列先释放时必须 Invalidate（deinit 里做还要跨隔离），而主队列 block
//    用 [weak self] 天然安全。

import Foundation

/// 轻量几何失效队：同一次 runloop 内的多次请求合并成一次 `apply`。
///
/// - 主线程专属（几何失效只可能发生在主线程，故整类标 @MainActor）。
/// - `invalidate()` = 弱失效（`invalidateLayout()` 即可，几何真变了才重建）；
///   `invalidateAndRebuild()` = 强失效（清掉布局的输入快照，属性必须重建）。
///   同一批里只要出现过一次强失效，合并后的那一次就走强失效——强失效是弱失效的超集。
///
/// 行级（精准）失效：宿主注册 `applyItems` 之后，`invalidate(itemsAt:)` /
/// `invalidateAndRebuild(itemsAt:)` 只登记"几何真的变了的行"，flush 时把行下标交给
/// 宿主走 `UICollectionViewLayoutInvalidationContext.invalidateItems(at:)` 局部失效，
/// **不会把行级请求升级成整表重建**。合并口径（优先级从高到低）：
/// 1. 批内有全表强失效 → `apply(true)`（全表强失效本就是行级请求的超集，一次落地）；
/// 2. 批内有全表弱失效 → `apply(false)`（整表弱失效会重查所有在屏属性，已覆盖行级请求）；
/// 3. 只有行级请求且宿主接了精准通道 → 一次 `applyItems`（rebuild = 批内是否出现过
///    `invalidateAndRebuild(itemsAt:)`）；
/// 4. 只有行级请求但宿主没接精准通道 → 退回整表失效 `apply(rebuild)`，不丢失效。
/// 旧接口（`invalidate()` / `invalidateAndRebuild()` / `init(apply:)`）语义与合并结果
/// 完全不变，调用方无需改动。
@MainActor
final class TiebaGeometryInvalidationQueue {
  /// 合并后的那一次真正执行（rebuild = 这一批里是否出现过全表强失效请求）。
  private let apply: (_ rebuild: Bool) -> Void

  /// 可选的精准失效通道（行下标, 这些行是否要求属性重建）。宿主在注册前调用行级
  /// 失效也安全：会退回 `apply` 的整表路径。
  ///
  /// 接入方式（宿主 = 列表面，如 TiebaKindListView；需要在布局侧配合）：
  /// ```swift
  /// queue.applyItems = { [weak self] indexPaths, rebuild in
  ///   guard let self, let collectionView = self.collectionView else { return }
  ///   let context = UICollectionViewLayoutInvalidationContext()
  ///   context.invalidateItems(at: indexPaths)   // 只点名这些行
  ///   if rebuild { /* needsRebuild: 让布局清掉这几行的属性缓存 */ }
  ///   collectionView.collectionViewLayout.invalidateLayout(with: context)
  /// }
  /// queue.invalidate(itemsAt: [IndexPath(row: 3, section: 0)])  // 行高变化时入队
  /// ```
  /// 布局侧（TiebaRowListLayout）需要在 `invalidateLayout(with:)` 里读
  /// `context.invalidatedItemIndexPaths`，只对这些行重建属性；不做这步时 UIKit 会把
  /// 精准上下文交给基类退化为整表失效，仍然正确、只是没有省下重建。
  var applyItems: ((_ indexPaths: [IndexPath], _ rebuild: Bool) -> Void)?

  /// 这一批里是否出现过全表强失效请求。
  private var needsRebuild = false
  /// 这一批里是否出现过全表弱失效请求。
  private var needsInvalidate = false
  /// 这一批里出现的行级请求（按首次入队顺序，去重）。
  private var itemRequests: [IndexPath] = []
  private var itemRequestSet: Set<IndexPath> = []
  /// 行级请求里是否出现过"必须重建属性"的强请求。
  private var itemsNeedRebuild = false

  /// 已排队、尚未执行。
  private var isScheduled = false

  /// debug：入队请求次数（去重前）。
  private(set) var requestCount = 0
  /// debug：真正执行的失效次数（一次数据变更应当只 +1）。
  private(set) var flushCount = 0
  /// debug：其中走行级精准通道的次数。
  private(set) var itemFlushCount = 0

  init(apply: @escaping (_ rebuild: Bool) -> Void) {
    self.apply = apply
  }

  /// 请求一次几何失效（弱）：同一 runloop 内重复调用只排一次队。
  func invalidate() {
    enqueueInvalidate(rebuild: false)
  }

  /// 请求一次几何失效（强）：布局属性必须重建（TiebaRowListLayout.invalidateAndRebuild）。
  func invalidateAndRebuild() {
    enqueueInvalidate(rebuild: true)
  }

  /// 请求一次**行级**几何失效（弱）：只有这些行的几何可能变了，其余行保持原属性。
  /// 宿主注册 `applyItems` 后不会触发整表重建；未注册时退回整表弱失效。
  func invalidate(itemsAt indexPaths: [IndexPath]) {
    enqueueItems(indexPaths, rebuild: false)
  }

  /// 请求一次**行级**几何失效（强）：这些行的布局属性必须重建，其余行保持原属性。
  /// 宿主注册 `applyItems` 后不会触发整表重建；未注册时退回整表强失效。
  func invalidateAndRebuild(itemsAt indexPaths: [IndexPath]) {
    enqueueItems(indexPaths, rebuild: true)
  }

  private func enqueueInvalidate(rebuild: Bool) {
    requestCount += 1
    if rebuild {
      needsRebuild = true
    } else {
      needsInvalidate = true
    }
    scheduleIfNeeded()
  }

  private func enqueueItems(_ indexPaths: [IndexPath], rebuild: Bool) {
    guard !indexPaths.isEmpty else { return }
    requestCount += 1
    if rebuild {
      itemsNeedRebuild = true
    }
    for indexPath in indexPaths where itemRequestSet.insert(indexPath).inserted {
      itemRequests.append(indexPath)
    }
    scheduleIfNeeded()
  }

  private func scheduleIfNeeded() {
    guard !isScheduled else { return }
    isScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.isScheduled = false
      let fullRebuild = self.needsRebuild
      let fullInvalidate = self.needsInvalidate
      let items = self.itemRequests
      let itemsRebuild = self.itemsNeedRebuild
      self.needsRebuild = false
      self.needsInvalidate = false
      self.itemsNeedRebuild = false
      self.itemRequests.removeAll()
      self.itemRequestSet.removeAll()
      guard fullRebuild || fullInvalidate || !items.isEmpty else { return }
      self.flushCount += 1
      if fullRebuild {
        // 全表强失效是行级请求的超集：一次落地，不再额外做行级失效。
        self.apply(true)
      } else if fullInvalidate {
        // 整表弱失效会重查所有在屏属性；但若本批同时出现过行级强请求（属性必须重建），
        // 必须升级成整表强失效，否则布局输入恰好等值时行级重建会被丢掉。
        self.apply(itemsRebuild)
      } else if let applyItems = self.applyItems {
        // 只有行级请求：精准失效，不升级成整表重建。
        self.itemFlushCount += 1
        applyItems(items, itemsRebuild)
      } else {
        // 没接精准通道：退回整表失效（弱→弱、强→强），保证不丢失效。
        self.apply(itemsRebuild)
      }
    }
  }
}
