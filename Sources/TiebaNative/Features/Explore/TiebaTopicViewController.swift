// 话题详情：数据 TiebaTopicAPI，列表 = TiebaKindListContentView 的 feed 行
// （与动态页同一份 feed 行语言），滚动头 = TiebaTopicPageHeaderView
// （中性主卡 + 唯一真实档位「全部」下划线分段 + 相关吧），加载态 = 同形骨架主卡 +
// feed 行骨架；更多菜单只放真实动作（刷新 / 复制话题名称）；点赞/分享/屏蔽作者/
// 长文展开/分页/预热全在原生。进入帖子经 TiebaReadingContextStore 记录话题上下文。
import UIKit

final class TiebaTopicViewController: UIViewController, TiebaNativeScreen {
  var screenTitle: String? { topicName }

  private enum StateHeaderKind {
    case skeleton
    case content
  }

  private let topicId: String
  private let topicName: String

  private let list = TiebaKindListContentView()
  /// 话题主卡 + 页内下划线分段（列表滚动头；数据只映射真实字段，不编造档位）。
  private let listHeader = TiebaTopicPageHeaderView()
  /// 导航栏「更多」：只放真实动作（刷新 / 复制话题名称）。
  private lazy var moreItem: UIBarButtonItem = {
    let item = UIBarButtonItem(
      image: UIImage(systemName: "ellipsis"),
      menu: makeMoreMenu()
    )
    item.accessibilityLabel = "更多"
    return item
  }()
  var screenRightBarItems: [UIBarButtonItem]? { [moreItem] }
  /// 整页发布驱动（页键 = topic-<id>-<seq>）：测量在后台，旧实现后到不覆盖新页。
  private lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "topic-\(topicId)")
  private let stateView = TiebaStateContentView()
  /// 状态覆盖层宿主：按钮可点、其余区域穿透给列表（下拉刷新保留）。
  private let stateOverlay = TiebaStatePassthroughHostView()
  /// 空结果时列表 section 无行、不挂 boundary item，页头改由这份独立宿主承载。
  private let stateHeaderHost = UIView()
  private var stateHeader: (any TiebaKindListHeaderView)?
  private var stateHeaderKind: StateHeaderKind?
  private var stateHeaderHeight: NSLayoutConstraint?
  /// 空态页头宽 = 内容列宽（与列表页头同列同宽，量多少画多少）。
  private var stateHeaderWidth: NSLayoutConstraint?
  /// Dynamic Type 变化 → 重测页头/列表行（行高按字号测量，必须整页重推）。
  private var contentSizeRegistration: UITraitChangeRegistration?
  /// 偏好观察（RAII：持有即订阅、释放即注销）：字号/隐藏图片/显示 IP 嵌在每行字典里，
  /// 设置页改完立即重测，不再等下一次 viewWillAppear。
  private var preferenceObservation: TiebaPreferenceObservation?
  /// 上次已排预热的可见区间（滚动回调会高频重复同一段，用它收紧触发条件）。
  private var lastWarmupRange: (start: Int, end: Int)?

  /// mapProtoThread 输出（行字典来源；点赞/屏蔽直接改这份）。
  private var threads: [TiebaTypedFeedItem] = []
  /// 上次发布时的行指纹（偏好变化才重推；与发现页同款）。
  private var lastRowSignature = ""
  private var detail: TiebaTopicDetail?
  private var expandedIds: Set<String> = []
  private var likeMirror: [String: Bool] = [:]
  private var page = 1
  private var hasMore = false
  private var isLoading = false
  private var isLoadingMore = false
  /// 翻页数据到位后等列表真正 land 再收 footer / 释放 isLoadingMore。
  private var loadMoreAwaitingLand = false
  private var isUserRefresh = false
  /// 页脚 .retry 的来源：true = 刷新失败（点重试走 reload），false = 翻页失败（走 loadMore）。
  private var footerRetryNeedsRefresh = false
  /// 首屏代际：reload 自增；旧翻页/旧首屏回包按代际丢弃，不写页/页脚。
  private var loadGeneration = 0
  /// 翻页请求序号：每次 loadMore/reload 自增，旧任务收尾不得清掉新请求状态。
  private var paginationSeq = 0
  private var reloadTask: Task<Void, Never>?
  private var paginationTask: Task<Void, Never>?
  /// 单行点赞串行队列：避免快速连点乱序回包把新状态回滚。
  private var likeGeneration: [String: Int] = [:]
  private var likeTasks: [String: Task<Void, Never>] = [:]

  init(topicId: String, name: String) {
    self.topicId = topicId
    self.topicName = name.isEmpty ? "话题" : name
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    applyPalette()
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    list.isHidden = true
    // 统一动效口径：不播逐行首屏入场；状态到内容交接走整页 180ms 淡入+轻微位移。
    list.entranceAnimationEnabled = false
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.onButtonPress = { [weak self] _ in self?.reload() }
    // 加载态：状态块内用与动态页同源的 feed 行骨架；页头骨架由 stateHeaderHost 承载，
    // 两段拼成「主卡 + 分段 + 列表」的完整同形骨架，加载到内容交接不跳结构。
    stateView.skeletonVariant = .thread
    stateView.skeletonInsets = UIEdgeInsets(top: 8, left: 0, bottom: 24, right: 0)
    stateView.isHidden = true
    stateHeaderHost.isHidden = true
    list.translatesAutoresizingMaskIntoConstraints = false
    stateHeaderHost.translatesAutoresizingMaskIntoConstraints = false
    stateOverlay.translatesAutoresizingMaskIntoConstraints = false
    stateView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(list)
    view.addSubview(stateHeaderHost)
    view.addSubview(stateOverlay)
    stateOverlay.addSubview(stateView)
    let headerHeight = stateHeaderHost.heightAnchor.constraint(equalToConstant: 0)
    stateHeaderHeight = headerHeight
    // 空态页头与列表里的页头同列：宿主居中且等于内容列宽（宽随布局趟改写）。
    let headerWidth = stateHeaderHost.widthAnchor.constraint(equalToConstant: 0)
    stateHeaderWidth = headerWidth
    NSLayoutConstraint.activate([
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: view.topAnchor),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateHeaderHost.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      // 改前症状：空态页头顶边钉 view.topAnchor，而推入页从屏幕最顶开始、导航栏浮在上面 ⇒
      // 话题名片（40pt 图标徽章 + 24pt 名称 + 简介）上半部被状态栏与玻璃导航栏遮住；
      // 加载态宿主高度归 0 后骨架同样从 y=0 起画。
      // 改后行为：与吧页（TiebaForumViewController）、用户主页同一口径，页头从安全区下方起画。
      stateHeaderHost.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      headerWidth,
      headerHeight,
      stateOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateOverlay.topAnchor.constraint(equalTo: stateHeaderHost.bottomAnchor),
      stateOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: stateOverlay.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: stateOverlay.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: stateOverlay.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: stateOverlay.bottomAnchor),
    ])
    // Dynamic Type：页头（名称/简介/相关吧/分段）与行高都按字号测量，trait 变了一律重推。
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaTopicViewController, _: UITraitCollection) in
      controller.applyPalette()
      TiebaTypography.invalidateForSystemContentSizeCategoryChange()
      controller.list.refreshHeaderForContentSizeChange()
      controller.stateHeader?.setNeedsLayout()
      controller.view.setNeedsLayout()
      guard !controller.threads.isEmpty else { return }
      controller.lastRowSignature = controller.rowSignature()
      controller.publishFeed(fresh: true)
    }
    // 偏好广播订阅：隐藏媒体/显示 IP/图片网格/字号任一变 → 页头重排；行指纹变了
    // 再整页重推（与 viewWillAppear 同一判据），不用等用户离开再回来。
    // 这个闭包本身就在主 actor 隔离域里（非 Sendable 闭包继承外层隔离），广播又是
    // queue: .main 投递，不需要 assumeIsolated 断言。
    preferenceObservation = TiebaPreferenceChange.observe(keys: [
      "hideMedia", "showIpLocation", "imageGridLayout", "showBothUsername", "timestampStyle",
      TiebaListAppearance.key,
      TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey, TiebaTypography.followsBodyKey,
    ]) { [weak self] in
      guard let self else { return }
      self.applyPalette()
      self.list.refreshHeaderForContentSizeChange()
      self.stateHeader?.setNeedsLayout()
      self.view.setNeedsLayout()
      guard !self.threads.isEmpty, self.rowSignature() != self.lastRowSignature else { return }
      self.lastRowSignature = self.rowSignature()
      self.publishFeed(fresh: true)
    }
    reload()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyInsets()
    // 行宽契约 = 列表宽 − 2×horizontalInset（内缩含内容列居中留白）。
    let columnWidth = list.bounds.width - list.horizontalInset * 2
    driver.updateWidth(columnWidth)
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

  /// 列表自带 refreshControl 且 contentInsetAdjustmentBehavior = .never：顶部内白自补。
  private func applyInsets() {
    let top = view.safeAreaInsets.top
    let bottom = view.safeAreaInsets.bottom + 24
    list.contentInsetTop = top
    list.contentInsetBottom = bottom
    let indicatorInsets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
    if list.collectionView.verticalScrollIndicatorInsets != indicatorInsets {
      list.collectionView.verticalScrollIndicatorInsets = indicatorInsets
    }
  }

  /// 主色跟导航壳的主题（自定义主题的强调色与底栏一致；其余为默认语义色）。
  /// 主题变化（含跟随系统时的实时切换）→ 重取主题重刷自绘色（页面底色/列表色板/页头）。
  func screenThemeDidChange() {
    applyPalette()
  }

  private func applyPalette() {
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    stateView.backgroundColor = TiebaListAppearance.pageBackground
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
    // 与动态页同一份中性内容色板（中性灰阶 + 唯一强调色，对比 ≥4.5:1）。
    var palette = TiebaSimpleRowPalette.default
    palette.base = TiebaExploreSurface.palette()
    // 与 ExploreFeed 同口径：行模型自身带 16pt 边距，列表不再额外内缩；
    // iPad 列居中留白由 horizontalInset getter 自动补足（内容列 ≤700）。
    if list.horizontalInset != 0 { list.horizontalInset = 0 }
    list.palette = palette
    listHeader.applyPalette(palette)
    stateHeader?.applyPalette(palette)
  }

  // MARK: - 数据

  /// 行指纹只含影响测量的偏好（与发现页同款；宽度由 driver 自己看守，不入指纹）。
  private func rowSignature() -> String {
    let options = TiebaTypedFeedRowOptions.current()
    return "\(options.fontScale)#\(options.hideMedia)#\(options.showIpLocation)"
      + "#\(options.showBothUsername)#\(options.timestampStyle)#\(options.imageGridLayout)"
      + "#\(expandedIds.count)#\(TiebaListAppearance.generation)#\(TiebaTypography.generation)"
  }

  /// 同页原地重测：展开/收起长文不跳滚动位置。
  private func publishInPlace() {
    lastRowSignature = rowSignature()
    publishFeed(fresh: false)
  }

  /// 翻页 footer 保持 .loading 到后台测量落地，避免发布异步窗口 spinner 提前消失。
  private func publishFeed(fresh: Bool) {
    driver.publishTypedFeed(
      fresh: fresh,
      onLanded: { [weak self] in
        guard let self, self.loadMoreAwaitingLand else { return }
        self.loadMoreAwaitingLand = false
        self.isLoadingMore = false
        self.list.footerState = self.hasMore ? .more : .none
      },
      makeInputs: { [weak self] in self?.makeTypedInputs() ?? [] })
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    applyPalette()
    // 偏好（字号/隐藏图片/IP 显示）嵌在每行字典里、测量与渲染都吃这份快照：本页此前
    // 没有任何复现钩子（发现页有 handleFocus），从设置页改完回来会停在旧档。
    // 指纹变了才整页重测（fresh: true）。
    guard !threads.isEmpty, rowSignature() != lastRowSignature else { return }
    lastRowSignature = rowSignature()
    publishFeed(fresh: true)
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed
    else { return }
    cancelInFlightWork()
  }

  isolated deinit {
    reloadTask?.cancel()
    paginationTask?.cancel()
    for task in likeTasks.values { task.cancel() }
  }

  /// 出栈/关闭：取消在途首屏/翻页/点赞，避免网络与任务持有页面到离屏之后。
  private func cancelInFlightWork() {
    reloadTask?.cancel()
    reloadTask = nil
    paginationTask?.cancel()
    paginationTask = nil
    isLoadingMore = false
    loadMoreAwaitingLand = false
    if list.footerState == .loading { list.footerState = hasMore ? .more : .none }
    for task in likeTasks.values { task.cancel() }
    likeTasks.removeAll()
    driver.cancelPendingPublish()
  }

  @objc private func reload() {
    footerRetryNeedsRefresh = false
    guard !topicId.isEmpty else {
      list.endRefreshing()
      showError("缺少话题 ID")
      return
    }
    loadGeneration += 1
    let generation = loadGeneration
    paginationSeq += 1
    paginationTask?.cancel()
    paginationTask = nil
    reloadTask?.cancel()
    isLoading = true
    isLoadingMore = false
    loadMoreAwaitingLand = false
    if list.footerState == .loading { list.footerState = hasMore ? .more : .none }
    if threads.isEmpty { showState(.loading) }
    reloadTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if generation == self.loadGeneration {
          self.isLoading = false
          self.isUserRefresh = false
          self.list.endRefreshing()
          self.reloadTask = nil
        }
      }
      do {
        let result = try await TiebaTopicAPI.detail(
          topicId: self.topicId, topicName: self.topicName, page: 1
        )
        guard !Task.isCancelled, generation == self.loadGeneration else { return }
        self.detail = result
        self.threads = self.visibleThreads(result.threads)
        self.hasMore = result.hasMore && !self.threads.isEmpty
        self.page = 2
        self.isLoadingMore = false
        self.loadMoreAwaitingLand = false
        self.listHeader.applyModel(self.headerModel())
        if self.list.customHeaderView != nil {
          self.list.refreshHeaderForContentSizeChange()
        }
        self.publishFeed(fresh: true)
        self.lastRowSignature = self.rowSignature()
        self.footerRetryNeedsRefresh = false
        if self.threads.isEmpty {
          self.list.footerState = .none
          self.showEmpty()
        } else {
          self.list.footerState = self.hasMore ? .more : .none
          self.showList()
        }
        if self.isUserRefresh { TiebaSceneHaptics.fire("toggle") }
      } catch {
        guard !Task.isCancelled, generation == self.loadGeneration else { return }
        let message = TiebaErrorCopy.message(for: error)
        self.isLoadingMore = false
        self.loadMoreAwaitingLand = false
        if self.threads.isEmpty {
          self.list.footerState = .none
          self.showError(message)
        } else {
          // 保留旧内容：页脚换成可点的重试（点它重试整页刷新），再弹错误药丸。
          self.footerRetryNeedsRefresh = true
          self.list.footerState = .retry
          TiebaStatusPill.shared.show(
            message: TiebaErrorCopy.isOffline(error) ? "网络不可用，请检查连接后重试" : message,
            style: .error
          )
        }
        if self.isUserRefresh { TiebaSceneHaptics.fire("action-fail") }
      }
    }
  }

  private func loadMore() {
    guard !footerRetryNeedsRefresh else { return }
    guard hasMore, !isLoading, !isLoadingMore, page > 1 else { return }
    isLoadingMore = true
    list.footerState = .loading
    let generation = loadGeneration
    let targetPage = page
    paginationSeq += 1
    let seq = paginationSeq
    paginationTask?.cancel()
    paginationTask = Task { @MainActor [weak self] in
      guard let self else { return }
      var didFail = false
      defer {
        if generation == self.loadGeneration, seq == self.paginationSeq {
          self.paginationTask = nil
          // 成功由 onLanded 落地后收口（保持 spinner 到新行真正上屏）；失败立刻显示 .retry。
          if didFail {
            self.isLoadingMore = false
            self.loadMoreAwaitingLand = false
            self.list.footerState = .retry
          }
        }
      }
      do {
        let result = try await TiebaTopicAPI.detail(
          topicId: self.topicId, topicName: self.topicName, page: targetPage
        )
        guard !Task.isCancelled, generation == self.loadGeneration, seq == self.paginationSeq
        else { return }
        self.page = targetPage + 1
        var seen = Set(self.threads.map(\.id))
        let fresh = self.visibleThreads(result.threads).filter { item in
          guard !item.id.isEmpty else { return true }
          return seen.insert(item.id).inserted
        }
        if !fresh.isEmpty { self.threads.append(contentsOf: fresh) }
        // 翻页空页（或全是重复行）直接收口，避免 has_more 失真时触底循环请求。
        self.hasMore = result.hasMore && !fresh.isEmpty
        self.loadMoreAwaitingLand = true
        self.publishFeed(fresh: true)
      } catch {
        guard !Task.isCancelled, generation == self.loadGeneration, seq == self.paginationSeq
        else { return }
        didFail = true
        TiebaStatusPill.shared.show(
          message: TiebaErrorCopy.message(for: error),
          style: .error
        )
      }
    }
  }

  private func makeTypedInputs() -> [TiebaTypedFeedRowInput] {
    let options = TiebaTypedFeedRowOptions.current(
      closeMenuOptions: ["block"],
      imageContextMenu: false,
      cardContextMenu: false
    )
    return threads.map { item in
      TiebaTypedFeedRowInput(
        item: item,
        options: options,
        expanded: expandedIds.contains(item.id),
        timeType: "create",
        flushContent: true
      )
    }
  }

  /// 主卡模型：字段只取路由 topicName 与接口返回的真实 hasInfo/discussNum/desc/forums；
  /// 接口无排序维度、参与人数、帖子总数，不伪造任何数值或分段。
  private func headerModel() -> TiebaTopicHeaderModel {
    var model = TiebaTopicHeaderModel()
    model.topicName = topicName
    if let detail, detail.hasInfo {
      model.desc = detail.desc
      model.discussNum = detail.discussNum
      model.forums = detail.forums.map { TiebaTopicHeaderModel.Forum(name: $0.name) }
    }
    return model
  }

  /// 列表滚动头只在有正文可画时挂上；状态覆盖层期间不重复挂载，避免双页头。
  private func attachListHeaderIfNeeded() {
    guard (list.customHeaderView as AnyObject?) !== listHeader else { return }
    listHeader.applyModel(headerModel())
    listHeader.applyPalette(list.palette)
    list.customHeaderView = listHeader
  }

  // MARK: - 状态

  /// 加载/空态/错误态都保留话题上下文：加载用同形骨架主卡，空/错用真实主卡（字段够多少画多少）；
  /// 错误/空态提供真实「刷新」按钮；覆盖层仍可穿透下拉刷新。
  private func showState(_ state: TiebaState) {
    view.layer.removeAllAnimations()
    list.layer.removeAllAnimations()
    stateView.layer.removeAllAnimations()
    stateHeaderHost.layer.removeAllAnimations()
    stateView.state = state
    stateView.isHidden = false
    stateView.alpha = 1
    // D2-5：不清空列表的可见性（覆盖层可穿透），保留话题页下拉刷新。
    list.isHidden = false
    list.alpha = 1
    list.transform = .identity
    // 覆盖层期间列表不挂滚动头，避免与 stateHeaderHost 重复绘制页头。
    list.customHeaderView = nil
    stateOverlay.isUserInteractionEnabled = true
    stateOverlay.alpha = 1
    if case .loading = state {
      installStateHeader(kind: .skeleton)
      // 骨架头无交互控件：触摸穿透给底层列表，让下拉刷新可从整页任意位置起手。
      stateHeaderHost.isUserInteractionEnabled = false
    } else {
      installStateHeader(kind: .content)
      stateHeaderHost.isUserInteractionEnabled = true
    }
    stateHeaderHost.isHidden = false
    stateHeaderHost.alpha = 1
    view.setNeedsLayout()
  }

  private func showEmpty() {
    showState(
      .empty(
        image: "text.bubble",
        text: "暂无讨论",
        secondary: "这个话题下还没有内容",
        retryTitle: "刷新"
      )
    )
  }

  private func showError(_ message: String) {
    showState(
      .error(
        message: message,
        image: "exclamationmark.triangle",
        retryTitle: "刷新"
      )
    )
  }

  private func showList() {
    // 数据到手 ≠ 行能画：整页测量在后台跑，提前让位就是状态视图先消失、正文空白。
    // 旧代际挂起的 reveal 不能在重载/报错后把新状态盖掉。
    let generation = loadGeneration
    list.revealWhenReady { [weak self] in
      guard let self, generation == self.loadGeneration else { return }
      let fromState = self.stateView.isHidden == false || self.stateHeaderHost.isHidden == false
      self.view.layer.removeAllAnimations()
      self.list.layer.removeAllAnimations()
      self.stateView.layer.removeAllAnimations()
      self.stateHeaderHost.layer.removeAllAnimations()
      self.list.isHidden = false
      let shouldAnimate = fromState
        && !TiebaReduceMotion.isEnabled
        && self.view.window != nil
      guard shouldAnimate else {
        self.attachListHeaderIfNeeded()
        self.finishShowingList()
        return
      }
      self.stateOverlay.isUserInteractionEnabled = false
      self.list.alpha = 0
      self.list.transform = CGAffineTransform(translationX: 0, y: 6)
      self.attachListHeaderIfNeeded()
      // 状态层（骨架/错误/空态）与真实列表 180ms 淡入+轻微位移交接，稳定不跳结构。
      TiebaAnimation.animate(
        curve: .easeOut,
        duration: TiebaAnimationDuration.stateChange,
        options: [.beginFromCurrentState, .allowUserInteraction],
        animations: {
          self.list.alpha = 1
          self.list.transform = .identity
          self.stateView.alpha = 0
          self.stateHeaderHost.alpha = 0
        },
        completion: { [weak self] _ in
          guard let self, generation == self.loadGeneration else { return }
          self.finishShowingList()
        }
      )
    }
  }

  private func finishShowingList() {
    stateOverlay.isUserInteractionEnabled = true
    stateOverlay.alpha = 1
    stateView.isHidden = true
    stateView.alpha = 1
    clearStateHeader()
    stateHeaderHost.alpha = 1
    list.alpha = 1
    list.transform = .identity
  }

  private func installStateHeader(kind: StateHeaderKind) {
    if stateHeaderKind != kind || stateHeader == nil {
      stateHeader?.removeFromSuperview()
      let header: any TiebaKindListHeaderView
      switch kind {
      case .skeleton:
        header = TiebaTopicHeaderSkeletonView()
      case .content:
        let content = TiebaTopicPageHeaderView()
        content.applyModel(headerModel())
        content.onAction = { [weak self] action, _ in
          self?.handleHeaderAction(action)
        }
        header = content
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
      stateHeaderKind = kind
    }
    stateHeaderHost.isUserInteractionEnabled = kind == .content
    if let content = stateHeader as? TiebaTopicPageHeaderView {
      content.applyModel(headerModel())
    }
    stateHeader?.applyPalette(list.palette)
    stateHeader?.setNeedsLayout()
    stateHeaderHost.isHidden = false
    stateHeaderHost.alpha = 1
    view.setNeedsLayout()
  }

  private func clearStateHeader() {
    stateHeaderHost.isHidden = true
    stateHeaderHost.alpha = 1
    guard stateHeader != nil else {
      stateHeaderKind = nil
      return
    }
    stateHeader?.removeFromSuperview()
    stateHeader = nil
    stateHeaderKind = nil
    stateHeaderHeight?.constant = 0
  }

  // MARK: - 事件

  private func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, let region, let actionIndex):
      handleRowTap(index: index, region: region, actionIndex: actionIndex)
    case .menuAction(let index, let action):
      handleMenuAction(index: index, action: action)
    case .headerAction(let action, _):
      handleHeaderAction(action)
    case .reachEnd:
      loadMore()
    case .footerTap:
      if footerRetryNeedsRefresh {
        footerRetryNeedsRefresh = false
        reload()
      } else {
        loadMore()
      }
    case .visibleRangeChange(let start, let end, _):
      scheduleWarmup(start: start, end: end)
    case .refreshRequested:
      TiebaSceneHaptics.fire("press")
      isUserRefresh = true
      reload()
    default:
      break
    }
  }

  // MARK: - 预热（可见行）

  /// 可视区预热：进帖首屏图片/首楼提前拉（与吧页同口径）。
  /// 滚动回调会高频重复同一段：起点移动 ≥3 行或终点扩大 ≥6 行才重新排一次；
  /// TiebaThreadWarmup 自身还有 320ms 合并 + 每轮 2 个上限，这里只去重调用。
  private func scheduleWarmup(start: Int, end: Int) {
    guard !threads.isEmpty else { return }
    if let last = lastWarmupRange {
      let moved = abs(start - last.start)
      let grew = end - last.end
      if moved < 3, grew < 6 { return }
    }
    // 可见区间 end 含端点（ListKit 文档约定）：转半开区间要 +1。
    let lower = max(0, min(start, threads.count))
    let upper = max(lower, min(end + 1, threads.count))
    guard lower < upper else { return }
    let ids = threads[lower..<upper].compactMap { $0.id.isEmpty ? nil : $0.id }
    guard !ids.isEmpty else { return }
    lastWarmupRange = (start, end)
    TiebaThreadWarmup.schedule(ids)
  }

  /// 页头动作（本页页头 = TiebaTopicHeaderAction）。
  private func handleHeaderAction(_ action: TiebaKindListHeaderAction) {
    guard case .topic(.forum(let name)) = action, !name.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.forum(name: name))
  }

  private func handleRowTap(index: Int, region: String, actionIndex: Int?) {
    guard threads.indices.contains(index) else { return }
    let item = threads[index]
    switch region {
    case "avatar":
      guard !item.authorId.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.user(uid: item.authorId))
    case "chip":
      guard !item.forumName.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.forum(name: item.forumName))
    case "showMore":
      guard !item.id.isEmpty else { return }
      expandedIds.toggle(item.id)
      TiebaSceneHaptics.fire("toggle")
      publishInPlace()
    case "action":
      switch actionIndex {
      case 0: openThread(index)
      case 1: shareThread(index)
      case 2: toggleLike(index)
      default: break
      }
    case "media":
      guard !item.hasImageMedia else { return }
      openThread(index)
    case "quote":
      if let quoteId = item.originThread?.threadId, !quoteId.isEmpty {
        TiebaSceneHaptics.fire("press")
        TiebaReadingContextStore.record(.topic(name: topicName), forThreadId: quoteId)
        TiebaNavigator.shared.navigate(.thread(id: quoteId))
      } else {
        openThread(index)
      }
    default:
      openThread(index)
    }
  }

  private func handleMenuAction(index: Int, action: String) {
    guard threads.indices.contains(index) else { return }
    let item = threads[index]
    switch action {
    case "copy-title":
      guard !item.title.isEmpty else { return }
      TiebaClipboard.setString(item.title)
    case "block":
      blockAuthor(index)
    default:
      break
    }
  }

  // MARK: - 动作

  private func openThread(_ index: Int) {
    guard threads.indices.contains(index) else { return }
    let id = threads[index].id
    guard !id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    // 只读上下文桥：让 Thread 页可展示「来自话题 · 话题名」（不改路由/协议）。
    TiebaReadingContextStore.record(.topic(name: topicName), forThreadId: id)
    TiebaNavigator.shared.navigate(.thread(id: id))
  }

  // MARK: - 导航更多菜单

  private func makeMoreMenu() -> UIMenu {
    let refresh = UIAction(
      title: "刷新",
      image: UIImage(systemName: "arrow.clockwise")
    ) { [weak self] _ in
      TiebaSceneHaptics.fire("press")
      self?.reload()
    }
    let copyName = UIAction(
      title: "复制话题名称",
      image: UIImage(systemName: "doc.on.doc")
    ) { [weak self] _ in
      guard let self else { return }
      TiebaClipboard.setString(self.topicName)
      TiebaSceneHaptics.fire("action-success")
      TiebaStatusPill.shared.show(message: "话题名称已复制", style: .success)
    }
    return UIMenu(children: [refresh, copyName])
  }

  private func shareThread(_ index: Int) {
    guard threads.indices.contains(index) else { return }
    let item = threads[index]
    guard !item.id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    let url = "https://tieba.baidu.com/p/\(item.id)"
    let text = item.title.isEmpty ? url : "\(item.title)\n\(url)"
    TiebaShareSheet.present(text: text, from: self)
  }

  private func toggleLike(_ index: Int) {
    guard threads.indices.contains(index) else { return }
    let item = threads[index]
    let id = item.id
    guard !id.isEmpty else { return }
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    let latest = likeMirror[id] ?? item.hasAgree
    let next = !latest
    likeMirror[id] = next
    let generation = (likeGeneration[id] ?? 0) + 1
    likeGeneration[id] = generation
    TiebaSceneHaptics.fire("like")
    applyLike(index, next)

    let target = item.resolvedThreadTarget()
    let threadId = target.threadId.isEmpty ? id : target.threadId
    let knownFirstPostId = item.firstPostId
    let previous = likeTasks[id]
    likeTasks[id] = Task { @MainActor [weak self] in
      if let previous { await previous.value }
      guard let self, self.likeGeneration[id] == generation else { return }
      defer {
        if self.likeGeneration[id] == generation { self.likeTasks[id] = nil }
      }
      guard let likePostId = await TiebaThreadActionAPI.resolveThreadFirstPostId(
        threadId: threadId,
        known: knownFirstPostId
      ) else {
        guard !Task.isCancelled, self.likeGeneration[id] == generation else { return }
        TiebaSceneHaptics.fire("action-fail")
        self.likeMirror[id] = latest
        if let current = self.threads.firstIndex(where: { $0.id == id }) {
          self.applyLike(current, latest)
        }
        TiebaStatusPill.shared.show(
          message: "点赞失败，请稍后重试",
          style: .error
        )
        return
      }
      guard !Task.isCancelled, self.likeGeneration[id] == generation else { return }
      do {
        try await TiebaThreadActionAPI.setAgree(
          threadId: threadId,
          postId: likePostId,
          agree: next
        )
        guard !Task.isCancelled, self.likeGeneration[id] == generation else { return }
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(
          message: next ? "点赞成功" : "已取消点赞", style: .success)
      } catch {
        guard !Task.isCancelled, self.likeGeneration[id] == generation else { return }
        if let vmError = error as? TiebaViewModelError, vmError.message.contains("点过赞") {
          TiebaSceneHaptics.fire("action-success")
          TiebaStatusPill.shared.show(
            message: next ? "点赞成功" : "已取消点赞", style: .success)
          return
        }
        TiebaSceneHaptics.fire("action-fail")
        self.likeMirror[id] = latest
        if let current = self.threads.firstIndex(where: { $0.id == id }) {
          self.applyLike(current, latest)
        }
        TiebaStatusPill.shared.show(
          message: TiebaErrorCopy.message(for: error),
          style: .error
        )
      }
    }
  }

  private func applyLike(_ index: Int, _ liked: Bool) {
    guard threads.indices.contains(index) else { return }
    threads[index].hasAgree = liked
    threads[index].zanNum = max(0, threads[index].zanNum + (liked ? 1 : -1))
    publishFeed(fresh: false)
  }

  private func blockAuthor(_ index: Int) {
    guard threads.indices.contains(index) else { return }
    let item = threads[index]
    let uid = item.authorId
    guard !uid.isEmpty else { return }
    let name = item.authorNameShow.isEmpty ? item.authorName : item.authorNameShow
    let user = TiebaBlockedUser(
      id: String(Int(Date().timeIntervalSince1970 * 1000)),
      uid: uid,
      username: name.isEmpty ? nil : name
    )
    do {
      try TiebaBlockStore.add(user: user)
    } catch {
      TiebaSceneHaptics.fire("action-fail")
      TiebaStatusPill.shared.show(message: "屏蔽失败，请重试", style: .error)
      return
    }
    TiebaSceneHaptics.fire("action-success")
    threads.removeAll { $0.authorId == uid }
    if threads.isEmpty {
      list.footerState = .none
      publishFeed(fresh: true)
      showEmpty()
    } else {
      publishFeed(fresh: true)
    }
  }

  private func visibleThreads(_ threads: [TiebaTypedFeedItem]) -> [TiebaTypedFeedItem] {
    let filter = TiebaPostBlockFilter.load()
    guard !filter.isEmpty || !filter.users.isEmpty else { return threads }
    return threads.filter { item in
      if !filter.isEmpty {
        if filter.isContentBlocked("\(item.title) \(item.abstractText)") { return false }
      }
      if !filter.users.isEmpty {
        let name = item.authorNameShow.isEmpty ? item.authorName : item.authorNameShow
        if filter.isUserBlocked(uid: item.authorId, name: name) { return false }
      }
      return true
    }
  }
}
