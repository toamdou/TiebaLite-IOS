// 吧页板块分页：吧头 + 吸顶板块栏 + 左右分页三列表、页头高度与 JXPagingView 代理
// （原 TiebaForumViewController.swift 拆分而来，函数体逐字节搬运，仅把 private 放宽为
// internal，行为不变）。
import JXPagingView
import UIKit

extension TiebaForumViewController {
  // MARK: - F-A：板块分页（吧头 + 吸顶板块栏 + 左右分页）

  /// 板块下标夹取：板块数由服务端决定（可能 1~3），越界下标不崩、落回 0 号板块。
  func clampedBoardIndex(_ index: Int) -> Int {
    boards.indices.contains(index) ? index : 0
  }

  /// P0-1：吧页内容列有效宽度（与 TiebaKindListContentView.itemWidth 同式）：
  /// 容器宽超出 700pt 时平分左右留白并量化，iPad/宽屏下页头、行宽、驱动测量全部
  /// 走同一列宽，不再按 raw bounds.width 拉满。
  func forumColumnWidth(for containerWidth: CGFloat) -> CGFloat {
    guard containerWidth.isFinite, containerWidth > 0 else { return 0 }
    let inset = TiebaLayout.columnInset(for: containerWidth, minimum: 0)
    return TiebaLayout.quantize(max(containerWidth - inset * 2, 0))
  }

  /// 行页驱动：每个板块一份（滚动位置/页键/行缓存互相隔离）。
  func driver(for index: Int) -> TiebaRowPageDriver {
    // C4：先夹取再查缓存，避免越界 index 先创建孤儿 driver 再落到 0 号板块。
    let index = clampedBoardIndex(index)
    if let existing = drivers[index] { return existing }
    let list = boardList(at: index).content
    let driver = TiebaRowPageDriver(list: list, keyPrefix: "forum-\(forumName)-\(index)")
    let columnWidth = forumColumnWidth(for: view.bounds.width)
    if columnWidth > 0 {
      driver.updateWidth(columnWidth)
    }
    drivers[index] = driver
    return driver
  }

  /// 取/建一个板块子页。JXPagingView 懒创建（第一次露出/点击）时也会走到这里；
  /// 列表本体复用 TiebaKindListContentView，这里只做事件与生命周期转发。
  @discardableResult
  func boardList(at index: Int) -> TiebaForumBoardListView {
    // C4：先夹取再查缓存（越界 index 不能绕过已有 0 号缓存另建一份）。
    let index = clampedBoardIndex(index)
    if let existing = boardLists[index] { return existing }
    let view = TiebaForumBoardListView(boardIndex: index)
    view.isHeaderExpanded = { [weak self] in
      guard let self, self.pagingBuilt, self.currentTab == index else { return false }
      let main = self.pagingView.mainTableView
      return !main.isTracking && !main.isDecelerating &&
        main.contentOffset.y < self.pagingView.mainTableViewMaxContentOffsetY() - 0.5
    }
    view.content.horizontalInset = 0
    view.content.palette = currentPalette
    clearBoardListSurface(view.content)
    view.content.contentInsetTop = boardListTopContentInset
    view.contentTopInset = boardListTopContentInset
    let bottomInset = self.view.safeAreaInsets.bottom + fabBottomClearance
    view.content.contentInsetBottom = bottomInset
    view.content.collectionView.verticalScrollIndicatorInsets = UIEdgeInsets(
      top: 0, left: 0, bottom: bottomInset, right: 0
    )
    // 首屏从板块骨架一次性切到完整行：不叠行级错峰淡入，避免骨架→内容闪一下。
    view.content.entranceAnimationEnabled = false
    view.onListEvent = { [weak self] boardIndex, event in
      self?.handleListEvent(event, boardIndex: boardIndex)
    }
    view.onScroll = { [weak self] boardIndex, scrollView in
      guard let self, boardIndex == self.currentTab else { return }
      self.handleScroll(scrollView)
    }
    view.onOverscrollTop = { [weak self] boardIndex, scrollView in
      self?.pullBackPagingHeader(from: scrollView, boardIndex: boardIndex)
    }
    view.onDidAppear = { [weak self] index in
      self?.handleBoardDidAppear(index)
    }
    view.stateView.onButtonPress = { [weak self] _ in
      self?.retryBoard(at: index)
    }
    boardLists[index] = view
    applyBoardState(for: index)
    return view
  }

