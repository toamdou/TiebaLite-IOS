// 广场 · 签到榜（F-D）：排名 / 吧名 / 签到人数，「我关注的吧」高亮。
//
// 数据：TiebaSquareAPI.rankForums(forumName:type:page:)（sign/index 落地页）。
// 该页是「贴吧排行榜」目录级榜单（以某个吧所属目录为单位统计），没有真·全站榜，
// 所以页内提供目录 chip；默认「游戏」，切换目录即换 kw。
// 自己高亮：优先复用已关注吧内存快照（TiebaFollowedForums.currentSnapshot()），
// 没有快照时再拉全量关注吧列表，命中的行加「我关注」badge。
import UIKit

final class TiebaSignRankViewController: UIViewController {
  private struct Catalog {
    let title: String
    /// sign/index 的 kw：任一属于目标目录的吧名（实测：游戏/娱乐/生活/百度/综合/贴吧）。
    let keyword: String
  }

  private static let catalogs: [Catalog] = [
    Catalog(title: "游戏", keyword: "游戏"),
    Catalog(title: "娱乐", keyword: "娱乐"),
    Catalog(title: "生活", keyword: "生活"),
    Catalog(title: "数码", keyword: "百度"),
    Catalog(title: "综合", keyword: "综合"),
    Catalog(title: "服务中心", keyword: "贴吧"),
  ]

