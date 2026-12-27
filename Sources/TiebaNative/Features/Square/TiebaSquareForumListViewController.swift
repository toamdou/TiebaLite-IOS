// 广场 · 广场吧（找吧）：顶部固定搜索框 + 真实分类筛选下划线栏 + 连续吧行。
//
// 数据：
//   · 分类列表：TiebaSquareAPI.squareForums(className:page:count:)（proto 309653）。
//     真实字段只有 forumId / name / isLiked / memberCount / threadCount；服务端没有
//     热门/新增/活跃排序参数，也没有 icon/intro，因此筛选栏按真实分类接口映射为
//     「全部 / 游戏 / 娱乐 / 生活 / 数码」，头像用吧名首字、元信息用成员/帖子数。
//   · 搜索：TiebaSearchAPI.forums(keyword:)（全局找吧，ForumHit 无 forumId）；
//     防抖 280ms，回车立即搜，清除/取消返回分类列表；搜索态隐藏分类筛选（全局搜索
//     不按分类过滤，避免造成筛选生效的错觉）。
// 关注：行内小型按钮 + 右侧滑动（关注/取关），沿用串行任务/乐观更新/失败回滚/登录守卫
// 与 SWR 缓存、分页、下拉刷新、滚动位恢复、账号切换清理、主题/字号刷新。
import UIKit

final class TiebaSquareForumListViewController: UIViewController {
  private struct Category {
    let value: String
    let title: String
  }

  private enum SearchState {
    case idle
    case loading(query: String)
    case results(query: String, hits: [TiebaSearchAPI.ForumHit])
    case empty(query: String)
    case failed(query: String, message: String)
  }

  private static let categories: [Category] = [
    Category(value: "", title: "全部"),
    Category(value: "游戏", title: "游戏"),
    Category(value: "娱乐", title: "娱乐"),
    Category(value: "生活", title: "生活"),
    Category(value: "数码", title: "数码"),
  ]

  private static let filterItems: [TiebaSquareTabBar.Item] = categories.map {
    TiebaSquareTabBar.Item(title: $0.title, accessibilityLabel: "分类：\($0.title)")
  }

  private static let pageSize = 30
  private static let searchDebounceNanoseconds: UInt64 = 280_000_000

  // MARK: - 视图

  private let searchBar = TiebaSquareSearchBar(frame: .zero)
  private let filterBar = TiebaSquareTabBar(
    items: TiebaSquareForumListViewController.filterItems, barAccessibilityLabel: "吧分类筛选")
  private let contentArea = UIView()
  private let listHost = UIView()
  private let skeletonView = TiebaSquareForumSkeletonView(frame: .zero)
  let collectionView = UICollectionView(
    frame: .zero, collectionViewLayout: TiebaSquareForumListViewController.makeLayout())
  private let refreshControl = UIRefreshControl()
  private let stateView = TiebaStateContentView()
  private let pill = TiebaPhotoBrowserPillView()
  private var listHostTopToFilter: NSLayoutConstraint?
  private var listHostTopToSearch: NSLayoutConstraint?
  private var listHostBottomConstraint: NSLayoutConstraint?
  private var styleRegistration: UITraitChangeRegistration?
  private var preferenceObservation: TiebaPreferenceObservation?
  private var sessionObserver: TiebaPreferenceObservation?
  private var keyboardOverlap: CGFloat = 0
  private var lastBottomInset: CGFloat = -1

  // MARK: - 分类列表状态

  private var items: [TiebaSquareAPI.SquareForum] = []
  /// 关注态的本地覆盖（乐观更新；服务端字段只给初始值）。
  private var followedOverride: [Int64: Bool] = [:]
  /// 最后一次服务端确认的关注态：连续快速点按失败时回滚到它。
  private var serverLiked: [Int64: Bool] = [:]
  /// 每个吧的关注请求串行链：同一吧的连续点按按顺序发出，避免乱序响应把状态拨回。
  private var followTasks: [Int64: Task<Void, Never>] = [:]
  /// 每个吧最新关注任务序号：完成后据此清掉 followTasks/followSeq 条目。
  private var followSeq: [Int64: Int] = [:]
  private var selectedCategoryIndex = 0
  private var className = ""
  /// 当前列表/关注态归属的 UID：切号或登出后清掉账号相关的关注覆盖与在途请求。
  private var loadedAccountUID: String?
  private var page = 1
  private var hasMore = false
  private var isLoading = false
  private var loaded = false
  private var requestSeq = 0
  private var loadTask: Task<Void, Never>?
  private var loadMoreTask: Task<Void, Never>?
  private var pendingScrollToTop = false
  private var pendingRestoreOffset: CGFloat?
  private var pendingRestoreOffsetGuard: CGFloat?
  private var footerRetryNeedsReload = false
  private var footerState: TiebaSquareFooterCell.State?
  private var categoryInitialLoading = false
  private var categoryEmptyOrErrorState: TiebaState?
  private var categoryContentPublished = false
  /// 当前 collectionView 实际呈现的分类列表快照：仅用于校验分页追加能否安全局部插入。
  /// nil 表示当前没有已完整渲染的分类列表（骨架/空态/搜索/整表重载中）。
  private var renderedCategoryItemCount: Int?
  private var renderedCategoryFooterVisible = false

  // MARK: - 搜索状态

  private var searchState: SearchState = .idle
  private var searchTask: Task<Void, Never>?
  private var searchSeq = 0
  private var displayedSearchHits: [TiebaSearchAPI.ForumHit] = []
  private var displayedSearchQuery = ""
  private var savedCategoryOffset: CGFloat = 0

  isolated deinit {
    loadTask?.cancel()
    loadMoreTask?.cancel()
    searchTask?.cancel()
    for task in followTasks.values { task.cancel() }
    NotificationCenter.default.removeObserver(self)
  }

