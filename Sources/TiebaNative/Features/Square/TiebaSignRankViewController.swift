// 广场 · 签到排行：目录下划线筛选 + 周期分段 + 16 圆角概览卡 + 固定排名列连续榜单。
//
// 数据：TiebaSquareAPI.rankForums(forumName:type:page:)（sign/index HTML）。
// 该页是「贴吧排行榜」目录级榜单（以某个吧所属目录为单位统计），默认「游戏 / 本周」。
// 真实字段只有 rank / name / signCount / memberCount / signRate / hasBawu；没有用户维度
// 的「我的排名 / 当前经验」，因此概览卡三栏只呈现真实可计算项：
//   ① 「今日/昨日/本周/本月签到」= 榜首 signCount + 榜首吧名
//   ② 「关注吧最高排名」= 已加载榜单中我关注吧的最高排名（复用关注吧高亮状态）
//   ③ 「榜首签到率」= 榜首 signRate（缺失显示 —）
// 关注高亮：优先复用 TiebaFollowedForums.currentSnapshot()，没有快照时拉全量关注吧；
// 命中行铺浅品牌底 + 「我关注」标签。保留点击进吧/刷新/下拉刷新/加载更多/空错态/
// SWR 缓存/滚动位/账号切换/主题字号刷新。
import UIKit

final class TiebaSignRankViewController: UIViewController {
  private struct Catalog {
    let title: String
    /// sign/index 的 kw：任一属于目标目录的吧名（实测：游戏/娱乐/生活/百度/综合/贴吧）。
    let keyword: String
  }

  /// 周期分段最大宽度（iPad 居中，避免拉成整屏长条）。
  private static let typeControlMaxWidth: CGFloat = 420

  private static let catalogs: [Catalog] = [
    Catalog(title: "游戏", keyword: "游戏"),
    Catalog(title: "娱乐", keyword: "娱乐"),
    Catalog(title: "生活", keyword: "生活"),
    Catalog(title: "数码", keyword: "百度"),
    Catalog(title: "综合", keyword: "综合"),
    Catalog(title: "服务中心", keyword: "贴吧"),
  ]

  private static let catalogItems: [TiebaSquareTabBar.Item] = catalogs.map {
    TiebaSquareTabBar.Item(title: $0.title, accessibilityLabel: "目录：\($0.title)")
  }

  // MARK: - 视图

  private let catalogBar = TiebaSquareTabBar(
    items: TiebaSignRankViewController.catalogItems, barAccessibilityLabel: "榜单目录")
  private let typeControl = TiebaScaledSegmentedControl(
    scaledTitles: TiebaSquareAPI.RankType.allCases.map(\.title))
  private let noteLabel = UILabel()
  private let listHost = UIView()
  private let collectionView = UICollectionView(
    frame: .zero, collectionViewLayout: TiebaSignRankViewController.makeLayout())
  private let refreshControl = UIRefreshControl()
  private let skeletonView = TiebaSquareRankSkeletonView(frame: .zero)
  private let stateView = TiebaStateContentView()
  private let pill = TiebaPhotoBrowserPillView()
  private var styleRegistration: UITraitChangeRegistration?
  private var preferenceObservation: TiebaPreferenceObservation?
  private var sessionObserver: TiebaPreferenceObservation?
  private var lastBottomInset: CGFloat = -1

  // MARK: - 数据状态

  private var items: [TiebaSquareAPI.RankForum] = []
  private var likedForums: Set<String> = []
  /// 当前列表/高亮归属的 UID：切号或登出后清掉旧账号的关注高亮并重拉。
  private var loadedAccountUID: String?
  private var catalogIndex = 0
  private var type: TiebaSquareAPI.RankType = .weekly
  private var page = 1
  private var hasMore = false
  private var isLoading = false
  private var loaded = false
  private var requestSeq = 0
  private var loadTask: Task<Void, Never>?
  private var loadMoreTask: Task<Void, Never>?
  private var likedTask: Task<Void, Never>?
  private var pendingScrollToTop = false
  private var pendingRestoreOffset: CGFloat?
  private var pendingRestoreOffsetGuard: CGFloat?
  private var footerRetryNeedsReload = false
  private var footerState: TiebaSquareFooterCell.State?
  private var rankInitialLoading = false
  private var rankEmptyOrErrorState: TiebaState?
  private var contentPublished = false

