// 消息 tab 的单页列表（回复我的 / 提到我的）：
// 数据 TiebaMessageAPI（replyme/atme）；UI = 自建消息专用列表（TiebaMessageListView）
// + 连续表面通知行（TiebaMessageNotificationCell）+ 消息专用骨架（TiebaMessageSkeletonView）。
// 数据缓存 / 分页 / 下拉刷新 / 任务取消 / 字号与主题刷新语义保持不变。
import UIKit

final class TiebaMessageListViewController: UIViewController {
  let category: TiebaMessageTab

  private let list = TiebaMessageListView()
  private let stateView = TiebaStateContentView()
  private let skeletonView = TiebaMessageSkeletonView(variant: .notification)

  private var items: [TiebaMessageItem] = []
  /// 当前 items 归属的登录 UID：切号重建页面时旧页面的滚动位必须写回旧账号缓存键。
  private var itemsUID = ""
  private var visibleItems: [TiebaMessageItem] = []
  private var pn = 0
  private var hasMore = true
  private var isLoading = false
  private var isLoadingMore = false
  /// 翻页数据已落地但列表尚未完成发布：footer 与 isLoadingMore 保持到真正 land，
  /// 避免 spinner 先消失（甚至先显示“没有更多了”）再冒出新行。
  private var loadMoreAwaitingLand = false
  private var isUserRefresh = false
  /// B2：首屏在飞时收到的 reload（下拉刷新/tab 重按/陈旧补拉）合并成一次补拉，
  /// 由在飞首屏收尾后重入。
  private var reloadRequested = false
  /// B2：首屏代际。翻页请求捕获发起时代际，首屏重置/刷新后旧代结果整包丢弃。
  private var listGeneration = 0
  private var lastLoadedAt = Date.distantPast
  private var loadTask: Task<Void, Never>?
  private var loadMoreTask: Task<Void, Never>?
  /// 缓存首屏的待恢复滚动位：seed 发布可能被紧随其后的网络发布取消，
  /// 因此不挂在单次 onLanded 上，而由任意一次成功落地消费。
  private var pendingOffsetRestore: CGFloat?
  /// 设置待恢复位时的 contentOffset：触摸窗口结束后若用户已经滚动过，则放弃恢复。
  private var pendingOffsetRestoreBaseline: CGFloat?
  private var pendingOffsetRestoreRetry: DispatchWorkItem?

  /// 首屏/空/错状态记录：字号偏好变化时按当前状态重下配置，保证状态块字体同步刷新。
  private var currentState: State?
  private var contentSizeRegistration: UITraitChangeRegistration?
  private var typographyObservation: TiebaPreferenceObservation?
  private var observedTypographyGeneration: UInt64 = .max

  init(category: TiebaMessageTab) {
    self.category = category
    super.init(nibName: nil, bundle: nil)
  }

