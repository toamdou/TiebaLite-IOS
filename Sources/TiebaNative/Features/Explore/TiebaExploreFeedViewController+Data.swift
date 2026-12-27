// 发现流控制器 · 数据面（纯强类型 TiebaTypedFeedItem，零 [String: Any]）
import UIKit

extension TiebaExploreFeedViewController {
  // MARK: - 数据

  func reload() {
    footerRetryNeedsRefresh = false
    if segment == .concern, !isLoggedIn {
      waitingForLogin = true
      cancelAllLoads()
      cancelPendingTopAnchorRefresh()
      list.endRefreshing()
      // 未登录不保留上一账号的关注流数据（状态层是透明覆盖层，旧行会透出来）。
      replaceItems([])
      expandedIds = []
      pageTag = ""
      page = 1
      hasMore = false
      lastLoadedAt = .distantPast
      publishFresh()
      showState(.login(text: "请先登录", secondary: "登录后查看关注动态"), animated: true)
      return
    }
    if segment == .concern { waitingForLogin = false }
    // 新代际：取消旧首屏/翻页任务；旧回包即使晚到也按 loadGeneration 丢弃。
    loadGeneration += 1
    let generation = loadGeneration
    paginationSeq += 1
    paginationTask?.cancel()
    paginationTask = nil
    reloadTask?.cancel()
    isLoading = true
    isLoadingMore = false
    loadMoreAwaitingLand = false
    (list.customHeaderView as? TiebaExploreRetryButton)?.setLoading(true)
    if items.isEmpty { list.footerState = .hidden }
    else if list.footerState == .retry { list.footerState = isUserRefresh ? .hidden : .loading }
    else if list.footerState == .loading { list.footerState = hasMore ? .more : .none }
    lastLoadError = nil
    // 刷新期间保留旧内容（stale-while-revalidate）；只有完全无内容时才显示骨架。
    if items.isEmpty { showState(.loading) }
    reloadTask = TiebaLoadTrace.run("explore", owner: self) { [weak self] in
      guard let self else { return }
      defer {
        if generation == self.loadGeneration {
          self.isLoading = false
          self.isUserRefresh = false
          self.list.endRefreshing()
          self.reloadTask = nil
        }
      }
      do {
        let result = try await self.fetch(page: 1)
        guard !Task.isCancelled, generation == self.loadGeneration else { return }
        // 请求在飞期间退出登录：按登录引导落地，不把空结果当「暂无关注动态」。
        if self.segment == .concern, !self.isLoggedIn {
          self.reload()
          return
        }
        self.seedTask?.cancel()
        self.seedTask = nil
        self.list.customHeaderView = nil
        self.pageTag = result.pageTag
        self.replaceItems(result.items)
        self.hasMore = result.hasMore && !result.items.isEmpty
        self.page = 2
        self.lastLoadedAt = Date()
        self.isLoadingMore = false
        self.loadMoreAwaitingLand = false
        self.footerRetryNeedsRefresh = false
        TiebaFeedAPI.saveSnapshot(self.items, segment: self.segment.rawValue)
        self.publishFresh()
        if self.items.isEmpty {
          self.list.footerState = .hidden
          self.cancelPendingTopAnchorRefresh()
          self.showState(self.emptyState, animated: true)
        } else {
          self.list.footerState = self.hasMore ? .more : .none
          self.showList()
        }
        if self.isUserRefresh { TiebaSceneHaptics.fire("action-success") }
      } catch {
        TiebaLoadTrace.current?.finish(Task.isCancelled ? "cancelled" : "failure")
        guard !Task.isCancelled, generation == self.loadGeneration else { return }
        self.cancelPendingTopAnchorRefresh()
        let message = TiebaErrorCopy.message(for: error)
        self.lastLoadError = message
        if self.items.isEmpty {
          self.showState(
            .error(message: message, image: "exclamationmark.triangle"),
            animated: true
          )
        } else {
          self.showRefreshRetry()
          self.showList()
          if self.list.customHeaderView == nil {
            TiebaStatusPill.shared.show(message: message, style: .error)
          }
        }
        if self.isUserRefresh { TiebaSceneHaptics.fire("action-fail") }
      }
    }
  }

