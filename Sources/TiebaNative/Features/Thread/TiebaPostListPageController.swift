// 帖子详情 / 楼中楼两页的共享骨架（TiebaThreadViewController / TiebaSubpostsViewController）：
// 列表（TiebaKindListContentView）+ 首屏骨架 + 状态块 + toast 药丸的装配与约束、
// 生命周期、代际校验下的分页状态、媒体可见性上报、图片查看器入口、登录门卫。
// 数据源（接口 / 行模型 / 行事件）由子类实现——本类不碰任何接口。
//
// ⚠️ 顶栏双击回顶**不在这里**：由 UI/Chrome/TiebaNavDoubleTapToTop.swift 统一安装到
// 每根入窗导航栏（单击武装 + 400ms 判窗，绕开 iOS 27 上 numberOfTapsRequired=2
// "单击即触发"的实证缺陷）。这里原先另挂了一只 numberOfTapsRequired=2，同一根栏上
// 两个识别器互不排斥 → 一次双击触发两次回顶（且踩中上面那个缺陷）。已整层删除。
import UIKit
import os

extension TiebaRowPageDriver {
  // 驱动可能重放同一对闭包。每次 prepare 只创建局部值，锁内仅交接完整快照。
  func publishPostRows<Page: Sendable>(
    fresh: Bool, appendOnly: Bool,
    prepare: @escaping @Sendable (String, CGFloat) -> Page?,
    land: @escaping @MainActor (String, Page) -> Void
  ) {
    let ready = OSAllocatedUnfairLock(initialState: Optional<(String, CGFloat, Page)>.none)
    publishPrepared(fresh: fresh || pageKey.isEmpty, appendOnly: appendOnly && !pageKey.isEmpty) { key, width in
      guard let page = prepare(key, width) else { return }
      ready.withLock { value in
        guard !Task.isCancelled else { return }
        value = (key, width, page)
      }
    } land: { [weak self] key in
      let result = ready.withLock { value in
        defer { value = nil }
        return value
      }
      guard let (preparedKey, width, page) = result,
            preparedKey == key, width == self?.publishedWidth else { return }
      land(key, page)
    }
  }
}

class TiebaPostListPageController: UIViewController {
  private var contentSizeRegistration: UITraitChangeRegistration?

  private var observedSessionUid: String?
  /// 偏好实时观察（RAII：持有即订阅、释放即注销）。设置页改字号/外观/隐藏媒体/
  /// 显示等级/时间格式/隐藏屏蔽内容等任何烘进行模型的偏好时，在屏或栈内页面立即重推。
  private var preferenceObservation: TiebaPreferenceObservation?
  /// 账号切换代际：点赞/点踩/投票/收藏等写操作回包按代际丢弃，不能写回新账号状态。
  var sessionEpoch = 0

