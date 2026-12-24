// 动效接线：签到成功只给顶栏签到按钮柔光（C3 起该按钮在系统栏里，柔光落在
// 已离屏的旧按钮实例上、实际只剩触觉）+ 触觉（D2-6 已删 3 秒彩带/头像飞行体）；
// 加载/空/错态一律走 TiebaStateContentView，转圈是系统 UIActivityIndicatorView；
// 2026-10-05（报告 32 §1.1）：状态不再用「藏列表 + 显示 stateView」两套视图轮流占位，
//   改成列表里的一个 item（TiebaHomeStateCell 承载），列表始终可见 ⇒ 空/错态下也能下拉刷新。
//
// 「关注」tab 根屏（旧实现）：C3 恢复**系统原生可见导航栏**，
// 顶栏 = 左头像（bar item 的 customView）+ 居中标题「关注」+ 右侧「一键签到 / 排序」
// 两个系统 item + 原生 UISearchController（搜索框随滚动收起）；关注吧列表全屏穿透，
// 内容从栏下滚过，顶部让位只由安全区一个口径决定。
// 数据：TiebaFollowedForums（forumGuide）+ 统一 SQLite 的 visit_history；
// 签到走 TiebaSignService（原生批量 msign）。
import SQLite3
import UIKit

final class TiebaHomeViewController: UIViewController, TiebaTabReselectable, TiebaNativeScreen {
  enum SortMode: String {
    case level
    case name
  }

  /// 排序偏好：共享偏好只读，页面自持一份（旧实现侧 forumSortMode 的写入方
  /// 旧实现已删，本键只剩本页消费）；page-private 键落盘，重启保持。
  static let sortKey = "@tiebalite:native_home_sort_mode_v1"

  // MARK: - 原生导航栏（C3）

  /// 根屏恢复系统可见导航栏后，标题 / 左头像 / 右「一键签到 · 排序」/ 搜索全部
  /// 交给宿主 navigationItem（子 VC 的 navigationItem 会被导航控制器忽略，必须由
  /// 宿主落地，见 TiebaRouteHostViewController.syncNativeScreenChrome）：
  /// 左头像复用 avatarControl 作 customView，右两项是系统 UIBarButtonItem（模板图），
  /// 搜索是原生 UISearchController。自绘浮动玻璃行不再安装（见 buildTopBar 注释）。
  lazy var avatarBarItem: UIBarButtonItem = {
    configureAvatarControl()
    return UIBarButtonItem(customView: avatarControl)
  }()
  lazy var signBarItem = UIBarButtonItem(
    image: UIImage(systemName: "checkmark.seal"),
    style: .plain,
    target: self,
    action: #selector(handleSignTap)
  )
  lazy var sortBarItem = UIBarButtonItem(
    image: UIImage(systemName: "arrow.up.arrow.down"),
    style: .plain,
    target: self,
    action: #selector(handleSortTap)
  )
  /// 原生搜索：宿主把它落到 navigationItem.searchController（页面自持一份便于复用）。
  lazy var searchController: UISearchController = {
    let controller = UISearchController(searchResultsController: nil)
    controller.searchBar.placeholder = "搜吧、搜贴、搜人"
    controller.searchBar.searchTextField.accessibilityLabel = "搜索贴子、贴吧和用户"
    controller.searchBar.searchTextField.accessibilityHint = "输入关键词后搜索"
    controller.searchBar.delegate = self
    // 本页搜索是「提交后压搜索页」：不就地展示结果，因此不要背景遮罩。
    controller.obscuresBackgroundDuringPresentation = false
    return controller
  }()
  var didConfigureAvatarControl = false

  // TiebaNativeScreen：标题 / 左头像 / 右签到·排序 / 原生搜索。
  var screenTitle: String? { "关注" }
  var screenLeftBarItems: [UIBarButtonItem]? { [avatarBarItem] }
  var screenRightBarItems: [UIBarButtonItem]? { [signBarItem, sortBarItem] }
  var screenSearchController: UISearchController? { searchController }
  // 用户反馈「关注页顶栏搜索栏不见了」：搜索栏是本页的主入口，不随滚动收起
  //（大标题可以收，但 searchBar 常驻，否则上滑一次就再也找不到）。
  var screenHidesSearchBarWhenScrolling: Bool { false }
  // iOS 27 大标题：首页是 tab 根屏，进屏展开「关注」大标题、上滑收成小标题；
  // 头像/签到/排序/搜索仍是系统栏件，列表首行让位仍由系统安全区统一负责（见 +Layout）。
  var screenPrefersLargeTitle: Bool { true }

