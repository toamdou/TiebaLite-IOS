// 我的收藏：登录引导 + 收藏信息流卡片列表 +
// 左滑「取消收藏」+ 撤销；封面缩略图用收藏时的本地快照（服务端 store_list 不带图）。
//
// 数据 TiebaProfileAPI.favorites / removeFavorite；行渲染 TiebaKindListContentView
// 的 feed 行。从收藏帖返回时核对已加载页和图片快照。
import UIKit

final class TiebaThreadStoreViewController: UIViewController, TiebaNativeScreen {
  var screenTitle: String? { "我的收藏" }
  private lazy var selectItem = UIBarButtonItem(
    title: "选择", style: .plain, target: self, action: #selector(selectFavorites))
  var screenRightBarItems: [UIBarButtonItem]? { items.isEmpty ? [] : [selectItem] }

  private let list = TiebaKindListContentView()
  private let stateView = UIContentUnavailableView(configuration: .loading())
  /// 首屏收藏骨架（与列表同构：顶部计数 + 连续信息流行）。
  private let skeletonView = TiebaThreadStoreSkeletonView()
  private let headerView = TiebaThreadStoreHeaderView()
  private let emptyHost = TiebaThreadStoreEmptyHostView()
  private let emptyView = TiebaProfileEmptyStateView()
  private let pill = TiebaPhotoBrowserPillView()
  private let undoBar = TiebaListUndoBar()
  private var headerCount = -1
  private var headerHasMore = false

  private var items: [TiebaTypedFeedItem] = []
  private var page = 1
  private var hasMore = false
  private var isLoading = false
  private var isLoadingMore = false
  /// 翻页数据到位后等列表真正 land 再收 footer（见 MessageList 同名字段）。
  private var loadMoreAwaitingLand = false
  private var loadSeq = 0
  private var reloadOnReturn = false
  private var landedKeys: [String?] = []
  private var layoutSize = CGSize.zero
  private var resizeAnchor: TiebaRecordAnchor?
  private var expandedIDs: Set<String> = []
  private var removed: (item: TiebaTypedFeedItem, index: Int)?
  private var pendingReload = false
  private var reloadTask: Task<Void, Never>?
  private var loadMoreTask: Task<Void, Never>?
  /// 取消收藏串行链：连续左滑多条时不取消前一条（否则前一条可能已发请求却被静默丢弃行）；
  /// 撤销时等待链尾，保证先完成取消再恢复。
  private var uncollectChain: Task<Void, Never>?
  private var uncollectGeneration = 0
  private var sessionGeneration = 0
  private var failedRemovals = 0
  private var undoTask: Task<Void, Never>?
  /// 头像补齐回调合并：N 个回调只触发一次重排 + 重推；新 reload 递增代际丢弃旧回调。
  private var avatarEpoch = 0
  private var coalescedAvatarWork: DispatchWorkItem?
  /// 行页发布（页键守卫 + 整页后台测量都收敛在 driver）。
  private lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "threadstore")
  private var contentSizeRegistration: UITraitChangeRegistration?
  /// 登录/切号/登出/冷启动快照回填：登录页是上推表单，关闭后无 viewWillAppear。
  private var sessionObserver: TiebaPreferenceObservation?
  /// 应用内字号偏好观察：设置页改字号返回前即时按新字体重测重推，保滚动位。
  private var typographyObserver: TiebaPreferenceObservation?
  private var observedSessionLoggedIn = false
  private var observedSessionUid = ""

  private static let swipeActions: [[String: Any]] = [[
    "action": "uncollect", "title": "取消收藏", "icon": "bookmark.slash",
    "destructive": true, "backgroundColor": "#FF3B30",
  ]]