  func retryBoard(at index: Int) {
    let index = clampedBoardIndex(index)
    guard boards.indices.contains(index) else { return }
    boardErrors.removeValue(forKey: index)
    boardPermanentErrors.remove(index)
    applyBoardState(for: index)
    // 空态/错误覆盖层上的显式重试必须绕过新鲜缓存直连网络；否则缓存里的
    // 空页会立即返回，用户按了刷新却看到同一屏空态。
    load(tab: index, page: 1, forceNetwork: true)
  }

  /// 首屏：优先 24h 元数据缓存（重进吧只拉第 1 页）；缓存未命中才拿服务端
  /// navTab 与标准首屏（7s 预算），失败静默回退三档，然后安装分页。
  func startBootstrap() {
    let forumName = self.forumName
    let epoch = sessionEpoch
    let account = TiebaPageCache.currentAccountKey()
    let sequences = loadSeqs
    bootstrapTask?.cancel()
    bootstrapTask = TiebaLoadTrace.run("forum.bootstrap", owner: self) { [weak self] in
      if let cached = await TiebaForumBoardAPI.cachedBootstrap(forumName: forumName) {
        guard !Task.isCancelled, let self, self.sessionEpoch == epoch,
          account == TiebaPageCache.currentAccountKey(), self.loadSeqs == sequences,
          !self.pagingBuilt else { return }
        self.installBootstrap(cached)
        guard cached.needsMetadataRefresh else {
          self.bootstrapTask = nil
          return
        }
        let cardRevision = self.cardRevision
        // 结构变化仅写缓存供下次进入使用，避免重建正在阅读的板块。
        let refreshed = try? await TiebaForumBoardAPI.bootstrap(
          forumName: forumName, mode: .metadataRefresh
        )
        guard !Task.isCancelled, self.sessionEpoch == epoch,
          account == TiebaPageCache.currentAccountKey() else { return }
        self.bootstrapTask = nil
        if let refreshed, refreshed.serverResolved,
          TiebaForumBoards.sameStructure(self.boards, refreshed.boards) {
          self.boards = refreshed.boards
          if self.cardRevision == cardRevision, !self.isFollowActionInFlight,
            !self.isSignActionInFlight, let card = refreshed.card,
            self.card == nil || self.card?.forumId == card.forumId {
            self.acceptPageCard(card)
            if !card.tbs.isEmpty { TiebaBackgroundSnapshot.shared.tbs = card.tbs }
            if !refreshed.classifies.isEmpty, self.classifyId == nil {
              self.classifies = refreshed.classifies
            }
          }
          self.updateHeader()
        }
        return
      }
      var resolved: TiebaForumBoardBootstrap?
      var terminalError: Error?
      do {
        let snapshot = try await TiebaForumBoardAPI.bootstrap(forumName: forumName)
        if !snapshot.boards.isEmpty {
          resolved = snapshot
        }
      } catch {
        // 终止信号不启动第二轮首页请求，保留回退板块和用户显式重试入口。
        do {
          try TiebaForumAPI.propagateReadTermination(error)
        } catch {
          terminalError = error
        }
      }
      guard !Task.isCancelled, let self, self.sessionEpoch == epoch,
        account == TiebaPageCache.currentAccountKey(), self.loadSeqs == sequences,
        !self.pagingBuilt else { return }
      let bootstrap = resolved ?? TiebaForumBoardBootstrap(
        boards: TiebaForumBoards.fallback,
        card: nil,
        classifies: [],
        serverResolved: false
      )
      self.bootstrapTask = nil
      self.installBootstrap(bootstrap, terminalError: terminalError)
    }
  }