  // 顶栏
  let avatarControl = UIControl()
  let avatarView = TiebaForumAvatarView(size: 38)
  let signedOutAvatarGlyph = UIImageView()
  /// 签到 / 排序的玻璃按钮实例：**已不加入视图树**（交互面换成系统 bar item），
  /// 仅保留作签到柔光的落点与回退参照。
  let signButton = UIButton(type: .system)
  let sortButton = UIButton(type: .system)
  var topBarTraitRegistration: UITraitChangeRegistration?
  // 最近访问：收编为列表第一个 section header（不再固定钉在顶栏下方）
  weak var historyHeaderView: TiebaHomeHistoryHeaderView?
  // 列表
  let layout = UICollectionViewFlowLayout()
  lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
  let stateView = TiebaStateContentView()
  let welcomeView = TiebaHomeWelcomeView()
  /// 空/加载/错误/未登录都做成**列表里的一项**（报告 31 §一-1）：列表因此始终可见，
  /// 下拉刷新、滚动回弹、键盘 inset 与有内容时共用同一条管线，不再靠隐藏列表切换。
  static let stateItemID = "__tieba_home_state__"
  var activeState: TiebaState?
  let refreshControl = UIRefreshControl()

  var forums: [TiebaForumInfo] = []
  var displayedForums: [TiebaForumInfo] = []
  /// 上次上屏的每行内容指纹（按 forumId）：同 ID 更新时只 reload 真正变化的行。
  var lastAppliedForumSignatures: [String: String] = [:]
  var recentForums: [RecentForum] = []
  /// 最近访问异步读取任务（U3-1）：新读取取消旧读取，结果只回填最后一次。
  var recentForumsTask: Task<Void, Never>?
  var historyExpanded = true
  var sortMode: SortMode = .level  // 放宽：拆分后 TiebaHomeViewController+Part.swift 也要读写它（35 号 §4 纪律：只放宽被跨文件引用的那一处）
  var isSingleColumn = true
  var isLoading = false
  var isUserRefresh = false
  var hasLoadedOnce = false
  /// 返回本页时推迟到 viewDidAppear 再做的视觉刷新（转场期间不动可见内容，见 viewWillAppear）。
  var pendingAppearanceRefresh = false
  /// 关注列表请求归属（审计 B8：切号残留）：uid 变了 ⇒ 旧账号的在途请求立即作废，
  /// 响应落地前再校验账号，旧账号列表不能覆写新账号的屏。
  /// 同一 uid 的在途请求仍只保留一次（沿用原 `guard !isLoading` 的语义）。
  var followedForumsUid = ""
  var followedForumsTask: Task<Void, Never>?
  /// 关注列表请求代际：切号 A→B→A 时旧 A 任务的 defer/回包不得清掉新 A 任务状态。
  var followedForumsGeneration = 0
  /// 首屏在飞期间收到的刷新/重按请求：合并为一次补拉（force = 用户主动刷新跳过缓存）。
  var pendingFollowedForumsRefresh = false
  var pendingFollowedForumsForceRefresh = false
  var pendingFollowedForumsUserRefresh = false
  /// 上次成功拉列表所属的签到自然日：跨天后即使本页一直活着也要重拉（见
  /// TiebaFollowedForums.today —— 勾号与"全部已签到"都按天失效）。
  var loadedDay = ""
  var entranceDone = false
  var entrancePending = false
  /// 首个布局趟的清标志已排程（入场批次边界，见 willDisplay）。
  var entranceClearScheduled = false
  var dataSource: UICollectionViewDiffableDataSource<String, String>?
  /// 上一拍是否在签到中：只抓「进行中 → 结束」这一拍撒彩带。
  var wasSigning = false
  /// 本次签到是否已经庆祝过（取消/重试的重复回调在这里去重）。
  var didCelebrateSign = false
  /// 顶栏签到柔光视图（单实例复用，连续成功不叠层）。
  var signGlowView: UIView?
  /// 账号头像信息异步缓存（避免主线程解析账号档案 KV JSON）。
  var cachedAccountAvatar: (uid: String, portrait: String, initials: String)?
  var accountAvatarTask: Task<Void, Never>?
  /// 排序偏好异步读盘完成前用户是否已手动切换过。
  var sortModeTouched = false
  /// 排序偏好写盘串行链：连续切换排序时后一版必须等前一版落盘，避免后台任务
  /// 乱序执行把旧排序值盖回最新值。
  var sortSaveTask: Task<Void, Never>?
  /// C4（报告 37）：栏的"额外高度" = **分数 × 内容高度**，不是 isHidden 两态开关。
  /// 载体 = 本仓既有的 TiebaApparentHeight（视觉高度/布局高度解耦，与 TiebaFeedRowView 的
  /// 折叠同一条约定）：布局高度恒等于最近访问区的内容高度，视觉高度由 0..1 的分数派生；
  /// 动画期间药丸行**按完整高度摆好**、超出部分由滚动视图裁掉（内容不重排）。
  var lastAppliedLoginState: Bool?
  /// 「最近访问」section header 高度（内部可跨文件读，flow layout 代理在 +Part 里）。
  /// 展开 = 标题行 + 药丸行 + 间隙；收起只剩标题行。默认字号下与旧值
  ///（28 / 62pt）逐像素一致；AX 大字号下按 13pt 行高的实际放大值算高，
  /// 否则「最近访问」标题与吧胶囊会被 28/30pt 的死高度裁掉半截。
  /// 未登录 / 偏好关闭 / 没有最近访问 ⇒ 0（header 整个不出现）。
  var historyHeaderHeight: CGFloat {
    guard isLoggedIn,
      TiebaPreferenceSnapshot.bool("homePageShowHistoryForum", default: true),
      recentForums.isEmpty == false
    else { return 0 }
    return TiebaHomeHistoryHeaderView.height(expanded: historyExpanded)
  }

