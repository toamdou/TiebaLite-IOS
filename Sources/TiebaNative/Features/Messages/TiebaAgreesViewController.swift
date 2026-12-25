// F-G · 消息中心「收到的赞」页（旧实现同页原生化）
//
// 数据 = TiebaMessageExtraAPI.agrees（JSON /c/u/feed/agreeme，游标分页：把上一页最后
// 一条的 agree_id 作为下一页的 id 参数）。行 = TiebaSimpleRows 的 message 变体（与
// 回复/提到两页同字号与色板，只换图标与副标题口径），列表 = TiebaKindListContentView。
//
// 复用口径：分页代际守卫 / 待补拉合并 / 骨架首屏 / footer 分页 / 空态失败不破坏消息
// 根屏，全部沿用 TiebaMessageListViewController 的成熟实现。
import UIKit

final class TiebaAgreesViewController: UIViewController, TiebaMessagePage {
  private let list = TiebaKindListContentView()
  private let stateView = TiebaStateContentView()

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
  /// 翻页数据到位后等列表真正 land 再收 footer（见 MessageList 同名字段）。
  private var loadMoreAwaitingLand = false
  private var isUserRefresh = false
  private var reloadRequested = false
  private var listGeneration = 0
  private var lastLoadedAt = Date.distantPast
  private var loadTask: Task<Void, Never>?
  private var loadMoreTask: Task<Void, Never>?
  /// 缓存首屏的待恢复滚动位（见 TiebaMessageListViewController 同名字段）。
  private var pendingOffsetRestore: CGFloat?
  private lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "agrees")

  private var palette: TiebaSimpleRowPalette = .default

  isolated deinit {
    loadTask?.cancel()
    loadMoreTask?.cancel()
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
    applyPalette()
    list.isHidden = true
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    stateView.isHidden = true
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.skeletonVariant = .row
    stateView.skeletonInsets = UIEdgeInsets(top: 8, left: 16, bottom: 24, right: 16)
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
    TiebaMessagePageCache<TiebaMessageExtraAPI.AgreeItem>.key(
      uid: uid,
      tab: "agrees"
    )
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    if !items.isEmpty {
      TiebaMessageCaches.agrees.updateOffset(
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
    driver.updateWidth(list.bounds.width - list.horizontalInset * 2)
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyInsets()
  }

  private func applyInsets() {
    // 与消息列表同口径：全屏出血容器从屏幕顶开始，顶部让位 = 安全区 + 6。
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
    stateView.skeletonInsets = UIEdgeInsets(top: 8, left: 16, bottom: 24, right: 16)
  }

  func screenThemeDidChange() {
    applyPalette()
    // 同消息列表：扁平档容器底色需按最新主题重刷（纯黑/自定义底色切换）。
    list.refreshVisibleRowsSurface()
    stateView.isDark = TiebaChromeTheme.current.dark
    guard !visibleItems.isEmpty else { return }
    publish(fresh: driver.pageKey.isEmpty) { [weak self] in
      self?.showList()
    }
  }

  private func applyPalette() {
    palette = TiebaChromePalette.listPalette()
    list.palette = palette
  }

  // MARK: - 外部驱动（TiebaMessagePage）

  private weak var cachedTrackedScrollView: UIScrollView?
  func resolvedTrackedScrollView() -> UIScrollView? {
    if let cached = cachedTrackedScrollView, cached.window != nil { return cached }
    let resolved = list.primaryScrollView()
    cachedTrackedScrollView = resolved
    return resolved
  }

  func loadIfNeeded() {
    if items.isEmpty, !isLoading { load() }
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
      return
    }
    republishIfEvicted()
  }

  /// 首次进入：有缓存先铺上（SWR），随后网络回源刷新；不显示骨架、不丢滚动位。
  private func seedFromCacheIfNeeded() {
    let uid = TiebaMessageCaches.currentUID()
    guard items.isEmpty,
      let entry = TiebaMessageCaches.agrees.entry(for: makeCacheKey(uid: uid))
    else { return }
    itemsUID = uid
    items = entry.items
    hasMore = entry.hasMore
    nextAgreeId = entry.cursor
    page = entry.nextPage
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
    TiebaMessageCaches.agrees.store(
      .init(
        items: items,
        hasMore: hasMore,
        nextPage: page,
        cursor: nextAgreeId,
        lastLoadedAt: lastLoadedAt,
        offsetY: list.collectionView.contentOffset.y
      ),
      for: key
    )
  }

  // MARK: - 数据

  private func load() {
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
    let targetPage = 1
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
        let result = try await TiebaMessageExtraAPI.agrees(
          lastAgreeId: 0,
          count: 20,
          page: targetPage
        )
        guard !Task.isCancelled, let self, generation == self.listGeneration,
          TiebaMessageCaches.currentUID() == requestUID
        else { return }
        let hadRows = !self.visibleItems.isEmpty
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
    reloadRequested = true
    load()
  }

  private func loadMore() {
    guard hasMore, !isLoading, !isLoadingMore, nextAgreeId > 0 else { return }
    isLoadingMore = true
    list.footerState = .loading
    let cursor = nextAgreeId
    let targetPage = page
    let requestUID = TiebaMessageCaches.currentUID()
    let requestKey = makeCacheKey(uid: requestUID)
    let generation = listGeneration
    loadMoreTask?.cancel()
    loadMoreTask = Task { @MainActor [weak self] in
      do {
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
        let colors = TiebaMessageAPI.rowColors(tab: .agree, palette: self.palette)
        return self.visibleItems.map {
          .simple(Self.typedRow(for: $0, colors: colors))
        }
      }
    )
  }

  private func republishIfEvicted() {
    guard !driver.pageKey.isEmpty, !visibleItems.isEmpty, list.bounds.width > 0 else { return }
    let live = TiebaKindRowPages.shared.liveRowCount(
      pageKey: driver.pageKey,
      containerWidth: TiebaLayout.quantize(list.bounds.width - list.horizontalInset * 2)
    )
    guard live < visibleItems.count else { return }
    publish(fresh: false)
  }

  /// 行字典：message 变体（与 TiebaMessageAPI.row 同键同字号，只换图标/副标题）。
  static func typedRow(
    for item: TiebaMessageExtraAPI.AgreeItem,
    palette: TiebaSimpleRowPalette
  ) -> TiebaTypedSimpleRow {
    typedRow(
      for: item,
      colors: TiebaMessageAPI.rowColors(tab: .agree, palette: palette)
    )
  }

  static func typedRow(
    for item: TiebaMessageExtraAPI.AgreeItem,
    colors: TiebaTypedSimpleRowColors
  ) -> TiebaTypedSimpleRow {
    let hasPostText = !item.postText.isEmpty
    let subtitle: String
    if hasPostText, !item.threadTitle.isEmpty, !item.forumName.isEmpty {
      subtitle = "【\(item.objectType.title)】\(item.forumName)吧 · \(item.threadTitle)"
    } else if hasPostText, !item.threadTitle.isEmpty {
      subtitle = "【\(item.objectType.title)】\(item.threadTitle)"
    } else if !item.forumName.isEmpty {
      subtitle = "【\(item.objectType.title)】\(item.forumName)吧"
    } else {
      subtitle = "【\(item.objectType.title)】"
    }
    let content = hasPostText ? item.postText : item.threadTitle
    let displayContent = content.isEmpty ? "…" : content
    let time = TiebaTimeText.label(ms: item.createTime.timeIntervalSince1970 * 1000)
    let timeSuffix = time.isEmpty ? "" : "，\(time)"
    return TiebaTypedSimpleRow(
      variant: .message,
      a11y: "\(item.displayName) 赞了\(item.objectType.title)，\(displayContent)\(timeSuffix)",
      name: item.displayName,
      content: displayContent,
      threadTitle: subtitle,
      time: time,
      avatar: item.avatarURL?.absoluteString ?? "",
      avatarInitial: item.displayName.isEmpty ? "吧" : String(item.displayName.prefix(1)),
      icon: "hand.thumbsup.fill",
      isUnread: false,
      iconSize: 13,
      contentLines: 2,
      nameSize: 15,
      nameWeight: 600,
      nameLineHeight: 20,
      contentSize: 15,
      contentWeight: 400,
      contentLineHeight: 20,
      threadTitleSize: 12,
      threadTitleWeight: 400,
      threadTitleLineHeight: 16,
      timeSize: 11,
      timeWeight: 400,
      timeLineHeight: 13,
      colors: colors
    )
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
    stateView.isHidden = false
    list.isHidden = true
  }

  private func showList() {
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
      guard !item.userUid.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      // F-F：有吧上下文的点用户头像 → 先弹吧内资料卡（等级/经验/头衔），
      // 资料卡失败时按钮降级为直接进主页；没有吧上下文则维持原样跳主页。
      if item.forumId > 0, !item.forumName.isEmpty {
        presentUserCard(for: item)
      } else {
        TiebaNavigator.shared.navigate(.user(uid: item.userUid))
      }
      return
    }
    guard item.threadId > 0 else { return }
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
    present(card, animated: true)
  }
}
