// 浏览记录：页内下划线分段（贴子记录 / 经过贴吧）+ 右上角清除全部 +
// 日期分组（今天/昨天/更早）的连续 feed 行列表；左滑删除走系统
// UISwipeActionsConfiguration，图片长按菜单（保存/分享照片）+ 原生查看器。
//
// 数据 = 全 App 唯一 SQLite 的 visit_history 表（TiebaVisitHistoryStore）；
// 帖记录的多图 / 作者信息按可见区间懒回填（pbPage），只补空字段写回 DB。
import UIKit

final class TiebaHistoryViewController: UIViewController, TiebaNativeScreen {
  var screenTitle: String? { "浏览记录" }

  private let list = TiebaKindListContentView()
  private let topBar = UIView()
  private let segmented = TiebaProfileUnderlineSegmentedControl(items: [
    TiebaProfileUnderlineSegmentedControl.Item(title: "贴子记录", value: "thread"),
    TiebaProfileUnderlineSegmentedControl.Item(title: "经过贴吧", value: "forum"),
  ])
  private let topHairline = TiebaProfileHairlineView()
  private let stateView = UIContentUnavailableView(configuration: .loading())
  /// 首屏浏览记录骨架（与列表同构：日期小标题 + feed 卡片行）。
  private let skeletonView = TiebaHistorySkeletonView()
  private let emptyHost = TiebaHistoryEmptyHostView()
  private let emptyView = TiebaProfileEmptyStateView()
  private lazy var clearItem: UIBarButtonItem = {
    let item = UIBarButtonItem(
      image: UIImage(
        systemName: "trash",
        withConfiguration: UIImage.SymbolConfiguration(
          pointSize: TiebaDesignSystem.Typography.body, weight: .regular)),
      style: .plain,
      target: self,
      action: #selector(handleClearAll)
    )
    item.accessibilityLabel = "清除全部记录"
    item.isEnabled = false
    return item
  }()
  var screenRightBarItems: [UIBarButtonItem]? { [clearItem] }

  private var topBarHeight: NSLayoutConstraint?
  private var contentSizeRegistration: UITraitChangeRegistration?
  private var appearanceObservation: TiebaPreferenceObservation?