  private func installBootstrap(_ snapshot: TiebaForumBoardBootstrap, terminalError: Error? = nil) {
    isInstallingBootstrap = true
    defer { isInstallingBootstrap = false }
    if let terminalError {
      TiebaLoadTrace.current?.finish(terminalError is CancellationError ? "cancelled" : "failure")
    }
    if let card = snapshot.card { acceptPageCard(card) }
    if !snapshot.classifies.isEmpty { self.classifies = snapshot.classifies }
    installBoards(snapshot.boards, serverResolved: snapshot.serverResolved)
    // 先定首屏板块再装分页器：defaultSelectedIndex 与 currentTab 对齐，
    // 避免 JXPagingView 首次 reloadData 先建 0 号板块、再切默认板块发两次请求。
    currentTab = defaultBoardIndex()
    boardsBar.setSelected(currentTab, animated: false)
    seedSortIfNeeded()
    let tab = currentTab
    if let terminalError { boardErrors[tab] = message(from: terminalError) }
    let request = semantics(tab)
    let responseID = snapshot.card?.forumId ?? ""
    if snapshot.serverResolved, let first = snapshot.firstPage,
      routeForumId.isEmpty || responseID.isEmpty || routeForumId == responseID,
      TiebaForumBoards.acceptsStandardFirstPage(boards[tab]),
      request.sort == -1, !request.isGood, classifyId == nil, pages[tab] == 1 {
      // 与普通首屏共用落地逻辑。代理回调前登记已加载和翻页所需代次。
      _ = nextLoadSeq(for: tab)
      apply(first, tab: tab, page: 1, timeType: request.timeType, beforePaging: true)
    }
    installPaging()
    if boardLoaded.contains(tab), currentTab == tab {
      let list = boardList(at: tab)
      list.content.footerState = hasMores[tab] ? .more : .none
      if drivers[tab] == nil { activateCurrentBoard(tab) }
    } else {
      loadBoardIfNeeded(currentTab)
    }
  }

  func installBoards(_ newBoards: [TiebaForumBoard], serverResolved: Bool) {
    guard !newBoards.isEmpty else { return }
    // C1：整批换板时清空全部在途/代际/刷新状态，旧请求的 defer 不得再触碰新板状态。
    loadSeqs.removeAll()
    inFlightLoads.removeAll()
    inFlightLoadSeqs.removeAll()
    loadingBoards.removeAll()
    loadMoreToken &+= 1
    isLoadingMore = false
    loadMoreAwaitingBoard = nil
    loadMoreBoard = nil
    loadMoreTask?.cancel()
    loadMoreTask = nil
    for task in loadTasks.values { task.cancel() }
    loadTasks.removeAll()
    isUserRefresh = false
    boardRevision.removeAll()
    boardErrors.removeAll()
    boardPermanentErrors.removeAll()
    boardLoaded.removeAll()
    rowCache = nil
    rowInputsVersion += 1
    boards = newBoards
    boardsResolved = serverResolved
    buckets = Array(repeating: [], count: newBoards.count)
    pages = Array(repeating: 1, count: newBoards.count)
    hasMores = Array(repeating: true, count: newBoards.count)
    drivers.removeAll()
    boardLists.removeAll()
    currentTab = 0
    boardsBar.setBoards(newBoards.map(\.title))
  }

  /// 首屏落在哪个板块：服务端 is_default 优先，否则第一档（改造前默认「热门」）。
  func defaultBoardIndex() -> Int {
    if boardsResolved, let index = boards.firstIndex(where: { $0.isDefault }) { return index }
    return 0
  }