  struct RecentForum {
    var forumName = ""
    var forumId = ""
    var avatar = ""
  }

  var isLoggedIn: Bool { TiebaUserAPI.isLoggedIn }
  /// 登录态广播订阅句柄（TiebaPreferenceObservation：持有即订阅、释放即注销，
  /// 不再手写 removeObserver，见 Core/TiebaPreferenceChange.swift）。
  var sessionObserver: TiebaPreferenceObservation?
  /// 偏好广播订阅（设置页改在屏键即时生效，见 viewDidLoad；RAII 同上）。
  var prefToken: TiebaPreferenceObservation?
  /// 应用内字号偏好订阅：界面字号变化时重刷行/页头字体（系统 Dynamic Type 走 trait）。
  var typographyToken: TiebaPreferenceObservation?
  /// 上次刷新字体时的字号世代，避免同一世代的连续广播重复整表配置。
  var lastTypographyGeneration: UInt64 = 0

  override func viewDidLoad() {
    super.viewDidLoad()
    // 页面底统一 TiebaListAppearance.pageBackground：扁平档 = systemBackground
    // 白色信息流，卡片档 = 分组灰底衬同色卡（全仓页面底色唯一口径）。
    view.backgroundColor = TiebaListAppearance.pageBackground
    sortMode = .level
    loadSortModeAsync()
    isSingleColumn = TiebaPreferenceSnapshot.bool("forumListSingle", default: true)
    buildTopBar()
    buildList()
    TiebaSignService.shared.onStateChange = { [weak self] in
      guard let self else { return }
      self.applySignButton()
      self.handleSignStateChange()
    }
    TiebaSignService.shared.onFinished = { [weak self] in
      guard let self else { return }
      // 签到结果已经写进 store 的内存列表（TiebaSignService 末尾的 markSigned）：
      // 就地换一份，**别再 invalidate + force 全量重拉** —— 那是一次签到最多 20 个
      // forumGuide 请求 + 一次整表重编码，而勾号本来就是本地已知的。等级/经验这类
      // 服务端增量，交给下一次下拉刷新或内存 TTL 到期后的自然刷新。
      if let list = TiebaFollowedForums.currentSnapshot() {
        self.forums = list
        self.loadedDay = TiebaFollowedForums.today()
        self.applyList()
      } else {
        self.loadFollowedForums(force: true)
      }
    }
    // 登录/登出会清关注吧缓存（TiebaSession.activate/logout → invalidate）：本页必须
    // 跟着重拉。否则登录完成时本页还停在"未登录"的空态，要先去别的 tab 转一圈才出列表
    //（用户实证：登录后切到「关注」还是空白）。
    let sessionToken = NotificationCenter.default.addObserver(
      forName: TiebaSession.didChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      // queue: .main 保证主线程投递；Swift 6 下显式声明主 actor 隔离，避免非隔离
      // 闭包直接碰 MainActor 状态（同步执行，不引入 Task 跳转的乱序风险）。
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
    // 设置页改这两个键时本页可能就在屏/在栈里：订阅广播即时生效（列表列数、
    // 历史吧行不等到下次 viewWillAppear）。
    prefToken = TiebaPreferenceChange.observe(
      keys: ["forumListSingle", "homePageShowHistoryForum", TiebaListAppearance.key]
    ) { [weak self] in
      // 这个闭包本身就在主 actor 隔离域里（非 Sendable 闭包继承外层隔离），
      // broadcast 又是 queue: .main 投递的，所以不需要 assumeIsolated 断言。
      guard let self else { return }
      self.isSingleColumn = TiebaPreferenceSnapshot.bool("forumListSingle", default: true)
      // 外观档（设置 → 个性化 → 设计风格）切换：底色 / 外边距 / 行距 / 行底发际线
      // 一起换，换档不做跨档动画（直接整表重配，见 48 号 §3.3）。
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
      // 字号变了：行字体/行高与页头高度都要按新字号重建（复用 cell 的字体在 configure 里刷新）。
      self.lastAppliedForumSignatures = [:]
      self.welcomeView.refreshTheme()
      self.updateTopBarTypography()
      self.refreshHistoryHeader()
      self.applyAppearance()
    }
    applyLoginState()
    topBarTraitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitAccessibilityContrast.self,
    ]) {
      (controller: TiebaHomeViewController, _: UITraitCollection) in
      controller.updateTopBarTypography()
      TiebaTypography.invalidateForSystemContentSizeCategoryChange()
      controller.updateHistoryMetricsForContentSize()
      // AX 字号会强制单列：外边距/行距/列宽需一起重算（applyAppearance 内含 updateLayoutMetrics）。
      controller.lastAppliedForumSignatures = [:]
      controller.applyAppearance()
      controller.collectionView.collectionViewLayout.invalidateLayout()
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    TiebaUserAPI.refreshLoginSnapshot()
    // 每次出现现读偏好（设置页可能刚改过）与登录态。
    isSingleColumn = TiebaPreferenceSnapshot.bool("forumListSingle", default: true)
    updateLayoutMetrics()
    // 返回闪（用户反馈「反向退出时页面会闪一下」）：pop/dismiss 转场进行中**不动可见
    // 内容**。首屏还没有列表时立刻刷新（否则进屏是空的）；已有列表时把重载/换色/签到态
    // 整体推迟到 viewDidAppear —— 转场期间背景与层级保持不动（任务 P0② 的统一原则）。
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

  /// 出现后的视觉重设（列表重载 / 登录态 / 签到按钮）：只在转场落定后调用，
  /// 避免转场帧里整表重刷或顶栏换色造成闪屏。
  private func applyAppearanceRefresh() {
    applyLoginState()
    // 跨天（昨天挂后台、今天回来）：强制重拉，别让昨天的勾号活到今天。
    let dayChanged = TiebaFollowedForums.today() != loadedDay
    loadFollowedForums(force: dayChanged)
    loadRecentForums()
    applySignButton()
  }
}
