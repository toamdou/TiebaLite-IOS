// 吧页数据面：加载/刷新/翻页、行缓存与派发、列表头 spec（原 TiebaForumViewController.swift
// 拆分而来，函数体逐字节搬运，仅把 private 放宽为 internal，行为不变）。
import UIKit

extension TiebaForumViewController {
  // MARK: - 数据

  /// 保证 buckets/pages/hasMores 与 boards 同长（防 bootstrap 竞态/旧状态越界崩溃）。
  func ensureBoardStorage() {
    let count = boards.count
    guard count > 0 else { return }
    if buckets.count < count {
      buckets.append(contentsOf: Array(repeating: [], count: count - buckets.count))
    } else if buckets.count > count {
      buckets = Array(buckets.prefix(count))
    }
    if pages.count < count {
      pages.append(contentsOf: Array(repeating: 1, count: count - pages.count))
    } else if pages.count > count {
      pages = Array(pages.prefix(count))
    }
    if hasMores.count < count {
      hasMores.append(contentsOf: Array(repeating: true, count: count - hasMores.count))
    } else if hasMores.count > count {
      hasMores = Array(hasMores.prefix(count))
    }
  }

  func invalidateLoadMore() {
    loadMoreToken &+= 1
    isLoadingMore = false
    loadMoreAwaitingBoard = nil
    loadMoreTask?.cancel()
    loadMoreTask = nil
    if let tab = loadMoreBoard {
      loadMoreBoard = nil
      if boards.indices.contains(tab), hasMores.indices.contains(tab) {
        boardLists[tab]?.content.footerState = hasMores[tab] ? .more : .none
      }
    }
  }

  /// 板块级骨架/空态/错误重试覆盖层（分页就绪后取代全屏 stateView）。
  /// 空态判定必须用「屏蔽过滤后真正会发布的行」而不是原始 buckets：否则整页
  /// 被屏蔽词/屏蔽用户滤空时，overlay 被隐藏、列表又没有行，页面整屏空白。
  func applyBoardState(for index: Int) {
    guard boards.indices.contains(index) else { return }
    ensureBoardStorage()
    guard let view = boardLists[index] else { return }
    let overlay = view.stateView
    overlay.isDark = TiebaChromeTheme.current.dark
    overlay.backgroundColor = TiebaForumSurface.pageBackground
    if boardPermanentErrors.contains(index) {
      view.syncPinnedHeader([])
      overlay.applyListState(
        .empty(
          image: "exclamationmark.triangle",
          title: "无法打开",
          subtitle: boardErrors[index] ?? "内容不存在或已删除",
          refresh: false
        )
      )
      overlay.isHidden = false
      return
    }
    let inputs = filteredInputs(for: index)
    if !inputs.isEmpty {
      // 只有置顶的分区也可直接显示，无须等待普通行落地。
      if inputs.rows.isEmpty || view.content.itemCount > 0 {
        overlay.isHidden = true
        view.pinnedHeader.onOpen = { [weak self] item in self?.openThread(item) }
        view.syncPinnedHeader(inputs.pinned)
      } else {
        // 数据已到但整页行仍在后台测量：保持骨架，等 setPage 落地同一拍再隐藏
        // （revealWhenReady 在行记录落地后回调），避免骨架先撤、列表空白闪一下。
        // 置顶头必须在行落地后才挂，否则 hasRows 会因页头高度提前放行 reveal。
        view.syncPinnedHeader([])
        overlay.applyListState(.loading)
        overlay.isHidden = false
        // 行落地同一拍：先按最终置顶数挂上滚动头并撤骨架，避免骨架先撤、页头后补造成跳动。
        view.content.revealWhenReady { [weak self, weak overlay] in
          guard let self, self.boardLists[index] != nil else {
            overlay?.isHidden = true
            return
          }
          self.applyBoardState(for: index)
        }
      }
      return
    }
    view.syncPinnedHeader([])
    if loadingBoards.contains(index) {
      overlay.applyListState(.loading)
    } else if let message = boardErrors[index] {
      overlay.applyListState(.error(message))
    } else if boardLoaded.contains(index) {
      // 加载成功但过滤后没有可见行：空态带刷新按钮（onButtonPress 已在
      // boardList(at:) 绑到 retryBoard），不让覆盖层无路可退。
      overlay.applyListState(
        .empty(image: "tray", title: "暂无帖子", subtitle: "这个吧还没有帖子", refresh: true)
      )
    } else {
      overlay.applyListState(.loading)
    }
    overlay.isHidden = false
  }

