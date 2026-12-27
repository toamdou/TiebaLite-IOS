// 吧页（旧实现）：数据 TiebaForumFeedAPI（frsPage proto +
// 关注/签到表单通道），列表 = TiebaKindListContentView 的 feed 行（与信息流卡片
// 同一份 TiebaRowMetrics/TiebaFeedRowView），吧名片/分段/排序/分类行做进滚动头
// （TiebaForumHeaderView），FAB、分类 sheet、顶栏更多菜单全在原生。
//
// 拆分（行为不变）：生命周期/属性在本文件；数据面 → +Data.swift，交互面 → +Action.swift，
// 布局与状态 → +Layout.swift，板块分页与 JXPagingView 代理 → +Paging.swift。
import JXPagingView
import UIKit

final class TiebaForumViewController: UIViewController, TiebaNativeScreen {
  var contentSizeRegistration: UITraitChangeRegistration?
  var screenRightBarItems: [UIBarButtonItem]? { barItems() }
  /// 导航栏紧凑标题：随 Hero 折叠进度透明显隐（稳定实例，避免反复重建）。
  let compactTitleView = TiebaForumCompactTitleView()
  var screenTitleView: UIView? { compactTitleView }

  let forumName: String
  let routeForumId: String

  let stateView = TiebaStateContentView()
  let stateHeaderHost = UIView()
  var stateHeader: TiebaForumHeaderView?
  var stateHeaderHeight: NSLayoutConstraint?
  /// 空态页头宽 = 内容列宽（与列表页头同列同宽，量多少画多少）。
  var stateHeaderWidth: NSLayoutConstraint?

  // FAB（原 GlassView + HdrPressable 的等价：iOS 26 起原生液态玻璃圆钮）
  let fab = UIButton(type: .system)
  /// 宽屏（iPad/横屏）下 FAB 贴内容列右缘而非屏幕边缘；常数随布局趟更新。
  var fabTrailingConstraint: NSLayoutConstraint?

  // ── 数据（原 forumStore 的分桶，按 tab 各一份）──
  var cardRevision: UInt64 = 0
  var card: TiebaForumCard? {
    didSet { cardRevision &+= 1 }
  }
  var buckets: [[TiebaTypedFeedItem]] = [[], [], []]
  var pages = [1, 1, 1]
  var hasMores = [true, true, true]
  var currentTab = 0

