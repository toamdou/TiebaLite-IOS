// TiebaHotListViewController 的 数据/状态 分片（由 TiebaHotListViewController.swift 逐字拆出，行为与原实现完全一致）。
// 拆分纪律：只搬方法/嵌套类型；跨文件访问的 private 成员已放宽为 internal。
import UIKit

extension TiebaHotListViewController {

  // MARK: - 状态

  func showState(_ state: TiebaState, animated: Bool = false) {
    stateTransitionGeneration += 1
    let generation = stateTransitionGeneration
    collectionView.layer.removeAllAnimations()
    stateView.layer.removeAllAnimations()
    skeletonView.layer.removeAllAnimations()
    if case .loading = state {
      // 加载态：使用与榜单同形的独立骨架（页头占位 + 排名行），状态块隐藏。
      stateView.isHidden = true
      stateView.alpha = 1
      collectionView.isHidden = true
      collectionView.alpha = 1
      collectionView.transform = .identity
      skeletonView.isHidden = false
      skeletonView.alpha = 1
      return
    }
    let fromSkeleton = skeletonView.isHidden == false
    let wasShowingList = collectionView.isHidden == false
    let shouldAnimate = animated
      && (wasShowingList || fromSkeleton)
      && !TiebaReduceMotion.isEnabled
      && view.window != nil
    stateView.state = state
    stateView.isHidden = false
    if shouldAnimate {
      stateView.alpha = 0
      stateView.transform = CGAffineTransform(translationX: 0, y: 6)
      TiebaAnimation.animate(
        curve: .easeOut,
        duration: TiebaAnimationDuration.stateChange,
        options: [.beginFromCurrentState, .allowUserInteraction],
        animations: {
          self.collectionView.alpha = 0
          self.skeletonView.alpha = 0
          self.stateView.alpha = 1
          self.stateView.transform = .identity
        },
        completion: { [weak self] _ in
          guard let self, generation == self.stateTransitionGeneration else { return }
          self.collectionView.isHidden = true
          self.collectionView.alpha = 1
          self.collectionView.transform = .identity
          self.skeletonView.isHidden = true
          self.skeletonView.alpha = 1
          self.stateView.alpha = 1
          self.stateView.transform = .identity
        }
      )
    } else {
      collectionView.isHidden = true
      collectionView.alpha = 1
      collectionView.transform = .identity
      skeletonView.isHidden = true
      skeletonView.alpha = 1
      stateView.alpha = 1
      stateView.transform = .identity
    }
  }

  func showList() {
    stateTransitionGeneration += 1
    let generation = stateTransitionGeneration
    collectionView.layer.removeAllAnimations()
    stateView.layer.removeAllAnimations()
    skeletonView.layer.removeAllAnimations()
    let fromSkeleton = skeletonView.isHidden == false
    let fromState = stateView.isHidden == false || fromSkeleton
    collectionView.isHidden = false
    scheduleTopAnchorAfterRefresh()
    let shouldAnimate = fromState
      && !TiebaReduceMotion.isEnabled
      && view.window != nil
    guard shouldAnimate else {
      stateView.isHidden = true
      stateView.alpha = 1
      skeletonView.isHidden = true
      skeletonView.alpha = 1
      collectionView.alpha = 1
      collectionView.transform = .identity
      return
    }
    collectionView.alpha = 0
    collectionView.transform = CGAffineTransform(translationX: 0, y: 6)
    TiebaAnimation.animate(
      curve: .easeOut,
      duration: TiebaAnimationDuration.stateChange,
      options: [.beginFromCurrentState, .allowUserInteraction],
      animations: {
        self.collectionView.alpha = 1
        self.collectionView.transform = .identity
        self.stateView.alpha = 0
        if fromSkeleton { self.skeletonView.alpha = 0 }
      },
      completion: { [weak self] _ in
        guard let self, generation == self.stateTransitionGeneration else { return }
        self.stateView.isHidden = true
        self.stateView.alpha = 1
        self.skeletonView.isHidden = true
        self.skeletonView.alpha = 1
        self.collectionView.alpha = 1
        self.collectionView.transform = .identity
        self.scheduleTopAnchorAfterRefresh()
      }
    )
  }