  /// 切到某板块后恢复它的内容：有数据按需发布（首次 fresh，已有页原地更新保滚动），
  /// 没数据先给骨架/错误/空态，再补首屏请求——绝不留整屏空白。
  func activateCurrentBoard(_ index: Int) {
    ensureBoardStorage()
    guard boards.indices.contains(index) else { return }
    if buckets.indices.contains(index), !filteredInputs(for: index).isEmpty {
      let driver = driver(for: index)
      publish(fresh: driver.pageKey.isEmpty)
      // 后台板块首屏/翻页落地时若不在当前板块，apply 不会同步它的页脚状态：
      // 切回该板块时按最新 hasMore 复位，避免页脚永久停在 .loading。
      if let view = boardLists[index], hasMores.indices.contains(index) {
        view.content.footerState = hasMores[index] ? .more : .none
      }
    }
    applyBoardState(for: index)
    loadBoardIfNeeded(index)
  }

  /// 板块 → (sort_type, isGood, timeType)。
  /// 回退三档与改造前逐字一致：热门/精品走吧默认列表 -1，最新用用户排序；
  /// 服务端板块用 endpoint 自带的 sortType（通用 tab 的排序来自 navTabInfo/sortMenu）。
  func semantics(_ tab: Int) -> (sort: Int, isGood: Bool, timeType: String) {
    guard boards.indices.contains(tab) else { return (-1, false, "last") }
    switch boards[tab].endpoint {
    case .frsPage(let sort, let isGood):
      let kind = boards[tab].kind
      // 最新档跟随用户排序（0=按回复 / 1=按发帖）；热门/精品保持吧默认列表。
      let effective = kind == .latest ? (sortType == 1 ? 1 : 0) : Int(sort)
      let timeType = kind == .hot ? "last" : (effective == 1 ? "create" : "last")
      return (effective, isGood, timeType)
    case .generalTab(_, _, _, _, let sort):
      let effective = sortType == 1 ? 1 : Int(sort)
      return (effective, false, effective == 1 ? "create" : "last")
    }
  }

  /// 切排序/分类、或快速切回还没加载完的 tab：旧语义的在途请求若还挂在去重集合里，
  /// 会把新语义请求静默挡掉（旧回包又会被新一次 load 的 loadSeq 自增作废 ⇒ 列表空转）。
  /// 这里先把该 tab 的在途键摘掉，让新请求照发；旧回包是否落地仍只由 loadSeq 判断。
  func invalidateInFlight(tab: Int) {
    let staleKeys = inFlightLoads.filter { $0.tab == tab }
    guard !staleKeys.isEmpty else { return }
    let staleTasks = staleKeys.compactMap { loadTasks[$0] }
    for task in staleTasks { task.cancel() }
    for key in staleKeys {
      inFlightLoadSeqs.removeValue(forKey: key)
      loadTasks.removeValue(forKey: key)
    }
    inFlightLoads.subtract(staleKeys)
    // 必须推进代际并清掉 loading 标记：旧任务即使取消得晚，也不能再用旧排序/分类
    // 语义落地；若调用方随后不立刻重发（如切分类时当前不在精品页），也不能把
    // loadingBoards 卡死导致后续该板块再也发不出首屏请求。
    loadSeqs[tab] = (loadSeqs[tab] ?? 0) + 1
    loadingBoards.remove(tab)
    if tab == currentTab { isUserRefresh = false }
    boardLists[tab]?.endRefreshing()
  }

  func seedSortIfNeeded() {
    guard !didSeedSort else { return }
    didSeedSort = true
    if TiebaPreferenceSnapshot.string("defaultSortType") == "1" { sortType = 1 }
  }