  isolated deinit {
    loadTask?.cancel()
    loadMoreTask?.cancel()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
    // 系统 Dynamic Type 变化：失效字体缓存/世代，按当前内容重测重推并保持滚动位。
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaMessageListViewController, _: UITraitCollection) in
      TiebaTypography.invalidateForSystemContentSizeCategoryChange()
      controller.handleTypographyDidChange()
    }
    // 设置页应用内字号变更（在屏即时生效；离屏返回由 viewWillAppear 补推）。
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
    TiebaMessagePageCache<TiebaMessageItem>.key(
      uid: uid,
      tab: category.rawValue
    )
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    if !items.isEmpty {
      TiebaMessageCaches.list.updateOffset(
        list.tableView.contentOffset.y,
        for: makeCacheKey(uid: itemsUID.isEmpty ? TiebaMessageCaches.currentUID() : itemsUID)
      )
    }
    if isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed {
      loadTask?.cancel()
      loadMoreTask?.cancel()
      loadTask = nil
      loadMoreTask = nil
      isLoading = false
      isLoadingMore = false
    }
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
    // 根屏容器从页内分段栏下缘开始（已在安全区/导航栏之下），顶部只留 Space.s；
    // 底部让位 = 安全区 + Space.m（与旧实现一致）。
    list.contentInsetTop = TiebaDesignSystem.Space.s
    list.contentInsetBottom = view.safeAreaInsets.bottom + TiebaDesignSystem.Space.m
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
    publish(fresh: false)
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

  /// 主题变化（含跟随系统时的实时切换）→ 重取语义色并重配可见行；保持滚动位。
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
    publish(fresh: false)
    restoreScrollOffsetIfNeeded(offsetBefore)
  }

  // MARK: - 外部驱动

  /// trackedScrollView 解析缓存：列表结构换人（骨架 → 列表）时旧实例离开窗口即失效。
  private weak var cachedTrackedScrollView: UIScrollView?
  func resolvedTrackedScrollView() -> UIScrollView? {
    if let cached = cachedTrackedScrollView, cached.window != nil { return cached }
    let resolved: UIScrollView = list.tableView
    cachedTrackedScrollView = resolved
    return resolved
  }

  /// 首次加载 / 段切回前台时补拉。
  func loadIfNeeded() {
    if items.isEmpty, !isLoading { load() }
  }

  /// 底栏重复点击 / tab 重按：回顶并刷新。
  func refreshFromReselect() {
    list.scrollToTop(animated: !TiebaReduceMotion.isEnabled)
    isUserRefresh = true
    reload()
  }

  /// 段切到前台：5 分钟陈旧判断。
  func handleBecameVisible() {
    guard !items.isEmpty else { return }
    // 正在进行首屏/刷新回源时不再按旧 lastLoadedAt 触发第二次 reload。
    if !isLoading, Date().timeIntervalSince(lastLoadedAt) > 300 {
      reload()
    }
  }

  /// 首次进入：有缓存先铺上（SWR），随后网络回源刷新；不显示骨架、不丢滚动位。
  private func seedFromCacheIfNeeded() {
    let uid = TiebaMessageCaches.currentUID()
    guard items.isEmpty,
      let entry = TiebaMessageCaches.list.entry(for: makeCacheKey(uid: uid))
    else { return }
    itemsUID = uid
    items = entry.items
    hasMore = entry.hasMore
    pn = entry.nextPage
    lastLoadedAt = entry.lastLoadedAt
    applyFilter()
    guard !visibleItems.isEmpty else { return }
    pendingOffsetRestore = entry.offsetY
    pendingOffsetRestoreBaseline = list.tableView.contentOffset.y
    list.footerState = hasMore ? .more : .none
    publish(fresh: true) { [weak self] in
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
    // 触摸/拖动窗口内不能抢滚动，但待恢复位也不能丢弃：保留到交互结束后重试。
    if list.isTouchInteractionActive {
      schedulePendingOffsetRestoreRetryIfNeeded()
      return
    }
    let baseline = pendingOffsetRestoreBaseline
    pendingOffsetRestore = nil
    pendingOffsetRestoreBaseline = nil
    pendingOffsetRestoreRetry?.cancel()
    pendingOffsetRestoreRetry = nil
    // 用户已经主动滚过列表：尊重当前滚动位，不再拉回缓存位置。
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
    TiebaMessageCaches.list.store(
      .init(
        items: items,
        hasMore: hasMore,
        nextPage: pn,
        cursor: 0,
        lastLoadedAt: lastLoadedAt,
        offsetY: list.tableView.contentOffset.y
      ),
      for: key
    )
  }

  // MARK: - 数据

  private func load() {
    guard !isLoading else {
      // 首屏在飞：只登记一次待补拉（多次刷新合并成一次），绝不在此时改游标。
      reloadRequested = true
      list.endRefreshing()
      return
    }
    // 未登录由容器整屏接管（列表不在层级里），这里只兜底不发请求。
    guard TiebaUserAPI.isLoggedIn else {
      reloadRequested = false
      list.endRefreshing()
      return
    }
    isLoading = true
    reloadRequested = false
    listGeneration &+= 1
    let generation = listGeneration
    loadMoreTask?.cancel()
    loadMoreTask = nil
    isLoadingMore = false
    loadMoreAwaitingLand = false
    let hadItems = !visibleItems.isEmpty
    if !hadItems { showState(.loading) } else {
      // 取消在途翻页后必须把页脚从 .loading 收回，否则首屏回源失败会永久卡在加载态。
      list.footerState = hasMore ? .more : .none
    }
    let target = 0
    let tab = category
    let requestUID = TiebaMessageCaches.currentUID()
    let requestKey = makeCacheKey(uid: requestUID)
    let userRefresh = isUserRefresh
    let offsetBefore = list.tableView.contentOffset.y
    loadTask = Task { @MainActor [weak self] in
      defer {
        if let self {
          if generation == self.listGeneration { self.isLoading = false }
          self.list.endRefreshing()
          if !Task.isCancelled, self.reloadRequested {
            self.reloadRequested = false
            self.load()
          } else if generation == self.listGeneration {
            self.isUserRefresh = false
          }
        }
      }
      do {
        let result = try await TiebaMessageAPI.list(tab: tab, pn: target)
        guard !Task.isCancelled, let self, generation == self.listGeneration,
          TiebaMessageCaches.currentUID() == requestUID
        else { return }
        let hadRows = !self.visibleItems.isEmpty
        self.items = result.items
        self.itemsUID = requestUID
        self.hasMore = result.hasMore
        self.pn = target + 1
        self.lastLoadedAt = Date()
        self.isLoadingMore = false
        self.applyFilter()
        // 已有内容时同页键重推，保持列表可见与滚动位；首次填充才换页键。
        self.publish(fresh: !hadRows) { [weak self] in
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
        if userRefresh { TiebaSceneHaptics.fire("toggle") }
      } catch {
        guard !Task.isCancelled, let self, generation == self.listGeneration,
          TiebaMessageCaches.currentUID() == requestUID
        else { return }
        if self.visibleItems.isEmpty {
          self.showState(.error(TiebaErrorCopy.message(for: error)))
        } else {
          // 已有缓存/旧内容：网络失败不打断阅读，确保列表可见（seed 发布可能被本次取消）。
          self.list.footerState = self.hasMore ? .more : .none
          self.publish(fresh: false)
          self.showList()
          TiebaStatusPill.shared.show(
            message: "加载失败：\(TiebaErrorCopy.message(for: error))", style: .error
          )
        }
      }
    }
  }

  private func reload() {
    // 只登记意图；代际推进与刷新状态在 load() 里（真正发请求时才做）。
    reloadRequested = true
    load()
  }

  private func loadMore() {
    guard hasMore, !isLoading, !isLoadingMore, pn > 0 else { return }
    isLoadingMore = true
    list.footerState = .loading
    let target = pn
    let tab = category
    let requestUID = TiebaMessageCaches.currentUID()
    let requestKey = makeCacheKey(uid: requestUID)
    let generation = listGeneration
    loadMoreTask?.cancel()
    loadMoreTask = Task { @MainActor [weak self] in
      do {
        let result = try await TiebaMessageAPI.list(tab: tab, pn: target)
        // 旧响应在首屏换代后才回来：整包丢弃，不改 pn、不 append。
        guard !Task.isCancelled else { return }
        guard let self, generation == self.listGeneration,
          TiebaMessageCaches.currentUID() == requestUID
        else { return }
        self.pn = target + 1
        // 翻页空页直接收口，避免 has_more 失真时触底反复请求下一页。
        self.hasMore = result.hasMore && !result.items.isEmpty
        self.items.append(contentsOf: result.items)
        self.applyFilter()
        self.loadMoreAwaitingLand = true
        self.publish(fresh: false)
        self.storeCache(for: requestKey)
      } catch {
        guard !Task.isCancelled, let self, generation == self.listGeneration,
          TiebaMessageCaches.currentUID() == requestUID
        else { return }
        self.isLoadingMore = false
        self.loadMoreAwaitingLand = false
        self.list.footerState = .retry
        TiebaStatusPill.shared.show(
          message: "加载失败：\(TiebaErrorCopy.message(for: error))", style: .error
        )
      }
    }
  }

  /// 屏蔽词/屏蔽用户过滤。
  ///
  /// [算法审查 40 §4.E] 判据收敛：直接用 TiebaPostBlockFilter —— 与帖子行测量（最热路径）、
  /// Explore 页同一张表、同一份实现。
  private func applyFilter() {
    let filter = TiebaPostBlockFilter.load()
    if filter.isEmpty, filter.users.isEmpty {
      visibleItems = items
      return
    }
    visibleItems = items.filter { item in
      if filter.isContentBlocked(item.content) || filter.isContentBlocked(item.threadTitle) {
        return false
      }
      if !item.fromUserId.isEmpty,
        filter.isUserBlocked(uid: item.fromUserId, name: item.fromUserName)
      {
        return false
      }
      return true
    }
  }

  // MARK: - 发布

  /// 同步把当前 visibleItems 提交给列表并强制布局一趟，再收尾翻页标记/待恢复滚动位。
  /// 同步 reload + layout 保证隐藏状态也已有真实行几何，后续 `showList` 原子交接
  /// 不会先露空白再等异步测量。
  private func publish(fresh: Bool, onLanded: (@MainActor () -> Void)? = nil) {
    _ = fresh
    list.reloadData()
    list.layoutIfNeeded()
    onLanded?()
    if loadMoreAwaitingLand {
      loadMoreAwaitingLand = false
      isLoadingMore = false
      list.footerState = hasMore ? .more : .none
    }
    restorePendingOffsetIfNeeded()
  }

  // MARK: - 行构建与点击

  private func makeCell(_ tableView: UITableView, _ indexPath: IndexPath) -> UITableViewCell {
    guard visibleItems.indices.contains(indexPath.row) else { return UITableViewCell() }
    let item = visibleItems[indexPath.row]
    let cell = tableView.dequeueReusableCell(
      withIdentifier: TiebaMessageNotificationCell.reuseIdentifier,
      for: indexPath
    )
    guard let notificationCell = cell as? TiebaMessageNotificationCell else { return cell }
    notificationCell.configure(
      item: item,
      category: category,
      isFirst: indexPath.row == 0,
      isLast: indexPath.row == visibleItems.count - 1,
      columnInset: list.columnInset
    )
    notificationCell.onUserTap = { [weak self] in self?.openUser(item) }
    notificationCell.onThreadTap = { [weak self] in self?.openThread(item) }
    return notificationCell
  }

  private func handleRowSelected(index: Int) {
    guard visibleItems.indices.contains(index) else { return }
    openThread(visibleItems[index])
  }

  private func openUser(_ item: TiebaMessageItem) {
    guard !item.fromUserId.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.user(uid: item.fromUserId))
  }

  private func openThread(_ item: TiebaMessageItem) {
    guard !item.threadId.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    // postId 空 = 只进主帖（原 ?postId= 查询串的类型化等价）。
    TiebaNavigator.shared.navigate(
      .thread(id: item.threadId, postId: item.postId.isEmpty ? nil : item.postId)
    )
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
      stateView.applyListState(
        .empty(
          image: "bell",
          title: category.emptyTitle,
          subtitle: category.emptyDescription,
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
