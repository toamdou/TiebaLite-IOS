// 帖子详情（原 src/app/thread/[id].tsx）：数据 TiebaThreadAPI，列表 = 
// TiebaKindListContentView 的 post 行（TiebaPostRowMetrics/TiebaPostRowView），
// 主贴 + 回复工具栏是第 0 行，浮动胶囊/更多 sheet/跳页全在原生。
//
// 旧页的三个 JS store 均有原生替身：会话/Cookie = TiebaBackgroundSnapshot，
// 楼中楼父帖 = 楼中楼页自行从 pbFloor 响应取（原 parentPostCache 只是跳转前
// 快照），媒体互斥/离屏暂停 = TiebaThreadMediaCoordinator。
import UIKit

final class TiebaThreadViewController: TiebaPostListPageController, TiebaNativeScreen {
  var screenTitle: String? { nil }
  var screenRightBarItems: [UIBarButtonItem]? { forumBarItems() }

  private let threadId: String
  /// 进帖定位锚点（回复 pid）。带锚点取页失败时会清空重试一次（见 reload），
  /// 所以是 var。
  private var postId: String?
  private let fromFavorites: Bool
  let knownSnapshot: TiebaThreadSnapshot?
  /// 右上角吧名栏的构建缓存：每次 apply/loadMore 都走 syncNativeScreenChrome →
  /// forumBarItems()，若每次都新建 customView，头像会重新走一遍异步加载而闪一下
  ///（用户实证"加载更多时右上角闪"）。签名（吧名|头像|是否显示吧名）不变就复用同一组 item。
  var cachedForumBarSignature: String?
  var cachedForumBarItems: [UIBarButtonItem]?
  private var seeLz: Bool
  /// 回复排序（三档：热门/正序/倒序）。默认热门——服务端三档里热门是"按热度看帖"
  /// 最常用的入口，正/倒序是浏览顺序。
  private var sort: TiebaThreadSort = .hot
  private var isCollected: Bool

  private let floatingBar = TiebaThreadFloatingBar()
  #if DEBUG
  /// 无头 UI 冒烟：自动打开第一条有楼中楼的回复，供楼中楼页截图验收。
  private var didAutoOpenSubposts = false
  #endif

  var thread: TiebaThreadInfo?
  /// 回复（不含主贴）。
  private var posts: [TiebaThreadPost] = []
  /// 钉住的主贴（原 JS 的 pinnedMainPost）：正序/倒序、只看楼主、翻页都不动它，
  /// 只有整页跳转/首包才更新；否则"切排序"会把主贴卡一起换掉甚至换没。
  var mainPost: TiebaThreadPost?
  private var totalPages = 0
  var recordedVisit = false
  private var moreSignalToken: UUID?
  /// 长帖保留上限（原 MAX_POSTS）：头楼保留，其余丢弃最早追加的尾部之外的头。
  private static let maxPosts = 400
  /// 上一轮 publish 的模型 + 行指纹（键 = post id）：行内容未变的行直接复用
  /// 模型实例——feed 族有 isSameRaw 逐行复用，post 族此前每次 publish 都全量
  /// 重造整页（触底加载 400 楼全部重测，后台数百 ms 与滚动抢 CPU）。
  private var lastPublishedModels: [TiebaPostRowModel] = []
  private var lastPublishedFingerprints: [String: String] = [:]
  private var lastPublishedWidth: CGFloat = 0
  private var lastPublishedToolbar = ""
  /// 首屏尾批任务（B5 两段发布的第二段）。
  private var firstScreenTailTask: Task<Void, Never>?
  /// 首屏两段发布是否处于「头批已发、尾批未发」的窗口（首次填充时短暂为 true）。
  private var firstScreenStagingActive = false
  /// 首个页面是否已落地：渐进发布只发生在它之前（之后的 fresh 换页说明已有内容、
  /// 骨架早撤了，再做截断只会让已渲染的列表闪一下缺行）。
  private var hasLandedFirstPage = false
  /// 显示设置（现读偏好；布局路径不重复查 KV）。
  private var showShortcut = true
  /// 控制浮条入场只在该次 appear 后触发一次，避免 viewWillAppear 的
  /// applyChromeVisibility 与 viewDidAppear 各推一次。
  private var hasAppeared = false

  override var skeletonVariant: TiebaSkeletonVariant { .post }
  override var skeletonCount: Int { 5 }
  override var skeletonInsetTop: CGFloat { 12 }
  /// Toast.tsx 的 pill 停在 bottom = insets.bottom + 96。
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