  func load(tab: Int, page: Int, forceNetwork: Bool = false) {
    guard !forumName.isEmpty else {
      showState(.unavailable("缺少吧名，无法加载"))
      return
    }
    // 同语义已有在途请求就别再发：连点刷新/切分段回来时原来会整串重发，
    // 只有 loadSeq 在事后丢旧响应（网络与解析白做一遍）。旧响应仍由 loadSeq 兜底。
    // 切排序/分类走另一条语义键 ⇒ 新请求照发，旧的在途响应被这里的 loadSeq 自增作废
    //（不再像旧实现那样被去重守卫静默丢弃、让旧语义结果占着列表）；切排序/分类/切 tab 的
    // 入口还会先 invalidateInFlight(tab:) 摘掉旧语义键，快速来回切时也不会被旧键挡住。
    guard boards.indices.contains(tab) else { return }
    ensureBoardStorage()
    guard buckets.indices.contains(tab), pages.indices.contains(tab),
          hasMores.indices.contains(tab)
    else { return }
    if page == 1 { invalidateLoadMore() }
    // 首屏请求前就播种默认排序：否则最新档首包已按旧排序取回，随后改 sortType
    // 会让页头显示与数据不一致，且下一页按新排序混入。
    seedSortIfNeeded()
    let semantics = self.semantics(tab)
    let board = boards[tab]
    let classify = board.supportsClassify ? classifyId : nil
    let loadKey = LoadKey(tab: tab, page: page, sort: semantics.sort, classifyId: classify)
    guard !inFlightLoads.contains(loadKey) else {
      isUserRefresh = false
      boardLists[tab]?.endRefreshing()
      return
    }
    inFlightLoads.insert(loadKey)
    let seq = nextLoadSeq(for: tab)
    inFlightLoadSeqs[loadKey] = seq
    if page == 1 {
      boardErrors.removeValue(forKey: tab)
      boardPermanentErrors.remove(tab)
      let hasVisibleContent = !filteredInputs(for: tab).isEmpty
      // 刷新在途也必须占用加载态：否则已有内容时 isLoading 为 false，触底翻页
      // 会在第 1 页刷新期间发出并与刷新共用同一 loadSeq。
      loadingBoards.insert(tab)
      if !hasVisibleContent, tab == currentTab {
        boardLists[tab]?.content.footerState = .loading
      }
      applyBoardState(for: tab)
    }
    // 快照请求所需状态：installBoards/切板可能在下一次 MainActor 调度前改写 boards/currentTab。
    let forumName = self.forumName
    let forumId = card?.forumId ?? routeForumId
    let preferCache = forceNetwork ? false : !isUserRefresh
    let userInitiated = page == 1 && (isUserRefresh || forceNetwork)
    let timeType = semantics.timeType
    let task = TiebaLoadTrace.run("forum", owner: self,
      continuingBootstrap: isInstallingBootstrap && tab == currentTab && page == 1 && !userInitiated
    ) { [weak self] in
      guard let self else { return }
      defer {
        // C2：旧请求的 defer 只能摘掉自己仍拥有的 inFlight 键；loading/刷新态只由当前代际复位。
        if self.inFlightLoadSeqs[loadKey] == seq {
          self.inFlightLoadSeqs.removeValue(forKey: loadKey)
          self.inFlightLoads.remove(loadKey)
          self.loadTasks.removeValue(forKey: loadKey)
        }
        if seq == self.loadSeqs[tab] {
          self.loadingBoards.remove(tab)
          self.isUserRefresh = false
          self.boardLists[tab]?.endRefreshing()
          if page == 1 { self.applyBoardState(for: tab) }
        }
      }
      do {
        let result = try await TiebaForumBoardAPI.page(
          board: board,
          forumName: forumName,
          forumId: forumId,
          page: page,
          classifyId: classify,
          preferCache: preferCache,
          sortOverride: semantics.sort
        )
        guard !Task.isCancelled, seq == self.loadSeqs[tab] else { return }
        self.apply(result, tab: tab, page: page, timeType: timeType, userInitiated: userInitiated)
      } catch {
        TiebaLoadTrace.current?.finish(Task.isCancelled ? "cancelled" : "failure")
        guard !Task.isCancelled, seq == self.loadSeqs[tab] else { return }
        let message = self.message(from: error)
        if page == 1, TiebaErrorAvailability.isPermanent(error) {
          self.boardErrors[tab] = message
          self.boardPermanentErrors.insert(tab)
          if tab == self.currentTab, !self.pagingBuilt {
            self.showState(.unavailable(message))
          }
          return
        }
        if page == 1, self.buckets.indices.contains(tab), self.filteredInputs(for: tab).isEmpty {
          self.recordVisitIfNeeded()
          self.boardErrors[tab] = message
          if !self.pagingBuilt {
            self.showState(.error(message))
          }
        } else if page > 1 {
          if tab == self.currentTab {
            TiebaStatusPill.shared.show(message: message, style: .error)
          }
        } else if tab == self.currentTab {
          TiebaStatusPill.shared.show(message: message, style: .error)
        }
      }
    }
    loadTasks[loadKey] = task
  }

