// 动效接线：签到成功只给顶栏签到按钮柔光（C3 起该按钮在系统栏里，柔光落在
// 已离屏的旧按钮实例上、实际只剩触觉）+ 触觉（D2-6 已删 3 秒彩带/头像飞行体）；
// 加载/空/错态一律走 TiebaStateContentView，转圈是系统 UIActivityIndicatorView；
// 2026-10-05（报告 32 §1.1）：状态不再用「藏列表 + 显示 stateView」两套视图轮流占位，
//   改成列表里的一个 item（TiebaHomeStateCell 承载），列表始终可见 ⇒ 空/错态下也能下拉刷新。
//
// 「关注」tab 根屏（原 src/app/(tabs)/index.tsx）：C3 恢复**系统原生可见导航栏**，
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

  /// 排序偏好：共享偏好只读，页面自持一份（JS 侧 forumSortMode 的写入方
  /// index.tsx 已删，本键只剩本页消费）；page-private 键落盘，重启保持。
  static let sortKey = "@tiebalite:native_home_sort_mode_v1"

  // MARK: - 原生导航栏（C3）

  /// 根屏恢复系统可见导航栏后，标题 / 左头像 / 右「一键签到 · 排序」/ 搜索全部
  /// 交给宿主 navigationItem（子 VC 的 navigationItem 会被导航控制器忽略，必须由
  /// 宿主落地，见 TiebaRouteHostViewController.syncNativeScreenChrome）：
  /// 左头像复用 avatarControl 作 customView，右两项是系统 UIBarButtonItem（模板图），
  /// 搜索是原生 UISearchController。自绘浮动玻璃行不再安装（见 buildTopBar 注释）。
  private lazy var avatarBarItem: UIBarButtonItem = {
    configureAvatarControl()
    return UIBarButtonItem(customView: avatarControl)
  }()
  private lazy var signBarItem = UIBarButtonItem(
    image: UIImage(systemName: "checkmark.seal"),
    style: .plain,
    target: self,
    action: #selector(handleSignTap)
  )
  private lazy var sortBarItem = UIBarButtonItem(
    image: UIImage(systemName: "arrow.up.arrow.down"),
    style: .plain,
    target: self,
    action: #selector(handleSortTap)
  )
  /// 原生搜索：宿主把它落到 navigationItem.searchController（页面自持一份便于复用）。
  private lazy var searchController: UISearchController = {
    let controller = UISearchController(searchResultsController: nil)
    controller.searchBar.placeholder = "搜吧、搜贴、搜人"
    controller.searchBar.delegate = self
    // 本页搜索是「提交后压搜索页」：不就地展示结果，因此不要背景遮罩。
    controller.obscuresBackgroundDuringPresentation = false
    return controller
  }()
  private var didConfigureAvatarControl = false

  // TiebaNativeScreen：标题 / 左头像 / 右签到·排序 / 原生搜索。
  var screenTitle: String? { "关注" }
  var screenLeftBarItems: [UIBarButtonItem]? { [avatarBarItem] }
  var screenRightBarItems: [UIBarButtonItem]? { [signBarItem, sortBarItem] }
  var screenSearchController: UISearchController? { searchController }

  // 顶栏
  private let avatarControl = UIControl()
  private let avatarView = TiebaForumAvatarView(size: 38)
  private let signedOutAvatarGlyph = UIImageView()
  /// 签到 / 排序的玻璃按钮实例：**已不加入视图树**（交互面换成系统 bar item），
  /// 仅保留作签到柔光的落点与回退参照。
  private let signButton = UIButton(type: .system)
  private let sortButton = UIButton(type: .system)
  private var topBarTraitRegistration: UITraitChangeRegistration?
  // 最近访问：收编为列表第一个 section header（不再固定钉在顶栏下方）
  private weak var historyHeaderView: TiebaHomeHistoryHeaderView?
  // 列表
  let layout = UICollectionViewFlowLayout()
  private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
  private let stateView = TiebaStateContentView()
  private let welcomeView = TiebaHomeWelcomeView()
  /// 空/加载/错误/未登录都做成**列表里的一项**（报告 31 §一-1）：列表因此始终可见，
  /// 下拉刷新、滚动回弹、键盘 inset 与有内容时共用同一条管线，不再靠隐藏列表切换。
  static let stateItemID = "__tieba_home_state__"
  private var activeState: TiebaState?
  private let refreshControl = UIRefreshControl()
  private let pill = TiebaPhotoBrowserPillView()

  private var forums: [TiebaForumInfo] = []
  var displayedForums: [TiebaForumInfo] = []
  private var recentForums: [RecentForum] = []
  /// 最近访问异步读取任务（U3-1）：新读取取消旧读取，结果只回填最后一次。
  private var recentForumsTask: Task<Void, Never>?
  private var historyExpanded = true
  var sortMode: SortMode = .level  // 放宽：拆分后 TiebaHomeViewController+Part.swift 也要读写它（35 号 §4 纪律：只放宽被跨文件引用的那一处）
  private var isSingleColumn = true
  private var isLoading = false
  private var isUserRefresh = false
  private var hasLoadedOnce = false
  /// 关注列表请求归属（审计 B8：切号残留）：uid 变了 ⇒ 旧账号的在途请求立即作废，
  /// 响应落地前再校验账号，旧账号列表不能覆写新账号的屏。
  /// 同一 uid 的在途请求仍只保留一次（沿用原 `guard !isLoading` 的语义）。
  private var followedForumsUid = ""
  private var followedForumsTask: Task<Void, Never>?
  /// 上次成功拉列表所属的签到自然日：跨天后即使本页一直活着也要重拉（见
  /// TiebaFollowedForums.today —— 勾号与"全部已签到"都按天失效）。
  private var loadedDay = ""
  private var entranceDone = false
  var entrancePending = false
  /// 首个布局趟的清标志已排程（入场批次边界，见 willDisplay）。
  var entranceClearScheduled = false
  var dataSource: UICollectionViewDiffableDataSource<String, String>?
  /// 上一拍是否在签到中：只抓「进行中 → 结束」这一拍撒彩带。
  private var wasSigning = false
  /// 本次签到是否已经庆祝过（取消/重试的重复回调在这里去重）。
  private var didCelebrateSign = false
  /// B5（报告 37）：签到飞行体 —— 每个签成功的吧把它的吧头像从列表行吸进顶栏签到圆钮。
  /// 源在 cell 里（受裁剪/会复用）、目标在顶栏玻璃容器里，两边都住不下飞行体，
  /// 所以它跑在 window 级的穿透覆盖容器上（见 UI/Overlay/TiebaFlightTransition.swift）。
  private var signFlights: [TiebaFlightTransition] = []
  /// 已经飞过的吧：进度回调每个吧都会来一次，靠这张账只飞一次；一轮签到结束清账。
  private var flownSignForumIds: Set<String> = []
  /// B6①：列表内容位移的差分基准（scrollViewDidScroll 逐帧用）。
  var lastListOffsetY: CGFloat = 0
  /// B6②：列表容器在 window 里的原点基准（"最近访问"展开/收起会整体挪它）。
  private var lastListWindowOrigin: CGPoint?
  /// C4（报告 37）：栏的"额外高度" = **分数 × 内容高度**，不是 isHidden 两态开关。
  /// 载体 = 本仓既有的 TiebaApparentHeight（视觉高度/布局高度解耦，与 TiebaFeedRowView 的
  /// 折叠同一条约定）：布局高度恒等于最近访问区的内容高度，视觉高度由 0..1 的分数派生；
  /// 动画期间药丸行**按完整高度摆好**、超出部分由滚动视图裁掉（内容不重排）。
  private var lastAppliedLoginState: Bool?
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

  private var isLoggedIn: Bool { TiebaUserAPI.isLoggedIn }
  /// 通知观察者 token 是非 Sendable，而 deinit 默认非隔离 —— 这里用 isolated deinit
  ///（编译器保证 deinit 跑在主 actor 上），所以不需要 nonisolated(unsafe) 去绕过检查。
  private var sessionObserver: NSObjectProtocol?
  /// 偏好广播订阅（设置页改在屏键即时生效，见 viewDidLoad）。
  private var prefToken: NSObjectProtocol?

  isolated deinit {
    if let sessionObserver { NotificationCenter.default.removeObserver(sessionObserver) }
    if let prefToken { NotificationCenter.default.removeObserver(prefToken) }
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    // 页面底统一 TiebaListAppearance.pageBackground：扁平档 = systemBackground
    // 白色信息流，卡片档 = 分组灰底衬同色卡（全仓页面底色唯一口径）。
    view.backgroundColor = TiebaListAppearance.pageBackground
    sortMode = loadSortMode()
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
    sessionObserver = NotificationCenter.default.addObserver(
      forName: TiebaSession.didChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      guard let self else { return }
      TiebaUserAPI.refreshLoginSnapshot()
      hasLoadedOnce = false
      applyLoginState(animated: true)
      loadFollowedForums(force: true)
      loadRecentForums()
      applySignButton()
    }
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
    pill.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(pill)
    NSLayoutConstraint.activate([
      pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      pill.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
      pill.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.82),
      pill.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.floatingMaxWidth),
    ])
    applyLoginState()
    topBarTraitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitAccessibilityContrast.self,
    ]) {
      (controller: TiebaHomeViewController, _: UITraitCollection) in
      controller.updateTopBarTypography()
      controller.updateHistoryMetricsForContentSize()
      controller.updateLayoutMetrics()
      controller.applyList()
      controller.collectionView.collectionViewLayout.invalidateLayout()
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    TiebaUserAPI.refreshLoginSnapshot()
    // 每次出现现读偏好（设置页可能刚改过）与登录态。
    isSingleColumn = TiebaPreferenceSnapshot.bool("forumListSingle", default: true)
    updateLayoutMetrics()
    applyLoginState()
    // 跨天（昨天挂后台、今天回来）：强制重拉，别让昨天的勾号活到今天。
    let dayChanged = TiebaFollowedForums.today() != loadedDay
    loadFollowedForums(force: dayChanged)
    loadRecentForums()
    applySignButton()
  }

  /// 底栏重复点击：重拉关注列表（原 TAB_RESELECT_EVENT 'index' 分支）。
  func tabReselected() {
    loadFollowedForums(force: true)
  }

  // MARK: - 顶栏

  /// 顶栏装配（C3）：根屏恢复系统原生可见导航栏后，顶栏全部由宿主 `navigationItem`
  /// 承载 —— 左头像（bar item customView 复用 avatarControl）、右「一键签到 / 排序」
  /// 两个系统 item、搜索走原生 UISearchController（见上方「原生导航栏」段）。
  /// 自绘浮动玻璃行（搜索胶囊 + 两颗圆钮 + UIStackView 安装与约束块）整体删除：
  /// 它只能贴一条「假顶栏」，并且会盖住刚恢复出来的原生栏。
  private func buildTopBar() {
    configureAvatarControl()
  }

  /// 头像 control 装配（幂等）。宿主在页面 viewDidLoad **之前**就会读
  /// screenLeftBarItems（TiebaRouteHostViewController.init → syncNativeScreenChrome），
  /// 所以这一步必须能脱离视图树独立执行 —— avatarBarItem 懒建时会补一次。
  private func configureAvatarControl() {
    guard !didConfigureAvatarControl else { return }
    didConfigureAvatarControl = true
    // 作为 bar item 的 customView：交给自动布局按下面两条 44x44 约束定尺寸
    //（customView 若无 intrinsicContentSize 又保留 autoresizing，栏会按 0 尺寸摆）。
    avatarControl.translatesAutoresizingMaskIntoConstraints = false
    avatarView.translatesAutoresizingMaskIntoConstraints = false
    avatarView.isUserInteractionEnabled = false
    avatarControl.addSubview(avatarView)
    signedOutAvatarGlyph.image = UIImage(
      systemName: "person.crop.circle",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 25, weight: .regular)
    )
    signedOutAvatarGlyph.tintColor = TiebaHomeAccessibleColor.secondaryText
    signedOutAvatarGlyph.contentMode = .scaleAspectFit
    signedOutAvatarGlyph.isUserInteractionEnabled = false
    signedOutAvatarGlyph.translatesAutoresizingMaskIntoConstraints = false
    avatarControl.addSubview(signedOutAvatarGlyph)
    avatarControl.isAccessibilityElement = true
    avatarControl.accessibilityTraits = .button
    avatarControl.addAction(UIAction { [weak self] _ in self?.handleAvatarTap() }, for: .touchUpInside)
    NSLayoutConstraint.activate([
      avatarView.centerXAnchor.constraint(equalTo: avatarControl.centerXAnchor),
      avatarView.centerYAnchor.constraint(equalTo: avatarControl.centerYAnchor),
      avatarView.widthAnchor.constraint(equalToConstant: 38),
      avatarView.heightAnchor.constraint(equalToConstant: 38),
      signedOutAvatarGlyph.centerXAnchor.constraint(equalTo: avatarControl.centerXAnchor),
      signedOutAvatarGlyph.centerYAnchor.constraint(equalTo: avatarControl.centerYAnchor),
      signedOutAvatarGlyph.widthAnchor.constraint(equalToConstant: 28),
      signedOutAvatarGlyph.heightAnchor.constraint(equalToConstant: 28),
      avatarControl.widthAnchor.constraint(equalToConstant: 44),
      avatarControl.heightAnchor.constraint(equalToConstant: 44),
    ])
    installPressFeedback(on: avatarControl)
  }

  private func applySignButton() {
    let signing = TiebaSignService.shared.isSigning
    var sign = signButton.configuration ?? .gray()
    sign.image = UIImage(
      systemName: signing ? "checkmark.seal.fill" : "checkmark.seal",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
    )
    sign.baseForegroundColor = signing ? TiebaChromeTheme.current.tint : TiebaHomeAccessibleColor.secondaryText
    signButton.configuration = sign
    signButton.accessibilityLabel = "一键签到"
    var sort = sortButton.configuration ?? .gray()
    sort.image = UIImage(
      systemName: sortMode == .level ? "arrow.up.arrow.down" : "textformat.abc",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
    )
    sort.baseForegroundColor = TiebaHomeAccessibleColor.secondaryText
    sortButton.configuration = sort
    sortButton.isEnabled = isLoggedIn
    sortButton.accessibilityLabel = sortMode == .level ? "按等级排序" : "按名称排序"
    // C3：真正渲染在系统栏里的是这两个 item —— 与上面（已停用的浮动按钮）同一状态。
    signBarItem.image = sign.image
    signBarItem.tintColor =
      signing ? TiebaChromeTheme.current.tint : TiebaHomeAccessibleColor.secondaryText
    signBarItem.accessibilityLabel = "一键签到"
    sortBarItem.image = sort.image
    sortBarItem.isEnabled = isLoggedIn
    sortBarItem.tintColor = TiebaHomeAccessibleColor.secondaryText
    sortBarItem.accessibilityLabel = sortMode == .level ? "按等级排序" : "按名称排序"
  }

  private func installPressFeedback(on control: UIControl) {
    control.addAction(UIAction { [weak self, weak control] _ in
      self?.setControlPressed(control, pressed: true)
    }, for: .touchDown)
    for event in [UIControl.Event.touchUpInside, .touchUpOutside, .touchCancel] {
      control.addAction(UIAction { [weak self, weak control] _ in
        self?.setControlPressed(control, pressed: false)
      }, for: event)
    }
  }

  private func setControlPressed(_ control: UIControl?, pressed: Bool) {
    guard let control else { return }
    let apply = {
      control.transform = pressed ? CGAffineTransform(scaleX: 0.94, y: 0.94) : .identity
    }
    guard UIAccessibility.isReduceMotionEnabled == false else {
      apply()
      return
    }
    TiebaAnimation.animate(
      curve: .easeOut,
      duration: TiebaAnimationDuration.microFeedback,
      options: [.beginFromCurrentState, .allowUserInteraction],
      animations: apply
    )
  }

  /// 搜索占位随 AX 字号切换：标准字号完整占位，AX 用短标签（原生 searchBar 宽度有限）。
  /// C3：搜索已交给原生 UISearchController，不再有自绘搜索胶囊需要重排。
  private func updateTopBarTypography() {
    let accessibility = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    searchController.searchBar.placeholder = accessibility ? "搜索" : "搜吧、搜贴、搜人"
    applySignButton()
  }

  private func updateHistoryMetricsForContentSize() {
    // header 内部字体均带 adjustsFontForContentSizeCategory，重排交给 flow layout。
    collectionView.collectionViewLayout.invalidateLayout()
  }

  // MARK: - 最近访问（列表 section header）

  private func toggleHistory() {
    historyExpanded.toggle()
    TiebaSceneHaptics.fire("toggle")
    refreshHistoryHeader()
  }

  /// 最近访问数据/折叠态变化 → 重新配置当前可见 header 并失效布局（高度变了要重排）。
  private func refreshHistoryHeader() {
    historyHeaderView?.configure(recentForums: recentForums, expanded: historyExpanded)
    collectionView.collectionViewLayout.invalidateLayout()
  }

  /// 最近访问异步加载（U3-1）：SQL 读走 TiebaSQLite 的串行 IO 队列，主线程只做
  /// 装箱与 header 刷新。首帧可为空，读完后 `refreshHistoryHeader()` 补上 —— 与旧
  /// 行为（ появляется 即已就绪）的差异只在一帧内，且不阻塞首屏。
  private func loadRecentForums() {
    // 原 JS 只在已登录分支渲染最近访问：未登录态不出药丸行（偏好显式开启也不出）。
    guard isLoggedIn,
      TiebaPreferenceSnapshot.bool("homePageShowHistoryForum", default: true)
    else {
      recentForumsTask?.cancel()
      recentForums = []
      refreshHistoryHeader()
      return
    }
    // 旧的未完成读取直接取消：连续 viewWillAppear / 刷新只保留最后一次结果。
    recentForumsTask?.cancel()
    recentForumsTask = Task { [weak self] in
      let rows = await TiebaHomeRecentForumsLoader.load(limit: 20)
      // 取消（页面已走 / 又发起了新读取）或已销毁 ⇒ 不写 UI。
      guard let self, !Task.isCancelled else { return }
      self.recentForums = rows.map { row in
        var item = RecentForum()
        item.forumName = row.forumName
        item.forumId = row.forumId
        item.avatar = row.avatar
        return item
      }
      self.refreshHistoryHeader()
    }
  }

  // MARK: - 列表

  private func buildList() {
    layout.scrollDirection = .vertical
    // 外边距 / 行距都是外观档的函数：卡片档 = 16 + 8（卡片浮在分组灰底上），
    // 扁平档 = 0 + 0（**通栏**，行紧贴、由行底发际线分隔）。
    layout.minimumLineSpacing = listLineSpacing
    layout.minimumInteritemSpacing = listColumnSpacing
    layout.sectionInset = UIEdgeInsets(
      top: TiebaListAppearance.isFlat ? 0 : 8,
      left: listHorizontalInset,
      bottom: 24,
      right: listHorizontalInset
    )
    collectionView.translatesAutoresizingMaskIntoConstraints = false
    collectionView.backgroundColor = .clear
    collectionView.alwaysBounceVertical = true
    // C3：根屏导航栏可见 ⇒ 列表首行让位交给系统安全区（导航栏 + 原生搜索框高度
    // 会折进 adjustedContentInset），不再手算 safeArea.top + 52 叠两遍。
    collectionView.contentInsetAdjustmentBehavior = .automatic
    collectionView.decelerationRate = TiebaMotionSpec.Scroll.systemDecelerationRate
    collectionView.delegate = self
    collectionView.register(TiebaHomeForumCell.self, forCellWithReuseIdentifier: TiebaHomeForumCell.reuseID)
    collectionView.register(TiebaHomeStateCell.self, forCellWithReuseIdentifier: TiebaHomeStateCell.reuseID)
    collectionView.register(
      TiebaHomeHistoryHeaderView.self,
      forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
      withReuseIdentifier: TiebaHomeHistoryHeaderView.reuseID
    )
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    collectionView.refreshControl = refreshControl
    refreshControl.addTarget(self, action: #selector(handleRefreshControl), for: .valueChanged)
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaHomeAccessibleColor.brand
    // 首屏骨架：通用列表行（原 index.tsx SkeletonList variant="row" count={8}）
    stateView.skeletonVariant = .row
    stateView.skeletonInsets = UIEdgeInsets(top: 8, left: 16, bottom: 24, right: 16)
    stateView.onButtonPress = { [weak self] id in
      if id == "login" {
        TiebaNavigator.shared.navigate(.login)
      } else {
        self?.loadFollowedForums(force: true)
      }
    }
    welcomeView.onLogin = {
      TiebaNavigator.shared.navigate(.login)
    }
    welcomeView.onExplore = {
      TiebaNavigator.shared.selectTab(1)
    }
    collectionView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(collectionView)
    NSLayoutConstraint.activate([
      collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      // 全屏穿透：列表铺到屏幕顶，内容从悬浮顶栏（玻璃件）下滚过。
      collectionView.topAnchor.constraint(equalTo: view.topAnchor),
      collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    dataSource = UICollectionViewDiffableDataSource<String, String>(
      collectionView: collectionView
    ) { [weak self] collectionView, indexPath, forumId in
      if forumId == Self.stateItemID {
        let cell = collectionView.dequeueReusableCell(
          withReuseIdentifier: TiebaHomeStateCell.reuseID,
          for: indexPath
        ) as? TiebaHomeStateCell
        if let self {
          cell?.host(self.isLoggedIn ? self.stateView : self.welcomeView)
        }
        return cell
      }
      let cell = collectionView.dequeueReusableCell(
        withReuseIdentifier: TiebaHomeForumCell.reuseID,
        for: indexPath
      ) as? TiebaHomeForumCell
      guard let self, self.displayedForums.indices.contains(indexPath.item) else { return cell }
      let forum = self.displayedForums[indexPath.item]
      cell?.configure(
        forum: forum,
        showsHairline: self.usesSingleColumnLayout && TiebaListAppearance.isFlat
      )
      cell?.onUnfollow = { [weak self] in self?.confirmUnfollow(forum) }
      if self.entrancePending { cell?.playEntrance(index: indexPath.item) }
      return cell
    }
    collectionView.dataSource = dataSource
    // 最近访问 = 第一个可滚 section header（原固定区域 92pt 全部让给内容）。
    dataSource?.supplementaryViewProvider = { [weak self] collectionView, kind, indexPath in
      guard kind == UICollectionView.elementKindSectionHeader, let self else { return nil }
      guard let header = collectionView.dequeueReusableSupplementaryView(
        ofKind: kind,
        withReuseIdentifier: TiebaHomeHistoryHeaderView.reuseID,
        for: indexPath
      ) as? TiebaHomeHistoryHeaderView else { return nil }
      header.onToggle = { [weak self] in self?.toggleHistory() }
      header.onOpenForum = { [weak self] name in
        TiebaSceneHaptics.fire("press")
        self?.openForum(name)
      }
      header.configure(recentForums: self.recentForums, expanded: self.historyExpanded)
      self.historyHeaderView = header
      return header
    }
    updateLayoutMetrics()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // B6②：列表容器（不是内容）在 window 里挪了 ⇒ 外部位移，飞行体跟着挪同一份。
    let origin = collectionView.convert(CGPoint.zero, to: view.window)
    if let last = lastListWindowOrigin {
      applyListShift(CGPoint(x: origin.x - last.x, y: origin.y - last.y), isExternal: true)
    }
    lastListWindowOrigin = origin
    // C3：系统栏可见后，顶部让位只有**一个口径** —— 系统安全区。导航栏与原生搜索框
    // 的高度由 contentInsetAdjustmentBehavior = .automatic 自动折进
    // adjustedContentInset；这里再手算 safeArea.top + 52 就是叠两遍（首行被推空）。
    // 只补底部 20pt 呼吸（底部安全区同样由系统自动加）。
    let desiredInset = UIEdgeInsets(top: 0, left: 0, bottom: 20, right: 0)
    if collectionView.contentInset != desiredInset {
      collectionView.contentInset = desiredInset
    }
    let size = itemSize(for: view.bounds.width)
    if layout.itemSize != size {
      layout.itemSize = size
      layout.invalidateLayout()
    }
  }

  /// 尺寸变化只失效布局：全量 reloadData 会与 diffable dataSource 的快照应用
  /// 打架（每次出现都整屏重载）。
  private func updateLayoutMetrics() {
    let size = itemSize(for: view.bounds.width)
    guard layout.itemSize != size else { return }
    layout.itemSize = size
    layout.invalidateLayout()
  }

  /// 列表左右外边距：原生 insetGrouped 观感 —— 单列 16（单块大白组 + 发际线 60pt 缩进），
  /// 双列 12（把省下的 8pt 还给两列吧名）。
  private var listHorizontalInset: CGFloat { usesSingleColumnLayout ? 16 : 12 }
  /// 双列列距：8pt（改前 4pt 挤在一起、且按 .fill 半像素算宽会溢出错位）。
  var listColumnSpacing: CGFloat { usesSingleColumnLayout ? 0 : 8 }
  /// 行间距：扁平高密度列表行紧贴，由行底发际线分隔。
  private var listLineSpacing: CGFloat { TiebaListAppearance.isFlat ? 0 : 8 }

  /// AX 大字号强制单列：两列时名字/关注数没有足够宽度，会互相挤压。
  private var usesSingleColumnLayout: Bool {
    isSingleColumn || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
  }

  private func itemSize(for width: CGFloat) -> CGSize {
    let available = max(width - listHorizontalInset * 2, 0)
    let nameLine = ceil(TiebaSimpleText.font(size: 15, weight: .semibold).lineHeight)
    let metaLine = ceil(TiebaSimpleText.font(size: 12, weight: .regular).lineHeight)
    let nameLines: CGFloat = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 2 : 1
    let textHeight = nameLine * nameLines + 2 + metaLine
    if usesSingleColumnLayout {
      // 单列 52pt 高密度行（34pt 吧徽 + 15pt semibold 吧名 + 12pt 副文），首屏 11–12 个吧。
      return CGSize(width: available.rounded(.down), height: max(52, textHeight + 16))
    }
    // 双列：宽度按容器整数拆分（floor 半像素 = 改前 .fill 溢出错位的根因）。
    let column = max(((available - listColumnSpacing) / 2).rounded(.down), 0)
    return CGSize(width: column, height: max(52, textHeight + 16))
  }

  private func sortedForums() -> [TiebaForumInfo] {
    forums.sorted { lhs, rhs in
      if sortMode == .name {
        return lhs.forumName.localizedStandardCompare(rhs.forumName) == .orderedAscending
      }
      return lhs.levelId > rhs.levelId
    }
  }

  // MARK: - 数据

  /// force = 用户主动刷新/签到后：跳过原生缓存直连服务端。
  private func loadFollowedForums(force: Bool = false) {
    let uid = TiebaUserAPI.uid
    // 同一账号已有在途请求：沿用原「只保留一次」语义（下拉刷新把转圈收掉）。
    // 账号已变（切号/登出）：旧账号请求立即作废（cancel + 响应按 uid 丢弃），新账号的
    // 请求照发 —— 否则旧 in-flight 会把切号后的重拉挡在门外，旧账号列表随后覆写到新屏。
    if followedForumsUid == uid, followedForumsTask != nil {
      refreshControl.endRefreshing()
      return
    }
    followedForumsTask?.cancel()
    followedForumsTask = nil
    followedForumsUid = uid
    guard isLoggedIn else {
      isLoading = false
      refreshControl.endRefreshing()
      forums = []
      showState(compactLoginState)
      return
    }
    isLoading = true
    if forums.isEmpty, !hasLoadedOnce { showState(.loading) }
    followedForumsTask = Task { @MainActor in
      defer {
        // 切号后旧请求的收尾不得碰新账号的状态（新请求可能已经在飞）。
        if self.followedForumsUid == uid {
          self.followedForumsTask = nil
          isLoading = false
          isUserRefresh = false
          refreshControl.endRefreshing()
        }
      }
      do {
        let list = try await TiebaFollowedForums.fetchAll(force: force)
        // 响应落地前再校验账号：切号后旧账号列表不能覆写新账号的屏（B8）。
        guard uid == TiebaUserAPI.uid else { return }
        forums = list
        loadedDay = TiebaFollowedForums.today()
        hasLoadedOnce = true
        if forums.isEmpty {
          showState(compactState(
            image: "tray",
            text: "还没有关注的贴吧",
            secondary: "去动态页发现感兴趣的贴吧",
            buttonID: "retry",
            buttonTitle: "刷新",
            buttonIcon: "arrow.clockwise"
          ), animated: true)
        } else {
          startEntrance()
          showList(animated: true)
        }
        if isUserRefresh { TiebaSceneHaptics.fire("action-success") }
      } catch {
        guard uid == TiebaUserAPI.uid else { return }
        if forums.isEmpty {
          showState(compactState(
            image: "wifi.exclamationmark",
            text: "加载失败",
            secondary: error.localizedDescription,
            buttonID: "retry",
            buttonTitle: "重试",
            buttonIcon: "arrow.clockwise"
          ), animated: true)
        } else {
          pill.showResult(success: false, text: "加载失败")
        }
        if isUserRefresh { TiebaSceneHaptics.fire("action-fail") }
      }
    }
  }

  /// 外观档落地：TiebaListAppearance.pageBackground 页面 + 列表外边距 / 行距 + 整表重配。
  /// 幂等，可重复调用。
  private func applyAppearance() {
    view.backgroundColor = TiebaListAppearance.pageBackground
    layout.minimumLineSpacing = listLineSpacing
    layout.minimumInteritemSpacing = listColumnSpacing
    layout.sectionInset = UIEdgeInsets(
      top: TiebaListAppearance.isFlat ? 0 : 8,
      left: listHorizontalInset,
      bottom: 24,
      right: listHorizontalInset
    )
    updateLayoutMetrics()
    applyList()
  }

  private func applyList(animated: Bool = false) {
    displayedForums = sortedForums()
    var snapshot = NSDiffableDataSourceSnapshot<String, String>()
    snapshot.appendSections(["main"])
    if activeState != nil {
      // 有状态就是"列表里只有状态这一项"：列表保持可见（下拉刷新因此始终可达）。
      snapshot.appendItems([Self.stateItemID], toSection: "main")
    } else {
      snapshot.appendItems(displayedForums.map(\.forumId), toSection: "main")
      if snapshot.itemIdentifiers.isEmpty == false,
        snapshot.itemIdentifiers == dataSource?.snapshot().itemIdentifiers
      {
        snapshot.reloadItems(snapshot.itemIdentifiers)
      }
    }
    let shouldAnimate = animated
      && UIAccessibility.isReduceMotionEnabled == false
      && view.window != nil
      && entrancePending == false
    if shouldAnimate {
      UIView.transition(
        with: collectionView,
        duration: TiebaAnimationDuration.stateChange,
        options: [.transitionCrossDissolve, .allowUserInteraction],
        animations: {
          _ = self.dataSource?.apply(snapshot, animatingDifferences: false)
        }
      )
    } else {
      dataSource?.apply(snapshot, animatingDifferences: false)
    }
  }

  /// 首屏入场：只由首批 cell 界定（原 0.6s 时间窗口已删）——批次边界 =
  /// 首个布局趟的 willDisplay 全部走完（下个 runloop 清标志）。
  private func startEntrance() {
    guard !entranceDone else { return }
    entranceDone = true
    entrancePending = true
  }

  // MARK: - 状态

  /// 状态 = 列表的一项（改前：stateView 显示 + collectionView 隐藏，两套视图轮流占位；
  /// 空态下下拉刷新不可达，只能靠状态块里的「刷新」按钮兜底）。
  private func showState(_ state: TiebaState, animated: Bool = false) {
    let wasShowingContent = activeState == nil
    activeState = state
    stateView.isHidden = false
    let applyState = {
      self.stateView.state = state
      if case .loading = state { return }
      // 系统 ContentUnavailableView 层级 + 更小的符号；避开大图与大阴影 CTA。
      self.stateView.imageSize = 30
      self.stateView.imageColor = TiebaHomeAccessibleColor.tertiaryIcon
      self.stateView.textStyle = "headline"
      self.stateView.textWeight = "semibold"
      self.stateView.secondaryStyle = "subheadline"
      self.stateView.secondaryColor = TiebaHomeAccessibleColor.secondaryText
    }
    if animated, wasShowingContent == false,
      UIAccessibility.isReduceMotionEnabled == false,
      view.window != nil
    {
      UIView.transition(
        with: stateView,
        duration: TiebaAnimationDuration.stateChange,
        options: [.transitionCrossDissolve, .allowUserInteraction],
        animations: applyState
      )
    } else {
      applyState()
    }
    applyList(animated: animated && wasShowingContent)
  }

  private func showList(animated: Bool = false) {
    let hadState = activeState != nil
    activeState = nil
    applyList(animated: animated && hadState)
  }

  private func compactState(
    image: String,
    text: String,
    secondary: String?,
    buttonID: String,
    buttonTitle: String,
    buttonIcon: String?
  ) -> TiebaState {
    var raw: [String: Any] = [
      "id": buttonID,
      "title": buttonTitle,
      "style": "bordered",
      "capsule": true,
    ]
    if let buttonIcon { raw["icon"] = buttonIcon }
    return .custom(
      image: image,
      text: text,
      secondary: secondary,
      buttons: [TiebaStateButton(raw: raw)]
    )
  }

  private var compactLoginState: TiebaState {
    compactState(
      image: "person.crop.circle",
      text: "尚未登录",
      secondary: "登录后查看关注的贴吧和最新动态",
      buttonID: "login",
      buttonTitle: "登录百度账号",
      buttonIcon: "person.crop.circle.badge.checkmark"
    )
  }

  /// 未登录：头像用克制的 SF 占位；列表换成紧凑、玻璃 CTA 的登录引导。
  private func applyLoginState(animated: Bool = false) {
    let loggedIn = isLoggedIn
    let previousState = lastAppliedLoginState
    lastAppliedLoginState = loggedIn
    let account = TiebaUserAPI.currentAccount()
    avatarView.isHidden = loggedIn == false
    signedOutAvatarGlyph.isHidden = loggedIn
    if loggedIn {
      avatarView.configure(
        url: TiebaSimpleRowParser.avatarURL(account?.portrait ?? "")?.absoluteString ?? "",
        initial: account?.initials ?? "吧"
      )
    } else {
      avatarView.configure(url: "", initial: "")
    }
    avatarControl.accessibilityLabel = loggedIn ? "个人中心" : "登录百度账号"
    avatarControl.accessibilityHint = loggedIn ? "打开我的主页" : "前往登录"
    guard loggedIn else {
      forums = []
      showState(compactLoginState, animated: animated)
      if previousState == true, animated {
        TiebaSceneHaptics.fire("toggle")
      }
      return
    }
    if previousState == false, animated {
      TiebaSceneHaptics.fire("action-success")
    }
  }

  func openForum(_ name: String) {
    guard !name.isEmpty else { return }
    TiebaNavigator.shared.navigate(.forum(name: name))
  }

  // MARK: - 动作

  private func handleAvatarTap() {
    TiebaSceneHaptics.fire("press")
    TiebaUserAPI.navigateToOwnProfile()
  }

  @objc private func handleSortTap() {
    guard isLoggedIn else { return }
    TiebaSceneHaptics.fire("toggle")
    sortMode = sortMode == .level ? .name : .level
    saveSortMode()
    collectionView.setContentOffset(
      CGPoint(x: 0, y: -collectionView.adjustedContentInset.top),
      animated: UIAccessibility.isReduceMotionEnabled == false
    )
    applySignButton()
    if forums.isEmpty == false {
      activeState = nil
    }
    applyList(animated: true)
  }

  /// 离开本页：在途飞行体立刻收束（覆盖容器挂在 window 上，不主动摘会留在别人页面上）。
  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard !signFlights.isEmpty else { return }
    let flights = signFlights
    signFlights.removeAll()
    for flight in flights { flight.cancel() }
  }

  /// 签到「进行中 → 结束」这一拍：成功给顶栏签到胶囊一次柔光（失败/取消/无事可做都不给）。
  private func handleSignStateChange() {
    let service = TiebaSignService.shared
    let signing = service.isSigning
    // D2-6：不再放头像飞行体；只保留签到状态机自身（结束一拍给顶栏胶囊微光）。
    if !signing, wasSigning {
      flownSignForumIds.removeAll()
    }
    defer {
      wasSigning = signing
      if signing { didCelebrateSign = false }
    }
    guard wasSigning, !signing else { return }
    guard service.lastError == nil, service.progressSuccess > 0, !didCelebrateSign else { return }
    // 本页不在屏上时不撒（签到可能是从设置页发起的）：省掉一次 3 秒的全屏动画。
    guard view.window != nil else { return }
    didCelebrateSign = true
    TiebaSceneHaptics.fire("action-success")
    // D2-6：砍掉 3 秒全屏彩带 / 头像乱飞，签到成功只留顶栏签到胶囊的柔和微光。
    let glow = UIView(frame: signButton.bounds)
    glow.backgroundColor = TiebaChromeTheme.current.tint.withAlphaComponent(0.18)
    glow.layer.cornerRadius = signButton.bounds.height / 2
    glow.isUserInteractionEnabled = false
    signButton.addSubview(glow)
    UIView.animate(
      withDuration: 0.9,
      delay: 0,
      options: [.allowUserInteraction]
    ) {
      glow.alpha = 0
    } completion: { _ in
      glow.removeFromSuperview()
    }
  }

  // MARK: - B5 签到飞行体（报告 37 B3/B4/B5/B6）

  /// 把「刚签成功的吧」从它的列表行吸进顶栏签到圆钮。只在源行可见时才飞（看不见的源没有落点），
  /// 同屏最多 4 个（20 个吧连飞会糊成一片）。
  private func flySignedForums(_ service: TiebaSignService) {
    guard view.window != nil else { return }
    for item in service.progressItems where item.status == "success" {
      guard !item.forumId.isEmpty, flownSignForumIds.insert(item.forumId).inserted else { continue }
      guard signFlights.count < 4, let source = visibleAvatarView(forumId: item.forumId) else { continue }
      startSignFlight(from: source)
    }
  }

  /// 某个吧当前可见行里的吧头像（不可见 = nil，不飞）。
  private func visibleAvatarView(forumId: String) -> UIView? {
    for cell in collectionView.visibleCells {
      guard let indexPath = collectionView.indexPath(for: cell),
        displayedForums.indices.contains(indexPath.item),
        displayedForums[indexPath.item].forumId == forumId,
        let forumCell = cell as? TiebaHomeForumCell
      else { continue }
      return forumCell.signFlightSourceView
    }
    return nil
  }

  private func startSignFlight(from source: UIView) {
    guard let window = view.window,
      let flight = TiebaFlightTransition(source: source, target: signButton, in: window)
    else { return }
    signFlights.append(flight)
    flight.onFinish = { [weak self, weak flight] in
      guard let self, let flight else { return }
      self.signFlights.removeAll { $0 === flight }
    }
    flight.start()
  }

  /// B6①：列表滚动 = 内容位移（源行跟着走，飞行体也要跟）。
  /// B6②：列表容器自身挪动 = 外部位移（"最近访问"展开/收起、字号档变化）。
  func applyListShift(_ offset: CGPoint, isExternal: Bool) {
    guard !signFlights.isEmpty, abs(offset.x) > 0.01 || abs(offset.y) > 0.01 else { return }
    for flight in signFlights {
      if isExternal {
        flight.addExternalOffset(offset)
      } else {
        flight.addContentOffset(offset)
      }
    }
  }

  @objc private func handleSignTap() {
    guard isLoggedIn else {
      let alert = UIAlertController(title: "提示", message: "签到需要先登录百度账号", preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "去登录", style: .default) { _ in
        TiebaNavigator.shared.navigate(.login)
      })
      alert.addAction(UIAlertAction(title: "取消", style: .cancel))
      present(alert, animated: true)
      return
    }
    // 空列表 = 还在加载或加载失败，不能当成「全部已签到」：contains 恒 false 会把这个快捷检查
    // 变成提前 return，真实签到流程根本不启动。列表为空时放行，让服务端自己判断。
    if !forums.isEmpty, !forums.contains(where: { !$0.isSign }) {
      pill.showResult(success: true, text: "今天所有关注的吧都已签到过了")
      return
    }
    TiebaSceneHaptics.fire("action-success")
    TiebaSignService.shared.start(presenter: self)
  }

  @objc private func handleRefreshControl() {
    TiebaSceneHaptics.fire("press")
    isUserRefresh = true
    loadFollowedForums(force: true)
    loadRecentForums()
  }

  private func confirmUnfollow(_ forum: TiebaForumInfo) {
    let alert = UIAlertController(
      title: "取消关注",
      message: "确定不再关注「\(forum.forumName)吧」吗？",
      preferredStyle: .alert
    )
    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
    alert.addAction(UIAlertAction(title: "取消关注", style: .destructive) { [weak self] _ in
      Task { @MainActor in
        do {
          try await TiebaFollowedForums.unfollow(forumId: forum.forumId, forumName: forum.forumName)
          TiebaSceneHaptics.fire("action-success")
          self?.forums.removeAll { $0.forumId == forum.forumId }
          self?.applyList()
          self?.loadFollowedForums(force: true)
        } catch {
          TiebaSceneHaptics.fire("action-fail")
          self?.pill.showResult(success: false, text: "取消关注失败")
        }
      }
    })
    present(alert, animated: true)
  }

  // MARK: - 排序偏好（page-private 键；共享偏好只读）

  private func loadSortMode() -> SortMode {
    if let raw = TiebaKvStore.shared.get(key: Self.sortKey) {
      return SortMode(rawValue: raw) ?? .level
    }
    return SortMode(rawValue: TiebaPreferenceSnapshot.string("forumSortMode") ?? "level") ?? .level
  }
}