  override func viewDidLoad() {
    super.viewDidLoad()
    NotificationCenter.default.addObserver(self, selector: #selector(detailFavoriteConfirmed(_:)),
      name: TiebaFavoriteChanges.confirmed, object: nil)
    view.backgroundColor = TiebaListAppearance.pageBackground
    applyPalette()
    list.collectionView.panGestureRecognizer.addTarget(self, action: #selector(recordPan(_:)))
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    list.swipeActions = Self.swipeActions
    list.reachEndThreshold = 0.3
    list.customHeaderView = headerView
    stateView.isHidden = true
    skeletonView.isHidden = true
    undoBar.isHidden = true
    emptyHost.isHidden = true
    undoBar.onUndo = { [weak self] in self?.undoRemoval() }
    undoBar.onExpiry = { [weak self] in self?.removed = nil }
    undoBar.onVisibilityChange = { [weak self] in
      guard let self else { return }
      self.view.bringSubviewToFront(self.undoBar)
      self.applyListInsets()
    }
    emptyView.configure(
      icon: "bookmark.fill",
      iconTint: TiebaMenuIcon.threadstore.descriptor.color.background,
      title: "还没有收藏内容",
      subtitle: "浏览帖子时点击收藏，内容会出现在这里",
      buttonTitle: "去逛动态",
      buttonImage: "square.grid.2x2",
      buttonStyle: .primary
    ) {
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.selectTab(1)
    }
    emptyHost.addSubview(emptyView)
    NSLayoutConstraint.activate([
      emptyView.leadingAnchor.constraint(equalTo: emptyHost.leadingAnchor),
      emptyView.trailingAnchor.constraint(equalTo: emptyHost.trailingAnchor),
      emptyView.topAnchor.constraint(equalTo: emptyHost.topAnchor),
      emptyView.bottomAnchor.constraint(equalTo: emptyHost.bottomAnchor),
    ])
    for subview in [list, stateView, skeletonView, emptyHost, pill, undoBar] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    let undoFullWidth = undoBar.widthAnchor.constraint(equalTo: view.safeAreaLayoutGuide.widthAnchor, constant: -24)
    undoFullWidth.priority = .defaultHigh
    NSLayoutConstraint.activate([
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: view.topAnchor),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
      skeletonView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      skeletonView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      skeletonView.topAnchor.constraint(equalTo: view.topAnchor),
      skeletonView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      emptyHost.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      emptyHost.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      emptyHost.topAnchor.constraint(equalTo: view.topAnchor),
      emptyHost.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      pill.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
      pill.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.floatingMaxWidth),
      // 撤销条：手机 = 屏宽 − 24（351pt，左右各 12）；iPad 由浮动上限收窄，
      // 否则"已取消收藏 / 撤销"会被摊到屏宽两端。
      undoBar.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
      undoBar.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
      undoBar.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.floatingMaxWidth),
      undoBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
      undoFullWidth,
    ])
    // Dynamic Type：收藏行高/字体按字号档重测重推，保留当前滚动位置。
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaThreadStoreViewController, _: UITraitCollection) in
      controller.handleContentSizeChange()
    }
    typographyObserver = TiebaPreferenceChange.observe(keys: [
      "hideMedia", "imageLoadType", "imageGridLayout", "cardContentFlush", "timestampStyle", TiebaListAppearance.key,
      TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey,
      TiebaTypography.followsBodyKey, TiebaTypography.legacyScaleKey,
    ]) { [weak self] in
      self?.handleTypographyPreferenceChange()
    }
    observedSessionLoggedIn = !TiebaBackgroundSnapshot.shared.bduss.isEmpty
    observedSessionUid = TiebaBackgroundSnapshot.shared.uid
    let sessionToken = NotificationCenter.default.addObserver(
      forName: TiebaSession.didChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        let loggedIn = !TiebaBackgroundSnapshot.shared.bduss.isEmpty
        let uid = TiebaBackgroundSnapshot.shared.uid
        guard loggedIn != self.observedSessionLoggedIn || uid != self.observedSessionUid else {
          return
        }
        self.observedSessionLoggedIn = loggedIn
        self.observedSessionUid = uid
        self.handleSessionChange()
      }
    }
    sessionObserver = TiebaPreferenceObservation(observer: sessionToken)
    NotificationCenter.default.addObserver(self, selector: #selector(invalidated(_:)),
      name: TiebaUnavailableThreads.changed, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(dateChanged),
      name: UIApplication.significantTimeChangeNotification, object: nil)
    reload()
  }

  private var blockVersion = TiebaBlockStore.changeVersion

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    guard blockVersion != TiebaBlockStore.changeVersion else { return }
    blockVersion = TiebaBlockStore.changeVersion
    guard !items.isEmpty else { return }
    list.collectionView.alpha = 0
    list.collectionView.accessibilityElementsHidden = true
    items = decorate(items)
    publish(fresh: true)
  }

  private var scrollGeneration = 0

  @objc private func recordPan(_ gesture: UIPanGestureRecognizer) {
    guard gesture.state == .began else { return }
    scrollGeneration += 1
    resizeAnchor = nil
  }

  @objc private func dateChanged() {
    if !items.isEmpty { publish(fresh: false) }
  }

  @objc private func detailFavoriteConfirmed(_ note: Notification) {
    if let id = note.object as? String, removed?.item.threadId == id {
      removed = nil
      undoBar.hide()
    }
    if viewIfLoaded?.window == nil { reloadOnReturn = true }
    else { reload() }
  }

  @objc private func invalidated(_ note: Notification) {
    guard let id = note.object as? String else { return }
    if removed?.item.threadId == id {
      removed = nil
      undoBar.hide()
    }
    guard items.contains(where: { $0.threadId == id && !$0.isDeleted }) else { return }
    if presentedViewController is TiebaRecordSelectionNavigationController {
      presentedViewController?.dismiss(animated: false)
    }
    list.collectionView.alpha = 0
    list.collectionView.accessibilityElementsHidden = true
    items = decorate(items)
    publish(fresh: true)
  }

  /// 会话变化：作废旧账号的在途请求/行与撤销条，再按新会话重拉（未登录给登录态）。
  private func handleSessionChange() {
    sessionGeneration += 1
    reloadOnReturn = false
    landedKeys = []
    resizeAnchor = nil
    expandedIDs.removeAll()
    list.isHidden = true
    list.scrollToTop(animated: false)
    loadMoreAwaitingLand = false
    list.footerState = .none
    failedRemovals = 0
    if let selection = presentedViewController as? UINavigationController,
      selection.viewControllers.first is TiebaProfileSelectionController {
      selection.dismiss(animated: false)
    }
    reloadTask?.cancel()
    reloadTask = nil
    loadMoreTask?.cancel()
    loadMoreTask = nil
    uncollectGeneration += 1
    uncollectChain?.cancel()
    uncollectChain = nil
    undoTask?.cancel()
    undoTask = nil
    avatarEpoch += 1
    coalescedAvatarWork?.cancel()
    coalescedAvatarWork = nil
    isLoading = false
    isLoadingMore = false
    pendingReload = false
    items = []
    page = 1
    hasMore = false
    removed = nil
    undoBar.hide()
    driver.discardPendingPublish()
    syncHeaderCount()
    refreshEmptyHost()
    reload()
  }

  private func handleContentSizeChange() {
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    republishForTypographyChange()
  }

  /// 应用内字号偏好变化：Typography.reload 已在偏好写盘路径完成，直接重测重推。
  private func handleTypographyPreferenceChange() {
    if !items.isEmpty { items = decorate(items) }
    republishForTypographyChange()
  }

  private func republishForTypographyChange() {
    guard isViewLoaded else { return }
    headerView.applyTypography()
    undoBar.applyTypography()
    emptyView.applyTheme()
    list.refreshHeaderForContentSizeChange()
    applyListInsets()
    guard !items.isEmpty || !list.isHidden else { return }
    applyPalette()
    list.refreshVisibleRowsSurface()
    publish(fresh: true)
  }

  isolated deinit {
    reloadTask?.cancel()
    loadMoreTask?.cancel()
    uncollectChain?.cancel()
    undoTask?.cancel()
    coalescedAvatarWork?.cancel()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard reloadOnReturn else { return }
    reloadOnReturn = false
    reload()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed {
      reloadTask?.cancel()
      reloadTask = nil
      loadMoreTask?.cancel()
      loadMoreTask = nil
      uncollectGeneration += 1
      uncollectChain?.cancel()
      uncollectChain = nil
      undoTask?.cancel()
      undoTask = nil
      avatarEpoch += 1
      coalescedAvatarWork?.cancel()
      coalescedAvatarWork = nil
      pendingReload = false
      driver.cancelPendingPublish()
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyListInsets()
    // 行宽契约 = 列表宽 − 2×horizontalInset（内缩含内容列居中留白）。
    let height = list.bounds.height - list.contentInsetTop - view.safeAreaInsets.bottom
    let width = list.bounds.width - list.horizontalInset * 2
    let size = CGSize(width: TiebaLayout.quantize(width), height: height.rounded())
    if size != layoutSize, width > 0, height > 0 {
      layoutSize = size
      resizeAnchor = TiebaRecordAnchor.capture(list, keys: landedKeys)
    }
    driver.updateWidth(width, readingHeight: height)
  }

  /// 撤销条可见时把它占的高度补进列表底部内白，保证最后一行仍能滚到条上方。
  /// 高度按实际字号/换行测量，AX 大字号下撤销条变高时内白同步增长。
  private func applyListInsets() {
    let top = view.safeAreaInsets.top + 8
    let undoHeight = undoBar.isHidden ? 0 : undoBar.requiredHeight(
      forWidth: min(max(view.safeAreaLayoutGuide.layoutFrame.width - 24, 0), TiebaLayout.floatingMaxWidth)
    )
    let bottomExtra: CGFloat = TiebaDesignSystem.Space.l + (undoBar.isHidden ? 0 : undoHeight + 16)
    let bottom = view.safeAreaInsets.bottom + bottomExtra
    list.contentInsetTop = top
    list.contentInsetBottom = bottom
    let indicatorInsets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
    if list.collectionView.verticalScrollIndicatorInsets != indicatorInsets {
      list.collectionView.verticalScrollIndicatorInsets = indicatorInsets
    }
  }

  // MARK: - 数据

  private func reload() {
    avatarEpoch += 1
    coalescedAvatarWork?.cancel()
    coalescedAvatarWork = nil
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      // 退出登录/未登录：作废在途请求与旧代际，防止旧账号回包晚到把登录态顶回列表。
      loadSeq += 1
      reloadTask?.cancel()
      reloadTask = nil
      loadMoreTask?.cancel()
      loadMoreTask = nil
      uncollectGeneration += 1
      uncollectChain?.cancel()
      uncollectChain = nil
      undoTask?.cancel()
      undoTask = nil
      isLoading = false
      isLoadingMore = false
      pendingReload = false
      items = []
      removed = nil
      undoBar.hide()
      driver.discardPendingPublish()
      list.endRefreshing()
      syncHeaderCount()
      refreshEmptyHost()
      showLoginState()
      return
    }
    guard !isLoading, uncollectChain == nil, undoTask == nil else {
      // 在途首屏/刷新期间又来一次刷新（如下拉/返回本页）：登记补拉，结束后重拉最新数据。
      pendingReload = true
      list.endRefreshing()
      return
    }
    isLoading = true
    pendingReload = false
    loadSeq += 1
    let seq = loadSeq
    let hadItems = !items.isEmpty
    if !hadItems { showState(.loading) }
    let loadedPages = page
    reloadTask?.cancel()
    loadMoreTask?.cancel()
    loadMoreTask = nil
    isLoadingMore = false
    loadMoreAwaitingLand = false
    if list.footerState == .loading { list.footerState = hasMore ? .more : .none }
    reloadTask = Task { @MainActor [weak self] in
      defer {
        // 仅当前代际收尾：旧请求被登出/重载取消后不得清掉新请求的 loading/刷新态。
        if let self, !Task.isCancelled, seq == self.loadSeq {
          self.isLoading = false
          self.list.endRefreshing()
          self.reloadTask = nil
          if self.pendingReload {
            self.pendingReload = false
            self.reload()
          }
        }
      }
      do {
        // 返回时保留完整已加载范围。中途失败不以部分结果覆盖旧页。
        await TiebaUnavailableThreads.prepare()
        try Task.checkCancellation()
        var result = try await TiebaProfileAPI.favorites(page: 1)
        guard !Task.isCancelled, self?.loadSeq == seq else { return }
        self?.recordDeletions(result.items)
        var fetched = 1
        while fetched < loadedPages, result.hasMore, !result.items.isEmpty {
          try Task.checkCancellation()
          let next = try await TiebaProfileAPI.favorites(page: fetched + 1)
          guard !Task.isCancelled, self?.loadSeq == seq else { return }
          self?.recordDeletions(next.items)
          fetched += 1
          result.items.append(contentsOf: next.items)
          result.hasMore = next.hasMore && !next.items.isEmpty
        }
        let imageMap = await TiebaVisitHistoryStore.favoriteImagesMapAsync()
        guard !Task.isCancelled, let self, seq == self.loadSeq else { return }
        var seen = Set<String>()
        self.items = self.decorate(result.items.filter { seen.insert($0.threadId).inserted }, images: imageMap)
        if let removed = self.removed, self.items.contains(where: { $0.threadId == removed.item.threadId }) {
          self.removed = nil
          self.undoBar.hide()
        }
        self.page = fetched
        self.hasMore = result.hasMore && !self.items.isEmpty
        self.list.footerState = self.hasMore ? .more : .none
        // 新页真正落到列表后再让位（避免旧账号/旧页残留行先露出来），随后保留滚动位。
        self.publish(fresh: !hadItems || self.driver.pageKey.isEmpty)
        self.ensureAvatars()
      } catch {
        guard !Task.isCancelled, let self, seq == self.loadSeq else { return }
        if self.items.isEmpty {
          self.showState(.error(TiebaErrorCopy.message(for: error)))
        } else {
          // 刷新会取消在途翻页并复位 isLoadingMore，失败时必须把 .loading 页脚收回。
          self.list.footerState = self.hasMore ? .more : .none
          self.pill.showResult(success: false, text: "刷新失败")
        }
      }
    }
  }

  private func loadMore() {
    guard hasMore, !isLoading, !isLoadingMore, uncollectChain == nil, undoTask == nil else { return }
    isLoadingMore = true
    list.footerState = .loading
    // 分页不碰 loadSeq（不让自己的结果被别人判丢），但**落地时必须校验**：reload 在飞时
    // 它会自增 loadSeq，这里再把旧数据集的第 N+1 页 append 进新 rows，就是同一帖两行、
    // 页序错乱，而且此后每次 loadMore 都在脏集合上继续翻（R17-6）。
    let seq = loadSeq
    loadMoreTask?.cancel()
    loadMoreTask = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let target = self.page + 1
        let result = try await TiebaProfileAPI.favorites(page: target)
        // reload 在这段 await 期间完成过 → 这一页属于旧数据集，丢掉（reload 已复位页脚）。
        guard !Task.isCancelled, seq == self.loadSeq else { return }
        self.page = target
        // 翻页空页直接收口，避免服务端 has_more 失真时触底循环请求。
        self.hasMore = result.hasMore && !result.items.isEmpty
        self.recordDeletions(result.items)
        var seen = Set(self.items.map(\.threadId))
        let additions = result.items.filter { seen.insert($0.threadId).inserted }
        self.items.append(contentsOf: self.decorate(additions))
        self.loadMoreAwaitingLand = true
        // 分页同页键重推（换页键会整页重测）。
        self.publish(fresh: false)
        self.ensureAvatars()
      } catch {
        guard !Task.isCancelled, seq == self.loadSeq else { return }
        self.isLoadingMore = false
        self.loadMoreAwaitingLand = false
        self.list.footerState = .retry
        self.pill.showResult(success: false, text: "加载失败")
      }
    }
  }

  private func recordDeletions(_ rows: [TiebaTypedFeedItem]) {
    for row in rows where row.isDeleted { TiebaUnavailableThreads.mark(row.threadId) }
  }

  private func blocked(_ item: TiebaTypedFeedItem) -> Bool {
    let filter = TiebaPostBlockFilter.load()
    return filter.isUserBlocked(uid: item.authorId, name: item.authorName) || filter.isContentBlocked(item.title)
  }

  private func unavailable(_ item: TiebaTypedFeedItem) -> Bool {
    item.isDeleted || TiebaUnavailableThreads.contains(item.threadId) || blocked(item)
  }

  /// 行补充：本地图片快照（服务端不带图）+ 吧头像（全站统一缓存）。
  private func decorate(
    _ source: [TiebaTypedFeedItem],
    images: [String: [String]]? = nil
  ) -> [TiebaTypedFeedItem] {
    let imageMap = images ?? TiebaVisitHistoryStore.favoriteImagesMap()
    let disabled = TiebaPreferenceSnapshot.string("imageLoadType") == "all_no"
    let hidden = TiebaPreferenceSnapshot.bool("hideMedia", default: false)
    return source.map { item in
      if item.isDeleted || TiebaUnavailableThreads.contains(item.threadId) {
        return TiebaTypedFeedItem(
          id: item.id, threadId: item.threadId, isDeleted: true,
          title: "帖子已失效", abstractText: "点按取消收藏", authorName: "我的收藏", createTime: item.createTime)
      }
      var next = item
      if blocked(item) {
        next.mediaList = []
        return next
      }
      if next.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        next.title = "帖子 \(item.threadId)"
      }
      let urls = imageMap[item.threadId] ?? []
      next.abstractText = disabled && !hidden && !urls.isEmpty ? "\(urls.count) 张图片" : ""
      next.mediaList = (disabled || hidden ? [] : urls).compactMap { raw in
        let src = TiebaViewModelMapper.toHttpsImgUrl(
          raw.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard !src.isEmpty else { return nil }
        return TiebaTypedFeedMedia(src: src, originSrc: src)
      }
      if let key = TiebaForumAvatarCache.key(forumId: item.forumId, forumName: item.forumName) {
        next.forumAvatar = TiebaForumAvatarCache.shared.cached(key: key)
      }
      return next
    }
  }

  private func ensureAvatars() {
    let seq = loadSeq
    let epoch = avatarEpoch
    let pending = TiebaForumAvatarCache.entries(
      from: items.filter { !unavailable($0) }.map { (forumId: $0.forumId, forumName: $0.forumName) }
    )
    guard !pending.isEmpty else { return }
    TiebaForumAvatarCache.shared.ensure(entries: pending) { [weak self] in
      guard let self, !self.items.isEmpty,
        self.loadSeq == seq, self.avatarEpoch == epoch
      else { return }
      self.scheduleCoalescedAvatarRepublish()
    }
  }

  /// 头像补齐回调可能短时间连续到达 N 个：debounce 合并成一次 decorate + 同页重推，
  /// 避免每个回调都整页重算/重测。
  private func scheduleCoalescedAvatarRepublish() {
    coalescedAvatarWork?.cancel()
    let seq = loadSeq
    let epoch = avatarEpoch
    let work = DispatchWorkItem { [weak self] in
      guard let self, !self.items.isEmpty,
        self.loadSeq == seq, self.avatarEpoch == epoch
      else { return }
      self.coalescedAvatarWork = nil
      self.items = self.decorate(self.items)
      self.publish(fresh: false)
    }
    coalescedAvatarWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
  }

  // MARK: - 强类型发布

  private func publish(fresh: Bool) {
    let anchor = TiebaRecordAnchor.capture(list, keys: landedKeys)
    let scroll = scrollGeneration
    var completed = false
    syncHeaderCount()
    driver.publishTypedRows(fresh: fresh || driver.pageKey.isEmpty, onLanded: { [weak self] in
      guard let self, self.observedSessionLoggedIn else { return }
      let resize = self.resizeAnchor
      self.resizeAnchor = nil
      guard !completed else {
        resize?.restore(self.list, keys: self.landedKeys)
        return
      }
      completed = true
      self.landedKeys = self.items.map { $0.threadId }
      self.list.collectionView.alpha = 1
      self.list.collectionView.accessibilityElementsHidden = false
      if self.list.isHidden {
        self.commitPresentation(listVisible: true, stateVisible: false, skeletonVisible: false)
      }
      if scroll == self.scrollGeneration { anchor?.restore(self.list, keys: self.landedKeys) }
      self.refreshEmptyHost()
      if self.loadMoreAwaitingLand {
        self.loadMoreAwaitingLand = false
        self.isLoadingMore = false
        self.list.footerState = self.hasMore ? .more : .none
      }
    }) { [weak self] () -> [TiebaTypedKindRow] in
      guard let self else { return [] }
      // 空收藏由带页面上下文的空态层承担（真实「去逛动态」按钮 + 列表仍支持下拉刷新）。
      if items.isEmpty { return [] }
      let options = TiebaTypedFeedRowOptions.current(
        closeMenuOptions: [],
        imageContextMenu: true,
        cardContextMenu: false,
        hideActions: true
      )
      return items.map { item in
        var display = item
        if !item.isDeleted, self.blocked(item) {
          display = TiebaTypedFeedItem(id: item.id, threadId: item.threadId, isDeleted: true,
            title: "帖子已屏蔽", abstractText: "点按取消收藏", authorName: "我的收藏")
        }
        var rowOptions = options
        rowOptions.imageContextMenu = !display.isDeleted
        rowOptions.readingHeight = Double(min(360, max(1, self.layoutSize.height)))
        let date = tiebaRecordTime("收藏", milliseconds: item.createTime)
        display.abstractText = [display.abstractText, date].filter { !$0.isEmpty }.joined(separator: " · ")
        // 通用 feed 会把 create / last 读作发帖 / 回复，收藏时间只显示一次。
        display.createTime = 0
        display.lastTime = 0
        return .feed(TiebaTypedFeedRowInput(
          item: display, options: rowOptions, expanded: self.expandedIDs.contains(item.threadId), flushContent: true
        ))
      }
    }
  }

  /// 顶部真实已加载数量（不编造总数）；仅在数量/是否有下一页变化时刷新页头。
  private func syncHeaderCount() {
    guard isViewLoaded else { return }
    let count = items.count
    guard count != headerCount || hasMore != headerHasMore else { return }
    let visibilityChanged = (headerCount > 0) != (count > 0)
    headerCount = count
    if visibilityChanged { (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome() }
    headerHasMore = hasMore
    headerView.configure(count: count, hasMore: hasMore)
    if list.customHeaderView != nil {
      list.refreshHeaderForContentSizeChange()
    }
  }

  /// 空收藏保持页面上下文（页头计数 + 列表占据屏幕，支持下拉刷新），空态层只在
  /// 非列表展示（登录/错误/骨架）时隐藏；触摸除按钮外穿透给底层列表用于下拉。
  private func refreshEmptyHost() {
    guard isViewLoaded else { return }
    emptyHost.isHidden = list.isHidden || !items.isEmpty
  }

  // MARK: - 状态

  private enum State {
    case loading
    case error(String)
  }

  /// 同拍提交 列表 / 状态块 / 骨架 的显隐：先展示并布局 incoming，再在同一事务隐藏
  /// outgoing，避免骨架→列表/错误态出现空白帧或跳动（无 alpha 动画，RM 下亦静态）。
  private func commitPresentation(
    listVisible: Bool,
    stateVisible: Bool,
    skeletonVisible: Bool
  ) {
    UIView.performWithoutAnimation {
      if listVisible {
        list.isHidden = false
        view.layoutIfNeeded()
        stateView.isHidden = true
        skeletonView.isHidden = true
      } else {
        stateView.isHidden = !stateVisible
        skeletonView.isHidden = !skeletonVisible
        view.layoutIfNeeded()
        list.isHidden = true
      }
      refreshEmptyHost()
    }
  }

  private func showState(_ state: State) {
    switch state {
    case .loading:
      // 首次加载且无收藏：骨架（原 loading && items.length === 0 分支）
      stateView.configuration = UIContentUnavailableConfiguration.loading()
      commitPresentation(listVisible: false, stateVisible: false, skeletonVisible: true)
    case .error(let message):
      stateView.showError(message) { [weak self] in self?.reload() }
      commitPresentation(listVisible: false, stateVisible: true, skeletonVisible: false)
    }
  }

  /// 列表色板跟导航壳主题（自定义主题的强调色与底栏一致；其余为默认语义色）。
  /// 主题变化（含跟随系统时的实时切换）→ 重取主题重刷自绘色（页面底色/列表色板/页头）。
  func screenThemeDidChange() {
    applyPalette()
    // 容器表面按当前外观档/主题重刷（卡片档分组底 / 扁平档整页底）。
    list.refreshVisibleRowsSurface()
    if !items.isEmpty { publish(fresh: driver.pageKey.isEmpty) }
  }

  private func applyPalette() {
    list.palette = TiebaChromePalette.listPalette()
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    headerView.applyTheme()
    emptyView.applyTheme()
    undoBar.applyTheme()
  }

  private func showLoginState() {
    stateView.showEmpty(
      image: "person.crop.circle.badge.questionmark",
      text: "需要登录",
      secondaryText: "登录后才能查看收藏的帖子",
      buttonTitle: "登录百度账号",
      buttonImage: "person.crop.circle.badge.checkmark",
      onButton: {
        TiebaNavigator.shared.navigate(.login)
      }
    )
    commitPresentation(listVisible: false, stateVisible: true, skeletonVisible: false)
  }

  // MARK: - 事件

  private func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, _, _), .swipeAction(let index, _), .mediaAction(let index, _, _, _, _):
      guard landedKeys.indices.contains(index), items.indices.contains(index),
        landedKeys[index] == items[index].threadId else { return }
    default: break
    }
    switch event {
    case .refreshRequested:
      TiebaSceneHaptics.fire("press")
      reload()
    case .reachEnd, .footerTap:
      loadMore()
    case .rowTap(let index, let region, _):
      guard items.indices.contains(index) else { return }
      let item = items[index]
      if unavailable(item) {
        let viewer = TiebaBackgroundSnapshot.shared.uid
        TiebaDestructiveConfirm.present(
          title: "取消收藏", message: "要移除这条收藏吗？", confirmTitle: "移除", from: self
        ) { [weak self] in
          guard let self, viewer == TiebaBackgroundSnapshot.shared.uid,
            let current = self.items.first(where: { $0.threadId == item.threadId && self.unavailable($0) })
          else { return }
          self.uncollect(current)
        }
      } else if region == "showMore" {
        expandedIDs.toggle(item.threadId)
        publish(fresh: false)
      } else if region == "chip", !item.forumName.isEmpty {
        TiebaNavigator.shared.navigate(.forum(name: item.forumName))
      } else if region == "quote", item.originThread?.isDeleted != true, let quoteId = item.originThread?.threadId, !quoteId.isEmpty {
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.navigate(.thread(id: quoteId))
      } else {
        openThread(item)
      }
    case .swipeAction(let index, let action):
      guard action == "uncollect", items.indices.contains(index) else { return }
      uncollect(items[index])
    case .mediaAction(let index, _, let action, let url, let originURL):
      handleMediaAction(index: index, action: action, url: url, originURL: originURL)
    default:
      break
    }
  }

  /// 行内图片长按菜单（保存照片 / 分享照片）：url 优先 originURL（空串按缺省，
  /// 与旧 payload 判读同）。
  private func handleMediaAction(index: Int, action: String, url: String?, originURL: String?) {
    let source = (originURL.flatMap { $0.isEmpty ? nil : $0 }) ?? url ?? ""
    guard !source.isEmpty else { return }
    guard items.indices.contains(index), !unavailable(items[index]) else { return }
    guard items[index].mediaList.contains(where: {
      $0.src == source || $0.originSrc == source || $0.smallSrc == source
    }) else { return }
    let forumName = items[index].forumName
    switch action {
    case "save-image":
      TiebaFeedImageActions.save(url: source, forumName: forumName, presenter: self)
    case "share-image":
      TiebaFeedImageActions.share(
        url: source, forumName: forumName, presenter: self,
        sourceRect: list.collectionView.recordShareAnchor(index: index, in: view)
      )
    default:
      break
    }
  }

  private func openThread(_ item: TiebaTypedFeedItem) {
    guard !item.threadId.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    reloadOnReturn = true
    TiebaNavigator.shared.navigate(.thread(id: item.threadId, fromFavorites: true))
  }

  // MARK: - 取消收藏 / 撤销

  @objc private func selectFavorites() {
    let snapshot = items.filter { !$0.threadId.isEmpty }
    let viewer = TiebaBackgroundSnapshot.shared.uid
    guard !snapshot.isEmpty else { return }
    let rows = snapshot.map { item in
      let date = tiebaRecordTime("收藏", milliseconds: item.createTime)
      if unavailable(item) { return TiebaProfileSelectionController.Row(title: item.isDeleted ? "帖子已失效" : "帖子已屏蔽", subtitle: "可取消收藏 · " + date) }
      return TiebaProfileSelectionController.Row(
        title: item.title.isEmpty ? item.threadId : item.title,
        subtitle: [item.forumName, item.authorName, date].filter { !$0.isEmpty }.joined(separator: " · "))
    }
    let selection = TiebaProfileSelectionController(rows: rows, actionTitle: "取消收藏") { [weak self] indices in
      guard let self, viewer == TiebaBackgroundSnapshot.shared.uid, TiebaUserAPI.isLoggedIn else { return }
      let ids = Set(indices.map { snapshot[$0].threadId })
      let selected = self.items.filter { ids.contains($0.threadId) }
      guard !selected.isEmpty, self.canRemove else { return }
      self.removed = nil
      self.undoBar.hide()
      for item in selected.reversed() { self.uncollect(item, batch: true) }
      self.publish(fresh: false)
    }
    present(TiebaRecordSelectionNavigationController(rootViewController: selection), animated: true)
  }

  private var canRemove: Bool {
    guard !isLoading, !isLoadingMore, undoTask == nil else {
      pill.showResult(success: false, text: "正在更新收藏，请稍后再试")
      return false
    }
    return TiebaUserAPI.isLoggedIn
  }

  private func finishWrites() {
    guard uncollectChain == nil, undoTask == nil else { return }
    if failedRemovals > 0 {
      let count = failedRemovals
      failedRemovals = 0
      presentWriteError("\(count) 条收藏未能确认取消，已保留在列表中。下拉刷新可核对结果。")
    }
    if pendingReload { reload() }
  }

  private func presentWriteError(_ message: String, retry: (() -> Void)? = nil) {
    guard viewIfLoaded?.window != nil else { return }
    TiebaSceneHaptics.fire("action-fail")
    guard presentedViewController == nil else {
      UIAccessibility.post(notification: .announcement, argument: message)
      return
    }
    let alert = UIAlertController(title: "收藏更新未完成", message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "好", style: .cancel))
    if let retry {
      alert.addAction(UIAlertAction(title: "重试恢复", style: .default) { _ in retry() })
    }
    alert.addAction(UIAlertAction(title: "刷新列表", style: .default) { [weak self] _ in self?.reload() })
    present(alert, animated: true)
  }

  private func uncollect(_ item: TiebaTypedFeedItem, batch: Bool = false) {
    let tid = item.threadId
    guard !tid.isEmpty, canRemove, let index = items.firstIndex(where: { $0.threadId == tid }) else { return }
    guard TiebaFavoriteChanges.begin(tid, selected: false) else { return }
    let epoch = TiebaSession.currentSessionEpoch
    let successor = items.dropFirst(index + 1).first?.threadId
    removed = nil
    undoBar.hide()
    items.removeAll { $0.threadId == tid }
    // 同页键更新：diffable 局部移除该行，不整页 reload / 不丢滚动位。
    if !batch {
      publish(fresh: false)
    }
    uncollectGeneration += 1
    let generation = uncollectGeneration
    let session = sessionGeneration
    let viewer = TiebaBackgroundSnapshot.shared.uid
    let previous = uncollectChain
    uncollectChain = Task { @MainActor [weak self] in
      defer {
        if let self, self.uncollectGeneration == generation {
          self.uncollectChain = nil
          self.finishWrites()
        }
      }
      var confirmed = false
      defer {
        if epoch == TiebaSession.currentSessionEpoch {
          TiebaFavoriteChanges.finish(tid, selected: !confirmed, success: confirmed)
        }
      }
      // 连续取消收藏按滑动顺序串行发送。
      if let previous { await previous.value }
      guard !Task.isCancelled, viewer == TiebaBackgroundSnapshot.shared.uid, self?.sessionGeneration == session else { return }
      do {
        guard epoch == TiebaSession.currentSessionEpoch else { return }
        try await TiebaProfileAPI.removeFavorite(tid: tid)
        confirmed = true
        guard !Task.isCancelled, viewer == TiebaBackgroundSnapshot.shared.uid, let self, self.sessionGeneration == session else { return }
        TiebaVisitHistoryStore.removeFavoriteImages(tid: tid)
        guard generation == self.uncollectGeneration, self.viewIfLoaded?.window != nil else { return }
        if self.failedRemovals == 0 { TiebaSceneHaptics.fire("action-success") }
        if !batch, !self.unavailable(item) {
          self.removed = (item, index)
          self.undoBar.show(text: "已取消收藏")
        } else if self.failedRemovals == 0 {
          UIAccessibility.post(notification: .announcement, argument: "已取消收藏")
        }
      } catch {
        guard !Task.isCancelled, let self, viewer == TiebaBackgroundSnapshot.shared.uid else { return }
        guard self.sessionGeneration == session else { return }
        self.failedRemovals += 1
        guard !self.items.contains(where: { $0.threadId == tid }) else { return }
        let target = self.items.firstIndex { $0.threadId == successor } ?? min(index, self.items.count)
        self.items.insert(self.decorate([item])[0], at: target)
        self.publish(fresh: self.driver.pageKey.isEmpty)
      }
    }
  }

  override var keyCommands: [UIKeyCommand]? {
    guard removed != nil, presentedViewController == nil else { return super.keyCommands }
    return [UIKeyCommand(input: "z", modifierFlags: .command, action: #selector(undoRemoval))]
  }

  @objc private func undoRemoval() {
    guard let pending = removed, undoTask == nil, TiebaUserAPI.isLoggedIn else { return }
    let tid = pending.item.threadId
    guard !tid.isEmpty, !unavailable(pending.item) else {
      removed = nil
      undoBar.hide()
      return
    }
    guard TiebaFavoriteChanges.begin(tid, selected: true) else { return }
    let epoch = TiebaSession.currentSessionEpoch
    // 撤销优先于早一步发出的读请求，写入结束后再核对列表。
    if isLoading || isLoadingMore {
      loadSeq += 1
      reloadTask?.cancel()
      reloadTask = nil
      loadMoreTask?.cancel()
      loadMoreTask = nil
      isLoading = false
      isLoadingMore = false
      loadMoreAwaitingLand = false
      list.endRefreshing()
      list.footerState = hasMore ? .more : .none
      pendingReload = true
    }
    removed = nil
    undoBar.hide()
    if !items.contains(where: { $0.threadId == tid }) {
      let target = min(max(pending.index, 0), items.count)
      items.insert(pending.item, at: target)
      if list.isHidden { commitPresentation(listVisible: true, stateVisible: false, skeletonVisible: false) }
      publish(fresh: false)
    }
    let viewer = TiebaBackgroundSnapshot.shared.uid
    let session = sessionGeneration
    let postId = pending.item.firstPostId
    let safePostId = postId == tid ? "" : postId
    undoTask = Task { @MainActor [weak self] in
      var confirmed = false
      defer {
        if epoch == TiebaSession.currentSessionEpoch {
          TiebaFavoriteChanges.finish(tid, selected: confirmed, success: confirmed)
        }
      }
      defer {
        if let self, self.sessionGeneration == session {
          self.undoTask = nil
          self.finishWrites()
        }
      }
      guard !Task.isCancelled, viewer == TiebaBackgroundSnapshot.shared.uid, self?.sessionGeneration == session else { return }
      do {
        var pid = safePostId
        if pid.isEmpty || pid == "0" {
          pid = await TiebaThreadActionAPI.resolveThreadFirstPostId(threadId: tid) ?? ""
        }
        guard !Task.isCancelled, epoch == TiebaSession.currentSessionEpoch,
          viewer == TiebaBackgroundSnapshot.shared.uid else { return }
        guard !pid.isEmpty, pid != tid, pid != "0" else { throw TiebaForumAPIError.invalidResponse }
        try await TiebaThreadActionAPI.setStore(threadId: tid, firstPostId: pid, store: true)
        confirmed = true
        guard !Task.isCancelled, viewer == TiebaBackgroundSnapshot.shared.uid, self?.sessionGeneration == session else { return }
        // 取消收藏落定时本地图片快照已被删；恢复收藏成功后补回快照，
        // 否则返回收藏页列表封面会缺失（收藏页封面依赖本地快照）。
        guard !TiebaUnavailableThreads.contains(tid) else { return }
        let images = pending.item.mediaList
          .map { $0.src.isEmpty ? $0.originSrc : $0.src }
          .filter { !$0.isEmpty }
        TiebaVisitHistoryStore.saveFavoriteImages(tid: tid, images: Array(images))
        if self?.viewIfLoaded?.window != nil {
          UIAccessibility.post(notification: .announcement, argument: "已恢复收藏")
          TiebaSceneHaptics.fire("action-success")
        }
      } catch {
        guard !Task.isCancelled, let self, viewer == TiebaBackgroundSnapshot.shared.uid, self.sessionGeneration == session else { return }
        // 恢复失败：本地乐观插回的收藏要撤回，避免列表显示已收藏但服务端实际未收藏。
        if self.items.contains(where: { $0.threadId == tid }) {
          self.items.removeAll { $0.threadId == tid }
          self.publish(fresh: false)
        }
        let detail = TiebaErrorCopy.message(for: error)
        self.presentWriteError("未能确认恢复收藏。\(detail)") { [weak self] in
          guard let self, self.sessionGeneration == session, viewer == TiebaBackgroundSnapshot.shared.uid,
            !self.items.contains(where: { $0.threadId == tid }) else { return }
          self.removed = pending
          self.undoRemoval()
        }
      }
    }
  }
}

final class TiebaRecordSelectionNavigationController: UINavigationController {
  override var keyCommands: [UIKeyCommand]? {
    [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancelSelection))]
  }

  @objc private func cancelSelection() {
    guard presentedViewController == nil else { return }
    dismiss(animated: true)
  }

  override func accessibilityPerformEscape() -> Bool {
    guard presentedViewController == nil else { return false }
    cancelSelection()
    return true
  }
}

