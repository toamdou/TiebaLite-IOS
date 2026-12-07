// 吧页板块分页：吧头 + 吸顶板块栏 + 左右分页三列表、页头高度与 JXPagingView 代理
// （原 TiebaForumViewController.swift 拆分而来，函数体逐字节搬运，仅把 private 放宽为
// internal，行为不变）。
import JXPagingView
import UIKit

extension TiebaForumViewController {
  // MARK: - F-A：板块分页（吧头 + 吸顶板块栏 + 左右分页）

  /// 行页驱动：每个板块一份（滚动位置/页键/行缓存互相隔离）。
  func driver(for index: Int) -> TiebaRowPageDriver {
    if let existing = drivers[index] { return existing }
    let list = boardList(at: index).content
    let driver = TiebaRowPageDriver(list: list, keyPrefix: "forum-\(forumName)-\(index)")
    drivers[index] = driver
    return driver
  }

  /// 取/建一个板块子页。JXPagingView 懒创建（第一次露出/点击）时也会走到这里；
  /// 列表本体复用 TiebaKindListContentView，这里只做事件与生命周期转发。
  @discardableResult
  func boardList(at index: Int) -> TiebaForumBoardListView {
    if let existing = boardLists[index] { return existing }
    // 板块数由服务端决定（可能 1~3）：越界下标不崩，落回 0 号板块的空壳。
    let index = boards.indices.contains(index) ? index : 0
    let view = TiebaForumBoardListView(boardIndex: index)
    view.content.horizontalInset = 0
    view.content.palette = currentPalette
    view.content.entranceAnimationEnabled =
      TiebaPreferenceSnapshot.bool("entranceAnimation", default: true)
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
    boardLists[index] = view
    return view
  }

  /// 首屏：先拿服务端 navTab（frs/page rn=1），失败静默回退三档，然后安装分页。
  func startBootstrap() {
    let forumName = self.forumName
    Task { @MainActor in
      var resolved: [TiebaForumBoard]?
      do {
        let snapshot = try await TiebaForumBoardAPI.bootstrap(forumName: forumName)
        if !snapshot.boards.isEmpty {
          resolved = snapshot.boards
          if let card = snapshot.card { self.card = card }
          if !snapshot.classifies.isEmpty { self.classifies = snapshot.classifies }
        }
      } catch {
        // 无网络/接口异常：回退既有三档；板块列表自己的首屏请求会给出错误态。
      }
      self.installBoards(resolved ?? TiebaForumBoards.fallback, serverResolved: resolved != nil)
      // 先定首屏板块再装分页器：defaultSelectedIndex 与 currentTab 对齐，
      // 避免 JXPagingView 首次 reloadData 先建 0 号板块、再切默认板块发两次请求。
      self.currentTab = self.defaultBoardIndex()
      self.boardsBar.setSelected(self.currentTab, animated: false)
      self.installPaging()
      self.loadBoardIfNeeded(self.currentTab)
    }
  }