  // MARK: - 生命周期

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
    setupViews()
    applyBottomInset()
    let sessionToken = NotificationCenter.default.addObserver(
      forName: TiebaSession.didChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.reloadIfAccountChanged() }
    }
    sessionObserver = TiebaPreferenceObservation(observer: sessionToken)
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(handleKeyboardFrameChange(_:)),
      name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    center.addObserver(
      self, selector: #selector(handleKeyboardWillHide(_:)),
      name: UIResponder.keyboardWillHideNotification, object: nil)
    styleRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (controller: TiebaSquareForumListViewController, _: UITraitCollection) in
      controller.handleTypographyChange()
    }
    preferenceObservation = TiebaPreferenceChange.observe(keys: [
      TiebaTypography.bodySizeKey,
      TiebaTypography.uiSizeKey,
      TiebaTypography.followsBodyKey,
    ]) { [weak self] in
      MainActor.assumeIsolated { self?.handleTypographyChange() }
    }
    selectCategory(index: selectedCategoryIndex, initial: true)
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    reloadIfAccountChanged()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyBottomInset()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyBottomInset()
    if !isSearchMode, !collectionView.isHidden {
      applyPendingCategoryScroll(switching: pendingScrollToTop)
    }
  }

  // MARK: - 装配

  private static func makeLayout() -> UICollectionViewCompositionalLayout {
    let configuration = UICollectionViewCompositionalLayoutConfiguration()
    configuration.interSectionSpacing = 0
    return UICollectionViewCompositionalLayout(sectionProvider: { _, environment in
      let width = environment.container.effectiveContentSize.width
      let columnInset = max((width - TiebaLayout.maxContentWidth) / 2, 0)
      let itemSize = NSCollectionLayoutSize(
        widthDimension: .fractionalWidth(1),
        heightDimension: .estimated(72)
      )
      let item = NSCollectionLayoutItem(layoutSize: itemSize)
      let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
      let section = NSCollectionLayoutSection(group: group)
      section.interGroupSpacing = 0
      section.contentInsets = NSDirectionalEdgeInsets(
        top: 0, leading: columnInset, bottom: 0, trailing: columnInset)
      return section
    }, configuration: configuration)
  }

  private func setupViews() {
    view.addSubview(searchBar)
    NSLayoutConstraint.activate([
      searchBar.topAnchor.constraint(
        equalTo: view.safeAreaLayoutGuide.topAnchor, constant: TiebaDesignSystem.Space.s),
    ])
    TiebaSquareLayout.constrainColumn(searchBar, in: view)

    contentArea.translatesAutoresizingMaskIntoConstraints = false
    contentArea.backgroundColor = .clear
    view.addSubview(contentArea)
    NSLayoutConstraint.activate([
      contentArea.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      contentArea.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      contentArea.topAnchor.constraint(equalTo: searchBar.bottomAnchor, constant: TiebaDesignSystem.Space.xs),
      contentArea.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])

    filterBar.onSelect = { [weak self] index in
      guard let self, index != self.selectedCategoryIndex else { return }
      TiebaSceneHaptics.fire("segment")
      self.selectCategory(index: index)
    }
    contentArea.addSubview(filterBar)
    NSLayoutConstraint.activate([
      filterBar.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor),
      filterBar.trailingAnchor.constraint(equalTo: contentArea.trailingAnchor),
      filterBar.topAnchor.constraint(equalTo: contentArea.topAnchor, constant: TiebaDesignSystem.Space.xs),
    ])

    listHost.translatesAutoresizingMaskIntoConstraints = false
    listHost.backgroundColor = .clear
    contentArea.addSubview(listHost)
    let bottom = listHost.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    listHostBottomConstraint = bottom
    let toFilter = listHost.topAnchor.constraint(
      equalTo: filterBar.bottomAnchor, constant: TiebaDesignSystem.Space.xs)
    let toSearch = listHost.topAnchor.constraint(
      equalTo: contentArea.topAnchor, constant: TiebaDesignSystem.Space.xs)
    listHostTopToFilter = toFilter
    listHostTopToSearch = toSearch
    NSLayoutConstraint.activate([
      listHost.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor),
      listHost.trailingAnchor.constraint(equalTo: contentArea.trailingAnchor),
      bottom,
      toFilter,
    ])

    skeletonView.isHidden = true
    stateView.skeletonVariant = nil
    stateView.isHidden = true

    collectionView.translatesAutoresizingMaskIntoConstraints = false
    collectionView.backgroundColor = .clear
    collectionView.contentInsetAdjustmentBehavior = .never
    collectionView.alwaysBounceVertical = true
    collectionView.keyboardDismissMode = .onDrag
    collectionView.decelerationRate = TiebaMotionSpec.Scroll.systemDecelerationRate
    collectionView.allowsSelection = false
    collectionView.dataSource = self
    collectionView.delegate = self
    collectionView.register(
      TiebaSquareForumCell.self, forCellWithReuseIdentifier: TiebaSquareForumCell.reuseIdentifier)
    collectionView.register(
      TiebaSquareSearchForumCell.self,
      forCellWithReuseIdentifier: TiebaSquareSearchForumCell.reuseIdentifier)
    collectionView.register(
      TiebaSquareFooterCell.self, forCellWithReuseIdentifier: TiebaSquareFooterCell.reuseIdentifier)
    refreshControl.addTarget(self, action: #selector(handleRefreshControl), for: .valueChanged)
    refreshControl.tintColor = TiebaSquarePalette.brandText
    collectionView.refreshControl = refreshControl

    stateView.tintColor = TiebaChromeTheme.current.tint
    stateView.onButtonPress = { [weak self] _ in self?.handleStateButton() }

    pill.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(pill)

    for subview in [collectionView, skeletonView, stateView] as [UIView] {
      listHost.addSubview(subview)
    }
    NSLayoutConstraint.activate([
      collectionView.leadingAnchor.constraint(equalTo: listHost.leadingAnchor),
      collectionView.trailingAnchor.constraint(equalTo: listHost.trailingAnchor),
      collectionView.topAnchor.constraint(equalTo: listHost.topAnchor),
      collectionView.bottomAnchor.constraint(equalTo: listHost.bottomAnchor),
      skeletonView.leadingAnchor.constraint(equalTo: listHost.leadingAnchor),
      skeletonView.trailingAnchor.constraint(equalTo: listHost.trailingAnchor),
      skeletonView.topAnchor.constraint(equalTo: listHost.topAnchor),
      skeletonView.bottomAnchor.constraint(equalTo: listHost.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: listHost.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: listHost.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: listHost.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: listHost.bottomAnchor),

      pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      pill.bottomAnchor.constraint(
        equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
      pill.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.82),
      pill.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.floatingMaxWidth),
    ])

    searchBar.onTextChange = { [weak self] text in self?.handleSearchTextChange(text) }
    searchBar.onReturn = { [weak self] text in self?.handleSearchReturn(text) }
    searchBar.onCancel = { [weak self] in self?.exitSearch(clearText: true, resign: true) }
  }

  // MARK: - 几何 / 键盘

  private func applyBottomInset() {
    let bottom = (keyboardOverlap > 0 ? 0 : view.safeAreaInsets.bottom) + TiebaDesignSystem.Space.l
    guard abs(bottom - lastBottomInset) > 0.5 else { return }
    lastBottomInset = bottom
    collectionView.contentInset.bottom = bottom
    collectionView.verticalScrollIndicatorInsets = UIEdgeInsets(
      top: 0, left: 0, bottom: bottom, right: 0)
  }

  @objc private func handleKeyboardFrameChange(_ note: Notification) {
    guard isViewLoaded, view.window != nil,
      let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
    else { return }
    let converted = view.convert(frame, from: nil)
    let docked = converted.maxY >= view.bounds.maxY - 1
      && converted.maxX > view.bounds.minX && converted.minX < view.bounds.maxX
    let overlap = docked ? max(0, view.bounds.maxY - converted.minY) : 0
    applyKeyboardOverlap(overlap, note: note)
  }

  @objc private func handleKeyboardWillHide(_ note: Notification) {
    guard isViewLoaded else { return }
    applyKeyboardOverlap(0, note: note)
  }

  private func applyKeyboardOverlap(_ overlap: CGFloat, note: Notification?) {
    guard abs(overlap - keyboardOverlap) > 0.5 else { return }
    keyboardOverlap = overlap
    listHostBottomConstraint?.constant = -overlap
    applyBottomInset()
    guard let duration = note?.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double,
      duration > 0, !TiebaReduceMotion.isEnabled
    else {
      view.layoutIfNeeded()
      return
    }
    UIView.animate(
      withDuration: duration,
      delay: 0,
      options: [.beginFromCurrentState, .allowUserInteraction]
    ) {
      self.view.layoutIfNeeded()
    }
  }

  // MARK: - 分类筛选

  static var discoveryCategories: [String] { categories.dropFirst().map(\.title) }

  func openCategory(_ title: String) {
    guard let index = Self.categories.firstIndex(where: { $0.title == title }) else { return }
    guard isViewLoaded else {
      selectedCategoryIndex = index
      return
    }
    exitSearch(clearText: true, resign: true)
    selectCategory(index: index)
  }

  private func selectCategory(index: Int, initial: Bool = false) {
    guard Self.categories.indices.contains(index) else { return }
    guard initial || index != selectedCategoryIndex else { return }
    let next = Self.categories[index].value
    let switching = !initial && next != className
    if switching {
      saveCurrentOffset()
    }
    selectedCategoryIndex = index
    filterBar.setSelectedIndex(index, animated: !initial)
    guard next != className || !loaded else { return }
    className = next
    loaded = false
    if switching {
      pendingScrollToTop = true
      pendingRestoreOffset = nil
      pendingRestoreOffsetGuard = nil
    }
    reload(switching: switching)
  }

  // MARK: - 缓存

  private var cacheKey: String {
    TiebaSquareCaches.key(uid: TiebaSquareCaches.currentUID(), scope: "forums|\(className)")
  }

  private func saveCurrentOffset() {
    guard !items.isEmpty, !isSearchMode else { return }
    TiebaSquareCaches.forums.updateOffset(
      collectionView.contentOffset.y, for: cacheKey
    )
  }

  private func storeCache(for key: String) {
    let offset = isSearchMode ? savedCategoryOffset : collectionView.contentOffset.y
    TiebaSquareCaches.forums.store(
      .init(
        items: items,
        hasMore: hasMore,
        page: page,
        lastLoadedAt: Date(),
        offsetY: offset
      ),
      for: key
    )
  }

  // MARK: - 数据

  func squareReloadIfNeeded() {
    reloadIfAccountChanged()
    guard !loaded, !isLoading else { return }
    reload()
  }

  /// 切号/登出后回到广场：旧账号的关注覆盖、回滚基线与串行任务全部作废。
  private func reloadIfAccountChanged() {
    let currentUID = TiebaSquareCaches.currentUID()
    guard let loadedAccountUID, loadedAccountUID != currentUID else { return }
    resetSearchState(clearText: true, resign: true)
    TiebaSquareCaches.discardAccounts(except: currentUID)
    self.loadedAccountUID = currentUID
    for task in followTasks.values { task.cancel() }
    followTasks.removeAll()
    // 保留 followSeq 单调递增：被取消的旧任务 defer 仍会按 seq 比对。
    followedOverride.removeAll()
    serverLiked.removeAll()
    items = []
    page = 1
    hasMore = false
    loaded = false
    categoryContentPublished = false
    categoryInitialLoading = false
    categoryEmptyOrErrorState = nil
    footerState = nil
    footerRetryNeedsReload = false
    pendingScrollToTop = true
    pendingRestoreOffset = nil
    pendingRestoreOffsetGuard = nil
    reload(switching: true)
  }

  private func reload(switching: Bool = false) {
    requestSeq += 1
    let seq = requestSeq
    loadTask?.cancel()
    loadMoreTask?.cancel()
    invalidateCategoryRenderSnapshot()
    isLoading = true
    footerState = nil
    footerRetryNeedsReload = false
    let targetClass = className
    let targetCategoryTitle = Self.categories[selectedCategoryIndex].title
    let requestUID = TiebaSquareCaches.currentUID()
    loadedAccountUID = requestUID
    let key = TiebaSquareCaches.key(uid: requestUID, scope: "forums|\(targetClass)")
    let cached = TiebaSquareCaches.forums.entry(for: key)
    if let cached, !cached.items.isEmpty {
      // SWR：先铺缓存（不显示骨架），随后回源刷新。
      items = cached.items
      page = cached.page
      hasMore = cached.hasMore
      loaded = true
      categoryInitialLoading = false
      categoryEmptyOrErrorState = nil
      if !switching, !categoryContentPublished, let offset = cached.offsetY, offset > 0 {
        pendingRestoreOffset = offset
        pendingRestoreOffsetGuard = nil
      }
      if !isSearchMode {
        categoryContentPublished = true
        renderCategoryPresentation()
        applyPendingCategoryScroll(switching: switching)
      }
    } else if switching || items.isEmpty {
      items = []
      page = 1
      hasMore = false
      loaded = false
      categoryContentPublished = false
      categoryInitialLoading = true
      categoryEmptyOrErrorState = nil
      pendingRestoreOffset = nil
      pendingRestoreOffsetGuard = nil
      if switching { pendingScrollToTop = true }
      if !isSearchMode { renderCategoryPresentation() }
    }
    loadTask = Task { @MainActor [weak self] in
      defer {
        if let self, seq == self.requestSeq {
          self.isLoading = false
          self.refreshControl.endRefreshing()
        }
      }
      do {
        let result = try await TiebaSquareAPI.squareForums(
          className: targetClass, page: 1, count: Self.pageSize
        )
        guard !Task.isCancelled, let self, seq == self.requestSeq,
          TiebaSquareCaches.currentUID() == requestUID
        else { return }
        let hadRows = !self.items.isEmpty
        self.items = result.items
        self.reconcileFollowState(with: result.items)
        self.page = 1
        self.hasMore = result.hasMore && !result.items.isEmpty
        self.loaded = true
        self.footerRetryNeedsReload = false
        self.footerState = nil
        guard !result.items.isEmpty else {
          self.categoryContentPublished = false
          self.showCategoryState(
            .empty(
              image: "square.grid.2x2", text: "这个分类下还没有吧",
              secondary: "当前分类：\(targetCategoryTitle)", retryTitle: "刷新")
          )
          return
        }
        self.storeCache(for: key)
        self.categoryContentPublished = true
        self.categoryInitialLoading = false
        self.categoryEmptyOrErrorState = nil
        if !self.isSearchMode {
          self.renderCategoryPresentation(preserveOffset: !switching && hadRows)
          self.applyPendingCategoryScroll(switching: switching)
        }
      } catch {
        guard !Task.isCancelled, let self, seq == self.requestSeq,
          TiebaSquareCaches.currentUID() == requestUID
        else { return }
        if self.items.isEmpty {
          self.categoryContentPublished = false
          self.showCategoryState(
            .error(
              message: TiebaErrorCopy.message(for: error),
              image: "exclamationmark.triangle"
            )
          )
        } else {
          // 已有内容保留，刷新失败只给可点重试页脚，不清空列表。
          if !self.isSearchMode {
            self.categoryContentPublished = true
            self.renderCategoryPresentation(preserveOffset: true)
            self.applyPendingCategoryScroll(switching: switching)
          }
          self.footerRetryNeedsReload = true
          self.footerState = .retry
          self.reloadFooterSection()
          self.showPill(success: false, text: TiebaErrorCopy.message(for: error))
        }
      }
    }
  }

  private func loadMore() {
    guard hasMore, !isLoading, !isSearchMode, !items.isEmpty else { return }
    isLoading = true
    footerState = .loading
    reloadFooterSection()
    let next = page + 1
    let seq = requestSeq
    let targetClass = className
    let requestUID = TiebaSquareCaches.currentUID()
    let requestKey = TiebaSquareCaches.key(uid: requestUID, scope: "forums|\(targetClass)")
    loadMoreTask?.cancel()
    loadMoreTask = Task { @MainActor [weak self] in
      do {
        let result = try await TiebaSquareAPI.squareForums(
          className: targetClass, page: next, count: Self.pageSize
        )
        guard !Task.isCancelled, let self, seq == self.requestSeq,
          TiebaSquareCaches.currentUID() == requestUID, !self.isSearchMode
        else { return }
        let previousItemCount = self.items.count
        let previousFooterVisible = self.renderedCategoryFooterVisible
        let canAppendIncrementally = self.canAppendCategoryPageIncrementally(
          expectedItemCount: previousItemCount)
        let insertedCount = result.items.count
        self.items.append(contentsOf: result.items)
        self.page = next
        self.hasMore = result.hasMore && !result.items.isEmpty
        self.footerRetryNeedsReload = false
        self.footerState = nil
        self.storeCache(for: requestKey)
        if canAppendIncrementally {
          self.appendCategoryPageIncrementally(
            previousItemCount: previousItemCount,
            insertedCount: insertedCount,
            removingFooter: previousFooterVisible)
          // 批次提交完成前保持 isLoading，避免新插入行触发 willDisplay 时重入 loadMore/页脚刷新。
          self.isLoading = false
        } else {
          self.isLoading = false
          self.renderCategoryPresentation(preserveOffset: true)
        }
      } catch {
        guard !Task.isCancelled, let self, seq == self.requestSeq,
          TiebaSquareCaches.currentUID() == requestUID, !self.isSearchMode
        else { return }
        self.isLoading = false
        self.footerRetryNeedsReload = false
        self.footerState = .retry
        self.reloadFooterSection()
        self.showPill(success: false, text: TiebaErrorCopy.message(for: error))
      }
    }
  }

  @objc private func handleRefreshControl() {
    if isSearchMode {
      let query = trimmedSearchText
      guard !query.isEmpty else {
        refreshControl.endRefreshing()
        exitSearch(clearText: false, resign: false)
        return
      }
      searchTask?.cancel()
      searchSeq += 1
      searchState = .loading(query: query)
      renderSearchPresentation()
      startSearchRequest(query: query)
    } else {
      reload()
    }
  }

  // MARK: - 分类呈现

  private var isUserInteracting: Bool {
    collectionView.isTracking || collectionView.isDragging || collectionView.isDecelerating
  }

  private func invalidateCategoryRenderSnapshot() {
    renderedCategoryItemCount = nil
    renderedCategoryFooterVisible = false
  }

  /// 分页追加能否走局部插入：
  /// - 当前处于分类列表（非搜索、非首屏骨架/空态），collectionView 可见且有尺寸；
  /// - collectionView 已有渲染行数与 `items` 完全一致，页脚 section 与 `footerState` 一致；
  /// - 最近一次整表/增量提交记录的快照未被搜索、整表重载或状态页打断（等同于无待应用重载）。
  /// 任意条件不满足都回退到整表渲染兜底，避免批处理更新与数据源错位。
  private func canAppendCategoryPageIncrementally(expectedItemCount: Int) -> Bool {
    guard !isSearchMode, !categoryInitialLoading, categoryContentPublished,
      !collectionView.isHidden, collectionView.window != nil,
      collectionView.bounds.width > 0, collectionView.bounds.height > 0
    else { return false }
    let footerCount = footerState == nil ? 0 : 1
    return items.count == expectedItemCount
      && renderedCategoryItemCount == expectedItemCount
      && renderedCategoryFooterVisible == (footerCount == 1)
      && collectionView.numberOfSections == 2
      && collectionView.numberOfItems(inSection: 0) == expectedItemCount
      && collectionView.numberOfItems(inSection: 1) == footerCount
  }

  /// 仅把新页条目插入 section 0 尾部，并删除 section 1 的加载页脚：
  /// - 分类分页只在 `items` 尾部追加，旧行索引与已显示内容不变，新行全部位于 section 0 末尾；
  /// - 页脚固定在 section 1，加载成功后 `footerState` 已清空，只需移除旧页脚行；
  /// - 不调用 reloadData/layoutIfNeeded，也不使用隐式动画，保持当前 contentOffset 不跳动。
  private func appendCategoryPageIncrementally(
    previousItemCount: Int,
    insertedCount: Int,
    removingFooter: Bool
  ) {
    let insertedPaths = (0..<insertedCount).map {
      IndexPath(item: previousItemCount + $0, section: 0)
    }
    let footerPaths = removingFooter ? [IndexPath(item: 0, section: 1)] : []
    renderedCategoryItemCount = previousItemCount + insertedCount
    renderedCategoryFooterVisible = false
    guard !insertedPaths.isEmpty || !footerPaths.isEmpty else { return }
    UIView.performWithoutAnimation {
      collectionView.performBatchUpdates({
        if !insertedPaths.isEmpty {
          collectionView.insertItems(at: insertedPaths)
        }
        if !footerPaths.isEmpty {
          collectionView.deleteItems(at: footerPaths)
        }
      }, completion: nil)
    }
  }

  private func renderCategoryPresentation(preserveOffset: Bool = false) {
    guard !isSearchMode else {
      invalidateCategoryRenderSnapshot()
      return
    }
    if categoryInitialLoading {
      invalidateCategoryRenderSnapshot()
      skeletonView.configure(mode: .init(rowCount: 6, showsFollowPlaceholder: true))
      skeletonView.isHidden = false
      collectionView.isHidden = true
      stateView.isHidden = true
      return
    }
    if items.isEmpty {
      invalidateCategoryRenderSnapshot()
      skeletonView.isHidden = true
      collectionView.isHidden = true
      if let state = categoryEmptyOrErrorState {
        stateView.state = state
        stateView.isDark = TiebaChromeTheme.current.dark
        stateView.isHidden = false
      } else {
        stateView.isHidden = true
      }
      return
    }
    skeletonView.isHidden = true
    stateView.isHidden = true
    collectionView.isHidden = false
    let offset = collectionView.contentOffset.y
    collectionView.reloadData()
    collectionView.layoutIfNeeded()
    if preserveOffset, offset > 0 {
      collectionView.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
    }
    renderedCategoryItemCount = items.count
    renderedCategoryFooterVisible = footerState != nil
  }

  private func showCategoryState(_ state: TiebaState) {
    pendingRestoreOffset = nil
    pendingRestoreOffsetGuard = nil
    pendingScrollToTop = false
    categoryInitialLoading = false
    categoryEmptyOrErrorState = state
    stateView.state = state
    stateView.isDark = TiebaChromeTheme.current.dark
    renderCategoryPresentation()
  }

  private func applyPendingCategoryScroll(switching: Bool) {
    guard !isSearchMode, !collectionView.isHidden, collectionView.bounds.width > 0 else { return }
    let needsScrollToTop = switching && pendingScrollToTop
    guard needsScrollToTop || pendingRestoreOffset != nil else { return }
    collectionView.layoutIfNeeded()
    if needsScrollToTop {
      pendingScrollToTop = false
      if !isUserInteracting {
        collectionView.setContentOffset(CGPoint(x: 0, y: 0), animated: false)
      }
      return
    }
    guard let offset = pendingRestoreOffset else { return }
    pendingRestoreOffset = nil
    pendingRestoreOffsetGuard = nil
    if offset > 0, !isUserInteracting {
      collectionView.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
    }
  }

  private func reloadFooterSection() {
    guard !isSearchMode, categoryContentPublished, !collectionView.isHidden else {
      invalidateCategoryRenderSnapshot()
      return
    }
    collectionView.reloadSections(IndexSet(integer: 1))
    renderedCategoryFooterVisible = footerState != nil
  }

  private func handleFooterTap() {
    guard !isSearchMode else { return }
    if footerState == .retry {
      if footerRetryNeedsReload { reload() } else { loadMore() }
    } else {
      loadMore()
    }
  }

  private func handleStateButton() {
    if isSearchMode {
      switch searchState {
      case .empty:
        exitSearch(clearText: true, resign: true)
      case .failed(let query, _):
        searchTask?.cancel()
        searchSeq += 1
        displayedSearchHits = []
        displayedSearchQuery = ""
        startSearchRequest(query: query)
      default:
        break
      }
    } else {
      reload()
    }
  }

  // MARK: - 搜索

  private var isSearchMode: Bool {
    if case .idle = searchState { return false }
    return true
  }

  private var trimmedSearchText: String {
    searchBar.text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func enterSearchLayout() {
    filterBar.isHidden = true
    listHostTopToFilter?.isActive = false
    listHostTopToSearch?.isActive = true
    view.setNeedsLayout()
  }

  private func leaveSearchLayout() {
    filterBar.isHidden = false
    listHostTopToSearch?.isActive = false
    listHostTopToFilter?.isActive = true
    view.setNeedsLayout()
  }

  private func handleSearchTextChange(_ raw: String) {
    // 输入法组合中（拼音 markedText）不触发搜索，等候选词落字后 editingChanged 再发。
    if searchBar.isComposing { return }
    refreshControl.endRefreshing()
    let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else {
      if isSearchMode {
        exitSearch(clearText: false, resign: false)
      }
      return
    }
    searchTask?.cancel()
    searchTask = nil
    searchSeq += 1
    if !isSearchMode {
      savedCategoryOffset = collectionView.contentOffset.y
      displayedSearchHits = []
      displayedSearchQuery = ""
      enterSearchLayout()
    }
    searchState = .loading(query: query)
    renderSearchPresentation()
    searchTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: Self.searchDebounceNanoseconds)
      guard !Task.isCancelled, let self else { return }
      guard case .loading(let pending) = self.searchState, pending == query,
        self.trimmedSearchText == query
      else { return }
      self.startSearchRequest(query: query)
    }
  }

  private func handleSearchReturn(_ raw: String) {
    let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else {
      exitSearch(clearText: true, resign: true)
      return
    }
    searchTask?.cancel()
    searchTask = nil
    searchSeq += 1
    if !isSearchMode {
      savedCategoryOffset = collectionView.contentOffset.y
      enterSearchLayout()
    }
    displayedSearchHits = []
    displayedSearchQuery = ""
    startSearchRequest(query: query)
  }

  private func startSearchRequest(query: String) {
    guard trimmedSearchText == query, !query.isEmpty else { return }
    searchTask?.cancel()
    searchSeq += 1
    let seq = searchSeq
    searchState = .loading(query: query)
    renderSearchPresentation()
    searchTask = Task { @MainActor [weak self] in
      defer {
        if let self, seq == self.searchSeq {
          self.refreshControl.endRefreshing()
        }
      }
      do {
        let hits = try await TiebaSearchAPI.forums(keyword: query)
        guard !Task.isCancelled, let self, seq == self.searchSeq,
          self.trimmedSearchText == query
        else { return }
        let oldQuery = self.displayedSearchQuery
        self.displayedSearchHits = hits
        self.displayedSearchQuery = query
        self.searchState = hits.isEmpty ? .empty(query: query) : .results(query: query, hits: hits)
        self.renderSearchPresentation()
        if oldQuery != query {
          self.collectionView.layoutIfNeeded()
          self.collectionView.setContentOffset(CGPoint(x: 0, y: 0), animated: false)
        }
      } catch {
        guard !Task.isCancelled, let self, seq == self.searchSeq,
          self.trimmedSearchText == query
        else { return }
        if error is CancellationError { return }
        self.displayedSearchHits = []
        self.displayedSearchQuery = query
        self.searchState = .failed(query: query, message: TiebaErrorCopy.message(for: error))
        self.renderSearchPresentation()
      }
    }
  }

  private func renderSearchPresentation() {
    guard isSearchMode else { return }
    invalidateCategoryRenderSnapshot()
    switch searchState {
    case .loading:
      if displayedSearchHits.isEmpty {
        skeletonView.configure(mode: .init(rowCount: 6, showsFollowPlaceholder: false))
        skeletonView.isHidden = false
        collectionView.isHidden = true
        stateView.isHidden = true
      } else {
        skeletonView.isHidden = true
        stateView.isHidden = true
        collectionView.isHidden = false
      }
    case .results:
      skeletonView.isHidden = true
      stateView.isHidden = true
      collectionView.isHidden = false
      collectionView.reloadData()
    case .empty(let query):
      displayedSearchHits = []
      skeletonView.isHidden = true
      collectionView.isHidden = true
      stateView.state = .empty(
        image: "magnifyingglass",
        text: "没有找到「\(query)」相关的吧",
        secondary: "换个关键词试试，或清除搜索返回当前分类",
        retryTitle: "清除搜索"
      )
      stateView.isDark = TiebaChromeTheme.current.dark
      stateView.isHidden = false
    case .failed(let query, let message):
      displayedSearchHits = []
      skeletonView.isHidden = true
      collectionView.isHidden = true
      stateView.state = .error(
        message: "搜索「\(query)」失败：\(message)",
        image: "exclamationmark.triangle",
        retryTitle: "重试"
      )
      stateView.isDark = TiebaChromeTheme.current.dark
      stateView.isHidden = false
    case .idle:
      break
    }
  }

  private func resetSearchState(clearText: Bool, resign: Bool) {
    searchTask?.cancel()
    searchTask = nil
    searchSeq += 1
    let wasSearch = isSearchMode
    searchState = .idle
    displayedSearchHits = []
    displayedSearchQuery = ""
    refreshControl.endRefreshing()
    if clearText {
      searchBar.setText("", resign: resign)
    }
    if wasSearch {
      leaveSearchLayout()
    }
  }

  private func exitSearch(clearText: Bool, resign: Bool) {
    let wasSearch = isSearchMode
    resetSearchState(clearText: clearText, resign: resign)
    guard wasSearch else { return }
    renderCategoryPresentation()
    if pendingScrollToTop {
      applyPendingCategoryScroll(switching: true)
    } else {
      view.layoutIfNeeded()
      applyPendingCategoryScroll(switching: false)
      collectionView.layoutIfNeeded()
      let maxOffset = max(
        0,
        collectionView.contentSize.height - collectionView.bounds.height
          + collectionView.contentInset.bottom)
      let target = min(max(savedCategoryOffset, 0), maxOffset)
      if !collectionView.isHidden, !isUserInteracting {
        collectionView.setContentOffset(CGPoint(x: 0, y: target), animated: false)
      }
    }
  }

  // MARK: - 主题 / 字号

  func squareThemeDidChange() {
    guard isViewLoaded else { return }
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
    searchBar.applyTheme()
    filterBar.applyTheme()
    skeletonView.refreshMetrics()
    refreshControl.tintColor = TiebaSquarePalette.brandText
    for cell in collectionView.visibleCells {
      if let themed = cell as? TiebaSquareCellTheming {
        themed.applySquareTheme()
      } else if let footer = cell as? TiebaSquareFooterCell {
        footer.applyTheme()
      }
    }
  }

  private func handleTypographyChange() {
    guard isViewLoaded else { return }
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    let offset = collectionView.contentOffset.y
    searchBar.refreshFonts()
    filterBar.refreshFonts()
    skeletonView.refreshMetrics()
    view.setNeedsLayout()
    view.layoutIfNeeded()
    if !collectionView.isHidden {
      collectionView.reloadData()
      collectionView.layoutIfNeeded()
      let maxOffset = max(
        0,
        collectionView.contentSize.height - collectionView.bounds.height
          + collectionView.contentInset.bottom)
      collectionView.setContentOffset(
        CGPoint(x: 0, y: min(max(offset, 0), maxOffset)), animated: false)
    }
  }

  // MARK: - 行配置

  private func followedState(for forum: TiebaSquareAPI.SquareForum) -> Bool {
    followedOverride[forum.forumId] ?? forum.isLiked
  }

  private func configureForumCell(_ cell: TiebaSquareForumCell, at index: Int) {
    guard items.indices.contains(index) else { return }
    let forum = items[index]
    cell.configure(forum: forum, followed: followedState(for: forum), pending: followTasks[forum.forumId] != nil)
    cell.onTap = { [weak self] in
      self?.openForum(forum)
    }
    cell.onFollow = { [weak self] in
      self?.handleFollowTap(forum)
    }
  }

  private func refreshVisibleForumCells() {
    guard !isSearchMode, !collectionView.isHidden else { return }
    for indexPath in collectionView.indexPathsForVisibleItems where indexPath.section == 0 {
      guard let cell = collectionView.cellForItem(at: indexPath) as? TiebaSquareForumCell else {
        continue
      }
      configureForumCell(cell, at: indexPath.item)
    }
  }

  private func openForum(_ forum: TiebaSquareAPI.SquareForum) {
    TiebaNavigator.shared.navigate(.forum(name: forum.name, forumId: String(forum.forumId)))
  }

  private func openSearchHit(_ hit: TiebaSearchAPI.ForumHit) {
    TiebaNavigator.shared.navigate(.forum(name: hit.name))
  }

  private func handleFollowTap(_ forum: TiebaSquareAPI.SquareForum) {
    let current = items.first { $0.forumId == forum.forumId } ?? forum
    let followed = followedState(for: current)
    toggleFollow(current, follow: !followed)
  }

  // MARK: - 关注

  /// 新列表落地后用服务端关注态校正本地覆盖：只有在途关注任务保留乐观覆盖，
  /// 否则清掉覆盖并刷新回滚基线，避免覆盖永久盖住服务端的新状态。
  private func reconcileFollowState(with items: [TiebaSquareAPI.SquareForum]) {
    let present = Set(items.map(\.forumId))
    followedOverride = followedOverride.filter {
      present.contains($0.key) && followTasks[$0.key] != nil
    }
    serverLiked = serverLiked.filter { present.contains($0.key) }
    for forum in items where followTasks[forum.forumId] == nil {
      serverLiked[forum.forumId] = forum.isLiked
    }
  }

  private func toggleFollow(_ forum: TiebaSquareAPI.SquareForum, follow: Bool) {
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaSceneHaptics.fire("action-fail")
      TiebaNavigator.shared.navigate(.login)
      return
    }
    let id = forum.forumId
    // 关注写请求归属发起时的账号：切号/登出后在途任务不得落到新账号或改动新列表状态。
    let requestUID = TiebaSquareCaches.currentUID()
    if serverLiked[id] == nil { serverLiked[id] = forum.isLiked }
    let before = followedOverride[id] ?? forum.isLiked
    guard before != follow else {
      showPill(success: true, text: follow ? "已关注" : "已取消关注")
      return
    }
    followedOverride[id] = follow
    let previous = followTasks[id]
    let seq = (followSeq[id] ?? 0) + 1
    followSeq[id] = seq
    let forumName = forum.name
    let task = Task { @MainActor [weak self] in
      defer {
        if let self, self.followSeq[id] == seq {
          self.followTasks[id] = nil
          self.followSeq[id] = nil
          self.refreshVisibleForumCells()
        }
      }
      // 同一吧的请求按点按顺序串行：快速连点不会乱序落地。
      await previous?.value
      guard !Task.isCancelled, TiebaSquareCaches.currentUID() == requestUID else { return }
      do {
        // tbs 续期失败按真实错误提示；续期期间若已切号/离页被取消，不得继续写请求。
        let tbs = try await TiebaSession.requireTbs()
        try Task.checkCancellation()
        guard TiebaSquareCaches.currentUID() == requestUID else { return }
        if follow {
          _ = try await TiebaForumFeedAPI.like(
            forumId: String(id), forumName: forumName, tbs: tbs
          )
        } else {
          try await TiebaForumFeedAPI.unlike(
            forumId: String(id), forumName: forumName, tbs: tbs
          )
        }
        guard !Task.isCancelled, let self, TiebaSquareCaches.currentUID() == requestUID else {
          return
        }
        self.serverLiked[id] = follow
        guard self.followSeq[id] == seq else { return }
        TiebaSceneHaptics.fire("action-success")
        self.showPill(success: true, text: follow ? "已关注 \(forumName)" : "已取消关注")
      } catch {
        guard !Task.isCancelled, let self, TiebaSquareCaches.currentUID() == requestUID else {
          return
        }
        guard self.followSeq[id] == seq else { return }
        if self.followedOverride[id] == follow {
          let rollback = self.serverLiked[id] ?? before
          self.followedOverride[id] = rollback
        }
        TiebaSceneHaptics.fire("action-fail")
        self.showPill(success: false, text: TiebaErrorCopy.message(for: error))
      }
    }
    followTasks[id] = task
    refreshVisibleForumCells()
  }

  private func showPill(success: Bool, text: String) {
    pill.showResult(success: success, text: text)
  }
}

