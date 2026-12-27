// 发现 tab 的「推荐 / 关注」信息流段（旧实现）：
// 数据 TiebaFeedAPI（proto），列表 = TiebaKindListContentView 的 feed 行，
// 点赞/分享/屏蔽作者/不感兴趣/长文展开/图片菜单全在原生。
//
// 2026-12-04 二次拆分（S3 千行拆分，1050 行 → 主文件 + 3 分片 + 同文件独立控制器移出；逐字搬运，行为不变）：
//   · TiebaExploreFeedViewController+Data.swift   数据面：reload / loadMore / fetch / seed / 行发布（fresh/inPlace）
//   · TiebaExploreFeedViewController+Layout.swift 布局与状态：insets / 主题色板 / 空错态覆盖层 / showList / top anchor
//   · TiebaExploreFeedViewController+Action.swift 事件与动作：行点击 / 菜单 / 点赞 / 屏蔽作者 / 屏蔽吧 / 不感兴趣
//   · TiebaDislikeSheetViewController.swift       同文件里的「不感兴趣原因面板」独立控制器整体搬出
// 主文件保留：类声明与全部存储属性、init、生命周期入口（viewDidLoad / viewDidLayoutSubviews /
// viewSafeAreaInsetsDidChange）、外部驱动入口（handleFocus / handleBecameVisible / tabReselected）。
// 唯一改动：类内 private 存储与方法 private→internal（分片 extension 跨文件访问必需）。
import UIKit
final class TiebaExploreFeedViewController: UIViewController, TiebaTabReselectable {
  /// 快照键用的分段名（String 原始值：键里要拼进 KV）。
  enum Segment: String {
    case personalized
    case concern
  }

  let segment: Segment
  let list = TiebaKindListContentView()
  /// 整页发布驱动（页键 = explore-<rec|concern>-<seq>）：测量在后台，旧页后到
  /// 不覆盖新页。
  lazy var driver = TiebaRowPageDriver(
    list: list,
    keyPrefix: "explore-\(segment == .personalized ? "rec" : "concern")"
  )
  let stateView = TiebaStateContentView()
  /// 推荐/关注独立骨架（与连续阅读行同几何，加载→内容稳定交接）。
  lazy var feedSkeleton = TiebaExploreFeedSkeletonView(scene: segment == .personalized ? .recommendation : .following)
  /// 状态覆盖层宿主：只让按钮接管触摸，其余区域穿透给下方列表（下拉刷新/滚动仍可用）。
  let stateOverlay = TiebaStatePassthroughHostView()
  /// 状态内容区顶边：让出安全区 + 固定分段栏，避免空/错/登录态内容钻进顶部栏下方。
  var stateTopConstraint: NSLayoutConstraint?
  /// 供发现页 chrome 收缩的只读滚动位置；更新只做一次标量赋值与阈值通知。
  private(set) var chromeScrollOffsetY: CGFloat = 0
  var onChromeScrollChange: ((CGFloat) -> Void)?
  /// 父页顶栏（状态栏 + 标题 + 分段）占掉的高度，由 TiebaExploreViewController 下发。
  /// 列表全屏出血，静止位必须自己让出这块，否则首卡会被顶栏玻璃盖住（同 issue #4 的口径）。
  var chromeTopInset: CGFloat = 0 {
    didSet {
      guard abs(oldValue - chromeTopInset) > 0.5 else { return }
      applyInsets()
    }
  }
  var needsTopAnchorAfterRefresh = false
  var topAnchorGeneration = 0
  weak var observedListScrollView: UIScrollView?
  /// 状态/列表切换代际：新切换作废旧 reveal / 动画 completion，避免旧回调反向隐藏新内容。
  var listVisibilityGeneration = 0