extension UICollectionView {
  func recordShareAnchor(index: Int, in host: UIView) -> CGRect {
    let safe = host.safeAreaLayoutGuide.layoutFrame
    if let cell = cellForItem(at: IndexPath(item: index, section: 0)) {
      let visible = cell.convert(cell.bounds, to: host).intersection(safe)
      if !visible.isEmpty { return visible }
    }
    return CGRect(x: safe.midX, y: safe.midY, width: 1, height: 1)
  }
}

// MARK: - 撤销条

/// 底部撤销条（原位插回入口；6 秒后自动收起，避免死状态常驻）。
final class TiebaListUndoBar: UIView {
  var onUndo: (() -> Void)?
  var onExpiry: (() -> Void)?
  var onVisibilityChange: (() -> Void)?
  private let label = UILabel()
  private let button = UIButton(type: .system)
  private let stack = UIStackView()
  private var stackTopConstraint: NSLayoutConstraint?
  private var stackBottomConstraint: NSLayoutConstraint?
  private var traitRegistration: UITraitChangeRegistration?
  private var autoHideWork: DispatchWorkItem?

  override init(frame: CGRect) {
    super.init(frame: frame)
    layer.cornerRadius = TiebaDesignSystem.Radius.card
    layer.cornerCurve = .continuous
    clipsToBounds = true
    applyTheme()
    label.text = "已取消收藏"
    label.textColor = .label
    label.numberOfLines = 0
    label.adjustsFontForContentSizeCategory = true
    button.setTitle("撤销", for: .normal)
    button.isPointerInteractionEnabled = true
    button.setContentCompressionResistancePriority(.required, for: .horizontal)
    button.titleLabel?.adjustsFontForContentSizeCategory = true
    button.accessibilityLabel = "撤销取消收藏"
    button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    button.addTarget(self, action: #selector(handleUndo), for: .touchUpInside)
    applyFonts()
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (bar: TiebaListUndoBar, traits: UITraitCollection) in
      bar.applyFonts()
      bar.applyStackPadding()
      bar.applyTheme()
      _ = traits
      bar.onVisibilityChange?()
    }
    stack.axis = .horizontal
    stack.alignment = .center
    stack.distribution = .equalSpacing
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(label)
    stack.addArrangedSubview(button)
    addSubview(stack)
    let top = stack.topAnchor.constraint(equalTo: topAnchor, constant: 0)
    let bottom = stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: 0)
    stackTopConstraint = top
    stackBottomConstraint = bottom
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      top,
      bottom,
    ])
    applyStackPadding()
  }

  /// 默认字号下按钮 44pt 已撑满 44pt 条高（视觉不变）；AX 档给上下各 8pt 呼吸，
  /// 多行文案不会贴住玻璃胶囊圆角/边缘。
  private func applyStackPadding() {
    let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    stack.axis = large ? .vertical : .horizontal
    stack.spacing = large ? 0 : 8
    let padding: CGFloat = large ? 8 : 0
    stackTopConstraint?.constant = padding
    stackBottomConstraint?.constant = -padding
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  isolated deinit {
    autoHideWork?.cancel()
  }

  /// 当前宽度下的实际条高（含内边距）；宿主据此下发布局内白。
  func requiredHeight(forWidth width: CGFloat) -> CGFloat {
    guard width > 1 else { return 44 }
    let target = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
    let size = systemLayoutSizeFitting(
      target,
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    )
    return ceil(size.height)
  }

  func applyTypography() {
    applyFonts()
    applyStackPadding()
  }

  func applyTheme() {
    let theme = TiebaChromeTheme.current
    TiebaDesignSystem.Surface.applyCard(to: self, theme: theme)
    layer.borderWidth = max(
      TiebaDesignSystem.Surface.borderWidth(
        displayScale: traitCollection.displayScale > 0 ? traitCollection.displayScale : 3),
      0.5)
    layer.borderColor = theme.cardBorder.resolvedColor(with: traitCollection).cgColor
    label.textColor = theme.labelColor
    let tint = TiebaChromeTheme.accessibleForeground(
      from: theme.tint, on: theme.surface(.primary))
    button.setTitleColor(tint, for: .normal)
    button.tintColor = tint
  }

  private func applyFonts() {
    let font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    label.font = font
    button.titleLabel?.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.action, weight: .semibold)
  }

  func show(text: String, actionLabel: String = "撤销取消收藏") {
    button.accessibilityLabel = actionLabel
    label.text = text
    isHidden = false
    onVisibilityChange?()
    if !text.isEmpty {
      UIAccessibility.post(notification: .announcement, argument: "\(text)，可撤销")
    }
    autoHideWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.autoHideWork = nil
      self.hide()
      self.onExpiry?()
    }
    autoHideWork = work
    let extended = UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
    DispatchQueue.main.asyncAfter(deadline: .now() + (extended ? 30 : 6), execute: work)
  }

  @objc func hide() {
    autoHideWork?.cancel()
    autoHideWork = nil
    guard !isHidden else { return }
    isHidden = true
    onVisibilityChange?()
  }

  @objc private func handleUndo() {
    onUndo?()
  }


}