// MARK: - 列表数据源 / 代理

extension TiebaSquareForumListViewController: UICollectionViewDataSource, UICollectionViewDelegate {
  func numberOfSections(in collectionView: UICollectionView) -> Int {
    isSearchMode ? 1 : 2
  }

  func collectionView(
    _ collectionView: UICollectionView, numberOfItemsInSection section: Int
  ) -> Int {
    if isSearchMode {
      return section == 0 ? displayedSearchHits.count : 0
    }
    if section == 0 { return items.count }
    return footerState == nil ? 0 : 1
  }

  func collectionView(
    _ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath
  ) -> UICollectionViewCell {
    if !isSearchMode, indexPath.section == 1 {
      let cell = collectionView.dequeueReusableCell(
        withReuseIdentifier: TiebaSquareFooterCell.reuseIdentifier, for: indexPath)
      if let footer = cell as? TiebaSquareFooterCell {
        let state = footerState ?? .loading
        footer.configure(state: state) { [weak self] in self?.handleFooterTap() }
      }
      return cell
    }
    if isSearchMode {
      let cell = collectionView.dequeueReusableCell(
        withReuseIdentifier: TiebaSquareSearchForumCell.reuseIdentifier, for: indexPath)
      if let searchCell = cell as? TiebaSquareSearchForumCell,
        displayedSearchHits.indices.contains(indexPath.item)
      {
        let hit = displayedSearchHits[indexPath.item]
        searchCell.configure(hit: hit)
        searchCell.onTap = { [weak self] in self?.openSearchHit(hit) }
      }
      return cell
    }
    let cell = collectionView.dequeueReusableCell(
      withReuseIdentifier: TiebaSquareForumCell.reuseIdentifier, for: indexPath)
    if let forumCell = cell as? TiebaSquareForumCell {
      configureForumCell(forumCell, at: indexPath.item)
    }
    return cell
  }