  func apply(
    _ result: TiebaForumFeedPage,
    tab: Int,
    page: Int,
    timeType: String,
    userInitiated: Bool = false,
    settleLoadMoreAfterLand: Bool = false,
    beforePaging: Bool = false
  ) {
    ensureBoardStorage()
    guard boards.indices.contains(tab),
          buckets.indices.contains(tab), pages.indices.contains(tab),
          hasMores.indices.contains(tab)
    else { return }
    let prior = page > 1 && tab == currentTab && rowCache?.version == rowVersionString(for: tab)
      ? rowCache?.inputs : nil
    rowInputsVersion += 1
    /// 200 条窗口裁剪时按内容身份捕获锚点，落地后还原阅读位置。
    var trimAnchor: (tab: Int, anchor: TiebaListContentAnchor)?
    if let card = result.card {
      acceptPageCard(card)
      if !card.tbs.isEmpty { TiebaBackgroundSnapshot.shared.tbs = card.tbs }
      if !result.classifies.isEmpty { classifies = result.classifies }
    }
    if page == 1 {
      buckets[tab] = dedupedThreads(result.threads)
      pages[tab] = 1
      boardLoaded.insert(tab)
      boardErrors.removeValue(forKey: tab)
      boardPermanentErrors.remove(tab)
    } else {
      let fresh = dedupedThreads(result.threads, excluding: Set(buckets[tab].lazy.map(\.id)))
      let oldCount = buckets[tab].count
      let removed = max(0, oldCount + fresh.count - 200)
      let anchor = removed > 0 ? boardLists[tab]?.content.captureContentScrollAnchor() : nil
      let pinsChanged = buckets[tab].prefix(removed).contains(where: \.isTop)
        || fresh.contains(where: \.isTop)
      buckets[tab].append(contentsOf: fresh)
      if removed > 0 { buckets[tab].removeFirst(removed) }
      if let prior, !pinsChanged {
        // 原始桶下标同时覆盖被屏蔽行和空 ID 行，裁剪后仅过滤新增后缀。
        var kept = prior
        let dropped = prior.sourceIndices.prefix(while: { $0 < removed }).count
        kept.rows.removeFirst(dropped)
        kept.sourceIndices = prior.sourceIndices.dropFirst(dropped).map { $0 - removed }
        _ = filteredInputs(for: tab, retaining: kept, start: max(0, oldCount - removed))
      }
      if let anchor {
        let oldIndex = anchor.fallbackIndex
        let source = prior.flatMap { $0.sourceIndices.indices.contains(oldIndex)
          ? $0.sourceIndices[oldIndex] : nil }
        let next = filteredInputs(for: tab).sourceIndices
        let fallback = source.flatMap { raw in next.firstIndex { $0 >= raw - removed } } ?? 0
        var adjusted = anchor
        adjusted.fallbackIndex = fallback
        trimAnchor = (tab, adjusted)
      }
      pages[tab] = page
    }
    // 翻页返回空页时收口 hasMore，避免触底无限请求下一页。
    hasMores[tab] = result.hasMore && !(page > 1 && result.threads.isEmpty)
    boardRevision[tab] = (boardRevision[tab] ?? 0) + 1
    // 用户主动刷新（下拉/FAB）成功才有触觉；首次载入/切 tab 静默（原 refreshTab 同）。
    if page == 1, userInitiated {
      TiebaSceneHaptics.fire("toggle")
      if tab == currentTab {
        UIAccessibility.post(notification: .announcement, argument: "刷新完成")
      }
    }
    recordVisitIfNeeded()
    if beforePaging { return }
    // 翻页页不携带 card/classifies：页头规格与更多菜单未变，跳过整趟页头刷新/量高/
    // 重建 UIMenu（否则每次触底翻页都会 setNeedsLayout + 重测页头）。
    if page == 1 || result.card != nil || !result.classifies.isEmpty {
      updateHeader()
    }
    if tab == currentTab {
      if settleLoadMoreAfterLand || loadMoreAwaitingBoard == tab {
        // 翻页成功：数据已进 buckets，但行还在后台测量；footer 与 isLoadingMore 保持到
        // publish 真正 land（避免 spinner 先消失 / “没有更多了”先于新行出现）。
        loadMoreAwaitingBoard = tab
      } else {
        boardLists[tab]?.content.footerState = hasMores[tab] ? .more : .none
      }
      let hasRows = !makeTypedInputs().isEmpty
      publish(fresh: page == 1, anchor: trimAnchor)
      if !hasRows {
        // 分页就绪后空态不再全屏盖住吧头/吸顶栏（板块可继续切）。
        if !pagingBuilt { showState(.empty) }
      } else {
        showList()
      }
    }
    applyBoardState(for: tab)
  }