  func loadMore() {
    guard !footerRetryNeedsRefresh else { return }
    guard hasMore, !isLoading, !isLoadingMore, page > 1 else { return }
    isLoadingMore = true
    list.footerState = .loading
    let generation = loadGeneration
    let targetPage = page
    paginationSeq += 1
    let seq = paginationSeq
    paginationTask?.cancel()
    paginationTask = TiebaLoadTrace.run("explore.more", owner: self) { [weak self] in
      guard let self else { return }
      var didFail = false
      defer {
        if generation == self.loadGeneration, seq == self.paginationSeq {
          self.paginationTask = nil
          if didFail {
            self.isLoadingMore = false
            self.loadMoreAwaitingLand = false
            self.list.footerState = .retry
          }
        }
      }
      do {
        let result = try await self.fetch(page: targetPage)
        guard !Task.isCancelled, generation == self.loadGeneration, seq == self.paginationSeq
        else { return }
        self.page = targetPage + 1
        self.pageTag = result.pageTag
        // 防重复行：跨页重复/抖动按 id 去重后再追加。
        let fresh = result.items.filter { item in
          guard !item.id.isEmpty else { return true }
          return self.itemIDs.insert(item.id).inserted
        }
        if !fresh.isEmpty {
          let previousRevision = self.itemsRevision
          let previousCount = self.items.count
          let previousLastId = self.items.last?.id
          self.items.append(contentsOf: fresh)
          self.itemsRevision &+= 1
          let options = self.exploreRowOptions()
          let forumStyle = self.exploreForumStyle()
          if self.inputCache.isStructurallyAligned(
            itemCount: previousCount,
            firstItemId: self.items.first?.id,
            lastItemId: previousLastId,
            sourceRevision: previousRevision
          ), self.inputCache.options == options, self.inputCache.forumStyle == forumStyle {
            // 仅构造新增尾部输入；旧前缀直接复用（审计 §8.2）。
            self.inputCache.append(
              items: fresh,
              options: options,
              forumStyle: forumStyle,
              scene: self.exploreScene(),
              expandedIds: self.expandedIds,
              openedThreadIds: self.openedThreadIds,
              sourceRevision: self.itemsRevision
            )
          } else {
            self.inputCache.invalidate()
          }
        }
        // 翻页空页（或全是重复行）直接收口，避免 has_more 失真时触底循环请求。
        self.hasMore = result.hasMore && !fresh.isEmpty
        self.loadMoreAwaitingLand = true
        self.publishFresh()
      } catch {
        TiebaLoadTrace.current?.finish(Task.isCancelled ? "cancelled" : "failure")
        guard !Task.isCancelled, generation == self.loadGeneration, seq == self.paginationSeq
        else { return }
        didFail = true
        let message = TiebaErrorCopy.message(for: error)
        TiebaStatusPill.shared.show(
          message: TiebaErrorCopy.isOffline(error) ? "网络不可用，请检查连接后重试" : message,
          style: .error
        )
      }
    }
  }

  private func cancelAllLoads() {
    loadGeneration += 1
    paginationSeq += 1
    reloadTask?.cancel()
    reloadTask = nil
    paginationTask?.cancel()
    paginationTask = nil
    isLoading = false
    isLoadingMore = false
    loadMoreAwaitingLand = false
    isUserRefresh = false
    if list.footerState == .loading { list.footerState = hasMore ? .more : .none }
  }

  struct FetchResult {
    var items: [TiebaTypedFeedItem] = []
    var hasMore = false
    var pageTag = ""
  }

