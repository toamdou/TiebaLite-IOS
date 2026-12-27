// F-G · 消息中心「收到的赞」页
//
// 数据 = TiebaMessageExtraAPI.agrees（JSON /c/u/feed/agreeme，游标分页：把上一页最后
// 一条的 agree_id 作为下一页的 id 参数）。UI = 自建消息列表（TiebaMessageListView）
// + 收到的赞连续行（TiebaMessageAgreeCell）+ 消息专用骨架（TiebaMessageSkeletonView）。
//
// 复用口径：分页代际守卫 / 待补拉合并 / 骨架首屏 / footer 分页 / 空态失败不破坏消息
// 根屏，全部沿用 TiebaMessageListViewController 的成熟实现。
import UIKit

final class TiebaAgreesViewController: UIViewController, TiebaMessagePage {
  private let list = TiebaMessageListView()
  private let stateView = TiebaStateContentView()
  private let skeletonView = TiebaMessageSkeletonView(variant: .agree)

  private var items: [TiebaMessageExtraAPI.AgreeItem] = []
  /// 当前 items 归属的登录 UID：切号重建页面时旧页面的滚动位必须写回旧账号缓存键。
  private var itemsUID = ""
  private var visibleItems: [TiebaMessageExtraAPI.AgreeItem] = []
  /// 游标：下一页请求带上一页最后一条的 agree_id（没有页码语义）。
  private var nextAgreeId: Int64 = 0
  private var hasMore = true
  private var page = 1
  private var isLoading = false
  private var isLoadingMore = false
  /// 翻页数据到位后等列表真正 land 再收 footer。
  private var loadMoreAwaitingLand = false
  private var isUserRefresh = false
  private var reloadRequested = false
  private var listGeneration = 0
  private var lastLoadedAt = Date.distantPast
  private var loadTask: Task<Void, Never>?
  private var loadMoreTask: Task<Void, Never>?
  /// 缓存首屏的待恢复滚动位（见 TiebaMessageListViewController 同名字段）。
  private var pendingOffsetRestore: CGFloat?
  private var pendingOffsetRestoreBaseline: CGFloat?
  private var pendingOffsetRestoreRetry: DispatchWorkItem?

  /// 首屏/空/错状态记录：字号偏好变化时按当前状态重下配置，保证状态块字体同步刷新。
  private var currentState: State?
  private var contentSizeRegistration: UITraitChangeRegistration?
  private var typographyObservation: TiebaPreferenceObservation?
  private var observedTypographyGeneration: UInt64 = .max