  func loadMore() {
    guard !isLoading, !isLoadingMore else { return }
    ensureBoardStorage()
    let tab = currentTab
    guard boards.indices.contains(tab),
          buckets.indices.contains(tab), pages.indices.contains(tab),
          hasMores.indices.contains(tab),
          hasMores[tab], !buckets[tab].isEmpty
    else { return }
    // 首屏刷新在途时禁止翻页：refresh 与 loadMore 共用同一 loadSeq，后到的旧页
    // 会按同一代际落地，把第 2/3 页追加进刚重置的第 1 页并覆盖 pages。
    guard !inFlightLoads.contains(where: { $0.tab == tab && $0.page == 1 }) else { return }
    let board = boards[tab]
    let classify = board.supportsClassify ? classifyId : nil
    let next = pages[tab] + 1
    // 与 load() 共用同一条代际：翻页在途时若发生下拉刷新/换排序（该 tab 代际自增），
    // 旧实现响应必须整份作废 —— 否则会 append 进已重置的新列表，还会用旧值回写 pages/hasMores。
    let seq = loadSeqs[tab] ?? 0
    let pageSemantics = self.semantics(tab)
    let forumName = self.forumName
    let forumId = card?.forumId ?? routeForumId
    let preferCache = !isUserRefresh
    loadMoreToken &+= 1
    let token = loadMoreToken
    isLoadingMore = true
    loadMoreBoard = tab
    boardLists[tab]?.content.footerState = .loading
    loadMoreTask?.cancel()
    loadMoreTask = TiebaLoadTrace.run("forum.more", owner: self) { [weak self] in
      do {
        let result = try await TiebaForumBoardAPI.page(
          board: board,
          forumName: forumName,
          forumId: forumId,
          page: next,
          classifyId: classify,
          preferCache: preferCache,
          sortOverride: pageSemantics.sort
        )
        guard !Task.isCancelled, let self, token == self.loadMoreToken,
              tab == self.currentTab, seq == self.loadSeqs[tab]
        else {
          return
        }
        self.apply(
          result, tab: tab, page: next, timeType: pageSemantics.timeType,
          settleLoadMoreAfterLand: true
        )
      } catch {
        TiebaLoadTrace.current?.finish(Task.isCancelled ? "cancelled" : "failure")
        guard !Task.isCancelled, let self, token == self.loadMoreToken,
              tab == self.currentTab, seq == self.loadSeqs[tab]
        else {
          return
        }
        self.isLoadingMore = false
        self.loadMoreBoard = nil
        self.loadMoreAwaitingBoard = nil
        self.boardLists[tab]?.content.footerState = .retry
        TiebaStatusPill.shared.show(message: self.message(from: error), style: .error)
      }
    }
  }

  // MARK: - 会话变化

  /// 登录/登出/切号：忽略同 uid 的二次通知（refreshProfile），真正切号时取消
  /// 旧账号任务、清空账号相关展示态并重拉当前板块。
  @objc func handleSessionDidChange(_ notification: Notification) {
    let uid = TiebaSession.activeUid
    guard uid != observedSessionUid else { return }
    observedSessionUid = uid
    resetSessionScopedState()
  }

  private func resetSessionScopedState() {
    sessionEpoch &+= 1
    isFollowActionInFlight = false
    isSignActionInFlight = false
    confirmedSignDate = nil
    membershipPending = true
    needsSignVerification = false
    growthCheck?.cancel()
    growthCheck = nil
    checkedGrowthConflict = false
    isDislikeActionInFlight = false
    for task in likeTasks.values { task.cancel() }
    likeTasks.removeAll()
    likeMirror.removeAll()
    likeGeneration.removeAll()
    bootstrapTask?.cancel()
    bootstrapTask = nil
    revalidateTask?.cancel()
    revalidateTask = nil
    loadMoreTask?.cancel()
    loadMoreTask = nil
    loadMoreToken &+= 1
    isLoadingMore = false
    loadMoreAwaitingBoard = nil
    loadMoreBoard = nil
    for task in loadTasks.values { task.cancel() }
    loadTasks.removeAll()
    inFlightLoads.removeAll()
    inFlightLoadSeqs.removeAll()
    loadingBoards.removeAll()
    // 代际只递增不清表：旧任务回来时 seq 不匹配，且不复用同一序号。
    for tab in boards.indices {
      loadSeqs[tab] = (loadSeqs[tab] ?? 0) + 1
    }
    isUserRefresh = false
    ensureBoardStorage()
    buckets = Array(repeating: [], count: boards.count)
    pages = Array(repeating: 1, count: boards.count)
    hasMores = Array(repeating: true, count: boards.count)
    boardLoaded.removeAll()
    boardErrors.removeAll()
    boardPermanentErrors.removeAll()
    boardRevision.removeAll()
    expandedIds.removeAll()
    rowCache = nil
    rowInputsVersion += 1
    lastWarmupRange = nil
    // 吧名片里吧名/头像/简介/人数与账号无关，只清账号相关字段；tbs 凭据也不复用。
    if var card = self.card {
      card.isLike = false
      card.isSignIn = false
      card.levelId = 0
      card.levelName = ""
      card.curScore = 0
      card.levelupScore = 0
      card.contSignNum = 0
      card.tbs = ""
      self.card = card
    }
    updateHeader()
    guard pagingBuilt else {
      guard !forumName.isEmpty else { return }
      showState(.loading)
      startBootstrap()
      return
    }
    // 清掉各板块旧行的可见内容（保留分页器/驱动本身，不能 installBoards 重建）。
    for (index, view) in boardLists {
      view.content.footerState = .none
      view.endRefreshing()
      driver(for: index).publishTypedFeed(fresh: true) { [] }
      view.syncPinnedHeader([])
      view.stateView.applyListState(.loading)
      view.stateView.isHidden = false
    }
    publish(fresh: true)
    applyBoardState(for: currentTab)
    load(tab: currentTab, page: 1)
  }

  // MARK: - SWR 回源通知

