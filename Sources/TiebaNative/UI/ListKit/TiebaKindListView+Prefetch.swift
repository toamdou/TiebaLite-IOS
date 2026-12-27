// TiebaLite — TiebaKindListContentView 分片：预取 / 前方预烘 / 可见性 / 触底
//
// 由 TiebaKindListView.swift 按职责拆分；成员逐字搬运，行为不变。

import os
import UIKit
import Nuke

extension TiebaKindListContentView: UICollectionViewDataSourcePrefetching {

  // MARK: 在显页保活 / 缺页自愈

  /// 保活当前页——仅当挂在窗口上（= 确实在显示）。首次布局前 setPage 很常见，
  /// 那时 window == nil，"还没显示"的页没有保住的理由。
  ///
  /// [精简] 评估后**保留**（不是漏删）：pin 服务于**四个**存储中的"正在显示的这一份"，
  /// 而内容键只解决了其中一族的一部分问题 ——
  ///   · 页记录（TiebaKindRowPages）与三族**页索引**仍是整页 LRU：pin 掉的后果是行种类/
  ///     下标查不到（列表侧现由 currentPage 自持兜住，但 Message 列表的 liveRowCount、
  ///     Explore 的 rowCount 校验、Search/PostList 的自愈路径仍在共享存储上）；
  ///   · 帖子族（TiebaPostRowMetrics）本来就是整页键，没有内容键兜底；
  ///   · 行内容虽然内容键 + 跨页复用，但仍有行预算淘汰。
  /// 删掉 pin 的净效果是"正在显示的一页会更早被别的屏插页挤掉"，而它零运行成本（一次
  /// 集合判存），所以宁可留着。它**不服务于预取**（预取走 TiebaNuke 预取器，与页无关）。
  func syncPagePin() {
    let next = tiebaIsOnScreen ? pageKey : ""
    if pinnedPage != next {
      TiebaRowPagePins.shared.unpin(pinnedPage)
      pinnedPage = next
      TiebaRowPagePins.shared.pin(next)
    }
    if next.isEmpty { releaseRowPins() } else { scheduleVisibleRangeUpdate() }
  }

  func releaseRowPins() {
    TiebaPerformanceCenter.shared.setVisibleCount(0, owner: collectionView)
    nearbyModelTask?.cancel()
    nearbyModelTask = nil
    TiebaRowMetrics.shared.setPinnedIdentities([], width: 0, owner: pinOwner)
    TiebaSimpleRowMetrics.shared.setPinnedIdentities([], width: 0, owner: pinOwner)
  }

  /// 预取闸门（P0-1）：只有**高速甩动**（isFlinging，或平滑速度超过阈值）才暂停/停止预取；
  /// 慢速跟手拖拽与减速期一律放行，让 Nuke 预取器自身的低优先级并发限流控压。
  private var isScrollInteractionActive: Bool {
    guard isTouchInteractionActive else { return false }
    return isFlinging || abs(smoothedScrollVelocityY) > Self.flingVelocityThreshold
  }

  /// 真正离屏（曾上屏且现在不在窗上）：后台活可降档。
  var isOffScreen: Bool { hasBeenOnScreen && !tiebaIsOnScreen }

  func updatePrefetcherPause() {
    // 离屏 ∥ 查看器打开：两个条件合成一处（否则"打开查看器 → 列表离屏 → 关
    // 查看器"会把离屏的那次暂停覆盖成运行态）。
    prefetcher.isPaused = isBrowserPresented || !tiebaIsOnScreen
  }

  /// 图片带的**初始**预取区间：与带视口相交的格 + 其后 2 格（与
  /// TiebaFeedRowView.extendStripLoadWindow 同一口径：预取与展示必须同窗口，
  /// 否则两边各自解码一遍）。未上屏的行带偏移恒为 0（首格左缘对齐内容列）。
  private func stripPrefetchRange(_ row: TiebaFeedRowModel) -> Range<Int> {
    let frames = row.plan.mediaItemFrames
    guard !frames.isEmpty, let mediaFrame = row.plan.mediaFrame, mediaFrame.width > 0 else {
      return 0..<0
    }
    var last = -1
    for (index, frame) in frames.enumerated() where frame.minX < mediaFrame.width {
      last = max(last, index)
    }
    guard last >= 0 else { return 0..<0 }
    return 0..<min(last + 3, frames.count)
  }

