// 广场 · 找吧（F-D）：分类 chip + 吧卡列表。
//
// 数据：TiebaSquareAPI.squareForums(className:page:count:)（proto 309653）。
// 吧卡：首字图标 + 吧名 + 「关注 N · 帖子 M」+ 已关注 badge；点击进吧。
// 关注：行右滑（关注/取关），调用 TiebaForumFeedAPI.like/unlike。
//   服务端 SquareForum 只有 forum_id/forum_name/is_like/member_count/thread_count，
//   没有 icon/intro 字段，所以图标用吧名首字、简介用关注数/帖子数代替（见报告，
//   跨域需求：请 api1 在 SquareForum 里补 icon/intro，这里已有降级路径）。
import UIKit

final class TiebaSquareForumListViewController: UIViewController {
  private struct Category {
    let value: String
    let title: String
  }

  /// className 直接透传 proto 的 class_name；空串 = 全部（服务端热门集合）。
  private static let categories: [Category] = [
    Category(value: "", title: "全部"),
    Category(value: "游戏", title: "游戏"),
    Category(value: "娱乐", title: "娱乐"),
    Category(value: "生活", title: "生活"),
    Category(value: "数码", title: "数码"),
  ]

  private let chipsScroll = UIScrollView()
  private let chipsStack = UIStackView()
  private var chipsHeightConstraint: NSLayoutConstraint?
  private var styleRegistration: UITraitChangeRegistration?
  private let list = TiebaKindListContentView()
  private let stateView = TiebaStateContentView()
  private let pill = TiebaPhotoBrowserPillView()
  private lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "square-forums")

  private var items: [TiebaSquareAPI.SquareForum] = []
  /// 关注态的本地覆盖（乐观更新；服务端字段只给初始值，见 rows）。
  private var followedOverride: [Int64: Bool] = [:]
  /// 最后一次服务端确认的关注态：连续快速点按失败时回滚到它，而不是回滚到过期快照。
  private var serverLiked: [Int64: Bool] = [:]
  /// 每个吧的关注请求串行链：同一吧的连续点按按顺序发出，避免乱序响应把状态拨回。
  private var followTasks: [Int64: Task<Void, Never>] = [:]
  /// 每个吧最新关注任务序号：完成后据此清掉 followTasks/followSeq 条目，避免已完成任务
  /// 连同 previous 链与字典条目永久滞留。
  private var followSeq: [Int64: Int] = [:]
  private var className = ""
  /// 当前列表/关注态归属的 UID：切号或登出后清掉账号相关的关注覆盖与在途请求。
  private var loadedAccountUID: String?
  /// 登录/切号/冷启动快照装载后即时清理旧账号关注态（不依赖 tab 重新出现）。
  private var sessionObserver: TiebaPreferenceObservation?
  private var page = 1
  private var hasMore = false
  private var isLoading = false
  /// 翻页数据到位后等列表真正 land 再收 footer（避免 spinner 先消失、行后到）。
  private var loadMoreAwaitingLand = false
  private var loaded = false
  private var requestSeq = 0
  private var chipButtons: [UIButton] = []
  private var selectedChipIndex = 0
  private var loadTask: Task<Void, Never>?
  private var loadMoreTask: Task<Void, Never>?
  /// 切分类后等待新列表落地时回顶（若期间用户已开始拖动则不抢滚动）。
  private var pendingScrollToTop = false
  /// 首次进入有缓存时恢复上次滚动位（切分类始终回顶，不恢复旧分类位置）。
  private var pendingRestoreOffset: CGFloat?
  /// 同分类刷新恢复位时记录请求发起时的偏移；期间用户拖动过就放弃恢复，避免抢滚动。
  private var pendingRestoreOffsetGuard: CGFloat?
  /// 页脚「重试」的来源：刷新失败应重拉首页，翻页失败只重试失败页（不丢已加载页）。
  private var footerRetryNeedsReload = false

  isolated deinit {
    loadTask?.cancel()
    loadMoreTask?.cancel()
    for task in followTasks.values { task.cancel() }
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
    setupChipBar()
    styleRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (controller: TiebaSquareForumListViewController, _) in
      controller.applyChipBarMetrics()
    }
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    list.onPageDataMissing = { [weak self] in self?.driver.republishCurrentPage() }
    // 可读列：列表与骨架共用 16pt 下限并按 700pt 居中，与 chip 条/宽屏列对齐。
    list.horizontalInset = 16
    stateView.skeletonInsets = UIEdgeInsets(top: 8, left: 16, bottom: 24, right: 16)
    // 右滑两个动作：关注 / 取关（系统动作条不按行变化，故两条常驻；
    // 行上的 badge 才是当前态，点错也不会重复关注——点赞接口幂等，失败会回滚）。
    // 侧滑动作标题是系统白字：底色压深到与白字 ≥4.5:1（系统亮绿/亮灰不达标）。
    list.swipeActions = [
      [
        "action": "follow", "title": "关注", "icon": "plus.circle.fill",
        "backgroundColor": "#1E7F3A",
      ],
      [
        "action": "unfollow", "title": "取关", "icon": "minus.circle.fill",
        "backgroundColor": "#636366",
      ],
    ]
    stateView.skeletonVariant = .row
    stateView.skeletonCount = 6
    stateView.isHidden = true
    stateView.isDark = TiebaChromeTheme.current.dark
    for subview in [list, stateView, pill] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    NSLayoutConstraint.activate([
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: chipsScroll.bottomAnchor, constant: 8),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: list.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
      pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      pill.bottomAnchor.constraint(
        equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
      pill.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.82),
    ])
    let sessionToken = NotificationCenter.default.addObserver(
      forName: TiebaSession.didChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.reloadIfAccountChanged() }
    }
    sessionObserver = TiebaPreferenceObservation(observer: sessionToken)
    selectChip(index: 0)
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    reloadIfAccountChanged()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyBottomInset()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyBottomInset()
    applyChipBarInsets()
    let width = TiebaLayout.quantize(list.bounds.width - list.horizontalInset * 2)
    driver.updateWidth(width)
  }

  /// 分类 chip 条左右内缩对齐列表可读列（宽屏/横屏居中收窄，窄屏至少 16pt）。
  private func applyChipBarInsets() {
    let inset = TiebaLayout.columnInset(for: chipsScroll.bounds.width, minimum: 16)
    if abs(chipsScroll.contentInset.left - inset) > 0.5
      || abs(chipsScroll.contentInset.right - inset) > 0.5
    {
      chipsScroll.contentInset = UIEdgeInsets(top: 0, left: inset, bottom: 0, right: inset)
    }
  }

  /// 底部内容内白 = 安全区（含底栏）+ 24，避免最后一张吧卡被底栏盖住。
  private func applyBottomInset() {
    let bottom = view.safeAreaInsets.bottom + 24
    if abs(list.contentInsetBottom - bottom) > 0.5 {
      list.contentInsetBottom = bottom
    }
    // 列表 contentInsetAdjustmentBehavior = .never：滚动条内白与内容内白同步，
    // 避免底部滚动条压进 Home Indicator / 底栏区域。
    let indicatorInsets = UIEdgeInsets(
      top: list.contentInsetTop, left: 0, bottom: list.contentInsetBottom, right: 0
    )
    if list.collectionView.verticalScrollIndicatorInsets != indicatorInsets {
      list.collectionView.verticalScrollIndicatorInsets = indicatorInsets
    }
  }

  // MARK: - 分类 chip 条

  private func setupChipBar() {
    chipsScroll.translatesAutoresizingMaskIntoConstraints = false
    chipsScroll.showsHorizontalScrollIndicator = false
    chipsScroll.contentInsetAdjustmentBehavior = .never
    chipsScroll.scrollsToTop = false
    chipsScroll.contentInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
    chipsStack.translatesAutoresizingMaskIntoConstraints = false
    chipsStack.axis = .horizontal
    chipsStack.alignment = .center
    chipsStack.spacing = 8
    view.addSubview(chipsScroll)
    chipsScroll.addSubview(chipsStack)
    let heightConstraint = chipsScroll.heightAnchor.constraint(
      equalToConstant: Self.chipBarHeight())
    chipsHeightConstraint = heightConstraint
    NSLayoutConstraint.activate([
      chipsScroll.topAnchor.constraint(equalTo: view.topAnchor),
      // 横屏/刘海屏左右贴安全区，避免 chip 滚到刘海/圆角下。
      chipsScroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      chipsScroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      heightConstraint,
      chipsStack.topAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.topAnchor),
      chipsStack.bottomAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.bottomAnchor),
      chipsStack.leadingAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.leadingAnchor),
      chipsStack.trailingAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.trailingAnchor),
      chipsStack.heightAnchor.constraint(equalTo: chipsScroll.frameLayoutGuide.heightAnchor),
    ])
    for (index, category) in Self.categories.enumerated() {
      var config = UIButton.Configuration.gray()
      config.title = category.title
      config.cornerStyle = .capsule
      config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
      config.baseForegroundColor = .label
      let button = UIButton(configuration: config)
      button.tag = index
      button.translatesAutoresizingMaskIntoConstraints = false
      button.accessibilityLabel = "分类：\(category.title)"
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
      button.addTarget(self, action: #selector(handleChipTap(_:)), for: .touchUpInside)
      chipButtons.append(button)
      chipsStack.addArrangedSubview(button)
    }
    applyChipSelection()
  }

  /// chip 条最小 44pt；随 Dynamic Type 实际行高继续增高，AX 字号下文字不被裁切。
  private static func chipBarHeight() -> CGFloat {
    let line = ceil(TiebaSimpleText.uiFont(style: .body).lineHeight)
    return max(44, line + 16)
  }

  private func applyChipBarMetrics() {
    chipsHeightConstraint?.constant = Self.chipBarHeight()
    view.setNeedsLayout()
  }

  private func applyChipSelection() {
    let theme = TiebaChromeTheme.current
    let traits = UITraitCollection(userInterfaceStyle: theme.dark ? .dark : .light)
    let tint = theme.tint.resolvedColor(with: traits)
    let selectedFillAlpha: CGFloat = theme.dark ? 0.28 : 0.16
    let page = TiebaListAppearance.pageBackground.resolvedColor(with: traits)
    let selectedBackground = composite(tint, alpha: selectedFillAlpha, over: page)
    let selectedForeground = TiebaChromeTheme.accessibleForeground(
      from: tint, on: selectedBackground)
    for (offset, button) in chipButtons.enumerated() {
      let selected = offset == selectedChipIndex
      button.configuration?.baseBackgroundColor = selected ? selectedBackground : nil
      button.configuration?.baseForegroundColor = selected
        ? selectedForeground : TiebaAccessibleColors.metadata
      button.accessibilityTraits = selected ? [.button, .selected] : .button
    }
  }

  private func composite(_ foreground: UIColor, alpha: CGFloat, over background: UIColor)
    -> UIColor
  {
    var fr: CGFloat = 0, fg: CGFloat = 0, fb: CGFloat = 0, fa: CGFloat = 0
    var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
    guard foreground.getRed(&fr, green: &fg, blue: &fb, alpha: &fa),
      background.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
    else { return background }
    let t = min(max(alpha, 0), 1)
    return UIColor(
      red: fr * t + br * (1 - t),
      green: fg * t + bg * (1 - t),
      blue: fb * t + bb * (1 - t),
      alpha: 1
    )
  }

  private func selectChip(index: Int) {
    guard Self.categories.indices.contains(index) else { return }
    selectedChipIndex = index
    applyChipSelection()
    let next = Self.categories[index].value
    guard next != className || !loaded else { return }
    // 首次进入（className 未变）不算换分类：保留缓存滚动位；只有真正切分类才回顶（P1-10）。
    let switching = next != className
    if switching { saveCurrentOffset() }
    className = next
    loaded = false
    if switching {
      pendingScrollToTop = true
      pendingRestoreOffset = nil
      pendingRestoreOffsetGuard = nil
    }
    reload(switching: switching)
  }

  @objc private func handleChipTap(_ sender: UIButton) {
    guard Self.categories.indices.contains(sender.tag), sender.tag != selectedChipIndex else { return }
    TiebaSceneHaptics.fire("segment")
    selectChip(index: sender.tag)
  }

  // MARK: - 缓存

  private var cacheKey: String {
    TiebaSquareCaches.key(uid: TiebaSquareCaches.currentUID(), scope: "forums|\(className)")
  }

  private func saveCurrentOffset() {
    guard !items.isEmpty else { return }
    TiebaSquareCaches.forums.updateOffset(
      list.collectionView.contentOffset.y, for: cacheKey
    )
  }

  private func storeCache(for key: String) {
    TiebaSquareCaches.forums.store(
      .init(
        items: items,
        hasMore: hasMore,
        page: page,
        lastLoadedAt: Date(),
        offsetY: list.collectionView.contentOffset.y
      ),
      for: key
    )
  }

  // MARK: - 数据

  func squareReloadIfNeeded() {
    reloadIfAccountChanged()
    guard !loaded, !isLoading else { return }
    reload()
  }

  /// 切号/登出后回到广场：旧账号的关注覆盖、回滚基线与串行任务全部作废，
  /// 否则新账号会沿用旧账号的「已关注」状态并基于错误基线回滚。
  private func reloadIfAccountChanged() {
    let currentUID = TiebaSquareCaches.currentUID()
    guard let loadedAccountUID, loadedAccountUID != currentUID else { return }
    TiebaSquareCaches.discardAccounts(except: currentUID)
    self.loadedAccountUID = currentUID
    for task in followTasks.values { task.cancel() }
    followTasks.removeAll()
    // 保留 followSeq 单调递增：被取消的旧任务 defer 仍会按 seq 比对，
    // 清零后新任务复用同一序号会被旧 defer 误清新条目。
    followedOverride.removeAll()
    serverLiked.removeAll()
    items = []
    page = 1
    hasMore = false
    loaded = false
    pendingScrollToTop = true
    reload(switching: true)
  }

  private func reload(switching: Bool = false) {
    requestSeq += 1
    let seq = requestSeq
    loadTask?.cancel()
    loadMoreTask?.cancel()
    isLoading = true
    loadMoreAwaitingLand = false
    if list.footerState == .loading { list.footerState = hasMore ? .more : .none }
    let targetClass = className
    let requestUID = TiebaSquareCaches.currentUID()
    loadedAccountUID = requestUID
    let key = TiebaSquareCaches.key(uid: requestUID, scope: "forums|\(targetClass)")
    let cached = TiebaSquareCaches.forums.entry(for: key)
    if let cached, !cached.items.isEmpty {
      // SWR：先铺缓存（不显示骨架、不换页键之外的重建），随后回源刷新。
      items = cached.items
      page = cached.page
      hasMore = cached.hasMore
      loaded = true
      if !switching, driver.pageKey.isEmpty, let offset = cached.offsetY, offset > 0 {
        pendingRestoreOffset = offset
        pendingRestoreOffsetGuard = nil
      }
      list.footerState = cached.hasMore ? .more : .none
      publish(fresh: driver.pageKey.isEmpty || switching, reveal: true, scrollToTop: switching)
    } else if switching || items.isEmpty {
      items = []
      page = 1
      hasMore = false
      loaded = false
      showState(.loading)
      // showState 会清掉待回顶标记；切分类无缓存时仍需在新列表落地后回顶（P1-10）。
      if switching { pendingScrollToTop = true }
    }
    let offsetBefore = list.collectionView.contentOffset.y
    loadTask = Task { @MainActor [weak self] in
      defer {
        if let self, seq == self.requestSeq {
          self.isLoading = false
          self.list.endRefreshing()
        }
      }
      do {
        let result = try await TiebaSquareAPI.squareForums(
          className: targetClass, page: 1, count: 30
        )
        guard !Task.isCancelled, let self, seq == self.requestSeq,
          TiebaSquareCaches.currentUID() == requestUID
        else { return }
        let hadRows = !self.items.isEmpty
        self.items = result.items
        self.reconcileFollowState(with: result.items)
        self.page = 1
        self.hasMore = result.hasMore && !result.items.isEmpty
        self.loaded = true
        self.footerRetryNeedsReload = false
        self.storeCache(for: key)
        guard !result.items.isEmpty else {
          self.showState(
            .empty(image: "square.grid.2x2", text: "这个分类下还没有吧", retryTitle: "刷新")
          )
          return
        }
        self.list.footerState = result.hasMore ? .more : .none
        let fresh = !hadRows || self.driver.pageKey.isEmpty
        if !switching, hadRows, offsetBefore > 0 {
          self.pendingRestoreOffset = offsetBefore
          self.pendingRestoreOffsetGuard = offsetBefore
        }
        self.publish(fresh: fresh, reveal: true, scrollToTop: switching)
      } catch {
        guard !Task.isCancelled, let self, seq == self.requestSeq,
          TiebaSquareCaches.currentUID() == requestUID
        else { return }
        if self.items.isEmpty {
          self.showState(
            .error(
              message: TiebaErrorCopy.message(for: error),
              image: "exclamationmark.triangle"
            )
          )
        } else {
          // 已有内容保留，翻页/刷新失败只给可点重试页脚，不清空列表。
          self.publish(
            fresh: self.driver.pageKey.isEmpty, reveal: true, scrollToTop: switching
          )
          self.footerRetryNeedsReload = true
          self.list.footerState = .retry
          self.showPill(success: false, text: TiebaErrorCopy.message(for: error))
        }
      }
    }
  }

  private func loadMore() {
    guard hasMore, !isLoading else { return }
    isLoading = true
    list.footerState = .loading
    let next = page + 1
    let seq = requestSeq
    let targetClass = className
    let requestUID = TiebaSquareCaches.currentUID()
    let requestKey = TiebaSquareCaches.key(uid: requestUID, scope: "forums|\(targetClass)")
    loadMoreTask?.cancel()
    loadMoreTask = Task { @MainActor [weak self] in
      defer {
        if let self, seq == self.requestSeq, !self.loadMoreAwaitingLand {
          self.isLoading = false
        }
      }
      do {
        let result = try await TiebaSquareAPI.squareForums(
          className: targetClass, page: next, count: 30
        )
        guard !Task.isCancelled, let self, seq == self.requestSeq,
          TiebaSquareCaches.currentUID() == requestUID
        else { return }
        self.items.append(contentsOf: result.items)
        self.page = next
        self.hasMore = result.hasMore && !result.items.isEmpty
        self.footerRetryNeedsReload = false
        self.storeCache(for: requestKey)
        self.loadMoreAwaitingLand = true
        self.publish(fresh: false)
      } catch {
        guard !Task.isCancelled, let self, seq == self.requestSeq,
          TiebaSquareCaches.currentUID() == requestUID
        else { return }
        self.loadMoreAwaitingLand = false
        self.isLoading = false
        self.footerRetryNeedsReload = false
        self.list.footerState = .retry
        self.showPill(success: false, text: TiebaErrorCopy.message(for: error))
      }
    }
  }

  // MARK: - 行

  private func publish(fresh: Bool, reveal: Bool = false, scrollToTop: Bool = false) {
    driver.publishTypedRows(
      fresh: fresh,
      onLanded: { [weak self] in
        guard let self else { return }
        if self.loadMoreAwaitingLand {
          self.loadMoreAwaitingLand = false
          self.isLoading = false
          self.list.footerState = self.hasMore ? .more : .none
        }
        if reveal {
          self.stateView.isHidden = true
          self.list.isHidden = false
        }
        if scrollToTop, self.pendingScrollToTop {
          self.pendingScrollToTop = false
          // 异步落地时若用户已开始拖动，不强行把列表拽回顶部。
          if !self.list.isTouchInteractionActive {
            self.list.scrollToTop(animated: false)
          }
        }
        if let offset = self.pendingRestoreOffset {
          self.pendingRestoreOffset = nil
          let guardOffset = self.pendingRestoreOffsetGuard
          self.pendingRestoreOffsetGuard = nil
          let movedByUser = guardOffset.map {
            abs(self.list.collectionView.contentOffset.y - $0) > 1
          } ?? false
          if offset > 0, !scrollToTop, !movedByUser, !self.list.isTouchInteractionActive {
            self.list.layoutIfNeeded()
            self.list.withoutScrollCallbacks {
              self.list.collectionView.setContentOffset(
                CGPoint(x: 0, y: offset), animated: false
              )
            }
          }
        }
      },
      makeRows: { [weak self] in
        self?.typedRows() ?? []
      }
    )
  }

  private func typedRows() -> [TiebaTypedKindRow] {
    let theme = TiebaTypedSimpleRowColors.currentTheme()
    return items.map { forum in
      let liked = followedOverride[forum.forumId] ?? forum.isLiked
      return .simple(TiebaTypedSimpleRow(
        variant: .user,
        a11y: "\(forum.name)，\(liked ? "已关注" : "未关注")，关注 \(self.formatted(forum.memberCount))，帖子 \(self.formatted(forum.threadCount))",
        title: forum.name,
        subtitle: "关注 \(self.formatted(forum.memberCount)) · 帖子 \(self.formatted(forum.threadCount))",
        badge: liked ? "已关注" : "",
        avatarInitial: String(forum.name.prefix(1)),
        showsChevron: true,
        marginH: 0,
        marginV: 4,
        paddingH: 14,
        paddingV: 11,
        gap: 12,
        radius: TiebaDesignSystem.Radius.card,
        borderWidth: 0.5,
        avatarSize: 46,
        chevronSize: 13,
        subtitleMarginTop: 2,
        badgePaddingH: 7,
        badgePaddingV: 3,
        badgeRadius: 8,
        titleSize: 16,
        titleWeight: 600,
        titleLineHeight: 21,
        subtitleSize: 13,
        subtitleLineHeight: 18,
        badgeSize: 12,
        badgeWeight: 600,
        colors: theme
      ))
    }
  }

  private func showState(_ state: TiebaState) {
    pendingRestoreOffset = nil
    pendingRestoreOffsetGuard = nil
    pendingScrollToTop = false
    driver.discardPendingPublish()
    stateView.state = state
    stateView.isHidden = false
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.onButtonPress = { [weak self] _ in self?.reload() }
    list.isHidden = true
  }

  private func formatted(_ value: Int) -> String {
    if value >= 10_000 {
      return String(format: "%.1f万", Double(value) / 10_000)
    }
    return "\(value)"
  }

  // MARK: - 事件

  private func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, _, _):
      guard items.indices.contains(index) else { return }
      let forum = items[index]
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.forum(name: forum.name, forumId: String(forum.forumId)))
    case .swipeAction(let index, let action):
      guard items.indices.contains(index) else { return }
      switch action {
      case "follow": toggleFollow(items[index], follow: true, index: index)
      case "unfollow": toggleFollow(items[index], follow: false, index: index)
      default: break
      }
    case .reachEnd:
      loadMore()
    case .footerTap:
      if list.footerState == .retry {
        if footerRetryNeedsReload { reload() } else { loadMore() }
      } else {
        loadMore()
      }
    case .refreshRequested:
      reload()
    default:
      break
    }
  }

  /// 新列表落地后用服务端关注态校正本地覆盖：只有在途关注任务保留乐观覆盖，
  /// 否则清掉覆盖并刷新回滚基线，避免覆盖永久盖住服务端的新状态。
  private func reconcileFollowState(with items: [TiebaSquareAPI.SquareForum]) {
    let present = Set(items.map(\.forumId))
    followedOverride = followedOverride.filter {
      present.contains($0.key) && followTasks[$0.key] != nil
    }
    serverLiked = serverLiked.filter { present.contains($0.key) }
    for forum in items where followTasks[forum.forumId] == nil {
      serverLiked[forum.forumId] = forum.isLiked
    }
  }

  private func toggleFollow(_ forum: TiebaSquareAPI.SquareForum, follow: Bool, index: Int) {
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaSceneHaptics.fire("action-fail")
      TiebaNavigator.shared.navigate(.login)
      return
    }
    let id = forum.forumId
    // 关注写请求归属发起时的账号：切号/登出后在途任务不得落到新账号或改动新列表状态。
    let requestUID = TiebaSquareCaches.currentUID()
    if serverLiked[id] == nil { serverLiked[id] = forum.isLiked }
    let before = followedOverride[id] ?? forum.isLiked
    guard before != follow else {
      showPill(success: true, text: follow ? "已关注" : "已取消关注")
      return
    }
    followedOverride[id] = follow
    TiebaSceneHaptics.fire("favorite")
    publish(fresh: false)
    let previous = followTasks[id]
    let seq = (followSeq[id] ?? 0) + 1
    followSeq[id] = seq
    let forumName = forum.name
    let task = Task { @MainActor [weak self] in
      defer {
        if let self, self.followSeq[id] == seq {
          self.followTasks[id] = nil
          self.followSeq[id] = nil
        }
      }
      // 同一吧的请求按点按顺序串行：快速连点不会乱序落地。
      await previous?.value
      guard !Task.isCancelled, TiebaSquareCaches.currentUID() == requestUID else { return }
      do {
        // tbs 续期失败按真实错误提示（原来吞成空串，服务端只会回笼统的缺少 tbs）；
        // 续期期间若已切号/离页被取消，不得继续发出关注写请求。
        let tbs = try await TiebaSession.requireTbs()
        try Task.checkCancellation()
        guard TiebaSquareCaches.currentUID() == requestUID else { return }
        if follow {
          _ = try await TiebaForumFeedAPI.like(
            forumId: String(id), forumName: forumName, tbs: tbs
          )
        } else {
          try await TiebaForumFeedAPI.unlike(
            forumId: String(id), forumName: forumName, tbs: tbs
          )
        }
        guard !Task.isCancelled, let self, TiebaSquareCaches.currentUID() == requestUID else {
          return
        }
        self.serverLiked[id] = follow
        TiebaSceneHaptics.fire("action-success")
        self.showPill(success: true, text: follow ? "已关注 \(forumName)" : "已取消关注")
      } catch {
        guard !Task.isCancelled, let self, TiebaSquareCaches.currentUID() == requestUID else {
          return
        }
        if self.followedOverride[id] == follow {
          let rollback = self.serverLiked[id] ?? before
          self.followedOverride[id] = rollback
          self.publish(fresh: false)
        }
        TiebaSceneHaptics.fire("action-fail")
        self.showPill(success: false, text: TiebaErrorCopy.message(for: error))
      }
    }
    followTasks[id] = task
  }

  private func showPill(success: Bool, text: String) {
    pill.showResult(success: success, text: text)
    if UIAccessibility.isVoiceOverRunning {
      UIAccessibility.post(notification: .announcement, argument: text)
    }
  }
}

extension TiebaSquareForumListViewController: TiebaSquareReloadable, TiebaSquareThemeable {
  func squareThemeDidChange() {
    stateView.isDark = TiebaChromeTheme.current.dark
    applyChipSelection()
    // 扁平档容器不透明底色按初始化时的页面底色烘焙：主题切换（含纯黑 AMOLED）
    // 需重刷容器与在屏行表面。
    list.refreshVisibleRowsSurface()
    // 已发布的行字色/底色在字典里是发布时刻的色板：重推一遍。
    if !items.isEmpty { publish(fresh: driver.pageKey.isEmpty, reveal: true) }
  }
}
