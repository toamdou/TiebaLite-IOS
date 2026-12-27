// TiebaLite — TiebaKindListContentView 分片：数据源（页记录 / diff 应用 / 行模型 / 复用）
//
// 由 TiebaKindListView.swift 按职责拆分；成员逐字搬运，行为不变。

import os
import UIKit
import Nuke

extension TiebaKindListContentView {

  public func setPage(pageKey: String, identities: [TiebaRowDiff.Entry.Identity] = []) {
    setPage(pageKey: pageKey, identities: identities, isColdLoad: false)
  }

  /// 缓存、恢复位置及来源未知的快照一律直出。仅由知道数据来源的调用方标记冷加载。
  public func setPage(
    pageKey: String, identities: [TiebaRowDiff.Entry.Identity] = [], isColdLoad: Bool
  ) {
    presentationSequence &+= 1
    let sequence = presentationSequence
    defer {
      if let trace = TiebaLoadTrace.current, trace.active {
        trace.mark("snapshotApplied")
        if identities.isEmpty {
          trace.finish("empty")
        } else {
          checkPresentation(trace, sequence: sequence, remaining: 8)
        }
      }
    }
    entrancePending = false
    let previousItemCount = itemCount
    let previousIdentities = currentIdentities
    self.currentIdentities = identities
    let previousKey = self.pageKey
    let isSamePage = (previousKey == pageKey)
    self.pageKey = pageKey
    // [精简] 自持当前页记录：种类/顺序/行数不再取决于共享存储有没有被别的屏挤掉。
    // 共享存储里没有（发布晚到 / 已被整页 LRU 挤掉）时**同页保留已自持的那份** —— 否则
    // 一次同页重推（setPage 的常见调用形态）就会把自持的页记录又抹掉，等于没自持。
    let previousPageKinds = currentPage?.kinds
    if let record = TiebaKindRowPages.shared.page(pageKey: pageKey) {
      currentPage = record
    } else if previousKey != pageKey {
      currentPage = nil
    }
    if !isSamePage {
      // 在显页保活：换页即换绑，旧页立刻交还给 LRU。
      missingVisibleRowKeys.removeAll()
      releaseRowPins()
      syncPagePin()
      // 记住的行高是"上一页的行"的：换页必须清，否则新页的第 i 行会顶着旧页第 i 行的高度。
      rememberedHeights.removeAll(keepingCapacity: true)
      // 换页后旧页的延迟预取下标与 Nuke 在途预取都不再属于当前内容：
      // 留着会被映射到新页同下标行（预取错图/白耗流量）或占用预取预算。
      deferredPrefetchIndexes.removeAll(keepingCapacity: true)
      prefetcher.stopPrefetching()
    }
    reachEndGateDirty = true
    if !isSamePage {
      // 换页后可见区间即便与旧页数值相同（都 0…7）也必须重发，否则懒回填
      //（History/Subposts 依赖 visibleRangeChange）被去重吞掉。
      lastVisibleRange = nil
    }
    endRefreshing()
    scheduleVisibleRangeUpdate()
    if !missingVisibleRowKeys.isEmpty {
      let live = Set(identities)
      missingVisibleRowKeys = missingVisibleRowKeys.filter { live.contains($0.identity) && $0.width == itemWidth }
      if previousIdentities != identities {
        DispatchQueue.main.async { [weak self] in self?.recoverMissingVisibleRowsIfNeeded() }
      }
    }
    // 行数取自页记录（[精简] 优先本列表自持的 currentPage）：度量被 LRU 淘汰时仍要画出
    // 等量占位行（行高走兜底），不能靠度量缓存的行数。
    let count = currentPage?.count ?? 0
    // 同页、同行数、同行种类、逐位内容身份完全一致：diffable 与几何都不会有任何变化，
    // 跳过整页快照/强制失效（高频重复 setPage 是滚动卡顿来源之一）。仍补一次页脚露出。
    if isSamePage, count == previousItemCount, count > 0,
       previousPageKinds == currentPage?.kinds,
       identities.count == count, previousIdentities.count == count,
       identities == previousIdentities {
      if itemWidth != lastReconfiguredWidth {
        reconfigureSamePageItems()
      } else {
        recoverMissingVisibleRowsIfNeeded()
      }
      if frameHeightCache?.authoritative.contains(false) == true {
        frameHeightCache = nil
        refreshGeometry()
      }
      flushPendingReveal()
      lastReconfiguredWidth = itemWidth
      return
    }
    // 纯追加时保留旧帧高前缀：滚动到底加载下一页不再重查前 N 行。
    let canReuseFrameHeightPrefix =
      isSamePage
      && count > previousItemCount
      && identities.count == count
      && previousIdentities.count == previousItemCount
      && Array(identities.prefix(previousItemCount)) == previousIdentities
    // [采用] 内容身份下，diffable 自己就能算出"哪几行变了"（旧身份消失 + 新身份出现），
    // 因此同页重推**不再需要 reconfigureSamePageItems() 把可见行全部重配**。
    // 位置身份（identities 未传，帖子页等整页重发路径）时行为不变，仍走全量重配。
    let useContentIdentity = identities.count == count && count > 0
    // [P0-5] 同页同行的内容重推（点赞回填 / 单行重发）：diffable 只会重配"变了"的行，
    // 几何也只该重算那几行 —— 这是行级失效通道的真实调用点。三个约束：
    //   · 只认「逐位可对齐的内容身份」（identities 与上一版同行数），才能把"变了"定位到行号；
    //   · 变更行数设上限 maxPreciseInvalidationRows：主线程同步补测 N 行的代价一旦超过整表
    //     重建就不划算，且超过上限说明是批量内容更新，整表更稳；
    //   · 帧高缓存先在 setPage 里同步补测变更行、再入队失效：即使同 runloop 里被合并成
    //     整表强失效，缓存里也已是新高度，不会有一行顶着旧高度直到下次滚动才被修正。
    var preciseChangedRows: [IndexPath] = []
    if isSamePage, count == itemCount, useContentIdentity,
      previousIdentities.count == identities.count
    {
      var rows: [IndexPath] = []
      for index in identities.indices where identities[index] != previousIdentities[index] {
        rows.append(IndexPath(item: index, section: 0))
      }
      if rows.count <= Self.maxPreciseInvalidationRows { preciseChangedRows = rows }
    }
    if !canReuseFrameHeightPrefix, preciseChangedRows.isEmpty {
      frameHeightCache = nil
    }
    if isSamePage, count == itemCount {
      if useContentIdentity {
        var samePageSnapshot = NSDiffableDataSourceSnapshot<Int, TiebaKindItem>()
        samePageSnapshot.appendSections([0])
        samePageSnapshot.appendItems((0..<count).map {
          TiebaKindItem(pageKey: pageKey, identity: identities[$0], index: $0)
        }, toSection: 0)
        dataSource.apply(samePageSnapshot, animatingDifferences: false)
      } else {
        reconfigureSamePageItems()
      }
      if preciseChangedRows.isEmpty {
        refreshGeometry()
      } else {
        geometryInvalidations.invalidateAndRebuild(itemsAt: preciseChangedRows)
      }
      flushPendingReveal()
      // 本次发布已按当前宽度产出内容：记下这一版宽度，避免紧随其后的布局趟再重配一次。
      lastReconfiguredWidth = itemWidth
      return
    }
    reachEndArmed = true
    itemCount = count
    if !entrancePlayed, count > 0 {
      entrancePlayed = true
      if isColdLoad, entranceAnimationEnabled, tiebaIsOnScreen, !isTouchInteractionActive,
         TiebaMotionWiring.allowsDecorativeMotion {
        entrancePending = true
        endEntranceBatch()
      }
    }
    var snapshot = NSDiffableDataSourceSnapshot<Int, TiebaKindItem>()
    if count > 0 || headerContentView != nil {
      snapshot.appendSections([0])
      if count > 0 {
        // 内容身份优先；缺省（identities 为空或长度不符）退回位置身份 —— 见 setPage 的参数说明。
        // useContentIdentity 在外层已算好（同一判据，避免两处漂移）。
        snapshot.appendItems((0..<count).map { index in
          TiebaKindItem(
            pageKey: pageKey,
            identity: useContentIdentity
              ? identities[index]
              : TiebaRowDiff.Entry.Identity(fingerprint: UInt64(index), ordinal: 0),
            index: index
          )
        }, toSection: 0)
      }
    }
    if isSamePage {
      // 同页重推（切排序/切只看楼主/点赞/回填）：先让 diffable 走完增删，再把整页标成
      // 重配（内容才是权威，标识不作数），最后失效布局——行高由拉取式布局重取。
      dataSource.apply(snapshot, animatingDifferences: false)
      if !useContentIdentity {
        reconfigureSamePageItems()
      }
      refreshGeometry()
    } else {
      dataSource.applySnapshotUsingReloadData(snapshot)
      // 换页键 = 整页更换：apply 完只需失效，不再整只换布局对象。
      refreshGeometry()
    }
    setNeedsLayout()
    flushPendingReveal()
    // 同上：整页/同页重建都按当前宽度产出，记下这一版宽度。
    lastReconfiguredWidth = itemWidth
  }