  isolated deinit {
    loadTask?.cancel()
    loadMoreTask?.cancel()
    likedTask?.cancel()
    NotificationCenter.default.removeObserver(self)
  }

  // MARK: - 生命周期

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
    setupViews()
    applySegmentTypography()
    applyBottomInset()
    let sessionToken = NotificationCenter.default.addObserver(
      forName: TiebaSession.didChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.reloadIfAccountChanged() }
    }
    sessionObserver = TiebaPreferenceObservation(observer: sessionToken)
    styleRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (controller: TiebaSignRankViewController, _: UITraitCollection) in
      controller.handleTypographyChange()
    }
    preferenceObservation = TiebaPreferenceChange.observe(keys: [
      TiebaTypography.bodySizeKey,
      TiebaTypography.uiSizeKey,
      TiebaTypography.followsBodyKey,
    ]) { [weak self] in
      MainActor.assumeIsolated { self?.handleTypographyChange() }
    }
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
    if !collectionView.isHidden {
      applyPendingScroll(switching: pendingScrollToTop)
    }
  }

  // MARK: - 装配

  private static func makeLayout() -> UICollectionViewCompositionalLayout {
    let configuration = UICollectionViewCompositionalLayoutConfiguration()
    configuration.interSectionSpacing = 0
    return UICollectionViewCompositionalLayout(sectionProvider: { sectionIndex, environment in
      let width = environment.container.effectiveContentSize.width
      let columnInset = max((width - TiebaLayout.maxContentWidth) / 2, 0)
      let estimated: CGFloat
      switch sectionIndex {
      case 0: estimated = 112
      case 2: estimated = 60
      default: estimated = 72
      }
      let itemSize = NSCollectionLayoutSize(
        widthDimension: .fractionalWidth(1),
        heightDimension: .estimated(estimated)
      )
      let item = NSCollectionLayoutItem(layoutSize: itemSize)
      let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
      let section = NSCollectionLayoutSection(group: group)
      section.interGroupSpacing = 0
      section.contentInsets = NSDirectionalEdgeInsets(
        top: 0,
        leading: columnInset,
        bottom: sectionIndex == 0 ? TiebaDesignSystem.Space.ms : 0,
        trailing: columnInset
      )
      return section
    }, configuration: configuration)
  }

  private func setupViews() {
    catalogBar.onSelect = { [weak self] index in
      guard let self, index != self.catalogIndex else { return }
      TiebaSceneHaptics.fire("segment")
      self.selectCatalog(index: index)
    }
    view.addSubview(catalogBar)
    NSLayoutConstraint.activate([
      catalogBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      catalogBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      catalogBar.topAnchor.constraint(
        equalTo: view.safeAreaLayoutGuide.topAnchor, constant: TiebaDesignSystem.Space.xs),
    ])

    typeControl.selectedSegmentIndex =
      TiebaSquareAPI.RankType.allCases.firstIndex(of: type) ?? 0
    typeControl.addTarget(self, action: #selector(handleTypeChange), for: .valueChanged)
    typeControl.accessibilityLabel = "榜单周期"
    // 显式指定主卡表面作选中底色，避免 iOS 26 默认 Liquid Glass 多层材质（保留 F Token/G 改动）。
    typeControl.selectedSegmentTintColor = TiebaSquarePalette.surface
    view.addSubview(typeControl)
    TiebaSquareLayout.constrainColumn(
      typeControl, in: view, maxWidth: Self.typeControlMaxWidth)
    var extraConstraints: [NSLayoutConstraint] = [
      typeControl.topAnchor.constraint(
        equalTo: catalogBar.bottomAnchor, constant: TiebaDesignSystem.Space.s),
      typeControl.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ]

    noteLabel.translatesAutoresizingMaskIntoConstraints = false
    noteLabel.numberOfLines = 0
    noteLabel.lineBreakMode = .byWordWrapping
    noteLabel.text = "贴吧排行榜以目录为单位统计（选任一同目录吧名即可切换目录）"
    noteLabel.adjustsFontForContentSizeCategory = true
    noteLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    noteLabel.textColor = TiebaSquarePalette.metaText
    view.addSubview(noteLabel)
    TiebaSquareLayout.constrainColumn(noteLabel, in: view)
    extraConstraints += [
      noteLabel.topAnchor.constraint(
        equalTo: typeControl.bottomAnchor, constant: TiebaDesignSystem.Space.s),
    ]
    NSLayoutConstraint.activate(extraConstraints)

    listHost.translatesAutoresizingMaskIntoConstraints = false
    listHost.backgroundColor = .clear
    view.addSubview(listHost)
    NSLayoutConstraint.activate([
      listHost.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      listHost.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      listHost.topAnchor.constraint(
        equalTo: noteLabel.bottomAnchor, constant: TiebaDesignSystem.Space.s),
      listHost.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])

    skeletonView.isHidden = true
    stateView.skeletonVariant = nil
    stateView.isHidden = true
    stateView.tintColor = TiebaChromeTheme.current.tint
    stateView.onButtonPress = { [weak self] _ in
      guard let self else { return }
      self.reload(resetHighlight: self.likedForums.isEmpty)
    }

    collectionView.translatesAutoresizingMaskIntoConstraints = false
    collectionView.backgroundColor = .clear
    collectionView.contentInsetAdjustmentBehavior = .never
    collectionView.alwaysBounceVertical = true
    collectionView.decelerationRate = TiebaMotionSpec.Scroll.systemDecelerationRate
    collectionView.allowsSelection = false
    collectionView.dataSource = self
    collectionView.delegate = self
    collectionView.register(
      TiebaSignRankOverviewCell.self,
      forCellWithReuseIdentifier: TiebaSignRankOverviewCell.reuseIdentifier)
    collectionView.register(
      TiebaSignRankCell.self, forCellWithReuseIdentifier: TiebaSignRankCell.reuseIdentifier)
    collectionView.register(
      TiebaSquareFooterCell.self, forCellWithReuseIdentifier: TiebaSquareFooterCell.reuseIdentifier)
    refreshControl.addTarget(self, action: #selector(handleRefreshControl), for: .valueChanged)
    refreshControl.tintColor = TiebaSquarePalette.brandText
    collectionView.refreshControl = refreshControl

    pill.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(pill)

    for subview in [collectionView, skeletonView, stateView] as [UIView] {
      listHost.addSubview(subview)
    }
    NSLayoutConstraint.activate([
      collectionView.leadingAnchor.constraint(equalTo: listHost.leadingAnchor),
      collectionView.trailingAnchor.constraint(equalTo: listHost.trailingAnchor),
      collectionView.topAnchor.constraint(equalTo: listHost.topAnchor),
      collectionView.bottomAnchor.constraint(equalTo: listHost.bottomAnchor),
      skeletonView.leadingAnchor.constraint(equalTo: listHost.leadingAnchor),
      skeletonView.trailingAnchor.constraint(equalTo: listHost.trailingAnchor),
      skeletonView.topAnchor.constraint(equalTo: listHost.topAnchor),
      skeletonView.bottomAnchor.constraint(equalTo: listHost.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: listHost.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: listHost.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: listHost.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: listHost.bottomAnchor),

      pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      pill.bottomAnchor.constraint(
        equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
      pill.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.82),
      pill.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.floatingMaxWidth),
    ])
  }

  private func applyBottomInset() {
    let bottom = view.safeAreaInsets.bottom + TiebaDesignSystem.Space.l
    guard abs(bottom - lastBottomInset) > 0.5 else { return }
    lastBottomInset = bottom
    collectionView.contentInset.bottom = bottom
    collectionView.verticalScrollIndicatorInsets = UIEdgeInsets(
      top: 0, left: 0, bottom: bottom, right: 0)
  }

  // MARK: - 目录 / 周期

  private func selectCatalog(index: Int, force: Bool = false) {
    guard Self.catalogs.indices.contains(index) else { return }
    guard force || index != catalogIndex else { return }
    let switching = index != catalogIndex
    if switching { saveCurrentOffset() }
    catalogIndex = index
    catalogBar.setSelectedIndex(index, animated: !force)
    if switching {
      pendingScrollToTop = true
      pendingRestoreOffset = nil
      pendingRestoreOffsetGuard = nil
    }
    reload(resetHighlight: force || likedForums.isEmpty, switching: switching)
  }

  @objc private func handleTypeChange() {
    guard let next = TiebaSquareAPI.RankType(rawValue: typeControl.selectedSegmentIndex),
      next != type
    else { return }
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
      collectionView.contentOffset.y, for: cacheKey
    )
  }

  private func storeCache(for key: String) {
    TiebaSquareCaches.rank.store(
      .init(
        items: items,
        hasMore: hasMore,
        page: page,
        lastLoadedAt: Date(),
        offsetY: collectionView.contentOffset.y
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
    contentPublished = false
    rankInitialLoading = false
    rankEmptyOrErrorState = nil
    footerState = nil
    footerRetryNeedsReload = false
    pendingScrollToTop = true
    pendingRestoreOffset = nil
    pendingRestoreOffsetGuard = nil
    reload(resetHighlight: true, switching: true)
  }

  private func reload(resetHighlight: Bool = false, switching: Bool = false) {
    requestSeq += 1
    let seq = requestSeq
    loadTask?.cancel()
    loadMoreTask?.cancel()
    isLoading = true
    footerState = nil
    footerRetryNeedsReload = false
    let keyword = Self.catalogs[catalogIndex].keyword
    let targetCatalogTitle = Self.catalogs[catalogIndex].title
    let targetType = type
    let requestUID = TiebaSquareCaches.currentUID()
    loadedAccountUID = requestUID
    let key = TiebaSquareCaches.key(
      uid: requestUID, scope: "rank|\(keyword)|\(targetType.rawValue)")
    let cached = TiebaSquareCaches.rank.entry(for: key)
    if let cached, !cached.items.isEmpty {
      items = cached.items
      page = cached.page
      hasMore = cached.hasMore
      loaded = true
      rankInitialLoading = false
      rankEmptyOrErrorState = nil
      if !switching, !contentPublished, let offset = cached.offsetY, offset > 0 {
        pendingRestoreOffset = offset
        pendingRestoreOffsetGuard = nil
      }
      contentPublished = true
      renderRankPresentation()
      applyPendingScroll(switching: switching)
    } else if switching || items.isEmpty {
      items = []
      page = 1
      hasMore = false
      loaded = false
      contentPublished = false
      rankInitialLoading = true
      rankEmptyOrErrorState = nil
      pendingRestoreOffset = nil
      pendingRestoreOffsetGuard = nil
      if switching { pendingScrollToTop = true }
      renderRankPresentation()
    }
    if resetHighlight { loadLikedForums() }
    loadTask = Task { @MainActor [weak self] in
      defer {
        if let self, seq == self.requestSeq {
          self.isLoading = false
          self.refreshControl.endRefreshing()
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
        self.footerState = nil
        guard !result.items.isEmpty else {
          self.contentPublished = false
          self.showState(
            .empty(
              image: "trophy", text: "这个目录暂时没有榜单数据",
              secondary: "当前目录：\(targetCatalogTitle) · \(targetType.title)榜",
              retryTitle: "刷新")
          )
          return
        }
        self.storeCache(for: key)
        self.contentPublished = true
        self.rankInitialLoading = false
        self.rankEmptyOrErrorState = nil
        self.renderRankPresentation(preserveOffset: !switching && hadRows)
        self.applyPendingScroll(switching: switching)
      } catch {
        guard !Task.isCancelled, let self, seq == self.requestSeq,
          TiebaSquareCaches.currentUID() == requestUID
        else { return }
        if self.items.isEmpty {
          self.contentPublished = false
          self.showState(
            .error(
              message: TiebaErrorCopy.message(for: error),
              image: "exclamationmark.triangle"
            )
          )
        } else {
          // 已有缓存/旧内容：失败不打断阅读，只给可点重试页脚与提示。
          self.contentPublished = true
          self.renderRankPresentation(preserveOffset: true)
          self.applyPendingScroll(switching: switching)
          self.footerRetryNeedsReload = true
          self.footerState = .retry
          self.reloadFooterSection()
          self.showErrorPill(error)
        }
      }
    }
  }

  private func loadMore() {
    guard hasMore, !isLoading, !items.isEmpty else { return }
    isLoading = true
    footerState = .loading
    reloadFooterSection()
    let next = page + 1
    let keyword = Self.catalogs[catalogIndex].keyword
    let targetType = type
    let seq = requestSeq
    let requestUID = TiebaSquareCaches.currentUID()
    let requestKey = TiebaSquareCaches.key(
      uid: requestUID, scope: "rank|\(keyword)|\(targetType.rawValue)")
    loadMoreTask?.cancel()
    loadMoreTask = Task { @MainActor [weak self] in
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
        self.footerState = nil
        self.isLoading = false
        self.storeCache(for: requestKey)
        self.renderRankPresentation(preserveOffset: true)
      } catch {
        guard !Task.isCancelled, let self, seq == self.requestSeq,
          TiebaSquareCaches.currentUID() == requestUID
        else { return }
        self.isLoading = false
        self.footerRetryNeedsReload = false
        self.footerState = .retry
        self.reloadFooterSection()
        self.showErrorPill(error)
      }
    }
  }

  @objc private func handleRefreshControl() {
    reload()
  }

  private func handleFooterTap() {
    if footerState == .retry {
      if footerRetryNeedsReload { reload() } else { loadMore() }
    } else {
      loadMore()
    }
  }

  // MARK: - 关注高亮

  /// 「自己高亮」：优先复用关注吧内存快照，没有快照再全量拉取（未登录/失败静默，不阻断榜单）。
  private func loadLikedForums() {
    // 任何一次重算都作废旧拉取（含快照/登出早退路径），避免旧网络结果回写覆盖新状态。
    likedTask?.cancel()
    likedTask = nil
    let uid = TiebaBackgroundSnapshot.shared.uid
    guard !uid.isEmpty else {
      applyLikedForums([])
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
    refreshRankCells()
  }

  // MARK: - 呈现

  private var isUserInteracting: Bool {
    collectionView.isTracking || collectionView.isDragging || collectionView.isDecelerating
  }

  private func makeOverview() -> TiebaSignRankOverview {
    let top = items.min { $0.rank < $1.rank }
    let topName = top?.name ?? ""
    let topSignText = top.map { TiebaSquareFormat.count($0.signCount) } ?? "—"
    let topRateText = top?.signRate.map { TiebaSquareFormat.percent($0) } ?? "—"
    let bestFollowed = items
      .filter { likedForums.contains($0.name) }
      .min { $0.rank < $1.rank }
    let followedValue: String
    let followedCaption: String
    if let bestFollowed {
      followedValue = "第 \(bestFollowed.rank) 名"
      followedCaption = bestFollowed.name
    } else {
      followedValue = "—"
      followedCaption = likedForums.isEmpty ? "暂无关注吧" : "关注吧未上榜"
    }
    let metrics: [TiebaSignRankOverview.Metric] = [
      .init(
        title: "\(type.title)签到", value: topSignText,
        caption: topName.isEmpty ? "暂无榜单数据" : "榜首 · \(topName)"),
      .init(title: "关注吧最高排名", value: followedValue, caption: followedCaption),
      .init(
        title: "榜首签到率", value: topRateText,
        caption: topRateText == "—" ? "榜单未提供" : "签到人数 / 会员"),
    ]
    return TiebaSignRankOverview(metrics: metrics)
  }

  private func renderRankPresentation(preserveOffset: Bool = false) {
    if rankInitialLoading {
      skeletonView.isHidden = false
      collectionView.isHidden = true
      stateView.isHidden = true
      return
    }
    if items.isEmpty {
      skeletonView.isHidden = true
      collectionView.isHidden = true
      if let state = rankEmptyOrErrorState {
        stateView.state = state
        stateView.isDark = TiebaChromeTheme.current.dark
        stateView.isHidden = false
      } else {
        stateView.isHidden = true
      }
      return
    }
    skeletonView.isHidden = true
    stateView.isHidden = true
    collectionView.isHidden = false
    let offset = collectionView.contentOffset.y
    collectionView.reloadData()
    collectionView.layoutIfNeeded()
    if preserveOffset, offset > 0 {
      collectionView.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
    }
  }

  private func showState(_ state: TiebaState) {
    pendingRestoreOffset = nil
    pendingRestoreOffsetGuard = nil
    pendingScrollToTop = false
    rankInitialLoading = false
    rankEmptyOrErrorState = state
    stateView.state = state
    stateView.isDark = TiebaChromeTheme.current.dark
    renderRankPresentation()
  }

  private func applyPendingScroll(switching: Bool) {
    guard !collectionView.isHidden, collectionView.bounds.width > 0 else { return }
    collectionView.layoutIfNeeded()
    if switching, pendingScrollToTop {
      pendingScrollToTop = false
      if !isUserInteracting {
        collectionView.setContentOffset(CGPoint(x: 0, y: 0), animated: false)
      }
      return
    }
    guard let offset = pendingRestoreOffset else { return }
    pendingRestoreOffset = nil
    pendingRestoreOffsetGuard = nil
    if offset > 0, !isUserInteracting {
      collectionView.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
    }
  }

  private func reloadFooterSection() {
    guard contentPublished, !collectionView.isHidden else { return }
    collectionView.reloadSections(IndexSet(integer: 2))
  }

  private func configureRankCell(_ cell: TiebaSignRankCell, at index: Int) {
    guard items.indices.contains(index) else { return }
    let forum = items[index]
    let followed = likedForums.contains(forum.name)
    cell.configure(forum: forum, followed: followed)
    cell.onTap = { [weak self] in
      guard self != nil else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.forum(name: forum.name))
    }
  }

  private func refreshRankCells() {
    guard contentPublished, !collectionView.isHidden else { return }
    for indexPath in collectionView.indexPathsForVisibleItems {
      if indexPath.section == 0 {
        if let cell = collectionView.cellForItem(at: indexPath) as? TiebaSignRankOverviewCell {
          cell.configure(overview: makeOverview())
        }
      } else if indexPath.section == 1 {
        if let cell = collectionView.cellForItem(at: indexPath) as? TiebaSignRankCell {
          configureRankCell(cell, at: indexPath.item)
        }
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

  // MARK: - 主题 / 字号

  func squareThemeDidChange() {
    guard isViewLoaded else { return }
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
    typeControl.selectedSegmentTintColor = TiebaSquarePalette.surface
    noteLabel.textColor = TiebaSquarePalette.metaText
    catalogBar.applyTheme()
    skeletonView.refreshMetrics()
    refreshControl.tintColor = TiebaSquarePalette.brandText
    for cell in collectionView.visibleCells {
      if let themed = cell as? TiebaSquareCellTheming {
        themed.applySquareTheme()
      } else if let footer = cell as? TiebaSquareFooterCell {
        footer.applyTheme()
      }
    }
  }

  private func applySegmentTypography() {
    let font = TiebaScaledSegmentedControl.scaledTitleFont(
      size: TiebaDesignSystem.Typography.footnote, weight: .medium, textStyle: .footnote)
    typeControl.applyScaledTitleFont(font)
  }

  private func handleTypographyChange() {
    guard isViewLoaded else { return }
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    let offset = collectionView.contentOffset.y
    catalogBar.refreshFonts()
    noteLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    applySegmentTypography()
    skeletonView.refreshMetrics()
    view.setNeedsLayout()
    view.layoutIfNeeded()
    if !collectionView.isHidden {
      collectionView.reloadData()
      collectionView.layoutIfNeeded()
      let maxOffset = max(
        0,
        collectionView.contentSize.height - collectionView.bounds.height
          + collectionView.contentInset.bottom)
      collectionView.setContentOffset(
        CGPoint(x: 0, y: min(max(offset, 0), maxOffset)), animated: false)
    }
  }
}

// MARK: - 列表数据源 / 代理

extension TiebaSignRankViewController: UICollectionViewDataSource, UICollectionViewDelegate {
  func numberOfSections(in collectionView: UICollectionView) -> Int {
    3
  }

  func collectionView(
    _ collectionView: UICollectionView, numberOfItemsInSection section: Int
  ) -> Int {
    switch section {
    case 0: return items.isEmpty ? 0 : 1
    case 1: return items.count
    default: return footerState == nil ? 0 : 1
    }
  }

  func collectionView(
    _ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath
  ) -> UICollectionViewCell {
    switch indexPath.section {
    case 0:
      let cell = collectionView.dequeueReusableCell(
        withReuseIdentifier: TiebaSignRankOverviewCell.reuseIdentifier, for: indexPath)
      if let overviewCell = cell as? TiebaSignRankOverviewCell {
        overviewCell.configure(overview: makeOverview())
      }
      return cell
    case 1:
      let cell = collectionView.dequeueReusableCell(
        withReuseIdentifier: TiebaSignRankCell.reuseIdentifier, for: indexPath)
      if let rankCell = cell as? TiebaSignRankCell {
        configureRankCell(rankCell, at: indexPath.item)
      }
      return cell
    default:
      let cell = collectionView.dequeueReusableCell(
        withReuseIdentifier: TiebaSquareFooterCell.reuseIdentifier, for: indexPath)
      if let footer = cell as? TiebaSquareFooterCell {
        let state = footerState ?? .loading
        footer.configure(state: state, onRetry: { [weak self] in self?.handleFooterTap() })
      }
      return cell
    }
  }

  func collectionView(
    _ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell,
    forItemAt indexPath: IndexPath
  ) {
    guard indexPath.section == 1, !items.isEmpty else { return }
    if indexPath.item >= items.count - 4 {
      loadMore()
    }
  }
}

extension TiebaSignRankViewController: TiebaSquareReloadable, TiebaSquareThemeable {}