  isolated deinit {
    reloadTask?.cancel()
    loadMoreTask?.cancel()
    _driver?.cancelPendingPublish()
    NotificationCenter.default.removeObserver(self)
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    // 登录/登出/切号：本页在屏或在栈里时也要按新账号重拉，不能停在旧账号的
    // 点赞/收藏态与在途响应上。
    observedSessionUid = TiebaSession.activeUid
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleSessionDidChange(_:)),
      name: TiebaSession.didChangeNotification,
      object: nil
    )
    preferenceObservation = TiebaPreferenceChange.observeKey(keys: Self.preferenceKeys) { [weak self] key in
      self?.handlePreferenceDidChange(changedKey: key)
    }
    // iOS Settings 里改字号的实时回归：只重排当前行模型/量高，不重建数据源。
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (self: TiebaPostListPageController, _: UITraitCollection) in
      TiebaTypography.invalidateForSystemContentSizeCategoryChange()
      self.discardReuseMemoForAppearance()
      self.publish(fresh: true)
    }
  }

  // MARK: - 共享子视图

  let list = TiebaKindListContentView()
  let stateView = UIContentUnavailableView(configuration: .loading())
  let pill = TiebaPhotoBrowserPillView()
  /// 首屏骨架（形状/数量各页不同；首次访问时按子类覆写值创建）。
  private(set) lazy var skeletonView = TiebaSkeletonList(variant: skeletonVariant, count: skeletonCount)

  // MARK: - 共享状态

  /// 发布给列表的行数据（应用 hideBlockedContent 过滤后，与行下标一一对应）。
  var rowPosts: [TiebaThreadPost] = []
  /// 当前行内容身份（与 rowPosts 同序，随整页发布更新；单行点赞/点踩只改对应槽位，
  /// 不再每次重算整页 O(N) 指纹）。
  var rowIdentities: [TiebaRowDiff.Entry.Identity] = []
  /// postId → rowPosts 下标（随整页发布重建；单行更新时免去线性查找）。
  var rowIndexById: [String: Int] = [:]
  /// 行页驱动：**页键、宽度闸门、发布序号、回主双守卫都归它**。
  /// 子类只负责「造模型 + 整页测量」（帖子行模型带页级上下文，字典还原不出来）。
  ///
  /// 懒建：前缀依赖子类自己的 id（thread-<tid> / subposts-<tid>-<pid>），
  /// 那些属性在 viewDidLoad 之后才确定；driver 自己再追加实例域与发布序号。
  private var _driver: TiebaRowPageDriver?
  var driver: TiebaRowPageDriver {
    if let driver = _driver { return driver }
    let driver = TiebaRowPageDriver(list: list, keyPrefix: driverKeyPrefix)
    _driver = driver
    return driver
  }
  /// 页键命名空间前缀（子类覆写）。
  var driverKeyPrefix: String { "post" }
  /// 当前页键。**只读镜像**：唯一写者是 driver（见 publishPrepared）。
  var pageKey: String { _driver?.pageKey ?? "" }
  var currentPage = 1
  var hasMore = false
  var isLoading = false
  var isLoadingMore = false
  /// 翻页数据到位后等列表后台测量真正 land 再收 footer / 释放 isLoadingMore。
  var loadMoreAwaitingLand = false
  var isUserRefresh = false
  /// 当前刷新/翻页任务句柄（子类用 `[weak self]` 启动；新请求或离开页面时取消）。
  var reloadTask: Task<Void, Never>?
  var loadMoreTask: Task<Void, Never>?
  var inFlight: Set<String> = []
  var mediaVisibleKeys: Set<String> = []
  var visibleRange: (start: Int, end: Int)?
  /// 替换式加载（reload / jump）自增的代际号；在途 loadMore 回来时代际不符即丢。
  /// 否则「只看楼主 / 倒序」替换 posts 后，旧排序页仍以 replacing:false 追加并覆盖 currentPage。
  var loadGeneration = 0
  /// 上一次推页时消费的偏好快照（外观档/字号/隐藏媒体/显示 IP、等级、用户名、时间、
  /// 隐藏屏蔽内容/多图网格/图片清晰度/吧名/浮动栏等）。nil = 还没推过。
  /// 这些值全部烘进行模型或页面 chrome；变化后必须丢弃上一轮模型复用并整页重推，
  /// 否则会停在旧几何/旧文案上（设置页返回或偏好广播两条路径共用这一判据）。
  private var publishedPreferenceSignature: String?

  /// 所有会影响帖子/楼中楼行模型或页面 chrome 的偏好键。
  static let preferenceKeys: [String] = [
    "hideMedia", "showIpLocation", "showLevelBadge", "showLevelTitle",
    "showBothUsername", "hideBlockedContent", "imageGridLayout", "immersiveThreadMedia",
    "imageLoadType", "dataSaverMode", "blockVideo", "videoAutoplay",
    "imageDarkenWhenNight", "timestampStyle", "cardContentFlush",
    "threadShowForumName", "showShortcutInThread", "entranceAnimation",
    TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey,
    TiebaTypography.followsBodyKey, TiebaTypography.titleSizeKey,
    TiebaTypography.legacyScaleKey, TiebaListAppearance.key,
  ]

  /// 只影响页面 chrome（顶栏吧名 / 浮条 / 入场动画），不影响任何行模型几何：
  /// 命中这些键时只刷 chrome，不整页丢模型复用并后台重测。
  static let chromeOnlyPreferenceKeys: Set<String> = [
    "showShortcutInThread", "entranceAnimation", "threadShowForumName",
  ]

  // MARK: - 子类差异（覆写）

  var skeletonVariant: TiebaSkeletonVariant { .row }
  var skeletonCount: Int { 8 }
  /// 骨架首行内白（旧实现各页 paddingTop：帖子页 12 / 楼中楼 8）。
  var skeletonInsetTop: CGFloat { 8 }
  private var pillBottomConstraint: NSLayoutConstraint?
  var readingToolbarHeight: CGFloat { 0 }
  /// 触底阈值（楼中楼页 0.5）。
  var reachEndThreshold: CGFloat { 0.3 }
  /// 空态主标题/副标题（两页文案不同）。
  var emptyTitleText: String { "暂无回复" }
  var emptySecondaryText: String { "" }

  /// 外观档切档后、重推**之前**：子类在这里丢掉"上一轮模型"的复用备忘。
  /// 复用判据比的是内容指纹与宽度，看不见几何 —— 不清掉，新几何会被旧模型顶回去。
  func discardReuseMemoForAppearance() {}

  // MARK: - 生命周期

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    // 首次出现只登记偏好签名；返回本页时若外观/正文字号/标题字号/多图网格/媒体偏好
    // 或屏蔽表任一变化，抛弃上一轮模型复用并按新测量链整页重推。
    if syncPreferenceState() {
      discardReuseMemoForAppearance()
      if !pageKey.isEmpty { publish(fresh: true, anchor: readingAnchor()) }
    }
    // 偏好/主题可能在本屏离开期间被改（设置页）：每次出现现读。
    refreshPagePreferences()
    applyPalette()
    applyInsets()
    // inset 已按新偏好缩了，浮动栏/胶囊的显隐也必须跟着——它此前只在 showState/showList
    // 两个数据落地路径里同步过，从设置页返回时胶囊会压住末行（反向则留一条死带）。
    applyChromeVisibility()
  }

  /// 当前影响行模型/页面 chrome 的偏好快照（任意变化都等于「这一页要重推」）。
  private func preferenceSignature() -> String {
    [
      String(TiebaListAppearance.generation),
      String(TiebaTypography.generation),
      String(TiebaTypography.textGeneration),
      String(TiebaTypography.titleGeneration),
      TiebaPreferenceSnapshot.string("imageLoadType") ?? "smart_origin",
      TiebaPreferenceSnapshot.string("dataSaverMode") ?? "high",
      TiebaPreferenceSnapshot.bool("hideMedia", default: false) ? "1" : "0",
      TiebaPreferenceSnapshot.bool("blockVideo", default: false) ? "1" : "0",
      TiebaPreferenceSnapshot.bool("videoAutoplay", default: false) ? "1" : "0",
      TiebaPreferenceSnapshot.bool("imageDarkenWhenNight", default: false) ? "1" : "0",
      TiebaPreferenceSnapshot.bool("showIpLocation", default: true) ? "1" : "0",
      TiebaPreferenceSnapshot.bool("showLevelBadge", default: true) ? "1" : "0",
      TiebaPreferenceSnapshot.bool("showLevelTitle", default: false) ? "1" : "0",
      TiebaPreferenceSnapshot.bool("showBothUsername", default: false) ? "1" : "0",
      TiebaPreferenceSnapshot.string("timestampStyle") ?? "relative",
      TiebaPreferenceSnapshot.bool("hideBlockedContent", default: false) ? "1" : "0",
      TiebaPreferenceSnapshot.bool("immersiveThreadMedia", default: true) ? "1" : "0",
      TiebaPreferenceSnapshot.bool("imageGridLayout", default: false) ? "1" : "0",
      TiebaPreferenceSnapshot.bool("cardContentFlush", default: true) ? "1" : "0",
      TiebaPreferenceSnapshot.bool("threadShowForumName", default: true) ? "1" : "0",
      TiebaPreferenceSnapshot.bool("showShortcutInThread", default: true) ? "1" : "0",
      TiebaPreferenceSnapshot.bool("entranceAnimation", default: true) ? "1" : "0",
      String(TiebaBlockStore.changeVersion),
    ].joined(separator: "|")
  }

  private func syncPreferenceState() -> Bool {
    let next = preferenceSignature()
    let changed = publishedPreferenceSignature != nil && publishedPreferenceSignature != next
    publishedPreferenceSignature = next
    return changed
  }

  private func refreshPagePreferences() {
    // 帖子页/楼中楼首屏由骨架同帧切到完整行：行级入场会让新显出的行从 opacity 0
    // 淡入，骨架撤掉当帧正文发白。这里固定关闭行级入场；entranceAnimation 偏好
    // 仍服务其它列表页与后续页面。
    list.entranceAnimationEnabled = false
    refreshPreferences()
  }

  /// 偏好广播（设置页写盘即时触发）：与 viewWillAppear 同一判据，但离屏/被覆盖页不立刻
  /// 整页丢复用重测（由 viewWillAppear 的 syncPreferenceState 补推），chrome-only 键不触发重推。
  private func handlePreferenceDidChange(changedKey: String) {
    guard isViewLoaded, viewIfLoaded?.window != nil else { return }
    if changedKey.isEmpty == false, Self.chromeOnlyPreferenceKeys.contains(changedKey) {
      // 消费签名并只刷新 chrome（浮条/入场/顶栏吧名），不丢弃行模型。
      _ = syncPreferenceState()
      refreshPagePreferences()
      applyInsets()
      applyChromeVisibility()
      (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
      return
    }
    guard syncPreferenceState() else { return }
    discardReuseMemoForAppearance()
    refreshPagePreferences()
    applyPalette()
    applyInsets()
    applyChromeVisibility()
    if !pageKey.isEmpty { publish(fresh: true, anchor: readingAnchor()) }
    (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    // 从子页/查看器返回：重算可见集并明确上报（nil 语义是"未接入=全部可见"，会让
    // 离屏视频被当成可见而自动起播；清缓存后再刷新才能恢复真实可见性）。
    mediaVisibleKeys.removeAll()
    refreshMediaVisibility()
    if let host = parent as? TiebaRouteHostViewController { host.syncNativeScreenChrome() }
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    TiebaThreadMediaCoordinator.shared.setVisibleKeys([])
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    // 真正离开页面（pop/dismiss）才取消在途请求与测量；push 子页（楼中楼/看图）不打断本页加载。
    if isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed {
      cancelLoadTasks()
      _driver?.discardPendingPublish()
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyInsets()
    // 列表用 contentInsetAdjustmentBehavior = .never：滚动条内白需与内容内白同步，
    // 否则底部滚动条会压进 Home Indicator 区域。
    let indicatorInsets = UIEdgeInsets(
      top: list.contentInsetTop, left: 0, bottom: list.contentInsetBottom, right: 0
    )
    if list.collectionView.verticalScrollIndicatorInsets != indicatorInsets {
      list.collectionView.verticalScrollIndicatorInsets = indicatorInsets
    }
    syncContentScrollView()
    // 行宽契约 = 列表宽 − 2×horizontalInset（内缩含内容列居中留白）。
    let width = TiebaLayout.quantize(list.bounds.width - list.horizontalInset * 2)
    // 宽度变化（旋转/分屏）必须按新宽度重测重推：行高按精确宽度键控，旧宽度的度量
    // 会被宽度闸门拒绝（新宽度下只有可见窗口能当场同步补测，其余行等本轮重推落地）。
    // 宽度闸门与"宽度未就位就暂存"都归 driver：这里只把量化宽度交给它。
    driver.updateWidth(width, readingHeight: view.safeAreaLayoutGuide.layoutFrame.height.rounded(.down)) { [weak self] in
      guard let self else { return }
      self.publish(fresh: false, anchor: self.readingAnchor())
    }
  }

  private var scrollRevision = 0
  var postRevision = 0

  // 在替换 rowPosts 前保留原顺序。裁掉首行时优先找下一条幸存回复，再找上一条。
  func anchorRestorer(_ anchor: TiebaListContentAnchor?) -> @MainActor () -> Void {
    guard let anchor else { return {} }
    let ids = rowPosts.map(\.id)
    let revision = scrollRevision
    var consumed = false
    return { [weak self] in
      guard !consumed, let self, self.scrollRevision == revision else { return }
      consumed = true
      self.list.collectionView.layoutIfNeeded()
      let origin = anchor.fallbackIndex
      if ids.indices.contains(origin) {
        for distance in ids.indices {
          for i in [origin + distance, origin - distance] where ids.indices.contains(i) {
            guard !ids[i].isEmpty, let index = self.rowIndexById[ids[i]],
                  self.rowIdentities.indices.contains(index) else { continue }
            var mapped = TiebaListContentAnchor(
              identity: self.rowIdentities[index], offsetFromViewportTop: anchor.offsetFromViewportTop,
              fallbackIndex: index, fallbackMinY: anchor.fallbackMinY)
            mapped.dragGeneration = anchor.dragGeneration
            mapped.sequence = anchor.sequence
            if i == origin { mapped.readingLine = anchor.readingLine }
            self.list.restoreContentScrollAnchor(mapped)
            return
          }
        }
      }
      self.list.restoreContentScrollAnchor(anchor)
    }
  }

  private func readingAnchor() -> TiebaListContentAnchor? {
    let scroll = list.collectionView
    guard !list.isHidden, !scroll.isTracking, !scroll.isDragging, !scroll.isDecelerating,
      scroll.contentOffset.y + scroll.adjustedContentInset.top > 1 else { return nil }
    return list.captureContentScrollAnchor()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyInsets()
  }

  // MARK: - 装配（子类在 viewDidLoad 里调用）

  /// 共享子视图 + 约束（list/state/skeleton 全出血；pill 居中停靠）。
  func installSharedSubviews() {
    list.isHidden = true
    stateView.isHidden = true
    skeletonView.isHidden = true
    for subview in [list, stateView, skeletonView, pill] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    let pillBottom = pill.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24)
    pillBottomConstraint = pillBottom
    NSLayoutConstraint.activate([
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: view.topAnchor),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: view.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      skeletonView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      skeletonView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      skeletonView.topAnchor.constraint(equalTo: view.topAnchor),
      skeletonView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      pillBottom,
      pill.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.82),
      pill.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.floatingMaxWidth),
    ])
  }

  /// 列表事件/入场动画等两页同款的装配（子类可再补 onScroll 等）。
  func configureSharedList() {
    list.onListEvent = { [weak self] event in self?.handleListEvent(event) }
    list.onPostEvent = { [weak self] index, event in self?.handlePostEvent(index, event) }
    list.onScroll = { [weak self] scrollView in
      if scrollView.isDragging || scrollView.isTracking { self?.scrollRevision &+= 1 }
      self?.handleSharedScroll(scrollView)
    }
    // 首屏骨架撤掉当帧正文必须是 opacity 1（见 refreshPagePreferences）。
    list.entranceAnimationEnabled = false
    // 行间距和回复分隔线由 PostRow 布局统一输出。
    // 列表不再额外叠加硬编码的 1pt 发际线缝隙，避免双间距/双分隔。
    list.separatorHeight = 0
    list.reachEndThreshold = reachEndThreshold
    // 缺页自愈的接线归 driver（它在 init 里装 onPageDataMissing，并用同一页键重推）。
    // 这里**不要**再装一次：后装的会顶掉 driver 那份，重推就退回"手动 publish"。
  }

  /// 同页键重推（缺页自愈出口）现在归 driver：`republishCurrentPage()` 会用它上次
  /// 存下的 prepare/land 以同页键重跑一遍。页面侧不再自己兜第二道节流 ——
  /// 列表侧的 notifyPageDataMissing 已经按同一套自适应节流（0.5s 起步、离屏取最大间隔）。

  /// 列表自带 refreshControl 且 contentInsetAdjustmentBehavior = .never：顶部内白自补。
  /// 滚动收起期间保留栏高，避免列表滚动范围随方向反复变化。
  final var leadingMediaHeight: CGFloat = 0

  func applyInsets() {
    // 横屏及极矮图片要给标题留出安全区。只有足够高的媒体才从系统栏下方延伸。
    let top = view.safeAreaInsets.top
    list.contentInsetTop = leadingMediaHeight >= top + 100 ? 0 : top
    let height = readingToolbarHeight
    list.contentInsetBottom = view.safeAreaInsets.bottom + height + TiebaDesignSystem.Space.ms
    let bottom = -(height + 24)
    if pillBottomConstraint?.constant != bottom { pillBottomConstraint?.constant = bottom }
    skeletonView.contentInsets = UIEdgeInsets(
      top: view.safeAreaInsets.top + skeletonInsetTop,
      left: 0,
      bottom: 24,
      right: 0
    )
  }

  /// 阅读面从导航栏下延伸到工具栏下。分组色只用于主帖与讨论区之间的间隔。
  func applyPalette() {
    let theme = TiebaChromeTheme.current
    let paper = theme.pageBackground
    skeletonView.isDark = theme.dark
    skeletonView.cardColor = paper
    view.backgroundColor = paper
    stateView.backgroundColor = paper
    // 使用列表自己的覆盖入口，切换卡片/扁平时也不会回写成分组底色。
    list.pageBackgroundOverride = paper
    var palette = TiebaSimpleRowPalette.default
    palette.base.card = paper
    palette.base.primary = theme.tint
    palette.base.chip = theme.selectedBackground
    palette.base.onChip = theme.selectedForeground
    list.palette = palette
    list.refreshVisibleRowsSurface()
  }

  func handleSharedScroll(_ scrollView: UIScrollView) {}

  func scrollListToTop(animated: Bool) {
    list.scrollToTop(animated: animated && !TiebaReduceMotion.isEnabled)
  }

  // MARK: - 列表事件（两页同款）

  func handleListEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .reachEnd, .footerTap:
      loadMore()
    case .refreshRequested:
      isUserRefresh = true
      reload()
    case .visibleRangeChange(let start, let end, _):
      visibleRange = (start, end)
      refreshMediaVisibility()
    default:
      break
    }
  }

  /// 离屏音视频暂停（原 mediaBusStore 的 viewability 路径；两页行模型同构）。
  var visibleParentPlan: TiebaPostRowPlan? { nil }

  func refreshMediaVisibility() {
    var keys: Set<String> = []
    visibleParentPlan?.collectMediaKeys(into: &keys)
    let range = visibleRange ?? (0, max(rowPosts.count - 1, 0))
    let start = max(range.start, 0)
    let end = min(range.end, rowPosts.count - 1)
    if start <= end {
      for index in start...end {
        guard let model = TiebaPostRowMetrics.shared.row(pageKey: pageKey, index: index) else {
          continue
        }
        model.plan.collectMediaKeys(into: &keys)
      }
    }
    guard keys != mediaVisibleKeys else { return }
    mediaVisibleKeys = keys
    TiebaThreadMediaCoordinator.shared.setVisibleKeys(keys)
  }

  /// 会话变化（登出/换号/首次登录）：同 uid 的 refreshProfile 二次通知忽略。
  @objc private func handleSessionDidChange(_ notification: Notification) {
    let uid = TiebaSession.activeUid
    guard uid != observedSessionUid else { return }
    observedSessionUid = uid
    sessionDidChange()
  }

  /// 订阅去重后真正发生账号变化时的清理与重拉钩子（子类可覆写补自己的状态）。
  func sessionDidChange() {
    sessionEpoch &+= 1
    inFlight.removeAll()
    cancelLoadTasks()
    loadGeneration += 1
    isLoading = false
    isUserRefresh = false
    mediaVisibleKeys.removeAll()
    TiebaThreadMediaCoordinator.shared.setVisibleKeys([])
    // 旧账号的在途测量/发布一律作废，避免晚到结果覆写新账号列表。
    driver.discardPendingPublish()
    // 切号作废旧代际的加载态药丸（旧任务 defer 因代际不符不会再收它）。
    pill.hide()
    reload()
  }

  /// 取消本页在途的刷新/翻页任务（新代际接管、或页面真正离开时调用）。
  func cancelLoadTasks() {
    let wasLoadingMore = isLoadingMore
    reloadTask?.cancel()
    reloadTask = nil
    loadMoreTask?.cancel()
    loadMoreTask = nil
    // 旧代际的翻页任务已作废：立即放开翻页闸门；旧任务收尾时按代际丢弃，
    // 不能再把新代际正在进行的翻页标志清掉（否则重复触底发两页）。
    isLoadingMore = false
    loadMoreAwaitingLand = false
    // 被取消的翻页不会走自己的 defer 复位页脚；不恢复会永久停在 .loading。
    if wasLoadingMore, !list.isHidden {
      list.footerState = hasMore ? .more : .none
    }
  }

  // MARK: - 门卫 / 工具

  var isLoggedIn: Bool { !TiebaBackgroundSnapshot.shared.bduss.isEmpty }

  func requireLogin() -> Bool {
    guard isLoggedIn else {
      pill.showResult(success: false, text: "请先登录")
      TiebaNavigator.shared.navigate(.login)
      return false
    }
    return true
  }

  func runOnce(_ key: String) -> Bool {
    guard !inFlight.contains(key) else { return false }
    inFlight.insert(key)
    return true
  }

  func finishOnce(_ key: String) {
    inFlight.remove(key)
  }

  /// 带账号代际的动作收尾：sessionDidChange 会 `inFlight.removeAll()` 并清出同 key
  /// 给新账号；旧账号在途任务晚到时若直接 remove 会把新账号的同 key 在途锁误删，
  /// 让同一动作并发发两次、失败回滚/成功提示交错。代际不符时只退出、不碰新锁。
  func finishOnce(_ key: String, epoch: Int) {
    guard sessionEpoch == epoch else { return }
    inFlight.remove(key)
  }

  var presenterViewController: UIViewController { parent ?? self }

  /// 查看器顶栏标题：回复文字前 30 字（与旧实现同规则）。
  static func floorSummary(_ post: TiebaThreadPost) -> String {
    let text = TiebaPostRowText.orderedText(post, filter: .load())
      .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return text.count > 30 ? "\(text.prefix(30))…" : text
  }

  /// 图片查看器（行模型图片值类型直构；transition 起点 = 触发图 rect）。
  func presentImageBrowser(post: TiebaThreadPost, index: Int, rect: CGRect, contextTitle: String) {
    guard let rowIndex = rowPosts.firstIndex(where: { $0.id == post.id }),
          let model = TiebaPostRowMetrics.shared.row(pageKey: pageKey, index: rowIndex),
          model.post.id == post.id, !model.imagesHidden, model.images.indices.contains(index)
    else { return }
    // 非法 URL 的图片会被 compactMap 丢弃 ⇒ 查看器页号与行内图片下标不再相等。
    // 建双向映射：initialIndex 用「原始下标 → 有效页号」，退出几何用「有效页号 → 原始下标」。
    var items: [TiebaPhotoItem] = []
    var indexMap: [Int: Int] = [:]
    var reverseMap: [Int] = []
    for (rawIndex, image) in model.images.enumerated() {
      guard let item = TiebaPhotoItem(image: image, preferences: model.preferences) else { continue }
      indexMap[rawIndex] = items.count
      reverseMap.append(rawIndex)
      items.append(item)
    }
    guard !items.isEmpty else { return }
    guard let initialIndex = indexMap[index] else { return }
    let pageToRaw = reverseMap
    let sourceProvider: TiebaPhotoBrowser.SourceFrameProvider = { [weak self] pageIndex in
      guard pageToRaw.indices.contains(pageIndex) else { return nil }
      let rawIndex = pageToRaw[pageIndex]
      guard let self, let current = self.rowPosts.firstIndex(where: { $0.id == post.id }),
            let row = TiebaPostRowMetrics.shared.row(pageKey: self.pageKey, index: current),
            row.post.id == post.id, row.images.indices.contains(rawIndex) else { return nil }
      let original = model.images[rawIndex]
      let now = row.images[rawIndex]
      guard original.src == now.src, original.bigSrc == now.bigSrc,
            original.originSrc == now.originSrc else { return nil }
      return self.list.postImageWindowRect(rowIndex: current, imageIndex: rawIndex)
    }
    TiebaPhotoBrowser.present(
      items: items,
      initialIndex: initialIndex,
      transition: TiebaPhotoTransition(frame: rect, contextTitle: contextTitle),
      // 源图与圆角直接取自行视图/布局常量，省掉转场起手对整个 window 的视图树扫描。
      sourceImage: list.postImage(rowIndex: rowIndex, imageIndex: index),
      sourceFrameProvider: sourceProvider,
      sourceCornerRadius: model.plan.edgeToEdgeImage ? 0 : TiebaPostRowLayout.imageRadius
    )
  }

  // MARK: - 状态视图

  enum State {
    case loading
    case empty
    case error(String)
    /// 缺少帖子/楼层 ID 等不可恢复错误：不挂无意义的重试键。
    case unavailable(String)
  }

  /// 同拍提交 列表 / 状态块 / 骨架 的显隐：先让 incoming 可见并强制布局一趟，
  /// 再在同一个关闭隐式动画的 CATransaction 内隐藏 outgoing。这样骨架→内容（或内容→
  /// 状态块）不会出现"旧层已撤、新层还没画"的空白帧/跳动。不叠 alpha 动画：帖子页首屏
  /// 必须一次性原子落地，不能被拆成两阶段闪动；Reduce Motion 下也天然静态。
  func commitPresentation(
    listVisible: Bool,
    stateVisible: Bool,
    skeletonVisible: Bool
  ) {
    guard isViewLoaded else { return }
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
    }
  }

  func showState(_ state: State) {
    _driver?.discardPendingPublish()
    var showsLoadingSkeleton = false
    switch state {
    case .loading:
      // 首次加载且无行：骨架（原 loading && rows.length === 0 分支）
      showsLoadingSkeleton = true
      stateView.configuration = UIContentUnavailableConfiguration.loading()
    case .empty:
      stateView.configuration = TiebaContentUnavailable.empty(
        image: "bubble.left",
        text: emptyTitleText,
        secondaryText: emptySecondaryText,
        buttonTitle: "刷新",
        onButton: { [weak self] in self?.reload() }
      )
    case .error(let message):
      stateView.configuration = TiebaContentUnavailable.error(message) { [weak self] in
        self?.reload()
      }
    case .unavailable(let message):
      var config = UIContentUnavailableConfiguration.empty()
      config.image = UIImage(systemName: "exclamationmark.triangle")
      config.text = "无法打开"
      config.secondaryText = message
      stateView.configuration = config
    }
    commitPresentation(
      listVisible: false,
      stateVisible: !showsLoadingSkeleton,
      skeletonVisible: showsLoadingSkeleton
    )
    applyChromeVisibility()
  }

  func showList() {
    // 行还没测量落地时不让位：整页测量在后台跑，数据到手 ≠ 行能画；提前让位就是
    // 页头/页脚先画出来、正文一片空白（用户报的"楼中楼只显示没有更多了、等一会
    // 才出内容"）。
    list.revealWhenReady { [weak self] in
      guard let self else { return }
      self.commitPresentation(listVisible: true, stateVisible: false, skeletonVisible: false)
      self.syncContentScrollView()
      self.applyChromeVisibility()
    }
  }

  /// 把列表交给系统跟踪（导航栏滚动边缘材质/模糊 + 底栏收纳 + 状态栏回顶）。
  ///
  /// 帖子页/楼中楼页的列表是顶到屏幕顶、从透明导航栏下滚过的；此前未调
  /// `setContentScrollView`，系统拿不到滚动件就不会渲染顶栏背景/边缘模糊，滚起来
  /// 返回按钮与吧名胶囊直接叠在正文上。宿主只在自身布局趟解析一次，而列表要等
  /// 数据落地才显形/挂载，所以由页面自己在列表可见与每次布局时登记。
  func syncContentScrollView() {
    let scrollView = list.collectionView
    setContentScrollView(scrollView, for: .top)
    setContentScrollView(scrollView, for: .bottom)
  }

  /// 供导航壳解析主滚动视图（底栏收纳/状态栏回顶/系统跟踪的唯一名额）。
  func screenPrimaryScrollView() -> UIScrollView? { list.collectionView }

  // MARK: - 子类实现（本类不做数据访问）

  /// 每次出现现读偏好（如帖子页的 showShortcut）。
  func refreshPreferences() {}
  func reload() {}
  func loadMore() {}
  func publish(fresh: Bool, anchor: TiebaListContentAnchor? = nil) {}
  func handlePostEvent(_ index: Int, _ event: TiebaPostRowEvent) {}
  /// 状态视图/列表切换后同步各页自己的 chrome（帖子页的浮动栏靠它显隐）。
  func applyChromeVisibility() {}
}
