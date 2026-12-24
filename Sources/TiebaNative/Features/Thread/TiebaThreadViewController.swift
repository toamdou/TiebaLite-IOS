// 帖子详情（旧实现）：数据 TiebaThreadAPI，列表 = 
// TiebaKindListContentView 的 post 行（TiebaPostRowMetrics/TiebaPostRowView），
// 主贴 + 回复工具栏是第 0 行，浮动胶囊/更多 sheet/跳页全在原生。
//
// 旧实现的三个全局 store 均有原生替身：会话/Cookie = TiebaBackgroundSnapshot，
// 楼中楼父帖 = 楼中楼页自行从 pbFloor 响应取（旧实现父帖缓存只是跳转前
// 快照），媒体互斥/离屏暂停 = TiebaThreadMediaCoordinator。
import UIKit

final class TiebaThreadViewController: TiebaPostListPageController, TiebaNativeScreen {
  var screenTitle: String? { nil }
  var screenRightBarItems: [UIBarButtonItem]? { forumBarItems() }

  let threadId: String
  /// 进帖定位锚点（回复 pid）。带锚点取页失败时会清空重试一次（见 reload），
  /// 所以是 var。
  var postId: String?
  /// 带锚点首包失败后清锚点重试：等重试真正成功再提示「回复可能已被删除」。
  var pendingAnchorRecoveryNotice = false
  private let fromFavorites: Bool
  let knownSnapshot: TiebaThreadSnapshot?
  /// 右上角吧名栏的构建缓存：每次 apply/loadMore 都走 syncNativeScreenChrome →
  /// forumBarItems()，若每次都新建 customView，头像会重新走一遍异步加载而闪一下
  ///（用户实证"加载更多时右上角闪"）。签名（吧名|头像|是否显示吧名）不变就复用同一组 item。
  var cachedForumBarSignature: String?
  var cachedForumBarItems: [UIBarButtonItem]?
  var seeLz: Bool
  /// 回复排序（三档：热门/正序/倒序）。默认热门——服务端三档里热门是"按热度看帖"
  /// 最常用的入口，正/倒序是浏览顺序。
  var sort: TiebaThreadSort = .hot
  var isCollected: Bool

  let floatingBar = TiebaThreadFloatingBar()
  #if DEBUG
  /// 无头 UI 冒烟：自动打开第一条有楼中楼的回复，供楼中楼页截图验收。
  var didAutoOpenSubposts = false
  #endif

  var thread: TiebaThreadInfo?
  /// 回复（不含主贴）。
  var posts: [TiebaThreadPost] = []
  /// 钉住的主贴（旧实现同款）：正序/倒序、只看楼主、翻页都不动它，
  /// 只有整页跳转/首包才更新；否则"切排序"会把主贴卡一起换掉甚至换没。
  var mainPost: TiebaThreadPost?
  var totalPages = 0
  var recordedVisit = false
  private var moreSignalToken: UUID?
  /// 长帖保留上限（原 MAX_POSTS）：头楼保留，其余丢弃最早追加的尾部之外的头。
  static let maxPosts = 400
  /// 上一轮 publish 的模型 + 行指纹（键 = post id）：行内容未变的行直接复用
  /// 模型实例——feed 族有 isSameRaw 逐行复用，post 族此前每次 publish 都全量
  /// 重造整页（触底加载 400 楼全部重测，后台数百 ms 与滚动抢 CPU）。
  var lastPublishedModels: [TiebaPostRowModel] = []
  var lastPublishedFingerprints: [String: String] = [:]
  /// 上一轮发布的行 id（与 lastPublishedModels 同序）：纯追加判据直接比它，免去每次 map 整页 id。
  var lastPublishedPostIds: [String] = []
  var lastPublishedWidth: CGFloat = 0
  var lastPublishedToolbar = ""
  /// 首屏尾批任务（B5 两段发布的第二段）。
  var firstScreenTailTask: Task<Void, Never>?
  /// 首屏两段发布是否处于「头批已发、尾批未发」的窗口（首次填充时短暂为 true）。
  var firstScreenStagingActive = false
  /// 切排序/只看楼主成功后，下一次落地要把列表滚回回复顶部（而不是停在旧深滚动位）。
  var pendingScrollRepliesToTop = false
  /// 首个页面是否已落地：渐进发布只发生在它之前（之后的 fresh 换页说明已有内容、
  /// 骨架早撤了，再做截断只会让已渲染的列表闪一下缺行）。
  var hasLandedFirstPage = false
  /// 显示设置（现读偏好；布局路径不重复查 KV）。
  private var showShortcut = true
  /// 控制浮条入场只在该次 appear 后触发一次，避免 viewWillAppear 的
  /// applyChromeVisibility 与 viewDidAppear 各推一次。
  private var hasAppeared = false
  /// 首屏入场是否已经播过：`hasAppeared` 在 viewWillDisappear 会复位（浮条/chrome 需要它），
  /// 不能拿它判"首次露出"——否则从楼中楼 pop 回来会把列表入场动画重播一遍（用户报「退出闪一下」）。
  private var hasPlayedFirstScreenEntrance = false