  // ── F-A：服务端板块 + JXPagingView（吧头 + 吸顶板块栏 + 左右分页）──
  /// 当前生效的板块序（首屏由 frs/page.nav_tab_info 解析；无 navTab 时回退三档）。
  var boards: [TiebaForumBoard] = TiebaForumBoards.fallback
  var boardsResolved = false
  /// 板块分段栏：JXPagingView 的吸顶 section header，滚到页头收拢后停在安全区下方。
  let boardsBar = TiebaForumBoardsBarView(frame: .zero)
  /// 吸顶板块栏的全宽宿主：透明，靠系统滚动边缘效果承托；两侧不铺实色色带。
  let pinHeaderHost = UIView()
  /// 吸顶板块栏的滚动边缘关联（iOS 26+），跟随当前板块子列表。
  var boardsBarEdgeInteraction: AnyObject?
  var boardsBarHeightConstraint: NSLayoutConstraint?
  /// 吸顶栏高度变化（Dynamic Type）后待刷新 JXPagingView section header。
  var pinHeaderHeightNeedsReload = false
  /// 吧头（JXPagingView 的 tableHeaderView）：动态模式下只留吧名片，三行交给吸顶栏。
  var pagingHeader: TiebaForumHeaderView?
  /// 页头居中列容器：JXPagingView 把 tableHeaderView 拉满整宽，iPad/宽屏下
  /// 内部页头按 700pt 有效列宽居中（与列表行同列）。
  var pagingHeaderContainer: UIView?
  var pagingHeaderWidthConstraint: NSLayoutConstraint?
  var pagingBuilt = false
  var lastPagingHeaderHeight = 0
  var lastPinHeaderHeight = 0
  /// P2-4：布局趟缓存。只有 bounds / safeArea / 列宽变化或页头内容脏了才重算，
  /// 避免每次 viewDidLayoutSubviews 都全量 applyInsets/updateWidth/测页头。
  var lastLayoutSize: CGSize = .zero
  var lastLayoutSafeAreaInsets: UIEdgeInsets = .zero
  var lastLayoutColumnWidth: CGFloat = 0
  var headerHeightNeedsUpdate = true
  var boardLists: [Int: TiebaForumBoardListView] = [:]
  var currentPalette = TiebaChromePalette.listPalette()
  /// 页头专用色板：暗色下把作为填充色的 primary 压深，保证关注按钮等白字对比度。
  var currentHeaderPalette = TiebaChromePalette.listPalette()
  lazy var pagingView = JXPagingView(delegate: self, listContainerType: .scrollView)
  var sortType = 0
  var classifyId: String?
  var classifies: [TiebaForumClassify] = []
  var expandedIds: Set<String> = []
  var likeMirror: [String: Bool] = [:]
  var likeGeneration: [String: Int] = [:]
  var likeTasks: [String: Task<Void, Never>] = [:]
  var isFollowActionInFlight = false
  var isSignActionInFlight = false
  var needsSignVerification = false
  var membershipPending = true
  var signDay = TiebaFollowedForums.today()
  var confirmedSignDate: Date?
  var growthCheck: Task<Void, Never>?
  var checkedGrowthConflict = false
  var isDislikeActionInFlight = false
  /// 在途请求/预热任务句柄（离页与 deinit 时统一取消，避免任务持有 VC 或回写已退出页面）。
  var loadTasks: [LoadKey: Task<Void, Never>] = [:]
  var loadMoreTask: Task<Void, Never>?
  var bootstrapTask: Task<Void, Never>?
  var isInstallingBootstrap = false
  var revalidateTask: Task<Void, Never>?
  /// 吧默认排序只播种一次（进新吧会话）。
  var didSeedSort = false
  var loadingBoards: Set<Int> = []
  var isLoading: Bool { loadingBoards.contains(currentTab) }
  var isLoadingMore = false
  /// 当前在途翻页所属板块：切板/刷新取消翻页时据此复位对应板块的页脚（避免停在 .loading）。
  var loadMoreBoard: Int?
  /// 翻页数据已落地但列表后台测量尚未完成：等当前板块发布真正 land 再收 footer。
  var loadMoreAwaitingBoard: Int?
  /// 在途请求集合：同一份**语义**（tab/page/sort/classify）请求不重复发（见 load 的开头守卫）。
  /// sort/classifyId 必须进键：切排序/切分类后同一 (tab, page) 已是另一份请求，
  /// 只按 (tab, page) 去重会把新请求静默吞掉、旧请求随后按旧语义落地。
  struct LoadKey: Hashable {
    let tab: Int
    let page: Int
    let sort: Int
    let classifyId: String?
  }
  var inFlightLoads: Set<LoadKey> = []
  /// 每个在途 LoadKey 的归属代际：旧请求的 defer 只能摘掉自己仍拥有的键，
  /// 不能把同键的新请求（或 invalidateInFlight 后重建的集合项）删掉。
  var inFlightLoadSeqs: [LoadKey: Int] = [:]
  var isUserRefresh = false
  /// 翻页请求代际：刷新/换板块/换排序时作废旧翻页，defer 只允许当前 token 复位 isLoadingMore。
  var loadMoreToken = 0
  /// 每个板块各自的请求代际：切换/刷新某板块只作废该板块在途响应，不能把其它
  /// 板块的首屏请求一并作废（否则快速切换板块时后到的响应被丢弃、列表永久空白）。
  var loadSeqs: [Int: Int] = [:]
  func nextLoadSeq(for tab: Int) -> Int {
    let next = (loadSeqs[tab] ?? 0) + 1
    loadSeqs[tab] = next
    return next
  }
  /// 每个板块的内容修订号：SWR 回源通知异步解码后用它确认期间没有新数据落地。
  var boardRevision: [Int: Int] = [:]
  /// 板块首次加载失败信息（用于分页就绪后的板块级错误/重试覆盖层）。
  var boardErrors: [Int: String] = [:]
  /// 板块级永久错误（404/已删除/不存在）：覆盖层不给重试按钮。
  var boardPermanentErrors: Set<Int> = []
  /// 已成功完成过首屏加载的板块（用于区分「加载中」与「空」）。
  var boardLoaded: Set<Int> = []
  /// 行页发布（页键守卫 + 整页后台测量都收敛在 driver）：每个板块一份，滚动位置互不干扰。
  var drivers: [Int: TiebaRowPageDriver] = [:]
  var recordedVisit = false
  var lastScrollY: CGFloat = 0
  /// 上次已排预热的可见区间（滚动回调会高频重复同一段，用它收紧触发条件）。
  var lastWarmupRange: (start: Int, end: Int)?
  /// 顶边沿只认一次跨越：到达顶部时给一记克制回弹，后续贴顶帧不再重复起动画。
  var wasAtTop = true
  /// C3：iPad 指针高亮（圆形）。实例必须强引用（UIPointerInteraction.delegate 是 weak）。
  var fabPointer: TiebaPointerInteraction?
  /// 默认在页首隐藏：仅在滚动较深且方向为回滚时出现。
  var fabHidden = true
  /// touchDown 与 touchDragEnter 共用同一按压入口：同一次按压只发一次触觉。
  var fabPressActive = false
  /// 滚动方向门：累积 ΔY > 14pt 才翻转（上游 ListView.swift:1023-1029），见 TiebaScrollDirectionGate。
  var fabDirectionGate = TiebaScrollDirectionGate()
  var fabFunction = "refresh"