// MARK: - 原生搜索提交（C3）

extension TiebaHomeViewController: UISearchBarDelegate {
  func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
    let keyword = (searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    // 先收起搜索态再压页：否则回到本页时键盘 / 取消按钮还挂在栏上。
    searchController.isActive = false
    TiebaNavigator.shared.navigate(keyword.isEmpty ? .search() : .search(keyword: keyword))
  }

  func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
    searchController.isActive = false
  }
}

// MARK: - 最近访问异步读取（U3-1）
//
// 原实现 `readRecentForums()` 在 viewWillAppear 主线程同步 query：探针 + 整表排序 +
// 头像 KV 的 JSON 解。主库被 JS 的 synchronous=FULL 事务占用时主线程最多等
// busy_timeout（1s），一帧掉光。现在：SQL 全部走 TiebaSQLite 的串行 IO 队列
// （readAsync），回主线程只做装箱 + 刷历史头（首帧可先空、加载后刷新，行为一致）；
// 两个静态缓存（最近访问 / 头像映射）收进一个 TiebaMutex，后台读路径也能安全命中。

private struct TiebaHomeRecentForumRow: Sendable {
  var forumName = ""
  var forumId = ""
  var avatar = ""
}

private enum TiebaHomeRecentForumsLoader {
  /// 两个静态缓存共用一把锁：最近访问快照 + 头像 KV 解析结果。
  /// （原实现是主线程专属的 static var；异步化后读写会跨线程，必须互斥。）
  private struct Cache {
    var recent: (stamp: Double, count: Int, items: [TiebaHomeRecentForumRow])?
    var avatarRaw: String?
    var avatarMap: [String: String] = [:]
  }