  /// 刷新成功后的可验证 top anchor：立即 + 布局后 + 下一轮主队列各锁一次。
  func cancelPendingTopAnchorRefresh() {
    topAnchorGeneration += 1
    needsTopAnchorAfterRefresh = false
  }

  func scheduleTopAnchorAfterRefresh() {
    guard needsTopAnchorAfterRefresh else { return }
    topAnchorGeneration += 1
    let generation = topAnchorGeneration
    let lockTop = { [weak self] in
      guard let self, self.topAnchorGeneration == generation else { return }
      let target = TiebaExploreRefreshAnchor.targetY(for: self.collectionView)
      self.collectionView.setContentOffset(
        CGPoint(x: self.collectionView.contentOffset.x, y: target),
        animated: false
      )
    }
    lockTop()
    DispatchQueue.main.async { [weak self] in
      guard let self, self.topAnchorGeneration == generation else { return }
      self.collectionView.layoutIfNeeded()
      lockTop()
      DispatchQueue.main.async { [weak self] in
        guard let self, self.topAnchorGeneration == generation else { return }
        lockTop()
        #if DEBUG
        TiebaExploreRefreshAnchor.logIfClipped(context: "explore-hot.refresh", scrollView: self.collectionView)
        #endif
        self.cancelPendingTopAnchorRefresh()
      }
    }
  }

  /// 热榜 cell 字体/行高实时跟随 Dynamic Type；只重配在屏行与页头/页脚，不发网络请求，
  /// 也不整表 reloadData（离屏行复用时会按新字号世代重新 configure）。
  func contentSizeDidChange() {
    guard isViewLoaded else { return }
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    lastTypographyGeneration = TiebaTypography.generation
    refreshVisibleHotPresentation(typographyChanged: true)
    collectionView.collectionViewLayout.invalidateLayout()
  }

  /// 应用内字号/界面字号/外观档变更：旧字体/旧卡面几何在屏 cell 会被新 generation key
  /// 的高度缓存污染，先按新 token 重配可见行与页头/页脚，再失效布局重测高度
  /// （世代未变则不动，避免重复无谓刷新）。
  func reloadForTypographyChangeIfNeeded() {
    guard isViewLoaded else { return }
    let typographyGeneration = TiebaTypography.generation
    let appearanceGeneration = TiebaListAppearance.generation
    guard typographyGeneration != lastTypographyGeneration
      || appearanceGeneration != lastAppearanceGeneration
    else { return }
    lastTypographyGeneration = typographyGeneration
    lastAppearanceGeneration = appearanceGeneration
    refreshVisibleHotPresentation(typographyChanged: true)
    collectionView.collectionViewLayout.invalidateLayout()
  }