  func fetch(page: Int) async throws -> FetchResult {
    let read = TiebaExploreLikes.Read()
    let filterAds = TiebaPreferenceSnapshot.bool("filterAdThreads", default: true)
    let loadType = page == 1 ? 1 : 2
    var result = FetchResult()
    switch segment {
    case .personalized:
      let page1 = try await TiebaFeedAPI.personalized(loadType: loadType, page: page)
      result.items = TiebaFeedFilter.visible(page1.items, filterAds: filterAds)
      result.hasMore = page1.hasMore
    case .concern:
      guard isLoggedIn else { return result }
      let page1 = try await TiebaFeedAPI.userLike(
        pageTag: page == 1 ? "" : pageTag,
        loadType: loadType
      )
      result.items = TiebaFeedFilter.visible(page1.items, filterAds: filterAds)
      result.hasMore = page1.hasMore
      result.pageTag = page1.pageTag
    }
    read.reconcile(&result.items)
    return result
  }

  /// 登录/切号/登出/冷启动快照回填：旧会话的推荐与关注动态一律作废，清空后重拉，
  /// 避免把上一账号的行留在屏上（也处理登录表单关闭后无 viewWillAppear 的情况）。
  func resetForSessionChange() {
    openedThreadIds.removeAll()
    cancelAllLoads()
    cancelPendingTopAnchorRefresh()
    seedTask?.cancel()
    seedTask = nil
    list.endRefreshing()
    replaceItems([])
    list.footerState = .hidden
    expandedIds = []
    pageTag = ""
    page = 1
    hasMore = false
    lastLoadedAt = .distantPast
    lastLoadError = nil
    publishFresh()
    reload()
  }

  /// 冷启动快照：KV 读取 + JSON 解码放后台，不阻塞首帧；只在仍无真数据且代际未变时落屏。
  func loadSeedIfNeeded(generation: Int) {
    if segment == .concern, !isLoggedIn { return }
    seedTask?.cancel()
    let segmentRaw = segment.rawValue
    let read = TiebaExploreLikes.Read()
    seedTask = Task { @MainActor [weak self] in
      let seed = await Task.detached(priority: .userInitiated) { () -> [TiebaTypedFeedItem]? in
        let snapshot = TiebaFeedAPI.cachedSnapshot(segment: segmentRaw)
        guard !snapshot.isEmpty else { return nil }
        let filtered = TiebaFeedFilter.visible(
          snapshot,
          filterAds: TiebaPreferenceSnapshot.bool("filterAdThreads", default: true)
        )
        return filtered.isEmpty ? nil : filtered
      }.value
      guard let self, !Task.isCancelled, self.loadGeneration == generation,
        self.items.isEmpty, var seed, !seed.isEmpty
      else { return }
      read.reconcile(&seed)
      if self.lastLoadError != nil { self.showRefreshRetry() }
      self.replaceItems(seed)
      self.publishFresh()
      self.showList()
    }
  }

  // MARK: - 强类型发布

  func rowSignature() -> String {
    let options = TiebaTypedFeedRowOptions.current()
    let imageLoadType = TiebaPreferenceSnapshot.string("imageLoadType") ?? "smart_origin"
    // 连续阅读面由行输入 forumStyle 固定开启（几何/外观随输入指纹变化，此处无需额外状态）。
    let filterAds = TiebaPreferenceSnapshot.bool("filterAdThreads", default: true)
    let filterDeleted = TiebaPreferenceSnapshot.bool("filterDeletedThreads", default: true)
    let filterReply = TiebaPreferenceSnapshot.bool("filterReplyFeedCards", default: true)
    let searchCardTwoLine = TiebaPreferenceSnapshot.bool("searchCardTwoLine", default: true)
    let cardContentFlush = TiebaPreferenceSnapshot.bool("cardContentFlush", default: true)
    return "\(options.fontScale)#\(options.hideMedia)#\(options.showIpLocation)"
      + "#\(imageLoadType)#\(options.disableImages)"
      + "#\(options.showBothUsername)#\(options.timestampStyle)#\(options.imageGridLayout)#\(expandedIds.count)"
      + "#\(searchCardTwoLine)#\(cardContentFlush)"
      + "#\(TiebaBlockStore.changeVersion)#\(filterAds)#\(filterDeleted)#\(filterReply)"
      + "#\(TiebaListAppearance.generation)#\(TiebaTypography.generation)"
  }