  @objc func handlePageCacheDidRevalidate(_ notification: Notification) {
    guard pagingBuilt,
          let info = notification.userInfo,
          let kind = info[TiebaPageCache.revalidatedKindKey] as? String,
          kind == TiebaPageCacheKind.forum.rawValue,
          let pageKey = info[TiebaPageCache.revalidatedPageKeyKey] as? String,
          boards.indices.contains(currentTab),
          buckets.indices.contains(currentTab),
          pages.indices.contains(currentTab), pages[currentTab] == 1
    else { return }
    let tab = currentTab
    let board = boards[tab]
    guard case .frsPage = board.endpoint else { return }
    let semantics = semantics(tab)
    let classify = board.supportsClassify ? classifyId : nil
    let scope = TiebaForumFeedAPI.cacheScope(
      forumName: forumName,
      page: 1,
      sortType: semantics.sort,
      isGood: semantics.isGood,
      classifyId: classify
    )
    guard scope.pageKey == pageKey, TiebaPageCache.isScopeCurrent(scope) else { return }
    let seq = loadSeqs[tab] ?? 0
    let revision = boardRevision[tab] ?? 0
    let forumName = self.forumName
    let sortType = semantics.sort
    let isGood = semantics.isGood
    let timeType = semantics.timeType
    revalidateTask?.cancel()
    revalidateTask = Task { @MainActor [weak self] in
      guard let self else { return }
      guard let updated = try? await TiebaForumFeedAPI.page(
        forumName: forumName,
        page: 1,
        sortType: sortType,
        isGood: isGood,
        classifyId: classify,
        preferCache: true
      ) else { return }
      guard !Task.isCancelled,
            self.pagingBuilt,
            self.currentTab == tab,
            TiebaPageCache.isScopeCurrent(scope),
            (self.loadSeqs[tab] ?? 0) == seq,
            (self.boardRevision[tab] ?? 0) == revision,
            self.pages.indices.contains(tab), self.pages[tab] == 1
      else { return }
      self.applyRevalidated(updated, tab: tab, timeType: timeType)
    }
  }

  /// SWR 回源后的原地更新：不换页键/不重出骨架，保持当前滚动位置。
  func applyRevalidated(_ result: TiebaForumFeedPage, tab: Int, timeType: String) {
    ensureBoardStorage()
    guard boards.indices.contains(tab),
          buckets.indices.contains(tab), pages.indices.contains(tab),
          hasMores.indices.contains(tab)
    else { return }
    if let card = result.card {
      acceptPageCard(card)
      if !card.tbs.isEmpty { TiebaBackgroundSnapshot.shared.tbs = card.tbs }
      if !result.classifies.isEmpty { classifies = result.classifies }
    }
    buckets[tab] = dedupedThreads(result.threads)
    pages[tab] = 1
    hasMores[tab] = result.hasMore
    boardLoaded.insert(tab)
    boardErrors.removeValue(forKey: tab)
    boardPermanentErrors.remove(tab)
    boardRevision[tab] = (boardRevision[tab] ?? 0) + 1
    rowInputsVersion += 1
    updateHeader()
    guard tab == currentTab else {
      applyBoardState(for: tab)
      return
    }
    let driver = driver(for: tab)
    if makeTypedInputs().isEmpty {
      publish(fresh: driver.pageKey.isEmpty)
    } else {
      boardLists[tab]?.content.footerState = hasMores[tab] ? .more : .none
      publish(fresh: driver.pageKey.isEmpty)
      showList()
    }
    applyBoardState(for: tab)
  }

  /// 同页/跨页按 id 去重（服务端翻页偶发重复下发同一帖，避免列表出现重复行）。
  func dedupedThreads(
    _ threads: [TiebaTypedFeedItem], excluding existing: Set<String> = []
  ) -> [TiebaTypedFeedItem] {
    var seen = existing
    return threads.compactMap { thread in
      guard thread.id.isEmpty || seen.insert(thread.id).inserted else { return nil }
      guard let liked = likeMirror[thread.id], thread.hasAgree != liked else { return thread }
      var updated = thread
      updated.hasAgree = liked
      updated.zanNum = max(0, thread.zanNum + (liked ? 1 : -1))
      return updated
    }
  }

  // MARK: - 行数据

  /// 置顶帖跨桶按 id 去重（原 topThreads：热门/最新/精品都可能带同一批）。
  func pinnedThreads() -> [TiebaTypedFeedItem] {
    var seen = Set<String>()
    var result: [TiebaTypedFeedItem] = []
    for bucket in buckets {
      for thread in bucket where thread.isTop {
        guard !thread.id.isEmpty, seen.insert(thread.id).inserted else { continue }
        result.append(thread)
      }
    }
    return result
  }