  /// "thread" | "forum"
  private var activeTab: String
  private var entries: [TiebaHistoryEntry] = []
  /// 页面行 = 行字典 + 该行指向的条目（分组标题行/占位行为 nil）。单一数组，
  /// 下标与 rows 一一对应，不再维护平行数组（两处更新漏一处会错位半屏）。
  private struct HistoryBackfill: Sendable {
    let mediaList: [TiebaTypedFeedMedia]
    let forumAvatar: String
  }
  private struct PageRow {
    let row: TiebaTypedKindRow
    let entry: TiebaHistoryEntry?
  }
  private var pageRows: [PageRow] = []
  private var expandedKeys: Set<String> = []
  private var backfillExtra: [String: HistoryBackfill] = [:]
  private var backfillBusy: Set<String> = []
  private var backfillFailedAt: [String: Int] = [:]
  /// 回填任务队列（最多 2 并发）与停留防抖：避免可见行逐个发整帖请求的风暴。
  private var backfillPending: [TiebaHistoryEntry] = []
  private var backfillPendingIds: Set<String> = []
  private var backfillActive = 0
  private let backfillMaxConcurrency = 2
  private var backfillTasks: [String: Task<Void, Never>] = [:]
  private var backfillDebounceTask: Task<Void, Never>?
  private var backfillEpoch = 0
  /// 批量更新后的合并重推（多个回填/头像补齐合并成一次 rebuild+publish）。
  private var coalescedRepublishWork: DispatchWorkItem?
  private var loadSeq = 0
  /// 列表读取任务：新 reload 取消旧任务；离屏/deinit 取消，避免返回后仍被网络任务持有。
  private var reloadTask: Task<Void, Never>?
  /// 行页发布（页键守卫 + 整页后台测量都收敛在 driver）。
  private lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "history")
  private var isLoadingRows = true
  /// 离屏取消在途加载后：回来补拉一次，避免列表停在旧数据/刷新控件转圈。
  private var reloadInterrupted = false
  /// 当前展示态（骨架 / 列表 / 错态）与交接代际：状态切换只经由 `setPresentation`，
  /// 新视图先淡入盖住旧视图、完成时才隐藏旧视图，杜绝同帧全隐藏的白屏闪烁。
  private enum Presentation {
    case loading
    case list
    case error
  }
  private var presentedState: Presentation = .list
  private var presentationGeneration = 0

  /// 左滑删除（系统 UISwipeActionsConfiguration）。
  private static let swipeActions: [[String: Any]] = [[
    "action": "delete", "title": "删除", "icon": "trash",
    "destructive": true, "backgroundColor": "#FF3B30",
  ]]

  init(tab: String) {
    self.activeTab = tab == "forum" ? "forum" : "thread"
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaListAppearance.pageBackground
    applyPalette()
    buildTopBar()
    configureEmptyState()
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    list.swipeActions = Self.swipeActions
    stateView.isHidden = true
    skeletonView.isHidden = true
    emptyHost.isHidden = true
    topBar.addSubview(topHairline)
    emptyHost.addSubview(emptyView)
    NSLayoutConstraint.activate([
      topHairline.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
      topHairline.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
      topHairline.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
      emptyView.leadingAnchor.constraint(equalTo: emptyHost.leadingAnchor),
      emptyView.trailingAnchor.constraint(equalTo: emptyHost.trailingAnchor),
      emptyView.topAnchor.constraint(equalTo: emptyHost.topAnchor),
      emptyView.bottomAnchor.constraint(equalTo: emptyHost.bottomAnchor),
    ])
    for subview in [topBar, list, stateView, skeletonView, emptyHost] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    NSLayoutConstraint.activate([
      topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: topBar.bottomAnchor),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: list.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: list.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: list.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: list.bottomAnchor),
      skeletonView.leadingAnchor.constraint(equalTo: list.leadingAnchor),
      skeletonView.trailingAnchor.constraint(equalTo: list.trailingAnchor),
      skeletonView.topAnchor.constraint(equalTo: list.topAnchor),
      skeletonView.bottomAnchor.constraint(equalTo: list.bottomAnchor),
      emptyHost.leadingAnchor.constraint(equalTo: list.leadingAnchor),
      emptyHost.trailingAnchor.constraint(equalTo: list.trailingAnchor),
      emptyHost.topAnchor.constraint(equalTo: list.topAnchor),
      emptyHost.bottomAnchor.constraint(equalTo: list.bottomAnchor),
    ])
    // Dynamic Type：顶栏分段与行高/行字体一起重排。
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaHistoryViewController, _: UITraitCollection) in
      controller.handleContentSizeChange()
    }
    appearanceObservation = TiebaPreferenceChange.observe(keys: [
      TiebaListAppearance.key,
      TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey, TiebaTypography.followsBodyKey,
    ]) { [weak self] in
      self?.handleContentSizeChange()
    }
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleAppDidEnterBackground),
      name: UIApplication.didEnterBackgroundNotification,
      object: nil
    )
    reload()
  }

  @objc private func handleAppDidEnterBackground() {
    // 后台取消投机回填请求；可见内容已在本地，回前台后滚动会重新排队。
    cancelBackfill()
  }

  private func handleContentSizeChange() {
    guard isViewLoaded else { return }
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    segmented.refreshTypography()
    updateTopBarHeight()
    view.setNeedsLayout()
    guard !isLoadingRows else { return }
    let anchor = captureListAnchor()
    rebuildRows()
    publish(fresh: true, onLanded: { [weak self] in
      guard let self else { return }
      DispatchQueue.main.async { self.restoreListAnchor(anchor) }
    })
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

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    // 上次离屏把加载任务取消了：仍停在加载态/有中断的刷新时回来补拉一次。
    if (isLoadingRows || reloadInterrupted), reloadTask == nil {
      reloadInterrupted = false
      reload()
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if reloadTask != nil { reloadInterrupted = true }
    reloadTask?.cancel()
    reloadTask = nil
    list.endRefreshing()
    cancelBackfill()
  }

  isolated deinit {
    NotificationCenter.default.removeObserver(self)
    reloadTask?.cancel()
    backfillDebounceTask?.cancel()
    for task in backfillTasks.values { task.cancel() }
    coalescedRepublishWork?.cancel()
  }

  /// 顶部内白 = Space.xxs（列表已在顶栏之下，不再叠加安全区）；
  /// 底部 = insets.bottom + Space.l，保证末行能滚到悬浮底栏之上。
  private func applyInsets() {
    let top = TiebaDesignSystem.Space.xxs
    let bottom = view.safeAreaInsets.bottom + TiebaDesignSystem.Space.l
    list.contentInsetTop = top
    list.contentInsetBottom = bottom
    let indicatorInsets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
    if list.collectionView.verticalScrollIndicatorInsets != indicatorInsets {
      list.collectionView.verticalScrollIndicatorInsets = indicatorInsets
    }
  }

  private func buildTopBar() {
    segmented.setSelectedIndex(activeTab == "forum" ? 1 : 0, animated: false)
    segmented.onSelect = { [weak self] index in
      guard let self else { return }
      self.segmented.setSelectedIndex(index, animated: true)
      self.switchTab(index == 1 ? "forum" : "thread")
    }
    segmented.translatesAutoresizingMaskIntoConstraints = false
    topBar.addSubview(segmented)
    let contentGuide = UILayoutGuide()
    topBar.addLayoutGuide(contentGuide)
    let height = topBar.heightAnchor.constraint(
      equalToConstant: segmented.barHeight + TiebaProfileMetrics.hairline)
    topBarHeight = height
    NSLayoutConstraint.activate([
      contentGuide.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
      contentGuide.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaProfileMetrics.contentMaxWidth),
      contentGuide.leadingAnchor.constraint(
        greaterThanOrEqualTo: topBar.leadingAnchor, constant: TiebaProfileMetrics.pageMargin),
      contentGuide.trailingAnchor.constraint(
        lessThanOrEqualTo: topBar.trailingAnchor, constant: -TiebaProfileMetrics.pageMargin),

      segmented.leadingAnchor.constraint(equalTo: contentGuide.leadingAnchor),
      segmented.trailingAnchor.constraint(equalTo: contentGuide.trailingAnchor),
      segmented.topAnchor.constraint(equalTo: topBar.topAnchor),
      segmented.bottomAnchor.constraint(
        equalTo: topBar.bottomAnchor, constant: -TiebaProfileMetrics.hairline),
      height,
    ])
    let fillWidth = contentGuide.widthAnchor.constraint(
      equalTo: topBar.widthAnchor, constant: -TiebaProfileMetrics.pageMargin * 2)
    fillWidth.priority = UILayoutPriority(999)
    fillWidth.isActive = true
  }

  private func updateTopBarHeight() {
    guard isViewLoaded else { return }
    topBarHeight?.constant = segmented.barHeight + TiebaProfileMetrics.hairline
  }

  private func configureEmptyState() {
    if activeTab == "thread" {
      emptyView.configure(
        icon: "clock.arrow.circlepath",
        title: "还没有浏览记录",
        subtitle: "浏览过的帖子会出现在这里",
        buttonTitle: "去逛动态",
        buttonImage: "square.grid.2x2",
        buttonStyle: .primary
      ) {
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.selectTab(1)
      }
    } else {
      emptyView.configure(
        icon: "building.2",
        title: "还没有逛吧记录",
        subtitle: "访问过的贴吧会出现在这里",
        buttonTitle: "去逛动态",
        buttonImage: "square.grid.2x2",
        buttonStyle: .primary
      ) {
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.selectTab(1)
      }
    }
  }

  // MARK: - 数据

  @objc private func reload() {
    // 新代际：取消旧加载任务（旧回包也会被 loadSeq/取消态拦下）。
    reloadTask?.cancel()
    reloadTask = nil
    loadSeq += 1
    let seq = loadSeq
    let tab = activeTab
    cancelBackfill()
    isLoadingRows = entries.isEmpty
    if isLoadingRows {
      // 首次加载且无记录：骨架（同形日期标题 + feed 卡片）
      setPresentation(.loading, animated: true)
    } else {
      setPresentation(.list, animated: false)
      rebuildRows()
      publish(fresh: driver.pageKey.isEmpty)
    }
    reloadTask = Task { @MainActor [weak self] in
      do {
        let items = try await TiebaVisitHistoryStore.list(type: tab)
        guard let self, !Task.isCancelled, seq == self.loadSeq, tab == self.activeTab else { return }
        self.reloadTask = nil
        self.entries = items
        self.isLoadingRows = false
        self.list.endRefreshing()
        self.syncClearItem()
        self.rebuildRows()
        // 新页真正落地后再让位：避免切分段时旧分段残留行先被 reveal 出来。
        self.publish(fresh: true, onLanded: { [weak self] in
          guard let self else { return }
          self.list.revealWhenReady {
            self.setPresentation(.list, animated: true)
          }
        })
        self.ensureAvatars()
      } catch {
        guard let self, !Task.isCancelled, seq == self.loadSeq, tab == self.activeTab else { return }
        self.reloadTask = nil
        self.isLoadingRows = false
        self.list.endRefreshing()
        self.syncClearItem()
        // 已有数据时保留列表（原页 error 只在 history.length == 0 时整屏显示）；
        // 空态由带页面上下文的空态层承担，不把整屏顶成"加载失败"。
        if self.entries.isEmpty {
          self.showErrorState(TiebaErrorCopy.message(for: error))
        } else {
          self.setPresentation(.list, animated: false)
          // 已有内容时保留列表，但要给出失败反馈（下拉可重试）。
          let message = TiebaErrorCopy.message(for: error)
          TiebaStatusPill.shared.show(
            message: TiebaErrorCopy.isOffline(error) ? "网络不可用，请检查连接后重试" : message,
            style: .error,
            in: self.view
          )
        }
      }
    }
  }

  /// 右上角「清除全部」可用性：仅当记录非空时启用（确认/清空逻辑保留）。
  private func syncClearItem() {
    let enabled = !entries.isEmpty
    guard clearItem.isEnabled != enabled else { return }
    clearItem.isEnabled = enabled
    (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
  }

  /// 条目 → 页面行（分组标题行 + 数据行，同一数组里各自带条目引用）。
  private func rebuildRows() {
    var built: [PageRow] = []
    for section in grouped(entries) {
      built.append(PageRow(row: sectionRow(section.title), entry: nil))
      for entry in section.items {
        built.append(PageRow(row: entryRow(entry), entry: entry))
      }
    }
    pageRows = built
    syncEmptyHost()
  }

  private func grouped(_ items: [TiebaHistoryEntry]) -> [(title: String, items: [TiebaHistoryEntry])] {
    let calendar = Calendar.current
    let now = Date()
    let todayStart = calendar.startOfDay(for: now).timeIntervalSince1970 * 1000
    // 用日历减一天而不是固定 86_400_000：夏令时切换日昨天不是 24 小时前，
    // 固定差值会把昨天 0 点后的记录误分到「更早」（或把前天末尾算进「昨天」）。
    let yesterdayDate = calendar.date(byAdding: .day, value: -1, to: now) ?? now
    let yesterdayStart = calendar.startOfDay(for: yesterdayDate).timeIntervalSince1970 * 1000
    var today: [TiebaHistoryEntry] = []
    var yesterday: [TiebaHistoryEntry] = []
    var earlier: [TiebaHistoryEntry] = []
    for item in items {
      if item.timestamp >= todayStart {
        today.append(item)
      } else if item.timestamp >= yesterdayStart {
        yesterday.append(item)
      } else {
        earlier.append(item)
      }
    }
    return [("今天", today), ("昨天", yesterday), ("更早", earlier)]
      .filter { !$0.1.isEmpty }
      .map { (title: $0.0, items: $0.1) }
  }

  /// 分组标题行（12/600/16、上 Space.s 下 Space.xs、无色条），弱文字轻量分组。
  private func sectionRow(_ title: String) -> TiebaTypedKindRow {
    .simple(TiebaTypedSimpleRow(
      variant: .section,
      a11y: title,
      title: title,
      marginH: TiebaDesignSystem.Space.m,
      marginTop: TiebaDesignSystem.Space.s,
      marginBottom: TiebaDesignSystem.Space.xs,
      dotWidth: 0,
      dotHeight: 0,
      dotSpacing: 0,
      titleSize: TiebaDesignSystem.Typography.meta,
      titleWeight: 600,
      titleLineHeight: 16
    ))
  }

  private func entryRow(_ entry: TiebaHistoryEntry) -> TiebaTypedKindRow {
    let extra = entry.threadId.isEmpty ? nil : backfillExtra[entry.threadId]
    let media = extra?.mediaList ?? []
    let cachedAvatar = TiebaForumAvatarCache.shared.cached(
      key: TiebaForumAvatarCache.key(forumId: entry.forumId, forumName: entry.forumName) ?? ""
    )
    let isForumRow = entry.type == "forum"
    let item = TiebaTypedFeedItem(
      id: isForumRow ? "forum-\(entry.id)" : entry.id,
      threadId: isForumRow ? "" : entry.threadId,
      title: isForumRow ? "" : entry.title,
      abstractText: "",
      forumId: entry.forumId,
      forumName: isForumRow ? "" : entry.forumName,
      forumAvatar: isForumRow ? "" : (extra?.forumAvatar ?? cachedAvatar),
      authorName: isForumRow ? (entry.forumName.isEmpty ? "未知" : entry.forumName) : entry.authorName,
      authorPortrait: isForumRow ? (entry.avatar.isEmpty ? cachedAvatar : entry.avatar) : entry.authorPortrait,
      lastTime: entry.timestamp,
      // 吧行与帖行统一按访问时间展示相对时间（meta 行「· 刚刚」），不再用无意义副标题。
      createTime: entry.timestamp,
      mediaList: media,
      showForumPill: !isForumRow
    )
    let options = TiebaTypedFeedRowOptions.current(
      closeMenuOptions: [],
      imageContextMenu: !isForumRow,
      cardContextMenu: false,
      hideActions: true
    )
    return .feed(TiebaTypedFeedRowInput(
      item: item,
      options: options,
      expanded: expandedKeys.contains(entryKey(entry)),
      timeType: "create",
      flushContent: true
    ))
  }

  private func entryKey(_ entry: TiebaHistoryEntry) -> String {
    "\(entry.type)-\(entry.threadId.isEmpty ? entry.forumName : entry.threadId)-\(entry.timestamp)"
  }

  private struct ListAnchor {
    let index: Int
    let screenOffset: CGFloat
  }

  /// 记录首个可见行的屏幕位置：同页合并重推（回填/头像补齐）后按绝对位置还原，
  /// 避免行高变化导致可见内容整体跳动；绝对位置口径对内部锚点补偿幂等，不会叠加两次。
  private func captureListAnchor() -> ListAnchor? {
    let collectionView = list.collectionView
    guard collectionView.window != nil,
      let first = collectionView.indexPathsForVisibleItems.min(by: { $0.item < $1.item }),
      let attrs = collectionView.collectionViewLayout.layoutAttributesForItem(at: first)
    else { return nil }
    return ListAnchor(
      index: first.item,
      screenOffset: attrs.frame.minY - collectionView.contentOffset.y
    )
  }

  private func restoreListAnchor(_ anchor: ListAnchor?) {
    guard let anchor else { return }
    let collectionView = list.collectionView
    guard !collectionView.isDragging, !collectionView.isDecelerating,
      !collectionView.isTracking
    else { return }
    collectionView.layoutIfNeeded()
    guard anchor.index >= 0, anchor.index < list.currentItemCount,
      let attrs = collectionView.collectionViewLayout.layoutAttributesForItem(
        at: IndexPath(item: anchor.index, section: 0)
      )
    else { return }
    let targetY = attrs.frame.minY - anchor.screenOffset
    guard abs(collectionView.contentOffset.y - targetY) > 0.5 else { return }
    list.withoutScrollCallbacks {
      collectionView.setContentOffset(
        CGPoint(x: collectionView.contentOffset.x, y: targetY),
        animated: false
      )
    }
  }

  private func publish(fresh: Bool, onLanded: (@MainActor () -> Void)? = nil) {
    driver.publishTypedRows(fresh: fresh, onLanded: onLanded) { [weak self] in
      self?.pageRows.map(\.row) ?? []
    }
  }

  /// 吧头像补齐（全站统一缓存；拉到新头像后合并重推，避免每拉一个头像就整表重排）。
  private func ensureAvatars() {
    let seq = loadSeq
    let epoch = backfillEpoch
    let pending = TiebaForumAvatarCache.entries(
      from: entries.map { (forumId: $0.forumId, forumName: $0.forumName) }
    )
    guard !pending.isEmpty else { return }
    TiebaForumAvatarCache.shared.ensure(entries: pending) { [weak self] in
      guard let self, !self.entries.isEmpty,
        self.loadSeq == seq, self.backfillEpoch == epoch
      else { return }
      self.scheduleCoalescedRepublish()
    }
  }

  /// 合并重推：回填/头像补齐可能短时间连续完成多行，统一 debounce 成一次 rebuild+publish。
  private func scheduleCoalescedRepublish() {
    coalescedRepublishWork?.cancel()
    let seq = loadSeq
    let epoch = backfillEpoch
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.loadSeq == seq, self.backfillEpoch == epoch, !self.entries.isEmpty
      else { return }
      self.coalescedRepublishWork = nil
      let anchor = self.captureListAnchor()
      self.rebuildRows()
      self.publish(fresh: false, onLanded: { [weak self] in
        guard let self else { return }
        DispatchQueue.main.async {
          guard self.loadSeq == seq, self.backfillEpoch == epoch else { return }
          self.restoreListAnchor(anchor)
        }
      })
    }
    coalescedRepublishWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
  }

  /// 取消全部回填：离屏 / 刷新 / 换 tab / 新 loadSeq 时调用，旧任务回包按 epoch 丢弃。
  private func cancelBackfill() {
    backfillEpoch += 1
    backfillDebounceTask?.cancel()
    backfillDebounceTask = nil
    for task in backfillTasks.values { task.cancel() }
    backfillTasks.removeAll()
    backfillPending.removeAll()
    backfillPendingIds.removeAll()
    backfillBusy.removeAll()
    backfillActive = 0
    coalescedRepublishWork?.cancel()
    coalescedRepublishWork = nil
  }

  // MARK: - 回填（可见区间懒拉 pbPage：作者名/头像/吧名写回 DB，media 只存内存）

  /// 可见区间变化：先停留防抖（滚动中只保留最后一次），再替换未开始的旧队列。
  private func backfillVisible(start: Int, end: Int) {
    guard TiebaNuke.allowsOpportunisticNetworkWork else { return }
    let lower = max(start, 0)
    let upper = min(end, pageRows.count - 1)
    guard lower <= upper else { return }
    let candidates = (lower...upper).compactMap { pageRows[$0].entry }
      .filter { $0.type == "thread" && !$0.threadId.isEmpty }
    guard !candidates.isEmpty else { return }
    backfillDebounceTask?.cancel()
    let seq = loadSeq
    let epoch = backfillEpoch
    backfillDebounceTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 280_000_000)
      guard let self, !Task.isCancelled, self.loadSeq == seq, self.backfillEpoch == epoch
      else { return }
      self.enqueueBackfill(candidates)
    }
  }

  private func enqueueBackfill(_ candidates: [TiebaHistoryEntry]) {
    // 新范围替换尚未开始的旧队列（在飞最多 2 个），避免快速滚过几十行积压请求。
    backfillPending.removeAll()
    backfillPendingIds.removeAll()
    let currentIds = Set(entries.map(\.threadId))
    let now = Int(Date().timeIntervalSince1970 * 1000)
    for entry in candidates {
      let threadId = entry.threadId
      guard entry.type == "thread", !threadId.isEmpty, currentIds.contains(threadId),
        backfillExtra[threadId] == nil, !backfillBusy.contains(threadId),
        !backfillPendingIds.contains(threadId),
        now - (backfillFailedAt[threadId] ?? 0) >= 30_000
      else { continue }
      backfillPendingIds.insert(threadId)
      backfillPending.append(entry)
    }
    pumpBackfill()
  }

  /// 有界并发（最多 2 个）从队列取任务；每个任务收尾再泵下一个。
  private func pumpBackfill() {
    guard TiebaNuke.allowsOpportunisticNetworkWork else { return }
    while backfillActive < backfillMaxConcurrency, !backfillPending.isEmpty {
      let entry = backfillPending.removeFirst()
      let threadId = entry.threadId
      backfillPendingIds.remove(threadId)
      guard backfillExtra[threadId] == nil, !backfillBusy.contains(threadId) else { continue }
      backfillBusy.insert(threadId)
      backfillActive += 1
      let seq = loadSeq
      let epoch = backfillEpoch
      let task = Task { @MainActor [weak self] in
        guard let self else { return }
        await self.runBackfill(entry, seq: seq, epoch: epoch)
        guard self.backfillEpoch == epoch else { return }
        self.backfillTasks[threadId] = nil
        self.backfillBusy.remove(threadId)
        self.backfillActive = max(0, self.backfillActive - 1)
        self.pumpBackfill()
      }
      backfillTasks[threadId] = task
    }
  }

  private func runBackfill(_ entry: TiebaHistoryEntry, seq: Int, epoch: Int) async {
    let threadId = entry.threadId
    do {
      let page = try await TiebaThreadAPI.page(
        threadId: threadId, page: 1, postId: nil, seeLz: false, sort: .asc
      )
      guard !Task.isCancelled, loadSeq == seq, backfillEpoch == epoch else { return }
      // 服务端正常响应但数据里没有 thread（被屏蔽/审核中的帖）：**同样写 30 秒退避**。
      // 改前这里直接 return，不留任何标记 —— 该行每次重新进入可视区间都重发一轮
      // /c/f/pb/page 整帖首页请求（用户在其附近滚动几秒就是几十次全帖请求，零节流）；
      // throw 路径本来就有退避，这里与它同待遇。
      guard let thread = page.thread else {
        backfillFailedAt[threadId] = Int(Date().timeIntervalSince1970 * 1000)
        return
      }
      let images = (page.posts.first?.images ?? []).map { image in
        TiebaTypedFeedMedia(
          src: Self.httpsImageURL(image.src),
          smallSrc: Self.httpsImageURL(image.bigSrc),
          originSrc: Self.httpsImageURL(image.originSrc),
          width: Double(image.width),
          height: Double(image.height)
        )
      }.filter { !$0.src.isEmpty }
      backfillExtra[threadId] = HistoryBackfill(mediaList: images, forumAvatar: thread.forumAvatar)
      backfillFailedAt[threadId] = nil
      // DB 只补空字段：内存条目同步同一规则（行渲染立刻能看到补上的作者）。
      entries = entries.map { item in
        guard item.type == "thread", item.threadId == threadId else { return item }
        var next = item
        if next.authorName.isEmpty { next.authorName = thread.authorName }
        if next.authorPortrait.isEmpty { next.authorPortrait = thread.authorPortrait }
        if next.forumName.isEmpty { next.forumName = thread.forumName }
        return next
      }
      // 合并重推（不逐行 rebuildRows+publish），避免多行同时回填 O(n²)。
      scheduleCoalescedRepublish()
      await TiebaVisitHistoryStore.updateAuthorInfo(
        threadId: threadId,
        authorName: thread.authorName,
        authorPortrait: thread.authorPortrait,
        forumName: thread.forumName
      )
    } catch {
      if Task.isCancelled { return }
      guard loadSeq == seq, backfillEpoch == epoch else { return }
      backfillFailedAt[threadId] = Int(Date().timeIntervalSince1970 * 1000)
    }
  }

  // MARK: - 事件

  private func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .refreshRequested:
      TiebaSceneHaptics.fire("toggle")
      reload()
    case .rowTap(let index, let region, _):
      handleRowTap(index: index, region: region)
    case .swipeAction(let index, let action):
      guard action == "delete",
        pageRows.indices.contains(index), let entry = pageRows[index].entry
      else { return }
      TiebaSceneHaptics.fire("destructive")
      promptDelete(entry)
    case .mediaAction(let index, _, let action, let url, let originURL):
      handleMediaAction(index: index, action: action, url: url, originURL: originURL)
    case .visibleRangeChange(let start, let end, _):
      backfillVisible(start: start, end: end)
    default:
      break
    }
  }

  private func handleRowTap(index: Int, region: String) {
    guard pageRows.indices.contains(index), let entry = pageRows[index].entry else { return }
    if entry.type == "forum" {
      openForum(entry.forumName)
      return
    }
    switch region {
    case "chip":
      openForum(entry.forumName)
    case "showMore":
      expandedKeys.toggle(entryKey(entry))
      TiebaSceneHaptics.fire("toggle")
      rebuildRows()
      publish(fresh: false)
    default:
      openThread(entry)
    }
  }

  /// 行内图片长按菜单（保存照片 / 分享照片）：url 优先 originURL（空串按缺省，
  /// 与旧 payload 判读同）。
  private func handleMediaAction(index: Int, action: String, url: String?, originURL: String?) {
    let source = (originURL.flatMap { $0.isEmpty ? nil : $0 }) ?? url ?? ""
    guard !source.isEmpty else { return }
    guard pageRows.indices.contains(index) else { return }
    let forumName = pageRows[index].entry?.forumName ?? ""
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

  /// pbPage 图片字段可能是 http:// 或协议相对 //，统一升 https（否则 Nuke 拿相对 URL 必失败）。
  private static func httpsImageURL(_ value: String) -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    return TiebaViewModelMapper.toHttpsImgUrl(trimmed)
  }

  private func openThread(_ entry: TiebaHistoryEntry) {
    let id = entry.threadId.isEmpty ? entry.id : entry.threadId
    guard !id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.thread(id: id))
  }

  private func openForum(_ name: String) {
    guard !name.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.forum(name: name))
  }

  // MARK: - 删除 / 清空 / 分段

  private func promptDelete(_ entry: TiebaHistoryEntry) {
    guard presentedViewController == nil else { return }
    TiebaDestructiveConfirm.present(
      title: "删除记录",
      message: "确定要删除这条浏览记录吗？",
      confirmTitle: "删除",
      from: self
    ) { [weak self] in
      self?.delete(entry)
    }
  }

  private func delete(_ entry: TiebaHistoryEntry) {
    let seq = loadSeq
    let tab = activeTab
    Task { @MainActor [weak self] in
      do {
        try await TiebaVisitHistoryStore.remove(rowIds: [entry.rowId])
        guard let self, !Task.isCancelled, self.loadSeq == seq, self.activeTab == tab else { return }
        self.entries.removeAll { $0.rowId == entry.rowId }
        self.syncClearItem()
        // 已发布页仍持有被删项 → 必须换页键重推（同页键只重配可见行）。
        self.rebuildRows()
        self.publish(fresh: true)
        UIAccessibility.post(notification: .announcement, argument: "已删除记录")
        TiebaSceneHaptics.fire("action-success")
      } catch {
        guard let self, !Task.isCancelled, self.loadSeq == seq, self.activeTab == tab else { return }
        self.showError(TiebaErrorCopy.message(for: error))
        self.reload()
      }
    }
  }

  private func switchTab(_ next: String) {
    guard next != activeTab else { return }
    TiebaSceneHaptics.fire("segment")
    activeTab = next
    configureEmptyState()
    list.scrollToTop(animated: false)
    entries = []
    syncClearItem()
    rebuildRows()
    publish(fresh: true)
    reload()
  }

  @objc private func handleClearAll() {
    guard !entries.isEmpty, presentedViewController == nil else { return }
    let tabForMessage = activeTab
    TiebaSceneHaptics.fire("destructive")
    TiebaDestructiveConfirm.present(
      title: "清空记录",
      message: "确定要清空所有\(tabForMessage == "thread" ? "贴子" : "贴吧")记录吗？此操作不可恢复。",
      confirmTitle: "清空",
      from: self
    ) { [weak self] in
      guard let self else { return }
      let tab = self.activeTab
      let seq = self.loadSeq
      Task { @MainActor [weak self] in
        do {
          try await TiebaVisitHistoryStore.clear(type: tab)
          guard let self, !Task.isCancelled,
            self.activeTab == tab, self.loadSeq == seq
          else { return }
          self.entries = []
          self.clearItem.isEnabled = false
          (self.parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
          self.rebuildRows()
          self.publish(fresh: true)
          UIAccessibility.post(notification: .announcement, argument: "已清空记录")
          TiebaSceneHaptics.fire("action-success")
        } catch {
          guard let self, !Task.isCancelled,
            self.activeTab == tab, self.loadSeq == seq
          else { return }
          self.showError(TiebaErrorCopy.message(for: error))
        }
      }
    }
  }

  private func showErrorState(_ message: String) {
    stateView.showError(message) { [weak self] in self?.reload() }
    setPresentation(.error, animated: true)
  }

  private func view(for presentation: Presentation) -> UIView {
    switch presentation {
    case .loading: return skeletonView
    case .list: return list
    case .error: return stateView
    }
  }

  /// 空态保持页面上下文（顶部分段 + 下拉刷新）：仅列表态且无记录时覆盖，
  /// 除可点按钮外触摸穿透给列表用于下拉刷新。
  private func syncEmptyHost() {
    guard isViewLoaded else { return }
    let shouldShow = presentedState == .list && !list.isHidden
      && entries.isEmpty && !isLoadingRows
    emptyHost.isHidden = !shouldShow
    if shouldShow {
      view.bringSubviewToFront(emptyHost)
    }
  }

  /// 原子状态交接：目标视图先置顶并淡入覆盖旧视图，动画完成时才隐藏旧视图，
  /// 任意时刻都有一层完整内容在屏（不会出现同帧全隐藏的空白帧）；列表显隐不碰
  /// contentOffset，布局后位置保持不变。Reduce Motion 下立即落位，不做过渡动画。
  private func setPresentation(_ target: Presentation, animated: Bool) {
    let targetView = view(for: target)
    guard target != presentedState || targetView.isHidden else {
      syncEmptyHost()
      return
    }
    presentedState = target
    presentationGeneration += 1
    let generation = presentationGeneration
    let allViews: [UIView] = [list, stateView, skeletonView]
    let canAnimate = animated
      && view.window != nil
      && !TiebaReduceMotion.isEnabled
    guard canAnimate else {
      for v in allViews {
        v.layer.removeAllAnimations()
        v.isHidden = v !== targetView
        v.alpha = 1
      }
      view.bringSubviewToFront(targetView)
      view.bringSubviewToFront(topBar)
      syncEmptyHost()
      return
    }
    emptyHost.isHidden = true
    targetView.layer.removeAllAnimations()
    targetView.isHidden = false
    targetView.alpha = 0
    view.bringSubviewToFront(targetView)
    view.bringSubviewToFront(topBar)
    TiebaAnimation.animate(
      curve: .easeOut,
      duration: TiebaAnimationDuration.fastFade,
      options: [.beginFromCurrentState, .allowUserInteraction],
      animations: { targetView.alpha = 1 },
      completion: { [weak self, weak targetView] _ in
        guard let self, let targetView, generation == self.presentationGeneration else { return }
        for v in allViews where v !== targetView {
          v.layer.removeAllAnimations()
          v.isHidden = true
          v.alpha = 1
        }
        targetView.alpha = 1
        self.syncEmptyHost()
      }
    )
  }

  private func showError(_ message: String) {
    guard presentedViewController == nil else { return }
    let alert = UIAlertController(title: "错误", message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "好", style: .default))
    present(alert, animated: true)
  }

  /// 列表色板跟导航壳主题（自定义主题的强调色与底栏一致；其余为默认语义色）。
  /// 主题变化（含跟随系统时的实时切换）→ 重取主题重刷自绘色（页面底色/列表色板/状态 tint）。
  func screenThemeDidChange() {
    applyPalette()
  }

  private func applyPalette() {
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    list.palette = TiebaChromePalette.listPalette()
    stateView.tintColor = TiebaChromeTheme.current.tint
    segmented.applyTheme()
    emptyView.applyTheme()
  }
}