  /// 偏好实时观察（RAII：持有即订阅、释放即注销）。隐藏媒体/显示 IP/图片网格/字号
  /// 这类行级偏好在设置页改动后立即重推行（行版本串已含这些键，缓存自动失效）；
  /// 此前只靠 viewWillAppear 现读，改完退回本页之前看到的还是旧排版。
  private var preferenceObservation: TiebaPreferenceObservation?
  /// 会话观察去重（同 uid 的 refreshProfile 通知不触发整页清理）。
  var observedSessionUid = ""
  /// 上次发布时消费的屏蔽表版本：从设置/用户主页改完屏蔽词/拉黑返回本页时，
  /// 必须按新版本重推列表，否则旧行仍在屏上而 cachedInputs 已按新表过滤（点击错位）。
  var observedBlockVersion = -1
  /// 上次发布时消费的外观档/字号世代：偏好广播漏收时返回本页仍能识别并重推。
  var observedAppearanceGeneration: UInt64 = .max
  var observedTypographyGeneration: UInt64 = .max
  /// 账号切换代际：关注/签到等界面写操作的异步回包按代际丢弃，不能写回新账号状态。
  var sessionEpoch = 0

  var isLoggedIn: Bool { !TiebaBackgroundSnapshot.shared.bduss.isEmpty }