  func collectionView(
    _ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell,
    forItemAt indexPath: IndexPath
  ) {
    guard !isSearchMode, indexPath.section == 0, !items.isEmpty else { return }
    if indexPath.item >= items.count - 4 {
      loadMore()
    }
  }

  func collectionView(
    _ collectionView: UICollectionView,
    trailingSwipeActionsConfigurationForItemAt indexPath: IndexPath
  ) -> UISwipeActionsConfiguration? {
    guard !isSearchMode, indexPath.section == 0, items.indices.contains(indexPath.item) else {
      return nil
    }
    let forum = items[indexPath.item]
    let follow = UIContextualAction(style: .normal, title: "关注") { [weak self] _, _, completion in
      self?.toggleFollow(forum, follow: true)
      completion(true)
    }
    follow.backgroundColor = UIColor(
      red: 0x1E / 255, green: 0x7F / 255, blue: 0x3A / 255, alpha: 1)
    follow.image = UIImage(systemName: "plus.circle.fill")
    let unfollow = UIContextualAction(style: .normal, title: "取关") { [weak self] _, _, completion in
      self?.toggleFollow(forum, follow: false)
      completion(true)
    }
    unfollow.backgroundColor = UIColor(
      red: 0x63 / 255, green: 0x63 / 255, blue: 0x66 / 255, alpha: 1)
    unfollow.image = UIImage(systemName: "minus.circle.fill")
    let config = UISwipeActionsConfiguration(actions: [follow, unfollow])
    config.performsFirstActionWithFullSwipe = false
    return config
  }
}

extension TiebaSquareForumListViewController: TiebaSquareReloadable, TiebaSquareThemeable {}
