// 帖子详情（旧实现）：数据 TiebaThreadAPI，列表 = 
// TiebaKindListContentView 的 post 行（TiebaPostRowMetrics/TiebaPostRowView），
// 主贴 + 回复工具栏是第 0 行，浮动胶囊/更多 sheet/跳页全在原生。
//
// 旧实现的三个全局 store 均有原生替身：会话/Cookie = TiebaBackgroundSnapshot，
// 楼中楼父帖 = 楼中楼页自行从 pbFloor 响应取（旧实现父帖缓存只是跳转前
// 快照），媒体互斥/离屏暂停 = TiebaThreadMediaCoordinator。
import UIKit

final class TiebaThreadViewController: TiebaPostListPageController, TiebaNativeScreen {
  var screenRightBarItems: [UIBarButtonItem]? { forumBarItems() }

  let threadId: String
  /// 进帖阅读来源（话题/热榜 → 帖子）：仅 init 时从桥一次性消费，页面本地保留格式化后的短标签；
  /// 深链或其它入口无记录时为空串（顶栏不渲染）。不参与路由/协议/模型，也不在滚动或刷新时重算。
  let readingSourceLabel: String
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
  var collectionPending = false
  var pollDrafts: [String: Set<Int>] = [:]
  var pendingReplyID: String?

  let floatingBar = TiebaThreadFloatingBar(frame: .zero)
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
  /// 上一轮发布的行身份缓存（键 = post id）：内容摘要与字体/外观世代未变时复用。
  var lastPublishedIdentityCache: [String: TiebaPostIdentityCacheEntry] = [:]
  /// 上一轮发布的行 id（与 lastPublishedModels 同序）：纯追加判据直接比它，免去每次 map 整页 id。
  var lastPublishedPostIds: [String] = []
  var subpostsReturnAnchor: (id: String, restore: @MainActor () -> Void)?
  var lastPublishedWidth: CGFloat = 0
  var lastPublishedToolbar = ""
  /// 切排序/只看楼主成功后，下一次落地要把列表滚回回复顶部（而不是停在旧深滚动位）。
  var pendingScrollRepliesToTop = false
  /// 显示设置（现读偏好；布局路径不重复查 KV）。
  private var showShortcut = true
  /// 控制浮条入场只在该次 appear 后触发一次，避免 viewWillAppear 的
  /// applyChromeVisibility 与 viewDidAppear 各推一次。
  private(set) var hasAppeared = false

  /// 主帖与连续回复行共用页面边距。
  override var skeletonVariant: TiebaSkeletonVariant { .threadReading }
  override var skeletonCount: Int { 5 }
  override var skeletonInsetTop: CGFloat { 0 }
  override var readingToolbarHeight: CGFloat { showShortcut ? floatingBar.bounds.height : 0 }
  override var emptySecondaryText: String { "还没有人回复这个帖子" }

  /// 类型化入口：参数由 TiebaNativeRouteTable 从 TiebaRoute.thread 解好，
  /// 页面不再自己从字符串读回。
  init(threadId: String, postId: String?, seeLz: Bool, fromFavorites: Bool) {
    self.threadId = threadId
    // 阅读来源上下文只消费一次（取出即删）：保留格式化标签在页面本地，避免滚动/首包/翻页重算或重复取。
    self.readingSourceLabel = TiebaReadingContextStore.consume(threadId: threadId)?.sourceLabel ?? ""
    // 快照只在首帧消费一次（一次性交付）：未命中/深链进来都返回 nil。
    self.knownSnapshot = TiebaThreadSnapshots.consume(id: threadId)
    self.postId = postId
    self.pendingReplyID = postId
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
    if let moreSignalToken {
      TiebaThreadMoreSignal.shared.remove(moreSignalToken)
    }
  }

  // MARK: - 生命周期