  override var skeletonVariant: TiebaSkeletonVariant { .post }
  override var skeletonCount: Int { 5 }
  override var skeletonInsetTop: CGFloat { 12 }
  /// 旧实现 Toast 的 pill 停在 bottom = insets.bottom + 96。
  override var pillBottomInset: CGFloat { 96 }
  override var emptySecondaryText: String { "还没有人回复这个帖子" }

  /// 类型化入口：参数由 TiebaNativeRouteTable 从 TiebaRoute.thread 解好，
  /// 页面不再自己从字符串读回。
  init(threadId: String, postId: String?, seeLz: Bool, fromFavorites: Bool) {
    self.threadId = threadId
    // 快照只在首帧消费一次（一次性交付）：未命中/深链进来都返回 nil。
    self.knownSnapshot = TiebaThreadSnapshots.consume(id: threadId)
    self.postId = postId
    self.fromFavorites = fromFavorites
    let collectSeeLz = TiebaPreferenceSnapshot.bool("collectSeeLz", default: true)
    let collectDescSort = TiebaPreferenceSnapshot.bool("collectDescSort", default: false)
    self.seeLz = seeLz || (fromFavorites && collectSeeLz)
    // 默认回复排序（issue #10）：偏好键 defaultPostSort，value = TiebaThreadSort.rawValue。
    // 收藏页的"倒序查看"优先于全局默认档。
    let defaultPostSort = TiebaThreadSort(
      rawValue: Int(
        TiebaPreferences.string("defaultPostSort", allowed: ["2", "0", "1"], default: "2")
      ) ?? TiebaThreadSort.hot.rawValue
    ) ?? .hot
    self.sort = (fromFavorites && collectDescSort) ? .desc : defaultPostSort
    self.isCollected = fromFavorites
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  isolated deinit {
    firstScreenTailTask?.cancel()
    if let moreSignalToken {
      TiebaThreadMoreSignal.shared.remove(moreSignalToken)
    }
  }

  // MARK: - 生命周期

  override func viewDidLoad() {
    super.viewDidLoad()
    applyPalette()
    installSharedSubviews()
    // 进帖直接显示骨架屏（需求）：不再用列表快照预渲染"已知主贴卡"。
    // knownSnapshot 仅保留给右上角吧名首帧展示（见 forumBarItems）。
    configureSharedList()
    // 帖子行的 conversation 分隔由 TiebaPostRowPlan 统一画（回复从 body 列起笔），
    // 关闭列表的卡片档行距缝隙，避免双分隔/灰带。
    list.separatorHeight = 0
    // 没有已知主贴卡后，进帖转场走系统原生 push（Hero 配对目标已不存在，
    // 见 TiebaNavigator.armHero），也不再整页压暗；骨架行按常规入场动画出现。
    list.onScroll = { [weak self] scrollView in
      guard let self else { return }
      self.handleScroll(scrollView)
      self.handleSharedScroll(scrollView)
    }
    // C1：松手落点若停在"顶部静止位往下 8pt"之内，直接落到静止位。
    // 移植自上游 submodules/ScrollComponent/Sources/ScrollComponent.swift:100-105（contentOffsetWillCommit）：
    // 本页两处判据都是"是否已在顶部"——浮动栏的 y < contentInset.top + 10 与回顶刷新的
    // isAtTop——落点差几 pt 就会"内容看着到顶了、状态却没到"。8pt 是吸合带宽，只朝顶部生效。
    list.contentOffsetWillCommit = { scrollView, target in
      let top = -scrollView.adjustedContentInset.top
      if target.y > top, target.y - top <= 8 {
        target.y = top
      }
    }
    floatingBar.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(floatingBar)
    // 手机维持屏宽 72%（iPhone 375 → 270）；iPad 上 72% 会到 737pt（四个 184pt
    // 空槽），故 72% 降为高位、再由浮动条上限收窄（360 ≈ 四个图标按钮的舒适宽）。
    let barWidth = floatingBar.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.72)
    barWidth.priority = .defaultHigh
    NSLayoutConstraint.activate([
      floatingBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      floatingBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -2),
      barWidth,
      floatingBar.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.floatingMaxWidth),
      floatingBar.heightAnchor.constraint(equalToConstant: 54),
    ])
    floatingBar.onAction = { [weak self] action in self?.handleBarAction(action) }
    moreSignalToken = TiebaThreadMoreSignal.shared.observe { [weak self] threadId, action in
      guard let self, threadId.isEmpty || threadId == self.threadId else { return }
      // sheet 在自身 viewDidDisappear（收起转场结束）后才会发动作，这里直接执行。
      self.handleMoreAction(action)
    }
    showShortcut = TiebaPreferenceSnapshot.bool("showShortcutInThread", default: true)
    floatingBar.isHidden = !showShortcut
    // [B5] 容器宽先交给 driver：数据比首帧布局先到时不必等布局趟再补发（见方法注释）。
    primeDriverWidthIfNeeded()
    reload()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    // 首帧入场只播一次：hasAppeared 从 false → true 的这一趟才算"首次露出"，
    // 之后从回复页返回 / 后台回来都不再重播（不然每次返回列表都在动，很廉价）。
    let isFirstAppearance = !hasAppeared
    hasAppeared = true
    // Hero 返回/首次落位完成后，浮条再做 10pt 的短浮入；它只动 chrome，
    // 不抢主贴卡目标几何，也不会与导航转场同时抢第一帧。
    floatingBar.playEntranceIfNeeded()
    if isFirstAppearance, !hasPlayedFirstScreenEntrance {
      hasPlayedFirstScreenEntrance = true
      playFirstScreenEntrance()
    }
  }

  override func viewWillDisappear(_ animated: Bool) {
    hasAppeared = false
    super.viewWillDisappear(animated)
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed {
      cancelFirstScreenStaging()
    }
  }

  /// 偏好/主题可能在本屏离开期间被改（设置页）：每次出现现读。
  override func refreshPreferences() {
    showShortcut = TiebaPreferenceSnapshot.bool("showShortcutInThread", default: true)
  }

  override func sessionDidChange() {
    // 收藏态/赞踩/屏蔽等账号相关展示不能跨号沿用：清空当前内容与在途首屏发布，
    // 由 base 重新按新账号拉取（旧账号响应按代际丢弃）。
    cancelFirstScreenStaging()
    // 行模型烘进了账号相关字段（canDelete）/当前色板：换号后必须丢复用重测。
    discardReuseMemoForAppearance()
    pendingAnchorRecoveryNotice = false
    isCollected = false
    thread = nil
    mainPost = nil
    posts = []
    rowPosts = []
    rowIdentities = []
    rowIndexById = [:]
    currentPage = 1
    totalPages = 0
    hasMore = false
    pendingScrollRepliesToTop = false
    syncFloatingBar()
    super.sessionDidChange()
  }

  override func applyPalette() {
    super.applyPalette()
    // 画布与列表行同色（扁平档纯白 / 卡片档分组底 / 主题自定义底），
    // 顶部遮罩、下拉露白与行间空隙都吃这一层，不能停在默认浅灰。
    view.backgroundColor = TiebaListAppearance.pageBackground
    list.backgroundColor = .clear
    layoutTopScrollScrim()
  }

  /// 列表自带 refreshControl 且 contentInsetAdjustmentBehavior = .never：顶部内白自补。
  /// 底部让位浮动胶囊（旧实现 paddingBottom = insets.bottom + 80/12 同值）。
  override func applyInsets() {
    applyBaseInsets()
    list.contentInsetBottom = view.safeAreaInsets.bottom + (showShortcut ? 78 : 12)
  }

  /// 状态视图/列表切换后同步浮动胶囊（隐藏时也要跟着藏，避免压在状态块上）。
  override func applyChromeVisibility() {
    let shouldShow = list.isHidden == false && showShortcut
    let wasHidden = floatingBar.isHidden
    floatingBar.isHidden = shouldShow == false
    // 首次内容落地或从状态页恢复时补一次浮入；返回子页由 viewDidAppear 负责。
    if shouldShow, wasHidden, hasAppeared {
      floatingBar.playEntranceIfNeeded()
    }
  }

  // MARK: - 数据

  override func reload() {
    guard !isLoading else {
      isUserRefresh = false
      list.endRefreshing()
      return
    }
    guard !threadId.isEmpty else {
      isUserRefresh = false
      list.endRefreshing()
      showState(.unavailable("缺少帖子 ID"))
      return
    }
    isLoading = true
    loadGeneration += 1
    let generation = loadGeneration
    pendingScrollRepliesToTop = false
    if posts.isEmpty, mainPost == nil { showState(.loading) }
    let threadId = self.threadId
    let postId = self.postId
    let seeLz = self.seeLz
    let sort = self.sort
    let preferCache = !self.isUserRefresh
    let isUserRefresh = self.isUserRefresh
    cancelLoadTasks()
    reloadTask = Task { @MainActor [weak self] in
      defer {
        // 期间被更新的代际（切排序/切只看楼主）接管：它自己收尾 isLoading。
        if let self, generation == self.loadGeneration { self.isLoading = false }
        self?.isUserRefresh = false
        self?.list.endRefreshing()
      }
      do {
        let page = try await TiebaThreadAPI.page(
          threadId: threadId,
          page: 1,
          postId: postId,
          seeLz: seeLz,
          sort: sort,
          // 首次进入 / 返回本页：先拿缓存，命中即出内容（SWR 再后台补新）。
          // 只有下拉刷新才绕过缓存。
          preferCache: preferCache
        )
        guard !Task.isCancelled, let self, generation == self.loadGeneration else { return }
        self.apply(page, replacing: true, generation: generation)
        if self.pendingAnchorRecoveryNotice {
          self.pendingAnchorRecoveryNotice = false
          TiebaStatusPill.shared.show(message: "该回复可能已被删除，已打开帖子", style: .info)
        }
        if generation == self.loadGeneration, isUserRefresh {
          TiebaSceneHaptics.fire("toggle")
          UIAccessibility.post(notification: .announcement, argument: "刷新完成")
        }
      } catch {
        guard !Task.isCancelled, let self, generation == self.loadGeneration else { return }
        // 带楼锚点（回复 pid）进帖时，那条回复可能已被删除：服务端按 pid 找不到
        // 楼层就整页报错，前端只剩「帖子已被删除」（推荐流/搜索里「回复：…」卡
        // 点进来正是这条路径）。只有服务端业务错误才清锚点重取；网络抖动/离线不能
        // 丢掉用户要定位的楼层，直接按错误展示让用户重试。
        if let anchored = self.postId, !anchored.isEmpty, error is TiebaViewModelError {
          self.postId = nil
          self.pendingAnchorRecoveryNotice = true
          self.isLoading = false
          self.reload()
          return
        }
        self.pendingAnchorRecoveryNotice = false
        let message = TiebaErrorCopy.message(for: error)
        if TiebaErrorAvailability.isPermanent(error) {
          self.showState(.unavailable(message))
          return
        }
        if self.posts.isEmpty, self.mainPost == nil {
          self.showState(.error(message))
        } else {
          TiebaStatusPill.shared.show(message: message, style: .error)
        }
      }
    }
  }

  override func loadMore() {
    guard hasMore, !isLoading, !isLoadingMore, currentPage > 0 else { return }
    isLoadingMore = true
    list.footerState = .loading
    let generation = loadGeneration
    let threadId = self.threadId
    let seeLz = self.seeLz
    let sort = self.sort
    let preferCache = !self.isUserRefresh
    let targetPage = currentPage + 1
    loadMoreTask?.cancel()
    loadMoreTask = Task { @MainActor [weak self] in
      var didFail = false
      defer {
        if let self, generation == self.loadGeneration {
          self.isLoadingMore = false
          self.list.footerState = didFail ? .retry : (self.hasMore ? .more : .none)
        }
      }
      do {
        let page = try await TiebaThreadAPI.page(
          threadId: threadId,
          page: targetPage,
          postId: nil,
          seeLz: seeLz,
          sort: sort,
          preferCache: preferCache
        )
        guard !Task.isCancelled, let self, generation == self.loadGeneration else { return }
        self.apply(page, replacing: false, generation: generation)
      } catch {
        guard !Task.isCancelled, let self, generation == self.loadGeneration else { return }
        didFail = true
        TiebaStatusPill.shared.show(message: TiebaErrorCopy.message(for: error), style: .error)
      }
    }
  }

  /// 外观档（卡片 ↔ 扁平）切档：行几何全变，上一轮模型即便内容没变也不能复用
  ///（复用判据只比内容指纹与宽度，看不见几何）。清掉备忘 ⇒ 下一趟整页按新几何重测。
  override func discardReuseMemoForAppearance() {
    lastPublishedModels = []
    lastPublishedFingerprints = [:]
    lastPublishedPostIds = []
    lastPublishedWidth = 0
    lastPublishedToolbar = ""
  }

  override var driverKeyPrefix: String { "thread-\(threadId)" }

  /// 行模型构建 + 两族度量。
  ///
  /// 页键 / 宽度闸门 / 发布序号 / 回主双守卫都交给 `TiebaRowPageDriver.publishPrepared`；
  /// 本方法只剩两件事：`prepare` 里造模型 + 整页测量，`land` 里落地（页记录 / setPage /
  /// 工具栏刷新 / 媒体可见性）。
  override func publish(fresh: Bool) {
    publish(fresh: fresh, samePageAppend: false)
  }

  // MARK: - 首屏两段发布（B5）

  /// 首屏第一段发布的回复数（不含主贴）：主贴 + 前 4 楼先落地，骨架据此先撤。
  static let firstScreenReplyHeadCount = 4
  /// 尾批让帧间隔（约一帧 @60Hz）：把控制权交回布局/CA 提交，尾批测量不与首帧抢核。
  static let firstScreenFrameDelay: Duration = .milliseconds(16)

  // MARK: - 列表事件

  override func handlePostEvent(_ index: Int, _ event: TiebaPostRowEvent) {
    guard rowPosts.indices.contains(index) else { return }
    let post = rowPosts[index]
    switch event {
    case .avatar:
      guard !post.authorId.isEmpty else { return }
      TiebaNavigator.shared.navigate(.user(uid: post.authorId))
    case .agree:
      toggleAgree(post)
    case .copyContent:
      TiebaSceneHaptics.fire("press")
      TiebaClipboard.setString(post.plainText.isEmpty ? "[图片/视频/音频]" : post.plainText)
      TiebaSceneHaptics.fire("action-success")
      TiebaStatusPill.shared.show(message: "已复制", style: .success)
    case .copyTitle:
      let title = (thread?.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard title.isEmpty == false else { return }
      TiebaClipboard.setString(title)
      TiebaSceneHaptics.fire("action-success")
      TiebaStatusPill.shared.show(message: "已复制标题", style: .success)
    case .share:
      share(post: post)
    case .copyLink:
      copyLink(postId: post.id)
    case .delete:
      // 本 App 只读，不提供删除写的入口；旧事件保留兼容但无动作。
      break
    case .subPosts:
      openSubPosts(post)
    case .image(let mediaIndex, let rect):
      openImageBrowser(post: post, index: mediaIndex, rect: rect)
    case .link(let url):
      TiebaLinkOpener.open(url)
    case .user(let uid):
      guard !uid.isEmpty else { return }
      TiebaNavigator.shared.navigate(.user(uid: uid))
    case .toggleSeeLz:
      let previous = seeLz
      seeLz.toggle()
      reloadReplies(rollbackSeeLz: previous)
    case .selectSort(let next):
      guard next != sort else { return }
      let previous = sort
      sort = next
      TiebaSceneHaptics.fire("toggle")
      reloadReplies(rollbackSort: previous)
    }
  }
}