  init(name: String, forumId: String) {
    // 吧名规范形 = 不带"吧"后缀：标题/链接/浏览记录都自己追加"吧"，路由参数若带
    // （深链、分享链人工写成"XX吧"）就会叠成"XX吧吧"（用户实证）。
    self.forumName = name.tiebaForumName
    self.routeForumId = forumId.trimmingCharacters(in: .whitespacesAndNewlines)
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  // MARK: - 生命周期

  override func viewDidLoad() {
    super.viewDidLoad()
    for name in [UIApplication.didBecomeActiveNotification, UIApplication.significantTimeChangeNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(refreshSignDay), name: name, object: nil)
    }
    view.backgroundColor = TiebaForumSurface.pageBackground
    applyPalette()
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaForumViewController, _: UITraitCollection) in
      // 必须先失效字体缓存再测页头/吸顶栏：否则 headerSpec 里走 TiebaSimpleText
      // 的缓存字体仍是旧字号档，页头高度/行宽会按旧字号算错。
      TiebaTypography.invalidateForSystemContentSizeCategoryChange()
      controller.applyPalette()
      // headerSpec 里含字号/行高测量，必须随 trait 重建；否则字号放大后
      // 列表头仍用旧高度，会压到导航栏/关注按钮上。
      controller.rowInputsVersion += 1
      controller.headerHeightNeedsUpdate = true
      controller.updateHeader()
      controller.stateHeader?.invalidateIntrinsicContentSize()
      controller.stateHeader?.setNeedsLayout()
      controller.updateBoardsBarMetrics()
      controller.refreshAuxiliaryHeadersForContentSizeChange()
      controller.view.setNeedsLayout()
      if controller.pagingBuilt {
        controller.publish(fresh: true)
      }
    }
    // 偏好广播订阅（设置页改隐藏媒体/显示 IP/图片网格/正文字号/界面字号时本页可能
    // 就在屏或在栈里）：重推列表行与页头，不等到下次 viewWillAppear。
    // 这个闭包本身就在主 actor 隔离域里（非 Sendable 闭包继承外层隔离），广播又是
    // queue: .main 投递，不需要 assumeIsolated 断言。
    preferenceObservation = TiebaPreferenceChange.observe(keys: [
      "hideMedia", "showIpLocation", "showLevelBadge", "showLevelTitle",
      "showBothUsername", "hideBlockedContent", "imageGridLayout",
      "imageLoadType", "dataSaverMode", "blockVideo", "videoAutoplay", "imageDarkenWhenNight",
      "timestampStyle", "cardContentFlush", "forumFabFunction", "entranceAnimation",
      TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey,
      TiebaTypography.followsBodyKey, TiebaTypography.titleSizeKey,
      TiebaTypography.legacyScaleKey, TiebaListAppearance.key,
    ]) { [weak self] in
      guard let self else { return }
      // 页头（含空态页头）随界面字号重排；列表行只在分页就绪后才发布。
      // 行版本缓存键改成数据版本（见 rowVersionString），偏好变化必须 bump 版本。
      self.rowInputsVersion += 1
      self.observedBlockVersion = TiebaBlockStore.changeVersion
      self.observedAppearanceGeneration = TiebaListAppearance.generation
      self.observedTypographyGeneration = TiebaTypography.generation
      self.headerHeightNeedsUpdate = true
      self.applyPreferences()
      self.applyPalette()
      self.updateHeader()
      self.updateBoardsBarMetrics()
      self.refreshAuxiliaryHeadersForContentSizeChange()
      guard self.pagingBuilt else { return }
      self.publish(fresh: true)
      self.applyBoardState(for: self.currentTab)
    }
    fabFunction = TiebaPreferenceSnapshot.string("forumFabFunction") ?? "refresh"
    stateView.isHidden = true
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.backgroundColor = TiebaForumSurface.pageBackground
    // 吧页专用整页骨架：Hero + 一级分段 + 二级板块栏 + 置顶小标题/置顶行 + 帖子流。
    stateView.skeletonVariant = .forum
    stateView.skeletonCount = 1
    stateView.onButtonPress = { [weak self] _ in
      self?.load(tab: self?.currentTab ?? 0, page: 1, forceNetwork: true)
    }
    stateView.skeletonInsets = .zero
    stateHeaderHost.isHidden = true
    stateHeaderHost.backgroundColor = TiebaForumSurface.pageBackground
    fab.tintColor = TiebaSimpleRowPalette.default.base.text
    for subview in [stateHeaderHost, stateView, fab] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    let headerHeight = stateHeaderHost.heightAnchor.constraint(equalToConstant: 0)
    stateHeaderHeight = headerHeight
    // 空态页头与列表里的页头同列：宿主居中且等于内容列宽（宽随布局趟改写）。
    let headerWidth = stateHeaderHost.widthAnchor.constraint(equalToConstant: 0)
    stateHeaderWidth = headerWidth
    let fabTrailing = fab.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20)
    fabTrailingConstraint = fabTrailing
    NSLayoutConstraint.activate([
      stateHeaderHost.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      // 评审 H7：推入页的 view 从屏幕最顶开始（导航栏浮在上面），空态页头钉 view.topAnchor 会被
      // 状态栏 + 玻璃导航栏遮掉上半部（40pt 图标徽章 / 名称 / 简介），加载态宿主高度归 0 后骨架也从 y=0 起画。
      // 改后行为：贴安全区，与同页列表路径（contentInsetTop = safeAreaInsets.top）及用户主页名片口径一致。
      stateHeaderHost.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      headerWidth,
      headerHeight,
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: stateHeaderHost.bottomAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      fab.widthAnchor.constraint(equalToConstant: 50),
      fab.heightAnchor.constraint(equalToConstant: 50),
      fabTrailing,
      fab.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
    ])
    setupFab()
    applyPreferences()
    if forumName.isEmpty {
      showState(.unavailable("缺少吧名，无法加载"))
    } else {
      showState(.loading)
    }
    // SWR 回源完成：匹配当前板块/代际时原地更新行数据，不重建列表/不闪骨架。
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handlePageCacheDidRevalidate(_:)),
      name: TiebaPageCache.didRevalidateNotification,
      object: nil
    )
    // 登录/登出/切号：吧页的关注、签到、等级与帖子点赞态都是账号相关的，必须
    // 取消旧账号在途请求并重拉当前板块，否则会一直显示旧账号状态或串号。
    observedSessionUid = TiebaSession.activeUid
    observedBlockVersion = TiebaBlockStore.changeVersion
    observedAppearanceGeneration = TiebaListAppearance.generation
    observedTypographyGeneration = TiebaTypography.generation
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleSessionDidChange(_:)),
      name: TiebaSession.didChangeNotification,
      object: nil
    )
    if !forumName.isEmpty { startBootstrap() }
  }

  isolated deinit {
    growthCheck?.cancel()
    bootstrapTask?.cancel()
    revalidateTask?.cancel()
    loadMoreTask?.cancel()
    for task in loadTasks.values { task.cancel() }
    for task in likeTasks.values { task.cancel() }
    NotificationCenter.default.removeObserver(self)
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed else {
      return
    }
    growthCheck?.cancel()
    bootstrapTask?.cancel()
    bootstrapTask = nil
    revalidateTask?.cancel()
    revalidateTask = nil
    loadMoreTask?.cancel()
    loadMoreTask = nil
    loadMoreBoard = nil
    loadMoreAwaitingBoard = nil
    for task in loadTasks.values { task.cancel() }
    loadTasks.removeAll()
    for task in likeTasks.values { task.cancel() }
    likeTasks.removeAll()
    inFlightLoads.removeAll()
    inFlightLoadSeqs.removeAll()
    loadingBoards.removeAll()
    isLoadingMore = false
    isUserRefresh = false
  }

  @objc private func refreshSignDay() {
    let today = TiebaFollowedForums.today()
    guard today != signDay else { return }
    signDay = today
    confirmedSignDate = nil
    needsSignVerification = false
    card?.isSignIn = false
    card?.contSignNum = 0
    updateHeader()
    reconcileGrowth()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    refreshSignDay()
    // 屏蔽词/拉黑用户、外观档或字号可能在本页离开期间被修改（设置页、用户主页）：
    // 版本变化时重推当前板块并刷新空态，保证屏上行与 cachedInputs 的索引/点击目标一致。
    let blockVersion = TiebaBlockStore.changeVersion
    let appearanceGeneration = TiebaListAppearance.generation
    let typographyGeneration = TiebaTypography.generation
    let needsRepublish =
      (observedBlockVersion != -1 && blockVersion != observedBlockVersion)
      || (observedAppearanceGeneration != .max && appearanceGeneration != observedAppearanceGeneration)
      || (observedTypographyGeneration != .max && typographyGeneration != observedTypographyGeneration)
    let appearanceChanged = appearanceGeneration != observedAppearanceGeneration
    observedBlockVersion = blockVersion
    observedAppearanceGeneration = appearanceGeneration
    observedTypographyGeneration = typographyGeneration
    if needsRepublish {
      rowInputsVersion += 1
      if appearanceChanged { applyPalette() }
      headerHeightNeedsUpdate = true
      updateHeader()
      if pagingBuilt {
        publish(fresh: true)
        applyBoardState(for: currentTab)
      }
    }
    // 偏好可能在本屏离开期间被改（设置页）：每次出现现读。
    applyPreferences()
    applyInsets()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
    // 深链/冷启直接压栈时，viewWillAppear 阶段导航栏还没参与安全区计算
    // （safeAreaInsets.top 可能仍是 0），页头会顶到状态栏下、列表内容从屏幕最顶起画。
    // 等到真正上屏再按最终安全区补一次 inset。
    applyInsets()
  }

  override func viewWillLayoutSubviews() {
    super.viewWillLayoutSubviews()
    // 宽屏下 FAB 贴内容列右缘（页面边距 16）：列宽封顶 700 时多出的留白由两侧平分，
    // 在布局求解前更新常数，分屏拖动/旋屏当帧生效。
    let width = view.bounds.width
    if width.isFinite, width > 0 {
      let sideInset = TiebaLayout.columnInset(for: width, minimum: 0)
      let trailing = -(TiebaDesignSystem.Space.m + sideInset)
      if let fabTrailingConstraint, abs(fabTrailingConstraint.constant - trailing) > 0.5 {
        fabTrailingConstraint.constant = trailing
      }
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let bounds = view.bounds
    let safeArea = view.safeAreaInsets
    if safeArea != lastLayoutSafeAreaInsets {
      applyInsets()
    }
    // 行宽契约 = 列表宽 − 2×horizontalInset（吧页 horizontalInset=0，即 view 宽）。
    let containerWidth = bounds.width
    guard containerWidth.isFinite, containerWidth > 0 else { return }
    let columnWidth = forumColumnWidth(for: containerWidth)
    guard columnWidth > 0 else { return }
    let sizeChanged = bounds.size != lastLayoutSize
    if sizeChanged { lastLayoutSize = bounds.size }
    let widthChanged = abs(columnWidth - lastLayoutColumnWidth) > 0.5
    if widthChanged || sizeChanged {
      lastLayoutColumnWidth = columnWidth
      let height = bounds.height - safeArea.top - safeArea.bottom - boardsBar.preferredHeight
      for driver in drivers.values { driver.updateWidth(columnWidth, readingHeight: height) }
      if let pagingHeaderWidthConstraint,
         abs(pagingHeaderWidthConstraint.constant - columnWidth) > 0.5 {
        pagingHeaderWidthConstraint.constant = columnWidth
      }
    }
    syncBoardsBarScrollEdge()
    boardLists[currentTab]?.alignBelowBoardsBar()
    let needsHeaderMeasure = headerHeightNeedsUpdate || widthChanged || sizeChanged
    guard needsHeaderMeasure || stateHeader != nil else { return }
    if pagingBuilt, needsHeaderMeasure || lastPagingHeaderHeight < 0 {
      let headerHeight = pagingHeaderHeight(forWidth: columnWidth)
      let barHeight = Int(boardsBar.preferredHeight.rounded())
      if pinHeaderHeightNeedsReload || lastPinHeaderHeight != barHeight {
        lastPinHeaderHeight = barHeight
        boardsBarHeightConstraint?.constant = CGFloat(barHeight)
        pinHeaderHeightNeedsReload = false
        // 吸顶栏因 Dynamic Type 变高/变矮：刷新 section header 高度（保留滚动锚点）。
        pagingView.refreshPinSectionHeaderHeight()
        applyInsets()
      }
      if lastPagingHeaderHeight != headerHeight {
        lastPagingHeaderHeight = headerHeight
        pagingView.resizeTableHeaderViewHeight(animatable: false, duration: 0)
      }
    }
    if let stateHeader {
      if let stateHeaderWidth, abs(stateHeaderWidth.constant - columnWidth) > 0.5 {
        stateHeaderWidth.constant = columnWidth
      }
      if needsHeaderMeasure {
        let rawHeight = stateHeader.headerHeight(forWidth: columnWidth)
        let height = rawHeight.isFinite && rawHeight > 0 ? rawHeight : 0
        if let stateHeaderHeight, abs(stateHeaderHeight.constant - height) > 0.5 {
          stateHeaderHeight.constant = height
          // 不在 viewDidLayoutSubviews 内同步 layoutIfNeeded（重入布局）；下一趟生效。
          view.setNeedsLayout()
        }
      }
    }
    headerHeightNeedsUpdate = false
    updateCompactTitleVisibility()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyInsets()
  }

  // MARK: - 顶栏

  /// 栏按钮建一次：数据落地只换更多菜单内容（重建 UIBarButtonItem 会把展开中的
  /// 菜单顶掉；见 updateHeader）。
  lazy var searchItem: UIBarButtonItem = {
    let item = UIBarButtonItem(
      image: UIImage(systemName: "magnifyingglass"),
      style: .plain,
      target: nil,
      action: nil
    )
    item.accessibilityLabel = "吧内搜索"
    item.primaryAction = UIAction { [weak self] _ in self?.openSearch() }
    return item
  }()

  lazy var moreItem: UIBarButtonItem = {
    let item = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: moreMenu())
    item.accessibilityLabel = "更多"
    return item
  }()
  // ── 行派发缓存 ──
  // makeRows 的调用面：driver.publish 主线程同步回调、apply 的空判、tap/菜单
  // 处理器各一次——此前每次都是全量重派（SQLite 屏蔽表扫描 + 正则编译 + 逐行
  // 字典拷贝 + 逐行屏蔽匹配）。输入版本不变时直接复用上次数组；版本由所有
  // 变更点 bump（apply/换 tab/切排序/展开/不感兴趣/点赞 patch/屏蔽/精品重置），
  // 偏好与屏蔽表变更则进版本串（读侧现已是内存缓存，廉价）。
  var rowInputsVersion = 0
  var rowCache: (version: String, inputs: BoardInputs)?

}

