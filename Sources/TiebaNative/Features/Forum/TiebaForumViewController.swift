// 吧页（原 src/app/forum/[name].tsx）：数据 TiebaForumFeedAPI（frsPage proto +
// 关注/签到表单通道），列表 = TiebaKindListContentView 的 feed 行（与信息流卡片
// 同一份 TiebaRowMetrics/TiebaFeedRowView），吧名片/分段/排序/分类行做进滚动头
// （TiebaForumHeaderView），FAB、分类 sheet、顶栏更多菜单全在原生。
//
// 分页器仍按用户 2026-09-11 的决定去掉：只有当前分段，无横滑（单列表换数据）。
import JXPagingView
import UIKit

final class TiebaForumViewController: UIViewController, TiebaNativeScreen {
  private var contentSizeRegistration: UITraitChangeRegistration?
  var screenTitle: String? { nil }
  var screenRightBarItems: [UIBarButtonItem]? { barItems() }

  private let forumName: String
  private let routeForumId: String

  private let list = TiebaKindListContentView()
  private let stateView = TiebaStateContentView()
  private let pill = TiebaPhotoBrowserPillView()
  private let stateHeaderHost = UIView()
  private var stateHeader: TiebaForumHeaderView?
  private var stateHeaderHeight: NSLayoutConstraint?
  /// 空态页头宽 = 内容列宽（与列表页头同列同宽，量多少画多少）。
  private var stateHeaderWidth: NSLayoutConstraint?

  // FAB（原 GlassView + HdrPressable 的等价：iOS 26 起原生液态玻璃圆钮）
  private let fab = UIButton(type: .system)

  // ── 数据（原 forumStore 的分桶，按 tab 各一份）──
  private var card: TiebaForumCard?
  private var buckets: [[[String: Any]]] = [[], [], []]
  private var pages = [1, 1, 1]
  private var hasMores = [true, true, true]
  private var currentTab = 0

  // ── F-A：服务端板块 + JXPagingView（吧头 + 吸顶板块栏 + 左右分页）──
  /// 当前生效的板块序（首屏由 frs/page.nav_tab_info 解析；无 navTab 时回退三档）。
  private var boards: [TiebaForumBoard] = TiebaForumBoards.fallback
  private var boardsResolved = false
  /// 吸顶板块胶囊栏（JXPagingView 的 pin section header）。
  private let boardsBar = TiebaForumBoardsBarView(frame: .zero)
  /// 吧头（JXPagingView 的 tableHeaderView）：动态模式下只留吧名片，三行交给吸顶栏。
  private var pagingHeader: TiebaForumHeaderView?
  private var pagingBuilt = false
  private var lastPagingHeaderHeight = 0
  private var boardLists: [Int: TiebaForumBoardListView] = [:]
  private var currentPalette = TiebaChromePalette.listPalette()
  private lazy var pagingView = JXPagingView(delegate: self, listContainerType: .scrollView)
  private var sortType = 0
  private var classifyId: String?
  private var classifies: [TiebaForumClassify] = []
  private var expandedIds: Set<String> = []
  private var likeMirror: [String: Bool] = [:]
  /// 吧默认排序只播种一次（进新吧会话）。
  private var didSeedSort = false
  private var loadingBoards: Set<Int> = []
  private var isLoading: Bool { loadingBoards.contains(currentTab) }
  private var isLoadingMore = false
  /// 在途请求集合：同一份**语义**（tab/page/sort/classify）请求不重复发（见 load 的开头守卫）。
  /// sort/classifyId 必须进键：切排序/切分类后同一 (tab, page) 已是另一份请求，
  /// 只按 (tab, page) 去重会把新请求静默吞掉、旧请求随后按旧语义落地。
  private struct LoadKey: Hashable {
    let tab: Int
    let page: Int
    let sort: Int
    let classifyId: String?
  }
  private var inFlightLoads: Set<LoadKey> = []
  private var isUserRefresh = false
  private var loadSeq = 0
  /// 行页发布（页键守卫 + 整页后台测量都收敛在 driver）：每个板块一份，滚动位置互不干扰。
  private var drivers: [Int: TiebaRowPageDriver] = [:]
  private var recordedVisit = false
  private var lastScrollY: CGFloat = 0
  /// 上次已排预热的可见区间（滚动回调会高频重复同一段，用它收紧触发条件）。
  private var lastWarmupRange: (start: Int, end: Int)?
  /// 顶边沿只认一次跨越：到达顶部时给一记克制回弹，后续贴顶帧不再重复起动画。
  private var wasAtTop = true
  /// C3：iPad 指针高亮（圆形）。实例必须强引用（UIPointerInteraction.delegate 是 weak）。
  private var fabPointer: TiebaPointerInteraction?
  private var fabHidden = false
  /// touchDown 与 touchDragEnter 共用同一按压入口：同一次按压只发一次触觉。
  private var fabPressActive = false
  /// 滚动方向门：累积 ΔY > 14pt 才翻转（上游 ListView.swift:1023-1029），见 TiebaScrollDirectionGate。
  private var fabDirectionGate = TiebaScrollDirectionGate()
  private var fabFunction = "refresh"

  private var isLoggedIn: Bool { !TiebaBackgroundSnapshot.shared.bduss.isEmpty }