  /// 行派发的输入版本串（偏好/屏蔽表/字号/网格开关都会让它变）。
  /// P2-4：只拼数据版本（tab + rowInputsVersion + 屏蔽表 + 字号世代），不再每次
  /// 读取 5 个偏好键构造 Options；所有影响行 Options 的入口（偏好观察、trait 变化、
  /// 数据/展开/点赞/屏蔽重置）都会 bump rowInputsVersion。
  func rowVersionString(for tab: Int) -> String {
    "\(tab)|\(rowInputsVersion)|\(TiebaBlockStore.changeVersion)|\(TiebaTypography.generation)|\(TiebaListAppearance.generation)"
  }

  func rowVersionString() -> String {
    rowVersionString(for: currentTab)
  }

  struct BoardInputs {
    var pinned: [TiebaTypedFeedItem] = []
    var rows: [TiebaTypedFeedRowInput] = []
    var sourceIndices: [Int] = []
    var isEmpty: Bool { pinned.isEmpty && rows.isEmpty }
  }

  /// 指定板块过滤后的行输入（屏蔽词/屏蔽用户已剔除）。仅当前板块写 rowCache；
  /// 空态/覆盖层判定与列表发布共用同一份过滤口径。
  func filteredInputs(
    for tab: Int, retaining retained: BoardInputs? = nil, start: Int = 0
  ) -> BoardInputs {
    ensureBoardStorage()
    let tab = boards.indices.contains(tab) ? tab : 0
    guard buckets.indices.contains(tab) else { return BoardInputs() }
    let version = rowVersionString(for: tab)
    if tab == currentTab, let cached = rowCache, cached.version == version { return cached.inputs }
    let options = TiebaTypedFeedRowOptions.current(
      closeMenuOptions: ["dislike", "block"],
      imageContextMenu: true,
      cardContextMenu: true
    )
    let blockFilter = TiebaPostBlockFilter.load()
    let timeType = semantics(tab).timeType
    var inputs = retained ?? BoardInputs()
    inputs.rows.reserveCapacity(buckets[tab].count)

    func isVisible(_ thread: TiebaTypedFeedItem) -> Bool {
      if !blockFilter.isEmpty {
        let text = "\(thread.title) \(thread.abstractText)"
        if blockFilter.isContentBlocked(text.strippedEmoji) { return false }
      }
      return TiebaFeedFilter.isVisible(
        thread, filterAds: false, filterDeleted: false, filterReply: false, filter: blockFilter
      )
    }

    if retained == nil {
      inputs.pinned = pinnedThreads().filter { isVisible($0) }.map(TiebaFeedFilter.sanitized)
    }
    let pinnedIDs = Set(inputs.pinned.map(\.id))
    for index in start..<buckets[tab].count {
      let thread = buckets[tab][index]
      guard !thread.isTop, !pinnedIDs.contains(thread.id), isVisible(thread) else { continue }
      inputs.sourceIndices.append(index)
      inputs.rows.append(TiebaTypedFeedRowInput(
        item: TiebaFeedFilter.sanitized(thread),
        options: options,
        expanded: expandedIds.contains(thread.id),
        timeType: timeType,
        flushContent: true,
        forumStyle: true
      ))
    }
    if tab == currentTab {
      rowCache = (version, inputs)
    }
    return inputs
  }

  func makeTypedInputs() -> BoardInputs {
    filteredInputs(for: currentTab)
  }

  func publish(
    fresh: Bool,
    onLanded: (@MainActor () -> Void)? = nil,
    anchor: (tab: Int, anchor: TiebaListContentAnchor)? = nil
  ) {
    ensureBoardStorage()
    guard boards.indices.contains(currentTab), buckets.indices.contains(currentTab) else { return }
    let boardInputs = makeTypedInputs()
    let inputs = boardInputs.rows
    let driver = driver(for: currentTab)
    let tab = currentTab
    // 空列表的快照仅在已有滚动头时创建 section。先挂载仅含置顶的页面。
    if inputs.isEmpty { applyBoardState(for: tab) }
    // 驱动按首次布局宽度测量；若创建时视图宽度还没落定，这里补一次宽度登记，
    // 否则 publish 会被宽度闸门暂存后永远等不到下一次 viewDidLayoutSubviews（列表整屏空白）。
    let columnWidth = forumColumnWidth(for: view.bounds.width)
    if columnWidth > 0, driver.publishedWidth <= 0 {
      driver.updateWidth(columnWidth)
    }
    driver.publishTypedFeed(
      fresh: fresh,
      onLanded: { [weak self] in
        guard let self else { return }
        if let anchor, anchor.tab == tab,
          let list = self.boardLists[tab]?.content
        {
          list.collectionView.layoutIfNeeded()
          list.restoreContentScrollAnchor(anchor.anchor)
        }
        if self.boards.indices.contains(tab) { self.applyBoardState(for: tab) }
        if self.loadMoreAwaitingBoard == tab {
          self.loadMoreAwaitingBoard = nil
          self.isLoadingMore = false
          self.loadMoreBoard = nil
          if self.hasMores.indices.contains(tab) {
            self.boardLists[tab]?.content.footerState = self.hasMores[tab] ? .more : .none
          }
        }
        onLanded?()
      }
    ) { inputs }
  }