  isolated deinit {
    loadTask?.cancel()
    loadMoreTask?.cancel()
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
    list.isHidden = true
    list.rowCount = { [weak self] in self?.visibleItems.count ?? 0 }
    list.cellForRow = { [weak self] tableView, indexPath in
      self?.makeCell(tableView, indexPath) ?? UITableViewCell()
    }
    list.onRowSelected = { [weak self] index in self?.handleRowSelected(index: index) }
    list.onRefresh = { [weak self] in
      guard let self else { return }
      self.isUserRefresh = true
      self.reload()
    }
    list.onLoadMore = { [weak self] in self?.loadMore() }
    list.onFooterRetry = { [weak self] in self?.loadMore() }
    list.onScroll = { [weak self] _ in self?.restorePendingOffsetIfNeeded() }

    stateView.isHidden = true
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.onButtonPress = { [weak self] _ in self?.reload() }

    skeletonView.isHidden = true

    for subview in [list, stateView, skeletonView] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    NSLayoutConstraint.activate([
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: view.topAnchor),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
      skeletonView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      skeletonView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      skeletonView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      skeletonView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
    ])
    TiebaMessageSurface.pinStateColumn(stateView, in: view)
    observedTypographyGeneration = TiebaTypography.generation
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaAgreesViewController, _: UITraitCollection) in
      TiebaTypography.invalidateForSystemContentSizeCategoryChange()
      controller.handleTypographyDidChange()
    }
    typographyObservation = TiebaPreferenceChange.observe(
      keys: TiebaMessageSurface.typographyKeys
    ) { [weak self] in
      self?.handleTypographyDidChange()
    }
    applyInsets()
    seedFromCacheIfNeeded()
    load()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    handleTypographyDidChange()
  }

  private func makeCacheKey(uid: String) -> String {
    TiebaMessagePageCache<TiebaMessageExtraAPI.AgreeItem>.key(
      uid: uid,
      tab: "agrees"
    )
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    if !items.isEmpty {
      TiebaMessageCaches.agrees.updateOffset(
        list.tableView.contentOffset.y,
        for: makeCacheKey(uid: itemsUID.isEmpty ? TiebaMessageCaches.currentUID() : itemsUID)
      )
    }
    // 横滑会暂时移出父控制器，保留在途请求，换号或释放时再取消。
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyInsets()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyInsets()
  }

  private func applyInsets() {
    // 根屏容器从页内分段栏下缘开始：顶部只留 Space.s；底部 = 安全区 + Space.m。
    list.updateInsets(
      top: TiebaDesignSystem.Space.s,
      bottom: view.safeAreaInsets.bottom + TiebaDesignSystem.Space.m
    )
  }

  /// 字号世代变化：失效字体后重推当前行（重新配置新字体），保滚动位；
  /// 若当前是空/错状态则重下状态配置，加载中则只刷新骨架配色。
  private func handleTypographyDidChange() {
    guard isViewLoaded else { return }
    let generation = TiebaTypography.generation
    guard generation != observedTypographyGeneration else { return }
    observedTypographyGeneration = generation
    stateView.isDark = TiebaChromeTheme.current.dark
    skeletonView.refreshColors()
    guard !visibleItems.isEmpty else {
      if let currentState {
        switch currentState {
        case .empty, .error:
          configureState(currentState)
        case .loading:
          break
        }
      }
      return
    }
    let offsetBefore = list.tableView.contentOffset.y
    list.refreshChrome()
    publish(previousVisible: visibleItems, previousUID: itemsUID, forceFullReload: true)
    restoreScrollOffsetIfNeeded(offsetBefore)
  }

  private func restoreScrollOffsetIfNeeded(_ offsetY: CGFloat) {
    guard offsetY > 0 else { return }
    let scrollView = list.tableView
    scrollView.layoutIfNeeded()
    let minY = -scrollView.adjustedContentInset.top
    let maxY = max(
      minY,
      scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
    )
    let targetY = min(max(offsetY, minY), maxY)
    guard abs(scrollView.contentOffset.y - targetY) > 0.5 else { return }
    list.withoutScrollCallbacks {
      scrollView.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
    }
  }

  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    stateView.isDark = TiebaChromeTheme.current.dark
    skeletonView.refreshColors()
    list.refreshChrome()
    guard !visibleItems.isEmpty else {
      if let currentState {
        switch currentState {
        case .empty, .error:
          configureState(currentState)
        case .loading:
          break
        }
      }
      return
    }
    let offsetBefore = list.tableView.contentOffset.y
    publish(previousVisible: visibleItems, previousUID: itemsUID, forceFullReload: true)
    restoreScrollOffsetIfNeeded(offsetBefore)
  }

  // MARK: - 外部驱动（TiebaMessagePage）

  private weak var cachedTrackedScrollView: UIScrollView?
  func resolvedTrackedScrollView() -> UIScrollView? {
    if let cached = cachedTrackedScrollView, cached.window != nil { return cached }
    let resolved: UIScrollView = list.tableView
    cachedTrackedScrollView = resolved
    return resolved
  }

  private var invalidated = false
  private weak var userCard: UIViewController?

  func invalidateAccount() {
    invalidated = true
    listGeneration &+= 1
    loadTask?.cancel()
    loadMoreTask?.cancel()
    pendingOffsetRestoreRetry?.cancel()
    pendingOffsetRestore = nil
    items.removeAll()
    visibleItems.removeAll()
    if isViewLoaded {
      list.endRefreshing()
      list.reloadData()
      userCard?.dismiss(animated: false)
    }
    viewIfLoaded?.isHidden = true
  }

  func loadIfNeeded() {
    if items.isEmpty, !isLoading, currentState == nil { load() }
  }

  func refreshFromReselect() {
    list.scrollToTop(animated: !TiebaReduceMotion.isEnabled)
    isUserRefresh = true
    reload()
  }

  func handleBecameVisible() {
    guard !items.isEmpty else { return }
    if !isLoading, Date().timeIntervalSince(lastLoadedAt) > 300 {
      reload()
    }
  }

  /// 首次进入：有缓存先铺上（SWR），随后网络回源刷新；不显示骨架、不丢滚动位。
  private func seedFromCacheIfNeeded() {
    let uid = TiebaMessageCaches.currentUID()
    guard !invalidated, !uid.isEmpty, items.isEmpty,
      let entry = TiebaMessageCaches.agrees.entry(for: makeCacheKey(uid: uid))
    else { return }
    let previousVisible = visibleItems
    let previousUID = itemsUID
    itemsUID = uid
    items = entry.items
    hasMore = entry.hasMore
    nextAgreeId = entry.cursor
    page = entry.nextPage
    lastLoadedAt = entry.lastLoadedAt
    applyFilter()
    guard !visibleItems.isEmpty else { return }
    pendingOffsetRestore = entry.offsetY
    pendingOffsetRestoreBaseline = list.tableView.contentOffset.y
    list.footerState = hasMore ? .more : .none
    publish(previousVisible: previousVisible, previousUID: previousUID) { [weak self] in
      self?.showList()
    }
  }

  private func restorePendingOffsetIfNeeded() {
    guard let offset = pendingOffsetRestore else { return }
    guard offset > 0 else {
      pendingOffsetRestore = nil
      pendingOffsetRestoreBaseline = nil
      return
    }
    if list.isTouchInteractionActive {
      schedulePendingOffsetRestoreRetryIfNeeded()
      return
    }
    let baseline = pendingOffsetRestoreBaseline
    pendingOffsetRestore = nil
    pendingOffsetRestoreBaseline = nil
    pendingOffsetRestoreRetry?.cancel()
    pendingOffsetRestoreRetry = nil
    if let baseline, abs(list.tableView.contentOffset.y - baseline) > 1 { return }
    list.layoutIfNeeded()
    list.withoutScrollCallbacks {
      list.tableView.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
    }
  }

  private func schedulePendingOffsetRestoreRetryIfNeeded() {
    guard pendingOffsetRestoreRetry == nil else { return }
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.pendingOffsetRestoreRetry = nil
      self.restorePendingOffsetIfNeeded()
    }
    pendingOffsetRestoreRetry = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
  }

  private func storeCache(for key: String) {
    TiebaMessageCaches.agrees.store(
      .init(
        items: items,
        hasMore: hasMore,
        nextPage: page,
        cursor: nextAgreeId,
        lastLoadedAt: lastLoadedAt,
        offsetY: list.tableView.contentOffset.y
      ),
      for: key
    )
  }

  // MARK: - 数据

  private func load() {
    guard !invalidated, !TiebaMessageCaches.currentUID().isEmpty else { list.endRefreshing(); return }
    guard !isLoading else {
      reloadRequested = true
      list.endRefreshing()
      return
    }
    guard TiebaUserAPI.isLoggedIn else {
      reloadRequested = false
      list.endRefreshing()
      return
    }
    list.clearRefreshFailure()
    isLoading = true
    reloadRequested = false
    listGeneration &+= 1
    let generation = listGeneration
    loadMoreTask?.cancel()
    loadMoreTask = nil
    isLoadingMore = false
    loadMoreAwaitingLand = false
    let previousVisible = visibleItems
    let previousUID = itemsUID
    let hadItems = !previousVisible.isEmpty
    if !hadItems {
      list.endRefreshing()
      showState(.loading)
    } else {
      // 取消在途翻页后必须把页脚从 .loading 收回，否则首屏回源失败会永久卡在加载态。
      list.footerState = hasMore ? .more : .none
    }
    let targetPage = 1
    let requestUID = TiebaMessageCaches.currentUID()
    let requestKey = makeCacheKey(uid: requestUID)
    let userRefresh = isUserRefresh
    let offsetBefore = list.tableView.contentOffset.y
    loadTask = Task { @MainActor [weak self] in
      defer {
        if let self, generation == self.listGeneration, requestUID == TiebaMessageCaches.currentUID() {
          self.isLoading = false
          self.list.endRefreshing()
          if !Task.isCancelled, self.reloadRequested {
            self.reloadRequested = false
            self.load()
          } else {
            self.isUserRefresh = false
          }
        }
      }
      do {
        guard !Task.isCancelled, self?.listGeneration == generation,
          requestUID == TiebaMessageCaches.currentUID() else { return }
        let result = try await TiebaMessageExtraAPI.agrees(
          lastAgreeId: 0,
          count: 20,
          page: targetPage
        )
        guard !Task.isCancelled, let self, generation == self.listGeneration,
          TiebaMessageCaches.currentUID() == requestUID
        else { return }
        let hadRows = !previousVisible.isEmpty
        self.items = result.items
        self.itemsUID = requestUID
        let reportedCursor = result.nextAgreeId ?? 0
        let nextCursor = reportedCursor > 0 ? reportedCursor : (self.items.last?.agreeId ?? 0)
        self.nextAgreeId = nextCursor
        self.hasMore = result.hasMore && nextCursor > 0
        self.page = targetPage + 1
        self.lastLoadedAt = Date()
        self.isLoadingMore = false
        self.applyFilter()
        self.publish(previousVisible: previousVisible, previousUID: previousUID) { [weak self] in
          guard let self, hadRows, offsetBefore > 0,
            abs(self.list.tableView.contentOffset.y - offsetBefore) < 1
          else { return }
          self.list.withoutScrollCallbacks {
            self.list.tableView.setContentOffset(
              CGPoint(x: 0, y: offsetBefore), animated: false
            )
          }
        }
        self.storeCache(for: requestKey)
        if self.visibleItems.isEmpty {
          self.showState(.empty)
        } else {
          self.list.footerState = self.hasMore ? .more : .none
          self.showList()
        }
        if userRefresh, !self.reloadRequested, self.viewIfLoaded?.window != nil { TiebaSceneHaptics.fire("toggle") }
      } catch {
        guard !Task.isCancelled, let self, generation == self.listGeneration,
          TiebaMessageCaches.currentUID() == requestUID
        else { return }
        if self.visibleItems.isEmpty {
          self.showState(.error(TiebaErrorCopy.message(for: error)))
        } else {
          self.list.footerState = self.hasMore ? .more : .none
          self.publish(previousVisible: previousVisible, previousUID: previousUID)
          self.showList()
          self.list.showRefreshFailure(TiebaErrorCopy.message(for: error))
        }
      }
    }
  }

  private func reload() {
    reloadRequested = true
    load()
  }

  private func loadMore() {
    guard !invalidated, itemsUID == TiebaMessageCaches.currentUID(), hasMore, !isLoading, !isLoadingMore, nextAgreeId > 0 else { return }
    isLoadingMore = true
    list.footerState = .loading
    let previousVisible = visibleItems
    let previousUID = itemsUID
    let cursor = nextAgreeId
    let targetPage = page
    let requestUID = TiebaMessageCaches.currentUID()
    let requestKey = makeCacheKey(uid: requestUID)
    let generation = listGeneration
    loadMoreTask?.cancel()
    loadMoreTask = Task { @MainActor [weak self] in
      do {
        guard !Task.isCancelled, self?.listGeneration == generation,
          requestUID == TiebaMessageCaches.currentUID() else { return }
        let result = try await TiebaMessageExtraAPI.agrees(
          lastAgreeId: cursor,
          count: 20,
          page: targetPage
        )
        guard !Task.isCancelled, let self, generation == self.listGeneration,
          TiebaMessageCaches.currentUID() == requestUID
        else { return }
        // 游标翻页只 append；服务端可能因新赞插入而回吐重复 agree_id，去重保序。
        var known = Set(self.items.map(\.agreeId))
        var fresh: [TiebaMessageExtraAPI.AgreeItem] = []
        fresh.reserveCapacity(result.items.count)
        for item in result.items where known.insert(item.agreeId).inserted {
          fresh.append(item)
        }
        let reportedCursor = result.nextAgreeId ?? 0
        let nextCursor = reportedCursor > 0
          ? reportedCursor
          : (result.items.last?.agreeId ?? (fresh.last?.agreeId ?? cursor))
        self.page = targetPage + 1
        self.hasMore = result.hasMore && !fresh.isEmpty && nextCursor > 0
          && nextCursor != cursor
        self.nextAgreeId = nextCursor
        self.items.append(contentsOf: fresh)
        self.lastLoadedAt = Date()
        self.applyFilter()
        self.loadMoreAwaitingLand = true
        self.publish(previousVisible: previousVisible, previousUID: previousUID)
        self.storeCache(for: requestKey)
      } catch {
        guard !Task.isCancelled, let self, generation == self.listGeneration,
          TiebaMessageCaches.currentUID() == requestUID
        else { return }
        self.isLoadingMore = false
        self.loadMoreAwaitingLand = false
        self.list.footerState = .retry
      }
    }
  }

  private func applyFilter() {
    let filter = TiebaPostBlockFilter.load()
    if filter.isEmpty, filter.users.isEmpty {
      visibleItems = items
      return
    }
    visibleItems = items.filter { item in
      if filter.isContentBlocked(item.postText) || filter.isContentBlocked(item.threadTitle) {
        return false
      }
      if !item.userUid.isEmpty,
        filter.isUserBlocked(uid: item.userUid, name: item.userName)
      {
        return false
      }
      return true
    }
  }

  // MARK: - 发布

  /// 同步提交当前 visibleItems 并布局一趟，再收尾翻页标记与待恢复滚动位（见消息列表同方法）。
  /// 把当前 visibleItems 提交给列表，再收尾翻页标记/待恢复滚动位（见消息列表同方法）。
  /// 首屏/切号/主题字号变化走整表重载；同账号分页按行身份批量更新，失败退回整表。
  private func publish(
    previousVisible: [TiebaMessageExtraAPI.AgreeItem],
    previousUID: String,
    forceFullReload: Bool = false,
    onLanded: (@MainActor () -> Void)? = nil
  ) {
    let previousCount = previousVisible.count
    let newCount = visibleItems.count
    let needsFullReload =
      forceFullReload
      || previousUID != itemsUID
      || previousCount == 0
      || newCount == 0
    if needsFullReload {
      list.reloadData()
      list.layoutIfNeeded()
    } else if let change = TiebaMessageListUpdate.diff(
      from: previousVisible,
      to: visibleItems,
      key: Self.agreeRowKey,
      isEqual: { $0 == $1 }
    ) {
      if !change.isEmpty {
        let applied: Bool
        if change.deletes.isEmpty,
          change.inserts.first == previousCount,
          change.inserts.count == newCount - previousCount
        {
          applied = list.appendRows(
            from: previousCount,
            to: newCount,
            reloadingRows: change.reloads
          )
        } else {
          applied = list.applyRowChanges(
            from: previousCount,
            to: newCount,
            change: change
          )
        }
        if !applied {
          list.reloadData()
          list.layoutIfNeeded()
        }
      }
    } else {
      list.reloadData()
      list.layoutIfNeeded()
    }
    onLanded?()
    if loadMoreAwaitingLand {
      loadMoreAwaitingLand = false
      isLoadingMore = false
      list.footerState = hasMore ? .more : .none
    }
    restorePendingOffsetIfNeeded()
  }

  private static func agreeRowKey(_ item: TiebaMessageExtraAPI.AgreeItem) -> String {
    "\(item.agreeId):\(item.userUid):\(item.createTime)"
  }

  // MARK: - 行构建与点击

  private func makeCell(_ tableView: UITableView, _ indexPath: IndexPath) -> UITableViewCell {
    guard visibleItems.indices.contains(indexPath.row) else { return UITableViewCell() }
    let item = visibleItems[indexPath.row]
    let cell = tableView.dequeueReusableCell(
      withIdentifier: TiebaMessageAgreeCell.reuseIdentifier,
      for: indexPath
    )
    guard let agreeCell = cell as? TiebaMessageAgreeCell else { return cell }
    agreeCell.configure(
      item: item,
      isFirst: indexPath.row == 0,
      isLast: indexPath.row == visibleItems.count - 1,
      columnInset: list.columnInset
    )
    agreeCell.onAvatarTap = { [weak self] in self?.handleAvatarTap(item) }
    agreeCell.onThreadTap = { [weak self] in self?.handleThreadTap(item) }
    return agreeCell
  }

  private func handleRowSelected(index: Int) {
    guard visibleItems.indices.contains(index) else { return }
    handleThreadTap(visibleItems[index])
  }

  private func handleAvatarTap(_ item: TiebaMessageExtraAPI.AgreeItem) {
    guard !invalidated, itemsUID == TiebaMessageCaches.currentUID(), !item.userUid.isEmpty, item.userUid != "0" else { return }
    TiebaSceneHaptics.fire("press")
    // F-F：有吧上下文的点用户头像 → 先弹吧内资料卡（等级/经验/头衔），
    // 资料卡失败时按钮降级为直接进主页；没有吧上下文则维持原样跳主页。
    if item.forumId > 0, !item.forumName.isEmpty {
      presentUserCard(for: item)
    } else {
      TiebaNavigator.shared.navigate(.user(uid: item.userUid))
    }
  }

  private func handleThreadTap(_ item: TiebaMessageExtraAPI.AgreeItem) {
    guard !invalidated, itemsUID == TiebaMessageCaches.currentUID() else { return }
    guard item.threadId > 0 else {
      TiebaStatusPill.shared.show(message: "这条消息对应的帖子已不可用", style: .error)
      return
    }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(
      .thread(
        id: String(item.threadId),
        postId: item.postId > 0 ? String(item.postId) : nil
      )
    )
  }

  /// F-F：吧内资料卡（复用根屏同一套 sheet 呈现）。
  private func presentUserCard(for item: TiebaMessageExtraAPI.AgreeItem) {
    let card = TiebaUserCardViewController.makeSheet(
      forumId: item.forumId,
      forumName: item.forumName,
      uid: item.userUid,
      portrait: item.portrait
    )
    userCard = card
    present(card, animated: true)
  }

  // MARK: - 状态

  private enum State {
    case loading
    case empty
    case error(String)
  }

  private func configureState(_ state: State) {
    switch state {
    case .loading:
      break
    case .empty:
      // 与「消息」页骨架一致：空态不占满整页，仍在本页滚动容器里。
      stateView.applyListState(
        .empty(
          image: "hand.thumbsup",
          title: "暂无收到的赞",
          subtitle: "你收到的赞会显示在这里",
          refresh: true
        )
      )
    case .error(let message):
      stateView.applyListState(.error(message))
    }
  }

  private func showState(_ state: State) {
    currentState = state
    switch state {
    case .loading:
      skeletonView.refreshColors()
      let wasHidden = skeletonView.isHidden
      TiebaMessageSurface.handOff(
        incoming: skeletonView, hiding: [list, stateView], in: view
      )
      TiebaMessageSurface.presentStateEntrance(
        skeletonView, animated: wasHidden && view.window != nil
      )
    case .empty, .error:
      configureState(state)
      let wasHidden = stateView.isHidden
      TiebaMessageSurface.handOff(
        incoming: stateView, hiding: [list, skeletonView], in: view
      )
      TiebaMessageSurface.presentStateEntrance(
        stateView, animated: wasHidden && view.window != nil
      )
    }
  }

  private func showList() {
    currentState = nil
    let wasHidden = list.isHidden
    TiebaMessageSurface.handOff(
      incoming: list, hiding: [stateView, skeletonView], in: view
    )
    TiebaMessageSurface.presentStateEntrance(
      list, animated: wasHidden && view.window != nil
    )
  }
}
