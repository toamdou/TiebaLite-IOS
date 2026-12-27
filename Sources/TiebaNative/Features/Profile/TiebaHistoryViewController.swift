// 浏览历史：帖子与贴吧分段、按访问日期分组、右上角清除全部。
// 左滑删除走系统
// UISwipeActionsConfiguration，图片长按菜单（保存/分享照片）+ 原生查看器。
//
// 数据 = 全 App 唯一 SQLite 的 visit_history 表（TiebaVisitHistoryStore）；
// 帖记录的多图 / 作者信息按可见区间懒回填（pbPage），只补空字段写回 DB。
import UIKit
import CryptoKit

/// 只记服务端确认的永久错误。与本地访问记录共用 KV，重启后也不回显旧标题。
@MainActor
enum TiebaUnavailableThreads {
  static let changed = Notification.Name("TiebaUnavailableThreads.changed")
  private static let storageKey = "@tiebalite:unavailable_thread_digests_v1"
  private static let writes = DispatchQueue(label: "com.tiebalite.unavailable-threads", qos: .utility)
  private static var records: Set<String> = []
  private static var loaded = false

  static func prepare() async {
    guard !loaded else { return }
    let key = storageKey
    let saved = await Task.detached(priority: .userInitiated) {
      TiebaKvStore.shared.get(key: key) ?? ""
    }.value
    guard !loaded else { return }
    records.formUnion(saved.split(separator: "\n").map(String.init))
    loaded = true
  }

  private static func digest(_ id: String) -> String {
    let identity = "\(TiebaBackgroundSnapshot.shared.uid):\(id)"
    return Data(SHA256.hash(data: Data(identity.utf8))).base64EncodedString()
  }

  static func contains(_ id: String) -> Bool {
    !records.isEmpty && records.contains(digest(id))
  }

  static func mark(_ id: String) {
    guard !id.isEmpty, records.insert(digest(id)).inserted else { return }
    let snapshot = records
    let key = storageKey
    writes.async {
      try? TiebaKvStore.shared.set(key: key, value: snapshot.joined(separator: "\n"))
    }
    TiebaVisitHistoryStore.removeFavoriteImages(tid: id)
    NotificationCenter.default.post(name: changed, object: id)
  }
}

// 只用已落地的行映射捕获位置。标题行不作锚点，删除后优先找最近的存续记录。
@MainActor
struct TiebaRecordAnchor {
  let keys: [String?]
  let index: Int
  let offset: CGFloat

  static func capture(_ list: TiebaKindListContentView, keys: [String?]) -> Self? {
    let cv = list.collectionView
    let top = cv.contentOffset.y + cv.adjustedContentInset.top
    guard top > 0.5, !list.isTouchInteractionActive else { return nil }
    for path in cv.indexPathsForVisibleItems.sorted() where keys.indices.contains(path.item) && keys[path.item] != nil {
      guard let frame = cv.layoutAttributesForItem(at: path)?.frame, frame.maxY > top else { continue }
      return Self(keys: keys, index: path.item, offset: frame.minY - top)
    }
    return nil
  }

  func restore(_ list: TiebaKindListContentView, keys current: [String?]) {
    guard !list.isTouchInteractionActive, !current.isEmpty else { return }
    let cv = list.collectionView
    cv.layoutIfNeeded()
    var positions: [String: Int] = [:]
    for (i, key) in current.enumerated() { if let key { positions[key] = i } }
    for distance in 0..<keys.count {
      for i in [index + distance, index - distance] where keys.indices.contains(i) {
        guard let key = keys[i], let target = positions[key], target < list.currentItemCount,
          let frame = cv.layoutAttributesForItem(at: IndexPath(item: target, section: 0))?.frame else { continue }
        let minY = -cv.adjustedContentInset.top
        let maxY = max(minY, cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom)
        let y = min(maxY, max(minY, frame.minY + minY - max(offset, 1 - frame.height)))
        if abs(cv.contentOffset.y - y) > 0.5 {
          list.withoutScrollCallbacks { cv.contentOffset.y = y }
        }
        return
      }
    }
  }
}