  /// 安装 JXPagingView：吧头作 tableHeaderView，板块胶囊栏作 pin section header。
  func installPaging() {
    guard !pagingBuilt else { return }
    pagingBuilt = true
    pagingView.translatesAutoresizingMaskIntoConstraints = false
    view.insertSubview(pagingView, belowSubview: fab)
    // 内容全屏出血：pagingView 铺到屏幕顶，初始页头由主表 contentInset.top（安全区顶）
    // 放到导航栏下方；滚动时内容从透明导航栏背后穿过。
    NSLayoutConstraint.activate([
      pagingView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      pagingView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      pagingView.topAnchor.constraint(equalTo: view.topAnchor),
      pagingView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    // 全屏出血：列表内容从系统导航栏/吸顶板块栏背后滚过，由系统自动滚动边缘承托。
    // 不再给主表/分页器铺固定纯色片。
    pagingView.mainTableView.backgroundColor = .clear
    pagingView.backgroundColor = .clear
    pagingView.listExtendsUnderPinHeader = true
    pagingView.mainTableView.showsVerticalScrollIndicator = false
    // 主表只负责页头滚动，状态栏点按回顶/系统跟踪的唯一名额交给当前板块子列表。
    pagingView.mainTableView.scrollsToTop = false
    lastPinHeaderHeight = Int(boardsBar.preferredHeight.rounded())
    // 分段点按和横滑共用同一切页入口。
    boardsBar.onSelect = { [weak self] index in
      self?.switchBoard(to: index, animated: true)
    }
    let header = TiebaForumHeaderView(spec: headerSpec())
    header.onAction = { [weak self] action, payload in
      self?.handleHeaderAction(action, payload)
    }
    header.applyPalette(currentHeaderPalette)
    header.attachBoardControls(to: boardsBar)
    // JXPagingView 会把 tableHeaderView 拉满容器宽；外面包一层居中宿主，
    // 页头本体按有效列宽（iPad 700pt）布局，与列表行同列。板块栏独立为吸顶
    // section header（pinHeaderHost），随滚只收起吧头、分段栏停在安全区下方。
    let headerContainer = UIView()
    headerContainer.backgroundColor = .clear
    header.translatesAutoresizingMaskIntoConstraints = false
    headerContainer.addSubview(header)
    let headerWidth = max(forumColumnWidth(for: resolvedHeaderContainerWidth()), 1)
    let headerWidthConstraint = header.widthAnchor.constraint(equalToConstant: headerWidth)
    NSLayoutConstraint.activate([
      header.centerXAnchor.constraint(equalTo: headerContainer.centerXAnchor),
      header.topAnchor.constraint(equalTo: headerContainer.topAnchor),
      header.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor),
      headerWidthConstraint,
    ])
    pagingHeader = header
    header.onIntroChange = { [weak self] in self?.updateHeader() }
    header.onIdentityLayout = { [weak self] in self?.updateCompactTitleVisibility() }
    pagingHeaderContainer = headerContainer
    pagingHeaderWidthConstraint = headerWidthConstraint

    pinHeaderHost.backgroundColor = .clear
    pinHeaderHost.clipsToBounds = false
    if #available(iOS 26.0, *) {
      let edge = UIScrollEdgeElementContainerInteraction()
      edge.edge = .top
      pinHeaderHost.addInteraction(edge)
      boardsBarEdgeInteraction = edge
    }
    boardsBar.translatesAutoresizingMaskIntoConstraints = false
    pinHeaderHost.addSubview(boardsBar)
    let barHeight = max(boardsBar.preferredHeight, 1)
    let barHeightConstraint = boardsBar.heightAnchor.constraint(equalToConstant: barHeight)
    boardsBarHeightConstraint = barHeightConstraint
    // 板块栏与内容列同宽（≤700 居中），自身内部左右 16 内边距与帖子行内容边缘对齐。
    let barFill = boardsBar.widthAnchor.constraint(equalTo: pinHeaderHost.widthAnchor)
    barFill.priority = .defaultHigh
    NSLayoutConstraint.activate([
      boardsBar.centerXAnchor.constraint(equalTo: pinHeaderHost.centerXAnchor),
      boardsBar.centerYAnchor.constraint(equalTo: pinHeaderHost.centerYAnchor),
      boardsBar.leadingAnchor.constraint(greaterThanOrEqualTo: pinHeaderHost.leadingAnchor),
      boardsBar.trailingAnchor.constraint(lessThanOrEqualTo: pinHeaderHost.trailingAnchor),
      boardsBar.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth),
      barFill,
      barHeightConstraint,
    ])
    lastPinHeaderHeight = Int(barHeight.rounded())
    let measuredHeaderHeight = pagingHeaderHeight(forWidth: headerWidth)
    lastPagingHeaderHeight = measuredHeaderHeight
    pagingView.defaultSelectedIndex = currentTab
    pagingView.reloadData()
    applyInsets()
    syncBoardsBarScrollEdge()
    // reloadData 期间 UIKit 可能触发嵌套布局并回调 applyInsets，随后 JXPagingView 用旧
    // 偏移（0）恢复 contentOffset，把初始页头顶到导航栏背后；安装完成后再钉一次顶部。
    let initialTable = pagingView.mainTableView
    initialTable.setContentOffset(
      CGPoint(x: initialTable.contentOffset.x, y: -initialTable.adjustedContentInset.top),
      animated: false
    )
    applyPalette()
    stateView.isHidden = true
    removeStateHeader()
    pagingView.isHidden = false
    boardsBar.isHidden = false
    applyBoardState(for: currentTab)
    boardLists[currentTab]?.alignBelowBoardsBar()
    updateCompactTitle()
    view.setNeedsLayout()
  }

  /// 入参是**有效列宽**（与 stateHeader.headerHeight 同口径）。
  func pagingHeaderHeight(forWidth width: CGFloat) -> Int {
    guard let pagingHeader else { return 0 }
    let resolved: CGFloat
    if width.isFinite, width > 1 {
      resolved = width
    } else {
      resolved = max(forumColumnWidth(for: resolvedHeaderContainerWidth()), 1)
    }
    let raw = pagingHeader.headerHeight(forWidth: resolved)
    guard raw.isFinite, raw > 0 else { return 0 }
    // 夹到有限上界，防异常测量值/NaN 传进 JXPagingView 高度导致布局崩溃或无限高。
    return Int(ceil(min(raw, 2000)))
  }

  /// 首屏 installPaging 可能早于视图完成首次布局（bounds 仍为 0），
  /// 用窗口/场景宽度兜底（不再用已废弃的 UIScreen.main），避免按 1pt 宽测错页头高度。
  private func resolvedHeaderContainerWidth() -> CGFloat {
    let candidates = [
      view.bounds.width,
      view.window?.bounds.width ?? 0,
      view.window?.windowScene?.screen.bounds.width ?? 0,
    ]
    return max(candidates.first(where: { $0.isFinite && $0 > 1 }) ?? 1, 1)
  }

  /// 切板块：同步吸顶栏/页头，程序化横滑到目标子页；已加载过的板块保留数据与滚动位置。
  func switchBoard(to index: Int, animated: Bool) {
    guard pagingBuilt, !boards.isEmpty else { return }
    let index = boards.indices.contains(index) ? index : 0
    let container = pagingView.listContainerView
    let effectiveAnimated = animated && !TiebaReduceMotion.isEnabled
    if index != currentTab {
      currentTab = index
      lastWarmupRange = nil
      rowInputsVersion += 1
      invalidateLoadMore()
      _ = boardList(at: index)
      container.didClickSelectedItem(at: index)
      let width = container.scrollView.bounds.width
      if width.isFinite, width > 0 {
        container.scrollView.setContentOffset(
          CGPoint(x: CGFloat(index) * width, y: 0),
          animated: effectiveAnimated
        )
      }
      updateHeader()
      boardsBar.setSelected(index, animated: effectiveAnimated)
      // 切回「上次还没加载完」的板块时旧在途键会挡住新请求；先摘掉它（与旧切 tab 同口径）。
      invalidateInFlight(tab: index)
    } else {
      boardsBar.setSelected(index, animated: false)
    }
    activateCurrentBoard(index)
    applyInsets()
    syncBoardsBarScrollEdge()
    syncFabForCurrentBoard()
  }

  /// 切板/横滑落位：清方向门并隐藏 FAB（每个板块独立滚动；是否需要重新出现
  /// 由用户在该板块继续滚动且越过深滚阈值决定），避免上一板块的方向态压住下一次显现。
  func syncFabForCurrentBoard() {
    fabDirectionGate = TiebaScrollDirectionGate()
    wasAtTop = isAtTrueTop()
    hideFabIfVisible()
    updateCompactTitleVisibility()
  }

  /// 横滑落位（JXPagingListContainerView 回调 listDidAppear）：同步选中态并补首次加载。
  func handleBoardDidAppear(_ index: Int) {
    guard pagingBuilt else { return }
    // 分页器可能先于板块表更新回调（索引来自它的 numberOfLists 快照）；
    // 越界一律落回 0 号板块，绝不把越界 tab 写进 currentTab。
    let index = boards.indices.contains(index) ? index : 0
    guard boards.indices.contains(index) else { return }
    if index != currentTab {
      currentTab = index
      lastWarmupRange = nil
      rowInputsVersion += 1
      invalidateLoadMore()
      _ = boardList(at: index)
      updateHeader()
      boardsBar.setSelected(index, animated: false)
      invalidateInFlight(tab: index)
    }
    activateCurrentBoard(index)
    applyInsets()
    syncBoardsBarScrollEdge()
    syncFabForCurrentBoard()
  }

  /// 吸顶栏滚动边缘跟随当前板块子列表（内容从吸顶栏背后滚过时由系统渲染边缘材质）。
  func syncBoardsBarScrollEdge() {
    guard #available(iOS 26.0, *),
      let edge = boardsBarEdgeInteraction as? UIScrollEdgeElementContainerInteraction,
      pagingBuilt,
      let scroll = boardLists[currentTab]?.scrollView()
    else { return }
    edge.edge = .top
    if edge.scrollView !== scroll {
      edge.scrollView = scroll
    }
  }

  func loadBoardIfNeeded(_ index: Int) {
    ensureBoardStorage()
    guard boards.indices.contains(index), buckets.indices.contains(index) else { return }
    // 已成功加载过的板块（含空结果/过滤后为空）不再自动重拉：空态由覆盖层的
    // 刷新按钮/下拉刷新显式重试，切回来时保持已加载状态而不是又闪骨架。
    // 已失败（含不可重试）的板块同理：交给覆盖层的重试/刷新入口，切板不自动重发。
    guard buckets[index].isEmpty, !boardLoaded.contains(index),
          !loadingBoards.contains(index),
          boardErrors[index] == nil, !boardPermanentErrors.contains(index)
    else { return }
    load(tab: index, page: 1)
  }

  /// 页头已收拢时，列表顶部继续下拉 → 把 mainTableView 同步回拉，恢复吧头。
  /// JXPagingView 原生只处理「列表向下滚到页头收拢」，不处理反向展开。
  func pullBackPagingHeader(from scrollView: UIScrollView, boardIndex: Int) {
    guard boardIndex == currentTab, pagingBuilt else { return }
    let main = pagingView.mainTableView
    let childMinY = -scrollView.adjustedContentInset.top
    let pull = childMinY - scrollView.contentOffset.y
    let mainMinY = -main.adjustedContentInset.top
    guard pull.isFinite, pull > 1, main.contentOffset.y > mainMinY + 0.5 else { return }
    // 偏移写入统一夹到 mainTableView 可达区间，避免过拉后越界/NaN 写坏 contentOffset。
    let restored = main.contentOffset.y - pull
    setMainTableOffsetY(restored)
    if scrollView.contentOffset.y != childMinY {
      scrollView.contentOffset.y = childMinY
    }
  }

  // MARK: - 双层滚动协调（mainTableView + 当前板块子列表）

  /// mainTableView 静止最小偏移（含 adjustedContentInset）。
  func mainTableMinOffsetY() -> CGFloat {
    let main = pagingView.mainTableView
    return -main.adjustedContentInset.top
  }

  /// mainTableView 可达最大偏移（页头收拢点：页头底部停在安全区下方，夹住尚未布局的情况）。
  func mainTableMaxOffsetY() -> CGFloat {
    let main = pagingView.mainTableView
    let minY = -main.adjustedContentInset.top
    let collapse = pagingView.mainTableViewMaxContentOffsetY()
    return max(minY, collapse.isFinite ? collapse : minY)
  }

  func setMainTableOffsetY(_ y: CGFloat) {
    guard y.isFinite else { return }
    let main = pagingView.mainTableView
    let minY = -main.adjustedContentInset.top
    let clamped = min(max(y, minY), mainTableMaxOffsetY())
    if abs(main.contentOffset.y - clamped) > 0.01 {
      main.contentOffset = CGPoint(x: main.contentOffset.x, y: clamped)
    }
  }

  /// 两层叠加后的滚动距离：页头未收拢时由 mainTableView 贡献，收拢后由当前
  /// 子列表贡献；两者交接处连续，供方向门与「是否在顶部」共用。
  func combinedScrollOffsetY() -> CGFloat {
    guard pagingBuilt else { return 0 }
    let mainRel = max(0, pagingView.mainTableView.contentOffset.y + pagingView.mainTableView.adjustedContentInset.top)
    var childRel: CGFloat = 0
    if boards.indices.contains(currentTab), let child = boardLists[currentTab]?.scrollView() {
      childRel = max(0, child.contentOffset.y + child.adjustedContentInset.top)
    }
    return mainRel + childRel
  }

  /// 主表 + 当前板块子列表叠加后的最大有效滚动距离（用于方向门剔除橡皮筋
  /// 回弹区，避免滚到底回弹被误判为反向滚动而把 FAB 重新弹出）。
  func combinedMaxScrollOffsetY() -> CGFloat {
    guard pagingBuilt else { return 0 }
    let mainRelMax = max(0, mainTableMaxOffsetY() - mainTableMinOffsetY())
    var childRelMax: CGFloat = 0
    if boards.indices.contains(currentTab), let child = boardLists[currentTab]?.scrollView() {
      let inset = child.adjustedContentInset
      childRelMax = max(
        0,
        child.contentSize.height - child.bounds.height + inset.bottom + inset.top
      )
    }
    return mainRelMax + childRelMax
  }

  /// 当前是否处于整页真正顶部（页头展开且子列表在最小偏移）。
  func isAtTrueTop() -> Bool {
    guard pagingBuilt else { return true }
    return combinedScrollOffsetY() <= 1
  }

  /// 把 mainTableView 与当前选中板块子列表一起归位到各自最小偏移。
  func scrollBothLayersToTop(animated: Bool) {
    guard pagingBuilt else { return }
    // 程序化回顶不算用户方向翻转；换新方向门清掉已认定方向，避免
    // setContentOffset 同步触发的 didScroll 被误判成一次触顶回弹或方向翻转。
    fabDirectionGate = TiebaScrollDirectionGate()
    lastScrollY = 0
    wasAtTop = true
    // 回顶后近顶部不显示 FAB（也清掉命中/读屏焦点）。
    hideFabIfVisible()
    let main = pagingView.mainTableView
    let mainTop = CGPoint(x: main.contentOffset.x, y: -main.adjustedContentInset.top)
    let effectiveAnimated = animated && !TiebaReduceMotion.isEnabled
    main.setContentOffset(mainTop, animated: effectiveAnimated)
    if boards.indices.contains(currentTab) {
      boardLists[currentTab]?.scrollToTop(animated: effectiveAnimated)
    }
    updateCompactTitleVisibility()
  }

  @discardableResult
  func screenScrollToTop(animated: Bool) -> Bool {
    guard pagingBuilt else { return false }
    scrollBothLayersToTop(animated: animated)
    return true
  }

  func screenPrimaryScrollView() -> UIScrollView? {
    guard pagingBuilt else { return nil }
    if boards.indices.contains(currentTab), let child = boardLists[currentTab]?.scrollView() {
      return child
    }
    return pagingView.mainTableView
  }

  /// 板块栏高度随 Dynamic Type 自适应；变化时更新吸顶栏高度约束并让主表重测页头高度。
  func updateBoardsBarMetrics() {
    boardsBar.refreshForContentSizeChange()
    guard pagingBuilt else { return }
    let height = Int(boardsBar.preferredHeight.rounded())
    if height != lastPinHeaderHeight {
      pinHeaderHeightNeedsReload = true
    }
    headerHeightNeedsUpdate = true
    view.setNeedsLayout()
  }

  /// 字号/偏好变化时刷新各板块置顶帖与紧凑导航标题。
  func refreshAuxiliaryHeadersForContentSizeChange() {
    compactTitleView.refreshForContentSizeChange()
    for board in boardLists.values {
      board.content.refreshHeaderForContentSizeChange()
    }
  }

  /// 紧凑导航标题随 Hero 折叠进度显隐：页头基本收起后淡入，回到顶部淡出。
  func updateCompactTitleVisibility() {
    guard isViewLoaded, pagingBuilt else {
      compactTitleView.setVisibility(0)
      return
    }
    let reveal = pagingHeader?.updateIdentity(in: view) ?? 0
    compactTitleView.setVisibility(reveal)
  }
}