  /// 强类型信息流条目（零 [String: Any] 字典装箱），index 与列表行一一对应。
  var items: [TiebaTypedFeedItem] = []
  /// 增量行输入缓存（审计 §8.2）：与 items 同序，避免每次局部更新重建整表输入。
  var inputCache = TiebaExploreFeedInputCache()
  /// items 结构/内容整体变更代际：与缓存对齐代际比对，失配即整表重建。
  var itemIDs = Set<String>()
  var itemsRevision: UInt64 = 0
  var expandedIds: Set<String> = []
  var openedThreadIds: Set<String> = []
  private let likes = TiebaExploreLikes()
  var pageTag = ""
  var page = 1
  var hasMore = false
  /// 数据代际：reload 重拉首屏时自增。在飞的翻页回包若代际已变就整包丢弃，
  /// 否则「触底翻页中下拉刷新」会把旧页 items 追加到新首屏之后（分页竞态）。
  var loadGeneration = 0
  var isLoading = false
  var isLoadingMore = false
  /// 翻页数据到位后等列表真正 land 再收 footer / 释放 isLoadingMore。
  var loadMoreAwaitingLand = false
  /// 分页请求序号：每次 loadMore / reload 自增，旧任务收尾不得清掉新任务的 loading 态或写页脚。
  var paginationSeq = 0
  /// 首屏重拉任务：刷新/重试时取消旧任务，回包按 loadGeneration 丢弃。
  var reloadTask: Task<Void, Never>?
  /// 翻页任务：reload / 刷新 / 新翻页时取消旧任务，防止重复请求与重复行。
  var paginationTask: Task<Void, Never>?
  /// 异步读取的冷启动快照任务（KV/JSON 解码不占主线程）。
  var seedTask: Task<Void, Never>?
  /// 最近一次首屏失败文案（种子快照晚到覆盖错误态时用同一文案提示）。
  var lastLoadError: String?
  var isUserRefresh = false
  /// 首屏刷新失败时由页头或页脚重试整页，期间禁止自动翻页。
  var footerRetryNeedsRefresh = false
  var lastLoadedAt = Date.distantPast
  var lastRowSignature = ""
  /// 入口动画偏好的观察句柄（RAII：持有即订阅、释放即注销，不再手写 removeObserver）。
  var prefToken: TiebaPreferenceObservation?
  /// 会话变化订阅（冷启动快照回填 / 登录 / 切号 / 登出）：清掉旧账号残留并重拉。
  var sessionObserver: TiebaPreferenceObservation?
  var observedSessionLoggedIn = false
  var observedSessionUid = ""
  /// Dynamic Type 登记：系统字号档变化时重测行并重推（此前 contentSizeDidChange 无人调用）。
  var contentSizeRegistration: UITraitChangeRegistration?

  var isLoggedIn: Bool { !TiebaBackgroundSnapshot.shared.bduss.isEmpty }
  /// 关注流因未登录停在登录引导态：登录后回到本页需主动重拉一次（其余聚焦不拉网络）。
  var waitingForLogin = false