  func republishIfPreferencesChanged() {
    guard !items.isEmpty else { return }
    let signature = rowSignature()
    guard signature != lastRowSignature else { return }
    // 屏蔽表或过滤开关可能已在设置页/其它页面变化：缓存里的旧条目也要重过筛，不能只重排版。
    replaceItems(TiebaFeedFilter.visible(
      items,
      filterAds: TiebaPreferenceSnapshot.bool("filterAdThreads", default: true)
    ))
    if items.isEmpty {
      publishFresh()
      cancelPendingTopAnchorRefresh()
      showState(emptyState, animated: true)
      return
    }
    publishFresh()
  }

  func contentSizeDidChange() {
    guard isViewLoaded else { return }
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    publishFresh()
  }

  /// 翻页成功后 footer 保持 .loading，等后台测量真正落地再由 onLanded 收口。
  func settleLoadMoreFooterIfNeeded() {
    guard loadMoreAwaitingLand else { return }
    loadMoreAwaitingLand = false
    isLoadingMore = false
    list.footerState = hasMore ? .more : .none
  }

  func publishFresh() {
    if TiebaExploreLikes.mergePending(into: &items) {
      itemsRevision &+= 1
      inputCache.invalidate()
    }
    lastRowSignature = rowSignature()
    driver.publishTypedFeed(
      fresh: true,
      onLanded: { [weak self] in self?.settleLoadMoreFooterIfNeeded() },
      makeInputs: { [weak self] in self?.makeTypedInputs() ?? [] })
  }

  func publishInPlace() {
    lastRowSignature = rowSignature()
    driver.publishTypedFeed(
      fresh: false,
      onLanded: { [weak self] in self?.settleLoadMoreFooterIfNeeded() },
      makeInputs: { [weak self] in self?.makeTypedInputs() ?? [] })
  }

  func exploreRowOptions() -> TiebaTypedFeedRowOptions {
    TiebaTypedFeedRowOptions.current(
      closeMenuOptions: ["dislike", "block", "block-forum", "copy-title"],
      imageContextMenu: true,
      cardContextMenu: true
    )
  }

  func exploreForumStyle() -> Bool { TiebaListAppearance.isFlat }

  func exploreScene() -> TiebaFeedScene {
    segment == .personalized ? .recommendation : .following
  }

  /// items 被整体替换/删除后失效输入缓存，并自增代际让在途局部更新失配。
  func invalidateInputCache() {
    itemIDs = Set(items.lazy.map(\.id).filter { !$0.isEmpty })
    itemsRevision &+= 1
    inputCache.invalidate()
  }

  /// 整表 items 被替换/重筛后必须失效输入缓存。
  private func replaceItems(_ newItems: [TiebaTypedFeedItem]) {
    items = newItems
    invalidateInputCache()
  }

  /// 局部字段更新前校验输入缓存是否仍与 items 对齐且偏好未变。
  func canUpdateInputCacheInPlace() -> Bool {
    inputCache.isStructurallyAligned(
      itemCount: items.count,
      firstItemId: items.first?.id,
      lastItemId: items.last?.id,
      sourceRevision: itemsRevision
    ) && inputCache.options == exploreRowOptions()
      && inputCache.forumStyle == exploreForumStyle()
  }

  func makeTypedInputs() -> [TiebaTypedFeedRowInput] {
    let options = exploreRowOptions()
    let forumStyle = exploreForumStyle()
    if inputCache.canReuse(
      itemCount: items.count,
      firstItemId: items.first?.id,
      lastItemId: items.last?.id,
      sourceRevision: itemsRevision,
      options: options,
      forumStyle: forumStyle
    ) {
      return inputCache.inputs
    }
    inputCache.replaceAll(
      items: items,
      options: options,
      forumStyle: forumStyle,
      scene: exploreScene(),
      expandedIds: expandedIds,
      openedThreadIds: openedThreadIds,
      sourceRevision: itemsRevision
    )
    return inputCache.inputs
  }
}