  init(name: String, forumId: String) {
    // 吧名规范形 = 不带"吧"后缀：标题/链接/浏览记录都自己追加"吧"，路由参数若带
    // （深链、分享链人工写成"XX吧"）就会叠成"XX吧吧"（用户实证）。
    self.forumName = name.hasSuffix("吧") ? String(name.dropLast()) : name
    self.routeForumId = forumId
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  // MARK: - 生命周期

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaListAppearance.pageBackground
    applyPalette()
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaForumViewController, _: UITraitCollection) in
      controller.applyPalette()
      // headerSpec 里含字号/行高测量，必须随 trait 重建；否则字号放大后
      // 列表头仍用旧高度，会压到导航栏/关注按钮上。
      controller.updateHeader()
      controller.stateHeader?.invalidateIntrinsicContentSize()
      controller.stateHeader?.setNeedsLayout()
      controller.view.setNeedsLayout()
      TiebaTypography.invalidateForSystemContentSizeCategoryChange()
      controller.publish(fresh: true)
    }
    fabFunction = TiebaPreferenceSnapshot.string("forumFabFunction") ?? "refresh"
    stateView.isHidden = true
    stateView.isDark = TiebaChromeTheme.current.dark
    // 吧页骨架：thread 卡片（原 forum/[name].tsx SkeletonList count={6} variant="thread"）
    stateView.skeletonVariant = .thread
    stateView.skeletonCount = 6
    stateView.onButtonPress = { [weak self] _ in self?.load(tab: self?.currentTab ?? 0, page: 1) }
    // 改前症状：加载态骨架从 view 顶边（y=0）起画，被状态栏+玻璃导航栏压住上沿；
    // 同屏对比的首页/消息页骨架都有 top 8 内白。
    // 改后行为：骨架顶部留 8pt（左右 0，行卡自带 marginH），与 ExploreFeed 同口径。
    stateView.skeletonInsets = UIEdgeInsets(top: 8, left: 0, bottom: 24, right: 0)
    stateHeaderHost.isHidden = true
    fab.tintColor = TiebaSimpleRowPalette.default.base.text
    for subview in [list, stateHeaderHost, stateView, fab, pill] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    let headerHeight = stateHeaderHost.heightAnchor.constraint(equalToConstant: 0)
    stateHeaderHeight = headerHeight
    // 空态页头与列表里的页头同列：宿主居中且等于内容列宽（宽随布局趟改写）。
    let headerWidth = stateHeaderHost.widthAnchor.constraint(equalToConstant: 0)
    stateHeaderWidth = headerWidth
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
      fab.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
      fab.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
      pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      pill.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
      pill.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.82),
      pill.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.floatingMaxWidth),
    ])
    setupFab()
    applyPreferences()
    showState(.loading)
    startBootstrap()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    // 偏好可能在本屏离开期间被改（设置页）：每次出现现读。
    applyPreferences()
    applyInsets()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyInsets()
    // 行宽契约 = 列表宽 − 2×horizontalInset（吧页 horizontalInset=0，即 view 宽）。
    let columnWidth = view.bounds.width
    for driver in drivers.values { driver.updateWidth(columnWidth) }
    if pagingBuilt, columnWidth > 0 {
      let height = pagingHeaderHeight(forWidth: columnWidth)
      if lastPagingHeaderHeight != height {
        lastPagingHeaderHeight = height
        pagingView.resizeTableHeaderViewHeight(animatable: false, duration: 0)
      }
    }
    if let stateHeader, columnWidth > 0 {
      if let stateHeaderWidth, abs(stateHeaderWidth.constant - columnWidth) > 0.5 {
        stateHeaderWidth.constant = columnWidth
      }
      let height = stateHeader.headerHeight(forWidth: columnWidth)
      if let stateHeaderHeight, abs(stateHeaderHeight.constant - height) > 0.5 {
        stateHeaderHeight.constant = height
        view.layoutIfNeeded()
      }
    }
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyInsets()
  }

  private func applyInsets() {
    guard pagingBuilt else { return }
    // 吧页通栏：pagingView 四边贴 view，安全区靠 mainTableView.contentInset 让出；
    // 吸顶栏用 pinSectionHeaderVerticalOffset 钉在安全区下沿（玻璃导航栏之下）。
    let top = max(0, view.safeAreaInsets.top)
    pagingView.mainTableView.contentInset.top = top
    pagingView.pinSectionHeaderVerticalOffset = Int(top.rounded())
    for board in boardLists.values {
      board.content.contentInsetTop = 0
      board.content.contentInsetBottom = view.safeAreaInsets.bottom + 20
    }
  }

  /// 主色跟导航壳的主题（自定义主题的强调色与底栏一致；其余为默认语义色）。
  /// 主题变化（含跟随系统时的实时切换）→ 重取主题重刷自绘色（页面底色/列表色板/页头）。
  func screenThemeDidChange() {
    applyPalette()
  }

  private func applyPalette() {
    // 去灰：页面/内容面统一回系统背景，主题色只留给可操作控件与小型状态点。
    view.backgroundColor = TiebaListAppearance.pageBackground
    var palette = TiebaChromePalette.listPalette()
    palette.base.card = TiebaAccessibleColors.elevatedSurface
    palette.base.chip = .secondarySystemFill
    palette.base.onChip = TiebaAccessibleColors.metadata
    currentPalette = palette
    for board in boardLists.values { board.content.palette = palette }
    pagingHeader?.applyPalette(palette)
    boardsBar.applyColors(chip: palette.base.chip, onChip: palette.base.onChip)
    pagingView.mainTableView.backgroundColor = TiebaListAppearance.pageBackground
    pagingView.backgroundColor = TiebaListAppearance.pageBackground
    stateHeader?.applyPalette(palette)
  }

  /// 页面级偏好（原生只读，见 docs/native-migration-plan.md「过渡期共享偏好」）。
  private func applyPreferences() {
    fabFunction = TiebaPreferenceSnapshot.string("forumFabFunction") ?? "refresh"
    let hidesFab = fabFunction == "hide"
    let wasHidden = fab.isHidden
    fab.isHidden = hidesFab
    applyFabConfiguration()
    if hidesFab {
      fabHidden = true
      fabPressActive = false
      setFabPresentation(scale: 0.92, animated: false, spring: true)
    } else if wasHidden {
      fabHidden = false
      setFabPresentation(scale: 1, animated: true, spring: true)
    }
    let entrance = TiebaPreferenceSnapshot.bool("entranceAnimation", default: true)
    for board in boardLists.values { board.content.entranceAnimationEnabled = entrance }
  }

  // MARK: - 顶栏

  /// 栏按钮建一次：数据落地只换更多菜单内容（重建 UIBarButtonItem 会把展开中的
  /// 菜单顶掉；见 updateHeader）。
  private lazy var searchItem: UIBarButtonItem = {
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

  private lazy var moreItem: UIBarButtonItem = {
    let item = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: moreMenu())
    item.accessibilityLabel = "更多"
    return item
  }()

  private func barItems() -> [UIBarButtonItem]? {
    // UIKit 语义：下标 0 在最右——视觉从左到右是 [搜索][更多]（与旧页一致）。
    [moreItem, searchItem]
  }

  private func refreshMoreMenu() {
    moreItem.menu = moreMenu()
  }

  private func moreMenu() -> UIMenu {
    var actions: [UIAction] = [
      UIAction(title: "分享", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
        self?.shareForum()
      },
      UIAction(title: "复制链接", image: UIImage(systemName: "link")) { [weak self] _ in
        TiebaClipboard.setString(TiebaForumLink.forum(self?.forumName ?? ""))
        TiebaSceneHaptics.fire("action-success")
        self?.pill.showResult(success: true, text: "吧链接已复制到剪贴板")
      },
    ]
    if isLoggedIn, card?.isLike == true {
      actions.append(
        UIAction(
          title: "取消关注",
          image: UIImage(systemName: "heart.slash"),
          attributes: .destructive
        ) { [weak self] _ in self?.handleFollow() }
      )
    }
    return UIMenu(children: actions)
  }

  private func openSearch() {
    guard !forumName.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(
      .forumSearch(name: forumName, forumId: card?.forumId ?? routeForumId)
    )
  }

  private func shareForum() {
    let text = "\(forumName)吧\n\(TiebaForumLink.forum(forumName))"
    TiebaShareSheet.present(text: text, from: presenterViewController)
  }

  private var presenterViewController: UIViewController { parent ?? self }

  // MARK: - 数据

  /// 板块 → (sort_type, isGood, timeType)。
  /// 回退三档与改造前逐字一致：热门/精品走吧默认列表 -1，最新用用户排序；
  /// 服务端板块用 endpoint 自带的 sortType（通用 tab 的排序来自 navTabInfo/sortMenu）。
  private func semantics(_ tab: Int) -> (sort: Int, isGood: Bool, timeType: String) {
    guard boards.indices.contains(tab) else { return (-1, false, "last") }
    switch boards[tab].endpoint {
    case .frsPage(let sort, let isGood):
      let timeType = boards[tab].kind == .hot ? "last" : (sortType == 1 ? "create" : "last")
      return (Int(sort), isGood, timeType)
    case .generalTab(_, _, _, _, let sort):
      let effective = sortType == 1 ? 1 : Int(sort)
      return (effective, false, effective == 1 ? "create" : "last")
    }
  }

  /// 切排序/分类、或快速切回还没加载完的 tab：旧语义的在途请求若还挂在去重集合里，
  /// 会把新语义请求静默挡掉（旧回包又会被新一次 load 的 loadSeq 自增作废 ⇒ 列表空转）。
  /// 这里先把该 tab 的在途键摘掉，让新请求照发；旧回包是否落地仍只由 loadSeq 判断。
  private func invalidateInFlight(tab: Int) {
    inFlightLoads = inFlightLoads.filter { $0.tab != tab }
  }

  private func load(tab: Int, page: Int) {
    guard !forumName.isEmpty else {
      showState(.error("缺少吧名"))
      return
    }
    // 同语义已有在途请求就别再发：连点刷新/切分段回来时原来会整串重发，
    // 只有 loadSeq 在事后丢旧响应（网络与解析白做一遍）。旧响应仍由 loadSeq 兜底。
    // 切排序/分类走另一条语义键 ⇒ 新请求照发，旧的在途响应被这里的 loadSeq 自增作废
    //（不再像旧实现那样被去重守卫静默丢弃、让旧语义结果占着列表）；切排序/分类/切 tab 的
    // 入口还会先 invalidateInFlight(tab:) 摘掉旧语义键，快速来回切时也不会被旧键挡住。
    guard boards.indices.contains(tab) else { return }
    let semantics = self.semantics(tab)
    let classify = boards[tab].supportsClassify ? classifyId : nil
    let loadKey = LoadKey(tab: tab, page: page, sort: semantics.sort, classifyId: classify)
    guard !inFlightLoads.contains(loadKey) else {
      boardLists[tab]?.endRefreshing()
      return
    }
    inFlightLoads.insert(loadKey)
    loadSeq += 1
    let seq = loadSeq
    if page == 1, buckets[tab].isEmpty {
      loadingBoards.insert(tab)
      if tab == currentTab { boardLists[tab]?.content.footerState = .loading }
    }
    Task { @MainActor in
      defer {
        self.inFlightLoads.remove(loadKey)
        self.loadingBoards.remove(tab)
        if seq == self.loadSeq {
          self.isUserRefresh = false
          self.boardLists[tab]?.endRefreshing()
        }
      }
      do {
        let result = try await TiebaForumBoardAPI.page(
          board: self.boards[tab],
          forumName: self.forumName,
          forumId: self.card?.forumId ?? self.routeForumId,
          page: page
        )
        guard seq == self.loadSeq else { return }
        self.apply(result, tab: tab, page: page, timeType: semantics.timeType)
      } catch {
        guard seq == self.loadSeq else { return }
        if page == 1, self.buckets[tab].isEmpty {
          self.recordVisitIfNeeded()
          self.showState(.error(self.message(from: error)))
        } else if page > 1 {
          self.pill.showResult(success: false, text: "加载失败")
        }
      }
    }
  }

  private func apply(_ result: TiebaForumFeedPage, tab: Int, page: Int, timeType: String) {
    rowInputsVersion += 1
    if let card = result.card {
      self.card = card
      if !card.tbs.isEmpty { TiebaBackgroundSnapshot.shared.tbs = card.tbs }
      if !result.classifies.isEmpty { classifies = result.classifies }
    }
    if page == 1 {
      buckets[tab] = result.threads
      pages[tab] = 1
    } else {
      // 上限 200 条（原 MAX_THREADS_PER_LIST，长翻页不无限增长）。
      buckets[tab] = Array((buckets[tab] + result.threads).suffix(200))
      pages[tab] = page
    }
    hasMores[tab] = result.hasMore
    // 用户主动刷新（下拉/FAB）成功才有触觉；首次载入/切 tab 静默（原 refreshTab 同）。
    if page == 1, isUserRefresh { TiebaSceneHaptics.fire("toggle") }
    recordVisitIfNeeded()
    // 首屏载入时播种吧默认排序（preferences.defaultSortType，只影响最新 tab）
    if !didSeedSort {
      didSeedSort = true
      if TiebaPreferenceSnapshot.string("defaultSortType") == "1" {
        sortType = 1
      }
    }
    updateHeader()
    refreshMoreMenu()
    if makeRows().isEmpty {
      publish(fresh: page == 1)
      // 分页就绪后空态不再全屏盖住吧头/吸顶栏（板块可继续切）。
      if !pagingBuilt { showState(.empty) }
    } else {
      boardLists[tab]?.content.footerState = hasMores[tab] ? .more : .none
      // 分页只看同页键重推（pageSeq 只在刷新/切 tab 的 fresh 发布里动），
      // 否则每次加载更多都换页键整页重测。
      publish(fresh: page == 1)
      showList()
    }
  }

  private func loadMore() {
    guard !isLoading, !isLoadingMore, hasMores[currentTab], !buckets[currentTab].isEmpty else { return }
    guard boards.indices.contains(currentTab) else { return }
    isLoadingMore = true
    boardLists[currentTab]?.content.footerState = .loading
    let tab = currentTab
    let next = pages[tab] + 1
    // 与 load() 共用同一条代际：翻页在途时若发生下拉刷新/换排序（loadSeq 自增），
    // 旧页响应必须整份作废 —— 否则会 append 进已重置的新列表，还会用旧值回写 pages/hasMores。
    let seq = loadSeq
    let pageSemantics = self.semantics(tab)
    Task { @MainActor in
      // [用户口径 2026-10-06] 正常态（.more）不显示「加载更多」药丸 —— 触底即自动加载就够了。
      // 只有**这次翻页失败**才把页脚置成 .retry（那颗药丸现在只在失败态出现），
      // 否则用户停在这一屏没有任何再试一次的入口。
      var didFail = false
      defer {
        self.isLoadingMore = false
        // 页脚是所有 tab 共享的：请求期间切了 tab 就别拿旧 tab 的结果覆写它
        //（会把有更多内容的新 tab 置成"没有更多了"，只剩触底自动加载）。
        if tab == self.currentTab, seq == self.loadSeq {
          self.boardLists[tab]?.content.footerState = didFail ? .retry : (self.hasMores[tab] ? .more : .none)
        }
      }
      do {
        let result = try await TiebaForumBoardAPI.page(
          board: self.boards[tab],
          forumName: self.forumName,
          forumId: self.card?.forumId ?? self.routeForumId,
          page: next
        )
        guard tab == self.currentTab, seq == self.loadSeq else { return }
        self.apply(result, tab: tab, page: next, timeType: pageSemantics.timeType)
      } catch {
        didFail = true
        self.pill.showResult(success: false, text: "加载失败")
      }
    }
  }

  // MARK: - 行数据

  /// 置顶帖跨桶按 id 去重（原 topThreads：热门/最新/精品都可能带同一批）。
  private func pinnedThreads() -> [[String: Any]] {
    var seen = Set<String>()
    var result: [[String: Any]] = []
    for bucket in buckets {
      for thread in bucket where TiebaSimpleRowParser.bool(thread["isTop"]) == true {
        let id = TiebaSimpleRowParser.string(thread["id"]) ?? ""
        guard !id.isEmpty, seen.insert(id).inserted else { continue }
        result.append(thread)
      }
    }
    return result
  }

  // ── 行派发缓存 ──
  // makeRows 的调用面：driver.publish 主线程同步回调、apply 的空判、tap/菜单
  // 处理器各一次——此前每次都是全量重派（SQLite 屏蔽表扫描 + 正则编译 + 逐行
  // 字典拷贝 + 逐行屏蔽匹配）。输入版本不变时直接复用上次数组；版本由所有
  // 变更点 bump（apply/换 tab/切排序/展开/不感兴趣/点赞 patch/屏蔽/精品重置），
  // 偏好与屏蔽表变更则进版本串（读侧现已是内存缓存，廉价）。
  private var rowInputsVersion = 0
  private var rowCache: (version: String, rows: [[String: Any]])?

  /// 行派发的输入版本串（偏好/屏蔽表/字号/网格开关都会让它变）。
  /// 抽出来给「点击路径只读缓存」判定用，保证两处同一口径。
  private func rowVersionString() -> String {
    "\(rowInputsVersion)|\(TiebaBlockStore.changeVersion)|\(TiebaPreferenceSnapshot.bool("hideMedia", default: false))|\(TiebaPreferenceSnapshot.bool("showIpLocation", default: true))|\(TiebaPreferenceSnapshot.bool("imageGridLayout", default: false))|\(TiebaTypography.snapshot().bodyScale)"
  }

  private func makeRows() -> [[String: Any]] {
    // 版本串里的字号 = **正文级当前倍率**（新两级体系）。不能再读旧键 fontScale：
    // 新体系只写 bodyFontSize，旧键不跟着动，版本串不变 ⇒ 行缓存把旧字号的整页行
    // 原样吐回来，用户拖完滑杆回吧页"没反应"。
    // Issue #5：网格开关必须进版本串。只把键塞进行字典、不更新版本串的话，
    // 切完开关回来版本串没变 ⇒ 命中旧 rowCache ⇒ 整页行原样吐回（"设置开了没反应"）。
    let version = rowVersionString()
    if let cached = rowCache, cached.version == version { return cached.rows }
    let hideMedia = TiebaPreferenceSnapshot.bool("hideMedia", default: false)
    let showIp = TiebaPreferenceSnapshot.bool("showIpLocation", default: true)
    let imageGrid = TiebaPreferenceSnapshot.bool("imageGridLayout", default: false)
    let fontScale = TiebaTypography.snapshot().bodyScale
    let blockFilter = TiebaPostBlockFilter.load()
    let timeType = semantics(currentTab).timeType
    var rows: [[String: Any]] = []
    for thread in pinnedThreads() {
      if let row = row(thread, timeType: "last", hideMedia: hideMedia, showIp: showIp,
                       fontScale: fontScale, imageGrid: imageGrid, blockFilter: blockFilter) {
        rows.append(row)
      }
    }
    for thread in buckets[currentTab] {
      guard TiebaSimpleRowParser.bool(thread["isTop"]) != true else { continue }
      if let row = row(thread, timeType: timeType, hideMedia: hideMedia, showIp: showIp,
                       fontScale: fontScale, imageGrid: imageGrid, blockFilter: blockFilter) {
        rows.append(row)
      }
    }
    rowCache = (version, rows)
    return rows
  }

  /// 行字典 = 投影字典 + feed 行契约键（屏蔽词/用户命中返回 nil）。
  private func row(
    _ thread: [String: Any],
    timeType: String,
    hideMedia: Bool,
    showIp: Bool,
    fontScale: Double,
    imageGrid: Bool,
    blockFilter: TiebaPostBlockFilter
  ) -> [String: Any]? {
    let text = "\(TiebaSimpleRowParser.string(thread["title"]) ?? "") \(TiebaSimpleRowParser.string(thread["abstract"]) ?? "")"
    if blockFilter.isContentBlocked(text) { return nil }
    if blockFilter.isUserBlocked(
      uid: TiebaSimpleRowParser.string(thread["authorId"]) ?? "",
      name: TiebaSimpleRowParser.string(thread["authorName"]) ?? ""
    ) { return nil }
    var row = thread
    row["kind"] = TiebaKindRowKind.feed.rawValue
    row["timeType"] = timeType
    row["expanded"] = expandedIds.contains(TiebaSimpleRowParser.string(thread["id"]) ?? "")
    row["hideMedia"] = hideMedia
    row["showIpLocation"] = showIp
    row["fontScale"] = fontScale
    // 原 TweetCard 未传 closeMenuOptions → 默认只有「屏蔽作者」；不感兴趣按用户要求
    // 与动态流对齐（同一原因面板 + submitDislike + 折叠退场）。
    row["closeMenuOptions"] = ["dislike", "block"]
    // 卡片长按菜单（分享帖子/复制帖子内容/不感兴趣/屏蔽作者）：接线在本页
    // handleMenuAction，与行字典开关同生同灭（见 TiebaFeedRowModel）。
    row["cardContextMenu"] = true
    row["imageGridLayout"] = imageGrid
    // 正文列与头像左对齐（与动态流/搜索同一档；偏好 cardContentFlush 是总开关）
    row["flushContent"] = true
    return row
  }

  private func publish(fresh: Bool) {
    // 行字典在主线程**发布路径**一次性构建并写回 rowCache：之后的点击/菜单/预热
    // 路径都只读缓存，不再在主线程重跑屏蔽表扫描 + 逐行字典拷贝
    //（style/perf 的「点击时主线程 makeRows」条目 → 预算从点击挪到发布）。
    let rows = makeRows()
    driver(for: currentTab).publish(fresh: fresh) { rows }
  }

  /// 点击/菜单/预热路径的行数据读取口：命中发布期写好的缓存就直接复用，
  /// 版本不匹配才回退重派（例如偏好刚变、下一次 publish 还没到）。
  private func cachedRows() -> [[String: Any]] {
    if let rowCache, rowCache.version == rowVersionString() { return rowCache.rows }
    return makeRows()
  }

  // MARK: - 列表头

  private func headerSpec() -> [String: Any] {
    var spec: [String: Any] = [
      "kind": "forum",
      "forumName": forumName,
      "tab": currentTab,
      "loggedIn": isLoggedIn,
      "sortType": sortType,
      "hasClassifies": !classifies.isEmpty,
      // 分页就绪：分段/排序/分类三行由吸顶板块栏接管，吧头只留吧名片。
      "hideBoardRows": pagingBuilt,
    ]
    if let card {
      var cardSpec: [String: Any] = [
        "name": card.name.isEmpty ? forumName : card.name,
        "avatar": card.avatar,
        "memberCount": card.memberCount,
        "threadCount": card.threadCount,
        "isLike": card.isLike,
        "isSignIn": card.isSignIn,
        "contSignNum": card.contSignNum,
        "intro": card.intro,
        "curScore": card.curScore,
        "levelupScore": card.levelupScore,
      ]
      if card.levelId > 0 { cardSpec["levelId"] = card.levelId }
      spec["card"] = cardSpec
    }
    if let label = selectedClassifyLabel { spec["classifyLabel"] = label }
    return spec
  }

  private var selectedClassifyLabel: String? {
    guard let classifyId else { return nil }
    return classifies.first { $0.id == classifyId }?.name
  }

  /// 吧名片状态变化（关注/签到/等级）：只刷页头，不动列表行。
  private func updateHeader() {
    let spec = headerSpec()
    pagingHeader?.update(spec: spec)
    stateHeader?.update(spec: spec)
    // 页头高可能随字段变化（会员数/等级文案/等级徽章），重新量一次。
    lastPagingHeaderHeight = -1
    view.setNeedsLayout()
    refreshMoreMenu()
  }

  // MARK: - 列表事件

  /// 板块子页转发的事件：先把 currentTab 对齐到该子页（横滑落位后事件可能先于
  /// didAppear 回调到达），再走同一套事件处理，避免两套实现。
  private func handleListEvent(_ event: TiebaKindListEvent, boardIndex: Int) {
    if boardIndex != currentTab, boards.indices.contains(boardIndex) {
      currentTab = boardIndex
      boardsBar.setSelected(boardIndex, animated: false)
      updateHeader()
    }
    handleListEvent(event)
  }

  private func handleListEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, let region, let actionIndex):
      handleRowTap(index: index, region: region, actionIndex: actionIndex)
    case .menuAction(let index, let action):
      handleMenuAction(index: index, action: action)
    case .mediaAction(let index, _, let action, let url, let originURL):
      handleMediaAction(index: index, action: action, url: url, originURL: originURL)
    case .headerAction(let action, let payload):
      handleHeaderAction(action, payload)
    case .reachEnd, .footerTap:
      loadMore()
    case .visibleRangeChange(let start, let end, _):
      // 可视区预热：进帖首屏图片/首楼提前拉（style/perf：吧页进帖触发点）。
      // B 队 TiebaThreadWarmup 自带 320ms 防抖 + 每轮 2 条，这里只负责给 id。
      scheduleWarmup(start: start, end: end)
    case .refreshRequested:
      isUserRefresh = true
      load(tab: currentTab, page: 1)
    default:
      break
    }
  }

  /// 列表可视区变化 → 预热范围内的帖子（只读行缓存，不重派）。
  private func scheduleWarmup(start: Int, end: Int) {
    guard end > start else { return }
    // 触发条件收紧：滚动回调每帧都会带同一段可见区间，只有起点移动 ≥3 行
    //（翻过一屏）或终点扩大 ≥6 行（新一批行进入可见区）才重新排一次。
    // TiebaThreadWarmup 自身还有 320ms 合并 + 每轮 2 个上限，这里只去掉重复调用。
    if let last = lastWarmupRange {
      let moved = abs(start - last.start)
      let grew = end - last.end
      if moved < 3, grew < 6 { return }
    }
    let rows = cachedRows()
    guard !rows.isEmpty else { return }
    let lower = max(0, min(start, rows.count))
    let upper = max(lower, min(end, rows.count))
    guard lower < upper else { return }
    let ids = rows[lower..<upper].compactMap { row in
      TiebaSimpleRowParser.nonEmpty(row["id"])
    }
    guard !ids.isEmpty else { return }
    lastWarmupRange = (start, end)
    TiebaThreadWarmup.schedule(ids)
  }

  /// 页头动作（本页页头 = TiebaForumHeaderAction；payload 只带 avatar 的测量矩形）。
  private func handleHeaderAction(_ action: TiebaKindListHeaderAction, _ payload: [String: Any]) {
    guard case .forum(let headerAction) = action else { return }
    switch headerAction {
    case .avatar:
      openAvatarViewer(payload)
    case .card:
      openForumDetail()
    case .follow:
      handleFollow()
    case .sign:
      handleSign()
    case .segment(let index):
      switchTab(index)
    case .sort(let value):
      guard value != sortType else { return }
      sortType = value
      rowInputsVersion += 1
      let latestTab = boards.firstIndex { $0.kind == .latest } ?? 1
      guard boards.indices.contains(latestTab) else { return }
      buckets[latestTab] = []
      pages[latestTab] = 1
      hasMores[latestTab] = true
      updateHeader()
      // 旧排序的在途请求先作废，避免快速切回时旧键挡住新排序请求（审计 B3：取消而非静默丢弃）。
      invalidateInFlight(tab: latestTab)
      load(tab: latestTab, page: 1)
    case .clearClassify:
      setClassify(nil)
    case .classifyPicker:
      openClassifyPicker()
    }
  }

  /// 旧的写死三档切换入口（页头 .segment）。动态板块模式下页头分段行已隐藏，
  /// 这里只作为回退路径保留：直接转成板块切换。
  private func switchTab(_ tab: Int) {
    switchBoard(to: tab, animated: true)
  }

  private func handleRowTap(index: Int, region: String, actionIndex: Int?) {
    // 只读发布期缓存（不再在点击路径全量重派）。
    let rows = cachedRows()
    guard rows.indices.contains(index) else { return }
    let row = rows[index]
    func value(_ key: String) -> String { TiebaSimpleRowParser.string(row[key]) ?? "" }
    switch region {
    case "avatar":
      let uid = value("authorId")
      guard !uid.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.user(uid: uid))
    case "chip":
      let forum = value("forumName")
      guard !forum.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.forum(name: forum))
    case "showMore":
      let id = value("id")
      guard !id.isEmpty, expandedIds.insert(id).inserted else { return }
      rowInputsVersion += 1
      TiebaSceneHaptics.fire("toggle")
      publish(fresh: false)
    case "action":
      switch actionIndex {
      case 0: openThread(row)
      case 1: shareThread(row)
      case 2: toggleLike(row)
      default: break
      }
    case "media":
      // 真图点击已由原生查看器直开；到这里的只有视频 poster（进帖）。
      openThread(row)
    case "quote":
      // 转发引用卡 → 原帖；老数据缺 tid 退回整卡进帖。
      if let quoteId = TiebaFeedRowInteraction.quotedThreadId(in: row) {
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.navigate(.thread(id: quoteId))
      } else {
        openThread(row)
      }
    default:
      openThread(row)
    }
  }

  private func handleMenuAction(index: Int, action: String) {
    let rows = cachedRows()
    guard rows.indices.contains(index) else { return }
    let row = rows[index]
    switch action {
    case "share":
      // 长按卡片菜单的「分享帖子」：与操作栏分享同一份实现（同一入口，不另写一套）。
      shareThread(row)
    case "copy-content":
      copyPostContent(row)
    case "block":
      blockAuthor(row)
    case "dislike":
      presentDislikeSheet(row, index: index)
    case "copy-title":
      let title = TiebaSimpleRowParser.string(row["title"]) ?? ""
      guard !title.isEmpty else { return }
      TiebaClipboard.setString(title)
    default:
      break
    }
  }

  /// 行内图片长按菜单（保存照片 / 分享照片）：url 优先 originURL（空串按缺省，
  /// 与旧 payload 判读同）。
  private func handleMediaAction(index: Int, action: String, url: String?, originURL: String?) {
    let rows = makeRows()
    guard rows.indices.contains(index) else { return }
    let row = rows[index]
    let source = TiebaSimpleRowParser.nonEmpty(originURL)
      ?? TiebaSimpleRowParser.string(url) ?? ""
    guard !source.isEmpty else { return }
    let forum = TiebaSimpleRowParser.string(row["forumName"])
    if action == "save-image" {
      TiebaFeedImageActions.save(url: source, forumName: forum, presenter: presenterViewController)
    } else {
      TiebaFeedImageActions.share(
        url: source,
        forumName: forum,
        presenter: presenterViewController,
        sourceRect: CGRect(x: view.bounds.midX, y: view.bounds.maxY - 40, width: 1, height: 1)
      )
    }
  }

  // MARK: - 行动作

  /// 不感兴趣：原因面板 → 上报 → 折叠退场（与动态流同一面板类/上报接口）。
  private func presentDislikeSheet(_ row: [String: Any], index: Int) {
    TiebaSceneHaptics.fire("sheet-present")
    let sheet = TiebaDislikeSheetViewController { [weak self] ids in
      self?.submitDislike(row, index: index, ids: ids)
    }
    present(sheet, animated: true)
  }

  private func submitDislike(_ row: [String: Any], index: Int, ids: String) {
    let threadId = TiebaSimpleRowParser.string(row["id"]) ?? ""
    guard !threadId.isEmpty else { return }
    Task { @MainActor in
      do {
        try await TiebaFeedAPI.submitDislike(
          threadId: threadId,
          dislikeIds: ids,
          forumId: card?.forumId ?? ""
        )
        TiebaSceneHaptics.fire("action-success")
        // 先折叠再删（原 JS collapsingId + 360ms 兜底）：三个桶一起摘，下面卡片补位。
        self.boardLists[self.currentTab]?.content.collapseRowThen(atIndex: index) { [weak self] in
          guard let self else { return }
          for tab in 0..<3 {
            buckets[tab].removeAll { TiebaSimpleRowParser.string($0["id"]) == threadId }
            rowInputsVersion += 1
          }
          publish(fresh: true)
          if makeRows().isEmpty { showState(.empty) }
        }
      } catch {
        TiebaSceneHaptics.fire("action-fail")
        pill.showResult(success: false, text: "提交失败，请稍后重试")
      }
    }
  }

  private func openThread(_ row: [String: Any]) {
    let id = TiebaSimpleRowParser.string(row["id"]) ?? ""
    guard !id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.thread(id: id))
  }

  private func shareThread(_ row: [String: Any]) {
    let id = TiebaSimpleRowParser.string(row["id"]) ?? ""
    guard !id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    let url = "https://tieba.baidu.com/p/\(id)"
    let title = TiebaSimpleRowParser.string(row["title"]) ?? ""
    TiebaShareSheet.present(
      text: title.isEmpty ? url : "\(title)\n\(url)",
      from: presenterViewController
    )
  }

  /// 复制帖子内容（长按卡片菜单）：标题 + 正文纯文本，**不含图片**。
  /// 取段与拼接的唯一定义在 TiebaFeedRowInteraction.postPlainText（动态流共用）。
  private func copyPostContent(_ row: [String: Any]) {
    let text = TiebaFeedRowInteraction.postPlainText(row)
    guard !text.isEmpty else { return }
    TiebaClipboard.setString(text)
    TiebaSceneHaptics.fire("action-success")
    pill.showResult(success: true, text: "已复制帖子内容")
  }

  /// 点赞：乐观翻转 + 失败回滚（原 useFeedCardActions 的三桶更新收成本页）。
  private func toggleLike(_ row: [String: Any]) {
    let id = TiebaSimpleRowParser.string(row["id"]) ?? ""
    guard !id.isEmpty else { return }
    guard isLoggedIn else {
      promptLogin("请先登录后再操作")
      return
    }
    let latest = likeMirror[id] ?? (TiebaSimpleRowParser.bool(row["hasAgree"]) ?? false)
    let next = !latest
    likeMirror[id] = next
    TiebaSceneHaptics.fire("like")
    applyLike(id: id, liked: next)
    let threadId = TiebaSimpleRowParser.string(row["threadId"]) ?? ""
    let firstPostId = TiebaSimpleRowParser.string(row["firstPostId"]) ?? ""
    Task { @MainActor in
      do {
        try await TiebaThreadActionAPI.setAgree(
          threadId: threadId.isEmpty ? id : threadId,
          postId: firstPostId.isEmpty ? id : firstPostId,
          agree: next
        )
        TiebaSceneHaptics.fire("action-success")
        self.pill.showResult(success: true, text: next ? "点赞成功" : "已取消点赞")
      } catch {
        // 「已经点过赞了」= 目标态已达成（幂等翻转）：保持乐观态不回滚。
        if let vmError = error as? TiebaViewModelError, vmError.message.contains("点过赞") {
          TiebaSceneHaptics.fire("action-success")
          self.pill.showResult(success: true, text: next ? "点赞成功" : "已取消点赞")
          return
        }
        TiebaSceneHaptics.fire("action-fail")
        self.likeMirror[id] = latest
        self.applyLike(id: id, liked: latest)
        self.pill.showResult(success: false, text: "点赞失败，请稍后重试")
      }
    }
  }

  /// 三桶 + 置顶行统一改（原 updateAllBuckets）。
  private func applyLike(id: String, liked: Bool) {
    for tab in 0..<3 {
      for index in buckets[tab].indices
      where TiebaSimpleRowParser.string(buckets[tab][index]["id"]) == id {
        buckets[tab][index]["hasAgree"] = liked
        rowInputsVersion += 1
        let count = TiebaSimpleRowParser.double(buckets[tab][index]["zanNum"]) ?? 0
        buckets[tab][index]["zanNum"] = max(0, count + (liked ? 1 : -1))
      }
    }
    publish(fresh: false)
  }

  /// 屏蔽作者：只写逐 uid 键（不整表重写，避免与 JS 内存副本互相覆盖），并移除其行。
  private func blockAuthor(_ row: [String: Any]) {
    let uid = TiebaSimpleRowParser.string(row["authorId"]) ?? ""
    guard !uid.isEmpty else { return }
    let name = TiebaSimpleRowParser.nonEmpty(row["authorNameShow"])
      ?? TiebaSimpleRowParser.string(row["authorName"]) ?? ""
    do {
      try TiebaBlockStore.add(
        user: TiebaBlockedUser(id: uid, uid: uid, username: name.isEmpty ? nil : name)
      )
    } catch {
      TiebaSceneHaptics.fire("action-fail")
      return
    }
    TiebaSceneHaptics.fire("action-success")
    for tab in 0..<3 {
      buckets[tab].removeAll { TiebaSimpleRowParser.string($0["authorId"]) == uid }
      rowInputsVersion += 1
    }
    publish(fresh: true)
    if makeRows().isEmpty { showState(.empty) }
  }

  // MARK: - 关注 / 签到

  private func handleFollow() {
    guard isLoggedIn else {
      promptLogin("请先登录后再操作")
      return
    }
    guard let card else { return }
    TiebaSceneHaptics.fire("favorite")
    // 先翻页头（关注/已关注按钮与更多菜单同一判据），失败回滚——与主页关注
    // （TiebaUserProfileViewController.toggleFollow）同一条乐观策略：不等网络。
    let wasLike = card.isLike
    self.card?.isLike = !wasLike
    updateHeader()
    Task { @MainActor in
      // 卡片带的 tbs 优先；否则现取（缺失会向 /c/s/login 续期，对齐原 JS requireTbs）
      let tbs = card.tbs.isEmpty ? ((try? await TiebaSession.requireTbs()) ?? "") : card.tbs
      do {
        // 用捕获时的原态分派（card 是值类型快照，但乐观翻转后读它容易误判方向）。
        if wasLike {
          try await TiebaForumFeedAPI.unlike(forumId: card.forumId, forumName: self.forumName, tbs: tbs)
          self.card?.isLike = false
          self.updateHeader()
          self.pill.showResult(success: true, text: "取消关注成功")
        } else {
          let result = try await TiebaForumFeedAPI.like(
            forumId: card.forumId,
            forumName: self.forumName,
            tbs: tbs
          )
          self.card?.isLike = true
          if let levelId = result.levelId, levelId > 0 { self.card?.levelId = levelId }
          if let levelName = result.levelName, !levelName.isEmpty { self.card?.levelName = levelName }
          if let curScore = result.curScore { self.card?.curScore = curScore }
          if let levelupScore = result.levelupScore { self.card?.levelupScore = levelupScore }
          if let memberSum = result.memberSum, memberSum > 0 { self.card?.memberCount = memberSum }
          self.updateHeader()
          let text = (result.memberSum ?? 0) > 0
            ? "关注成功，本吧会员\(TiebaForumFormat.count(result.memberSum ?? 0))人"
            : "关注成功"
          self.pill.showResult(success: true, text: text)
        }
        (self.parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
        self.refreshMoreMenu()
      } catch {
        // 回滚乐观翻转：按钮/菜单一起回到原态，再报错。
        self.card?.isLike = wasLike
        self.updateHeader()
        TiebaSceneHaptics.fire("action-fail")
        let message = (error as? TiebaViewModelError)?.message ?? "网络错误，请稍后重试"
        self.pill.showResult(success: false, text: message)
      }
    }
  }

  private func handleSign() {
    guard isLoggedIn else {
      promptLogin("请先登录")
      return
    }
    guard let card else { return }
    if card.isSignIn {
      pill.showResult(success: true, text: "今天已经签到过了")
      return
    }
    TiebaSceneHaptics.fire("action-success")
    Task { @MainActor in
      // 卡片带的 tbs 优先；否则现取（缺失会向 /c/s/login 续期，对齐原 JS requireTbs）
      let tbs = card.tbs.isEmpty ? ((try? await TiebaSession.requireTbs()) ?? "") : card.tbs
      do {
        let result = try await TiebaForumFeedAPI.sign(
          forumName: self.forumName,
          tbs: tbs,
          forumId: card.forumId
        )
        if result.isSuccess {
          self.markSigned(exp: result.exp)
          self.pill.showResult(
            success: true,
            text: result.exp > 0 ? "签到成功，经验+\(result.exp)" : "签到成功"
          )
        } else if result.errorCode == 1101 {
          self.markSigned(exp: result.exp)
          self.pill.showResult(success: true, text: "今天已经签到过了")
        } else {
          self.pill.showResult(
            success: false,
            text: result.errorMessage.isEmpty ? "签到失败，请稍后重试" : result.errorMessage
          )
        }
      } catch {
        self.pill.showResult(success: false, text: "签到失败，请稍后重试")
      }
    }
  }

  /// 原 markForumSigned：签到态立即上卡，经验直接加进进度（否则要等下次加载）。
  private func markSigned(exp: Int) {
    card?.isSignIn = true
    // 先读后写：`card?.x = (card?.x ?? 0) + n` 的读写重叠会触发独占访问错误。
    let contSign = (card?.contSignNum ?? 0) + 1
    card?.contSignNum = contSign
    if exp > 0 {
      let curScore = (card?.curScore ?? 0) + exp
      card?.curScore = curScore
    }
    updateHeader()
  }

  private func promptLogin(_ message: String) {
    let alert = UIAlertController(title: "提示", message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
    alert.addAction(UIAlertAction(title: "去登录", style: .default) { _ in
      TiebaNavigator.shared.navigate(.login)
    })
    presenterViewController.present(alert, animated: true)
  }

  // MARK: - 吧名片动作

  private func openAvatarViewer(_ payload: [String: Any]) {
    guard let card, let url = TiebaSimpleRowParser.avatarURL(card.avatar), !card.avatar.isEmpty else {
      return
    }
    TiebaSceneHaptics.fire("press")
    // payload 只带页头测量的头像矩形（协议约定的唯一字典通路）→ 转场取测量值。
    TiebaPhotoBrowser.present(
      items: [
        TiebaPhotoItem(
          url: url,
          thumbUrl: url,
          isLong: false,
          width: 0,
          height: 0
        )
      ],
      initialIndex: 0,
      transition: TiebaPhotoTransition(
        frame: TiebaPhotoTransition.measuredFrame(in: payload),
        contextTitle: "\(forumName)吧"
      )
    )
  }

  private func openForumDetail() {
    guard !forumName.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(
      .forumDetail(name: forumName, forumId: card?.forumId ?? routeForumId)
    )
  }

  private func setClassify(_ id: String?) {
    guard id != classifyId else { return }
    TiebaSceneHaptics.fire("toggle")
    classifyId = id
    let goodTab = boards.firstIndex { $0.kind == .good } ?? 2
    guard boards.indices.contains(goodTab) else { return }
    buckets[goodTab] = []
    rowInputsVersion += 1
    pages[goodTab] = 1
    hasMores[goodTab] = true
    updateHeader()
    // 旧分类的在途请求先作废，避免分类来回切时旧键挡住新分类请求（审计 B3：取消而非静默丢弃）。
    invalidateInFlight(tab: goodTab)
    if currentTab == goodTab { load(tab: goodTab, page: 1) }
  }

  private func openClassifyPicker() {
    let sheet = TiebaForumClassifySheetViewController(classifies: classifies, selectedId: classifyId) {
      [weak self] id in
      self?.setClassify(id)
    }
    presenterViewController.present(sheet, animated: true)
  }

  // MARK: - 状态

  private enum State {
    case loading
    case empty
    case error(String)
  }

  private func showState(_ state: State) {
    // 分页就绪后不再用全屏状态页盖住吧头/吸顶栏（否则板块切不了）：
    // 失败落到当前板块页脚的「重试」，空态直接显示空列表。
    if pagingBuilt {
      if case .error = state { boardLists[currentTab]?.content.footerState = .retry }
      return
    }
    switch state {
    case .loading:
      stateView.applyListState(.loading)
    case .empty:
      stateView.applyListState(
        .empty(image: "tray", title: "暂无帖子", subtitle: "这个吧还没有帖子", refresh: false)
      )
    case .error(let message):
      stateView.applyListState(.error(message))
    }
    stateView.isHidden = false
    // 空态仍要看到吧名片/分段（旧页 ListHeaderComponent + EmptyState 同形）。
    if case .empty = state {
      installStateHeader()
    } else {
      removeStateHeader()
    }
  }

  private func showList() {
    if pagingBuilt {
      stateView.isHidden = true
      removeStateHeader()
      pagingView.isHidden = false
      boardsBar.isHidden = false
      return
    }
    stateView.isHidden = true
  }

  private func installStateHeader() {
    if stateHeader == nil {
      let header = TiebaForumHeaderView(spec: headerSpec())
      header.onAction = { [weak self] action, payload in
        self?.handleHeaderAction(action, payload)
      }
      header.translatesAutoresizingMaskIntoConstraints = false
      stateHeaderHost.addSubview(header)
      NSLayoutConstraint.activate([
        header.leadingAnchor.constraint(equalTo: stateHeaderHost.leadingAnchor),
        header.trailingAnchor.constraint(equalTo: stateHeaderHost.trailingAnchor),
        header.topAnchor.constraint(equalTo: stateHeaderHost.topAnchor),
        header.bottomAnchor.constraint(equalTo: stateHeaderHost.bottomAnchor),
      ])
      stateHeader = header
      view.setNeedsLayout()
    }
    stateHeader?.applyPalette(currentPalette)
    stateHeaderHost.isHidden = false
  }

  private func removeStateHeader() {
    stateHeaderHost.isHidden = true
    guard stateHeader != nil else { return }
    stateHeader?.removeFromSuperview()
    stateHeader = nil
    stateHeaderHeight?.constant = 0
  }

  private func message(from error: Error) -> String {
    if let apiError = error as? TiebaForumAPIError, let description = apiError.errorDescription {
      return description
    }
    if let vmError = error as? TiebaViewModelError, !vmError.message.isEmpty {
      return vmError.message
    }
    return error.localizedDescription
  }

  // MARK: - FAB

  private func setupFab() {
    applyFabConfiguration()
    fab.addAction(UIAction { [weak self] _ in self?.handleFabPress() }, for: .touchUpInside)
    fab.addTarget(self, action: #selector(fabTouchDown), for: [.touchDown, .touchDragEnter])
    fab.addTarget(
      self,
      action: #selector(fabTouchUp),
      for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
    )
    // C3：iPad + 触控板/鼠标悬停时给一圈圆形指针高亮。
    fabPointer = TiebaPointerInteraction(view: fab, style: .circle(nil))
  }

  private func applyFabConfiguration() {
    // style.txt：iOS 26 起原生 prominentGlass 圆钮（50×50，不再手写缩放/阴影）；
    // 17 上退回既有玻璃档，无材质差异。
    var config: UIButton.Configuration = if #available(iOS 26.0, *) {
      .prominentGlass()
    } else {
      .gray()
    }
    config.cornerStyle = .capsule
    config.image = UIImage(
      systemName: fabFunction == "back_to_top" ? "arrow.up" : "arrow.clockwise",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 21, weight: .semibold)
    )
    config.baseForegroundColor = TiebaSimpleRowPalette.default.base.text
    fab.configuration = config
    fab.accessibilityLabel = fabFunction == "back_to_top" ? "回到顶部" : "刷新"
    fab.accessibilityHint = fabFunction == "back_to_top" ? "双击回到列表顶部" : "双击刷新当前分段"
  }

  private func handleFabPress() {
    switch fabFunction {
    case "back_to_top":
      revealFabIfHidden()
      boardLists[currentTab]?.scrollToTop(animated: true)
    default:
      refreshFromFab()
    }
  }

  /// FAB 刷新：回顶 + 重拉当前分段（原实现还伪造 -60 偏移强拉刷新控件，原生不必）。
  private func refreshFromFab() {
    if lastScrollY > 1 { boardLists[currentTab]?.scrollToTop(animated: true) }
    revealFabIfHidden()
    animateRefreshGlyph()
    isUserRefresh = true
    load(tab: currentTab, page: 1)
  }

  @objc private func fabTouchDown() {
    guard fabHidden == false else { return }
    if fabPressActive == false {
      fabPressActive = true
      // 原生 prominentGlass 自带按压反馈，不再手写缩放。
      TiebaSceneHaptics.fire("press")
    }
  }

  @objc private func fabTouchUp() {
    fabPressActive = false
  }

  /// FAB 的按压/回弹与显隐共用一个表示层 transform：先读 presentation 当前值，
  /// 再摘旧 animation 接新动画，所以来回滚动/连按时可中断，不会从 identity 跳一下。
  private func setFabPresentation(scale: CGFloat, animated: Bool, spring: Bool) {
    let translation: CGFloat = fabHidden ? 120 : 0
    let target = CATransform3DConcat(
      CATransform3DMakeScale(scale, scale, 1),
      CATransform3DMakeTranslation(0, translation, 0)
    )
    let key = "tieba.fab.presentation"
    guard animated, UIAccessibility.isReduceMotionEnabled == false else {
      fab.layer.removeAnimation(forKey: key)
      fab.layer.transform = target
      return
    }
    if spring {
      TiebaInteractiveMotion.springTransform(fab, to: target, key: key)
      return
    }
    let from = fab.layer.presentation()?.transform ?? fab.layer.transform
    fab.layer.removeAnimation(forKey: key)
    fab.layer.transform = target
    let animation = CABasicAnimation(keyPath: "transform")
    animation.fromValue = NSValue(caTransform3D: from)
    animation.toValue = NSValue(caTransform3D: target)
    animation.duration = TiebaAnimationDuration.microFeedback
    animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
    TiebaAnimationFrameRate.align(animation, to: fab)
    fab.layer.add(animation, forKey: key)
  }

  private func revealFabIfHidden() {
    guard fabHidden else { return }
    fabHidden = false
    setFabPresentation(scale: 1, animated: true, spring: true)
  }

  private func hideFabIfVisible() {
    guard fabHidden == false else { return }
    fabHidden = true
    // 只做下滑位移，不再手写缩放（原生玻璃按钮的按压态由系统负责）。
    setFabPresentation(scale: 1, animated: true, spring: true)
  }

  /// 刷新符号转一圈：只在 FAB 刷新入口触发，不改滚动路径；Reduce Motion 下不动。
  private func animateRefreshGlyph() {
    guard UIAccessibility.isReduceMotionEnabled == false, let icon = fab.imageView else { return }
    icon.layer.removeAnimation(forKey: "tieba.fab.refresh")
    let animation = CABasicAnimation(keyPath: "transform.rotation.z")
    animation.fromValue = 0
    animation.toValue = CGFloat.pi * 2
    animation.duration = TiebaAnimationDuration.largeSlide
    animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    TiebaAnimationFrameRate.align(animation, to: icon)
    icon.layer.add(animation, forKey: "tieba.fab.refresh")
  }

  private func handleScroll(_ scrollView: UIScrollView) {
    let y = scrollView.contentOffset.y
    lastScrollY = y
    let isAtTop = y <= 1
    if isAtTop {
      let wasFabHidden = fabHidden
      revealFabIfHidden()
      if wasAtTop == false, wasFabHidden == false, fab.isHidden == false,
         fab.layer.animation(forKey: "tieba.fab.presentation") == nil {
        TiebaInteractiveMotion.pulse(fab, from: 0.94)
      }
      fabDirectionGate.reset()
    }
    wasAtTop = isAtTop
    // 累积方向门：一次同向滚动只翻一次；这里只做 O(1) 状态机，不触发布局/材质创建。
    guard fabFunction != "hide" else {
      fabDirectionGate.reset()
      return
    }
    guard let direction = fabDirectionGate.update(scrollView: scrollView) else { return }
    switch direction {
    case .forward:
      hideFabIfVisible()
    case .backward:
      revealFabIfHidden()
    }
  }

  // MARK: - 浏览记录（原 recordForumVisit；incognitoMode 下不记）

  private func recordVisitIfNeeded() {
    guard !recordedVisit, !forumName.isEmpty else { return }
    guard !TiebaPreferenceSnapshot.bool("incognitoMode", default: false) else { return }
    recordedVisit = true
    let forumId = card?.forumId ?? routeForumId
    let avatar = card?.avatar ?? ""
    let name = forumName
    let values: [[String: Any]] = [
      ["v": "forum"], ["v": ""], ["v": forumId], ["v": name],
      ["v": avatar], ["v": "\(name)吧"], ["v": ""], ["v": ""],
      ["v": Int(Date().timeIntervalSince1970 * 1000)],
    ]
    Task.detached(priority: .utility) {
      let database = TiebaSQLite.mainDatabase
      _ = try? TiebaSQLite.shared.run(
        database: database,
        sql: "DELETE FROM visit_history WHERE type = ? AND forum_name = ?",
        params: [["v": "forum"], ["v": name]]
      )
      _ = try? TiebaSQLite.shared.run(
        database: database,
        sql: """
          INSERT INTO visit_history (
            type, thread_id, forum_id, forum_name, avatar, title, author_name, author_portrait, timestamp
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        params: values
      )
      _ = try? TiebaSQLite.shared.run(
        database: database,
        sql: """
          DELETE FROM visit_history WHERE id NOT IN (
            SELECT id FROM visit_history ORDER BY timestamp DESC, id DESC LIMIT ?
          )
          """,
        params: [["v": 200]]
      )
    }
  }

  // MARK: - F-A：板块分页（吧头 + 吸顶板块栏 + 左右分页）

  /// 行页驱动：每个板块一份（滚动位置/页键/行缓存互相隔离）。
  private func driver(for index: Int) -> TiebaRowPageDriver {
    if let existing = drivers[index] { return existing }
    let list = boardList(at: index).content
    let driver = TiebaRowPageDriver(list: list, keyPrefix: "forum-\(forumName)-\(index)")
    drivers[index] = driver
    return driver
  }

  /// 取/建一个板块子页。JXPagingView 懒创建（第一次露出/点击）时也会走到这里；
  /// 列表本体复用 TiebaKindListContentView，这里只做事件与生命周期转发。
  @discardableResult
  private func boardList(at index: Int) -> TiebaForumBoardListView {
    if let existing = boardLists[index] { return existing }
    let view = TiebaForumBoardListView(boardIndex: index)
    view.content.horizontalInset = 0
    view.content.palette = currentPalette
    view.content.entranceAnimationEnabled =
      TiebaPreferenceSnapshot.bool("entranceAnimation", default: true)
    view.onListEvent = { [weak self] boardIndex, event in
      self?.handleListEvent(event, boardIndex: boardIndex)
    }
    view.onScroll = { [weak self] boardIndex, scrollView in
      guard let self, boardIndex == self.currentTab else { return }
      self.handleScroll(scrollView)
    }
    view.onOverscrollTop = { [weak self] boardIndex, scrollView in
      self?.pullBackPagingHeader(from: scrollView, boardIndex: boardIndex)
    }
    view.onDidAppear = { [weak self] index in
      self?.handleBoardDidAppear(index)
    }
    boardLists[index] = view
    return view
  }

  /// 首屏：先拿服务端 navTab（frs/page rn=1），失败静默回退三档，然后安装分页。
  private func startBootstrap() {
    let forumName = self.forumName
    Task { @MainActor in
      var resolved: [TiebaForumBoard]?
      do {
        let snapshot = try await TiebaForumBoardAPI.bootstrap(forumName: forumName)
        if !snapshot.boards.isEmpty {
          resolved = snapshot.boards
          if let card = snapshot.card { self.card = card }
          if !snapshot.classifies.isEmpty { self.classifies = snapshot.classifies }
        }
      } catch {
        // 无网络/接口异常：回退既有三档；板块列表自己的首屏请求会给出错误态。
      }
      self.installBoards(resolved ?? TiebaForumBoards.fallback, serverResolved: resolved != nil)
      // 先定首屏板块再装分页器：defaultSelectedIndex 与 currentTab 对齐，
      // 避免 JXPagingView 首次 reloadData 先建 0 号板块、再切默认板块发两次请求。
      self.currentTab = self.defaultBoardIndex()
      self.boardsBar.setSelected(self.currentTab, animated: false)
      self.installPaging()
      self.loadBoardIfNeeded(self.currentTab)
    }
  }

  private func installBoards(_ newBoards: [TiebaForumBoard], serverResolved: Bool) {
    guard !newBoards.isEmpty else { return }
    boards = newBoards
    boardsResolved = serverResolved
    buckets = Array(repeating: [], count: newBoards.count)
    pages = Array(repeating: 1, count: newBoards.count)
    hasMores = Array(repeating: true, count: newBoards.count)
    drivers.removeAll()
    boardLists.removeAll()
    currentTab = 0
    boardsBar.setBoards(newBoards.map(\.title))
  }

  /// 首屏落在哪个板块：服务端 is_default 优先，否则第一档（改造前默认「热门」）。
  private func defaultBoardIndex() -> Int {
    if boardsResolved, let index = boards.firstIndex(where: { $0.isDefault }) { return index }
    return 0
  }

  /// 安装 JXPagingView：吧头作 tableHeaderView，板块胶囊栏作 pin section header。
  private func installPaging() {
    guard !pagingBuilt else { return }
    pagingBuilt = true
    pagingView.translatesAutoresizingMaskIntoConstraints = false
    view.insertSubview(pagingView, belowSubview: fab)
    NSLayoutConstraint.activate([
      pagingView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      pagingView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      pagingView.topAnchor.constraint(equalTo: view.topAnchor),
      pagingView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    pagingView.mainTableView.backgroundColor = TiebaListAppearance.pageBackground
    pagingView.backgroundColor = TiebaListAppearance.pageBackground
    pagingView.mainTableView.showsVerticalScrollIndicator = false
    // 吸顶栏回调：底部胶囊点按 → 程序化切页（与横滑共用同一入口）。
    boardsBar.onSelect = { [weak self] index in
      self?.switchBoard(to: index, animated: true)
    }
    let header = TiebaForumHeaderView(spec: headerSpec())
    header.onAction = { [weak self] action, payload in
      self?.handleHeaderAction(action, payload)
    }
    header.applyPalette(currentPalette)
    pagingHeader = header
    let width = max(view.bounds.width, 1)
    lastPagingHeaderHeight = Int(ceil(header.headerHeight(forWidth: width)))
    pagingView.defaultSelectedIndex = currentTab
    pagingView.reloadData()
    applyInsets()
    applyPalette()
    stateView.isHidden = true
    removeStateHeader()
    pagingView.isHidden = false
    boardsBar.isHidden = false
    view.setNeedsLayout()
  }

  private func pagingHeaderHeight(forWidth width: CGFloat) -> Int {
    guard let pagingHeader else { return 0 }
    return Int(ceil(pagingHeader.headerHeight(forWidth: width)))
  }

  /// 切板块：同步吸顶栏/页头，程序化横滑到目标子页；已加载过的板块保留数据与滚动位置。
  private func switchBoard(to index: Int, animated: Bool) {
    guard boards.indices.contains(index), pagingBuilt else { return }
    let container = pagingView.listContainerView
    if index != currentTab {
      currentTab = index
      lastWarmupRange = nil
      rowInputsVersion += 1
      _ = boardList(at: index)
      container.didClickSelectedItem(at: index)
      let width = container.scrollView.bounds.width
      if width > 0 {
        container.scrollView.setContentOffset(
          CGPoint(x: CGFloat(index) * width, y: 0),
          animated: animated
        )
      }
      updateHeader()
      boardsBar.setSelected(index, animated: animated)
      // 切回「上次还没加载完」的板块时旧在途键会挡住新请求；先摘掉它（与旧切 tab 同口径）。
      invalidateInFlight(tab: index)
    } else {
      boardsBar.setSelected(index, animated: false)
    }
    loadBoardIfNeeded(index)
  }

  /// 横滑落位（JXPagingListContainerView 回调 listDidAppear）：同步选中态并补首次加载。
  private func handleBoardDidAppear(_ index: Int) {
    guard pagingBuilt, boards.indices.contains(index) else { return }
    if index != currentTab {
      currentTab = index
      lastWarmupRange = nil
      rowInputsVersion += 1
      _ = boardList(at: index)
      updateHeader()
      boardsBar.setSelected(index, animated: false)
      invalidateInFlight(tab: index)
    }
    loadBoardIfNeeded(index)
  }

  private func loadBoardIfNeeded(_ index: Int) {
    guard boards.indices.contains(index) else { return }
    guard buckets[index].isEmpty, !loadingBoards.contains(index) else { return }
    load(tab: index, page: 1)
  }

  /// 页头已收拢时，列表顶部继续下拉 → 把 mainTableView 同步回拉，恢复吧头。
  /// JXPagingView 原生只处理「列表向下滚到页头收拢」，不处理反向展开。
  private func pullBackPagingHeader(from scrollView: UIScrollView, boardIndex: Int) {
    guard boardIndex == currentTab else { return }
    let main = pagingView.mainTableView
    let pull = -scrollView.contentOffset.y - scrollView.adjustedContentInset.top
    guard pull > 1, main.contentOffset.y > 0 else { return }
    let restored = max(0, main.contentOffset.y - pull)
    main.contentOffset.y = restored
    scrollView.contentOffset.y = -scrollView.adjustedContentInset.top
  }

}

// MARK: - F-A：JXPagingView 代理

extension TiebaForumViewController: JXPagingViewDelegate {
  func tableHeaderViewHeight(in pagingView: JXPagingView) -> Int {
    pagingHeaderHeight(forWidth: max(view.bounds.width, 1))
  }

  func tableHeaderView(in pagingView: JXPagingView) -> UIView {
    pagingHeader ?? UIView()
  }

  func heightForPinSectionHeader(in pagingView: JXPagingView) -> Int {
    Int(TiebaForumBoardsBarView.barHeight.rounded())
  }

  func viewForPinSectionHeader(in pagingView: JXPagingView) -> UIView {
    boardsBar
  }

  func numberOfLists(in pagingView: JXPagingView) -> Int {
    boards.count
  }

  func pagingView(_ pagingView: JXPagingView, initListAtIndex index: Int) -> JXPagingViewListViewDelegate {
    boardList(at: index)
  }

  func pagingView(_ pagingView: JXPagingView, mainTableViewDidScroll scrollView: UIScrollView) {
    // 页头收拢后主表停在 maxContentOffsetY，FAB 显隐/触顶回弹统一由子列表滚动驱动。
  }
}

// MARK: - 精品分类选择 sheet（原 ClassifyPickerSheet：系统 insetGrouped 列表 + 勾选）

final class TiebaForumClassifySheetViewController: UIViewController {
  private let classifies: [TiebaForumClassify]
  private let selectedId: String?
  private let onSelect: (String?) -> Void
  private let table = UITableView(frame: .zero, style: .insetGrouped)

  init(classifies: [TiebaForumClassify], selectedId: String?, onSelect: @escaping (String?) -> Void) {
    self.classifies = classifies
    self.selectedId = selectedId
    self.onSelect = onSelect
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .pageSheet
    if let sheet = sheetPresentationController {
      sheet.detents = [.medium()]
      sheet.prefersGrabberVisible = true
      sheet.preferredCornerRadius = 28
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    // 与吧页一致：页面底统一 pageBackground（分类 sheet 只是换了个容器，不是另一套底色）。
    view.backgroundColor = TiebaListAppearance.pageBackground
    title = "选择分类"
    table.dataSource = self
    table.delegate = self
    table.backgroundColor = TiebaListAppearance.pageBackground
    table.separatorColor = .separator
    table.register(UITableViewCell.self, forCellReuseIdentifier: "classify")
    table.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(table)
    NSLayoutConstraint.activate([
      table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      table.topAnchor.constraint(equalTo: view.topAnchor),
      table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
  }
}

extension TiebaForumClassifySheetViewController: UITableViewDataSource, UITableViewDelegate {
  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    classifies.count + 1
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "classify", for: indexPath)
    let isAll = indexPath.row == 0
    var content = cell.defaultContentConfiguration()
    content.text = isAll ? "全部" : classifies[indexPath.row - 1].name
    cell.contentConfiguration = content
    let isSelected = isAll ? selectedId == nil : classifies[indexPath.row - 1].id == selectedId
    cell.accessoryType = isSelected ? .checkmark : .none
    cell.tintColor = TiebaChromeTheme.current.tint
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: false)
    TiebaSceneHaptics.fire("toggle")
    onSelect(indexPath.row == 0 ? nil : classifies[indexPath.row - 1].id)
    dismiss(animated: true)
  }
}

// MARK: - 链接

enum TiebaForumLink {
  /// 原 utils/index.ts buildForumUrl。
  static func forum(_ name: String) -> String {
    let allowed = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"
    )
    let encoded = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name
    return "https://tieba.baidu.com/f?kw=\(encoded)"
  }
}