  deinit {
    if let moreSignalToken {
      Task { @MainActor in TiebaThreadMoreSignal.shared.remove(moreSignalToken) }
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
    list.onScroll = { [weak self] scrollView in self?.handleScroll(scrollView) }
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
    if isFirstAppearance { playFirstScreenEntrance() }
  }

  /// M-B ④：帖子页首屏入场（仅首次 viewDidAppear）。
  ///
  /// 为什么只动 list/skeleton：系统导航栏是 push 转场在管，这里再位移会与转场打架；
  /// 列表与骨架才是这个页面"自己"的首屏内容。12pt 上移 + 淡入走 `.fluid`
  /// （iOS 26 系统弹簧，ζ=1 临界，收尾干净），用精确版 `animate(motion:fade:)`：
  /// Reduce Motion 下位移立即落定、只剩 0.15s 淡入，绝不会出现"整屏上下滑"。
  /// 不进滚动回调，不做布局/约束动画（只动合成层 transform/opacity）。
  private func playFirstScreenEntrance() {
    guard TiebaMotionWiring.allowsDecorativeMotion else { return }
    let targets: [UIView] = [list, skeletonView].filter { $0.isHidden == false && $0.window != nil }
    guard targets.isEmpty == false else { return }
    for target in targets {
      target.layer.removeAnimation(forKey: "tieba.motion.firstScreen")
      target.transform = CGAffineTransform(translationX: 0, y: 12)
      target.alpha = 0
    }
    TiebaMotionSpec.animate(
      .fluid,
      motion: {
        for target in targets { target.transform = .identity }
      },
      fade: {
        for target in targets { target.alpha = 1 }
      },
      completion: { _ in
        // 动画被页面消失/回收打断时兜底落终态，避免下次露出是半透明/偏移的。
        for target in targets {
          target.transform = .identity
          target.alpha = 1
        }
      }
    )
  }

  override func viewWillDisappear(_ animated: Bool) {
    hasAppeared = false
    super.viewWillDisappear(animated)
  }

  /// 偏好/主题可能在本屏离开期间被改（设置页）：每次出现现读。
  override func refreshPreferences() {
    showShortcut = TiebaPreferenceSnapshot.bool("showShortcutInThread", default: true)
  }

  /// 主题色板（基类实现）+ 已知主贴占位同色（骨架期可见，必须一起换色）。
  /// 主题变化（含跟随系统时的实时切换）→ 重取主题重刷自绘色（页面底色/列表色板/页头）。
  func screenThemeDidChange() {
    applyPalette()
    floatingBar.configure(
      hasAgree: thread?.hasAgree ?? false,
      zanNum: thread?.zanNum ?? 0,
      isCollected: isCollected,
      palette: list.palette.base
    )
  }

  override func applyPalette() {
    super.applyPalette()
    // Conversation reading canvas 与 hero 都回到系统内容面；层级由 hairline/shadow 表达。
    view.backgroundColor = .systemBackground
    list.backgroundColor = .clear
  }

  /// 列表自带 refreshControl 且 contentInsetAdjustmentBehavior = .never：顶部内白自补。
  /// 底部让位浮动胶囊（旧页 paddingBottom = insets.bottom + 80/12 同值）。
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
      list.endRefreshing()
      return
    }
    guard !threadId.isEmpty else {
      list.endRefreshing()
      showState(.error("缺少帖子 ID"))
      return
    }
    isLoading = true
    loadGeneration += 1
    let generation = loadGeneration
    if posts.isEmpty { showState(.loading) }
    Task { @MainActor in
      defer {
        // 期间被更新的代际（切排序/切只看楼主）接管：它自己收尾 isLoading。
        if generation == self.loadGeneration { self.isLoading = false }
        self.isUserRefresh = false
        self.list.endRefreshing()
      }
      do {
        let page = try await TiebaThreadAPI.page(
          threadId: self.threadId,
          page: 1,
          postId: self.postId,
          seeLz: self.seeLz,
          sort: self.sort,
          // 首次进入 / 返回本页：先拿缓存，命中即出内容（SWR 再后台补新）。
          // 只有下拉刷新才绕过缓存。
          preferCache: !self.isUserRefresh
        )
        self.apply(page, replacing: true, generation: generation)
        if generation == self.loadGeneration, self.isUserRefresh {
          TiebaSceneHaptics.fire("toggle")
        }
      } catch {
        guard generation == self.loadGeneration else { return }
        // 带楼锚点（回复 pid）进帖时，那条回复可能已被删除：服务端按 pid 找不到
        // 楼层就整页报错，前端只剩「帖子已被删除」（推荐流/搜索里「回复：…」卡
        // 点进来正是这条路径）。清掉锚点重取一次：帖子本体还在就正常打开，只是
        // 落不到被推荐的那一楼。
        if let anchored = self.postId, !anchored.isEmpty {
          self.postId = nil
          self.isLoading = false
          self.reload()
          TiebaStatusPill.shared.show(message: "该回复可能已被删除，已打开帖子", style: .info)
          return
        }
        if self.posts.isEmpty {
          self.showState(.error(error.localizedDescription))
        } else {
          TiebaStatusPill.shared.show(message: "加载失败", style: .error)
        }
      }
    }
  }

  /// 只看楼主 / 排序：只重取回复（主贴卡与工具栏整块不动，也不出现骨架）。
  /// 与 reload() 的区别只有两点：keepMain（不覆盖钉住的主贴）与不换页键。
  private func reloadReplies() {
    // 点了就换：作废在飞的旧请求（代际自增）而不是被 isLoading 挡回去——挡回去的话
    // 药丸已显示新档位、列表还是上一次的内容（用户实证"残留切换前的内容"）。
    loadGeneration += 1
    let generation = loadGeneration
    isLoading = true
    // 换档要等一次服务端往返（~1.3s）：期间挂个 spinner 药丸，否则点完界面毫无反应
    //（用户实证"没有加载动画"）。
    pill.show(text: "正在加载", progress: nil)
    Task { @MainActor in
      defer {
        if generation == self.loadGeneration { self.isLoading = false }
        self.isUserRefresh = false
        self.list.endRefreshing()
      }
      do {
        let page = try await TiebaThreadAPI.page(
          threadId: self.threadId,
          page: 1,
          postId: nil,
          seeLz: self.seeLz,
          sort: self.sort,
          // 换排序/只看楼主是用户显式动作，他要的是按新档位重新拉一遍，不吃缓存。
          preferCache: false
        )
        self.apply(page, replacing: true, generation: generation, keepMain: true)
        if generation == self.loadGeneration { self.pill.hide() }
      } catch {
        guard generation == self.loadGeneration else { return }
        TiebaStatusPill.shared.show(message: "加载失败", style: .error)
      }
    }
  }

  override func loadMore() {
    guard hasMore, !isLoading, !isLoadingMore, currentPage > 0 else { return }
    isLoadingMore = true
    list.footerState = .loading
    let generation = loadGeneration
    Task { @MainActor in
      defer {
        self.isLoadingMore = false
        // 代际不符 = 期间已整页替换（只看楼主/倒序/跳页）：footer 交给新代际的 apply。
        if generation == self.loadGeneration {
          self.list.footerState = self.hasMore ? .more : .none
        }
      }
      do {
        let page = try await TiebaThreadAPI.page(
          threadId: self.threadId,
          page: self.currentPage + 1,
          postId: nil,
          seeLz: self.seeLz,
          sort: self.sort,
          preferCache: !self.isUserRefresh
        )
        guard generation == self.loadGeneration else { return }
        self.apply(page, replacing: false, generation: generation)
      } catch {
        guard generation == self.loadGeneration else { return }
        TiebaStatusPill.shared.show(message: "加载失败", style: .error)
      }
    }
  }

  private func jump(to page: Int) {
    guard !isLoading else { return }
    isLoading = true
    loadGeneration += 1
    let generation = loadGeneration
    Task { @MainActor in
      defer {
        if generation == self.loadGeneration { self.isLoading = false }
      }
      do {
        let result = try await TiebaThreadAPI.page(
          threadId: self.threadId,
          page: page,
          postId: nil,
          seeLz: self.seeLz,
          sort: self.sort
        )
        guard generation == self.loadGeneration else { return }
        self.apply(result, replacing: true, generation: generation)
        if result.current == page {
          self.list.scrollToTop(animated: true)
        } else {
          TiebaStatusPill.shared.show(message: "跳转失败", style: .error)
        }
      } catch {
        guard generation == self.loadGeneration else { return }
        TiebaStatusPill.shared.show(message: "跳转失败", style: .error)
      }
    }
  }

  /// keepMain = 只看楼主/正序倒序的"只换回复"：主贴引用与页键都不动（换页键会让
  /// 列表走整页 reload，观感像整页重新加载了一遍——用户实证）。
  private func apply(
    _ page: TiebaThreadPage,
    replacing: Bool,
    generation: Int,
    keepMain: Bool = false
  ) {
    guard generation == loadGeneration else { return }
    var trimmed = false
    if replacing {
      thread = page.thread ?? thread
      // 楼主楼恒按 floor == 1 定位；倒序/只看楼主时服务端可能整页都不回吐楼主楼，
      // 那就保留上一份钉住的主贴（换掉 = 主贴卡整块消失，用户实证"切排序主贴没了"）。
      if !keepMain,
        let op = page.posts.first(where: { $0.floor == 1 }) ?? (postId == nil ? page.posts.first : nil)
      {
        mainPost = op
      }
      posts = page.posts.filter { $0.id != mainPost?.id }
    } else {
      thread = page.thread ?? thread
      // 服务端每页都会回吐楼主楼层：按 id 去重（主贴单独钉着，不进回复数组）。
      let existing = Set(posts.map(\.id))
      posts.append(contentsOf: page.posts.filter { !existing.contains($0.id) && $0.id != mainPost?.id })
      if posts.count > Self.maxPosts {
        posts = Array(posts.suffix(Self.maxPosts))
        // 裁尾丢头会整体前移既有行下标，而快照标识是位置身份 (pageKey#index)：必须视同
        // 整页替换（换页键重测），否则屏上 cell 还显旧楼、行内事件已指向别的楼。
        trimmed = true
      }
    }
    currentPage = page.current
    totalPages = page.total
    hasMore = page.hasMore
    if posts.isEmpty, page.hasMore {
      hasMore = true
    }
    // 主贴是钉住的：没有回复时不能走整页空态（那会把主贴卡一起藏起来——用户
    // 实证"点只看楼主后整页变暂无回复、连主贴都没了"），只在页脚说明。
    if posts.isEmpty, mainPost == nil {
      showState(.empty)
    } else {
      showList()
      list.footerState = posts.isEmpty ? .empty : (hasMore ? .more : .none)
      // ⚠️ 只有"整页替换"才换页键。loadMore 是**追加**：换键 = 快照里所有
      // item 标识 (pageKey#index) 全变 → TiebaKindListView 走 applySnapshotUsingReloadData，
      // 可见楼层 cell 全部回收重建（每行 UITextView 全文重排 10-30ms、图片请求重发、
      // 可见 GIF 从第 0 帧重播、滚动位置可能弹动）。
      // 同页键 + 行数变化走的是另一条路（TiebaKindListView.setPage 的 isSamePage 分支）：
      // diff 追加 + 可见行重配 → 页码等行内内容照样刷新，但 cell 不重建。
      publish(fresh: (replacing && !keepMain) || trimmed)
    }
    floatingBar.configure(
      hasAgree: thread?.hasAgree ?? false,
      zanNum: thread?.zanNum ?? 0,
      isCollected: isCollected,
      palette: list.palette.base
    )
    recordVisitIfNeeded()
    if let host = parent as? TiebaRouteHostViewController { host.syncNativeScreenChrome() }
    #if DEBUG
    if ProcessInfo.processInfo.environment["TIEBA_UI_OPEN_SUBPOSTS"] == "1",
      didAutoOpenSubposts == false,
      let post = posts.first
    {
      didAutoOpenSubposts = true
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
        self?.openSubPosts(post)
      }
    }
    #endif
  }

  /// 外观档（卡片 ↔ 扁平）切档：行几何全变，上一轮模型即便内容没变也不能复用
  ///（复用判据只比内容指纹与宽度，看不见几何）。清掉备忘 ⇒ 下一趟整页按新几何重测。
  override func discardReuseMemoForAppearance() {
    lastPublishedModels = []
    lastPublishedFingerprints = [:]
    lastPublishedWidth = 0
    lastPublishedToolbar = ""
  }

  override var driverKeyPrefix: String { "thread-\(threadId)" }

  /// 后台测量结果盒：prepare 在 detached 上写、land 在主线程读；两者在**同一个 Task 内
  /// 顺序 await**（写在前、读在后），不存在并发访问 —— 这是 @unchecked Sendable 的论据。
  private final class PreparedThreadPage: @unchecked Sendable {
    var models: [TiebaPostRowModel] = []
    var posts: [TiebaThreadPost] = []
    var identities: [TiebaRowDiff.Entry.Identity] = []
    var fingerprints: [String: String] = [:]
  }

  /// 行模型构建 + 两族度量。
  ///
  /// 页键 / 宽度闸门 / 发布序号 / 回主双守卫都交给 `TiebaRowPageDriver.publishPrepared`；
  /// 本方法只剩两件事：`prepare` 里造模型 + 整页测量，`land` 里落地（页记录 / setPage /
  /// 工具栏刷新 / 媒体可见性）。
  override func publish(fresh: Bool) {
    publish(fresh: fresh, samePageAppend: false)
  }

  /// publish 的统一实现。
  ///
  /// - Parameter samePageAppend: true = 走 `TiebaRowPageDriver.appendPrepared` 同页增量
  ///   入口（首屏尾批）：页键不变、不做 fresh/appendOnly 判定；false = 常规
  ///   `publishPrepared`（fresh 换键 / appendOnly 判据都归它）。
  private func publish(fresh: Bool, samePageAppend: Bool) {
    // 行来源 = 钉住的主贴（第 0 行）+ 回复；主贴卡与回复工具栏只挂在第 0 行上。
    let allSource = threadPageSource
    // [B5] 首屏两段发布（见 scheduleFirstScreenTailAppend）：首次填充整页时第一段只发
    // 「主贴 + 前 4 楼」，骨架据此先撤；其余楼层后台测完后经同页增量入口补齐。
    if fresh { cancelFirstScreenStaging() }
    let staging = fresh && !hasLandedFirstPage && allSource.count > firstScreenHeadCount
    if staging { firstScreenStagingActive = true }
    let source = staging ? Array(allSource.prefix(firstScreenHeadCount)) : allSource
    let generation = loadGeneration
    // 纯追加判据：新行以旧行**逐行为前缀**（只比 id，O(行数) 的整数比较）。
    // 加载下一页时成立 ⇒ 驱动不换页键 ⇒ diffable 只 insert 尾部，既有 cell 不销毁。
    // 内容变化（点赞/编辑/换排序）由内容身份 diffable 处理，不该靠换页键 ——
    // 换键是整页 reload，而那恰好发生在"滚到底加载下一页"这一刻。
    let previousIds = lastPublishedModels.map(\.post.id)
    let appendOnly =
      !previousIds.isEmpty
      && source.count >= previousIds.count
      && zip(source, previousIds).allSatisfy { $0.id == $1 }
    let threadAuthorId = thread?.authorId ?? ""
    let forumName = thread?.forumName ?? ""
    let threadTitle = thread?.title ?? ""
    let mainId = mainPost?.id
    // 进帖转场的配对 id 在跨域之前算好（detached 块里不读 self）。
    let heroThreadId = threadId
    let toolbar = toolbarModel()
    let preferences = TiebaPostPreferences.load()
    let blockFilter = TiebaPostBlockFilter.load()
    let palette = list.palette.base
    let accountUid = TiebaBackgroundSnapshot.shared.uid
    let hideBlocked = TiebaPreferenceSnapshot.bool("hideBlockedContent", default: false)
    // 行复用输入：上一轮模型/指纹 + 宽度/工具栏（变化即全量重造）。
    // 工具栏指纹**不含页码**：翻页只刷工具栏，见下面 toolbarFingerprint 的注释。
    let previousById = Dictionary(
      lastPublishedModels.map { ($0.post.id, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    let previousFingerprints = lastPublishedFingerprints
    let previousWidth = lastPublishedWidth
    let previousToolbar = lastPublishedToolbar
    // 页码**不进**指纹：翻页只改工具栏那行文案，主贴行的行高/plan/正文都不变。
    // 进了指纹就是每翻一页把主贴卡重建 + 重测一次（正文一次完整 CoreText 排版）。
    let toolbarFingerprint = "\(toolbar.replyNum)|\(toolbar.seeLz)|\(toolbar.sort.rawValue)"
    let box = PreparedThreadPage()
    let prepare: @Sendable (String, CGFloat) -> Void = { key, width in
      var models: [TiebaPostRowModel] = []
      var kept: [TiebaThreadPost] = []
      var identities: [TiebaRowDiff.Entry.Identity] = []
      var fingerprints: [String: String] = [:]
      for post in source {
        // 主贴缺失（深链落中间页/切排序）时第 0 行不能顶替成主贴：它会被渲染成主贴卡
        //（放大头像、注入标题、挂主帖工具栏）并躲过下面的 hideBlocked 过滤 —— 与 apply() 同口径。
        let isMain = mainId.map { $0 == post.id } ?? false
        if hideBlocked, !isMain {
          if blockFilter.isUserBlocked(uid: post.authorId, name: post.authorName) { continue }
          if blockFilter.isContentBlocked(post.plainText) { continue }
        }
        // 内容指纹只算一次：既是模型复用判据，也是 diffable/帧高缓存的内容身份来源。
        let fingerprint = Self.postFingerprint(post)
        fingerprints[post.id] = fingerprint
        identities.append(TiebaPostRowIdentity.make(post, fingerprint: fingerprint))
        // 未变行复用：同一 id、行指纹相同、宽度与主贴工具栏未变 → 上一份模型
        // 原样复用（emoji 升级缓存/plan/测量全部继承，零重测）。
        if width == previousWidth,
           let prev = previousById[post.id],
           previousFingerprints[post.id] == fingerprint,
           (!isMain || toolbarFingerprint == previousToolbar)
        {
          models.append(prev)
          kept.append(post)
          continue
        }
        models.append(TiebaPostRowModel(
          pageKey: key,
          index: models.count,
          post: post,
          isMain: isMain,
          canDelete: !accountUid.isEmpty && post.authorId == accountUid,
          threadAuthorId: threadAuthorId,
          toolbar: isMain ? toolbar : nil,
          preferences: preferences,
          blockFilter: blockFilter,
          palette: palette,
          forumName: forumName,
          containerWidth: width,
          title: threadTitle,
          // 进帖转场的目标端：只有主贴卡参与配对（回复卡不配对，避免与
          // 列表里的行抢同一个 id）。
          heroThreadId: isMain ? heroThreadId : nil
        ))
        kept.append(post)
      }
      box.models = models
      box.posts = kept
      box.identities = identities
      box.fingerprints = fingerprints
    }
    let land: @MainActor (String) -> Void = { [weak self] key in
      guard let self else { return }
      self.hasLandedFirstPage = true
      self.rowPosts = box.posts
      self.lastPublishedModels = box.models
      self.lastPublishedFingerprints = box.fingerprints
      self.lastPublishedWidth = self.driver.publishedWidth
      self.lastPublishedToolbar = toolbarFingerprint
      // 复用主贴行时把新页码就地写回模型：主贴行沿用同一实例，行视图的 apply 会按身份
      // 提前返回，页码只能走「就地更新 + 只刷工具栏」；写回放在 MainActor 上，
      // 避免后台测量线程去动行视图已经持有的模型。
      if let main = box.models.first(where: { $0.isMain }) { main.updateToolbar(toolbar) }
      TiebaPostRowMetrics.shared.prepare(pageKey: key, models: box.models)
      TiebaKindRowPages.shared.publish(
        pageKey: key, kinds: Array(repeating: .post, count: box.models.count))
      self.list.setPage(pageKey: key, identities: box.identities)
      // 主贴行（下标 0）的模型实例没换，重配时 apply 直接返回 —— 页码必须显式只刷工具栏，
      // 否则翻页后工具栏还停在上一个页码。
      self.list.refreshToolbar(index: 0)
      self.refreshMediaVisibility()
      // [B5] 头批（主贴 + 前 4 楼）已上屏：让帧后把其余楼层经同页增量入口补齐。
      if staging {
        self.scheduleFirstScreenTailAppend(headKey: key, generation: generation)
      }
    }
    if samePageAppend {
      driver.appendPrepared(prepare: prepare, land: land)
    } else {
      driver.publishPrepared(fresh: fresh, appendOnly: appendOnly, prepare: prepare, land: land)
    }
  }

  // MARK: - 首屏两段发布（B5）

  /// 首屏第一段发布的回复数（不含主贴）：主贴 + 前 4 楼先落地，骨架据此先撤。
  private static let firstScreenReplyHeadCount = 4
  /// 尾批让帧间隔（约一帧 @60Hz）：把控制权交回布局/CA 提交，尾批测量不与首帧抢核。
  private static let firstScreenFrameDelay: Duration = .milliseconds(16)

  /// 首屏第一段发布的行数：有主贴卡时 = 主贴 + 前 4 楼；深链没有主贴时 = 前 4 楼。
  private var firstScreenHeadCount: Int {
    (mainPost == nil ? 0 : 1) + Self.firstScreenReplyHeadCount
  }

  /// 当前行来源 = 钉住的主贴（第 0 行）+ 回复。首屏两段发布与尾批校验共用。
  private var threadPageSource: [TiebaThreadPost] {
    (mainPost.map { [$0] } ?? []) + posts
  }

  /// 取消渐进发布（下一趟 fresh 发布直接对齐全量）。
  private func cancelFirstScreenStaging() {
    firstScreenTailTask?.cancel()
    firstScreenTailTask = nil
    firstScreenStagingActive = false
  }

  /// 首屏尾批（两段发布的第二段）：头批已上屏、让过一帧后，把**其余楼层**交给
  /// `TiebaRowPageDriver.appendPrepared` 同页增量入口 —— 后台 prepare 按内容指纹/宽度
  /// 复用头批模型（不重测），只测新增行；落地时 diffable 只在尾部 insert，既有行不重建、
  /// 滚动位置不动。尾批的 prepare/land 就是"按当前数据源造整页"，因此它同时成为 driver
  /// 的 `lastPrepared`（旋转/分屏的同页重推仍会整页重建，不会只剩头批那几行）。
  ///
  /// 为什么不一次发全量：一次 publish 的 prepare 在后台把整页所有行测完才 land，首屏
  /// 16 楼 = 主贴正文 + 15 楼正文的 CoreText 串行排版，几十到上百毫秒；骨架要等它
  /// land 才撤。两段后首帧只要 5 行就能出，剩余楼层在用户看首屏的同时补齐。
  private func scheduleFirstScreenTailAppend(headKey: String, generation: Int) {
    guard firstScreenStagingActive, firstScreenTailTask == nil else { return }
    firstScreenTailTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: Self.firstScreenFrameDelay)
      guard let self else { return }
      defer {
        self.firstScreenTailTask = nil
        self.firstScreenStagingActive = false
      }
      // 期间数据被整页替换（切排序/只看楼主/返回重载）：本轮作废，由新代际自己发。
      guard !Task.isCancelled,
            generation == self.loadGeneration,
            self.pageKey == headKey,
            self.threadPageSource.count > self.firstScreenHeadCount
      else { return }
      self.publish(fresh: false, samePageAppend: true)
    }
  }

  /// 用容器宽预置 driver 的宽度闸门（首帧布局趟之前就位：数据先到时不必等布局再
  /// 补发一次发布）。
  ///
  /// 与基类 viewDidLayoutSubviews 用**同一算式**（行宽 = 容器宽 − 2×列内缩）：此时
  /// list 还没布局、bounds 为 0，用 view.bounds 顶替；`columnInset` 按同一容器宽
  /// 算，保证与布局趟读回的值一致。拿不到宽度（0）就跳过，退回基类的常规路径。
  private func primeDriverWidthIfNeeded() {
    guard driver.publishedWidth == 0 else { return }
    let containerWidth = view.bounds.width
    guard containerWidth > 0 else { return }
    let inset = TiebaLayout.columnInset(for: containerWidth)
    driver.updateWidth(containerWidth - inset * 2)
  }

  /// 行模型输入指纹：作者族 + 计数 + 内容段数/纯文本/图片档。不逐字段 Equatable
  /// （content 枚举带关联值），这些键覆盖行视图消费的一切。
  nonisolated private static func postFingerprint(_ post: TiebaThreadPost) -> String {
    var images = ""
    for segment in post.content {
      if case .image(let img) = segment {
        images += "|\(img.src)|\(img.bigSrc)|\(img.originSrc)|\(img.width)|\(img.height)"
      }
    }
    return "\(post.id)|\(post.floor)|\(post.authorId)|\(post.authorName)|\(post.authorNameShow)|\(post.authorPortrait)|\(post.authorLevel)|\(post.authorLevelName)|\(post.ipLocation)|\(post.createTimeMs)|\(post.agreeNum)|\(post.isAgree)|\(post.subPostNum)|\(post.content.count)|\(images)|\(post.plainText)"
  }

  private func toolbarModel() -> TiebaPostToolbarModel {
    TiebaPostToolbarModel(
      replyNum: thread?.replyNum ?? 0,
      pageLabel: totalPages > 1 ? "\(max(currentPage, 1))/\(totalPages)页" : nil,
      seeLz: seeLz,
      sort: sort
    )
  }

  // MARK: - 列表事件

  private func handleScroll(_ scrollView: UIScrollView) {
    floatingBar.handleScroll(scrollView)
  }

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
      seeLz.toggle()
      reloadReplies()
    case .selectSort(let next):
      guard next != sort else { return }
      sort = next
      TiebaSceneHaptics.fire("toggle")
      reloadReplies()
    }
  }

  private func handleBarAction(_ action: TiebaThreadFloatingBar.Action) {
    switch action {
    case .copyLink:
      TiebaSceneHaptics.fire("press")
      copyLink(postId: nil)
    case .agree:
      guard let thread else { return }
      agreeThread(thread)
    case .collect:
      TiebaSceneHaptics.fire("favorite")
      toggleCollect()
    case .more:
      TiebaSceneHaptics.fire("sheet-present")
      // title/forumId/forumName/isCollected 在迁移前也只是随路由携带、sheet 从未读取，
      // 类型化后不再传（sheet 实际消费的只有这四项）。
      TiebaNavigator.shared.navigate(
        .threadMore(
          id: threadId,
          canDelete: thread?.authorId == TiebaBackgroundSnapshot.shared.uid,
          seeLz: seeLz,
          sort: sort
        )
      )
    }
  }

  private func handleMoreAction(_ action: TiebaThreadMoreSignal.Action) {
    switch action {
    case .seeLz:
      seeLz.toggle()
      TiebaSceneHaptics.fire("toggle")
      reloadReplies()
    case .selectSort(let next):
      guard next != sort else { return }
      sort = next
      TiebaSceneHaptics.fire("toggle")
      reloadReplies()
    case .jump:
      presentJumpDialog()
    case .share:
      share(post: nil)
    }
  }

  // MARK: - 动作

  /// 帖级写操作的 post_id（帖级点赞 / 收藏的锚点）：**必须是首楼的 post id，不能是
  /// 帖子 id**。`thread.firstPostId` 不可信——服务端不回 ThreadInfo.first_post_id(40)
  /// 时映射层会拿**帖子 id** 顶上（TiebaThreadAPI 的兜底），拿它当 post_id 发出去
  /// 服务端按"该楼层不存在"回错，表现就是"点收藏永远失败"（旧 JS/Kotlin 传的都是
  /// 首楼 id：旧页 firstPostId = pinnedMainPost.id，Kotlin = 可见楼 id）。
  private var firstFloorPostId: String {
    if let id = mainPost?.id, !id.isEmpty { return id }
    let fromThread = thread?.firstPostId ?? ""
    // 与帖子 id 相同即可断定那是映射层的兜底值，不是真首楼 id。
    return (fromThread.isEmpty || fromThread == threadId) ? "" : fromThread
  }

  /// 收藏/取消：**乐观翻转 + 失败回滚**（先翻星标、先弹提示，不等网络）。
  /// 图片快照（收藏页缩略图 KV）仍在服务端确认后才写——那写的是本地缓存，
  /// 失败时留在里面等于把"没收藏成功"的帖子塞进收藏页。
  private func toggleCollect() {
    guard requireLogin(), runOnce("collect") else { return }
    let wasCollected = isCollected
    let next = !wasCollected
    applyCollectedState(next)
    TiebaStatusPill.shared.show(message: next ? "已收藏" : "已取消收藏", style: .success)
    Task { @MainActor in
      defer { finishOnce("collect") }
      do {
        try await TiebaThreadActionAPI.setStore(
          threadId: threadId,
          firstPostId: firstFloorPostId,
          store: next
        )
        if next {
          saveFavoriteImages(threadId: threadId)
        } else {
          removeFavoriteImages(threadId: threadId)
        }
        TiebaSceneHaptics.fire("action-success")
      } catch {
        applyCollectedState(wasCollected)
        TiebaSceneHaptics.fire("action-fail")
        // 透出真实原因：LocalizedError 的文案优先；网络层错误（超时/断连）不是
        // LocalizedError，只有 localizedDescription 有内容——只读前者会让失败一律
        // 退化成兜底的"收藏失败"，查不到真因（用户 2026-09-19 复报）。
        let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let fallback = wasCollected ? "取消收藏失败" : "收藏失败"
        TiebaStatusPill.shared.show(message: detail.isEmpty ? fallback : detail, style: .error)
      }
    }
  }

  /// 收藏态落 UI（乐观写入与失败回滚**同一份**）：isCollected + 浮条星标。
  private func applyCollectedState(_ value: Bool) {
    isCollected = value
    syncFloatingBar()
  }

  /// 浮条（底栏）三态落 UI：赞/踩数、已赞、已收藏。thread 尚未回来时按未赞/0 显示。
  private func syncFloatingBar() {
    floatingBar.configure(
      hasAgree: thread?.hasAgree ?? false,
      zanNum: thread?.zanNum ?? 0,
      isCollected: isCollected,
      palette: list.palette.base
    )
  }

  private func toggleAgree(_ post: TiebaThreadPost) {
    // 主贴（1 楼）的赞在服务端是**帖级赞**：obj_type=3 + 首楼 pid。拿 obj_type=1 打首楼
    // 会被服务端按"楼层不存在"拒绝——issue #13 反馈的"帖子页主贴右上角红心 100% 失败"，
    // 而底栏浮条用同一个 pid + obj_type=3 是成功的。所以主贴红心改走帖级链路，
    // 并同步翻转/回滚浮条与主贴行两处显示，避免两个显示面状态漂移。
    if let mainPost, post.id == mainPost.id {
      agreeMainPost(post)
      return
    }
    guard requireLogin(), runOnce("agree:\(post.id)") else { return }
    let next = !post.isAgree
    patchPost(post.id) {
      $0.isAgree = next
      $0.agreeNum = max(0, $0.agreeNum + (next ? 1 : -1))
    }
    republishRow(postId: post.id)
    Task { @MainActor in
      defer { finishOnce("agree:\(post.id)") }
      do {
        try await TiebaThreadActionAPI.setAgree(
          threadId: threadId,
          postId: post.id,
          agree: next,
          objType: 1
        )
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: next ? "点赞成功" : "已取消点赞", style: .success)
      } catch {
        patchPost(post.id) {
          $0.isAgree = !next
          $0.agreeNum = max(0, $0.agreeNum + (next ? -1 : 1))
        }
        republishRow(postId: post.id)
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "点赞失败，请稍后重试", style: .error)
      }
    }
  }

  /// 主贴红心 = 帖级点赞（见 toggleAgree 顶部注释）：与底栏浮条同一条链路，
  /// 额外同步主贴行的 isAgree/agreeNum（两处显示同一个"已赞"状态）。
  private func agreeMainPost(_ post: TiebaThreadPost) {
    guard requireLogin(), runOnce("threadAgree") else { return }
    TiebaSceneHaptics.fire("like")
    // 优先信 thread（浮条的数据源）；线程信息还没回来时退回主贴行自己。
    let next = !(thread?.hasAgree ?? post.isAgree)
    applyAgreeState(next, toMainPostId: post.id)
    Task { @MainActor in
      defer { finishOnce("threadAgree") }
      do {
        try await TiebaThreadActionAPI.setAgree(
          threadId: threadId,
          postId: firstFloorPostId.isEmpty ? threadId : firstFloorPostId,
          agree: next,
          objType: 3
        )
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: next ? "点赞成功" : "已取消点赞", style: .success)
      } catch {
        // 「已经点过赞了」= 目标态已达成（幂等翻转）：保持乐观态不回滚。
        if let vmError = error as? TiebaViewModelError, vmError.message.contains("点过赞") {
          TiebaSceneHaptics.fire("action-success")
          TiebaStatusPill.shared.show(message: next ? "点赞成功" : "已取消点赞", style: .success)
          return
        }
        applyAgreeState(!next, toMainPostId: post.id)
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "点赞失败，请稍后重试", style: .error)
      }
    }
  }

  /// 帖级赞的显示态写入（乐观态与失败回滚共用）：thread.hasAgree/zanNum + 浮条 +
  /// 主贴行的 isAgree/agreeNum。两处显示同一计数，必须一起动。
  private func applyAgreeState(_ agreed: Bool, toMainPostId mainPostId: String) {
    if var current = thread {
      current.hasAgree = agreed
      current.zanNum = max(0, current.zanNum + (agreed ? 1 : -1))
      thread = current
    }
    patchPost(mainPostId) {
      $0.isAgree = agreed
      $0.agreeNum = max(0, $0.agreeNum + (agreed ? 1 : -1))
    }
    republishRow(postId: mainPostId)
    syncFloatingBar()
  }

  /// 点赞的单行重建（乐观态与失败回滚同路径）：整页 publish 会把每层楼的富文本
  /// 装配与 TextKit 测量全部重跑一遍，而点赞只改本行的 isAgree/agreeNum。
  private func republishRow(postId: String) {
    guard let index = rowPosts.firstIndex(where: { $0.id == postId }),
          let current = TiebaPostRowMetrics.shared.row(pageKey: pageKey, index: index),
          let updated = sourcePost(id: postId)
    else { return }
    rowPosts[index] = updated
    let key = pageKey
    Task { @MainActor in
      let model = await Task.detached(priority: .userInitiated) {
        // 显式保留 heroThreadId / sourceTitle / 工具栏：点赞后返回仍要命中原来的
        // Hero 配对；convenience init 不携带 hero 身份，不能在这条热路径上丢。
        TiebaPostRowModel(
          pageKey: current.pageKey,
          index: current.index,
          post: updated,
          isMain: current.isMain,
          canDelete: current.canDelete,
          threadAuthorId: current.threadAuthorId,
          toolbar: current.toolbar,
          preferences: current.preferences,
          blockFilter: current.blockFilter,
          palette: current.palette,
          forumName: current.forumName,
          containerWidth: current.containerWidth,
          title: current.sourceTitle,
          heroThreadId: current.heroThreadId
        )
      }.value
      guard self.pageKey == key else { return }
      TiebaPostRowMetrics.shared.replace(pageKey: key, index: index, model: model)
      self.list.setPage(
        pageKey: key,
        identities: self.rowPosts.map { TiebaPostRowIdentity.make($0) }
      )
    }
  }

  private func agreeThread(_ thread: TiebaThreadInfo) {
    guard requireLogin(), runOnce("threadAgree") else { return }
    // 触觉在**触摸回调里同步发**（改前在下面的 Task 体内：主 actor 调度一跳才振，
    // 且排在乐观更新之后——主线程正忙时这一跳就是可感的延迟）。
    TiebaSceneHaptics.fire("like")
    let next = !thread.hasAgree
    var updated = thread
    updated.hasAgree = next
    updated.zanNum = max(0, updated.zanNum + (next ? 1 : -1))
    self.thread = updated
    syncFloatingBar()
    // 行内容不读 thread.hasAgree/zanNum（浮条是唯一显示面，已在上面 configure），
    // 此前这里的 publish 会触发整页重发布：可见行逐行重贴 attributedText（每个
    // UITextView 一次全文排版，主线程 10-30ms 一卡）——两处 publish 全删。
    Task { @MainActor in
      defer { finishOnce("threadAgree") }
      do {
        try await TiebaThreadActionAPI.setAgree(
          threadId: threadId,
          // 拿不到首楼 id 时退回帖子 id（旧 JS 同判据 `firstPostId || id`；帖子页
          // 几乎恒有 mainPost，这条只是兜底）。
          postId: firstFloorPostId.isEmpty ? threadId : firstFloorPostId,
          agree: next,
          objType: 3
        )
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: next ? "点赞成功" : "已取消点赞", style: .success)
      } catch {
        // 「已经点过赞了」= 目标态已达成（幂等翻转）：保持乐观态不回滚。
        if let vmError = error as? TiebaViewModelError, vmError.message.contains("点过赞") {
          TiebaSceneHaptics.fire("action-success")
          TiebaStatusPill.shared.show(message: next ? "点赞成功" : "已取消点赞", style: .success)
          return
        }
        var rollback = thread
        rollback.hasAgree = !next
        rollback.zanNum = max(0, rollback.zanNum + (next ? -1 : 1))
        self.thread = rollback
        syncFloatingBar()
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "点赞失败，请稍后重试", style: .error)
      }
    }
  }

  /// 按 id 取当前楼：主贴钉在 mainPost、回复在 posts。
  /// 主贴被排除出 posts（第 0 行单独发布），只查一个集合会让主贴的乐观更新、
  /// 失败回滚、单行重建三条链路一起空转（点红心不动、失败也不回滚）。
  private func sourcePost(id: String) -> TiebaThreadPost? {
    if let parent = mainPost, parent.id == id { return parent }
    return posts.first { $0.id == id }
  }

  private func patchPost(_ postId: String, _ patch: (inout TiebaThreadPost) -> Void) {
    if let index = posts.firstIndex(where: { $0.id == postId }) {
      patch(&posts[index])
    } else if var parent = mainPost, parent.id == postId {
      patch(&parent)
      mainPost = parent
    }
  }

  private func share(post: TiebaThreadPost?) {
    TiebaSceneHaptics.fire("press")
    let url = post.map { buildThreadUrl(postId: $0.id) } ?? buildThreadUrl(postId: nil)
    // 分享文案 = 标题 + 吧名 + 链接。吧名对收件人是有用信息（判断这是哪个吧的帖子），
    // 贴在标题下面一行，和吧页分享的「XX吧\n链接」同构。
    let forumName = thread?.forumName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let title = thread?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    var lines: [String] = []
    if title.isEmpty == false { lines.append(title) }
    if forumName.isEmpty == false { lines.append("\(forumName)吧") }
    lines.append(url)
    TiebaShareSheet.present(text: lines.joined(separator: "\n"), from: presenterViewController)
  }

  private func copyLink(postId: String?) {
    TiebaClipboard.setString(buildThreadUrl(postId: postId))
    TiebaSceneHaptics.fire("action-success")
    TiebaStatusPill.shared.show(message: "已复制", style: .success)
  }

  private func buildThreadUrl(postId: String?) -> String {
    guard let postId, !postId.isEmpty else { return "https://tieba.baidu.com/p/\(threadId)" }
    return "https://tieba.baidu.com/p/\(threadId)?pid=\(postId)\(seeLz ? "&see_lz=1" : "")"
  }

  private func openSubPosts(_ post: TiebaThreadPost) {
    guard !post.id.isEmpty else { return }
    TiebaNavigator.shared.navigate(
      .subposts(
        threadId: threadId,
        postId: post.id,
        forumId: thread?.forumId ?? "",
        // 热门档服务端不回楼层号（floor=0）：传 nil 让楼中楼页显示"第?楼"，
        // 首包后由 floorPost.floor 补——传 0 会顶栏固定成"第0楼回复"（用户实证）。
        floor: post.floor > 0 ? post.floor : nil,
        threadAuthorId: thread?.authorId ?? "",
        forumName: thread?.forumName ?? "",
        threadTitle: thread?.title ?? ""
      )
    )
  }

  private func openImageBrowser(post: TiebaThreadPost, index: Int, rect: CGRect) {
    let contextTitle = post.id == mainPost?.id
      ? (thread?.title ?? "")
      : Self.floorSummary(post)
    presentImageBrowser(post: post, index: index, rect: rect, contextTitle: contextTitle)
  }

  // MARK: - 弹窗 / 顶栏

  private func presentJumpDialog() {
    let alert = UIAlertController(title: "跳转页面", message: nil, preferredStyle: .alert)
    alert.addTextField { field in
      field.keyboardType = .numberPad
      field.placeholder = self.totalPages > 0 ? "1-\(self.totalPages)" : "页码"
      field.text = String(max(self.currentPage, 1))
    }
    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
    alert.addAction(UIAlertAction(title: "跳转", style: .default) { [weak self, weak alert] _ in
      guard let self else { return }
      let raw = alert?.textFields?.first?.text ?? ""
      guard let page = Int(raw.trimmingCharacters(in: .whitespaces)), page >= 1,
            self.totalPages == 0 || page <= self.totalPages
      else {
        TiebaStatusPill.shared.show(
          message: self.totalPages > 0
            ? "请输入 1-\(self.totalPages) 之间的页码"
            : "请输入有效的页码",
          style: .info
        )
        return
      }
      guard page != self.currentPage else { return }
      self.jump(to: page)
    })
    presenterViewController.present(alert, animated: true)
  }
}