// MARK: - 精品分类选择 sheet（紧凑选择面：页面底 + 当前项品牌色勾选）

final class TiebaForumClassifySheetViewController: UIViewController {
  private let classifies: [TiebaForumClassify]
  private let selectedId: String?
  private let onSelect: (String?) -> Void
  private let scrollView = UIScrollView()
  private let contentStack = UIStackView()
  private let titleLabel = UILabel()
  private var options: [(id: String?, title: String)] = []
  private var traitRegistration: UITraitChangeRegistration?

  init(classifies: [TiebaForumClassify], selectedId: String?, onSelect: @escaping (String?) -> Void) {
    self.classifies = classifies
    self.selectedId = selectedId
    self.onSelect = onSelect
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .pageSheet
    if let sheet = sheetPresentationController {
      sheet.detents = [.medium()]
      sheet.prefersGrabberVisible = true
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    // 与吧页共享同一连续页面底：分类 sheet 只是换了个容器，不另起底色。
    view.backgroundColor = TiebaForumSurface.pageBackground
    options = [(id: nil, title: "全部")] + classifies.map { (id: $0.id, title: $0.name) }

    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.showsVerticalScrollIndicator = true
    scrollView.alwaysBounceVertical = true
    view.addSubview(scrollView)

    contentStack.axis = .vertical
    contentStack.alignment = .fill
    contentStack.spacing = 0
    contentStack.isLayoutMarginsRelativeArrangement = true
    contentStack.layoutMargins = UIEdgeInsets(
      top: TiebaDesignSystem.Space.m,
      left: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.m,
      right: TiebaDesignSystem.Space.m
    )
    contentStack.insetsLayoutMarginsFromSafeArea = false
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    scrollView.addSubview(contentStack)

    titleLabel.text = "选择分类"
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold
    )
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 0
    titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
    contentStack.addArrangedSubview(titleLabel)
    contentStack.setCustomSpacing(TiebaDesignSystem.Space.s, after: titleLabel)

    let titleRule = makeHairline()
    contentStack.addArrangedSubview(titleRule)
    contentStack.setCustomSpacing(TiebaDesignSystem.Space.xs, after: titleRule)

    for (index, option) in options.enumerated() {
      let button = makeRowButton(index: index, option: option)
      contentStack.addArrangedSubview(button)
      if index < options.count - 1 {
        let rule = makeHairline()
        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(rule)
        NSLayoutConstraint.activate([
          rule.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: TiebaDesignSystem.Space.s),
          rule.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -TiebaDesignSystem.Space.s),
          rule.topAnchor.constraint(equalTo: wrapper.topAnchor),
          rule.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
        ])
        contentStack.addArrangedSubview(wrapper)
      }
    }

    NSLayoutConstraint.activate([
      scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scrollView.topAnchor.constraint(equalTo: view.topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
      contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
      contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
      contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
      contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
    ])

    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (controller: TiebaForumClassifySheetViewController, _: UITraitCollection) in
      controller.refreshForTraitChange()
    }
  }

  private func makeHairline() -> UIView {
    let line = UIView()
    line.translatesAutoresizingMaskIntoConstraints = false
    line.backgroundColor = TiebaForumSurface.hairlineColor
    line.heightAnchor.constraint(equalToConstant: 1 / max(view.traitCollection.displayScale, 1))
      .isActive = true
    return line
  }

  private func makeRowButton(index: Int, option: (id: String?, title: String)) -> UIButton {
    let isSelected = option.id == selectedId
    let tint = TiebaChromeTheme.current.tint
    let button = TiebaForumHitTargetButton(type: .system)
    button.tag = index
    var config = UIButton.Configuration.plain()
    config.title = option.title
    config.image = isSelected
      ? UIImage(
        systemName: "checkmark",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
      )
      : nil
    config.imagePlacement = .trailing
    config.imagePadding = TiebaDesignSystem.Space.s
    config.baseForegroundColor = isSelected ? tint : UIColor.label
    config.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.ms,
      leading: TiebaDesignSystem.Space.s,
      bottom: TiebaDesignSystem.Space.ms,
      trailing: TiebaDesignSystem.Space.s
    )
    config.titleLineBreakMode = .byTruncatingTail
    config.titleAlignment = .leading
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var out = incoming
      out.font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.body,
        weight: isSelected ? .medium : .regular
      )
      return out
    }
    button.configuration = config
    button.contentHorizontalAlignment = .leading
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
    button.accessibilityTraits = isSelected ? [.button, .selected] : .button
    button.addTarget(self, action: #selector(handleRowTap(_:)), for: .touchUpInside)
    return button
  }

  private func refreshForTraitChange() {
    for case let button as UIButton in contentStack.arrangedSubviews {
      let index = button.tag
      guard options.indices.contains(index) else { continue }
      let option = options[index]
      let isSelected = option.id == selectedId
      var config = button.configuration
      config?.baseForegroundColor = isSelected
        ? TiebaChromeTheme.current.tint
        : UIColor.label
      config?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
        incoming in
        var out = incoming
        out.font = TiebaSimpleText.font(
          size: TiebaDesignSystem.Typography.body,
          weight: isSelected ? .medium : .regular
        )
        return out
      }
      button.configuration = config
    }
    view.backgroundColor = TiebaForumSurface.pageBackground
  }

  @objc private func handleRowTap(_ sender: UIButton) {
    let index = sender.tag
    guard options.indices.contains(index) else { return }
    TiebaSceneHaptics.fire("toggle")
    onSelect(options[index].id)
    dismiss(animated: true)
  }
}

