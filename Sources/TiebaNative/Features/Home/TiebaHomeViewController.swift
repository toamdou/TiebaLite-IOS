// 「关注」tab 根屏（重构版）：
// 自绘单层顶部（页面标题「关注」+ 轻量搜索入口），系统导航栏整条隐藏；
// 页面内容依次为「我的关注」上下文区（真实吧数 / 签到状态 / 唯一品牌主按钮一键签到）、
// 最近访问横向快捷栏、列表标题行（排序入口）与连续关注吧行。
// 空/未登录/错误/加载都做成列表项（下拉刷新始终可达），并配独立骨架。
// 数据：TiebaFollowedForums（forumGuide）+ 统一 SQLite 的 visit_history；
// 签到走 TiebaSignService（原生批量 msign）。
import SQLite3
import UIKit

final class TiebaHomeViewController: UIViewController, TiebaTabReselectable, TiebaNativeScreen {
  enum SortMode: String {
    case level
    case name
  }

  /// 排序偏好：page-private 键落盘，重启保持。
  static let sortKey = "@tiebalite:native_home_sort_mode_v1"

  // MARK: - 自绘顶部（系统栏隐藏）

  var screenTitle: String? { "" }
  var screenPrefersNavigationBarHidden: Bool { true }

  let headerContainer = UIView()
  let headerRow = UIView()
  let headerTitleLabel = UILabel()
  let headerSearchButton = UIButton(type: .system)
  let headerHairline = UIView()
  var headerColumnGuide = UILayoutGuide()
  var topBarTraitRegistration: UITraitChangeRegistration?

  // MARK: - 列表

  let layout = UICollectionViewFlowLayout()
  lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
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

  var forums: [TiebaForumInfo] = []
  var displayedForums: [TiebaForumInfo] = []
  var displayedForumsByID: [String: TiebaForumInfo] = [:]
  /// 排序结果缓存：源列表内容/顺序与排序档都未变时直接复用。
  var sortedForumsCache: (source: [TiebaForumInfo], mode: SortMode, result: [TiebaForumInfo])?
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
    TiebaVisitHistoryStore.prewarmFavoriteImages()
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    sortMode = .level
    loadSortModeAsync()
    // 保留单/双列偏好读取（设置页不破坏）；新连续列表始终单列，
    // 偏好值与设置项仍然可读可写，不再让双列网格破坏连续阅读。
    isSingleColumn = TiebaPreferenceSnapshot.bool("forumListSingle", default: true)
    buildHeader()
    buildList()
    updateHeaderTypography()
    TiebaSignService.shared.onStateChange = { [weak self] in
      self?.applySignButton()
    }
    TiebaSignService.shared.onFinished = { [weak self] in
      guard let self else { return }
      self.applySignButton()
      if let list = TiebaFollowedForums.currentSnapshot() {
        self.forums = list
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
      self.updateHeaderTypography()
      self.applyAppearance()
    }
    applyLoginState()
    topBarTraitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitAccessibilityContrast.self,
      UITraitUserInterfaceStyle.self,
    ]) {
      (controller: TiebaHomeViewController, _: UITraitCollection) in
      controller.updateHeaderTypography()
      TiebaTypography.invalidateForSystemContentSizeCategoryChange()
      controller.invalidateAppliedForumsCache()
      controller.applyAppearance()
      controller.collectionView.collectionViewLayout.invalidateLayout()
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    TiebaUserAPI.refreshLoginSnapshot()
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
  private func applyAppearanceRefresh() {
    applyLoginState()
    let dayChanged = TiebaFollowedForums.today() != loadedDay
    loadFollowedForums(force: dayChanged)
    loadRecentForums()
    applySignButton()
  }
}
