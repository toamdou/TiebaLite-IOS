// 消息 tab 的单页列表（旧实现）：
// 数据 TiebaMessageAPI（replyme/atme/agreeme），行 = TiebaSimpleRows 的 message
// 变体（与旧 MessageRow 同字号/色板），列表 = TiebaKindListContentView。
import UIKit

final class TiebaMessageListViewController: UIViewController {
  let category: TiebaMessageTab

  private let list = TiebaKindListContentView()
  private let stateView = TiebaStateContentView()

  private var items: [TiebaMessageItem] = []
  /// 当前 items 归属的登录 UID：切号重建页面时旧页面的滚动位必须写回旧账号缓存键。
  private var itemsUID = ""
  private var visibleItems: [TiebaMessageItem] = []
  private var pn = 0
  private var hasMore = true
  private var isLoading = false
  private var isLoadingMore = false
  /// 翻页数据已落地但列表后台测量尚未完成：footer 与 isLoadingMore 保持到真正 land，
  /// 避免 spinner 先消失（甚至先显示“没有更多了”）再冒出新行。
  private var loadMoreAwaitingLand = false
  private var isUserRefresh = false
  /// B2：首屏在飞时收到的 reload（下拉刷新/tab 重按/陈旧补拉）合并成一次补拉，
  /// 由在飞首屏收尾后重入；旧实现在 `reload()` 里先无条件 `pn = 0`，而 `load()`
  /// 又因 `isLoading` 早退，于是「加载中下拉刷新」把游标永久改坏（且回滚不回来）。
  private var reloadRequested = false
  /// B2：首屏代际。翻页请求捕获发起时代际，首屏重置/刷新后旧代结果整包丢弃，
  /// 避免旧响应拼到新首屏后面、并把下一页号从 0 推进成 1（与 B3 同一套代际守卫）。
  private var listGeneration = 0
  private var lastLoadedAt = Date.distantPast
  private var loadTask: Task<Void, Never>?
  private var loadMoreTask: Task<Void, Never>?
  /// 缓存首屏的待恢复滚动位：seed 发布可能被紧随其后的网络发布取消，
  /// 因此不挂在单次 onLanded 上，而由任意一次成功落地消费。
  private var pendingOffsetRestore: CGFloat?
  /// 行页发布（页键守卫 + 整页后台测量都收敛在 driver）。
  private lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "msg-\(category.rawValue)")

  private var palette: TiebaSimpleRowPalette = .default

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
    applyPalette()
    list.isHidden = true
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    stateView.isHidden = true
    stateView.isDark = TiebaChromeTheme.current.dark
    // 首屏骨架：通用列表行（旧实现同款：row 变体、8 行）
    stateView.skeletonVariant = .row
    stateView.skeletonInsets = UIEdgeInsets(top: 8, left: 16, bottom: 24, right: 16)
    // 评审 H9：消息行是 radius 20 的卡片，必须与同页骨架（上面 left/right 16）及全 App 卡片内缩口径一致。
    // 改前症状：行字典不传 marginH、这里也没设 horizontalInset ⇒ 卡片 x=0、宽=整屏，20pt 圆角被屏幕两缘切成
    // 楔形缺口；加载完成瞬间头像列从 x=16 跳到 12、卡片由内缩变满幅（全 App 唯一满幅贴边的卡列表）。
    // 改后行为：左右各内缩 16，与骨架无缝衔接；行宽契约（updateWidth 里的 −2×horizontalInset）随之生效。
    list.horizontalInset = 16
    stateView.onButtonPress = { [weak self] _ in self?.reload() }
    for subview in [list, stateView] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    NSLayoutConstraint.activate([
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: view.topAnchor),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
    ])
    seedFromCacheIfNeeded()
    load()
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
        list.collectionView.contentOffset.y,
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
    // 行宽契约 = 列表宽 − 2×horizontalInset（内缩含内容列居中留白）。
    driver.updateWidth(list.bounds.width - list.horizontalInset * 2)
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyInsets()
  }

  private func applyInsets() {
    // 宿主容器全屏出血：视图从屏幕顶开始，顶部让位 = 系统安全区 + 6；
    // 安全区变化时 viewSafeAreaInsetsDidChange 会重算，不会叠两遍。
    list.contentInsetTop = view.safeAreaInsets.top + 6
    list.contentInsetBottom = view.safeAreaInsets.bottom + 16
    // 列表用 contentInsetAdjustmentBehavior = .never：滚动条内白需与内容内白同步，
    // 否则滚动条压在导航栏 / Home Indicator 区域。
    let indicatorInsets = UIEdgeInsets(
      top: list.contentInsetTop, left: 0, bottom: list.contentInsetBottom, right: 0
    )
    if list.collectionView.verticalScrollIndicatorInsets != indicatorInsets {
      list.collectionView.verticalScrollIndicatorInsets = indicatorInsets
    }
    // stateView 已贴在安全区内：骨架顶部只留 8pt（与列表 contentInsetTop +6 对齐）。
    stateView.skeletonInsets = UIEdgeInsets(top: 8, left: 16, bottom: 24, right: 16)
  }

  /// 主题变化（含跟随系统时的实时切换）→ 重取主题重刷自绘色（页面底色/列表色板/页头）。
  func screenThemeDidChange() {
    applyPalette()
    // 扁平档容器不透明底色是初始化时按旧页面底色烘焙的；自定义主题（暗夜蓝/纯黑）切换
    // 必须重刷容器与在屏行表面，否则列表仍停在旧底色（纯黑档露出旧暗夜蓝）。
    list.refreshVisibleRowsSurface()
    stateView.isDark = TiebaChromeTheme.current.dark
    // 行字典里的颜色（卡片底 / @赞图标等）是发布期按当时档解析成 hex 烘进去的，内容指纹
    // 含这些 hex：只重刷列表色板不重推，行内会停在旧档（白卡贴深色页）。同页键重推一次
    // 即可（fresh: false：指纹变化自动作废旧模型，滚动位置不跳）。
    guard !visibleItems.isEmpty else { return }
    publish(fresh: driver.pageKey.isEmpty) { [weak self] in
      self?.showList()
    }
  }

  private func applyPalette() {
    palette = TiebaChromePalette.listPalette()
    list.palette = palette
  }

  // MARK: - 外部驱动

  /// trackedScrollView 的解析缓存：primaryScrollView 是无早退的全树 DFS，而消息
  /// 根屏每次布局趟都会来问（见 TiebaNotificationsViewController）。列表结构换人
  /// （骨架 → 列表、reload 换容器）时旧实例离开窗口即失效，其余布局趟零遍历。
  private weak var cachedTrackedScrollView: UIScrollView?
  func resolvedTrackedScrollView() -> UIScrollView? {
    if let cached = cachedTrackedScrollView, cached.window != nil { return cached }
    let resolved = list.primaryScrollView()
    cachedTrackedScrollView = resolved
    return resolved
  }

  /// 首次加载 / 段切回前台时补拉。
  func loadIfNeeded() {
    if items.isEmpty, !isLoading { load() }
  }

  /// 底栏重复点击 / tab 重按：回顶并刷新（旧实现"重按刷新信号"的语义）。
  func refreshFromReselect() {
    list.scrollToTop(animated: !TiebaReduceMotion.isEnabled)
    isUserRefresh = true
    reload()
  }

  /// 段切到前台：5 分钟陈旧判断 + 页度量被整页 LRU 挤出时重推（原
  /// ensurePageAlive；挤出后不重推会整列表退回兜底行高）。
  func handleBecameVisible() {
    guard !items.isEmpty else { return }
    // 正在进行首屏/刷新回源时不再按旧 lastLoadedAt 触发第二次 reload
    // （否则在途加载落定后会立刻排一次重复请求）。
    if !isLoading, Date().timeIntervalSince(lastLoadedAt) > 300 {
      reload()
      return
    }
    republishIfEvicted()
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
    list.footerState = hasMore ? .more : .none
    publish(fresh: true) { [weak self] in
      self?.showList()
    }
  }

  private func restorePendingOffsetIfNeeded() {
    guard let offset = pendingOffsetRestore else { return }
    pendingOffsetRestore = nil
    guard offset > 0, !list.isTouchInteractionActive else { return }
    list.layoutIfNeeded()
    list.withoutScrollCallbacks {
      list.collectionView.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
    }
  }

  private func storeCache(for key: String) {
    TiebaMessageCaches.list.store(
      .init(
        items: items,
        hasMore: hasMore,
        nextPage: pn,
        cursor: 0,
        lastLoadedAt: lastLoadedAt,
        offsetY: list.collectionView.contentOffset.y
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
    let offsetBefore = list.collectionView.contentOffset.y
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
        self.publish(fresh: !hadRows || self.driver.pageKey.isEmpty) { [weak self] in
          guard let self, hadRows, offsetBefore > 0,
            abs(self.list.collectionView.contentOffset.y - offsetBefore) < 1
          else { return }
          self.list.withoutScrollCallbacks {
            self.list.collectionView.setContentOffset(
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
          self.publish(fresh: self.driver.pageKey.isEmpty)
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
        // 旧响应在首屏换代后才回来：整包丢弃，不改 pn、不 append（否则旧数据会被
        // 拼到新首屏后面，下一页号也会错位）。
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
        // 分页同页键重推：换页键会整页重测（旧行的度量缓存全白做）。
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

  /// 屏蔽词/屏蔽用户过滤（旧实现的过滤判据）。
  ///
  /// [算法审查 40 §4.E] 判据收敛：本页原来自己实现了一份「白名单放行 / 黑名单屏蔽 + 屏蔽用户」，
  /// 现在直接用 TiebaPostBlockFilter —— 与帖子行测量（最热路径）、Explore 页同一张表、同一份实现；
  /// 字面量词合成一条交替正则也由它统一负责（[算法审查 40] 的 27.8× 就在那一处）。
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

  private func publish(fresh: Bool, onLanded: (@MainActor () -> Void)? = nil) {
    driver.publishTypedRows(
      fresh: fresh,
      onLanded: { [weak self] in
        guard let self else { return }
        onLanded?()
        if self.loadMoreAwaitingLand {
          self.loadMoreAwaitingLand = false
          self.isLoadingMore = false
          self.list.footerState = self.hasMore ? .more : .none
        }
        self.restorePendingOffsetIfNeeded()
      },
      makeRows: { [weak self] () -> [TiebaTypedKindRow] in
        guard let self else { return [] }
        let colors = TiebaMessageAPI.rowColors(tab: self.category, palette: self.palette)
        return self.visibleItems.map {
          .simple(TiebaMessageAPI.typedRow(for: $0, colors: colors))
        }
      }
    )
  }

  /// 页度量被 LRU 挤出（liveRowCount 小于行数）时整页重测（同页键，保滚动位）。
  private func republishIfEvicted() {
    guard !driver.pageKey.isEmpty, !visibleItems.isEmpty, list.bounds.width > 0 else { return }
    let live = TiebaKindRowPages.shared.liveRowCount(
      pageKey: driver.pageKey,
      // 宽度口径 = 行宽契约（与 driver 推页同一式；内缩含内容列居中留白）。
      containerWidth: TiebaLayout.quantize(list.bounds.width - list.horizontalInset * 2)
    )
    guard live < visibleItems.count else { return }
    publish(fresh: false)
  }

  // MARK: - 状态

  private enum State {
    case loading
    case empty
    case error(String)
  }

  private func showState(_ state: State) {
    driver.discardPendingPublish()
    switch state {
    case .loading:
      stateView.applyListState(.loading)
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
    stateView.isHidden = false
    list.isHidden = true
  }

  private func showList() {
    // 数据到手 ≠ 行能画：整页测量在后台跑，提前让位就是状态视图先消失、正文空白。
    list.revealWhenReady { [weak self] in
      self?.stateView.isHidden = true
      self?.list.isHidden = false
    }
  }

  // MARK: - 事件

  private func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, let region, _):
      handleRowTap(index: index, region: region)
    case .reachEnd, .footerTap:
      loadMore()
    case .refreshRequested:
      isUserRefresh = true
      reload()
    default:
      break
    }
  }

  private func handleRowTap(index: Int, region: String) {
    guard visibleItems.indices.contains(index) else { return }
    let item = visibleItems[index]
    if region == "avatar" {
      guard !item.fromUserId.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.user(uid: item.fromUserId))
      return
    }
    guard !item.threadId.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    // postId 空 = 只进主帖（原 ?postId= 查询串的类型化等价）。
    TiebaNavigator.shared.navigate(
      .thread(id: item.threadId, postId: item.postId.isEmpty ? nil : item.postId)
    )
  }
}
