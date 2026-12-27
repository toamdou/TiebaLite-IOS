// 用户主页：资料主卡（TiebaUserProfileHeaderView）+ 吸顶 chrome（紧凑身份栏 +
// 页内下划线分段）+ 连续内容流（TiebaKindListContentView）；关注、拉黑、UID 复制、
// 主页分享、资料详情 sheet、吧内名片、粉丝关注列表全原生。
//
// 数据 TiebaProfileAPI；行渲染 TiebaKindListContentView（feed 行复用
// TiebaFeedRowView/TiebaRowMetrics，吧行用 TiebaSimpleRows 的 user 变体）。
import UIKit

final class TiebaUserProfileViewController: UIViewController, TiebaNativeScreen {
  var screenTitle: String? { detail?.displayName }
  var screenRightBarItems: [UIBarButtonItem]? { moreBarItems() }

  let uid: String
  let list = TiebaKindListContentView()
  /// 首屏资料骨架（资料主卡 + 分段 + 内容行，与真实页同几何）。
  let skeletonView = TiebaUserProfileSkeletonView()
  /// 两段式吸顶：自然分段到顶后出现的紧凑身份栏 + 下划线分段。
  let stickyChrome = TiebaUserProfileStickyChromeView()

  var detail: TiebaProfileDetail?
  var isFollowing = false
  var isBlocked = false
  var isOwn = false
  lazy var editProfileItem = UIBarButtonItem(
    title: "编辑", primaryAction: UIAction { [weak self] _ in
      guard let self, self.isOwn, TiebaUserAPI.isLoggedIn,
        self.detail?.uid == TiebaBackgroundSnapshot.shared.uid else { return }
      TiebaNavigator.shared.navigate(.editProfile)
    })
  var activeTab: String
  enum ProfileRowItem {
    case post(TiebaTypedFeedItem)
    case forum(TiebaProfileForum)
  }
  var rows: [TiebaTypedKindRow] = []
  var page = 1
  var hasMore = false
  var isLoading = false
  var isLoadingMore = false
  /// 翻页数据到位后等列表真正 land 再收 footer（避免 spinner 先消失、行后到）。
  var loadMoreAwaitingLand = false
  var isUserRefresh = false
  var loadSeq = 0
  /// 首屏/资料刷新代际：取消后旧任务不得再清状态或让位覆盖新加载态。
  var reloadSeq = 0
  var likeGeneration: [String: Int] = [:]
  var likeTasks: [String: Task<Void, Never>] = [:]
  /// 当前 rows/rowItems 所属 tab：切 tab 失败时用于判断能否保留旧内容。
  var rowsTab = ""
  /// 列表首屏/切 tab 加载态：仅成功响应后 listLoaded = true，空态只在成功后显示。
  var listLoading = false
  var listLoaded = false
  var listLoadFailed = false
  var pendingReload = false
  /// 行页发布（页键守卫 + 整页后台测量都收敛在 driver）。
  lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "user-\(uid)")
  /// Dynamic Type 登记：字号档变化时清缓存并重推列表/页头高度。
  var contentSizeRegistration: UITraitChangeRegistration?
  var expandedKeys: Set<String> = []
  var likeMirror: [String: Bool] = [:]
  /// 头像补齐后的合并重推任务（见 scheduleAvatarRepublish）。
  var avatarRepublishWork: DispatchWorkItem?
  /// 当前合并窗口要回填的目标（同 tab 内 reload/翻页换 loadSeq 时更新而非丢弃）。
  var avatarRepublishSeq = 0
  var avatarRepublishTab = ""
  /// F-F：带吧上下文的入口（收到的赞等）进来时可选项展示该用户「在本吧等级」。
  var forumContext: TiebaForumLevelContext?
  var forumCard: TiebaUserCardAPI.ForumUserCard?
  var forumCardRequested = false
  /// 上次出现时的登录态/账号：从登录页（上推表单）返回后无 viewWillAppear，
  /// 靠会话广播补拉资料（关注态/页头动作/列表随账号变化）。
  var lastObservedLoggedIn: Bool?
  var lastObservedUid: String?
  var sessionObserver: TiebaPreferenceObservation?
  /// 显示偏好订阅（字号/隐藏媒体/外观档等）：行输入与页头即时跟随设置变化。
  var preferenceObservation: TiebaPreferenceObservation?
  /// 隐藏功能开关订阅：旧版 userpost 切换后重拉当前列表。
  var hiddenFeatureObservation: TiebaPreferenceObservation?
  /// 首屏/资料刷新任务：离屏/出栈时取消，避免旧请求持有页面继续跑。
  var reloadTask: Task<Void, Never>?
  /// 切 tab / 翻页的列表任务：同上取消。
  var listLoadTask: Task<Void, Never>?
  /// 关注 / 拉黑请求：同一时间只允许一个在途，离屏时取消。
  var followTask: Task<Void, Never>?
  var blockTask: Task<Void, Never>?
  /// 吧内名片（详情 sheet 入口）请求：离屏/出栈取消，避免网络挂着旧页面。
  var forumCardTask: Task<Void, Never>?

  /// 右上角单一「更多」菜单的缓存 item / 签名（状态变化才重建，避免栏按钮反复翻转）。
  var cachedMoreBarItem: UIBarButtonItem?
  var cachedMoreMenuSignature = ""

  /// 吸顶阈值缓存（按列表宽 + 页头高 + 分段高）。
  struct StickyGeometry {
    let width: CGFloat
    let threshold: CGFloat
  }
  var stickyGeometry: StickyGeometry?

  /// 行源数据（与 rows 同序，用于点击定位；吧 tab 为 nil 占位）。
  var rowItems: [ProfileRowItem] = []

  static let tabs: [(label: String, value: String)] = [
    ("贴子", "threads"), ("回复", "replies"), ("关注的吧", "forums"),
  ]

  /// 页面级栅格：内容列只保留**一层** 16pt 内缩（列表 horizontalInset 归零，
  /// 16pt 由行内 paddingH 统一产出，页头/骨架沿同一栅格，不再叠成 20/22pt）。
  enum Metrics {
    /// 资料卡上方留白 = 8 + 4 = 12（Space 令牌组合）。
    static let headerTopGap: CGFloat = TiebaDesignSystem.Space.s + TiebaDesignSystem.Space.xs
    /// 内容列左右内缩：全页唯一一层。
    static let contentInsetH: CGFloat = TiebaDesignSystem.Space.m
  }

  init(uid: String, tab: String) {
    self.uid = uid
    self.activeTab = ["threads", "replies", "forums"].contains(tab) ? tab : "threads"
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaListAppearance.pageBackground
    applyPalette()
    forumContext = TiebaUserCardBridge.consumeProfileContext(matching: uid)
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    list.onScroll = { [weak self] scrollView in self?.handleListScroll(scrollView) }
    list.isHidden = true
    skeletonView.isHidden = true
    registerBlockedState()
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaUserProfileViewController, _: UITraitCollection) in
      controller.contentSizeDidChange()
    }
    for subview in [list, skeletonView, stickyChrome] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    NSLayoutConstraint.activate([
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: view.topAnchor),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      skeletonView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      skeletonView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      skeletonView.topAnchor.constraint(equalTo: view.topAnchor),
      skeletonView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stickyChrome.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stickyChrome.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stickyChrome.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
    ])
    stickyChrome.onTapIdentity = { [weak self] in
      self?.scrollToTopFromSticky()
    }
    stickyChrome.onTabSelected = { [weak self] value in
      self?.switchTab(value)
    }
    lastObservedLoggedIn = !TiebaBackgroundSnapshot.shared.bduss.isEmpty
    lastObservedUid = TiebaBackgroundSnapshot.shared.uid
    let sessionToken = NotificationCenter.default.addObserver(
      forName: TiebaSession.didChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        let loggedIn = !TiebaBackgroundSnapshot.shared.bduss.isEmpty
        let uid = TiebaBackgroundSnapshot.shared.uid
        guard loggedIn != self.lastObservedLoggedIn || uid != self.lastObservedUid else {
          return
        }
        self.clearProfilePresentation()
        self.registerBlockedState()
        if self.presentedViewController is TiebaUserProfileDetailsViewController {
          self.dismiss(animated: false)
        }
        // 不在屏上时不更新记录，等 viewWillAppear 再补拉（避免白拉）。
        guard self.viewIfLoaded?.window != nil else { return }
        self.lastObservedLoggedIn = loggedIn
        self.lastObservedUid = uid
        self.reload()
      }
    }
    sessionObserver = TiebaPreferenceObservation(observer: sessionToken)
    preferenceObservation = TiebaPreferenceChange.observe(keys: [
      "hideMedia", "imageLoadType", "showIpLocation", "imageGridLayout", "showBothUsername", "timestampStyle",
      TiebaListAppearance.key,
      TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey, TiebaTypography.followsBodyKey,
    ]) { [weak self] in
      guard let self, self.isViewLoaded else { return }
      self.applyPalette()
      self.refreshHeaderForAppearanceChange()
      self.syncHeader()
      self.publish(fresh: false)
    }
    hiddenFeatureObservation = TiebaPreferenceChange.observe(
      keys: [TiebaHiddenFeature.legacyUserPostPreferenceKey]
    ) { [weak self] in
      guard let self, self.isViewLoaded else { return }
      // 开关变化会增删他人主页的「回复」分段：当前正停在回复段且被关闭时，
      // 先回落贴子再同步页头（reload 内也会再次兜底），其余只重拉当前动态。
      if !self.isOwn, !TiebaHiddenFeature.legacyUserPostEnabled, self.activeTab == "replies" {
        self.activeTab = "threads"
      }
      self.syncHeader()
      guard self.activeTab != "forums" else { return }
      self.reload()
    }
    reload()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    // 本地屏蔽表可能已在资料卡/屏蔽设置里被改动：回来时重新对齐页头拉黑态。
    let wasBlocked = isBlocked
    registerBlockedState()
    if wasBlocked != isBlocked { reload() }
    let loggedIn = !TiebaBackgroundSnapshot.shared.bduss.isEmpty
    let uid = TiebaBackgroundSnapshot.shared.uid
    if let last = lastObservedLoggedIn,
      last != loggedIn || lastObservedUid != uid
    {
      clearProfilePresentation()
      reload()
    }
    lastObservedLoggedIn = loggedIn
    lastObservedUid = uid
    applyPalette()
    updateStickyGeometry()
    syncStickyVisibility(animated: false)
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed
    else { return }
    cancelInFlightWork()
  }

  isolated deinit {
    reloadTask?.cancel()
    listLoadTask?.cancel()
    followTask?.cancel()
    blockTask?.cancel()
    forumCardTask?.cancel()
    avatarRepublishWork?.cancel()
    for task in likeTasks.values { task.cancel() }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyInsets()
    // 行宽契约 = 列表宽 − 2×horizontalInset（列表内缩恒 0，宽度直接用 list 宽）。
    driver.updateWidth(list.bounds.width - list.horizontalInset * 2)
    updateStickyGeometry()
    syncStickyVisibility(animated: false)
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyInsets()
    updateStickyGeometry()
  }

  // MARK: - 状态

  func clearProfilePresentation() {
    cancelInFlightWork()
    detail = nil
    forumCard = nil
    forumCardRequested = false
    isFollowing = false
    isOwn = false
    rows = []
    rowItems = []
    rowsTab = ""
    listLoaded = false
    hasMore = false
    likeMirror.removeAll()
    expandedKeys.removeAll()
    list.isHidden = true
    stickyChrome.configure(name: "", portrait: "", tabs: [], selectedValue: "")
    syncHeader()
    driver.publishTypedRows(fresh: true) { [] }
  }

  enum State {
    case loading
    case error(String)
  }

  func showState(_ state: State) {
    switch state {
    case .loading:
      skeletonView.showLoading(tab: activeTab)
      skeletonView.isHidden = false
    case .error(let message):
      skeletonView.showLoadError(message) { [weak self] in self?.reload() }
      skeletonView.isHidden = false
    }
    list.isHidden = true
    stickyChrome.setVisible(false, animated: false)
  }

  /// 拉黑本页用户后网络层会把作者内容过滤掉：本地屏蔽表里有它即提示（不猜服务端）。
  func registerBlockedState() {
    isBlocked = TiebaBlockStore.users().contains { $0.uid == uid }
  }

}