  /// 视口区间（含端点）：同一 runloop 内的连续 willDisplay / didEndDisplaying 合并成一次查询，
  /// 避免 120Hz 滚动时每个 cell 进出视口都同步触发 `indexPathsForVisibleItems` 全表扫描。
  func scheduleVisibleRangeUpdate() {
    guard onListEvent != nil || !currentIdentities.isEmpty,
      !visibleRangeUpdateScheduled
    else { return }
    visibleRangeUpdateScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.visibleRangeUpdateScheduled = false
      self.updateVisibleRange()
    }
  }

  /// [P0 可见行优先恢复] 在显窗口（含 ±2 行缓冲）的内容身份登记 pin：
  /// 超过 512 行的长列表继续滚动 / 内存告警裁剪时，正在显示的行永不参与 LRU 淘汰。
  private func pinVisibleContentIdentities(first: Int, last: Int) {
    guard tiebaIsOnScreen, currentIdentities.count == itemCount, itemWidth > 0 else { releaseRowPins(); return }
    TiebaPerformanceCenter.shared.setVisibleCount(last - first + 1, owner: collectionView)
    let start = max(0, first - 2)
    let end = min(itemCount - 1, last + 2)
    guard start <= end else { return }
    var feedIdentities: [TiebaRowDiff.Entry.Identity] = []
    var simpleIdentities: [TiebaRowDiff.Entry.Identity] = []
    for index in start...end {
      let kind = currentPage?.kind(at: index) ?? .simple
      switch kind {
      case .feed: feedIdentities.append(currentIdentities[index])
      case .simple: simpleIdentities.append(currentIdentities[index])
      case .post: break
      }
    }
    TiebaRowMetrics.shared.setPinnedIdentities(feedIdentities, width: itemWidth, owner: pinOwner)
    TiebaSimpleRowMetrics.shared.setPinnedIdentities(simpleIdentities, width: itemWidth, owner: pinOwner)
    // 只把相邻屏的缓存缺口交给后台，布局查询与媒体预取不触发同步测量。
    nearbyModelTask?.cancel()
    let width = itemWidth
    let key = pageKey
    let radius = min(12, max(4, last - first + 1))
    var gaps: [(Bool, Int, TiebaRowDiff.Entry.Identity)] = []
    for distance in 1...radius {
      for index in [last + distance, first - distance] where currentIdentities.indices.contains(index) {
        guard let sub = subIndex(at: index) else { continue }
        switch currentPage?.kind(at: index) {
        case .feed where rowFamilyFeedModel(at: index, width: width) == nil:
          gaps.append((true, sub, currentIdentities[index]))
        case .simple where rowFamilySimpleModel(at: index, width: width) == nil:
          gaps.append((false, sub, currentIdentities[index]))
        default: break
        }
      }
    }
    guard !gaps.isEmpty else { return }
    nearbyModelTask = Task.detached(priority: .utility) { [gaps] in
      for (feed, sub, identity) in gaps {
        guard !Task.isCancelled else { return }
        if feed {
          _ = TiebaRowMetrics.shared.ensureFeedRow(identity: identity, pageKey: key, index: sub, containerWidth: width)
        } else {
          _ = TiebaSimpleRowMetrics.shared.ensureRow(identity: identity, pageKey: key, index: sub, containerWidth: width)
        }
      }
    }
  }

  private func updateVisibleRange() {
    let visible = collectionView.indexPathsForVisibleItems
    guard !visible.isEmpty else {
      lastVisibleRange = nil
      releaseRowPins()
      return
    }
    var first = Int.max
    var last = Int.min
    for path in visible {
      first = min(first, path.item)
      last = max(last, path.item)
    }
    let rangeChanged = lastVisibleRange?.start != first || lastVisibleRange?.end != last
    if rangeChanged {
      lastVisibleRange = (first, last)
      pinVisibleContentIdentities(first: first, last: last)
      onListEvent?(.visibleRangeChange(start: first, end: last, count: itemCount))
    } else {
      // 行数/身份换页但视口区间没变时也要刷新 pin（例如同页重推或窗口裁剪）。
      pinVisibleContentIdentities(first: first, last: last)
    }
  }

  /// 重新计算触底阈值对应的 offset，并把当前状态按旧语义武装/触发。
  /// offset 缓存后 scrollViewDidScroll 每帧只做一次比较，不再重复读 contentSize/inset。
  private func rebuildReachEndGate() {
    reachEndGateDirty = false
    guard itemCount > 0, pageKey.isEmpty == false else {
      reachEndGate = nil
      return
    }
    let inset = collectionView.adjustedContentInset
    let viewport = collectionView.bounds.height
    let contentHeight = collectionView.contentSize.height
    guard viewport > 0, contentHeight > 0 else {
      reachEndGate = nil
      return
    }
    let triggerDistance = max(reachEndThreshold, 0) * viewport
    reachEndGate = ReachEndGate(
      triggerOffsetY: contentHeight + inset.bottom - viewport - triggerDistance
    )
  }

  func updateReachEnd() {
    rebuildReachEndGate()
    guard let gate = reachEndGate else { return }
    if collectionView.contentOffset.y >= gate.triggerOffsetY {
      guard reachEndArmed else { return }
      reachEndArmed = false
      onListEvent?(.reachEnd(count: itemCount))
    } else {
      reachEndArmed = true
    }
  }

  /// 逐帧热路径：闸门有效时只比较缓存的 triggerOffsetY。布局/页数据变化会把
  /// reachEndGateDirty 置真，下一帧再走一次完整重算；离开阈值区仍会重新武装。
  func updateReachEndDuringScroll(_ scrollView: UIScrollView) {
    if reachEndGateDirty || reachEndGate == nil {
      updateReachEnd()
      return
    }
    guard let gate = reachEndGate else { return }
    let y = scrollView.contentOffset.y
    if reachEndArmed {
      guard y >= gate.triggerOffsetY else { return }
      reachEndArmed = false
      onListEvent?(.reachEnd(count: itemCount))
    } else if y < gate.triggerOffsetY {
      reachEndArmed = true
    }
  }
  public func collectionView(
    _ collectionView: UICollectionView,
    willDisplay cell: UICollectionViewCell,
    forItemAt indexPath: IndexPath
  ) {
    scheduleVisibleRangeUpdate()
    // 预配置时缺失的 cell 可能在重推落地后才进入视口。
    if !missingVisibleRowKeys.isEmpty, !isRecoveringMissingRows,
       let item = dataSource.itemIdentifier(for: indexPath),
       missingVisibleRowKeys.contains(MissingRowKey(width: itemWidth, pageKey: item.pageKey, identity: item.identity)) {
      DispatchQueue.main.async { [weak self] in self?.recoverMissingVisibleRowsIfNeeded() }
    }
    updateReachEndDuringScroll(collectionView)
    if canPlayEntranceAnimation { TiebaEntrance.play(on: cell) }
  }

  public func collectionView(
    _ collectionView: UICollectionView,
    didEndDisplaying cell: UICollectionViewCell,
    forItemAt indexPath: IndexPath
  ) {
    TiebaEntrance.cancel(on: cell)
    cell.layer.removeAnimation(forKey: "collapseShift")
    scheduleVisibleRangeUpdate()
  }

  // MARK: 前方预烘（04-11 + 04-16）

  /// 按 `contentOffset` 估出**滚动方向前方** 500pt 里的行，交给位图预热。
  ///
  /// 三个判据，缺一不可：
  ///   ① `isScrollInteractionActive == false`（P0-1：仅高速甩动期让位）—— 高速甩动时
  ///      主线程最忙，且 500pt 前方窗口几帧就被掠过，预热性价比低；慢速跟手拖拽与
  ///      低速减速期放行，那正是新行涌进来、最需要提前量的窗口。
  ///   ② 0.1s 节流 —— `scrollViewDidScroll` 每帧都来，不节流等于每帧算一次布局。
  ///   ③ 在屏 + 有页键 —— 离屏预热是纯浪费（缓存还会被 byteBudget 挤掉）。
  func prewarmAheadDuringScroll(_ scrollView: UIScrollView) {
    guard pageKey.isEmpty == false, tiebaIsOnScreen else { return }
    guard isScrollInteractionActive == false else { return }
    let now = CACurrentMediaTime()
    guard now - lastAheadPrewarmTime >= Self.aheadPrewarmInterval else { return }
    lastAheadPrewarmTime = now
    guard let paths = aheadIndexPaths(scrollView), paths.isEmpty == false else { return }
    prewarmFeedBitmaps(at: paths)
  }

  /// 前方窗口内的行下标，按「离视口由近到远」排序（预算有限时先烘最近的那几行）。
  private func aheadIndexPaths(_ scrollView: UIScrollView) -> [IndexPath]? {
    // 0 section 时 numberOfItems(inSection: 0) 会抛 NSInternalInconsistencyException（真机崩溃栈）。
    guard currentItemCount > 0 else { return nil }
    let offsetY = scrollView.contentOffset.y
    let viewportHeight = scrollView.bounds.height
    guard viewportHeight > 0 else { return nil }
    // 方向：用已有的平滑速度；为 0（刚起步）时按「往下」算 —— 用户绝大多数是往下翻。
    let downward = smoothedScrollVelocityY >= 0
    let windowMin: CGFloat
    let windowMax: CGFloat
    if downward {
      windowMin = offsetY + viewportHeight
      windowMax = windowMin + Self.aheadPrewarmLookahead
    } else {
      windowMax = offsetY
      windowMin = max(0, windowMax - Self.aheadPrewarmLookahead)
    }
    guard windowMax > windowMin else { return nil }
    let rect = CGRect(
      x: 0,
      y: windowMin,
      width: max(scrollView.bounds.width, 1),
      height: windowMax - windowMin
    )
    // 布局已就位时 `layoutAttributesForElements` 只做一次二分查找 + 区间收集，不触发布局。
    guard
      let attributes = collectionView.collectionViewLayout.layoutAttributesForElements(in: rect),
      attributes.isEmpty == false
    else { return nil }
    // 只取 cell：查询区间可能顺带命中页脚，页脚的 indexPath.item 也是 0，混进来会被
    // 当成第 0 行预热。layout 返回的顺序就是 y 升序，直接头/尾截取无需排序分配。
    let maxRows = Self.maxBitmapPrewarmRows
    var result: [IndexPath] = []
    result.reserveCapacity(maxRows)
    if downward {
      for attr in attributes where attr.representedElementCategory == .cell {
        result.append(IndexPath(item: attr.indexPath.item, section: 0))
        if result.count == maxRows { break }
      }
    } else {
      for attr in attributes.reversed() where attr.representedElementCategory == .cell {
        result.append(IndexPath(item: attr.indexPath.item, section: 0))
        if result.count == maxRows { break }
      }
    }
    return result.isEmpty ? nil : result
  }

  /// 放闸/停稳后只把当前可见窗口排进下一 runloop 的预取队；真正启动统一由
  /// schedulePrefetchFlush 在「非高速甩动」窗口执行（慢速拖拽/减速期也放行，见 P0-1）。
  func prefetchVisibleWindow() {
    guard pageKey.isEmpty == false, tiebaIsOnScreen else { return }
    enqueueDeferredPrefetch(collectionView.indexPathsForVisibleItems)
    schedulePrefetchFlush()
  }
  public func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
    // 不在 prefetch 回调里直接启动 Nuke/位图烘制：先入有界队列，下一 runloop
    // 且**不在高速甩动**时才真正执行（P0-1：慢速跟手拖拽/减速期放行，交给 Nuke
    // 预取器自身的低优并发限流）。只有真甩动时主线程才不被"预取 → 解码/建任务"的
    // 同步头段打断。
    enqueueDeferredPrefetch(indexPaths)
  }

  private func enqueueDeferredPrefetch(_ indexPaths: [IndexPath]) {
    guard pageKey.isEmpty == false else { return }
    let limit = TiebaNuke.prefetchLimit(Self.maxDeferredPrefetchRows)
    guard limit > 0 else { return }
    var remaining = limit - deferredPrefetchIndexes.count
    if remaining <= 0 {
      schedulePrefetchFlush()
      return
    }
    for path in indexPaths where remaining > 0 {
      if deferredPrefetchIndexes.insert(path.item).inserted {
        remaining -= 1
      }
    }
    schedulePrefetchFlush()
  }

  func schedulePrefetchFlush() {
    guard prefetchFlushScheduled == false else { return }
    prefetchFlushScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.prefetchFlushScheduled = false
      // P0-1：闸门口径 = 仅高速甩动；慢速拖拽/减速期放行。
      guard self.isScrollInteractionActive == false, self.tiebaIsOnScreen else { return }
      self.flushDeferredPrefetch()
    }
  }

  private func flushDeferredPrefetch() {
    // P0-1：只有高速甩动期才压住；慢速拖拽/减速期放行（Nuke 自身低优并发限流兜底）。
    guard pageKey.isEmpty == false, tiebaIsOnScreen, isScrollInteractionActive == false else {
      return
    }
    // 预取是机会性工作：后台/离线/低数据模式/昂贵链路（蜂窝/热点）一律不发。
    guard TiebaNuke.allowsOpportunisticNetworkWork else { return }
    let rowLimit = TiebaNuke.prefetchLimit(Self.maxSettledPrefetchRows)
    let requestLimit = TiebaNuke.prefetchLimit(Self.maxImagePrefetchRequests)
    guard rowLimit > 0, requestLimit > 0 else { return }
    var selected: [Int] = []
    var seen = Set<Int>()
    var visibleMax = Int.min
    for path in collectionView.indexPathsForVisibleItems {
      visibleMax = max(visibleMax, path.item)
      if seen.insert(path.item).inserted, selected.count < rowLimit {
        selected.append(path.item)
      }
    }
    // 延迟队列按距当前可见窗口（下方最近优先）的距离消费，不再按行下标升序把
    // 预算喂给已经滚过的上方旧行；越界旧下标顺带丢弃。
    let count = itemCount
    let target = visibleMax == Int.min ? 0 : visibleMax
    let sortedDeferred = deferredPrefetchIndexes
      .filter { $0 >= 0 && $0 < count }
      .sorted { lhs, rhs in
        func distance(_ index: Int) -> Int {
          // 优先前方（下方）行：下方距离按 1×，上方旧行按 2×+1 折价。
          if index >= target { return index - target }
          return (target - index) * 2 + 1
        }
        let dl = distance(lhs)
        let dr = distance(rhs)
        return dl == dr ? lhs < rhs : dl < dr
      }
    for index in sortedDeferred {
      if selected.count >= rowLimit { break }
      if seen.insert(index).inserted {
        selected.append(index)
      }
    }
    guard selected.isEmpty == false else { return }
    deferredPrefetchIndexes.subtract(selected)
    let paths = selected.map { IndexPath(item: $0, section: 0) }
    let requests = prefetchRequests(for: paths, limit: requestLimit)
    if requests.isEmpty == false {
      prefetcher.startPrefetching(with: requests)
    }
    prewarmFeedBitmaps(at: paths)
  }

  /// 位图预热（只写缓存、不 attach）。窗口硬上限 16 行；同键在途直接跳过，
  /// 避免 prefetch 回调反复为同一行重建 runs 与 Job。
  ///
  /// 闸门从「非滚动」放宽到「非高速甩动」（P0-1）：慢速拖拽/减速期也允许预热，
  /// 那正是新行涌进来的窗口；只有真甩动才让位。
  private func prewarmFeedBitmaps(at indexPaths: [IndexPath]) {
    // 仅高速甩动（isScrollInteractionActive == true）时停预热；慢速跟手拖动期放行小窗口（4 行），
    // 让即将滑入视口的卡片提前完成后台位图烘焙、首帧 0ms 命中缓存（可见行 LIFO 始终优先于预热）。
    guard pageKey.isEmpty == false, isScrollInteractionActive == false else { return }
    let store = TiebaFeedBitmapStore.shared
    guard store.totalBytes < store.byteBudget else { return }
    let traits = traitCollection
    let palette = self.palette.base
    let batchLimit = TiebaFeedScrollGate.shared.isDragging ? 4 : Self.maxBitmapPrewarmRows
    var submitted = 0
    for path in indexPaths.prefix(Self.maxBitmapPrewarmRows) {
      if submitted >= batchLimit { break }
      guard kind(at: path.item, pageKey: pageKey) == .feed else { continue }
      guard let model = rowFamilyFeedModel(at: path.item, width: itemWidth), model.isTopBanner == false else { continue }
      // 2. 先走零分配纯几何键查重：已缓存或已在途的行 O(1) 跳过，不再在主线程白跑 makeRuns。
      guard let key = TiebaFeedRowView.makeTextBitmapKey(
        model: model,
        palette: palette,
        traits: traits
      ), store.isCachedOrPending(key) == false else { continue }
      guard let job = TiebaFeedRowView.makeDeferredTextBitmapJob(
        model: model,
        palette: palette,
        traits: traits,
        key: key,
        epoch: 0
      ) else { continue }
      store.prewarm(job, traits: traits, model: model)
      submitted += 1
    }
  }

  public func collectionView(
    _ collectionView: UICollectionView,
    cancelPrefetchingForItemsAt indexPaths: [IndexPath]
  ) {
    for path in indexPaths {
      deferredPrefetchIndexes.remove(path.item)
    }
    let requests = prefetchRequests(for: indexPaths)
    guard requests.isEmpty == false else { return }
    prefetcher.stopPrefetching(with: requests)
  }
  /// 预取请求必须与展示侧同 URL（secureURL）+ 同处理器：Nuke 的缓存键含处理器，
  /// 裸 URL 预取既不命中展示缓存，还会把全尺寸位图写进内存缓存。
  private func prefetchRequests(for indexPaths: [IndexPath], limit: Int = .max) -> [ImageRequest] {
    guard TiebaPreferenceSnapshot.string("imageLoadType") != "all_no",
      TiebaPreferenceSnapshot.string("dataSaverMode") != "lite" else { return [] }
    let hideMedia = TiebaPreferenceSnapshot.bool("hideMedia", default: false)
    guard !pageKey.isEmpty else { return [] }
    // UIScreen.main 自 iOS 26 起废弃：像素口径取本视图 trait 的 displayScale。
    let scale = max(traitCollection.displayScale, 1)
    var seen = Set<ImageCacheKey>()
    var requests: [ImageRequest] = []
    func appendUnique(_ request: ImageRequest) {
      let key = TiebaNuke.pipeline.cache.makeImageCacheKey(for: request)
      if seen.insert(key).inserted { requests.append(request) }
    }
    func appendFeedMedia(_ url: URL?, maxPixel: CGFloat) {
      guard requests.count < limit, let url, maxPixel.isFinite, maxPixel > 0 else { return }
      appendUnique(TiebaNuke.listRequest(url: url, maxPixel: maxPixel, mode: .fit))
    }
    // 头像保持各自的展示处理器。
    func append(_ url: URL?, maxPixel: CGFloat, mode: TiebaNuke.Mode) {
      guard requests.count < limit, let url, maxPixel > 0 else { return }
      let secure = TiebaNuke.secureURL(url)
      let pixel = CGSize(width: maxPixel, height: maxPixel)
      appendUnique(
        ImageRequest(
          url: secure,
          processors: [
            mode == .fit
              ? TiebaNuke.fitProcessor(targetPixelSize: pixel)
              : TiebaNuke.resizeProcessor(targetPixelSize: pixel),
          ]
        )
      )
    }
    /// 显示档预取：与展示侧（tiebaPostLoadDisplayImage）传入同一组参数 ⇒ 同一
    /// 处理器 ⇒ 同一缓存键；尺寸/圆角不同就是另一次解码，不能只按 URL 去重。
    /// URL 不加工（显示档 = 服务端原样字段；CDN 的 sign 绑定变换段，改写会被
    /// 打回占位图，见 TiebaNuke「GIF 三档」注）。
    func appendDisplay(_ url: URL?, size: CGSize, radius: CGFloat) {
      guard requests.count < limit, let url, size.width > 1, size.height > 1 else { return }
      let secure = TiebaNuke.secureURL(url)
      let processor: any ImageProcessing = TiebaNuke.displayProcessor(
        targetSize: size, cornerRadius: radius, scale: scale)
      appendUnique(ImageRequest(url: secure, processors: [processor]))
    }
    for path in indexPaths {
      if requests.count >= limit { break }
      switch kind(at: path.item, pageKey: pageKey) {
      case .feed:
        guard let row = rowFamilyFeedModel(at: path.item, width: itemWidth), !row.isTopBanner else { continue }
        append(row.avatarURL, maxPixel: row.geometry.scene.avatarSize * scale, mode: .fit)
        if row.showsMedia && !hideMedia && !row.disableImages {
          if row.mediaIsStrip || row.mediaIsGrid {
            // 横滑首窗与展示侧一样只多加载两格，网格按各格长边取图。
            for index in stripPrefetchRange(row) where row.media.indices.contains(index) {
              appendFeedMedia(row.media[index].url, maxPixel: row.mediaMaxPixel(at: index, scale: scale))
            }
          } else {
            let url = row.media.first?.url ?? row.videoPosterURL
            appendFeedMedia(url, maxPixel: row.mediaMaxPixel(scale: scale))
          }
        }
        if row.showsForumChip {
          append(
            row.forumAvatarURL,
            maxPixel: TiebaFeedRowLayout.chipAvatarSize * scale,
            mode: .fit
          )
        }
      case .post:
        guard let row = postModel(at: path.item), !row.imagesHidden,
              row.preferences.imageLoadType != "all_no" else { continue }
        append(row.avatarURL, maxPixel: row.plan.avatarFrame.width * scale, mode: .fill)
        guard let imagesFrame = row.plan.imagesFrame, imagesFrame.width > 0 else { continue }
        let single = row.images.count == 1
        let mountedCap = (row.plan.role == .context || row.plan.imagesGrid)
          ? max(row.plan.imageItemFrames.count, 1)
          : TiebaPostRowLayout.maxImages
        let shownCount = min(row.images.count, mountedCap)
        guard shownCount > 0 else { continue }
        let frames = row.plan.imageItemFrames
        // 与帖子行懒加载同窗口：只预取初始可见 + 2 格（网格/单图整块都在视口内）。
        // 展示侧已改为按横滑窗口补图，这里若仍预取整行 9 张等于把省下的解码又做一遍。
        let indexes: [Int]
        if single || row.plan.imagesGrid || frames.count <= 1 {
          indexes = Array(0..<shownCount)
        } else {
          let count = min(shownCount, frames.count)
          var first = count
          var last = -1
          for index in 0..<count where frames[index].maxX > 0 && frames[index].minX < imagesFrame.width {
            first = min(first, index)
            last = max(last, index)
          }
          if last >= first {
            let margin = 2
            let lower = max(first - margin, 0)
            let upper = min(last + margin + 1, shownCount)
            indexes = Array(lower..<max(upper, lower))
          } else {
            indexes = Array(0..<min(3, shownCount))
          }
        }
        for index in indexes {
          guard row.images.indices.contains(index) else { continue }
          let image = row.images[index]
          let frame = single || !frames.indices.contains(index) ? imagesFrame : frames[index]
          guard let url = row.preferences.displayURL(for: image) else {
            continue
          }
          appendDisplay(url, size: frame.size, radius: TiebaPostRowLayout.imageRadius)
        }
      case .simple, .none:
        guard let row = rowFamilySimpleModel(at: path.item, width: itemWidth) else { continue }
        append(row.avatarURL, maxPixel: row.avatarSize * scale, mode: .fill)
      }
    }
    return requests
  }
}