  /// 单行内容更新（点赞/点踩/投票热路径）：只替换第 index 行的内容身份并重配该行，
  /// 不重建整页快照、也不重算其余行的身份/高度。调用方应已把新模型写入度量缓存。
  public func reconfigureRow(
    pageKey: String,
    index: Int,
    identity: TiebaRowDiff.Entry.Identity,
    rebuildHeights: Bool = true
  ) {
    guard pageKey == self.pageKey,
          index >= 0, index < itemCount,
          currentIdentities.count == itemCount,
          currentIdentities[index] != identity
    else { return }
    currentIdentities[index] = identity
    let indexPath = IndexPath(item: index, section: 0)
    var snapshot = dataSource.snapshot()
    let items = snapshot.itemIdentifiers
    guard items.indices.contains(index) else { return }
    snapshot.reconfigureItems([items[index]])
    dataSource.apply(snapshot, animatingDifferences: false)
    if rebuildHeights {
      geometryInvalidations.invalidateAndRebuild(itemsAt: [indexPath])
    } else {
      geometryInvalidations.invalidate(itemsAt: [indexPath])
    }
    flushPendingReveal()
    lastReconfiguredWidth = itemWidth
  }

  // MARK: 页记录（自持优先）

  /// 页内行种类（[精简] 自持页记录优先）：页记录还在本列表手里就直接查它 —— 共享存储
  /// 的整页 LRU 挤不掉正在显示的这一页。`item.pageKey` 可能属于上一页（diffable 换页的
  /// 中间态），那就退回共享存储，与旧行为一致。
  func kind(at index: Int, pageKey key: String) -> TiebaKindRowKind? {
    if key == pageKey, let currentPage { return currentPage.kind(at: index) }
    return TiebaKindRowPages.shared.kind(pageKey: key, index: index)
  }