// MARK: - 顶部收藏数量页头（只显示已加载数量，不编造总数）

final class TiebaThreadStoreHeaderView: UIView, TiebaKindListHeaderView {
  var onAction: ((TiebaKindListHeaderAction, [String: Any]) -> Void)?

  private let label = UILabel()
  private let contentGuide = UILayoutGuide()
  private var heightCache: (width: CGFloat, category: UIContentSizeCategory, height: CGFloat)?
  private var traitRegistration: UITraitChangeRegistration?
  private var palette: TiebaSimpleRowPalette = .default

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isOpaque = false
    insetsLayoutMarginsFromSafeArea = false
    label.translatesAutoresizingMaskIntoConstraints = false
    label.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .medium)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = TiebaSelectionTone.secondaryText
    label.numberOfLines = 0
    label.lineBreakMode = .byWordWrapping
    label.accessibilityTraits = .header
    let bookmark = UIImageView(image: UIImage(systemName: "bookmark.fill"))
    bookmark.translatesAutoresizingMaskIntoConstraints = false
    bookmark.tintColor = TiebaMenuIcon.threadstore.descriptor.color.background
    bookmark.contentMode = .scaleAspectFit
    bookmark.isAccessibilityElement = false
    addSubview(bookmark)
    addSubview(label)
    addLayoutGuide(contentGuide)
    NSLayoutConstraint.activate([
      contentGuide.centerXAnchor.constraint(equalTo: centerXAnchor),
      contentGuide.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - TiebaDesignSystem.Space.m * 2),
      contentGuide.leadingAnchor.constraint(
        greaterThanOrEqualTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      contentGuide.trailingAnchor.constraint(
        lessThanOrEqualTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),

      bookmark.leadingAnchor.constraint(equalTo: contentGuide.leadingAnchor),
      bookmark.centerYAnchor.constraint(equalTo: label.centerYAnchor),
      bookmark.widthAnchor.constraint(equalToConstant: 16),
      bookmark.heightAnchor.constraint(equalToConstant: 16),
      label.leadingAnchor.constraint(equalTo: bookmark.trailingAnchor, constant: 6),
      label.trailingAnchor.constraint(lessThanOrEqualTo: contentGuide.trailingAnchor),
      label.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.s),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
    ])
    let fillWidth = contentGuide.widthAnchor.constraint(
      equalTo: widthAnchor, constant: -TiebaDesignSystem.Space.m * 2)
    fillWidth.priority = UILayoutPriority(999)
    fillWidth.isActive = true
    traitRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (view: TiebaThreadStoreHeaderView, _: UITraitCollection) in
      view.heightCache = nil
      view.setNeedsLayout()
    }
    configure(count: 0, hasMore: false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(count: Int, hasMore: Bool) {
    let text = hasMore ? "已加载 \(count) 条收藏" : "共 \(count) 条收藏"
    label.text = text
    label.accessibilityLabel = text
    heightCache = nil
  }

  func applyPalette(_ palette: TiebaSimpleRowPalette) {
    self.palette = palette
    label.textColor = palette.base.textSecondary
  }

  func applyTheme() {
    label.textColor = palette.base.textSecondary
  }

  /// 应用内字号偏好变化：重取字阶并清高度缓存（列表下次问高度会重测）。
  func applyTypography() {
    label.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .medium)
    heightCache = nil
    setNeedsLayout()
  }

  private static func contentWidth(for width: CGFloat) -> CGFloat {
    max(min(width - TiebaDesignSystem.Space.m * 2, TiebaLayout.maxContentWidth - TiebaDesignSystem.Space.m * 2), 1)
  }

  func headerHeight(forWidth width: CGFloat) -> CGFloat {
    let category = traitCollection.preferredContentSizeCategory
    if let cache = heightCache, cache.width == width, cache.category == category {
      return cache.height
    }
    label.preferredMaxLayoutWidth = max(Self.contentWidth(for: width) - 22, 1)
    let target = CGSize(width: max(width, 1), height: UIView.layoutFittingCompressedSize.height)
    let size = systemLayoutSizeFitting(
      target,
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    )
    let height = ceil(size.height)
    heightCache = (width, category, height)
    return height
  }
}

