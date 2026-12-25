// 吧内搜索（旧实现）：系统 UISearchBar + 排序/筛选
// 菜单（UIMenu）+ 吧维度历史 + 结果（消息行；带 pid 的直达楼中楼）。
import UIKit

final class TiebaForumSearchViewController: UIViewController, TiebaNativeScreen {
  private let forumName: String
  private let forumId: String

  /// 不要标题：搜索词在搜索框里，顶栏只留返回键 + 搜索栏（用户反馈）。
  /// 空串（而非 nil）= 显式清掉路由表的默认标题。
  var screenTitle: String? { "" }

  /// 搜索栏由导航壳统一挂到宿主 titleView（压栈落位、退栈清除）。
  var screenTitleView: UIView? { searchBarBox }

  /// 裸 UISearchBar 挂宿主 navigationItem.titleView（占满返回键与尾随项之间的
  /// 整条；外观/键盘/清空钮由系统承担），外套 TiebaSearchFieldBox 对齐返回键。
  /// ⚠️ 不用 UISearchController：iOS 26 的 .integrated 把搜索栏摆到**尾随边**
  ///（SDK 原文 "on the trailing edge"），顶栏中间空一大片（真机实证）。
  private let searchBarBox = TiebaSearchFieldBox()
  private var searchBar: UISearchBar { searchBarBox.searchBar }
  private let toolRow = TiebaForumHitAreaStackView()
  private let sortButton = TiebaForumHitTargetButton(type: .system)
  private let filterButton = TiebaForumHitTargetButton(type: .system)
  private let historyView = TiebaSearchHistoryView()
  private let list = TiebaKindListContentView()
  /// 整页发布驱动（页键 = forum-search-<seq>）：测量在后台，旧实现后到不覆盖新页。
  private lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "forum-search")
  private let stateView = TiebaStateContentView()
  private let pill = TiebaPhotoBrowserPillView()

  private var hits: [TiebaSearchAPI.PostHit] = []
  private var history: [TiebaSearchHistory.Item] = []
  private var keyword = ""
  private var hasSearched = false
  private var sortType = 1
  private var filterType = 2
  private var page = 1
  private var hasMore = false
  private var isLoading = false
  /// 翻页数据到位后等列表真正 land 再收 footer（避免 spinner 先消失、行后到）。
  private var loadMoreAwaitingLand = false
  private var requestSeq = 0
  private var isUserRefresh = false
  private var historyExpanded = true
  private var searchTask: Task<Void, Never>?
  private var historyTask: Task<Void, Never>?
  private var lastLayoutWidth: CGFloat = 0
  private var lastLayoutInsetBottom: CGFloat = -1
  private var keyboardOverlap: CGFloat = 0

  private static let maxHistory = 10
  /// 搜索结果列表上限：翻页去重后不再无限累积行模型/富文本（与吧页 200 / 帖页 400 同纪律）。
  private static let maxHits = 300

  init(name: String, forumId: String) {
    // 吧名规范形 = 不带「吧」后缀（搜索接口与历史键都按规范名）。
    let normalized = name.tiebaForumName
    self.forumName = normalized
    let trimmedId = forumId.trimmingCharacters(in: .whitespacesAndNewlines)
    self.forumId = trimmedId.isEmpty ? normalized : trimmedId
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    applyTheme()
    setupSearchBar()
    setupToolButtons()
    historyView.onSelect = { [weak self] text in self?.commit(text) }
    historyView.onDelete = { [weak self] text in self?.confirmDeleteHistory(text) }
    historyView.onClear = { [weak self] in self?.clearHistory() }
    historyView.onToggleExpand = { [weak self] in
      guard let self else { return }
      historyExpanded.toggle()
      // 展开态只是内存数据的展示开关：直接重用已加载历史，不再读盘/走异步任务。
      applyHistory(history)
    }
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.onButtonPress = { [weak self] _ in self?.runSearch(reset: true) }
    // 吧内搜索骨架：thread 卡片（旧实现同款：6 行、thread 变体）
    stateView.skeletonVariant = .thread
    stateView.skeletonCount = 6
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }

    for subview in [toolRow, historyView, list, stateView, pill] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    toolRow.axis = .horizontal
    toolRow.spacing = 12
    toolRow.alignment = .center
    toolRow.addArrangedSubview(sortButton)
    toolRow.addArrangedSubview(filterButton)
    toolRow.addArrangedSubview(UIView())
    TiebaForumReadableColumn.constrain(toolRow, in: view, horizontalInset: 16)
    TiebaForumReadableColumn.constrain(historyView, in: view)
    NSLayoutConstraint.activate([
      toolRow.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 2),
      // ≥34：大字号下按钮自增高时行高跟着长，别用定高把标题/箭头裁掉。
      toolRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 34),
      historyView.topAnchor.constraint(equalTo: toolRow.bottomAnchor),
      historyView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: toolRow.bottomAnchor),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: toolRow.bottomAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      pill.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
      pill.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.82),
      pill.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.floatingMaxWidth),
    ])
    list.isHidden = true
    stateView.isHidden = true
    let center = NotificationCenter.default
    center.addObserver(
      self,
      selector: #selector(handleKeyboardFrameChange(_:)),
      name: UIResponder.keyboardWillChangeFrameNotification,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(handleKeyboardWillHide(_:)),
      name: UIResponder.keyboardWillHideNotification,
      object: nil
    )
    refreshHistory()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // 行宽契约 = 列表宽 − 2×horizontalInset（内缩含内容列居中留白）。
    let width = list.bounds.width - list.horizontalInset * 2
    if width.isFinite, width > 0, abs(width - lastLayoutWidth) > 0.5 {
      lastLayoutWidth = width
      driver.updateWidth(width)
    }
    applyListBottomInset()
  }

  /// 结果列表同样不自动避让键盘：重新点搜索框编辑时，末行要能滚到键盘上方；
  /// 历史区自己有键盘处理，这里只管结果列表（iPad 浮动键盘不按遮挡计）。
  private func applyListBottomInset() {
    let insetBottom = max(view.safeAreaInsets.bottom, keyboardOverlap) + 16
    guard abs(insetBottom - lastLayoutInsetBottom) > 0.5 else { return }
    lastLayoutInsetBottom = insetBottom
    list.contentInsetBottom = insetBottom
    list.collectionView.verticalScrollIndicatorInsets = UIEdgeInsets(
      top: 0, left: 0, bottom: insetBottom, right: 0
    )
  }

  @objc private func handleKeyboardFrameChange(_ note: Notification) {
    guard isViewLoaded, view.window != nil,
          let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
    else { return }
    let converted = view.convert(frame, from: nil)
    let docked = converted.maxY >= view.bounds.maxY - 1
      && converted.maxX > view.bounds.minX && converted.minX < view.bounds.maxX
    keyboardOverlap = docked ? max(0, view.bounds.maxY - converted.minY) : 0
    applyListBottomInset()
  }

  @objc private func handleKeyboardWillHide(_ note: Notification) {
    guard isViewLoaded else { return }
    keyboardOverlap = 0
    applyListBottomInset()
  }

  private func applyTheme() {
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    list.palette = TiebaChromePalette.listPalette()
    stateView.isDark = TiebaChromeTheme.current.dark
  }

  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    applyTheme()
    rebuildMenus()
    if hasSearched, !hits.isEmpty {
      driver.publishTypedRows(fresh: false) { [weak self] in self?.makeTypedRows() ?? [] }
    }
    (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isMovingFromParent || isBeingDismissed else { return }
    searchTask?.cancel()
    historyTask?.cancel()
  }

  isolated deinit {
    searchTask?.cancel()
    historyTask?.cancel()
    NotificationCenter.default.removeObserver(self)
  }

  // MARK: - 顶部控件

  /// 搜索栏挂宿主 navigationItem.titleView（本屏 chrome = .standard，宿主由导航壳落位）。
  private func setupSearchBar() {
    searchBar.delegate = self
    searchBar.placeholder = "搜索吧内帖子..."
    searchBar.accessibilityLabel = "吧内搜索"
    searchBar.returnKeyType = .search
    searchBar.autocorrectionType = .no
  }

  private func setupToolButtons() {
    for button in [sortButton, filterButton] {
      var config = UIButton.Configuration.tinted()
      config.image = UIImage(systemName: "chevron.down")
      config.imagePlacement = .trailing
      config.imagePadding = 4
      config.cornerStyle = .capsule
      config.buttonSize = .small
      button.configuration = config
      button.showsMenuAsPrimaryAction = true
    }
    rebuildMenus()
  }

  private func rebuildMenus() {
    let sorts: [(value: Int, title: String)] = [(1, "按时间"), (2, "按相关性")]
    let filters: [(value: Int, title: String)] = [(2, "全部"), (1, "仅主题贴")]
    sortButton.menu = UIMenu(children: sorts.map { option in
      UIAction(title: option.title, state: sortType == option.value ? .on : .off) { [weak self] _ in
        guard let self, sortType != option.value else { return }
        sortType = option.value
        rebuildMenus()
        if hasSearched {
          isUserRefresh = false
          runSearch(reset: true)
        }
      }
    })
    filterButton.menu = UIMenu(children: filters.map { option in
      UIAction(title: option.title, state: filterType == option.value ? .on : .off) { [weak self] _ in
        guard let self, filterType != option.value else { return }
        filterType = option.value
        rebuildMenus()
        if hasSearched {
          isUserRefresh = false
          runSearch(reset: true)
        }
      }
    })
    var sortConfig = sortButton.configuration
    let sortTitle = sorts.first { $0.value == sortType }?.title ?? "排序"
    sortConfig?.title = sortTitle
    sortConfig?.image = UIImage(systemName: "arrow.up.arrow.down")
    sortButton.configuration = sortConfig
    sortButton.accessibilityLabel = "排序方式"
    sortButton.accessibilityValue = sortTitle
    sortButton.accessibilityHint = "打开排序菜单"
    var filterConfig = filterButton.configuration
    let filterTitle = filters.first { $0.value == filterType }?.title ?? "筛选"
    filterConfig?.title = filterTitle
    filterConfig?.image = UIImage(systemName: "line.3.horizontal.decrease.circle")
    filterButton.configuration = filterConfig
    filterButton.accessibilityLabel = "筛选范围"
    filterButton.accessibilityValue = filterTitle
    filterButton.accessibilityHint = "打开筛选菜单"
  }

  // MARK: - 历史

  private func applyHistory(_ items: [TiebaSearchHistory.Item]) {
    history = items
    historyView.configure(
      suggestions: [],
      history: items,
      expanded: historyExpanded,
      emptyText: forumName.isEmpty ? "搜索本吧帖子" : "搜索\(forumName)吧内帖子"
    )
  }

  private func refreshHistory() {
    historyTask?.cancel()
    let forumId = self.forumId
    historyTask = Task { @MainActor [weak self] in
      let items = await TiebaSearchHistory.loadAsync(
        forumId: forumId,
        limit: Self.maxHistory
      )
      guard !Task.isCancelled, let self else { return }
      self.applyHistory(items)
    }
  }

  private func confirmDeleteHistory(_ text: String) {
    let alert = UIAlertController(
      title: "删除搜索历史",
      message: "确定删除“\(text)”？",
      preferredStyle: .alert
    )
    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
    alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
      guard let self else { return }
      historyTask?.cancel()
      let forumId = self.forumId
      historyTask = Task { @MainActor [weak self] in
        let items = await TiebaSearchHistory.removeAsync(
          keyword: text,
          forumId: forumId,
          limit: Self.maxHistory
        )
        guard !Task.isCancelled, let self else { return }
        self.applyHistory(items)
      }
    })
    present(alert, animated: true)
  }

  private func clearHistory() {
    TiebaSceneHaptics.fire("destructive")
    historyTask?.cancel()
    let forumId = self.forumId
    historyTask = Task { @MainActor [weak self] in
      await TiebaSearchHistory.clearAsync(forumId: forumId)
      guard !Task.isCancelled, let self else { return }
      // 以落库后的真实列表为准：写盘失败时不能假装已清空（与全站搜索页同口径）。
      let items = await TiebaSearchHistory.loadAsync(forumId: forumId, limit: Self.maxHistory)
      guard !Task.isCancelled else { return }
      self.applyHistory(items)
      if items.isEmpty {
        UIAccessibility.post(notification: .announcement, argument: "搜索历史已清空")
      } else {
        self.pill.showResult(success: false, text: "清空搜索历史失败，请重试")
      }
    }
  }

  // MARK: - 搜索

  /// 清空输入/取消搜索：取消在途搜索并回到历史态，旧结果不再残留。
  private func resetForClearedQuery() {
    searchTask?.cancel()
    searchTask = nil
    requestSeq += 1
    isLoading = false
    loadMoreAwaitingLand = false
    isUserRefresh = false
    list.endRefreshing()
    keyword = ""
    hasSearched = false
    hits = []
    hasMore = false
    page = 1
    list.footerState = .none
    list.isHidden = true
    stateView.isHidden = true
    historyView.isHidden = false
    applyHistory(history)
  }

  private func commit(_ text: String) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      // 纯空白提交等同于清空：回历史态，不能留着上一轮关键词的结果和搜索框空白。
      searchBar.text = ""
      resetForClearedQuery()
      return
    }
    searchBar.text = trimmed
    searchBar.resignFirstResponder()
    keyword = trimmed
    hasSearched = true
    isUserRefresh = false
    historyView.isHidden = true
    list.isHidden = true
    stateView.isHidden = true
    (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
    runSearch(reset: true)
    // 历史写盘（3 条写 + 重读）不在主线程同步跑；回来后只更内存副本。
    // 走 historyTask 跟踪：清空/删除/离页可取消，避免晚到的旧写结果覆盖新历史。
    historyTask?.cancel()
    let forumId = self.forumId
    historyTask = Task { @MainActor [weak self] in
      let items = await TiebaSearchHistory.append(
        keyword: trimmed,
        forumId: forumId,
        limit: Self.maxHistory
      )
      guard !Task.isCancelled, let self else { return }
      self.applyHistory(items)
    }
  }

  private func showState(_ state: TiebaState) {
    stateView.state = state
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

  private func runSearch(reset: Bool) {
    guard !forumName.isEmpty else {
      isUserRefresh = false
      isLoading = false
      loadMoreAwaitingLand = false
      list.endRefreshing()
      if !reset { list.footerState = hasMore ? .more : .none }
      if reset {
        showState(.custom(
          image: "exclamationmark.triangle",
          text: "无法搜索",
          secondary: "缺少吧名，无法搜索",
          buttons: []
        ))
      }
      return
    }
    guard !keyword.isEmpty else {
      if !reset { list.footerState = hasMore ? .more : .none }
      return
    }
    // 新搜索/切排序筛选/切 tab 都作废旧请求（取消 + 代际双保险），避免旧响应落地。
    searchTask?.cancel()
    if reset {
      loadMoreAwaitingLand = false
      if list.footerState == .loading { list.footerState = hasMore ? .more : .none }
    }
    // 下一页页码只在成功后提交：失败不回退就会跳过一页（page 保持原值可重试）。
    let requestPage = reset ? 1 : page + 1
    requestSeq += 1
    let seq = requestSeq
    let keyword = self.keyword
    let forumName = self.forumName
    let sortType = self.sortType
    let filterType = self.filterType
    let userInitiated = isUserRefresh
    // 下拉刷新失败不能把已有结果擦掉：有内容时保留旧结果，成功再整体替换。
    let keepsExistingHits = reset && userInitiated && !hits.isEmpty
    isLoading = true
    if reset, !keepsExistingHits {
      hits = []
      driver.publishTypedRows(fresh: true, makeRows: { [weak self] in self?.makeTypedRows() ?? [] })
      showState(.loading)
    }
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if seq == self.requestSeq {
          // 翻页成功时 isLoading 保持到真正 land（onLanded 收口），避免测量期再次触底重发。
          if !self.loadMoreAwaitingLand { self.isLoading = false }
          self.list.endRefreshing()
          self.isUserRefresh = false
        }
      }
      do {
        let result = try await TiebaSearchAPI.posts(
          keyword: keyword,
          forumName: forumName,
          page: requestPage,
          sortType: sortType,
          filterType: filterType
        )
        guard seq == self.requestSeq, !Task.isCancelled else { return }
        let visible = Self.filteredHits(result.hits)
        let merged: [TiebaSearchAPI.PostHit]
        if reset {
          merged = Self.dedupedHits(visible, existing: [])
        } else {
          // 翻页必须保留已加载的前几页，只在尾部追加上去重后的新命中。
          merged = self.hits + Self.dedupedHits(visible, existing: self.hits)
        }
        let capped = merged.count >= Self.maxHits
        self.hits = capped ? Array(merged.prefix(Self.maxHits)) : merged
        self.page = requestPage
        // 翻页空页直接收口，避免 has_more 失真时触底循环请求；到上限也收口。
        self.hasMore = !capped && result.hasMore && (reset || !result.hits.isEmpty)
        if !reset { self.loadMoreAwaitingLand = true }
        self.driver.publishTypedRows(
          fresh: true,
          onLanded: { [weak self] in
            guard let self, seq == self.requestSeq else { return }
            if !reset {
              self.loadMoreAwaitingLand = false
              self.isLoading = false
            }
            self.list.footerState = self.hasMore ? .more : .none
          },
          makeRows: { [weak self] in self?.makeTypedRows() ?? [] }
        )
        // 编辑中（用户重新聚焦搜索框）：结果先留在后台，别把历史区顶成列表/空态，
        // 结束编辑后由 searchBarTextDidEndEditing 统一呈现。
        let editing = self.searchBar.isFirstResponder
        if self.hits.isEmpty {
          if !editing {
            self.showState(.empty(
              image: "doc.text.magnifyingglass",
              text: "未找到相关内容",
              secondary: "换个关键词试试吧"
            ))
            if reset {
              UIAccessibility.post(notification: .announcement, argument: "未找到相关内容")
            }
          }
        } else {
          if editing {
            self.historyView.isHidden = false
          } else {
            self.showList()
          }
          if userInitiated { TiebaSceneHaptics.fire("toggle") }
          if reset {
            UIAccessibility.post(
              notification: .announcement,
              argument: userInitiated ? "刷新完成" : "找到 \(self.hits.count) 条结果"
            )
          }
        }
      } catch {
        guard seq == self.requestSeq, !Task.isCancelled else { return }
        let message = TiebaErrorCopy.isOffline(error)
          ? "网络不可用，请检查连接后重试"
          : TiebaErrorCopy.message(for: error)
        if self.hits.isEmpty {
          self.showState(.error(
            message: message,
            image: "exclamationmark.triangle"
          ))
        } else {
          // 翻页失败保留可点重试页脚；刷新失败保留旧结果不擦除，只复位页脚并提示。
          self.loadMoreAwaitingLand = false
          self.isLoading = false
          self.list.footerState = reset ? (self.hasMore ? .more : .none) : .retry
          self.pill.showResult(success: false, text: message)
        }
      }
    }
    searchTask = task
  }

  private func loadMore() {
    guard hasMore, !isLoading, hits.count < Self.maxHits else { return }
    list.footerState = .loading
    runSearch(reset: false)
  }

  /// 与全站搜索/吧页同一口径：落地前过滤屏蔽词与屏蔽用户，避免搜索结果绕过屏蔽。
  private static func filteredHits(
    _ hits: [TiebaSearchAPI.PostHit]
  ) -> [TiebaSearchAPI.PostHit] {
    let filter = TiebaPostBlockFilter.load()
    let hasContentFilter = !filter.isEmpty
    let hasUserFilter = !filter.users.isEmpty
    guard hasContentFilter || hasUserFilter else { return hits }
    return hits.filter { hit in
      if hasUserFilter, filter.isUserBlocked(uid: "", name: hit.row.name) { return false }
      if hasContentFilter {
        let text = "\(hit.row.threadTitle) \(hit.row.content)"
        if filter.isContentBlocked(text.strippedEmoji) { return false }
      }
      return true
    }
  }

  /// 跨页按 (threadId, postId) 去重：搜索翻页偏移漂移时服务端会重复下发同一条。
  private static func dedupedHits(
    _ incoming: [TiebaSearchAPI.PostHit],
    existing: [TiebaSearchAPI.PostHit]
  ) -> [TiebaSearchAPI.PostHit] {
    var seen = Set<String>()
    for hit in existing {
      seen.insert("\(hit.threadId)\u{1F}\(hit.postId)")
    }
    return incoming.filter { hit in
      if hit.threadId.isEmpty, hit.postId.isEmpty { return true }
      return seen.insert("\(hit.threadId)\u{1F}\(hit.postId)").inserted
    }
  }

  // MARK: - 发布行

  private func makeTypedRows() -> [TiebaTypedKindRow] {
    let colors = TiebaTypedSimpleRowColors.currentTheme()
    return hits.map { hit in
      var row = hit.row
      row.colors = colors
      return .simple(row)
    }
  }

  // MARK: - 事件

  private func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, _, _):
      guard hits.indices.contains(index) else { return }
      openPost(hits[index])
    case .reachEnd, .footerTap:
      loadMore()
    case .refreshRequested:
      isUserRefresh = true
      runSearch(reset: true)
    default:
      break
    }
  }

  /// 带 pid 的结果直达楼中楼；无 pid 退化进主帖。
  /// 「上一级回复」卡由楼中楼自身的 floorPost 提供（服务端随响应下发），
  /// 不再需要旧实现的父帖缓存快照。
  private func openPost(_ hit: TiebaSearchAPI.PostHit) {
    guard !hit.threadId.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    // 回复命中（type=2）→ 带 pid 直达楼中楼；主贴命中（type=1，pid 只是代表楼）
    // 必须进帖子页，否则整帖被套进楼中楼的"回复"外壳（用户实证）。
    if hit.isReply, !hit.postId.isEmpty {
      TiebaNavigator.shared.navigate(
        .subposts(
          threadId: hit.threadId,
          postId: hit.postId,
          forumId: forumId,
          floor: hit.floor > 0 ? hit.floor : nil,
          threadAuthorId: "",
          forumName: forumName,
          threadTitle: ""
        )
      )
      return
    }
    TiebaNavigator.shared.navigate(.thread(id: hit.threadId))
  }
}