// MARK: - 空态层（除按钮外触摸穿透给底层列表，保留 / 下拉刷新）

final class TiebaHistoryEmptyHostView: UIView {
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

// MARK: - 浏览记录骨架（日期分组小标题 + 连续 feed 卡片，与真实列表同几何）

final class TiebaHistorySkeletonView: TiebaProfileSkeletonContainerView {
  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = true
    let guide = UILayoutGuide()
    addLayoutGuide(guide)
    let stack = UIStackView()
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = TiebaDesignSystem.Space.ms
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)

    let dateBar = makeBar(height: 12)
    let dateHolder = UIView()
    dateHolder.translatesAutoresizingMaskIntoConstraints = false
    dateHolder.addSubview(dateBar)
    NSLayoutConstraint.activate([
      dateBar.leadingAnchor.constraint(equalTo: dateHolder.leadingAnchor),
      dateBar.topAnchor.constraint(equalTo: dateHolder.topAnchor, constant: TiebaDesignSystem.Space.xs),
      dateBar.bottomAnchor.constraint(equalTo: dateHolder.bottomAnchor),
      dateBar.widthAnchor.constraint(equalToConstant: 64),
    ])
    stack.addArrangedSubview(dateHolder)
    stack.setCustomSpacing(TiebaDesignSystem.Space.xs, after: dateHolder)