// MARK: - 吧名规整

extension String {
  /// 吧名规范形：去首尾空白并去掉一个尾部「吧」（不把单独的「吧」抹空）。
  var tiebaForumName: String {
    let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count > 1, trimmed.hasSuffix("吧") else { return trimmed }
    return String(trimmed.dropLast())
  }

  /// 展示用吧名：去首尾空白，保证非空时以单个「吧」结尾。
  var tiebaForumDisplayName: String {
    let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    return trimmed.hasSuffix("吧") ? trimmed : trimmed + "吧"
  }
}

// MARK: - 链接

enum TiebaForumLink {
  /// 旧实现 buildForumUrl 的等价链接拼装。
  static func forum(_ name: String) -> String {
    let allowed = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"
    )
    let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let encoded = normalized.addingPercentEncoding(withAllowedCharacters: allowed) ?? normalized
    return "https://tieba.baidu.com/f?kw=\(encoded)"
  }
}

/// 视觉保持紧凑、命中区扩到 ≥44pt 的按钮（用于排序/筛选胶囊、板块胶囊等小控件）。
final class TiebaForumHitTargetButton: UIButton {
  var minimumHitSize = CGSize(width: 44, height: 44)

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return false }
    let widthDelta = max(minimumHitSize.width - bounds.width, 0)
    let heightDelta = max(minimumHitSize.height - bounds.height, 0)
    let hitRect = bounds.insetBy(dx: -widthDelta / 2, dy: -heightDelta / 2)
    return hitRect.contains(point)
  }
}

/// 居中可读列约束：窄屏铺满容器（减去可选水平边距），宽屏（iPad）封顶 700pt 并居中。
@MainActor
enum TiebaForumReadableColumn {
  static func constrain(
    _ view: UIView,
    in container: UIView,
    horizontalInset: CGFloat = 0
  ) {
    view.translatesAutoresizingMaskIntoConstraints = false
    let maxWidth = max(TiebaLayout.maxContentWidth - horizontalInset * 2, 1)
    let fill = view.widthAnchor.constraint(
      equalTo: container.widthAnchor,
      constant: -horizontalInset * 2
    )
    fill.priority = .defaultHigh
    NSLayoutConstraint.activate([
      view.centerXAnchor.constraint(equalTo: container.centerXAnchor),
      view.widthAnchor.constraint(lessThanOrEqualToConstant: maxWidth),
      fill,
    ])
  }
}