// MARK: - 行内扩展动作（F-B 投票 / F-C 点踩）

/// 行内投票卡与踩按钮的回调宿主：两个动作都要「网络状态机 + 单行模型重建 +
/// 失败回滚」，行视图只负责命中与画，状态全在这里收敛（与点赞 toggleAgree 同纪律：
/// 乐观更新 → republishRow 局部重贴 → 失败整段回滚 → pill 提示）。
extension TiebaThreadViewController: TiebaPostRowInlineActionHost {
  func postRow(_ row: TiebaPostRowView, didRequestPollVoteFor postId: String, optionIndex: Int) {
    votePoll(postId: postId, optionIndex: optionIndex)
  }

  func postRow(_ row: TiebaPostRowView, didRequestDisagreeFor postId: String) {
    toggleDisagree(postId: postId)
  }

  /// F-B：投票。单选 = 换选（点已选项只提示、不撤票：百度没有撤票接口）；
  /// 多选 = 逐项加减。乐观结算后走 cmd=309006，失败把整份 poll 回滚。
  private func votePoll(postId: String, optionIndex: Int) {
    guard let snapshot = sourcePost(id: postId), let poll = snapshot.poll else { return }
    guard poll.isClosed == false else {
      TiebaStatusPill.shared.show(message: "投票已结束", style: .info)
      return
    }
    guard requireLogin(), runOnce("poll:\(postId)") else { return }
    var nextPolled = poll.polledIndexes
    if poll.isMulti {
      if let index = nextPolled.firstIndex(of: optionIndex) {
        nextPolled.remove(at: index)
      } else {
        nextPolled.append(optionIndex)
      }
    } else if poll.hasVoted(optionIndex) {
      nextPolled = []
    } else {
      nextPolled = [optionIndex]
    }
    guard nextPolled != poll.polledIndexes else {
      finishOnce("poll:\(postId)")
      return
    }
    guard nextPolled.isEmpty == false else {
      // 单选再点已选项 = 想撤票：本地不重置，只提示（与网页/安卓一致）。
      TiebaStatusPill.shared.show(message: "投票后不能撤销", style: .info)
      finishOnce("poll:\(postId)")
      return
    }
    let targetThreadId = thread?.id ?? threadId
    patchPost(postId) { post in
      guard var updated = post.poll else { return }
      updated.applyingVote(indexes: nextPolled)
      post.poll = updated
    }
    republishRow(postId: postId)
    Task { @MainActor in
      defer { self.finishOnce("poll:\(postId)") }
      do {
        try await TiebaThreadActionAPI.votePoll(
          threadId: targetThreadId,
          optionIndexes: nextPolled
        )
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: "投票成功", style: .success)
      } catch {
        self.patchPost(postId) { $0.poll = poll }
        self.republishRow(postId: postId)
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "投票失败，请稍后重试", style: .error)
      }
    }
  }

  /// F-C：点踩/取消点踩。与赞互斥：踩下去先本地清赞（服务端 agree_type=5 会顶掉赞，
  /// 不额外发一次取消赞请求），失败把赞态与 thread 浮条一起回滚。
  private func toggleDisagree(postId: String) {
    guard let snapshot = sourcePost(id: postId) else { return }
    guard requireLogin(), runOnce("disagree:\(postId)") else { return }
    let next = !snapshot.isDisagree
    let isMain = postId == mainPost?.id
    // 主贴踩落到首楼 id（与点赞同判据）；objs_type 3 = 帖级、1 = 楼层。
    let targetPostId = isMain && firstFloorPostId.isEmpty == false ? firstFloorPostId : postId
    let objType = isMain ? 3 : 1
    let threadBefore = thread
    TiebaSceneHaptics.fire("toggle")
    if next, snapshot.isAgree {
      if isMain, var current = thread {
        current.hasAgree = false
        current.zanNum = max(0, current.zanNum - 1)
        thread = current
        syncFloatingBar()
      }
      patchPost(postId) { post in
        post.isAgree = false
        post.agreeNum = max(0, post.agreeNum - 1)
      }
    }
    patchPost(postId) { post in
      post.isDisagree = next
      post.disagreeNum = max(0, post.disagreeNum + (next ? 1 : -1))
    }
    republishRow(postId: postId)
    Task { @MainActor in
      defer { self.finishOnce("disagree:\(postId)") }
      do {
        try await TiebaThreadActionAPI.setDisagree(
          threadId: self.thread?.id ?? self.threadId,
          postId: targetPostId,
          disagree: next,
          objType: objType
        )
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: next ? "已点踩" : "已取消点踩", style: .success)
      } catch {
        self.patchPost(postId) { post in
          post.isDisagree = snapshot.isDisagree
          post.disagreeNum = snapshot.disagreeNum
          post.isAgree = snapshot.isAgree
          post.agreeNum = snapshot.agreeNum
        }
        if isMain {
          self.thread = threadBefore
          self.syncFloatingBar()
        }
        self.republishRow(postId: postId)
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "点踩失败，请稍后重试", style: .error)
      }
    }
  }
}