// MARK: - F-A：JXPagingView 代理

extension TiebaForumViewController: JXPagingViewDelegate {
  func tableHeaderViewHeight(in pagingView: JXPagingView) -> Int {
    let width = forumColumnWidth(for: resolvedHeaderContainerWidth())
    return pagingHeaderHeight(forWidth: width)
  }

  func tableHeaderView(in pagingView: JXPagingView) -> UIView {
    pagingHeaderContainer ?? pagingHeader ?? UIView()
  }

  func heightForPinSectionHeader(in pagingView: JXPagingView) -> Int {
    max(Int(boardsBar.preferredHeight.rounded()), 1)
  }

  func viewForPinSectionHeader(in pagingView: JXPagingView) -> UIView {
    pinHeaderHost
  }

  func numberOfLists(in pagingView: JXPagingView) -> Int {
    // 兜底：分页器内部按 numberOfLists 建子页与索引，0 会让它的容器在首次
    // reloadData 时拿不到任何 list（内部断言/索引越界）。板块表恒有服务端或回退三档，
    // 这里再兜一次，防 bootstrap 竞态下 boards 短暂为空。
    max(boards.count, 1)
  }

  func pagingView(_ pagingView: JXPagingView, initListAtIndex index: Int) -> JXPagingViewListViewDelegate {
    // 越界保护：JXPagingView 可能在 boards 更新竞态里按旧快照索引回调。
    boardList(at: boards.indices.contains(index) ? index : 0)
  }

  func pagingView(_ pagingView: JXPagingView, mainTableViewDidScroll scrollView: UIScrollView) {
    // 页头展开/收起阶段只有主表在动：FAB 显隐与顶边状态也必须跟着主表更新。
    handleScroll(scrollView)
  }
}