  func installBoards(_ newBoards: [TiebaForumBoard], serverResolved: Bool) {
    guard !newBoards.isEmpty else { return }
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
    NSLayoutConstraint.activate([
      pagingView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      pagingView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      pagingView.topAnchor.constraint(equalTo: view.topAnchor),
      pagingView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    pagingView.mainTableView.backgroundColor = TiebaListAppearance.pageBackground
    pagingView.backgroundColor = TiebaListAppearance.pageBackground
    pagingView.mainTableView.showsVerticalScrollIndicator = false
    // 吸顶栏回调：底部胶囊点按 → 程序化切页（与横滑共用同一入口）。
    boardsBar.onSelect = { [weak self] index in
      self?.switchBoard(to: index, animated: true)
    }
    let header = TiebaForumHeaderView(spec: headerSpec())
    header.onAction = { [weak self] action, payload in
      self?.handleHeaderAction(action, payload)
    }
    header.applyPalette(currentPalette)
    pagingHeader = header
    let width = max(view.bounds.width, 1)
    lastPagingHeaderHeight = Int(ceil(header.headerHeight(forWidth: width)))
    pagingView.defaultSelectedIndex = currentTab
    pagingView.reloadData()
    applyInsets()
    applyPalette()
    stateView.isHidden = true
    removeStateHeader()
    pagingView.isHidden = false
    boardsBar.isHidden = false
    view.setNeedsLayout()
  }

  func pagingHeaderHeight(forWidth width: CGFloat) -> Int {
    guard let pagingHeader else { return 0 }
    return Int(ceil(pagingHeader.headerHeight(forWidth: width)))
  }

  /// 切板块：同步吸顶栏/页头，程序化横滑到目标子页；已加载过的板块保留数据与滚动位置。
  func switchBoard(to index: Int, animated: Bool) {
    guard pagingBuilt, !boards.isEmpty else { return }
    let index = boards.indices.contains(index) ? index : 0
    let container = pagingView.listContainerView
    if index != currentTab {
      currentTab = index
      lastWarmupRange = nil
      rowInputsVersion += 1
      _ = boardList(at: index)
      container.didClickSelectedItem(at: index)
      let width = container.scrollView.bounds.width
      if width > 0 {
        container.scrollView.setContentOffset(
          CGPoint(x: CGFloat(index) * width, y: 0),
          animated: animated
        )
      }
      updateHeader()
      boardsBar.setSelected(index, animated: animated)
      // 切回「上次还没加载完」的板块时旧在途键会挡住新请求；先摘掉它（与旧切 tab 同口径）。
      invalidateInFlight(tab: index)
    } else {
      boardsBar.setSelected(index, animated: false)
    }
    loadBoardIfNeeded(index)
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
      _ = boardList(at: index)
      updateHeader()
      boardsBar.setSelected(index, animated: false)
      invalidateInFlight(tab: index)
    }
    loadBoardIfNeeded(index)
  }

  func loadBoardIfNeeded(_ index: Int) {
    guard boards.indices.contains(index) else { return }
    guard buckets[index].isEmpty, !loadingBoards.contains(index) else { return }
    load(tab: index, page: 1)
  }

  /// 页头已收拢时，列表顶部继续下拉 → 把 mainTableView 同步回拉，恢复吧头。
  /// JXPagingView 原生只处理「列表向下滚到页头收拢」，不处理反向展开。
  func pullBackPagingHeader(from scrollView: UIScrollView, boardIndex: Int) {
    guard boardIndex == currentTab else { return }
    let main = pagingView.mainTableView
    let pull = -scrollView.contentOffset.y - scrollView.adjustedContentInset.top
    guard pull > 1, main.contentOffset.y > 0 else { return }
    let restored = max(0, main.contentOffset.y - pull)
    main.contentOffset.y = restored
    scrollView.contentOffset.y = -scrollView.adjustedContentInset.top
  }
}

// MARK: - F-A：JXPagingView 代理

extension TiebaForumViewController: JXPagingViewDelegate {
  func tableHeaderViewHeight(in pagingView: JXPagingView) -> Int {
    pagingHeaderHeight(forWidth: max(view.bounds.width, 1))
  }

  func tableHeaderView(in pagingView: JXPagingView) -> UIView {
    pagingHeader ?? UIView()
  }

  func heightForPinSectionHeader(in pagingView: JXPagingView) -> Int {
    Int(TiebaForumBoardsBarView.barHeight.rounded())
  }

  func viewForPinSectionHeader(in pagingView: JXPagingView) -> UIView {
    boardsBar
  }

  func numberOfLists(in pagingView: JXPagingView) -> Int {
    // 兜底：分页器内部按 numberOfLists 建子页与索引，0 会让它的容器在首次
    // reloadData 时拿不到任何 list（内部断言/索引越界）。板块表恒有服务端或回退三档，
    // 这里再兜一次，防 bootstrap 竞态下 boards 短暂为空。
    max(boards.count, 1)
  }

  func pagingView(_ pagingView: JXPagingView, initListAtIndex index: Int) -> JXPagingViewListViewDelegate {
    boardList(at: index)
  }

  func pagingView(_ pagingView: JXPagingView, mainTableViewDidScroll scrollView: UIScrollView) {
    // 页头收拢后主表停在 maxContentOffsetY，FAB 显隐/触顶回弹统一由子列表滚动驱动。
  }
}