  /// 主题变化：页面底、刷新控件、状态视图与页头/行色一起重刷（由 Explore 转发）。
  /// 只更新可见 cell / header / footer，不再整表 reloadData。
  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    view.backgroundColor = TiebaExploreSurface.listBackground
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
    refreshVisibleHotPresentation(typographyChanged: false)
  }

  /// 局部刷新当前可见 cell / 页头 / 页脚（主题或字号变化），不重建整表。
  func refreshVisibleHotPresentation(typographyChanged: Bool) {
    let header = collectionView.supplementaryView(
      forElementKind: UICollectionView.elementKindSectionHeader,
      at: IndexPath(item: 0, section: 0)
    ) as? TiebaHotHeaderView
    if typographyChanged {
      header?.refreshTypography()
    } else {
      header?.refreshTheme()
    }
    refreshVisibleHotRanks()
    if let footer = collectionView.supplementaryView(
      forElementKind: UICollectionView.elementKindSectionFooter,
      at: IndexPath(item: 0, section: 0)
    ) as? TiebaHotFooterView {
      footer.refreshAppearance(typographyChanged: typographyChanged)
    }
  }

  /// 页面聚焦（tab 选中/从二级页返回）：不拉网络，只做可见行预热与布局复查。
  func handleFocus() {
    guard isViewLoaded else { return }
    reloadForTypographyChangeIfNeeded()
    refilterThreadsIfNeeded()
    collectionView.collectionViewLayout.invalidateLayout()
    scheduleWarmupForVisibleRows()
  }

  func filterSignature() -> String {
    "\(TiebaBlockStore.changeVersion)#\(TiebaPreferenceSnapshot.bool("filterDeletedThreads", default: true))"
      + "#\(TiebaPreferenceSnapshot.bool("filterReplyFeedCards", default: true))"
  }

  /// 屏蔽词/拉黑用户或过滤偏好在别处变化后，重新过滤已在屏的热榜缓存行。
  /// 只按被移除的原下标做局部删除，不再整表 reloadData。
  func refilterThreadsIfNeeded() {
    let signature = filterSignature()
    guard signature != lastFilterSignature else { return }
    lastFilterSignature = signature
    guard !threads.isEmpty else { return }
    let predicate = visibleThreadPredicate()
    var filtered: [RankedThread] = []
    filtered.reserveCapacity(threads.count)
    var removed = IndexSet()
    for (index, thread) in threads.enumerated() {
      if predicate(thread.thread) {
        filtered.append(thread)
      } else {
        removed.insert(index)
      }
    }
    guard !removed.isEmpty else { return }
    threads = filtered
    applyThreadRemoval(removedIndices: removed)
  }

  /// 页被切到前台：布局可能因离屏期间 trait/字号变化过期，失效一次并预热可见行。
  func handleBecameVisible() {
    guard isViewLoaded else { return }
    reloadForTypographyChangeIfNeeded()
    collectionView.collectionViewLayout.invalidateLayout()
    scheduleWarmupForVisibleRows()
  }

  func reload() {
    requestSeq += 1
    let seq = requestSeq
    let tab = activeTab
    let wasUserRefresh = refreshControl.isRefreshing
    topAnchorGeneration += 1
    needsTopAnchorAfterRefresh = wasUserRefresh
    let keepHeader = threads.isEmpty && preserveHeaderOnEmptyLoad
    preserveHeaderOnEmptyLoad = false
    isReloading = (threads.isEmpty == false || keepHeader) && footerState != .loading
    if threads.isEmpty && !keepHeader { showState(.loading) }
    // 旧内容仍在（stale-while-revalidate）或切分类保留页头时：只局部更新页头 loading 态，
    // 不再整表 reloadData；真正的新数据在响应到达后由下面的一次性 reloadData 发布。
    refreshHeaderReloadingState()
    reloadTask?.cancel()
    reloadTask = Task { @MainActor [weak self] in
      defer {
        if let self, seq == self.requestSeq {
          self.reloadTask = nil
          self.refreshControl.endRefreshing()
          // 程序化刷新（底栏重按）把 offset 压到了刷新位；失败路径不会再锁顶，
          // 收尾时若仍停在刷新位且用户没在拖动，回滚到静止位。
          let top = -self.collectionView.adjustedContentInset.top
          if !self.collectionView.isDragging, !self.collectionView.isDecelerating,
            self.collectionView.contentOffset.y < top - 0.5
          {
            self.collectionView.setContentOffset(
              CGPoint(x: self.collectionView.contentOffset.x, y: top),
              animated: !TiebaReduceMotion.isEnabled
            )
          }
        }
      }
      do {
        let hot = try await TiebaFeedAPI.hotThreadList(tabCode: tab)
        // 加载中点第二个分类：旧 tab 的响应一律丢弃。
        guard let self, !Task.isCancelled, seq == self.requestSeq, tab == self.activeTab
        else { return }
        var topicIDs = Set<String>()
        self.topics = hot.topics.filter {
          !$0.id.isEmpty && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && topicIDs.insert($0.id).inserted
        }
        var tabCodes = Set<String>()
        self.tabs = hot.tabs.filter {
          !$0.code.isEmpty && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && tabCodes.insert($0.code).inserted
        }
        self.threads = self.visibleThreads(hot.threads)
        self.lastFilterSignature = self.filterSignature()
        // 内容已到：先复位重载态再刷新页头，spinner/半透明才不会永久停在页头。
        self.isReloading = false
        // 页脚回到「全部展示」：上一次失败留下的重试药丸在这里清掉。
        self.updateFooterState(.none)
        // 唯一一次整表发布：topics/tabs/threads 一次性上屏（由整页 180ms 淡入交接，
        // 不做逐行入场/弹跳/强缩放）。
        self.collectionView.reloadData()
        if self.threads.isEmpty {
          self.cancelPendingTopAnchorRefresh()
          self.showState(.empty(
            image: "flame",
            text: "暂无热榜内容",
            secondary: "稍后再来看看吧",
            retryTitle: "刷新"
          ), animated: true)
        } else {
          self.showList()
        }
        if wasUserRefresh { TiebaSceneHaptics.fire("action-success") }
        // 首屏落位本身就是一次「滚动停稳」：把可见前两条交给进帖预热（动态流同一入口）。
        DispatchQueue.main.async { [weak self] in self?.scheduleWarmupForVisibleRows() }
      } catch {
        guard let self, !Task.isCancelled, seq == self.requestSeq else { return }
        self.isReloading = false
        self.cancelPendingTopAnchorRefresh()
        let message = TiebaErrorCopy.message(for: error)
        if self.threads.isEmpty {
          self.showState(
            .error(message: message, image: "exclamationmark.triangle", retryTitle: "刷新"),
            animated: true
          )
        } else {
          // 数据没变，只需把页头的重载态收掉（局部更新，不整表重载）；
          // 页脚换成可点的重试药丸（与 KindList 三态口径一致，失败不再只能下拉）。
          self.updateFooterState(.retry)
          self.refreshHeaderReloadingState()
          self.showList()
          TiebaStatusPill.shared.show(
            message: TiebaErrorCopy.isOffline(error) ? "网络不可用，请检查连接后重试" : message,
            style: .error
          )
        }
        if wasUserRefresh { TiebaSceneHaptics.fire("action-fail") }
      }
    }
  }

  /// 页头 loading 态的局部更新：只改 spinner 行可见性与旧内容透明度（以及切 Tab 时的
  /// chip 选中态），仅在 spinner 行高度变化时才失效一次布局重算页头自撑高度；
  /// 不触发 cell 重建、不改变可见行数据 —— 替代此前「改 loading 态就整表 reloadData」。
  func refreshHeaderReloadingState() {
    guard let header = collectionView.supplementaryView(
      forElementKind: UICollectionView.elementKindSectionHeader,
      at: IndexPath(item: 0, section: 0)
    ) as? TiebaHotHeaderView else { return }
    header.setActiveTab(activeTab)
    if header.setLoading(isReloading) {
      // 页头高度随 spinner 行出现/消失变化：弱失效布局（局部重算），不动 cell 数据。
      collectionView.collectionViewLayout.invalidateLayout()
    }
  }

  /// 落地过滤：热榜行在**落地**前统一过 TiebaFeedFilter（与吧页、动态流同一份判据：
  /// 已删推荐卡 / 「回复：」卡 / 屏蔽词 / 拉黑用户）。屏蔽作者写 TiebaBlockStore 后，
  /// 重新拉取/下拉刷新也必须拿到过滤后的列表，否则被屏蔽的作者与词在刷新后原样复活。
  /// 保留接口原序号，过滤与去重后不重新排位。
  func visibleThreadPredicate() -> (TiebaFeedAPI.Hot.Thread) -> Bool {
    let filter = TiebaPostBlockFilter.load()
    let filterDeleted = TiebaPreferenceSnapshot.bool("filterDeletedThreads", default: true)
    let filterReply = TiebaPreferenceSnapshot.bool("filterReplyFeedCards", default: true)
    return { thread in
      TiebaFeedFilter.isVisible(
        thread.item,
        filterAds: false,
        filterDeleted: filterDeleted,
        filterReply: filterReply,
        filter: filter
      )
    }
  }

  func visibleThreads(_ threads: [TiebaFeedAPI.Hot.Thread]) -> [RankedThread] {
    guard !threads.isEmpty else { return [] }
    let allowed = visibleThreadPredicate()
    var seen = Set<String>()
    return threads.enumerated().compactMap { index, thread in
      let item = TiebaFeedFilter.sanitized(thread.item)
      guard allowed(thread), !item.id.isEmpty, !item.resolvedThreadTarget().threadId.isEmpty,
            !item.plainTextForCopy.isEmpty, seen.insert(item.id).inserted else { return nil }
      var visible = thread
      visible.item = item
      return RankedThread(rank: index + 1, thread: visible)
    }
  }

  /// 删行后的收尾：能定位原下标时只做 batch delete（名次随可见行局部重配），
  /// 避免整表重建；空了仍切空状态。未提供下标（旧调用路径兜底）才退回 reloadData。
  func applyThreadRemoval(removedIndices: IndexSet? = nil) {
    if threads.isEmpty {
      // 过滤/拉黑删空：同样只做局部删除，不整表 reloadData，再交给空状态覆盖。
      let visibleCount = collectionView.numberOfItems(inSection: 0)
      if visibleCount > 0 {
        let all = (0..<visibleCount).map { IndexPath(item: $0, section: 0) }
        collectionView.performBatchUpdates({
          self.collectionView.deleteItems(at: all)
        }, completion: nil)
      }
      updateFooterState(.hidden)
      showState(.empty(
        image: "flame",
        text: "暂无热榜内容",
        secondary: "稍后再来看看吧",
        retryTitle: "刷新"
      ), animated: true)
      return
    }
    let visibleCount = collectionView.numberOfItems(inSection: 0)
    var deletes: [IndexPath] = []
    if let removedIndices {
      deletes = removedIndices.map { IndexPath(item: $0, section: 0) }
    }
    let validBatchDelete = !deletes.isEmpty
      && visibleCount - deletes.count == threads.count
      && deletes.allSatisfy { $0.item >= 0 && $0.item < visibleCount }
    if validBatchDelete {
      collectionView.performBatchUpdates({
        self.collectionView.deleteItems(at: deletes)
      }, completion: { [weak self] _ in
        self?.refreshVisibleHotRanks()
      })
    } else {
      collectionView.reloadData()
      refreshVisibleHotRanks()
    }
    showList()
  }

  /// 行位置（首/中/末）→ 控制连续卡片圆角与末行分割线隐藏。
  func rowPosition(at index: Int) -> TiebaHotRowPosition {
    if threads.count <= 1 { return .single }
    if index <= 0 { return .first }
    if index >= threads.count - 1 { return .last }
    return .middle
  }

  /// 统一配置热榜行：内容 + 位置 + 吧名点击（按线程 id 现查，避免删行/换 tab 错位）。
  func configureHotCell(_ cell: TiebaHotListCell, at indexPath: IndexPath) {
    guard threads.indices.contains(indexPath.item) else { return }
    let thread = threads[indexPath.item]
    cell.configure(
      rank: thread.rank,
      thread: thread.thread,
      availableWidth: collectionView.bounds.width - 2 * max(0, lastAppliedColumnInset),
      position: rowPosition(at: indexPath.item)
    )
    let id = thread.item.id
    cell.onOpenForum = id.isEmpty ? nil : { [weak self] in self?.openForum(ofThread: id) }
  }

  /// 删除后更新首尾分隔线，保留原始名次。
  func refreshVisibleHotRanks() {
    for indexPath in collectionView.indexPathsForVisibleItems {
      guard threads.indices.contains(indexPath.item),
        let cell = collectionView.cellForItem(at: indexPath) as? TiebaHotListCell
      else { continue }
      configureHotCell(cell, at: indexPath)
    }
  }

  func configureFooter(_ footer: TiebaHotFooterView) {
    footer.configure(state: threads.isEmpty ? .hidden : footerState) { [weak self] in
      guard let self, self.footerState == .retry, self.reloadTask == nil else { return }
      self.updateFooterState(.loading)
      self.reload()
    }
  }

  func updateFooterState(_ state: TiebaKindFooterState) {
    guard footerState != state else { return }
    footerState = state
    // 失效布局只保证重新测高，屏内复用的页脚也要立即更新按钮和加载状态。
    if let footer = collectionView.supplementaryView(
      forElementKind: UICollectionView.elementKindSectionFooter,
      at: IndexPath(item: 0, section: 0)
    ) as? TiebaHotFooterView { configureFooter(footer) }
    collectionView.collectionViewLayout.invalidateLayout()
  }

  /// 滚动停稳后把可见行交给进帖预热（issue #16 第 4 点；动态流同一入口）。
  /// ids 按可见顺序给（第一条最可能被点开）；空列表/无 id 直接跳过。
  func scheduleWarmupForVisibleRows() {
    guard isViewLoaded, !threads.isEmpty else { return }
    let ids = collectionView.indexPathsForVisibleItems
      .sorted { $0.item < $1.item }
      .compactMap { indexPath -> String? in
        guard threads.indices.contains(indexPath.item) else { return nil }
        let id = threads[indexPath.item].item.id
        return id.isEmpty ? nil : id
      }
    guard !ids.isEmpty else { return }
    TiebaThreadWarmup.schedule(ids)
  }
}