// MARK: - 空态层（除按钮外触摸穿透给底层列表，保留下拉刷新）

final class TiebaThreadStoreEmptyHostView: UIView {
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard let hit = super.hitTest(point, with: event) else { return nil }
    var current: UIView? = hit
    while let view = current {
      if view is UIControl { return hit }
      current = view.superview
    }
    return nil
  }
}

// MARK: - 收藏骨架（顶部计数 + 连续信息流行，与真实列表同几何）

final class TiebaThreadStoreSkeletonView: TiebaProfileSkeletonContainerView {
  private let contentGuide = UILayoutGuide()

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = true
    addLayoutGuide(contentGuide)
    let stack = UIStackView()
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = TiebaDesignSystem.Space.ms
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      contentGuide.centerXAnchor.constraint(equalTo: safeAreaLayoutGuide.centerXAnchor),
      contentGuide.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - TiebaDesignSystem.Space.m * 2),
      contentGuide.leadingAnchor.constraint(
        greaterThanOrEqualTo: safeAreaLayoutGuide.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      contentGuide.trailingAnchor.constraint(
        lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      stack.topAnchor.constraint(
        equalTo: safeAreaLayoutGuide.topAnchor, constant: TiebaDesignSystem.Space.s),
      stack.leadingAnchor.constraint(equalTo: contentGuide.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: contentGuide.trailingAnchor),

    ])
    let fillWidth = contentGuide.widthAnchor.constraint(
      equalTo: safeAreaLayoutGuide.widthAnchor, constant: -TiebaDesignSystem.Space.m * 2)
    fillWidth.priority = UILayoutPriority(999)
    fillWidth.isActive = true

    // 顶部计数占位
    let headerBar = makeBar(height: 12)
    let headerHolder = UIView()
    headerHolder.translatesAutoresizingMaskIntoConstraints = false
    headerHolder.addSubview(headerBar)
    NSLayoutConstraint.activate([
      headerBar.leadingAnchor.constraint(equalTo: headerHolder.leadingAnchor),
      headerBar.topAnchor.constraint(equalTo: headerHolder.topAnchor),
      headerBar.bottomAnchor.constraint(equalTo: headerHolder.bottomAnchor),
      headerBar.widthAnchor.constraint(equalToConstant: 104),
    ])
    stack.addArrangedSubview(headerHolder)
    stack.setCustomSpacing(TiebaDesignSystem.Space.xs, after: headerHolder)

    for index in 0..<3 {
      stack.addArrangedSubview(makeFeedCardSkeleton(withMedia: index == 0))
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func makeFeedCardSkeleton(withMedia: Bool) -> UIView {
    let card = TiebaProfileCardView(surface: .primary)
    let stack = UIStackView()
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = TiebaDesignSystem.Space.s
    stack.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(
        equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      stack.trailingAnchor.constraint(
        equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      stack.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),
      stack.bottomAnchor.constraint(
        equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
    ])
    let avatar = makeBone(radius: 16)
    NSLayoutConstraint.activate([
      avatar.widthAnchor.constraint(equalToConstant: 32),
      avatar.heightAnchor.constraint(equalToConstant: 32),
    ])
    let author = makeBar(height: 14)
    author.widthAnchor.constraint(equalToConstant: 96).isActive = true
    let time = makeBar(height: 10)
    time.widthAnchor.constraint(equalToConstant: 52).isActive = true
    let authorStack = UIStackView(arrangedSubviews: [author, time])
    authorStack.axis = .vertical
    authorStack.alignment = .leading
    authorStack.spacing = TiebaDesignSystem.Space.xs
    let header = UIStackView(arrangedSubviews: [avatar, authorStack])
    header.axis = .horizontal
    header.alignment = .center
    header.spacing = TiebaDesignSystem.Space.s
    stack.addArrangedSubview(header)

    let title = makeBar(height: 17)
    stack.addArrangedSubview(title)
    let line1 = makeBar(height: 13)
    stack.addArrangedSubview(line1)
    let line2 = makeBar(height: 13)
    let line2Holder = UIView()
    line2Holder.translatesAutoresizingMaskIntoConstraints = false
    line2Holder.addSubview(line2)
    NSLayoutConstraint.activate([
      line2.leadingAnchor.constraint(equalTo: line2Holder.leadingAnchor),
      line2.topAnchor.constraint(equalTo: line2Holder.topAnchor),
      line2.bottomAnchor.constraint(equalTo: line2Holder.bottomAnchor),
      line2.widthAnchor.constraint(equalTo: line2Holder.widthAnchor, multiplier: 0.62),
    ])
    stack.addArrangedSubview(line2Holder)
    if withMedia {
      let media = makeBar(height: 132, radius: TiebaDesignSystem.Radius.media)
      stack.addArrangedSubview(media)
    }
    let footer = makeBar(height: 12)
    let footerHolder = UIView()
    footerHolder.translatesAutoresizingMaskIntoConstraints = false
    footerHolder.addSubview(footer)
    NSLayoutConstraint.activate([
      footer.leadingAnchor.constraint(equalTo: footerHolder.leadingAnchor),
      footer.topAnchor.constraint(equalTo: footerHolder.topAnchor),
      footer.bottomAnchor.constraint(equalTo: footerHolder.bottomAnchor),
      footer.widthAnchor.constraint(equalToConstant: 140),
    ])
    stack.addArrangedSubview(footerHolder)
    return card
  }
}