  /// 点击/菜单/预热路径的强类型读取口：命中发布期写好的缓存直接复用。
  func cachedInputs() -> [TiebaTypedFeedRowInput] {
    makeTypedInputs().rows
  }

  // MARK: - 列表头

  func acceptPageCard(_ incoming: TiebaForumCard) {
    membershipPending = false
    signDay = TiebaFollowedForums.today()
    var next = incoming
    if let confirmedSignDate, TiebaFollowedForums.isToday(confirmedSignDate),
       !incoming.isSignIn, let current = card, current.forumId == incoming.forumId {
      // 旧分区缓存可能晚于签到响应落地。
      next.isSignIn = true
      next.contSignNum = current.contSignNum
      next.levelId = current.levelId
      next.levelName = current.levelName
      next.curScore = current.curScore
      next.levelupScore = current.levelupScore
    }
    card = next
    if next.isLike, next.levelupScore > 0, next.curScore > next.levelupScore,
       !checkedGrowthConflict {
      checkedGrowthConflict = true
      reconcileGrowth()
    }
  }

  func reconcileGrowth() {
    guard let card, isLoggedIn, card.isLike else { return }
    growthCheck?.cancel()
    let epoch = sessionEpoch
    let name = forumName
    growthCheck = Task { @MainActor [weak self] in
      let snapshot = try? await TiebaForumBoardAPI.bootstrap(forumName: name, mode: .metadataOnly)
      guard !Task.isCancelled, let self, self.sessionEpoch == epoch,
            self.card?.isLike == true, self.card?.forumId == card.forumId,
            let fresh = snapshot?.card, fresh.forumId == card.forumId, fresh.isLike,
            fresh.isSignIn || self.card?.isSignIn != true else { return }
      self.card = fresh
      self.updateHeader()
    }
  }

  func headerSpec() -> [String: Any] {
    let board = boards.indices.contains(currentTab) ? boards[currentTab] : nil
    let showSort = board?.kind == .latest
    let showClassify = board?.supportsClassify == true
    var spec: [String: Any] = [
      "kind": "forum",
      "forumName": forumName,
      "tab": currentTab,
      "loggedIn": isLoggedIn,
      "signing": isSignActionInFlight,
      "following": isFollowActionInFlight,
      "verifySign": needsSignVerification,
      "membershipPending": membershipPending,
      "sortType": sortType,
      "hasClassifies": !classifies.isEmpty,
      // 分页就绪后由吸顶栏统一承载分段和当前分区的排序、分类。
      "hideBoardRows": false,
      "hidePrimaryTabs": pagingBuilt,
      "primaryTitles": boards.map(\.title),
      "primaryBoardIndexes": Array(boards.indices),
      // 排序/分类入口由当前板块语义派生：最新档给排序，精品档给分类。
      "showSortControl": showSort,
      "showClassifyControl": showClassify,
    ]
    if let card {
      let cardSpec: [String: Any] = [
        "name": card.name.isEmpty ? forumName : card.name,
        "avatar": TiebaSimpleRowParser.avatarURL(card.avatar)?.absoluteString ?? card.avatar,
        "intro": card.intro,
        "levelId": card.levelId,
        "levelName": card.levelName,
        "curScore": card.curScore,
        "levelupScore": card.levelupScore,
        "memberCount": card.memberCount,
        "threadCount": card.threadCount,
        "isLike": card.isLike,
        "isSignIn": card.isSignIn,
        "contSignNum": card.contSignNum,
      ]
      spec["card"] = cardSpec
    }
    if let label = selectedClassifyLabel { spec["classifyLabel"] = label }
    return spec
  }

  var selectedClassifyLabel: String? {
    guard let classifyId else { return nil }
    return classifies.first { $0.id == classifyId }?.name
  }

  /// 吧名片状态变化（关注/签到/等级）：只刷页头，不动列表行。
  func updateHeader() {
    let spec = headerSpec()
    pagingHeader?.update(spec: spec)
    stateHeader?.update(spec: spec)
    updateCompactTitle()
    // 吧名、关注数和操作宽度变化时重新测量。
    headerHeightNeedsUpdate = true
    view.setNeedsLayout()
    refreshMoreMenu()
  }

  /// 紧凑导航标题：数据/主题变化时同步吧名与头像，显隐由折叠进度驱动。
  func updateCompactTitle() {
    let rawAvatar = card?.avatar ?? ""
    let avatarURL = TiebaSimpleRowParser.avatarURL(rawAvatar)?.absoluteString ?? rawAvatar
    compactTitleView.update(forumName: forumName, avatarURL: TiebaForumHeaderMetrics.allowsAvatar ? avatarURL : "")
    updateCompactTitleVisibility()
  }
}
