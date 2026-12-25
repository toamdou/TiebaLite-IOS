// 浏览记录（旧实现）：分段（贴子记录 / 经过贴吧）+ 清除全部 +
// 日期分组（今天/昨天/更早）的 feed 行列表；左滑删除走系统
// UISwipeActionsConfiguration，图片长按菜单（保存/分享照片）+ 原生查看器。
//
// 数据 = 全 App 唯一 SQLite 的 visit_history 表（TiebaVisitHistoryStore）；
// 帖记录的多图 / 作者信息按可见区间懒回填（pbPage），只补空字段写回 DB。
import UIKit

final class TiebaHistoryViewController: UIViewController, TiebaNativeScreen {
  var screenTitle: String? { "浏览记录" }

  private let list = TiebaKindListContentView()
  private let topBar = UIView()
  private let segmented = TiebaScaledSegmentedControl(items: ["贴子记录", "经过贴吧"])
  private let clearButton = TiebaHistoryHitButton(type: .system)
  private let stateView = UIContentUnavailableView(configuration: .loading())
  /// 首屏浏览记录骨架（旧实现同款：thread 变体、6 行）
  private let skeletonView = TiebaSkeletonList(variant: .thread, count: 6)
  private var topBarRowHeight: NSLayoutConstraint?
  private var contentSizeRegistration: UITraitChangeRegistration?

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