  private static let cache = TiebaMutex<Cache>(Cache())

  /// 异步读最近访问（visit_history 表，type=forum，时间倒序 + 吧名去重，最多 limit 条）：
  /// 返回时头像已回填。命中 (MAX(timestamp), COUNT(*)) 快照时跳过重装箱。
  static func load(limit: Int = 20) async -> [TiebaHomeRecentForumRow] {
    guard let read = await readRecentRows() else { return [] }
    let cached = cache.withLock { state -> [TiebaHomeRecentForumRow]? in
      guard let recent = state.recent, recent.stamp == read.stamp, recent.count == read.count
      else { return nil }
      return recent.items
    }
    if let cached { return Array(cached.prefix(limit)) }

    let avatarMap = avatarMapIfNeeded()
    var seen = Set<String>()
    var items: [TiebaHomeRecentForumRow] = []
    for row in read.rows {
      guard !row.forumName.isEmpty, seen.insert(row.forumName).inserted else { continue }
      var item = row
      if item.avatar.isEmpty {
        let key = item.forumId.isEmpty || item.forumId == "0" ? "n:\(item.forumName)" : item.forumId
        item.avatar = avatarMap[key] ?? ""
      }
      items.append(item)
      if items.count >= limit { break }
    }
    cache.withLock { $0.recent = (read.stamp, read.count, items) }
    return items
  }