  override func viewDidLoad() {
    super.viewDidLoad()
    applyPalette()
    installSharedSubviews()
    NotificationCenter.default.addObserver(self, selector: #selector(favoriteChanged(_:)),
      name: TiebaFavoriteChanges.changed, object: nil)
    syncFavoriteChange()
    // 进帖直接显示骨架屏（需求）：不再用列表快照预渲染"已知主贴卡"。
    // knownSnapshot 仅保留给右上角吧名首帧展示（见 forumBarItems）。
    configureSharedList()
    // 帖子行的 conversation 分隔由 TiebaPostRowPlan 统一画（回复从 body 列起笔），
    // 关闭列表的卡片档行距缝隙，避免双分隔/灰带。
    list.separatorHeight = 0
    // 没有已知主贴卡后，进帖转场走系统原生 push（Hero 配对目标已不存在，
    // 见 TiebaNavigator.armHero），也不再整页压暗；骨架行按常规入场动画出现。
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
    floatingBar.pinToBottom(of: view)
    floatingBar.onAction = { [weak self] action in self?.handleBarAction(action) }
    moreSignalToken = TiebaThreadMoreSignal.shared.observe { [weak self] threadId, action in
      guard let self, self.viewIfLoaded?.window != nil,
        threadId.isEmpty || threadId == self.threadId else { return }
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
    TiebaPerformanceCenter.shared.setScene(.reading, owner: self, visible: true)
    if let anchor = subpostsReturnAnchor {
      subpostsReturnAnchor = nil
      if let index = rowIndexById[anchor.id] {
        list.collectionView.layoutIfNeeded()
        anchor.restore()
        if UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning,
          let cell = list.collectionView.cellForItem(at: IndexPath(item: index, section: 0)) {
          UIAccessibility.post(notification: .layoutChanged, argument: cell)
        }
      } else {
        TiebaStatusPill.shared.show(message: "原楼层已不在当前列表", style: .info)
      }
    }
    // 不再对已在推入转场中露出的列表/骨架重设透明度再淡入（那会在转场落点闪一下空白）。
    hasAppeared = true
    syncFavoriteChange()
    // 浮条只在 chrome 层做轻量浮入，不动列表/骨架。
    floatingBar.playEntranceIfNeeded()
  }

  override func viewWillDisappear(_ animated: Bool) {
    hasAppeared = false
    super.viewWillDisappear(animated)
    TiebaPerformanceCenter.shared.setScene(.reading, owner: self, visible: false)
  }

  /// 偏好/主题可能在本屏离开期间被改（设置页）：每次出现现读。
  override func refreshPreferences() {
    showShortcut = TiebaPreferenceSnapshot.bool("showShortcutInThread", default: true)
  }

  override func sessionDidChange() {
    leadingMediaHeight = 0
    applyInsets()
    subpostsReturnAnchor = nil
    // 收藏态/赞踩/屏蔽等账号相关展示不能跨号沿用：清空当前内容与在途首屏发布，
    // 由 base 重新按新账号拉取（旧账号响应按代际丢弃）。
    // 行模型烘进了账号相关字段（canDelete）/当前色板：换号后必须丢复用重测。
    discardReuseMemoForAppearance()
    pendingAnchorRecoveryNotice = false
    collectionPending = false
    pollDrafts.removeAll()
    pendingReplyID = nil
    isCollected = false
    thread = nil
    mainPost = nil
    posts = []
    rowPosts = []
    rowIdentities = []
    rowIndexById = [:]
    lastPublishedFingerprints = [:]
    lastPublishedIdentityCache = [:]
    currentPage = 1
    totalPages = 0
    hasMore = false
    pendingScrollRepliesToTop = false
    syncFloatingBar()
    super.sessionDidChange()
  }

  /// 翻页/切排序回顶时 didScroll 被程序化滚动掐掉：这里同步复位底栏浮条与顶栏
  /// 吧名→标题的阅读上下文（Reduce Motion 下直接终态）。
  override func scrollListToTop(animated: Bool) {
    super.scrollListToTop(animated: animated)
    updateForumReadingContext(resetToTop: true)
  }

  /// 以导航栏下缘为基准，允许高楼的顶部已滚出屏幕。
  func restoreReadingPosition(index: Int, offset: CGFloat) {
    let scroll = list.collectionView
    guard scroll.numberOfSections > 0, index < scroll.numberOfItems(inSection: 0),
      let frame = scroll.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame
    else { return }
    let top = -scroll.adjustedContentInset.top
    let bottom = max(top, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
    let target = min(max(frame.minY - offset + top, top), bottom)
    guard abs(target - scroll.contentOffset.y) > 0.5 else { return }
    list.withoutScrollCallbacks { scroll.contentOffset.y = target }
    updateForumReadingContext(scrollView: scroll)
  }

  override func handleSharedScroll(_ scrollView: UIScrollView) {
    if scrollView.isDragging || scrollView.isTracking {
      pendingReplyID = nil
      pendingScrollRepliesToTop = false
    }
    handleScroll(scrollView)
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
    reloadTask = TiebaLoadTrace.run("thread", owner: self) { [weak self] in
      defer {
        // 期间被更新的代际（切排序/切只看楼主）接管：它自己收尾 isLoading。
        if let self, generation == self.loadGeneration {
          self.isLoading = false
          self.isUserRefresh = false
          self.list.endRefreshing()
        }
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
        TiebaLoadTrace.current?.finish(Task.isCancelled ? "cancelled" : "failure")
        guard !Task.isCancelled, let self, generation == self.loadGeneration else { return }
        // 带楼锚点（回复 pid）进帖时，那条回复可能已被删除：服务端按 pid 找不到
        // 楼层就整页报错，前端只剩「帖子已被删除」（推荐流/搜索里「回复：…」卡
        // 点进来正是这条路径）。只有服务端业务错误才清锚点重取；网络抖动/离线不能
        // 丢掉用户要定位的楼层，直接按错误展示让用户重试。
        if let anchored = self.postId, !anchored.isEmpty, error is TiebaViewModelError {
          self.postId = nil
          self.pendingReplyID = nil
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
    loadMoreTask = TiebaLoadTrace.run("thread.more", owner: self) { [weak self] in
      var didFail = false
      defer {
        if let self, generation == self.loadGeneration {
          // 成功保持 isLoadingMore 到后台测量真正 land（publish land 收口），避免测量期重复触底。
          if didFail {
            self.isLoadingMore = false
            self.loadMoreAwaitingLand = false
            self.list.footerState = .retry
          }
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
        self.loadMoreAwaitingLand = true
        self.apply(page, replacing: false, generation: generation)
      } catch {
        TiebaLoadTrace.current?.finish(Task.isCancelled ? "cancelled" : "failure")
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
    // 内容指纹只跟帖子内容有关，与外观/字号/主题/宽度无关：保留缓存，重推时只重建
    // 身份与行模型，不重算整页内容摘要；内容替换/单行 patch 各自负责失效。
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
  override func publish(fresh: Bool, anchor: TiebaListContentAnchor? = nil) {
    publishPage(fresh: fresh, anchor: anchor)
  }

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
    case .replyDraft:
      TiebaLocalDraftEditor.open(from: self, thread: threadId, post: post)
    case .copyContent:
      TiebaClipboard.setString(TiebaPostRowText.orderedText(post, filter: .load()))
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