  /// 左滑删除（系统 UISwipeActionsConfiguration；视觉 = 原手写版）。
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
    view.backgroundColor = TiebaChromeTheme.current.background
    applyPalette()
    buildTopBar()
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    list.swipeActions = Self.swipeActions
    stateView.isHidden = true
    skeletonView.isHidden = true
    for subview in [topBar, list, stateView, skeletonView] as [UIView] {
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
    ])
    // Dynamic Type：顶栏按钮（AX 下切纯图标避免撑破行宽）与行高/行字体一起重排。
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaHistoryViewController, _: UITraitCollection) in
      controller.handleContentSizeChange()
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
    applyClearButtonConfiguration()
    applySegmentedTypography()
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

  /// 顶部内白 = 旧实现的 listContent.paddingTop(2)（列表已在顶栏之下，
  /// 不再叠加安全区）；底部 = insets.bottom + Spacing.lg(16)，与该页同值。
  private func applyInsets() {
    let top: CGFloat = 2
    let bottom = view.safeAreaInsets.bottom + 16
    list.contentInsetTop = top
    list.contentInsetBottom = bottom
    let indicatorInsets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
    if list.collectionView.verticalScrollIndicatorInsets != indicatorInsets {
      list.collectionView.verticalScrollIndicatorInsets = indicatorInsets
    }
    // 骨架与首行同起点（原 skeletonWrap paddingTop 2）
    skeletonView.contentInsets = UIEdgeInsets(top: 2, left: 0, bottom: 16, right: 0)
  }

  /// 液态玻璃（用户 2026-10-06 报「清除全部是灰的，要液态玻璃按钮」）：文案/位置/点击行为
  /// 一字不变，只把材质从 .gray()（灰底填充）换成系统 .glass() —— 本仓既有配方，
  /// 同款见 Features/Home/TiebaHomeViewController.swift 的搜索胶囊与两颗圆钮、
  /// UI/ListKit/TiebaKindListParts.swift 的「重试」；圆角档 .capsule 与前景色沿用原值。
  /// 降级：.glass() 是 iOS 26 起；17 退回经典 gray（标题/图标/胶囊/字号逐值不变）。
  /// Dynamic Type 辅助功能字号下只留垃圾桶图标（保留无障碍标签），避免长标题把行挤爆。
  private func applyClearButtonConfiguration() {
    var config: UIButton.Configuration =
      if #available(iOS 26.0, *) { .glass() } else { .gray() }
    config.cornerStyle = .capsule
    config.image = UIImage(
      systemName: "trash",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)
    )
    config.baseForegroundColor = .label
    if traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
      config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
    } else {
      config.title = "清除全部"
      config.imagePadding = 5
      config.buttonSize = .small
    }
    clearButton.configuration = config
    clearButton.accessibilityLabel = "清除全部记录"
  }

  private func buildTopBar() {
    segmented.selectedSegmentIndex = activeTab == "forum" ? 1 : 0
    segmented.addTarget(self, action: #selector(handleSegmentChange), for: .valueChanged)
    applyClearButtonConfiguration()
    clearButton.addTarget(self, action: #selector(handleClearAll), for: .touchUpInside)
    clearButton.setContentHuggingPriority(.required, for: .horizontal)
    clearButton.setContentCompressionResistancePriority(.required, for: .horizontal)

    // 顶栏高度必须**确定**：本页顶部栏与列表共享竖向空间（list.bottom 钉死 view 底），
    // 而 list 的高度偏好来自与它四边同框的 stateView（UIContentUnavailableView 自带
    // 内在高度，实测 87pt）与 skeletonView。顶栏此前只有 row 的内在高度（hugging 250）
    // ⇒ 求解器选择"满足 stateView 的 750 优先级"：list 被挤成 87pt，顶栏吃掉其余
    // 672pt（row 的 .center 把 picker 居中到屏幕正中，列表只剩底部一条 = 用户报的错位）。
    // 把分段控件的高度升成硬值、row 直接等于它，顶栏高度即 required 确定值
    //（口径同 TiebaForumSearchViewController 给 toolRow 定高 34）。
    segmented.setContentHuggingPriority(.required, for: .vertical)
    applySegmentedTypography()

    let row = UIStackView(arrangedSubviews: [segmented, clearButton])
    row.axis = .horizontal
    row.spacing = 10
    row.alignment = .center
    row.translatesAutoresizingMaskIntoConstraints = false
    topBar.addSubview(row)
    let rowHeight = row.heightAnchor.constraint(
      equalToConstant: max(
        44,
        max(
          ceil(clearButton.intrinsicContentSize.height),
          ceil(segmented.intrinsicContentSize.height)
        )
      )
    )
    topBarRowHeight = rowHeight
    // iPad 可读宽度：顶栏分段/清除按钮与 700pt 居中列表列对齐（窄屏保持左右 16）。
    let rowFill = row.widthAnchor.constraint(equalTo: topBar.widthAnchor, constant: -32)
    rowFill.priority = UILayoutPriority(750)
    NSLayoutConstraint.activate([
      row.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
      row.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - 32),
      row.leadingAnchor.constraint(
        greaterThanOrEqualTo: topBar.safeAreaLayoutGuide.leadingAnchor, constant: 16),
      row.trailingAnchor.constraint(
        lessThanOrEqualTo: topBar.safeAreaLayoutGuide.trailingAnchor, constant: -16),
      rowFill,
      // 顶栏总高 44 起：分段/清除按钮垂直居中（与旧 6 + 32 + 6 视觉一致），
      // 同时给 clearButton 留出 44pt 高的命中行（按钮本体视觉尺寸不变）。
      row.topAnchor.constraint(equalTo: topBar.topAnchor),
      row.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
      rowHeight,
    ])
    updateTopBarHeight()
  }

  /// 分段标题跟随 Dynamic Type / 界面字号：系统默认 13pt 不缩放，大字号下会
  /// 与旁边 AX 字号的清除按钮/列表极不协调，且固定 32pt 高度会裁字。
  private func applySegmentedTypography() {
    let font = TiebaSimpleText.uiFont(style: .footnote, weight: .medium)
    segmented.applyScaledTitleFont(font)
    updateTopBarHeight()
  }

  private func updateTopBarHeight() {
    guard isViewLoaded else { return }
    topBarRowHeight?.constant = max(
      44,
      max(
        ceil(clearButton.intrinsicContentSize.height),
        ceil(segmented.intrinsicContentSize.height)
      )
    )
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
      // 首次加载且无记录：骨架（原 loading && history.length === 0 分支）
      list.isHidden = true
      stateView.isHidden = true
      skeletonView.isHidden = false
    } else {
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
        self.rebuildRows()
        // 新页真正落地后再让位：避免切分段时旧分段残留行先被 reveal 出来。
        self.publish(fresh: true, onLanded: { [weak self] in
          guard let self else { return }
          self.list.revealWhenReady {
            self.skeletonView.isHidden = true
            self.stateView.isHidden = true
            self.list.isHidden = false
          }
        })
        self.ensureAvatars()
      } catch {
        guard let self, !Task.isCancelled, seq == self.loadSeq, tab == self.activeTab else { return }
        self.reloadTask = nil
        self.isLoadingRows = false
        self.skeletonView.isHidden = true
        self.list.endRefreshing()
        // 已有数据时保留列表（原页 error 只在 history.length === 0 时整屏显示）；
        // 空态由 schema 自愈后的空行承担，不把整屏顶成"加载失败"。
        if self.entries.isEmpty {
          self.showErrorState(TiebaErrorCopy.message(for: error))
        } else {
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

  /// 条目 → 页面行（分组标题行 + 数据行，同一数组里各自带条目引用）。
  private func rebuildRows() {
    var built: [PageRow] = []
    for section in grouped(entries) {
      built.append(PageRow(row: sectionRow(section.title), entry: nil))
      for entry in section.items {
        built.append(PageRow(row: entryRow(entry), entry: entry))
      }
    }
    if built.isEmpty {
      built = [PageRow(row: emptyRow(), entry: nil)]
    }
    pageRows = built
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

  /// 分组标题行（原 styles.sectionHeader：13/600/18、上 6 下 4、无色条）。
  /// 横向对齐 16pt 栅格：扁平档 feed 行内容列从 cardPaddingX = 16 起画，
  /// 分组标题原先 10pt 会与下方行错开 6pt，且 16 与数据行/页面其余部分同列。
  private func sectionRow(_ title: String) -> TiebaTypedKindRow {
    .simple(TiebaTypedSimpleRow(
      variant: .section,
      a11y: title,
      title: title,
      marginH: 16,
      marginTop: 6,
      marginBottom: 4,
      dotWidth: 0,
      dotHeight: 0,
      dotSpacing: 0,
      titleSize: 13,
      titleWeight: 600,
      titleLineHeight: 18
    ))
  }

  private func emptyRow() -> TiebaTypedKindRow {
    let title = isLoadingRows ? "加载中…" : "暂无记录"
    return .simple(TiebaTypedSimpleRow(
      variant: .summary,
      a11y: title,
      title: title,
      subtitle: isLoadingRows ? "" : (activeTab == "thread" ? "还没有浏览过贴子" : "还没有浏览过贴吧"),
      icon: "clock.arrow.circlepath"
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
    let alert = UIAlertController(
      title: "删除记录",
      message: "确定要删除这条浏览记录吗？",
      preferredStyle: .alert
    )
    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
    alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
      self?.delete(entry)
    })
    present(alert, animated: true)
  }

  private func delete(_ entry: TiebaHistoryEntry) {
    let seq = loadSeq
    let tab = activeTab
    Task { @MainActor [weak self] in
      do {
        try await TiebaVisitHistoryStore.remove(rowIds: [entry.rowId])
        guard let self, !Task.isCancelled, self.loadSeq == seq, self.activeTab == tab else { return }
        self.entries.removeAll { $0.rowId == entry.rowId }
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

  @objc private func handleSegmentChange() {
    TiebaSceneHaptics.fire("segment")
    activeTab = segmented.selectedSegmentIndex == 1 ? "forum" : "thread"
    list.scrollToTop(animated: false)
    entries = []
    rebuildRows()
    publish(fresh: true)
    reload()
  }

  @objc private func handleClearAll() {
    guard !entries.isEmpty, presentedViewController == nil else { return }
    TiebaSceneHaptics.fire("destructive")
    let alert = UIAlertController(
      title: "清空记录",
      message: "确定要清空所有\(activeTab == "thread" ? "贴子" : "贴吧")记录吗？此操作不可恢复。",
      preferredStyle: .alert
    )
    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
    alert.addAction(UIAlertAction(title: "清空", style: .destructive) { [weak self] _ in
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
    })
    present(alert, animated: true)
  }

  private func showErrorState(_ message: String) {
    list.isHidden = true
    skeletonView.isHidden = true
    stateView.showError(message) { [weak self] in self?.reload() }
  }

  private func showError(_ message: String) {
    guard presentedViewController == nil else { return }
    let alert = UIAlertController(title: "错误", message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "好", style: .default))
    present(alert, animated: true)
  }

  /// 列表色板跟导航壳主题（自定义主题的强调色与底栏一致；其余为默认语义色）。
  /// 主题变化（含跟随系统时的实时切换）→ 重取主题重刷自绘色（页面底色/列表色板/页头）。
  func screenThemeDidChange() {
    applyPalette()
  }

  private func applyPalette() {
    view.backgroundColor = TiebaChromeTheme.current.background
    view.tintColor = TiebaChromeTheme.current.tint
    list.palette = TiebaChromePalette.listPalette()
    skeletonView.isDark = TiebaChromeTheme.current.dark
  }

}

/// 命中区至少 44×44 的按钮（视觉尺寸不变，透明扩展命中；顶栏行高 44 承接）。
private final class TiebaHistoryHitButton: UIButton {
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    let dx = max(44 - bounds.width, 0) / 2
    let dy = max(44 - bounds.height, 0) / 2
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }
}