// MARK: - UISearchBarDelegate

extension TiebaForumSearchViewController: UISearchBarDelegate {
  func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
    // 系统清空钮/删光文本 = 回到历史态；否则旧结果会挂在空搜索框下，且关键词仍可被重发。
    if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
       hasSearched || !keyword.isEmpty {
      resetForClearedQuery()
    }
  }

  func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
    // 取消按钮：与全站搜索页同口径（裸 UISearchBar 默认不显示），否则下面
    // searchBarCancelButtonClicked 的「空文本返回 / 清空」两个分支永远不可达。
    searchBar.showsCancelButton = true
    // 提交搜索时 commit 把历史区 isHidden=true，此后无任何代码置回——重新聚焦即恢复入口，
    // 否则改词/清空/失败重试都再也拿不回「全部/收起/清空」。
    historyView.isHidden = false
    list.isHidden = true
    stateView.isHidden = true
  }

  func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
    searchBar.showsCancelButton = false
    // 收起键盘：搜过就回结果（历史区让位），没搜过就留在历史区。
    if hasSearched {
      historyView.isHidden = true
      // 最后一次发布是 0 行页时 showList() 的 reveal 会永远挂在 pendingReveal 上（列表/空态/历史
      // 三者全隐藏 ⇒ 整页空白，只能靠再次聚焦脱身），这里按命中数直接给空态。
      if hits.isEmpty {
        showState(.empty(
          image: "doc.text.magnifyingglass",
          text: "未找到相关内容",
          secondary: "换个关键词试试吧"
        ))
      } else {
        showList()
      }
    }
  }

  func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
    searchBar.resignFirstResponder()
    commit(searchBar.text ?? "")
  }

  func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
    if (searchBar.text ?? "").isEmpty {
      searchBar.resignFirstResponder()
      TiebaNavigator.shared.goBack()
      return
    }
    searchBar.text = ""
    // 先清搜索态再收键盘：resign 触发的 didEndEditing 不会再拿旧结果把列表顶回来。
    resetForClearedQuery()
    searchBar.resignFirstResponder()
  }
}

/// 保持 34pt 视觉高度但命中区纵向扩到 44pt 的工具条容器。
private final class TiebaForumHitAreaStackView: UIStackView {
  var minimumHitHeight: CGFloat = 44

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return false }
    let extra = max((minimumHitHeight - bounds.height) / 2, 0)
    return bounds.insetBy(dx: 0, dy: -extra).contains(point)
  }
}
