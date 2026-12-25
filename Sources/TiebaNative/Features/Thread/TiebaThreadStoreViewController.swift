// 我的收藏（旧实现）：登录引导 + 收藏信息流卡片列表 +
// 左滑「取消收藏」+ 撤销；封面缩略图用收藏时的本地快照（服务端 store_list 不带图）。
//
// 数据 TiebaProfileAPI.favorites / removeFavorite；行渲染 TiebaKindListContentView
// 的 feed 行（与吧页/历史同款卡片）。每次出现的刷新 = 重拉列表 + 重读图片快照。
import UIKit

final class TiebaThreadStoreViewController: UIViewController, TiebaNativeScreen {
  var screenTitle: String? { "我的收藏" }

  private let list = TiebaKindListContentView()
  private let stateView = UIContentUnavailableView(configuration: .loading())
  /// 首屏收藏骨架（旧实现同款：thread 变体、6 行）
  private let skeletonView = TiebaSkeletonList(variant: .thread, count: 6)
  private let pill = TiebaPhotoBrowserPillView()
  private let undoBar = TiebaThreadStoreUndoBar()

  private var items: [TiebaTypedFeedItem] = []
  private var page = 1
  private var hasMore = false
  private var isLoading = false
  private var isLoadingMore = false
  /// 翻页数据到位后等列表真正 land 再收 footer（见 MessageList 同名字段）。
  private var loadMoreAwaitingLand = false
  private var loadSeq = 0
  private var appeared = false
  private var removed: (item: TiebaTypedFeedItem, index: Int)?
  private var pendingReload = false
  private var reloadTask: Task<Void, Never>?
  private var loadMoreTask: Task<Void, Never>?
  /// 取消收藏串行链：连续左滑多条时不取消前一条（否则前一条可能已发请求却被静默丢弃行）；
  /// 撤销时等待链尾，保证先完成取消再恢复。
  private var uncollectChain: Task<Void, Never>?
  private var uncollectGeneration = 0
  private var undoTask: Task<Void, Never>?
  /// 头像补齐回调合并：N 个回调只触发一次重排 + 重推；新 reload 递增代际丢弃旧回调。
  private var avatarEpoch = 0
  private var coalescedAvatarWork: DispatchWorkItem?
  /// 行页发布（页键守卫 + 整页后台测量都收敛在 driver）。
  private lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "threadstore")
  private var contentSizeRegistration: UITraitChangeRegistration?
  /// 登录/切号/登出/冷启动快照回填：登录页是上推表单，关闭后无 viewWillAppear。
  private var sessionObserver: TiebaPreferenceObservation?
  private var observedSessionLoggedIn = false
  private var observedSessionUid = ""

  private static let swipeActions: [[String: Any]] = [[
    "action": "uncollect", "title": "取消收藏", "icon": "star.slash",
    "destructive": true, "backgroundColor": "#FF3B30",
  ]]

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaChromeTheme.current.background
    applyPalette()
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    list.swipeActions = Self.swipeActions
    list.reachEndThreshold = 0.3
    stateView.isHidden = true
    skeletonView.isHidden = true
    undoBar.isHidden = true
    undoBar.onUndo = { [weak self] in self?.undoRemoval() }
    undoBar.onVisibilityChange = { [weak self] in self?.applyListInsets() }
    for subview in [list, stateView, skeletonView, pill, undoBar] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    let undoFullWidth = undoBar.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -24)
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
      pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      pill.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
      pill.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.floatingMaxWidth),
      // 撤销条：手机 = 屏宽 − 24（351pt，左右各 12）；iPad 由浮动上限收窄，
      // 否则"已取消收藏 / 撤销"会被摊到屏宽两端。
      undoBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      undoBar.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 12),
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
    reload()
  }

  /// 会话变化：作废旧账号的在途请求/行与撤销条，再按新会话重拉（未登录给登录态）。
  private func handleSessionChange() {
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
    driver.cancelPendingPublish()
    reload()
  }

  private func handleContentSizeChange() {
    guard isViewLoaded, !items.isEmpty || !list.isHidden else { return }
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    let collectionView = list.collectionView
    let offsetY = collectionView.contentOffset.y
    publish(fresh: true, onLanded: { [weak self] in
      guard let self else { return }
      let scrollView = self.list.collectionView
      scrollView.layoutIfNeeded()
      let minY = -scrollView.adjustedContentInset.top
      let maxY = max(
        minY,
        scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
      )
      let targetY = min(max(offsetY, minY), maxY)
      self.list.withoutScrollCallbacks {
        scrollView.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
      }
    })
  }

  isolated deinit {
    reloadTask?.cancel()
    loadMoreTask?.cancel()
    uncollectChain?.cancel()
    undoTask?.cancel()
    coalescedAvatarWork?.cancel()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    // 从帖子页取消收藏/重新收藏后返回本页：每次出现重拉（首次由 viewDidLoad 负责）。
    if appeared { reload() }
    appeared = true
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
    driver.updateWidth(list.bounds.width - list.horizontalInset * 2)
  }

  /// 撤销条可见时把它占的高度补进列表底部内白，保证最后一行仍能滚到条上方。
  /// 高度按实际字号/换行测量，AX 大字号下撤销条变高时内白同步增长。
  private func applyListInsets() {
    let top = view.safeAreaInsets.top + 8
    let undoHeight = undoBar.isHidden ? 0 : undoBar.requiredHeight(
      forWidth: min(max(view.bounds.width - 24, 0), TiebaLayout.floatingMaxWidth)
    )
    let bottomExtra: CGFloat = 24 + max(52, undoHeight + 8)
    let bottom = view.safeAreaInsets.bottom + bottomExtra
    list.contentInsetTop = top
    list.contentInsetBottom = bottom
    let indicatorInsets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
    if list.collectionView.verticalScrollIndicatorInsets != indicatorInsets {
      list.collectionView.verticalScrollIndicatorInsets = indicatorInsets
    }
    // 骨架与首行同起点（原 skeletonWrap paddingTop Spacing.sm）
    skeletonView.contentInsets = UIEdgeInsets(top: top, left: 0, bottom: 24, right: 0)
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
      driver.cancelPendingPublish()
      list.endRefreshing()
      showLoginState()
      return
    }
    guard !isLoading else {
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
    let offsetBefore = list.collectionView.contentOffset.y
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
        let result = try await TiebaProfileAPI.favorites(page: 1)
        let imageMap = await TiebaVisitHistoryStore.favoriteImagesMapAsync()
        guard !Task.isCancelled, let self, seq == self.loadSeq else { return }
        self.items = self.decorate(result.items, images: imageMap)
        self.page = 1
        self.hasMore = result.hasMore
        self.list.footerState = self.hasMore ? .more : .none
        // 新页真正落到列表后再让位（避免旧账号/旧页残留行先露出来），随后保留滚动位。
        self.publish(fresh: !hadItems || self.driver.pageKey.isEmpty) { [weak self] in
          guard let self else { return }
          self.list.revealWhenReady {
            self.stateView.isHidden = true
            self.skeletonView.isHidden = true
            self.list.isHidden = false
          }
          guard hadItems, offsetBefore > 0 else { return }
          let scrollView = self.list.collectionView
          scrollView.layoutIfNeeded()
          let minY = -scrollView.adjustedContentInset.top
          let maxY = max(
            minY,
            scrollView.contentSize.height - scrollView.bounds.height
              + scrollView.adjustedContentInset.bottom
          )
          let targetY = min(max(offsetBefore, minY), maxY)
          guard abs(scrollView.contentOffset.y - targetY) > 0.5 else { return }
          self.list.withoutScrollCallbacks {
            scrollView.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
          }
        }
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
    guard hasMore, !isLoading, !isLoadingMore else { return }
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
        self.items.append(contentsOf: self.decorate(result.items))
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

  /// 行补充：本地图片快照（服务端不带图）+ 吧头像（全站统一缓存）。
  private func decorate(
    _ source: [TiebaTypedFeedItem],
    images: [String: [String]]? = nil
  ) -> [TiebaTypedFeedItem] {
    let imageMap = images ?? TiebaVisitHistoryStore.favoriteImagesMap()
    return source.map { item in
      var next = item
      next.mediaList = (imageMap[item.threadId] ?? []).compactMap { raw in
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
      from: items.map { (forumId: $0.forumId, forumName: $0.forumName) }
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

  private func publish(fresh: Bool, onLanded: (@MainActor () -> Void)? = nil) {
    driver.publishTypedRows(fresh: fresh, onLanded: { [weak self] in
      guard let self else { return }
      onLanded?()
      if self.loadMoreAwaitingLand {
        self.loadMoreAwaitingLand = false
        self.isLoadingMore = false
        self.list.footerState = self.hasMore ? .more : .none
      }
    }) { [weak self] () -> [TiebaTypedKindRow] in
      guard let self else { return [] }
      if items.isEmpty { return emptyRows() }
      let options = TiebaTypedFeedRowOptions.current(
        closeMenuOptions: [],
        imageContextMenu: true,
        cardContextMenu: false,
        hideActions: true
      )
      return items.map { item in
        .feed(TiebaTypedFeedRowInput(
          item: item,
          options: options,
          timeType: "last",
          flushContent: true
        ))
      }
    }
  }

  private func emptyRows() -> [TiebaTypedKindRow] {
    [
      .simple(TiebaTypedSimpleRow(
        variant: .summary,
        a11y: "暂无收藏",
        title: "暂无收藏",
        subtitle: "浏览帖子时点击收藏即可添加到此处",
        icon: "star.fill"
      ))
    ]
  }

  // MARK: - 状态

  private enum State {
    case loading
    case error(String)
  }

  private func showState(_ state: State) {
    list.isHidden = true
    switch state {
    case .loading:
      // 首次加载且无收藏：骨架（原 loading && items.length === 0 分支）
      skeletonView.isHidden = false
      stateView.isHidden = true
      stateView.configuration = UIContentUnavailableConfiguration.loading()
    case .error(let message):
      skeletonView.isHidden = true
      stateView.showError(message) { [weak self] in self?.reload() }
    }
  }

  /// 列表色板跟导航壳主题（自定义主题的强调色与底栏一致；其余为默认语义色）。
  /// 主题变化（含跟随系统时的实时切换）→ 重取主题重刷自绘色（页面底色/列表色板/页头）。
  func screenThemeDidChange() {
    applyPalette()
    view.backgroundColor = TiebaChromeTheme.current.background
    if !items.isEmpty { publish(fresh: driver.pageKey.isEmpty) }
  }

  private func applyPalette() {
    list.palette = TiebaChromePalette.listPalette()
    skeletonView.isDark = TiebaChromeTheme.current.dark
    view.backgroundColor = TiebaChromeTheme.current.background
    view.tintColor = TiebaChromeTheme.current.tint
  }

  private func showLoginState() {
    list.isHidden = true
    skeletonView.isHidden = true
    stateView.showEmpty(
      image: "person.crop.circle.badge.questionmark",
      text: "需要登录",
      secondaryText: "登录后才能查看收藏的贴子",
      buttonTitle: "登录百度账号",
      buttonImage: "person.crop.circle.badge.checkmark",
      onButton: {
        TiebaNavigator.shared.navigate(.login)
      }
    )
  }

  // MARK: - 事件

  private func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .refreshRequested:
      TiebaSceneHaptics.fire("press")
      reload()
    case .reachEnd, .footerTap:
      loadMore()
    case .rowTap(let index, let region, _):
      guard items.indices.contains(index) else { return }
      let item = items[index]
      if region == "quote", let quoteId = item.originThread?.threadId, !quoteId.isEmpty {
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.navigate(.thread(id: quoteId))
      } else {
        openThread(item)
      }
    case .swipeAction(let index, let action):
      guard action == "uncollect", items.indices.contains(index) else { return }
      TiebaSceneHaptics.fire("destructive")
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
    guard items.indices.contains(index) else { return }
    let forumName = items[index].forumName
    switch action {
    case "save-image":
      TiebaFeedImageActions.save(url: source, forumName: forumName, presenter: self)
    case "share-image":
      TiebaFeedImageActions.share(
        url: source, forumName: forumName, presenter: self,
        sourceRect: CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
      )
    default:
      break
    }
  }

  private func openThread(_ item: TiebaTypedFeedItem) {
    guard !item.threadId.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.thread(id: item.threadId, fromFavorites: true))
  }

  // MARK: - 取消收藏 / 撤销

  private func uncollect(_ item: TiebaTypedFeedItem) {
    let tid = item.threadId
    guard !tid.isEmpty else { return }
    let index = items.firstIndex { $0.threadId == tid }
    items.removeAll { $0.threadId == tid }
    // 同页键更新：diffable 局部移除该行，不整页 reload / 不丢滚动位。
    publish(fresh: false)
    removed = (item, index ?? items.count)
    undoBar.show(text: "已取消收藏")
    uncollectGeneration += 1
    let generation = uncollectGeneration
    let previous = uncollectChain
    let pendingUndo = undoTask
    uncollectChain = Task { @MainActor [weak self] in
      defer {
        if let self, self.uncollectGeneration == generation {
          self.uncollectChain = nil
        }
      }
      // 连续取消收藏按滑动顺序串行发送；若此前有恢复在途，等恢复落定再删。
      if let previous { await previous.value }
      if let pendingUndo { await pendingUndo.value }
      do {
        try await TiebaProfileAPI.removeFavorite(tid: tid)
        guard !Task.isCancelled else { return }
        TiebaVisitHistoryStore.removeFavoriteImages(tid: tid)
        TiebaSceneHaptics.fire("action-success")
      } catch {
        guard !Task.isCancelled, let self else { return }
        // 撤销条已把该行恢复（用户在请求落定前点了撤销）：服务端仍是未取消状态，
        // 本地 UI 已一致，无需回滚/报错。
        guard !self.items.contains(where: { $0.threadId == tid }) else { return }
        let target = min(max(index ?? self.items.count, 0), self.items.count)
        self.items.insert(item, at: target)
        self.publish(fresh: self.driver.pageKey.isEmpty)
        if self.removed?.item.threadId == tid {
          self.removed = nil
          self.undoBar.hide()
        }
        TiebaSceneHaptics.fire("action-fail")
        let detail = TiebaErrorCopy.message(for: error)
        self.pill.showResult(success: false, text: detail.isEmpty ? "取消收藏失败" : detail)
      }
    }
  }

  private func undoRemoval() {
    guard let pending = removed else { return }
    let tid = pending.item.threadId
    guard !tid.isEmpty else { return }
    removed = nil
    undoBar.hide()
    if !items.contains(where: { $0.threadId == tid }) {
      let target = min(max(pending.index, 0), items.count)
      items.insert(pending.item, at: target)
      publish(fresh: false)
    }
    UIAccessibility.post(notification: .announcement, argument: "已恢复收藏")
    TiebaSceneHaptics.fire("action-success")
    let postId = pending.item.firstPostId
    let safePostId = postId == tid ? "" : postId
    let pendingUncollect = uncollectChain
    undoTask?.cancel()
    undoTask = Task { @MainActor [weak self] in
      // 先等在途取消收藏落定再恢复，避免 removeFavorite 后到把刚恢复的收藏又删掉。
      if let pendingUncollect { await pendingUncollect.value }
      guard !Task.isCancelled else { return }
      do {
        try await TiebaThreadActionAPI.setStore(threadId: tid, firstPostId: safePostId, store: true)
      } catch {
        guard !Task.isCancelled, let self else { return }
        // 恢复失败：本地乐观插回的收藏要撤回，避免列表显示已收藏但服务端实际未收藏。
        if self.items.contains(where: { $0.threadId == tid }) {
          self.items.removeAll { $0.threadId == tid }
          self.publish(fresh: true)
        }
        TiebaSceneHaptics.fire("action-fail")
        let detail = TiebaErrorCopy.message(for: error)
        self.pill.showResult(success: false, text: detail.isEmpty ? "恢复收藏失败" : detail)
      }
    }
  }
}

// MARK: - 撤销条

/// 底部撤销条（原位插回入口；6 秒后自动收起，避免死状态常驻）。
private final class TiebaThreadStoreUndoBar: UIView {
  var onUndo: (() -> Void)?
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
    // 液态玻璃底（与同批 FAB 的 .glass() 同材质；部署底线 iOS 26，恒可用）。
    let glass = TiebaGlassContainerView.makeEffect(clear: true)
    glass.translatesAutoresizingMaskIntoConstraints = false
    addSubview(glass)
    NSLayoutConstraint.activate([
      glass.leadingAnchor.constraint(equalTo: leadingAnchor),
      glass.trailingAnchor.constraint(equalTo: trailingAnchor),
      glass.topAnchor.constraint(equalTo: topAnchor),
      glass.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    label.text = "已取消收藏"
    label.textColor = .label
    label.numberOfLines = 0
    label.adjustsFontForContentSizeCategory = true
    button.setTitle("撤销", for: .normal)
    button.titleLabel?.adjustsFontForContentSizeCategory = true
    button.accessibilityLabel = "撤销取消收藏"
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    button.addTarget(self, action: #selector(handleUndo), for: .touchUpInside)
    applyFonts()
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (bar: TiebaThreadStoreUndoBar, _: UITraitCollection) in
      bar.applyFonts()
      bar.applyStackPadding()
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
    let padding: CGFloat = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 8 : 0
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

  private func applyFonts() {
    let font = TiebaSimpleText.uiFont(style: .footnote)
    label.font = font
    button.titleLabel?.font = font
  }

  func show(text: String) {
    label.text = text
    let wasHidden = isHidden
    isHidden = false
    if wasHidden { onVisibilityChange?() }
    if !text.isEmpty {
      UIAccessibility.post(notification: .announcement, argument: "\(text)，可撤销")
    }
    autoHideWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.autoHideWork = nil
      self.hide()
    }
    autoHideWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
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