func tiebaRecordTime(_ action: String, milliseconds: Double) -> String {
  let text = TiebaPreferenceSnapshot.string("timestampStyle") == "absolute"
    ? TiebaTimeText.absolute(ms: milliseconds) : TiebaTimeText.relative(ms: milliseconds)
  return text.isEmpty ? action + "时间未知" : action + "于 " + text
}

final class TiebaHistoryViewController: UIViewController, TiebaNativeScreen {
  var screenTitle: String? { "浏览历史" }

  private let list = TiebaKindListContentView()
  private let undoBar = TiebaListUndoBar()
  private var pendingDeletion: [TiebaHistoryEntry] = []
  private var deletionOrder: [Int64] = []
  private var writing = false
  private let topBar = UIView()
  private let segmented = TiebaProfileUnderlineSegmentedControl(items: [
    TiebaProfileUnderlineSegmentedControl.Item(title: "帖子", value: "thread"),
    TiebaProfileUnderlineSegmentedControl.Item(title: "贴吧", value: "forum"),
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
  private lazy var selectItem = UIBarButtonItem(
    title: "选择", style: .plain, target: self, action: #selector(selectEntries))
  var screenRightBarItems: [UIBarButtonItem]? { entries.isEmpty ? [clearItem] : [clearItem, selectItem] }

  private var topBarHeight: NSLayoutConstraint?
  private var contentSizeRegistration: UITraitChangeRegistration?
  private var appearanceObservation: TiebaPreferenceObservation?

  /// "thread" | "forum"
  private var pendingReveal = false
  private var landedKeys: [String?] = []
  private var layoutSize = CGSize.zero
  private var resizeAnchor: TiebaRecordAnchor?
  private var tabAnchors: [String: TiebaRecordAnchor] = [:]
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
  private var viewer = TiebaBackgroundSnapshot.shared.uid
  private var backfillExtra: [String: HistoryBackfill] = [:]
  private var backfillBusy: Set<String> = []
  private var temporarilyUnavailable: Set<String> = []
  private var blockedSources: Set<String> = []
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
    list.collectionView.panGestureRecognizer.addTarget(self, action: #selector(recordPan(_:)))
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
    undoBar.isHidden = true
    undoBar.onUndo = { [weak self] in self?.undoDeletion() }
    undoBar.onExpiry = { [weak self] in self?.commitDeletion() }
    undoBar.onVisibilityChange = { [weak self] in
      guard let self else { return }
      self.view.bringSubviewToFront(self.undoBar)
      self.applyInsets()
    }
    for subview in [topBar, list, stateView, skeletonView, emptyHost, undoBar] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    let width = undoBar.widthAnchor.constraint(equalTo: view.safeAreaLayoutGuide.widthAnchor, constant: -24)
    width.priority = .defaultHigh
    NSLayoutConstraint.activate([
      width,
      undoBar.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.floatingMaxWidth),
      undoBar.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
      undoBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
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
      TiebaListAppearance.key, "hideMedia", "imageLoadType", "imageGridLayout", "cardContentFlush", "timestampStyle",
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
    NotificationCenter.default.addObserver(
      self, selector: #selector(sessionChanged), name: TiebaSession.didChangeNotification, object: nil)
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
    blockedSources.removeAll()
    guard !entries.isEmpty else { return }
    cancelBackfill()
    list.collectionView.alpha = 0
    list.collectionView.accessibilityElementsHidden = true
    publishMutation(captureListAnchor())
  }

  private var scrollGeneration = 0

  @objc private func recordPan(_ gesture: UIPanGestureRecognizer) {
    guard gesture.state == .began else { return }
    scrollGeneration += 1
    resizeAnchor = nil
  }

  @objc private func dateChanged() {
    guard !entries.isEmpty, !isLoadingRows else { return }
    publishMutation(captureListAnchor())
  }

  @objc private func invalidated(_ note: Notification) {
    guard let id = note.object as? String else { return }
    temporarilyUnavailable.remove(id)
    redactSource(id)
  }

  private func redactSource(_ id: String) {
    backfillExtra[id] = nil
    guard activeTab == "thread", entries.contains(where: { $0.threadId == id }) else { return }
    if presentedViewController is TiebaRecordSelectionNavigationController {
      presentedViewController?.dismiss(animated: false)
    }
    list.collectionView.alpha = 0
    list.collectionView.accessibilityElementsHidden = true
    publishMutation(captureListAnchor())
  }

  @objc private func sessionChanged() {
    guard viewer != TiebaBackgroundSnapshot.shared.uid else { return }
    viewer = TiebaBackgroundSnapshot.shared.uid
    tabAnchors.removeAll()
    landedKeys = []
    resizeAnchor = nil
    driver.discardPendingPublish()
    list.isHidden = true
    list.scrollToTop(animated: false)
    pendingDeletion = []
    deletionOrder = []
    undoBar.hide()
    entries = []
    pageRows = []
    syncClearItem()
    cancelBackfill()
    backfillExtra.removeAll()
    backfillFailedAt.removeAll()
    temporarilyUnavailable.removeAll()
    blockedSources.removeAll()
    expandedKeys.removeAll()
    if let selection = presentedViewController as? UINavigationController,
      selection.viewControllers.first is TiebaProfileSelectionController {
      selection.dismiss(animated: false)
    }
    reload()
  }

  @objc private func handleAppDidEnterBackground() {
    commitDeletion()
    // 后台取消投机回填请求；可见内容已在本地，回前台后滚动会重新排队。
    cancelBackfill()
  }

  private func handleContentSizeChange() {
    guard isViewLoaded else { return }
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    undoBar.applyTypography()
    segmented.refreshTypography()
    updateTopBarHeight()
    view.setNeedsLayout()
    guard !isLoadingRows else { return }
    applyPalette()
    let anchor = captureListAnchor()
    rebuildRows()
    publish(fresh: true, onLanded: { [weak self] in
      guard let self else { return }
      self.restoreListAnchor(anchor)
    })
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyInsets()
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
    } else if activeTab == "thread", reloadTask == nil {
      let visible = list.collectionView.indexPathsForVisibleItems.map(\.item)
      if let first = visible.min(), let last = visible.max() { backfillVisible(start: first, end: last) }
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    commitDeletion()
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
    let extra = undoBar.isHidden ? 0 : undoBar.requiredHeight(forWidth: min(TiebaLayout.floatingMaxWidth, view.safeAreaLayoutGuide.layoutFrame.width - 24)) + 16
    let bottom = view.safeAreaInsets.bottom + TiebaDesignSystem.Space.l + extra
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
    let clock = UIImageView(image: UIImage(systemName: "clock.fill"))
    clock.translatesAutoresizingMaskIntoConstraints = false
    clock.tintColor = TiebaMenuIcon.history.descriptor.color.background
    clock.contentMode = .scaleAspectFit
    clock.isAccessibilityElement = false
    topBar.addSubview(clock)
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

      clock.leadingAnchor.constraint(equalTo: contentGuide.leadingAnchor),
      clock.centerYAnchor.constraint(equalTo: segmented.centerYAnchor),
      clock.widthAnchor.constraint(equalToConstant: 20),
      clock.heightAnchor.constraint(equalToConstant: 20),
      segmented.leadingAnchor.constraint(equalTo: clock.trailingAnchor, constant: 12),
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
        icon: "clock.fill",
        iconTint: .systemBlue,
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
        icon: "clock.fill",
        iconTint: .systemBlue,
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
    pendingReveal = false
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
        await TiebaUnavailableThreads.prepare()
        try Task.checkCancellation()
        let items = try await TiebaVisitHistoryStore.list(type: tab)
        guard let self, !Task.isCancelled, seq == self.loadSeq, tab == self.activeTab else { return }
        self.reloadTask = nil
        let anchor = self.tabAnchors[tab] ?? self.captureListAnchor()
        let hidden = Set(self.pendingDeletion.map(\.rowId))
        self.entries = self.normalizeDates(items.filter { !hidden.contains($0.rowId) })
        self.isLoadingRows = false
        self.list.endRefreshing()
        self.syncClearItem()
        self.rebuildRows()
        // 新页真正落地后再让位：避免切分段时旧分段残留行先被 reveal 出来。
        self.pendingReveal = true
        self.tabAnchors[tab] = anchor
        self.publish(fresh: true)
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

  private func normalizeDates(_ items: [TiebaHistoryEntry]) -> [TiebaHistoryEntry] {
    items.map { entry in
      var item = entry
      if (946_684_800..<10_000_000_000).contains(item.timestamp) { item.timestamp *= 1000 }
      if TiebaTimeText.absolute(ms: item.timestamp).isEmpty { item.timestamp = 0 }
      return item
    }.sorted { $0.timestamp > $1.timestamp }
  }

  private func grouped(_ items: [TiebaHistoryEntry]) -> [(title: String, items: [TiebaHistoryEntry])] {
    let calendar = Calendar.current
    let days = Dictionary(grouping: items) { item -> Date in
      guard item.timestamp > 0 else { return .distantPast }
      return calendar.startOfDay(for: Date(timeIntervalSince1970: item.timestamp / 1000))
    }
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.setLocalizedDateFormatFromTemplate("yMMMd")
    return days.keys.sorted(by: >).map { day in
      let title: String
      if day == .distantPast { title = "日期未知" }
      else if calendar.isDateInToday(day) { title = "今天" }
      else if calendar.isDateInYesterday(day) { title = "昨天" }
      else { title = formatter.string(from: day) }
      return (title: title, items: days[day] ?? [])
    }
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

  private func isBlocked(_ entry: TiebaHistoryEntry) -> Bool {
    guard entry.type == "thread" else { return false }
    let filter = TiebaPostBlockFilter.load()
    return blockedSources.contains(entry.threadId) || filter.isUserBlocked(uid: "", name: entry.authorName) || filter.isContentBlocked(entry.title)
  }

  private func mayBackfill(_ entry: TiebaHistoryEntry) -> Bool {
    entry.type == "thread" && !entry.threadId.isEmpty
      && !TiebaUnavailableThreads.contains(entry.threadId) && !isBlocked(entry)
  }

  private func isUnavailable(_ entry: TiebaHistoryEntry) -> Bool {
    entry.type == "thread" && (!mayBackfill(entry) || temporarilyUnavailable.contains(entry.threadId))
  }

  private func unavailableTitle(_ entry: TiebaHistoryEntry) -> String {
    if isBlocked(entry) { return "帖子已屏蔽" }
    return temporarilyUnavailable.contains(entry.threadId) ? "帖子暂不可用" : "帖子已失效"
  }

  private func entryRow(_ entry: TiebaHistoryEntry) -> TiebaTypedKindRow {
    let visit = tiebaRecordTime("访问", milliseconds: entry.timestamp)
    if isUnavailable(entry) {
      return .feed(TiebaTypedFeedRowInput(
        item: TiebaTypedFeedItem(
          id: entry.id, threadId: entry.threadId, isDeleted: true,
          title: unavailableTitle(entry), abstractText: "点按删除这条浏览记录 · " + visit, authorName: "浏览历史"),
        options: .current(closeMenuOptions: [], imageContextMenu: false, cardContextMenu: false, hideActions: true),
        timeType: "create", flushContent: true))
    }
    let extra = entry.threadId.isEmpty ? nil : backfillExtra[entry.threadId]
    let images = extra?.mediaList ?? []
    let disabled = TiebaPreferenceSnapshot.string("imageLoadType") == "all_no"
    let showCount = disabled && !images.isEmpty && !TiebaPreferenceSnapshot.bool("hideMedia", default: false)
    let cachedAvatar = TiebaForumAvatarCache.shared.cached(
      key: TiebaForumAvatarCache.key(forumId: entry.forumId, forumName: entry.forumName) ?? ""
    )
    let isForumRow = entry.type == "forum"
    let item = TiebaTypedFeedItem(
      id: isForumRow ? "forum-\(entry.id)" : entry.id,
      threadId: isForumRow ? "" : entry.threadId,
      title: isForumRow ? "" : (entry.title.isEmpty ? "帖子 \(entry.threadId)" : entry.title),
      abstractText: showCount ? visit + " · \(images.count) 张图片" : visit,
      forumId: entry.forumId,
      forumName: isForumRow ? "" : entry.forumName,
      forumAvatar: isForumRow ? "" : (extra?.forumAvatar ?? cachedAvatar),
      authorName: isForumRow ? (entry.forumName.isEmpty ? "未知" : entry.forumName) : entry.authorName,
      authorPortrait: isForumRow ? (entry.avatar.isEmpty ? cachedAvatar : entry.avatar) : entry.authorPortrait,
      mediaList: disabled || TiebaPreferenceSnapshot.bool("hideMedia", default: false) ? [] : images,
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

  private typealias ListAnchor = TiebaRecordAnchor

  private func captureListAnchor() -> ListAnchor? {
    ListAnchor.capture(list, keys: landedKeys)
  }

  private func restoreListAnchor(_ anchor: ListAnchor?) {
    anchor?.restore(list, keys: landedKeys)
  }

  private func publish(fresh: Bool, onLanded: (@MainActor () -> Void)? = nil) {
    let scroll = scrollGeneration
    var completed = false
    driver.publishTypedRows(fresh: fresh || driver.pageKey.isEmpty, onLanded: { [weak self] in
      guard let self else { return }
      let resize = self.resizeAnchor
      self.resizeAnchor = nil
      guard !completed else {
        resize?.restore(self.list, keys: self.landedKeys)
        return
      }
      completed = true
      self.landedKeys = self.pageRows.map { $0.entry?.dedupeKey }
      self.list.collectionView.alpha = 1
      self.list.collectionView.accessibilityElementsHidden = false
      if self.pendingReveal {
        self.pendingReveal = false
        let anchor = self.tabAnchors.removeValue(forKey: self.activeTab)
        if scroll == self.scrollGeneration { self.restoreListAnchor(anchor) }
        // 空页也必须结束骨架。头像或字号重推可以接替首次发布。
        self.setPresentation(.list, animated: true)
      } else if scroll == self.scrollGeneration {
        onLanded?()
      }
    }) { [weak self] in
      guard let self else { return [] }
      let height = Double(min(360, max(1, self.layoutSize.height)))
      return self.pageRows.map { page in
        guard case .feed(var input) = page.row else { return page.row }
        input.options.readingHeight = height
        return .feed(input)
      }
    }
  }

  /// 吧头像补齐（全站统一缓存；拉到新头像后合并重推，避免每拉一个头像就整表重排）。
  private func ensureAvatars() {
    let seq = loadSeq
    let epoch = backfillEpoch
    let pending = TiebaForumAvatarCache.entries(
      from: entries.filter { !isUnavailable($0) }.map { (forumId: $0.forumId, forumName: $0.forumName) }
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
        guard self.loadSeq == seq, self.backfillEpoch == epoch else { return }
        self.restoreListAnchor(anchor)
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
        mayBackfill(entry), backfillExtra[threadId] == nil, !backfillBusy.contains(threadId),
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
      guard mayBackfill(entry), backfillExtra[threadId] == nil, !backfillBusy.contains(threadId) else { continue }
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
      guard !Task.isCancelled, mayBackfill(entry), loadSeq == seq, backfillEpoch == epoch else { return }
      // 空响应可能仍在审核。隐藏快照，允许稍后重试，不写永久标记。
      guard let thread = page.thread, thread.id.isEmpty || thread.id == threadId else {
        backfillFailedAt[threadId] = Int(Date().timeIntervalSince1970 * 1000)
        if temporarilyUnavailable.insert(threadId).inserted { redactSource(threadId) }
        return
      }
      temporarilyUnavailable.remove(threadId)
      let filter = TiebaPostBlockFilter.load()
      if filter.isUserBlocked(uid: thread.authorId, name: thread.authorName)
        || filter.isContentBlocked(thread.title) {
        blockedSources.insert(threadId)
        redactSource(threadId)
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
      if TiebaErrorAvailability.isPermanent(error) {
        TiebaUnavailableThreads.mark(threadId)
        return
      }
      backfillFailedAt[threadId] = Int(Date().timeIntervalSince1970 * 1000)
    }
  }

  // MARK: - 事件

  private func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, _, _), .swipeAction(let index, _), .mediaAction(let index, _, _, _, _):
      guard landedKeys.indices.contains(index), pageRows.indices.contains(index),
        let key = landedKeys[index], pageRows[index].entry?.dedupeKey == key else { return }
    default: break
    }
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
    if isUnavailable(entry) {
      promptDelete(entry)
      return
    }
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
    guard let entry = pageRows[index].entry, !isUnavailable(entry) else { return }
    guard backfillExtra[entry.threadId]?.mediaList.contains(where: {
      $0.src == source || $0.originSrc == source || $0.smallSrc == source
    }) == true else { return }
    let forumName = entry.forumName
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
    guard presentedViewController == nil, !writing, entries.contains(where: { $0.rowId == entry.rowId }) else { return }
    if pendingDeletion.isEmpty { deletionOrder = entries.map(\.rowId) }
    pendingDeletion.append(entry)
    let anchor = captureListAnchor()
    entries.removeAll { $0.rowId == entry.rowId }
    publishMutation(anchor)
    undoBar.show(text: "已移出 \(pendingDeletion.count) 条记录", actionLabel: "撤销移出历史记录")
  }

  private func publishMutation(_ anchor: ListAnchor?) {
    syncClearItem()
    rebuildRows()
    publish(fresh: true) { [weak self] in self?.restoreListAnchor(anchor) }
  }

  private func takePendingDeletion() -> () -> Void {
    let staged = pendingDeletion
    let originalOrder = deletionOrder
    pendingDeletion = []
    deletionOrder = []
    undoBar.hide()
    return { [weak self] in
      guard let self, !staged.isEmpty else { return }
      let anchor = self.captureListAnchor()
      let existing = Set(self.entries.map(\.rowId))
      let order = Dictionary(uniqueKeysWithValues: originalOrder.enumerated().map { ($0.element, $0.offset) })
      self.entries.append(contentsOf: staged.filter { !existing.contains($0.rowId) })
      self.entries.sort { (order[$0.rowId] ?? -1) < (order[$1.rowId] ?? -1) }
      self.publishMutation(anchor)
    }
  }

  override var keyCommands: [UIKeyCommand]? {
    guard !pendingDeletion.isEmpty, presentedViewController == nil else { return super.keyCommands }
    return [UIKeyCommand(input: "z", modifierFlags: .command, action: #selector(undoDeletion))]
  }

  @objc private func undoDeletion() {
    guard !pendingDeletion.isEmpty else { return }
    let restore = takePendingDeletion()
    restore()
    UIAccessibility.post(notification: .announcement, argument: "已恢复浏览记录")
  }

  private func commitDeletion() {
    guard !pendingDeletion.isEmpty else { return }
    let ids = pendingDeletion.map(\.rowId)
    delete(rowIds: ids)
  }

  @objc private func selectEntries() {
    guard !writing else { return }
    let owner = viewer
    let snapshot = entries
    let tab = activeTab
    guard !snapshot.isEmpty else { return }
    let rows = snapshot.map { entry in
      let date = tiebaRecordTime("访问", milliseconds: entry.timestamp)
      if isUnavailable(entry) {
        return TiebaProfileSelectionController.Row(title: unavailableTitle(entry), subtitle: "可删除记录 · " + date)
      }
      return TiebaProfileSelectionController.Row(
        title: entry.type == "forum" ? entry.forumName : (entry.title.isEmpty ? entry.threadId : entry.title),
        subtitle: entry.type == "forum" ? date : [entry.forumName, entry.authorName, date].filter { !$0.isEmpty }.joined(separator: " · "))
    }
    let selection = TiebaProfileSelectionController(rows: rows, actionTitle: "删除记录") { [weak self] indices in
      guard let self, self.activeTab == tab, owner == self.viewer else { return }
      let ids = indices.map { snapshot[$0].rowId } + self.pendingDeletion.map(\.rowId)
      self.delete(rowIds: ids)
    }
    present(TiebaRecordSelectionNavigationController(rootViewController: selection), animated: true)
  }

  private func delete(rowIds: [Int64]) {
    guard !writing, !rowIds.isEmpty else { return }
    let restore = takePendingDeletion()
    writing = true
    let owner = viewer
    let tab = activeTab
    Task { @MainActor [weak self] in
      defer { self?.writing = false }
      guard owner == TiebaBackgroundSnapshot.shared.uid else { return }
      do {
        try await TiebaVisitHistoryStore.remove(rowIds: rowIds)
        guard let self, !Task.isCancelled, self.viewer == owner, self.activeTab == tab else { return }
        if self.reloadTask != nil { self.reload(); return }
        let anchor = self.captureListAnchor()
        let deleted = Set(rowIds)
        self.entries.removeAll { deleted.contains($0.rowId) }
        self.publishMutation(anchor)
        guard self.viewIfLoaded?.window != nil else { return }
        UIAccessibility.post(notification: .announcement, argument: "已删除记录")
        TiebaSceneHaptics.fire("action-success")
      } catch {
        guard let self, !Task.isCancelled, self.viewer == owner, self.activeTab == tab else { return }
        restore()
        if self.viewIfLoaded?.window != nil { self.showError("删除失败。" + TiebaErrorCopy.message(for: error)) }
        self.reload()
      }
    }
  }

  private func switchTab(_ next: String) {
    guard next != activeTab else { return }
    commitDeletion()
    TiebaSceneHaptics.fire("segment")
    if presentedState == .list, !pendingReveal { tabAnchors[activeTab] = captureListAnchor() }
    landedKeys = []
    resizeAnchor = nil
    activeTab = next
    configureEmptyState()
    list.scrollToTop(animated: false)
    entries = []
    pageRows = []
    driver.discardPendingPublish()
    syncClearItem()
    setPresentation(.loading, animated: false)
    reload()
  }

  @objc private func handleClearAll() {
    guard !entries.isEmpty, presentedViewController == nil, !writing else { return }
    let tabForMessage = activeTab
    let owner = viewer
    TiebaDestructiveConfirm.present(
      title: "清空记录",
      message: "确定要清空所有\(tabForMessage == "thread" ? "帖子" : "贴吧")记录吗？此操作不可恢复。",
      confirmTitle: "清空",
      from: self
    ) { [weak self] in
      guard let self, self.viewer == owner, self.activeTab == tabForMessage, !self.writing else { return }
      let restore = self.takePendingDeletion()
      self.writing = true
      let tab = self.activeTab
      Task { @MainActor [weak self] in
        defer { self?.writing = false }
        guard owner == TiebaBackgroundSnapshot.shared.uid else { return }
        do {
          try await TiebaVisitHistoryStore.clear(type: tab)
          guard let self, !Task.isCancelled,
            self.activeTab == tab, self.viewer == owner
          else { return }
          self.reloadTask?.cancel()
          self.reloadTask = nil
          self.loadSeq += 1
          self.list.endRefreshing()
          self.cancelBackfill()
          self.tabAnchors[tab] = nil
          self.entries = []
          self.clearItem.isEnabled = false
          (self.parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
          self.rebuildRows()
          self.publish(fresh: true)
          UIAccessibility.post(notification: .announcement, argument: "已清空记录")
          TiebaSceneHaptics.fire("action-success")
        } catch {
          guard let self, !Task.isCancelled,
            self.activeTab == tab, self.viewer == owner
          else { return }
          restore()
          self.showError("清空失败。" + TiebaErrorCopy.message(for: error))
          self.reload()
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
    if !undoBar.isHidden { view.bringSubviewToFront(undoBar) }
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
    guard viewIfLoaded?.window != nil else { return }
    TiebaSceneHaptics.fire("action-fail")
    guard presentedViewController == nil else {
      UIAccessibility.post(notification: .announcement, argument: message)
      return
    }
    let alert = UIAlertController(title: "历史记录更新未完成", message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "好", style: .cancel))
    present(alert, animated: true)
  }

  /// 列表色板跟导航壳主题（自定义主题的强调色与底栏一致；其余为默认语义色）。
  /// 主题变化（含跟随系统时的实时切换）→ 重取主题重刷自绘色（页面底色/列表色板/状态 tint）。
  func screenThemeDidChange() {
    undoBar.applyTheme()
    applyPalette()
  }

  private func applyPalette() {
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    list.palette = TiebaChromePalette.listPalette()
    list.refreshVisibleRowsSurface()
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