  /// 页内行在它自己度量族页里的下标（自持页记录优先；见 kind(at:pageKey:)）。
  func subIndex(at index: Int) -> Int? {
    if let currentPage { return currentPage.subIndex(at: index) }
    return TiebaKindRowPages.shared.subIndex(pageKey: pageKey, index: index)
  }

  /// 当前页行数（自持页记录优先；0 = 记录还没发布）。
  private var pageRowCount: Int { currentPage?.count ?? 0 }

  /// 当前页第 index 行的**内容身份**（列表本来就缓存了整页身份；缺省/长度不符 → nil，
  /// 此时只走位置查询）。行级度量缓存是内容键，所以它比位置查询稳：页索引被整页淘汰
  /// 也照样命中同一份测量。
  private func contentIdentity(at index: Int) -> TiebaRowDiff.Entry.Identity? {
    guard currentIdentities.count == itemCount, currentIdentities.indices.contains(index) else {
      return nil
    }
    return currentIdentities[index]
  }

  // 等待下一帧真实可交互的已绑定 cell，排除占位、失败重试与旧快照。
  private func checkPresentation(_ trace: TiebaLoadTrace, sequence: UInt64, remaining: Int) {
    let delay = remaining >= 6 ? 17 : 100
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay)) { [weak self] in
      guard trace.active else { return }
      guard let self, self.presentationSequence == sequence, remaining > 0 else {
        trace.finish("cancelled")
        return
      }
      let visible = self.collectionView.visibleCells.contains { cell in
        guard let path = self.collectionView.indexPath(for: cell),
              let item = self.dataSource.itemIdentifier(for: path),
              item.pageKey == self.pageKey, self.contentIdentity(at: path.item) == item.identity,
              cell.contentView.viewWithTag(Self.retryButtonTag) == nil,
              !cell.contentView.subviews.isEmpty, !cell.bounds.isEmpty,
              let window = cell.window else { return false }
        switch self.kind(at: path.item, pageKey: self.pageKey) {
        case .feed:
          guard let model = TiebaRowMetrics.shared.feedRow(identity: item.identity, containerWidth: self.itemWidth),
                !model.titleText.isEmpty || !model.abstractText.isEmpty || !model.replyText.isEmpty ||
                (model.showsMedia && !model.media.isEmpty) else { return false }
        case .post:
          guard let model = self.postModel(at: path.item),
                !model.sourceTitle.isEmpty || !model.post.content.isEmpty else { return false }
        default: return false
        }
        let rect = cell.convert(cell.bounds, to: window).intersection(window.bounds)
        guard !rect.isEmpty, let hit = window.hitTest(CGPoint(x: rect.midX, y: rect.midY), with: nil)
        else { return false }
        return hit.isDescendant(of: cell) || hit === cell
      }
      if visible {
        trace.mark("firstVisibleContent")
        trace.mark("interactive")
        trace.finish("success")
      } else {
        self.checkPresentation(trace, sequence: sequence, remaining: remaining - 1)
      }
    }
  }

  private static let retryButtonTag = 0x544252

  func recordBinding(_ item: TiebaKindItem, cell: UICollectionViewCell, success: Bool) {
    cell.contentView.viewWithTag(Self.retryButtonTag)?.removeFromSuperview()
    guard item.pageKey == pageKey else { return }
    let key = MissingRowKey(width: itemWidth, pageKey: pageKey, identity: item.identity)
    if success {
      missingVisibleRowKeys.remove(key)
      return
    }
    let retry = UIButton(type: .system)
    retry.tag = Self.retryButtonTag
    retry.setTitle("加载失败，点击重试", for: .normal)
    retry.frame = cell.contentView.bounds
    retry.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    retry.addAction(UIAction { [weak self, weak cell] _ in
      guard let self, let cell, let path = self.collectionView.indexPath(for: cell),
            self.dataSource.itemIdentifier(for: path) == item else { return }
      self.onPageDataMissing?()
    }, for: .touchUpInside)
    cell.contentView.addSubview(retry)
    guard missingVisibleRowKeys.insert(key).inserted, !isRecoveringMissingRows else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.missingVisibleRowKeys.contains(key), self.itemWidth == key.width else { return }
      self.notifyPageDataMissing()
    }
  }

  func recoverMissingVisibleRowsIfNeeded() {
    guard !isRecoveringMissingRows, !missingVisibleRowKeys.isEmpty else { return }
    var snapshot = dataSource.snapshot()
    let visible = collectionView.indexPathsForVisibleItems.compactMap { path -> TiebaKindItem? in
      guard let item = dataSource.itemIdentifier(for: path), item.pageKey == pageKey,
            contentIdentity(at: path.item) == item.identity,
            missingVisibleRowKeys.contains(MissingRowKey(width: itemWidth, pageKey: pageKey, identity: item.identity))
      else { return nil }
      return item
    }
    guard !visible.isEmpty else { return }
    isRecoveringMissingRows = true
    snapshot.reconfigureItems(visible)
    dataSource.apply(snapshot, animatingDifferences: false) { [weak self] in
      self?.isRecoveringMissingRows = false
    }
  }

  // MARK: 缺页自愈

  /// 发现**行内容确实没有测**（全局度量失效 / 换了宽度还没测完 / 页面发布晚到）：请宿主
  /// 用同一页键重推。重推是后台整页测量，不能被逐行通知打成风暴——按自适应间隔合并。
  ///
  /// [精简] 用途收窄：过去它还负责「页记录/整页度量被整页 LRU 挤掉」的自愈，现在
  ///   ①页记录由本列表自持（currentPage），②行内容是内容键 + 跨页复用，整页淘汰不再
  ///   必然致空白 —— 剩下的触发点都落在「内容真的不在」这一类上（那类只有重推能救）。
  func notifyPageDataMissing() {
    guard onPageDataMissing != nil else { return }
    let now = ProcessInfo.processInfo.systemUptime
    guard pageMissingThrottle.shouldPass(now: now, inactive: isOffScreen) else { return }
    onPageDataMissing?()
  }

  /// 简单行 cell（TiebaSimpleRowView；命中区域 = 行视图自己判定）。
  /// 三个 cell registration 的统一复用复位。只清 cell 根层/contentView 的临时
  /// presentation 状态与在途 CAAnimation；行视图内部的 mask/contents 仍由各行的
  /// prepareForReuse 负责，避免这里误伤业务绘制。
  static func prepareCellForReuse(_ cell: UICollectionViewCell) {
    resetTransientLayerState(cell.layer)
    resetTransientLayerState(cell.contentView.layer)
  }

  private static func resetTransientLayerState(_ layer: CALayer) {
    let hasAnimations = (layer.animationKeys()?.isEmpty ?? true) == false
    guard hasAnimations
      || layer.opacity != 1
      || CATransform3DIsIdentity(layer.transform) == false
      || layer.mask != nil
      || layer.contents != nil
    else { return }
    layer.removeAllAnimations()
    layer.opacity = 1
    layer.transform = CATransform3DIdentity
    layer.mask = nil
    layer.contents = nil
  }

  /// 行宽变化后按新宽度复查页内行数；与当前 itemCount 不一致即重建快照。
  /// 行数取自页记录（宽度无关），两族度量的宽度失配由 cell/高度查询各自兜底。
  func reapplyPageIfNeeded() {
    guard !pageKey.isEmpty else { return }
    // [精简] 页记录发布晚到时补取一次（自持优先；共享存储后把它挤掉也不影响已拿到的这份）。
    if currentPage == nil { currentPage = TiebaKindRowPages.shared.page(pageKey: pageKey) }
    // [N2] 宽度代次：行字典不含容器宽度 ⇒ 旋转/分屏后整行指纹逐行不变，同页重推会被
    // diffable 判成"零变化"，可见 cell 继续画旧宽度的 plan（新宽度行框里文字列宽/图片帧/
    // 卡片边距全错位），而全仓没有 viewWillTransition 兜底 —— 之前唯一的自愈是"滚出再滚回"。
    // 这里按**行宽**（TiebaLayout 量化值，与推页时的 containerWidth 同一式）比对：变了就重配一次。
    // reconfigureItems 只重跑 cell 提供者（模型按当前宽度现取）、不销毁 cell、不换页键，
    // 所以不是"整页重绑"；调用点在 layoutSubviews，同一布局趟最多一次，量化宽度相同的
    // 重复调用直接命中相等判断（分屏连续拖动按帧合并，不会每个 0.5pt 都重配）。
    let width = itemWidth
    if width != lastReconfiguredWidth {
      lastReconfiguredWidth = width
      scheduleVisibleRangeUpdate()
      if itemCount > 0 { reconfigureSamePageItems() }
    }
    let count = pageRowCount
    guard count != itemCount else { return }
    // [精简] 原「行数变 0 且快照非空 → notifyPageDataMissing()」分支已删除：页记录自持后该状态不可达
    //（发布晚到时 itemCount 也是 0，直接走下面的 setPage 重取）。行数确实变了（重推换了数据）仍照旧重建快照 —— 不清空。
    // [采用] 复用缓存的当前页身份（不能省略 —— 省略即退回位置身份，见 currentIdentities 注释）。
    setPage(pageKey: pageKey, identities: currentIdentities)
  }

  /// simple 行模型（当前列宽；cell 配置用）。
  func simpleModel(at index: Int) -> TiebaSimpleRowModel? {
    simpleModel(at: index, width: itemWidth)
  }

  /// simple 行模型：**内容身份优先**，位置兜底。
  /// [精简] 行级度量缓存的键 =（内容身份, 宽度），所以本页的度量页索引被整页 LRU 挤掉
  /// 之后，同一行内容仍能命中（可能是别的页/别的屏测出来的那一份；值身份相同 ⇒ 渲染相同）。
  /// 位置查询保留：没传内容身份的路径（帖子页、旧调用方）行为不变。
  func simpleModel(at index: Int, width: CGFloat) -> TiebaSimpleRowModel? {
    guard !pageKey.isEmpty else { return nil }
    if let identity = contentIdentity(at: index), let sub = subIndex(at: index) {
      return TiebaSimpleRowMetrics.shared.ensureRow(identity: identity, pageKey: pageKey, index: sub, containerWidth: width)
    }
    guard let sub = subIndex(at: index) else { return nil }
    return TiebaSimpleRowMetrics.shared.row(pageKey: pageKey, containerWidth: width, index: sub)
  }

  /// 信息流行模型（cell 配置 / 事件 / 预热用；宽度 = 当前列宽）。
  func feedModel(at index: Int) -> TiebaFeedRowModel? {
    feedModel(at: index, width: itemWidth)
  }

  /// 信息流行模型：内容身份优先，位置兜底（同 simpleModel）。
  /// 位置分支是与 TiebaFeedRowView 完全相同的查询（行视图只拿得到 pageKey/下标）。
  func feedModel(at index: Int, width: CGFloat) -> TiebaFeedRowModel? {
    guard !pageKey.isEmpty else { return nil }
    if let identity = contentIdentity(at: index), let sub = subIndex(at: index) {
      return TiebaRowMetrics.shared.ensureFeedRow(identity: identity, pageKey: pageKey, index: sub, containerWidth: width)
    }
    guard let sub = subIndex(at: index) else { return nil }
    return TiebaRowMetrics.shared.feedRow(pageKey: pageKey, index: sub)
  }

  /// 帖子行模型（族内下标 = 自持页记录给的 post 族下标）。
  func postModel(at index: Int) -> TiebaPostRowModel? {
    guard !pageKey.isEmpty, let sub = subIndex(at: index) else { return nil }
    return TiebaPostRowMetrics.shared.row(pageKey: pageKey, index: sub)
  }


  // MARK: 快照辅助

  /// 同页重推的整页重配。行标识是 (pageKey, index)，**不含内容**：内容换了标识却一字
  /// 不变，而 diffable 只重配"变了"的行 ⇒ 行数一变（哪怕只差一行）那些没变的行就留着
  /// 旧 cell，要滚动一趟重新配 cell 才刷新（用户实证：切排序后旧回复残留）。
  private func reconfigureSamePageItems() {
    var snapshot = dataSource.snapshot()
    let items = snapshot.itemIdentifiers
    guard !items.isEmpty else { return }
    snapshot.reconfigureItems(items)
    dataSource.apply(snapshot, animatingDifferences: false)
  }
  func rowFamilyPostModel(at index: Int) -> TiebaPostRowModel? {
    postModel(at: index)
  }

  func rowFamilyFeedModel(at index: Int, width: CGFloat) -> TiebaFeedRowModel? {
    if let identity = contentIdentity(at: index) {
      return TiebaRowMetrics.shared.feedRow(identity: identity, containerWidth: width)
    }
    return feedModel(at: index, width: width)
  }

  func rowFamilySimpleModel(at index: Int, width: CGFloat) -> TiebaSimpleRowModel? {
    if let identity = contentIdentity(at: index) {
      return TiebaSimpleRowMetrics.shared.row(identity: identity, containerWidth: width)
    }
    return simpleModel(at: index, width: width)
  }

  func rowFamilySubIndex(at index: Int) -> Int? {
    subIndex(at: index)
  }

  func rowFamilyContentIdentity(at index: Int) -> TiebaRowDiff.Entry.Identity? {
    contentIdentity(at: index)
  }

  var rowFamilyPageRowCount: Int { pageRowCount }
}
