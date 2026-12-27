import SQLite3
import UIKit

final class TiebaHomeViewController: UIViewController, TiebaTabReselectable, TiebaNativeScreen {
  enum SortMode: String {
    case level
    case name
  }

  /// 排序偏好：page-private 键落盘，重启保持。
  static let sortKey = "@tiebalite:native_home_sort_mode_v1"

  var screenTitle: String? { "关注" }
  var screenRightBarItems: [UIBarButtonItem]? { [searchItem, batchSignItem] }
  lazy var batchSignItem = UIBarButtonItem(title: "一键签到", style: .plain,
    target: self, action: #selector(handleSignTap))
  func screenPrimaryScrollView() -> UIScrollView? { collectionView }

  private lazy var searchItem: UIBarButtonItem = {
    let item = UIBarButtonItem(systemItem: .search, primaryAction: UIAction { [weak self] _ in
      self?.openSearch()
    })
    item.accessibilityLabel = "搜索贴吧、帖子和用户"
    return item
  }()
  var topBarTraitRegistration: UITraitChangeRegistration?
  var signingForumIDs = Set<String>()
  var unfollowingIDs = Set<String>()
  var refreshFailure: String?
  var accountGeneration = 0
  var failedSingles = Set<String>()
  var failedBatch = Set<String>()
  var batchSuccess = Set<String>()
  var batchActive = Set<String>()
  var signObserver: UUID?

  isolated deinit {
    if let signObserver { TiebaSignService.shared.removeProgressObserver(signObserver) }
  }

  func resetAccountIfNeeded() {
    let service = TiebaSignService.shared
    service.syncAccount()
    guard followedForumsUid != TiebaUserAPI.uid || accountGeneration != service.accountGeneration else { return }
    accountGeneration = service.accountGeneration
    followedForumsTask?.cancel()
    followedForumsTask = nil
    recentForumsTask?.cancel()
    recentForums = []
    historyExpanded = true
    refreshControl.endRefreshing()
    collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.adjustedContentInset.top), animated: false)
    forums = []
    signingForumIDs.removeAll()
    unfollowingIDs.removeAll()
    refreshFailure = nil
    sortedForumsCache = nil
    failedSingles.removeAll()
    failedBatch.removeAll()
    batchActive.removeAll()
    batchSuccess.removeAll()
    loadedDay = ""
    hasLoadedOnce = false
    isUserRefresh = false
    invalidateAppliedForumsCache()
    showState(isLoggedIn ? .loading : compactLoginState)
  }

  // MARK: - 列表

  let layout = UICollectionViewFlowLayout()
  lazy var collectionView = TiebaHomeCollectionView(frame: .zero, collectionViewLayout: layout)
  let stateView = TiebaStateContentView()
  let skeletonView = TiebaHomeSkeletonView()
  let welcomeView = TiebaHomeWelcomeView()
  /// 空/加载/错误/未登录都做成列表里的一项：列表始终可见，下拉刷新、滚动回弹共用同一条管线。
  static let stateItemID = "__tieba_home_state__"
  static let contextItemID = "__tieba_home_context__"
  static let recentItemID = "__tieba_home_recent__"
  static let listTitleItemID = "__tieba_home_list_title__"
  var activeState: TiebaState?
  let refreshControl = UIRefreshControl()
  var isOpeningSearch = false

  var forums: [TiebaForumInfo] = [] {
    didSet { forumsRevision &+= 1 }
  }
  var forumsRevision: UInt64 = 0
  var displayedRevision: UInt64?
  var signedForumCount = 0
  var displayedForums: [TiebaForumInfo] = []
  var displayedForumsByID: [String: TiebaForumInfo] = [:]
  /// 排序结果缓存：源列表内容/顺序与排序档都未变时直接复用。
  var sortedForumsCache: (source: [TiebaForumInfo], mode: SortMode, order: [Int])?
  /// 上次成功应用到 diffable 的列表快照（与 displayedForums 同序同长）。
  var lastAppliedForums: [TiebaForumInfo] = []
  var lastAppliedForumIDs: [String] = []
  var lastAppliedItemIDs: [String] = []
  var lastAppliedContextSignature = ""
  var lastAppliedRecentSignature = ""
  var lastAppliedListTitleSignature = ""
  var lastAppliedStateSignature = ""
  var lastAppliedStateShown = false
  var recentForums: [RecentForum] = []
  /// 最近访问异步读取任务：新读取取消旧读取，结果只回填最后一次。
  var recentForumsTask: Task<Void, Never>?
  var historyExpanded = true
  var sortMode: SortMode = .level
  var isSingleColumn = true
  var isLoading = false
  var isUserRefresh = false
  var hasLoadedOnce = false
  /// 返回本页时推迟到 viewDidAppear 再做的视觉刷新。
  var pendingAppearanceRefresh = false
  var followedForumsUid = ""
  var followedForumsTask: Task<Void, Never>?
  var followedForumsGeneration = 0
  var pendingFollowedForumsRefresh = false
  var pendingFollowedForumsForceRefresh = false
  var pendingFollowedForumsUserRefresh = false
  var loadedDay = ""
  var dataSource: UICollectionViewDiffableDataSource<String, String>?
  var sortModeTouched = false
  var sortSaveTask: Task<Void, Never>?
  var lastAppliedLoginState: Bool?

  struct RecentForum {
    var forumName = ""
    var forumId = ""
    var avatar = ""
  }

  var isLoggedIn: Bool { TiebaUserAPI.isLoggedIn }
  /// 登录态广播订阅句柄。
  var sessionObserver: TiebaPreferenceObservation?
  /// 偏好广播订阅。
  var prefToken: TiebaPreferenceObservation?
  /// 应用内字号偏好订阅。
  var typographyToken: TiebaPreferenceObservation?
  var lastTypographyGeneration: UInt64 = 0

  /// 是否展示最近访问快捷栏：已登录 + 偏好开启 + 有真实最近访问数据。
  var showsRecentBar: Bool {
    isLoggedIn
      && TiebaPreferenceSnapshot.bool("homePageShowHistoryForum", default: true)
      && recentForums.isEmpty == false
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.largeTitleDisplayMode = .never
    TiebaVisitHistoryStore.prewarmFavoriteImages()
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    view.tintColor = TiebaChromeTheme.current.tint
    sortMode = .level
    loadSortModeAsync()
    // 保留单/双列偏好读取（设置页不破坏）；新连续列表始终单列，
    // 偏好值与设置项仍然可读可写，不再让双列网格破坏连续阅读。
    isSingleColumn = TiebaPreferenceSnapshot.bool("forumListSingle", default: true)
    buildList()
    for name in [UIApplication.didBecomeActiveNotification, UIApplication.significantTimeChangeNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(checkSignDay), name: name, object: nil)
    }
    signObserver = TiebaSignService.shared.addProgressObserver { [weak self] in
      self?.applySignButton()
    }
    TiebaSignService.shared.onFinished = { [weak self] in
      guard let self, self.followedForumsUid == TiebaUserAPI.uid,
        self.accountGeneration == TiebaSignService.shared.accountGeneration else { return }
      self.applySignButton()
      if TiebaSignService.shared.progressItems.isEmpty {
        // 核对重试范围后，目标也可能已经取消关注，需同步列表成员。
        self.loadFollowedForums()
        return
      }
      if let list = TiebaFollowedForums.currentSnapshot() {
        let signed = Set(list.filter(\.isSign).map(\.forumId))
        self.failedSingles.subtract(signed)
        for index in self.forums.indices where signed.contains(self.forums[index].forumId) {
          self.forums[index].isSign = true
        }
        self.loadedDay = TiebaFollowedForums.today()
        self.applyList()
      } else {
        self.loadFollowedForums(force: true)
      }
    }
    let sessionToken = NotificationCenter.default.addObserver(
      forName: TiebaSession.didChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        TiebaUserAPI.refreshLoginSnapshot()
        self.resetAccountIfNeeded()
        self.hasLoadedOnce = false
        self.applyLoginState(animated: true)
        self.loadFollowedForums(force: true)
        self.loadRecentForums()
        self.applySignButton()
      }
    }
    sessionObserver = TiebaPreferenceObservation(observer: sessionToken)
    prefToken = TiebaPreferenceChange.observe(
      keys: ["forumListSingle", "homePageShowHistoryForum", TiebaListAppearance.key]
    ) { [weak self] in
      guard let self else { return }
      self.isSingleColumn = TiebaPreferenceSnapshot.bool("forumListSingle", default: true)
      self.applyAppearance()
      self.loadRecentForums()
    }
    lastTypographyGeneration = TiebaTypography.generation
    typographyToken = TiebaPreferenceChange.observe(keys: [
      TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey, TiebaTypography.followsBodyKey,
    ]) { [weak self] in
      guard let self else { return }
      let generation = TiebaTypography.generation
      guard generation != self.lastTypographyGeneration else { return }
      self.lastTypographyGeneration = generation
      self.invalidateAppliedForumsCache()
      self.welcomeView.refreshTheme()
      self.applyAppearance()
      self.collectionView.collectionViewLayout.invalidateLayout()
    }
    applyLoginState()
    topBarTraitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitAccessibilityContrast.self,
      UITraitUserInterfaceStyle.self,
    ]) {
      (controller: TiebaHomeViewController, _: UITraitCollection) in
      TiebaTypography.invalidateForSystemContentSizeCategoryChange()
      controller.invalidateAppliedForumsCache()
      controller.applyAppearance()
      controller.collectionView.collectionViewLayout.invalidateLayout()
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    TiebaUserAPI.refreshLoginSnapshot()
    resetAccountIfNeeded()
    isSingleColumn = TiebaPreferenceSnapshot.bool("forumListSingle", default: true)
    updateLayoutMetrics()
    guard hasLoadedOnce else {
      applyAppearanceRefresh()
      return
    }
    pendingAppearanceRefresh = true
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard pendingAppearanceRefresh else { return }
    pendingAppearanceRefresh = false
    applyAppearanceRefresh()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    // 底部安全区（Home Indicator）变化（旋转/分屏）时重算列表底部内白。
    view.setNeedsLayout()
  }

  /// 出现后的视觉重设（列表重载 / 登录态 / 签到按钮）：只在转场落定后调用。
  @objc private func checkSignDay() {
    guard viewIfLoaded?.window != nil, isLoggedIn, loadedDay != TiebaFollowedForums.today() else { return }
    applyAppearanceRefresh()
  }

  private func applyAppearanceRefresh() {
    applyLoginState()
    let dayChanged = TiebaFollowedForums.today() != loadedDay
    if dayChanged {
      TiebaSignService.shared.syncAccount()
      failedSingles.removeAll()
      failedBatch.removeAll()
      batchSuccess.removeAll()
      for index in forums.indices { forums[index].isSign = false }
      if !forums.isEmpty { applyList() }
    }
    loadFollowedForums(force: dayChanged)
    loadRecentForums()
    applySignButton()
  }
}