  private let chipsScroll = UIScrollView()
  private let chipsStack = UIStackView()
  private var chipsHeightConstraint: NSLayoutConstraint?
  private var styleRegistration: UITraitChangeRegistration?
  private let typeControl = TiebaScaledSegmentedControl(
    scaledTitles: TiebaSquareAPI.RankType.allCases.map(\.title))
  private let noteLabel = UILabel()
  private let list = TiebaKindListContentView()
  private let stateView = TiebaStateContentView()
  private let pill = TiebaPhotoBrowserPillView()
  private lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "square-sign-rank")

  private var items: [TiebaSquareAPI.RankForum] = []
  private var likedForums: Set<String> = []
  /// 当前列表/高亮归属的 UID：切号或登出后清掉旧账号的关注高亮并重拉。
  private var loadedAccountUID: String?
  /// 登录/切号/冷启动快照装载后即时更新「我关注」高亮（不依赖 tab 重新出现）。
  private var sessionObserver: TiebaPreferenceObservation?
  private var catalogIndex = 0
  private var type: TiebaSquareAPI.RankType = .weekly
  private var page = 1
  private var hasMore = false
  private var isLoading = false
  /// 翻页数据到位后等列表真正 land 再收 footer（避免 spinner 先消失、行后到）。
  private var loadMoreAwaitingLand = false
  private var loaded = false
  private var requestSeq = 0
  private var chipButtons: [UIButton] = []
  private var loadTask: Task<Void, Never>?
  private var loadMoreTask: Task<Void, Never>?
  private var likedTask: Task<Void, Never>?
  /// 切目录/周期后等待新列表落地时回顶（若期间用户已开始拖动则不抢滚动）。
  private var pendingScrollToTop = false
  /// 首次进入有缓存时恢复上次滚动位（切目录/周期始终回顶）。
  private var pendingRestoreOffset: CGFloat?
  /// 同分类刷新恢复位时记录请求发起时的偏移；期间用户拖动过就放弃恢复，避免抢滚动。
  private var pendingRestoreOffsetGuard: CGFloat?
  /// 页脚「重试」的来源：刷新失败应重拉首页，翻页失败只重试失败页（不丢已加载页）。
  private var footerRetryNeedsReload = false

  isolated deinit {
    loadTask?.cancel()
    loadMoreTask?.cancel()
    likedTask?.cancel()
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
    setupHeader()
    styleRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (controller: TiebaSignRankViewController, _) in
      controller.applyChipBarMetrics()
    }
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    list.onPageDataMissing = { [weak self] in self?.driver.republishCurrentPage() }
    // 可读列：列表与骨架共用 16pt 下限并按 700pt 居中，与 chip 条/头部列对齐。
    list.horizontalInset = 16
    stateView.skeletonInsets = UIEdgeInsets(top: 8, left: 16, bottom: 24, right: 16)
    stateView.skeletonVariant = .row
    stateView.skeletonCount = 8
    stateView.isHidden = true
    stateView.isDark = TiebaChromeTheme.current.dark
    for subview in [list, stateView, pill] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    NSLayoutConstraint.activate([
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: noteLabel.bottomAnchor, constant: 10),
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
    selectCatalog(index: 0, force: true)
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

  /// 目录 chip 条左右内缩对齐列表可读列（宽屏/横屏居中收窄，窄屏至少 16pt）。
  private func applyChipBarInsets() {
    let inset = TiebaLayout.columnInset(for: chipsScroll.bounds.width, minimum: 16)
    if abs(chipsScroll.contentInset.left - inset) > 0.5
      || abs(chipsScroll.contentInset.right - inset) > 0.5
    {
      chipsScroll.contentInset = UIEdgeInsets(top: 0, left: inset, bottom: 0, right: inset)
    }
  }

  /// 底部内容内白 = 安全区（含底栏）+ 24，避免最后一行榜单被底栏盖住。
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

  // MARK: - 头部（目录 chip + 周期分段 + 口径说明）

  private func setupHeader() {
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

    typeControl.selectedSegmentIndex = TiebaSquareAPI.RankType.allCases.firstIndex(of: type) ?? 0
    typeControl.addTarget(self, action: #selector(handleTypeChange), for: .valueChanged)
    typeControl.accessibilityLabel = "榜单周期"
    if #available(iOS 26.0, *) {
      typeControl.selectedSegmentTintColor = nil
    }

    noteLabel.numberOfLines = 0
    noteLabel.text = "贴吧排行榜以目录为单位统计（选任一同目录吧名即可切换目录）"
    noteLabel.font = TiebaSimpleText.uiFont(style: .caption1)
    noteLabel.adjustsFontForContentSizeCategory = true
    noteLabel.textColor = TiebaAccessibleColors.metadata
    noteLabel.translatesAutoresizingMaskIntoConstraints = false
    typeControl.translatesAutoresizingMaskIntoConstraints = false
    for subview in [typeControl, noteLabel] as [UIView] {
      view.addSubview(subview)
    }
    let heightConstraint = chipsScroll.heightAnchor.constraint(
      equalToConstant: Self.chipBarHeight())
    chipsHeightConstraint = heightConstraint
    let safe = view.safeAreaLayoutGuide
    // 周期分段：iPhone 铺满安全区，iPad 封顶 420pt 居中（不再拉成整屏长条）。
    let typeFill = typeControl.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -32)
    typeFill.priority = UILayoutPriority(999)
    let typeCapped = typeControl.widthAnchor.constraint(equalToConstant: 420)
    typeCapped.priority = UILayoutPriority(998)
    // 口径说明：与列表同一可读列（同一容器宽 − 32、封顶 700），横屏与列表列边对齐。
    let noteFill = noteLabel.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -32)
    noteFill.priority = UILayoutPriority(999)
    let noteCapped = noteLabel.widthAnchor.constraint(equalToConstant: TiebaLayout.maxContentWidth)
    noteCapped.priority = UILayoutPriority(998)
    NSLayoutConstraint.activate([
      chipsScroll.topAnchor.constraint(equalTo: view.topAnchor),
      // 横屏/刘海屏左右贴安全区，避免 chip 滚到刘海/圆角下。
      chipsScroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
      chipsScroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
      heightConstraint,
      chipsStack.topAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.topAnchor),
      chipsStack.bottomAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.bottomAnchor),
      chipsStack.leadingAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.leadingAnchor),
      chipsStack.trailingAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.trailingAnchor),
      chipsStack.heightAnchor.constraint(equalTo: chipsScroll.frameLayoutGuide.heightAnchor),
      typeControl.topAnchor.constraint(equalTo: chipsScroll.bottomAnchor, constant: 8),
      typeControl.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
      typeControl.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
      typeFill,
      typeCapped,
      noteLabel.topAnchor.constraint(equalTo: typeControl.bottomAnchor, constant: 8),
      noteLabel.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
      noteLabel.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth),
      noteFill,
      noteCapped,
    ])
    for (index, catalog) in Self.catalogs.enumerated() {
      var config = UIButton.Configuration.gray()
      config.title = catalog.title
      config.cornerStyle = .capsule
      config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
      config.baseForegroundColor = .label
      let button = UIButton(configuration: config)
      button.tag = index
      button.translatesAutoresizingMaskIntoConstraints = false
      button.accessibilityLabel = "目录：\(catalog.title)"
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
      let selected = offset == catalogIndex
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

  private func selectCatalog(index: Int, force: Bool = false) {
    guard Self.catalogs.indices.contains(index) else { return }
    guard force || index != catalogIndex else { return }
    let switching = index != catalogIndex
    if switching { saveCurrentOffset() }
    catalogIndex = index
    applyChipSelection()
    if switching {
      pendingScrollToTop = true
      pendingRestoreOffset = nil
      pendingRestoreOffsetGuard = nil
    }
    reload(resetHighlight: force || likedForums.isEmpty, switching: switching)
  }

  @objc private func handleChipTap(_ sender: UIButton) {
    guard Self.catalogs.indices.contains(sender.tag), sender.tag != catalogIndex else { return }
    TiebaSceneHaptics.fire("segment")
    selectCatalog(index: sender.tag)
  }

  @objc private func handleTypeChange() {
    guard let next = TiebaSquareAPI.RankType(rawValue: typeControl.selectedSegmentIndex),
          next != type else { return }
    TiebaSceneHaptics.fire("segment")
    saveCurrentOffset()
    type = next
    pendingScrollToTop = true
    pendingRestoreOffset = nil
    pendingRestoreOffsetGuard = nil
    reload(switching: true)
  }

  // MARK: - 缓存

  private var cacheKey: String {
    let keyword = Self.catalogs[catalogIndex].keyword
    return TiebaSquareCaches.key(
      uid: TiebaSquareCaches.currentUID(),
      scope: "rank|\(keyword)|\(type.rawValue)"
    )
  }

  private func saveCurrentOffset() {
    guard !items.isEmpty else { return }
    TiebaSquareCaches.rank.updateOffset(
      list.collectionView.contentOffset.y, for: cacheKey
    )
  }

  private func storeCache(for key: String) {
    TiebaSquareCaches.rank.store(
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
    reload(resetHighlight: true)
  }

  /// 切号/登出后回到榜单：清掉旧账号的「我关注」高亮与在途任务，按新 UID 重拉。
  private func reloadIfAccountChanged() {
    let currentUID = TiebaSquareCaches.currentUID()
    guard let loadedAccountUID, loadedAccountUID != currentUID else { return }
    TiebaSquareCaches.discardAccounts(except: currentUID)
    self.loadedAccountUID = currentUID
    likedTask?.cancel()
    likedTask = nil
    likedForums = []
    items = []
    page = 1
    hasMore = false
    loaded = false
    pendingScrollToTop = true
    reload(resetHighlight: true, switching: true)
  }

  private func reload(resetHighlight: Bool = false, switching: Bool = false) {
    requestSeq += 1
    let seq = requestSeq
    loadTask?.cancel()
    loadMoreTask?.cancel()
    loadMoreAwaitingLand = false
    if list.footerState == .loading { list.footerState = hasMore ? .more : .none }
    let keyword = Self.catalogs[catalogIndex].keyword
    let targetType = type
    let requestUID = TiebaSquareCaches.currentUID()
    loadedAccountUID = requestUID
    let key = TiebaSquareCaches.key(
      uid: requestUID, scope: "rank|\(keyword)|\(targetType.rawValue)")
    isLoading = true
    let cached = TiebaSquareCaches.rank.entry(for: key)
    if let cached, !cached.items.isEmpty {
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
      // showState 会清掉待回顶标记；切目录/周期无缓存时仍需在新列表落地后回顶（P1-10）。
      if switching { pendingScrollToTop = true }
    }
    if resetHighlight { loadLikedForums() }
    let offsetBefore = list.collectionView.contentOffset.y
    loadTask = Task { @MainActor [weak self] in
      defer {
        if let self, seq == self.requestSeq {
          self.isLoading = false
          self.list.endRefreshing()
        }
      }
      do {
        let result = try await TiebaSquareAPI.rankForums(
          forumName: keyword, type: targetType, page: 1
        )
        guard !Task.isCancelled, let self, seq == self.requestSeq,
          TiebaSquareCaches.currentUID() == requestUID
        else { return }
        let hadRows = !self.items.isEmpty
        self.items = result.items
        self.page = 1
        self.hasMore = result.hasMore && !result.items.isEmpty
        self.loaded = true
        self.footerRetryNeedsReload = false
        self.storeCache(for: key)
        guard !result.items.isEmpty else {
          self.showState(
            .empty(image: "trophy", text: "这个目录暂时没有榜单数据", retryTitle: "刷新")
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
          // 已有缓存/旧内容：失败不打断阅读，确保列表可见（seed 发布可能被后续发布取消）。
          self.publish(
            fresh: self.driver.pageKey.isEmpty, reveal: true, scrollToTop: switching
          )
          self.footerRetryNeedsReload = true
          self.list.footerState = .retry
          self.showErrorPill(error)
        }
      }
    }
  }

  private func loadMore() {
    guard hasMore, !isLoading else { return }
    isLoading = true
    list.footerState = .loading
    let next = page + 1
    let keyword = Self.catalogs[catalogIndex].keyword
    let targetType = type
    let seq = requestSeq
    let requestUID = TiebaSquareCaches.currentUID()
    let requestKey = TiebaSquareCaches.key(
      uid: requestUID, scope: "rank|\(keyword)|\(targetType.rawValue)")
    loadMoreTask?.cancel()
    loadMoreTask = Task { @MainActor [weak self] in
      defer {
        if let self, seq == self.requestSeq, !self.loadMoreAwaitingLand {
          self.isLoading = false
        }
      }
      do {
        let result = try await TiebaSquareAPI.rankForums(
          forumName: keyword, type: targetType, page: next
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
        self.showErrorPill(error)
      }
    }
  }

  private func showErrorPill(_ error: Error) {
    let text = TiebaErrorCopy.message(for: error)
    pill.showResult(success: false, text: text)
    announce("加载失败：\(text)")
  }

  private func announce(_ message: String) {
    if UIAccessibility.isVoiceOverRunning {
      UIAccessibility.post(notification: .announcement, argument: message)
    }
  }

  /// 「自己高亮」：优先复用关注吧内存快照，没有快照再全量拉取（未登录/失败静默，不阻断榜单）。
  private func loadLikedForums() {
    // 任何一次重算都作废旧拉取（含快照/登出早退路径），避免旧网络结果回写覆盖新状态。
    likedTask?.cancel()
    likedTask = nil
    let uid = TiebaBackgroundSnapshot.shared.uid
    guard !uid.isEmpty else {
      likedForums = []
      return
    }
    if let snapshot = TiebaFollowedForums.currentSnapshot() {
      applyLikedForums(snapshot)
      return
    }
    likedTask = Task { @MainActor [weak self] in
      // 拉取失败保留现有高亮（首次失败时为空），不把网络错误伪装成「没有关注」。
      guard let forums = try? await TiebaFollowedForums.fetchAll() else { return }
      guard !Task.isCancelled, let self, TiebaBackgroundSnapshot.shared.uid == uid else { return }
      self.applyLikedForums(forums)
    }
  }

  private func applyLikedForums(_ forums: [TiebaForumInfo]) {
    let names = Set(forums.map(\.forumName).filter { !$0.isEmpty })
    guard names != likedForums else { return }
    likedForums = names
    if !items.isEmpty { publish(fresh: driver.pageKey.isEmpty, reveal: true) }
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
      let followed = likedForums.contains(forum.name)
      return .simple(TiebaTypedSimpleRow(
        variant: .user,
        a11y: "第 \(forum.rank) 名，\(forum.name)\(followed ? "，我关注" : "")，签到 \(self.formatted(forum.signCount)) 人，会员 \(self.formatted(forum.memberCount)) 人",
        title: "\(forum.rank). \(forum.name)",
        subtitle: "签到 \(self.formatted(forum.signCount)) 人 · 会员 \(self.formatted(forum.memberCount))",
        badge: followed ? "我关注" : "",
        avatarInitial: String(forum.name.prefix(1)),
        showsChevron: false,
        marginH: 0,
        marginV: 4,
        paddingH: 14,
        paddingV: 11,
        gap: 12,
        radius: TiebaDesignSystem.Radius.card,
        borderWidth: 0.5,
        avatarSize: 46,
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
    stateView.onButtonPress = { [weak self] _ in
      guard let self else { return }
      // 首次高亮拉取失败后重试时补拉关注吧，避免「我关注」徽标一直缺失。
      self.reload(resetHighlight: self.likedForums.isEmpty)
    }
    list.isHidden = true
  }

  private func formatted(_ value: Int) -> String {
    if value >= 10_000 { return String(format: "%.1f万", Double(value) / 10_000) }
    return "\(value)"
  }

  // MARK: - 事件

  private func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, _, _):
      guard items.indices.contains(index) else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.forum(name: items[index].name))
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
}

extension TiebaSignRankViewController: TiebaSquareReloadable, TiebaSquareThemeable {
  func squareThemeDidChange() {
    stateView.isDark = TiebaChromeTheme.current.dark
    applyChipSelection()
    noteLabel.textColor = TiebaAccessibleColors.metadata
    list.refreshVisibleRowsSurface()
    if !items.isEmpty { publish(fresh: driver.pageKey.isEmpty, reveal: true) }
  }
}