  init(segment: Segment) {
    self.segment = segment
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  // MARK: - 生命周期

  override func viewDidLoad() {
    super.viewDidLoad()
    likes.onChange = { [weak self] change in
      guard let self, change.apply(to: &self.items) else { return }
      if self.canUpdateInputCacheInPlace() {
        _ = self.inputCache.applyThreadLikeChange(
          threadId: change.id, liked: change.liked, count: change.count)
        self.inputCache.markAligned(to: self.itemsRevision)
      } else {
        self.inputCache.invalidate()
      }
      self.publishInPlace()
    }
    view.backgroundColor = .clear
    applyPalette()
    // D2-3：列表不再整体隐藏 —— 空/错态改为覆盖层 + 触摸穿透，下拉刷新始终可用。
    applyEntrancePreference()
    // 本页实例常驻（explore 三个子页）：设置页改了值不会重走 viewDidLoad，
    // 订阅偏好广播即时生效（TiebaPreferenceObservation 持有即订阅、释放即注销）。
    prefToken = TiebaPreferenceChange.observe(
      keys: [
        "entranceAnimation",
        "hideMedia", "imageLoadType", "showIpLocation", "imageGridLayout", "showBothUsername", "timestampStyle",
        "searchCardTwoLine", "cardContentFlush",
        "filterAdThreads", "filterDeletedThreads", "filterReplyFeedCards",
        TiebaListAppearance.key,
        TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey, TiebaTypography.followsBodyKey,
      ]
    ) { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.applyEntrancePreference()
        self.applyPalette()
        self.republishIfPreferencesChanged()
      }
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
        self.resetForSessionChange()
      }
    }
    sessionObserver = TiebaPreferenceObservation(observer: sessionToken)
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaExploreFeedViewController, _: UITraitCollection) in
      controller.contentSizeDidChange()
    }
    // 底栏重复点击走 tabReselected（用户口径：先回顶不刷新，顶部再按才刷新）。
    stateView.isHidden = true
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
    // 加载态使用独立连续阅读骨架（见 feedSkeleton）；stateView 只承载空/错/登录态。
    stateView.skeletonVariant = nil
    stateView.skeletonInsets = UIEdgeInsets(top: 8, left: 0, bottom: 24, right: 0)
    stateView.onButtonPress = { [weak self] id in self?.handleStateButton(id) }
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    list.onScroll = { [weak self] scrollView in
      guard let self else { return }
      self.observedListScrollView = scrollView
      self.chromeScrollOffsetY = scrollView.contentOffset.y
      self.onChromeScrollChange?(scrollView.contentOffset.y)
    }
    list.contentOffsetWillCommit = { scrollView, target in
      // 只在落点已经贴顶时做一次轻吸附；不抢惯性，也不改分页触发。
      let top = -scrollView.adjustedContentInset.top
      if target.y > top, target.y - top < 30 {
        target.y = top
      }
    }
    list.translatesAutoresizingMaskIntoConstraints = false
    stateOverlay.translatesAutoresizingMaskIntoConstraints = false
    stateView.translatesAutoresizingMaskIntoConstraints = false
    feedSkeleton.isHidden = true
    view.addSubview(list)
    view.addSubview(stateOverlay)
    stateOverlay.addSubview(stateView)
    stateOverlay.addSubview(feedSkeleton)
    let stateTop = stateView.topAnchor.constraint(equalTo: stateOverlay.topAnchor)
    stateTopConstraint = stateTop
    NSLayoutConstraint.activate([
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: view.topAnchor),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateOverlay.topAnchor.constraint(equalTo: view.topAnchor),
      stateOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: stateOverlay.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: stateOverlay.trailingAnchor),
      stateTop,
      stateView.bottomAnchor.constraint(equalTo: stateOverlay.bottomAnchor),
      feedSkeleton.leadingAnchor.constraint(equalTo: stateOverlay.leadingAnchor),
      feedSkeleton.trailingAnchor.constraint(equalTo: stateOverlay.trailingAnchor),
      feedSkeleton.topAnchor.constraint(equalTo: stateOverlay.topAnchor),
      feedSkeleton.bottomAnchor.constraint(equalTo: stateOverlay.bottomAnchor),
    ])
    // 首屏数据：冷启动一律照拉（SWR 快照异步解码，先画骨架，随后被真数据替换）。
    reload()
    loadSeedIfNeeded(generation: loadGeneration)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyInsets()
    captureListScrollViewIfNeeded()
    // 行宽契约 = 列表宽 − 2×horizontalInset（内缩含内容列居中留白）。
    driver.updateWidth(list.bounds.width - list.horizontalInset * 2,
      readingHeight: view.bounds.height - list.contentInsetTop - list.contentInsetBottom)
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyInsets()
  }
  // MARK: - 外部驱动（tab 根屏）

  /// 聚焦（tab 选中 / 从二级页返回 / 回前台）：**一律不拉网络**。
  /// 用户口径：列表不因聚焦自动刷新、更不该让人丢阅读位置；新数据只由显式动作拉
  /// （下拉刷新、底栏重选、错误页重试）。这里只做零网络的本地回推。
  func handleFocus() {
    if segment == .concern {
      if isLoggedIn {
        if waitingForLogin {
          waitingForLogin = false
          reload()
          return
        }
      } else {
        // 未登录（含刚退出登录）：清掉旧账号残留并切到登录引导；不重复重载。
        if !items.isEmpty || !waitingForLogin { reload() }
        return
      }
    }
    // 偏好（字号/隐藏媒体/时间格式/屏蔽词）可能已变：行指纹变了才整页重测。
    republishIfPreferencesChanged()
    // D2-3：列表不再整体隐藏（空态改覆盖层），改以状态层是否可见判断何时让位给正文。
    if stateView.isHidden == false, !items.isEmpty { showList() }
  }

  /// 段被切到前台：页数据可能已被其它列表整页挤出度量缓存，按行数复查。
  func handleBecameVisible() {
    guard !items.isEmpty else { return }
    if TiebaKindRowPages.shared.rowCount(pageKey: driver.pageKey) != items.count {
      publishFresh()
    }
  }

  /// 底栏重复点击（用户口径）：不在顶部 → 只回顶，不刷新；已在顶部 → 顶部
  /// 展示刷新动画并重拉。
  func tabReselected() {
    guard list.isAtTop else {
      list.scrollToTop(animated: !TiebaReduceMotion.isEnabled)
      return
    }
    TiebaSceneHaptics.fire("press")
    isUserRefresh = true
    needsTopAnchorAfterRefresh = true
    list.beginRefreshing()
    reload()
  }
}