  /// SQL 读：探针与明细在同一个 readAsync 调用内完成 —— 都在 TiebaSQLite 的
  /// 串行 IO 队列上执行，主线程既不阻塞也不持锁。
  private static func readRecentRows() async -> (stamp: Double, count: Int, rows: [TiebaHomeRecentForumRow])? {
    do {
      return try await TiebaSQLite.shared.readAsync(database: TiebaSQLite.mainDatabase) { db in
        var stamp: Double = 0
        var count = 0
        if let probe = TiebaSQLiteCore.prepare(
          db,
          "SELECT MAX(timestamp) AS ts, COUNT(*) AS n FROM visit_history WHERE type = 'forum'"
        ) {
          defer { sqlite3_finalize(probe) }
          if sqlite3_step(probe) == SQLITE_ROW {
            stamp = sqlite3_column_double(probe, 0)
            count = Int(sqlite3_column_int64(probe, 1))
          }
        }
        guard let statement = TiebaSQLiteCore.prepare(
          db,
          // LIMIT：历史表随使用无限增长；ORDER BY 保证取到的是最新几条。
          "SELECT forum_name, forum_id, avatar FROM visit_history WHERE type = 'forum' ORDER BY timestamp DESC, id DESC LIMIT 60"
        ) else { return (stamp, count, [TiebaHomeRecentForumRow]()) }
        defer { sqlite3_finalize(statement) }
        var rows: [TiebaHomeRecentForumRow] = []
        while sqlite3_step(statement) == SQLITE_ROW {
          rows.append(
            TiebaHomeRecentForumRow(
              forumName: TiebaSQLiteCore.columnString(statement, 0) ?? "",
              forumId: TiebaSQLiteCore.columnString(statement, 1) ?? "",
              avatar: TiebaSQLiteCore.columnString(statement, 2) ?? ""
            )
          )
        }
        return (stamp, count, rows)
      }
    } catch {
      return nil
    }
  }

  /// 全站吧头像磁盘缓存（JS 写的同一份 KV，只读）：原文相同直接复用解析结果
  /// （比较字符串 ≪ 解 JSON）。TiebaKvStore 内部有锁，可安全在 IO 队列上调用。
  private static func avatarMapIfNeeded() -> [String: String] {
    guard let raw = TiebaKvStore.shared.get(key: "forum_avatars_v1") else { return [:] }
    let cached = cache.withLock { state -> [String: String]? in
      state.avatarRaw == raw ? state.avatarMap : nil
    }
    if let cached { return cached }
    guard let data = raw.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]]
    else { return [:] }
    var out: [String: String] = [:]
    for (key, value) in object {
      if let avatar = value["avatar"] as? String, !avatar.isEmpty { out[key] = avatar }
    }
    cache.withLock { state in
      state.avatarRaw = raw
      state.avatarMap = out
    }
    return out
  }
}