    for index in 0..<3 {
      stack.addArrangedSubview(makeFeedCardSkeleton(withMedia: index == 0))
    }

    NSLayoutConstraint.activate([
      guide.centerXAnchor.constraint(equalTo: centerXAnchor),
      guide.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaProfileMetrics.contentMaxWidth),
      guide.leadingAnchor.constraint(
        greaterThanOrEqualTo: leadingAnchor, constant: TiebaProfileMetrics.pageMargin),
      guide.trailingAnchor.constraint(
        lessThanOrEqualTo: trailingAnchor, constant: -TiebaProfileMetrics.pageMargin),

      stack.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.s),
      stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
      stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -TiebaDesignSystem.Space.l),
    ])
    let fillWidth = guide.widthAnchor.constraint(
      equalTo: widthAnchor, constant: -TiebaProfileMetrics.pageMargin * 2)
    fillWidth.priority = UILayoutPriority(999)
    fillWidth.isActive = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func addBar(
    _ bar: UIView,
    width: CGFloat? = nil,
    to stack: UIStackView
  ) {
    guard let width else {
      stack.addArrangedSubview(bar)
      return
    }
    let holder = UIView()
    holder.translatesAutoresizingMaskIntoConstraints = false
    holder.addSubview(bar)
    NSLayoutConstraint.activate([
      bar.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
      bar.topAnchor.constraint(equalTo: holder.topAnchor),
      bar.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
      bar.widthAnchor.constraint(equalToConstant: width),
    ])
    stack.addArrangedSubview(holder)
  }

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
    let authorColumn = UIStackView()
    authorColumn.axis = .vertical
    authorColumn.alignment = .leading
    authorColumn.spacing = TiebaDesignSystem.Space.xs
    let author = makeBar(height: 14)
    author.widthAnchor.constraint(equalToConstant: 96).isActive = true
    let time = makeBar(height: 10)
    time.widthAnchor.constraint(equalToConstant: 52).isActive = true
    authorColumn.addArrangedSubview(author)
    authorColumn.addArrangedSubview(time)
    let header = UIStackView(arrangedSubviews: [avatar, authorColumn])
    header.axis = .horizontal
    header.alignment = .center
    header.spacing = TiebaDesignSystem.Space.s
    stack.addArrangedSubview(header)

    addBar(makeBar(height: 17), to: stack)
    addBar(makeBar(height: 13), to: stack)
    addBar(makeBar(height: 13), width: 200, to: stack)
    if withMedia {
      addBar(makeBar(height: 132, radius: TiebaDesignSystem.Radius.media), to: stack)
    }
    addBar(makeBar(height: 12), width: 140, to: stack)
    return card
  }
}
