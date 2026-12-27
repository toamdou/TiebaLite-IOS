// 吧成员：统一子页壳（上下文栏 + 16/700 内容列）下的成员 / 等级排行。
// - 保留组合布局 + diffable 数据源 + 分区类型 + 自撑高度缓存 + 状态机 + 分页。
// - 顶部自绘中性下划线分段（48pt，指示线 24×3，跟随 Reduce Motion）+ 摘要行
//   （真实人数/已加载数量 + 紧凑省略号 UIMenu：刷新 / 排行加载更多）。
// - 成员段 = 我的会员卡（中性）+ 中性分组头 + 连续成员行（48pt 头像、昵称、真实 Lv/头衔）；
//   排行段 = 连续排行行（小号等宽名次、44pt 头像、昵称、中性 Lv 标签、VIP 中性皇冠、真实经验）。
// - 模型没有简介/角色/关注字段，不造行内关注按钮或假数据；有 userId 的行整行进入主页。
import UIKit

final class TiebaForumMembersViewController: TiebaForumSubpageViewController {
  private enum Segment: Int {
    case members
    case rank
  }

  private enum LoadState: Equatable {
    case loading
    case empty
    case error(String)
    case unavailable(String)
    case content
  }

  private enum Section: Hashable {
    case myCard
    case group(Int)
    case rank
  }

  private enum Item: Hashable {
    case card
    case member(group: Int, index: Int)
    case rank(index: Int)
  }

  private static let headerKind = "members-header"
  private static let footerKind = "members-footer"
  /// 与旧实现同判据：排行驻留上限 200 条（超出丢最旧）。
  private static let maxRankItems = 200

  // 顶部固定区：分段 + 摘要行（真实数量 + 紧凑菜单）
  private let topChrome = UIView()
  private let topColumnGuide = UILayoutGuide()
  private let segmented = TiebaForumBoardsBarView()
  private let summaryRow = UIView()
  private let summaryLabel = UILabel()
  private let menuButton = TiebaForumHitTargetButton(type: .system)
  private let topHairline = TiebaForumHairlineView(tone: .separator)

  private let stateView = TiebaStateContentView()
  private let refreshControl = UIRefreshControl()
  private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
  private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
  private var sectionKinds: [Section] = []
  /// 页脚由数据源按需创建，状态变化（加载中/到底）要直接回写（diffable 不会
  /// 因 hasMore 变化重配已显示的 supplementary）。
  private weak var rankFooterView: RankFooterView?

  /// P2-11：上次应用的 section 形状；只有形状变化（段切换 / 会员卡出现 / 分组数变化）
  /// 才 invalidateLayout，数据刷新不再无条件重算整份 compositional layout。
  private var lastAppliedSectionKinds: [Section]?
  private var contentSizeRegistration: UITraitChangeRegistration?
  private var preferenceObservation: TiebaPreferenceObservation?
  private var lastLayoutWidth: CGFloat = 0
  private var loadMoreCheckScheduled = false
  private var groups: [TiebaForumAPI.TiebaForumMembers.Group] = []
  private var myInfo: TiebaForumAPI.TiebaForumMembers.MyInfo?
  private var membersState: LoadState = .loading
  private var loadingMembers = false

  private var rankItems: [TiebaForumAPI.TiebaForumRankUser] = []
  private var rankState: LoadState = .loading
  private var rankPage = 1
  private var rankHasMore = false
  private var rankPageFailed = false
  private var rankLoadedOnce = false
  private var loadingRank = false
  private var membersTask: Task<Void, Never>?
  private var rankTask: Task<Void, Never>?
  /// 账号切换：我的会员卡（isLike/等级）等账号相关状态必须清空重拉。
  private var observedSessionUid = ""
  private var membersSeq = 0
  private var rankSeq = 0

  isolated deinit {
    membersTask?.cancel()
    rankTask?.cancel()
    NotificationCenter.default.removeObserver(self)
  }

  init(name: String, forumId: String) {
    super.init(name: name, forumId: forumId, subpageDescription: "吧成员与等级排行")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    buildTopChrome()
    collectionView.translatesAutoresizingMaskIntoConstraints = false
    collectionView.backgroundColor = .clear
    collectionView.contentInsetAdjustmentBehavior = .never
    collectionView.alwaysBounceVertical = true
    collectionView.refreshControl = refreshControl
    collectionView.delegate = self
    refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
    registerCells()

    stateView.translatesAutoresizingMaskIntoConstraints = false
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.skeletonVariant = .row
    stateView.skeletonCount = 8
    stateView.skeletonInsets = UIEdgeInsets(
      top: TiebaDesignSystem.Space.ms, left: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.l, right: TiebaDesignSystem.Space.m)
    stateView.onButtonPress = { [weak self] id in
      guard id == "retry", let self else { return }
      if self.currentSegment == .rank {
        self.retryRank()
      } else {
        self.retryMembers()
      }
    }
    contentHost.addSubview(topChrome)
    contentHost.addSubview(collectionView)
    contentHost.addSubview(stateView)
    TiebaForumReadableColumn.constrain(collectionView, in: contentHost)
    TiebaForumReadableColumn.constrain(stateView, in: contentHost)
    NSLayoutConstraint.activate([
      topChrome.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
      topChrome.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
      topChrome.topAnchor.constraint(equalTo: contentHost.topAnchor),
      collectionView.topAnchor.constraint(equalTo: topChrome.bottomAnchor),
      collectionView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: collectionView.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: collectionView.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: topChrome.bottomAnchor),
      stateView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
    ])
    applyTheme()
    applyTopChromeTypography()

    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaForumMembersViewController, _: UITraitCollection) in
      controller.handleContentSizeChange()
    }

    makeDataSource()
    observedSessionUid = TiebaSession.activeUid
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleSessionDidChange(_:)),
      name: TiebaSession.didChangeNotification,
      object: nil
    )
    // 应用内界面字号（设置页滑杆）变化时同步刷新分段标题字体与可见内容。
    preferenceObservation = TiebaPreferenceChange.observe(keys: [
      TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey,
      TiebaTypography.followsBodyKey, TiebaTypography.legacyScaleKey,
    ]) { [weak self] in
      guard let self, self.isViewLoaded else { return }
      self.handleContentSizeChange()
    }
    updateSummaryChrome()
    loadMembers()
  }

  // MARK: - 顶部固定区

  private func buildTopChrome() {
    topChrome.backgroundColor = TiebaListAppearance.pageBackground
    topChrome.translatesAutoresizingMaskIntoConstraints = false
    topChrome.addLayoutGuide(topColumnGuide)

    segmented.setBoards(["成员", "等级排行"])
    segmented.onSelect = { [weak self] index in
      self?.handleSegmentSelect(index)
    }
    segmented.translatesAutoresizingMaskIntoConstraints = false
    segmented.accessibilityLabel = "吧成员分类"

    summaryRow.translatesAutoresizingMaskIntoConstraints = false
    summaryLabel.translatesAutoresizingMaskIntoConstraints = false
    summaryLabel.numberOfLines = 2
    summaryLabel.adjustsFontForContentSizeCategory = true
    summaryLabel.lineBreakMode = .byTruncatingTail
    summaryLabel.textColor = TiebaAccessibleColors.metadata
    summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    menuButton.translatesAutoresizingMaskIntoConstraints = false
    menuButton.showsMenuAsPrimaryAction = true
    menuButton.accessibilityLabel = "成员页操作"
    menuButton.accessibilityHint = "打开刷新等操作菜单"
    applyMenuButtonConfiguration()
    summaryRow.addSubview(summaryLabel)
    summaryRow.addSubview(menuButton)
    topHairline.translatesAutoresizingMaskIntoConstraints = false

    topChrome.addSubview(segmented)
    topChrome.addSubview(summaryRow)
    topChrome.addSubview(topHairline)

    let fill = topColumnGuide.widthAnchor.constraint(
      equalTo: topChrome.widthAnchor, constant: -TiebaDesignSystem.Space.m * 2)
    fill.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
      topColumnGuide.centerXAnchor.constraint(equalTo: topChrome.centerXAnchor),
      topColumnGuide.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - TiebaDesignSystem.Space.m * 2),
      topColumnGuide.leadingAnchor.constraint(
        greaterThanOrEqualTo: topChrome.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      topColumnGuide.topAnchor.constraint(equalTo: topChrome.topAnchor),
      topColumnGuide.bottomAnchor.constraint(equalTo: topChrome.bottomAnchor),
      fill,

      segmented.leadingAnchor.constraint(equalTo: topColumnGuide.leadingAnchor),
      segmented.trailingAnchor.constraint(equalTo: topColumnGuide.trailingAnchor),
      segmented.topAnchor.constraint(equalTo: topChrome.topAnchor, constant: TiebaDesignSystem.Space.xs),
      segmented.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),

      summaryRow.leadingAnchor.constraint(equalTo: topColumnGuide.leadingAnchor),
      summaryRow.trailingAnchor.constraint(equalTo: topColumnGuide.trailingAnchor),
      summaryRow.topAnchor.constraint(equalTo: segmented.bottomAnchor),
      summaryRow.bottomAnchor.constraint(equalTo: topChrome.bottomAnchor),
      summaryRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

      summaryLabel.leadingAnchor.constraint(equalTo: summaryRow.leadingAnchor),
      summaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: menuButton.leadingAnchor, constant: -TiebaDesignSystem.Space.xs),
      summaryLabel.topAnchor.constraint(equalTo: summaryRow.topAnchor, constant: TiebaDesignSystem.Space.xs),
      summaryLabel.bottomAnchor.constraint(equalTo: summaryRow.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
      summaryLabel.centerYAnchor.constraint(equalTo: summaryRow.centerYAnchor),

      menuButton.trailingAnchor.constraint(equalTo: summaryRow.trailingAnchor),
      menuButton.topAnchor.constraint(equalTo: summaryRow.topAnchor),
      menuButton.bottomAnchor.constraint(equalTo: summaryRow.bottomAnchor),
      menuButton.widthAnchor.constraint(equalToConstant: 44),

      topHairline.leadingAnchor.constraint(equalTo: topChrome.leadingAnchor),
      topHairline.trailingAnchor.constraint(equalTo: topChrome.trailingAnchor),
      topHairline.bottomAnchor.constraint(equalTo: topChrome.bottomAnchor),
    ])
  }

  private func applyMenuButtonConfiguration() {
    var config = UIButton.Configuration.plain()
    config.image = UIImage(
      systemName: "ellipsis",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
    config.contentInsets = .zero
    config.baseForegroundColor = TiebaAccessibleColors.metadata
    menuButton.configuration = config
  }

  private func applyTopChromeTypography() {
    segmented.refreshForContentSizeChange()
    summaryLabel.font = TiebaForumSubpageTone.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.footnote, weight: .regular))
    applyMenuButtonConfiguration()
  }

  private var currentSegment: Segment {
    Segment(rawValue: segmented.selectedIndex) ?? .members
  }

  private var displayedMemberCount: Int {
    groups.reduce(0) { total, group in
      total + (group.members.isEmpty ? group.num : group.members.count)
    }
  }

  /// 摘要行：诚实数量（成员用服务端分组人数口径；排行只报已加载数量）+ 真实操作菜单。
  private func updateSummaryChrome() {
    let rank = currentSegment == .rank
    let state = rank ? rankState : membersState
    let text: String
    switch state {
    case .content:
      text = rank ? "等级排行 · 已加载 \(rankItems.count) 人" : "成员 · \(displayedMemberCount) 人"
    case .loading:
      text = rank ? "等级排行 · 加载中" : "成员 · 加载中"
    case .empty:
      text = rank ? "等级排行 · 暂无数据" : "成员 · 暂无数据"
    case .error:
      text = rank ? "等级排行 · 加载失败" : "成员 · 加载失败"
    case .unavailable:
      text = rank ? "等级排行 · 无法加载" : "成员 · 无法加载"
    }
    summaryLabel.text = text
    let loading = rank ? loadingRank : loadingMembers
    var actions: [UIMenuElement] = [
      UIAction(
        title: "刷新",
        image: UIImage(systemName: "arrow.clockwise"),
        attributes: loading ? .disabled : []
      ) { [weak self] _ in
        guard let self else { return }
        TiebaSceneHaptics.fire("press")
        if self.currentSegment == .rank {
          self.rankLoadedOnce = true
          self.loadRank(page: 1, refresh: true)
        } else {
          self.loadMembers()
        }
      },
    ]
    if rank, rankHasMore {
      actions.append(
        UIAction(
          title: rankPageFailed ? "重试加载" : "加载更多",
          image: UIImage(systemName: "arrow.down.circle"),
          attributes: loading ? .disabled : []
        ) { [weak self] _ in
          guard let self else { return }
          TiebaSceneHaptics.fire("press")
          self.loadMore(manual: true)
        }
      )
    }
    menuButton.menu = UIMenu(children: actions)
  }

  // MARK: - 生命周期 / 主题 / 字号

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed else {
      return
    }
    membersTask?.cancel()
    membersTask = nil
    loadingMembers = false
    rankTask?.cancel()
    rankTask = nil
    loadingRank = false
    refreshControl.endRefreshing()
  }

  @objc private func handleSessionDidChange(_ notification: Notification) {
    guard isViewLoaded else { return }
    let uid = TiebaSession.activeUid
    guard uid != observedSessionUid else { return }
    observedSessionUid = uid
    membersSeq &+= 1
    rankSeq &+= 1
    membersTask?.cancel()
    membersTask = nil
    rankTask?.cancel()
    rankTask = nil
    loadingMembers = false
    loadingRank = false
    refreshControl.endRefreshing()
    groups = []
    myInfo = nil
    rankItems = []
    rankPage = 1
    rankHasMore = false
    rankPageFailed = false
    rankLoadedOnce = false
    membersState = .loading
    rankState = .loading
    render()
    loadMembers()
    if currentSegment == .rank {
      rankLoadedOnce = true
      loadRank(page: 1, refresh: true)
    }
  }

  private func applyTheme() {
    applyShellTheme()
    topChrome.backgroundColor = TiebaListAppearance.pageBackground
    collectionView.backgroundColor = .clear
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    stateView.isDark = TiebaChromeTheme.current.dark
    segmented.applyColors(chip: .clear, onChip: TiebaChromeTheme.current.unselectedControl,
                          accent: TiebaChromeTheme.current.tint)
    summaryLabel.textColor = TiebaAccessibleColors.metadata
    topHairline.applyTheme()
    applyMenuButtonConfiguration()
  }

  override func refreshMediaVisibility() {
    collectionView.reloadData()
  }

  override func screenThemeDidChange() {
    guard isViewLoaded else { return }
    applyTheme()
    render()
    // 主题变化就地重配可见 cell 的颜色，不整表 reload（避免头像重新请求）。
    refreshVisibleAppearances()
  }

  private func handleContentSizeChange() {
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    applyTopChromeTypography()
    // 就地刷新可见 cell/页眉字体并失效布局（离屏行滚入时 configure 会重取新字体），
    // 不整表 reload，避免触发头像重新请求。
    refreshVisibleAppearances()
    collectionView.collectionViewLayout.invalidateLayout()
  }

  /// 主题/字号变化：仅重配可见 cell 与页眉页脚，不重建列表、不重请求头像。
  private func refreshVisibleAppearances() {
    for cell in collectionView.visibleCells {
      switch cell {
      case let cell as MemberCardCell: cell.refreshAppearance()
      case let cell as MemberRowCell: cell.refreshAppearance()
      case let cell as RankRowCell: cell.refreshAppearance()
      default: break
      }
    }
    for view in collectionView.visibleSupplementaryViews(ofKind: Self.headerKind) {
      (view as? MemberGroupHeaderView)?.refreshAppearance()
    }
    for view in collectionView.visibleSupplementaryViews(ofKind: Self.footerKind) {
      (view as? RankFooterView)?.configure(hasMore: rankHasMore, loading: loadingRank, failed: rankPageFailed)
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let width = collectionView.bounds.width
    if width > 0, abs(width - lastLayoutWidth) > 0.5 {
      if lastLayoutWidth > 0 {
        // 旋转/分屏改宽后必须按新列宽重算列宽与行高。
        collectionView.collectionViewLayout.invalidateLayout()
      }
      lastLayoutWidth = width
    }
    updateBottomInsets()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    guard isViewLoaded else { return }
    updateBottomInsets()
  }

  /// 底部内容内白与滚动条内白同步：滚动条不扎进 Home Indicator 区域。
  private func updateBottomInsets() {
    let bottom = TiebaLayout.bottomContentInset(safeAreaBottom: view.safeAreaInsets.bottom)
    if abs(collectionView.contentInset.bottom - bottom) > 0.5 {
      collectionView.contentInset.bottom = bottom
    }
    if abs(collectionView.verticalScrollIndicatorInsets.bottom - bottom) > 0.5 {
      collectionView.verticalScrollIndicatorInsets.bottom = bottom
    }
  }

  private func registerCells() {
    collectionView.register(MemberCardCell.self, forCellWithReuseIdentifier: MemberCardCell.reuseIdentifier)
    collectionView.register(MemberRowCell.self, forCellWithReuseIdentifier: MemberRowCell.reuseIdentifier)
    collectionView.register(RankRowCell.self, forCellWithReuseIdentifier: RankRowCell.reuseIdentifier)
    collectionView.register(
      MemberGroupHeaderView.self,
      forSupplementaryViewOfKind: Self.headerKind,
      withReuseIdentifier: MemberGroupHeaderView.reuseIdentifier
    )
    collectionView.register(
      RankFooterView.self,
      forSupplementaryViewOfKind: Self.footerKind,
      withReuseIdentifier: RankFooterView.reuseIdentifier
    )
  }

  // MARK: - 数据

  /// 成员段：proto getMemberInfo 为主；proto 空/失败时落 web 兜底（解析产物无
  /// uid，点击不跳转）。全链路失败且没有任何「我的会员信息」时才报错（原判据）。
  private func loadMembers() {
    guard !loadingMembers else {
      refreshControl.endRefreshing()
      return
    }
    guard !forumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !forumId.isEmpty else {
      refreshControl.endRefreshing()
      if groups.isEmpty, myInfo == nil {
        membersState = .unavailable("缺少吧名或吧 ID，无法加载")
        render()
      }
      return
    }
    loadingMembers = true
    let wasRefreshing = refreshControl.isRefreshing
    let hadContent = !groups.isEmpty || myInfo != nil
    let previousGroups = groups
    let previousMyInfo = myInfo
    if groups.isEmpty { membersState = .loading }
    render()
    let knownId = forumId
    let forumName = self.forumName
    membersSeq &+= 1
    let seq = membersSeq
    membersTask?.cancel()
    membersTask = Task { @MainActor [weak self] in
      defer {
        if let self, seq == self.membersSeq {
          self.loadingMembers = false
          self.membersTask = nil
        }
      }
      var loaded: TiebaForumAPI.TiebaForumMembers?
      var primaryError: Error?
      var targetId = knownId
      if targetId.isEmpty {
        do {
          targetId = try await TiebaForumBoardAPI.resolveForumId(forumName: forumName)
        } catch {
          guard !Task.isCancelled else { return }
          primaryError = error
        }
      }
      if !targetId.isEmpty {
        do {
          loaded = try await TiebaForumAPI.members(forumId: targetId)
        } catch {
          guard !Task.isCancelled else { return }
          primaryError = error
        }
      } else if primaryError == nil {
        primaryError = TiebaForumAPIError.invalidResponse
      }
      guard let self, !Task.isCancelled, seq == self.membersSeq else { return }
      var didFail = false
      if let loaded {
        self.myInfo = loaded.myInfo
        self.groups = loaded.groups
      } else if !hadContent {
        self.myInfo = nil
        self.groups = []
      }
      if self.groups.isEmpty {
        do {
          let fallback = try await TiebaForumAPI.memberUsers(forumName: forumName)
          guard !Task.isCancelled, seq == self.membersSeq else { return }
          if !fallback.isEmpty {
            self.groups = [
              TiebaForumAPI.TiebaForumMembers.Group(
                type: "member", num: fallback.count, members: fallback
              )
            ]
            self.membersState = .content
          } else if hadContent, let error = primaryError {
            // 刷新失败且 fallback 也无数据：保留旧内容，不要把整页擦成空/错态。
            self.myInfo = previousMyInfo
            self.groups = previousGroups
            self.membersState = .content
            didFail = true
            TiebaStatusPill.shared.show(message: self.message(for: error), style: .error)
          } else if let error = primaryError {
            // 主接口失败且 web 兜底也无数据：首屏仍应按错误展示（可重试），
            // 不能把失败误报成「暂无成员信息」。
            didFail = true
            let message = self.message(for: error)
            self.membersState = TiebaErrorAvailability.isPermanent(error)
              ? .unavailable(message) : .error(message)
          } else {
            self.membersState = .empty
          }
        } catch {
          guard !Task.isCancelled, seq == self.membersSeq else { return }
          didFail = true
          if hadContent {
            self.myInfo = previousMyInfo
            self.groups = previousGroups
            self.membersState = .content
            TiebaStatusPill.shared.show(message: self.message(for: error), style: .error)
          } else {
            let message = self.message(for: error)
            self.membersState = TiebaErrorAvailability.isPermanent(error)
              ? .unavailable(message) : .error(message)
          }
        }
      } else {
        // 已有内容时刷新失败被保留：必须给出错误提示，不能静默当作成功。
        if hadContent, let error = primaryError {
          didFail = true
          TiebaStatusPill.shared.show(message: self.message(for: error), style: .error)
        }
        self.membersState = .content
      }
      self.loadingMembers = false
      self.render()
      if wasRefreshing {
        self.refreshControl.endRefreshing()
        // 下拉刷新失败不再响成功触觉（与吧规/吧务/吧详情页同口径）。
        if !didFail {
          TiebaSceneHaptics.fire("toggle")
          UIAccessibility.post(notification: .announcement, argument: "刷新完成")
        }
      }
    }
  }

  /// 等级排行：首次切到该段才加载；空页 = 到底（HTML 无 has_more 标记）。
  private func loadRank(page: Int, refresh: Bool = false) {
    guard !loadingRank else {
      refreshControl.endRefreshing()
      return
    }
    guard !forumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      refreshControl.endRefreshing()
      if rankItems.isEmpty {
        rankState = .unavailable("缺少吧名，无法加载排行")
        render()
      }
      return
    }
    loadingRank = true
    let wasRefreshing = refreshControl.isRefreshing
    var didFail = false
    if rankItems.isEmpty { rankState = .loading }
    render()
    let forumName = self.forumName
    rankSeq &+= 1
    let seq = rankSeq
    rankTask?.cancel()
    rankTask = Task { @MainActor [weak self] in
      defer {
        if let self, seq == self.rankSeq {
          self.loadingRank = false
          self.rankTask = nil
        }
      }
      do {
        let items = try await TiebaForumAPI.rankUsers(forumName: forumName, pn: page)
        guard let self, !Task.isCancelled, seq == self.rankSeq else { return }
        self.rankItems = refresh
          ? Array(items.prefix(Self.maxRankItems))
          : Array((self.rankItems + items).prefix(Self.maxRankItems))
        self.rankPage = page
        self.rankPageFailed = false
        self.rankHasMore = !items.isEmpty && self.rankItems.count < Self.maxRankItems
        self.rankState = self.rankItems.isEmpty ? .empty : .content
      } catch {
        guard let self, !Task.isCancelled, seq == self.rankSeq else { return }
        didFail = true
        if self.rankItems.isEmpty {
          self.rankState = .error(self.message(for: error))
        } else {
          if !refresh { self.rankPageFailed = true }
          TiebaStatusPill.shared.show(message: self.message(for: error), style: .error)
        }
      }
      guard let self, !Task.isCancelled, seq == self.rankSeq else { return }
      self.loadingRank = false
      self.render()
      if wasRefreshing {
        self.refreshControl.endRefreshing()
        if !didFail {
          TiebaSceneHaptics.fire("toggle")
          UIAccessibility.post(notification: .announcement, argument: "刷新完成")
        }
      } else if !didFail {
        // 失败后 contentHeight 短于一屏时立即再自动翻页会形成死循环；留给用户点“加载更多”。
        self.loadMoreIfNeeded()
      }
    }
  }

  private func loadMore(manual: Bool = false) {
    guard currentSegment == .rank, manual || !rankPageFailed else { return }
    guard rankHasMore, !loadingRank, rankItems.count < Self.maxRankItems else { return }
    loadRank(page: rankPage + 1)
  }

  /// 首屏不满一屏时 footer 会一直可见，willDisplay 不再重发——补一次。
  /// P2-11：不在数据回调里同步 layoutIfNeeded，推迟到下一轮 runloop 用布局算出的
  /// contentSize 判断（同轮多次 render 合并成一次检查）。
  private func loadMoreIfNeeded() {
    guard currentSegment == .rank, rankHasMore, !loadingRank else { return }
    guard !loadMoreCheckScheduled else { return }
    loadMoreCheckScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.loadMoreCheckScheduled = false
      guard self.currentSegment == .rank,
            self.rankHasMore, !self.loadingRank else { return }
      let layoutHeight = self.collectionView.collectionViewLayout.collectionViewContentSize.height
      let contentHeight = layoutHeight > 0 ? layoutHeight : self.collectionView.contentSize.height
      guard contentHeight > 0, contentHeight <= self.collectionView.bounds.height + 1 else { return }
      self.loadMore()
    }
  }

  @objc private func handleRefresh() {
    if currentSegment == .rank {
      rankLoadedOnce = true
      loadRank(page: 1, refresh: true)
    } else {
      loadMembers()
    }
  }

  private func handleSegmentSelect(_ index: Int) {
    guard let segment = Segment(rawValue: index) else { return }
    // 段切换是另一份内容：不归位会把上一段的深滚动偏移带进来（先见排行底部/中段）。
    collectionView.setContentOffset(
      CGPoint(x: 0, y: -collectionView.adjustedContentInset.top),
      animated: false
    )
    if segment == .rank, !rankLoadedOnce {
      rankLoadedOnce = true
      loadRank(page: 1, refresh: true)
      return
    }
    render()
  }

  // MARK: - 渲染

  private func render() {
    let rank = currentSegment == .rank
    switch rank ? rankState : membersState {
    case .content:
      stateView.isHidden = true
      collectionView.isHidden = false
    case .loading:
      // 首屏加载：统一走 TiebaStateContentView 的 row 骨架，避免空白/跳动。
      collectionView.isHidden = true
      showState(.loading)
    case .empty:
      collectionView.isHidden = true
      showState(rank ? .emptyRank : .emptyMembers)
    case .error(let message):
      collectionView.isHidden = true
      showState(.error(message, rank: rank))
    case .unavailable(let message):
      collectionView.isHidden = true
      showState(.unavailable(message))
    }
    applySnapshot()
    updateSummaryChrome()
  }

  private enum StateKind {
    case loading
    case emptyMembers
    case emptyRank
    case error(String, rank: Bool)
    case unavailable(String)
  }

  private func showState(_ kind: StateKind) {
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.isHidden = false
    switch kind {
    case .loading:
      stateView.state = .loading
    case .emptyMembers:
      stateView.state = .empty(
        image: "person.3",
        text: "暂无成员信息",
        secondary: "这个吧还没有公开成员数据",
        retryTitle: "重试"
      )
    case .emptyRank:
      // 空态下列表被状态视图盖住，下拉刷新够不到——补一个重试入口。
      stateView.state = .empty(
        image: "trophy",
        text: "暂无排行数据",
        secondary: "等级排行解析失败，或该吧暂无公开排行",
        retryTitle: "重试"
      )
    case .error(let message, _):
      stateView.state = .error(message: message)
    case .unavailable(let message):
      stateView.state = .custom(
        image: "exclamationmark.triangle",
        text: "无法打开",
        secondary: message,
        buttons: []
      )
    }
  }

  /// 状态视图按钮已统一发 press 触觉，这里不重复补发。
  private func retryMembers() {
    loadMembers()
  }

  private func retryRank() {
    loadRank(page: 1, refresh: true)
  }

  private func applySnapshot() {
    var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
    var kinds: [Section] = []
    if currentSegment == .rank {
      snapshot.appendSections([.rank])
      kinds.append(.rank)
      snapshot.appendItems((0..<rankItems.count).map { Item.rank(index: $0) }, toSection: .rank)
    } else {
      if let myInfo, myInfo.isLike, myInfo.userLevel > 0 {
        snapshot.appendSections([.myCard])
        kinds.append(.myCard)
        snapshot.appendItems([.card], toSection: .myCard)
      }
      for (index, group) in groups.enumerated() {
        let section = Section.group(index)
        snapshot.appendSections([section])
        kinds.append(section)
        snapshot.appendItems(group.members.indices.map { Item.member(group: index, index: $0) }, toSection: section)
      }
    }
    let kindsChanged = lastAppliedSectionKinds != kinds
    lastAppliedSectionKinds = kinds
    sectionKinds = kinds
    // 标识符只有位置，刷新后同位置的姓名、角色和经验也可能改变。
    if !kindsChanged, currentSegment == .members || (!loadingRank && rankPage == 1) {
      let visible = collectionView.indexPathsForVisibleItems.compactMap { dataSource.itemIdentifier(for: $0) }
      snapshot.reconfigureItems(visible.filter { snapshot.indexOfItem($0) != nil })
    }
    dataSource.apply(snapshot, animatingDifferences: false)
    rankFooterView?.configure(hasMore: rankHasMore, loading: loadingRank, failed: rankPageFailed)
    // P2-11：段切换/分组结构变化才失效布局；同形状数据刷新交给 diffable 增量更新，
    // 不再每次 applySnapshot 都让所有自撑 cell 重测高度。
    if kindsChanged {
      collectionView.collectionViewLayout.invalidateLayout()
    }
  }

  private func makeDataSource() {
    dataSource = UICollectionViewDiffableDataSource<Section, Item>(
      collectionView: collectionView
    ) { [weak self] collectionView, indexPath, item in
      guard let self else { return nil }
      switch item {
      case .card:
        let cell = collectionView.dequeueReusableCell(
          withReuseIdentifier: MemberCardCell.reuseIdentifier,
          for: indexPath
        ) as? MemberCardCell
        cell?.configure(info: self.myInfo, forumName: self.forumName)
        return cell
      case .member(let group, let index):
        // apply 是异步落地的：数据可能在上一份快照应用前又变了，越界即跳过。
        guard group < self.groups.count, index < self.groups[group].members.count else { return nil }
        let cell = collectionView.dequeueReusableCell(
          withReuseIdentifier: MemberRowCell.reuseIdentifier,
          for: indexPath
        ) as? MemberRowCell
        let source = self.groups[group]
        cell?.configure(member: source.members[index], groupTitle: Self.groupTitle(source.type))
        return cell
      case .rank(let index):
        guard index < self.rankItems.count else { return nil }
        let cell = collectionView.dequeueReusableCell(
          withReuseIdentifier: RankRowCell.reuseIdentifier,
          for: indexPath
        ) as? RankRowCell
        cell?.configure(user: self.rankItems[index], rank: index + 1)
        return cell
      }
    }
    dataSource.supplementaryViewProvider = { [weak self] collectionView, kind, indexPath in
      guard let self else { return nil }
      switch kind {
      case Self.headerKind:
        let groupIndex = indexPath.section - self.groupSectionOffset
        guard groupIndex >= 0, groupIndex < self.groups.count else { return nil }
        let view = collectionView.dequeueReusableSupplementaryView(
          ofKind: kind,
          withReuseIdentifier: MemberGroupHeaderView.reuseIdentifier,
          for: indexPath
        ) as? MemberGroupHeaderView
        let group = self.groups[groupIndex]
        // 计数以实际渲染出的成员数为准，避免服务端只回预览条目时「24人」只画 2 人。
        let count = group.members.isEmpty ? group.num : group.members.count
        view?.configure(title: Self.groupTitle(group.type), count: count)
        return view
      case Self.footerKind:
        let view = collectionView.dequeueReusableSupplementaryView(
          ofKind: kind,
          withReuseIdentifier: RankFooterView.reuseIdentifier,
          for: indexPath
        ) as? RankFooterView
        view?.onLoadMore = { [weak self] in self?.loadMore(manual: true) }
        view?.configure(hasMore: self.rankHasMore, loading: self.loadingRank, failed: self.rankPageFailed)
        self.rankFooterView = view
        return view
      default:
        return nil
      }
    }
  }

  /// 成员段前面可能有一个会员卡 section（分组区号要减去它）。
  private var groupSectionOffset: Int {
    myInfo?.isLike == true && (myInfo?.userLevel ?? 0) > 0 ? 1 : 0
  }

  private static func groupTitle(_ type: String) -> String {
    TiebaForumAPI.memberGroupTitle(type)
  }

  private func message(for error: Error) -> String {
    TiebaErrorCopy.message(for: error)
  }

  // MARK: - 布局

  private func makeLayout() -> UICollectionViewCompositionalLayout {
    UICollectionViewCompositionalLayout { [weak self] index, _ in
      guard let self, index < self.sectionKinds.count else { return Self.placeholderSection() }
      switch self.sectionKinds[index] {
      case .myCard:
        return Self.cardSection()
      case .group:
        return Self.memberListSection()
      case .rank:
        return Self.rankSection()
      }
    }
  }

  private static func placeholderSection() -> NSCollectionLayoutSection {
    let item = NSCollectionLayoutItem(
      layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(1))
    )
    return NSCollectionLayoutSection(
      group: NSCollectionLayoutGroup.horizontal(
        layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(1)),
        subitems: [item]
      )
    )
  }

  private static func cardSection() -> NSCollectionLayoutSection {
    let item = NSCollectionLayoutItem(
      layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(96))
    )
    let section = NSCollectionLayoutSection(
      group: NSCollectionLayoutGroup.horizontal(
        layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(96)),
        subitems: [item]
      )
    )
    section.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.s, leading: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.s, trailing: TiebaDesignSystem.Space.m)
    return section
  }

  /// 成员分组段：中性分组头 + 连续成员行（无卡面、无网格）。
  private static func memberListSection() -> NSCollectionLayoutSection {
    let item = NSCollectionLayoutItem(
      layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(72))
    )
    let group = NSCollectionLayoutGroup.horizontal(
      layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(72)),
      subitems: [item]
    )
    let section = NSCollectionLayoutSection(group: group)
    section.interGroupSpacing = 0
    section.contentInsets = NSDirectionalEdgeInsets(
      top: 0, leading: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.xs, trailing: TiebaDesignSystem.Space.m)
    section.boundarySupplementaryItems = [
      NSCollectionLayoutBoundarySupplementaryItem(
        layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(44)),
        elementKind: headerKind,
        alignment: .top
      )
    ]
    return section
  }

  private static func rankSection() -> NSCollectionLayoutSection {
    let item = NSCollectionLayoutItem(
      layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(64))
    )
    let group = NSCollectionLayoutGroup.horizontal(
      layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(64)),
      subitems: [item]
    )
    let section = NSCollectionLayoutSection(group: group)
    section.interGroupSpacing = 0
    section.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.xs, leading: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.s, trailing: TiebaDesignSystem.Space.m)
    section.boundarySupplementaryItems = [
      NSCollectionLayoutBoundarySupplementaryItem(
        layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(44)),
        elementKind: footerKind,
        alignment: .bottom
      )
    ]
    return section
  }
}

// MARK: - 数据源 / 代理

extension TiebaForumMembersViewController: UICollectionViewDelegate {
  func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    collectionView.deselectItem(at: indexPath, animated: false)
    guard case .member(let group, let index)? = dataSource.itemIdentifier(for: indexPath),
      group < groups.count, index < groups[group].members.count
    else { return }
    let member = groups[group].members[index]
    guard !member.userId.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.user(uid: member.userId))
  }

  func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
    guard case .member(let group, let index)? = dataSource.itemIdentifier(for: indexPath),
      group < groups.count, index < groups[group].members.count
    else { return false }
    return !groups[group].members[index].userId.isEmpty
  }

  func collectionView(
    _ collectionView: UICollectionView,
    willDisplay cell: UICollectionViewCell,
    forItemAt indexPath: IndexPath
  ) {
    if case .rank(let index)? = dataSource.itemIdentifier(for: indexPath), index == rankItems.count - 1 {
      loadMore()
    }
  }

  func collectionView(
    _ collectionView: UICollectionView,
    willDisplaySupplementaryView view: UICollectionReusableView,
    forElementKind elementKind: String,
    at indexPath: IndexPath
  ) {
    if elementKind == Self.footerKind { loadMore() }
  }
}

// MARK: - 高度缓存

/// P2-11：成员页自撑 cell 高度缓存（宽度 + 动态字体档 + 字号世代 + 内容指纹）。
/// 组合布局 `.estimated` 在每次 invalidate/更新时都会问 preferredLayoutAttributesFitting，
/// 缓存后同宽同内容直接命中，不重复跑 systemLayoutSizeFitting。
private enum MemberCellHeightCache {
  static let values = TiebaMutex<[String: CGFloat]>([:])
}

private extension UICollectionViewCell {
  func memberCachedHeight(
    prefix: String,
    width: CGFloat,
    fingerprint: String
  ) -> CGFloat {
    let key = "\(prefix)|\(Int(width.rounded()))|\(traitCollection.preferredContentSizeCategory.rawValue)|\(TiebaTypography.generation)|\(fingerprint)"
    if let cached = MemberCellHeightCache.values.withLock({ $0[key] }) { return cached }
    let size = contentView.systemLayoutSizeFitting(
      CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    )
    let height = ceil(size.height)
    MemberCellHeightCache.values.withLock { cache in
      if cache.count > 200 { cache.removeAll(keepingCapacity: true) }
      cache[key] = height
    }
    return height
  }
}

// MARK: - 我的会员卡（中性）

/// 「我的会员卡」：中性 Lv 标签 + 我在吧名 + 等级/经验进度（不用品牌铺色/橙色星标）。
final class MemberCardCell: UICollectionViewCell {
  static let reuseIdentifier = "members-card"

  private let card = TiebaForumCardView()
  private let topRow = UIStackView()
  private let badge = TiebaForumTagView()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let progress = UIProgressView(progressViewStyle: .default)
  private var heightFingerprint = ""

  override init(frame: CGRect) {
    super.init(frame: frame)
    card.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(card)

    badge.setContentHuggingPriority(.required, for: .horizontal)
    badge.setContentCompressionResistancePriority(.required, for: .horizontal)

    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = TiebaAccessibleColors.metadata
    subtitleLabel.numberOfLines = 0
    subtitleLabel.lineBreakMode = .byWordWrapping

    let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
    textStack.axis = .vertical
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
    topRow.addArrangedSubview(badge)
    topRow.addArrangedSubview(textStack)
    topRow.axis = .horizontal
    topRow.alignment = .center
    topRow.spacing = TiebaDesignSystem.Space.ms

    progress.trackTintColor = UIColor.separator.withAlphaComponent(0.24)
    progress.translatesAutoresizingMaskIntoConstraints = false

    let stack = UIStackView(arrangedSubviews: [topRow, progress])
    stack.axis = .vertical
    stack.spacing = TiebaDesignSystem.Space.ms
    stack.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(stack)
    let progressHeight = progress.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Space.xs)
    progressHeight.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      card.topAnchor.constraint(equalTo: contentView.topAnchor),
      card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      stack.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),
      stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
      progressHeight,
    ])
    isAccessibilityElement = true
    refreshAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func applyFonts() {
    badge.setFont(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.caption, weight: .medium))
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .semibold)
    subtitleLabel.font = TiebaForumSubpageTone.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.footnote, weight: .regular))
  }

  private func applyTheme() {
    card.applyTheme()
    badge.kind = .level
    badge.applyTheme()
    titleLabel.textColor = .label
    subtitleLabel.textColor = TiebaAccessibleColors.metadata
    progress.progressTintColor = TiebaChromeTheme.current.tint
    progress.trackTintColor = UIColor.separator.withAlphaComponent(0.24)
  }

  func refreshAppearance() {
    applyFonts()
    applyTheme()
  }

  override func preferredLayoutAttributesFitting(
    _ layoutAttributes: UICollectionViewLayoutAttributes
  ) -> UICollectionViewLayoutAttributes {
    let width = layoutAttributes.size.width
    guard width > 0 else { return super.preferredLayoutAttributesFitting(layoutAttributes) }
    let stacked = traitCollection.preferredContentSizeCategory.isAccessibilityCategory || width < 300
    topRow.axis = stacked ? .vertical : .horizontal
    topRow.alignment = stacked ? .leading : .center
    let height = memberCachedHeight(prefix: "card", width: width, fingerprint: heightFingerprint)
    layoutAttributes.size = CGSize(width: width, height: height)
    return layoutAttributes
  }

  func configure(info: TiebaForumAPI.TiebaForumMembers.MyInfo?, forumName: String) {
    guard let info else { return }
    heightFingerprint = "\(info.userLevel)|\(info.levelName)|\(info.curScore)|\(info.levelupScore)|\(forumName)"
    refreshAppearance()
    badge.text = info.userLevel > 0 ? "Lv.\(info.userLevel)" : nil
    let forumLabel = forumName.isEmpty ? "本吧" : "\(forumName)吧"
    titleLabel.text = "我在\(forumLabel)"
    let showsProgress = info.levelupScore > 0 && info.curScore >= 0 && info.curScore <= info.levelupScore
    let parts = [info.levelName, showsProgress ? "\(info.curScore)/\(info.levelupScore)" : ""]
      .filter { !$0.isEmpty }
    subtitleLabel.text = parts.joined(separator: " · ")
    subtitleLabel.isHidden = parts.isEmpty
    progress.isHidden = !showsProgress
    progress.setProgress(showsProgress ? Float(info.curScore) / Float(info.levelupScore) : 0, animated: false)
    isAccessibilityElement = true
    accessibilityLabel = "我在\(forumLabel)"
    var valueParts: [String] = [badge.text].compactMap { $0 }
    if !info.levelName.isEmpty { valueParts.append(info.levelName) }
    if showsProgress {
      valueParts.append("\(info.curScore)/\(info.levelupScore)")
    }
    accessibilityValue = valueParts.joined(separator: "，")
    accessibilityTraits = .staticText
  }
}

// MARK: - 成员行（连续列表）

/// 成员行：48pt 头像 + 昵称 + 真实 Lv/头衔字段（模型无简介/角色/关注）；
/// 整行由列表选中进入主页（仅 userId 非空时可点），底部 1px 发丝线内缩到头像右缘。
final class MemberRowCell: UICollectionViewCell {
  static let reuseIdentifier = "members-row"

  private static let avatarSize: CGFloat = 48
  private let avatar = TiebaForumAvatarView(size: MemberRowCell.avatarSize)
  private let nameLabel = UILabel()
  private let levelTag = TiebaForumTagView()
  private let levelNameLabel = UILabel()
  private let metaRow = UIStackView()
  private let textStack = UIStackView()
  private let rowStack = UIStackView()
  private let separator = TiebaForumHairlineView(tone: .separator)
  private var heightFingerprint = ""

  override init(frame: CGRect) {
    super.init(frame: frame)
    contentView.backgroundColor = .clear
    avatar.accessibilityElementsHidden = true
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.numberOfLines = 0
    nameLabel.lineBreakMode = .byWordWrapping
    levelTag.setContentHuggingPriority(.required, for: .horizontal)
    levelTag.setContentCompressionResistancePriority(.required, for: .horizontal)
    levelNameLabel.adjustsFontForContentSizeCategory = true
    levelNameLabel.textColor = TiebaAccessibleColors.metadata
    levelNameLabel.numberOfLines = 0
    levelNameLabel.lineBreakMode = .byWordWrapping
    metaRow.axis = .horizontal
    metaRow.alignment = .center
    metaRow.spacing = TiebaDesignSystem.Space.s
    metaRow.addArrangedSubview(levelTag)
    metaRow.addArrangedSubview(levelNameLabel)
    metaRow.accessibilityElementsHidden = true
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xs
    textStack.addArrangedSubview(nameLabel)
    textStack.addArrangedSubview(metaRow)
    textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
    rowStack.axis = .horizontal
    rowStack.alignment = .center
    rowStack.spacing = TiebaDesignSystem.Space.ms
    rowStack.addArrangedSubview(avatar)
    rowStack.addArrangedSubview(textStack)
    rowStack.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(rowStack)
    separator.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(separator)
    NSLayoutConstraint.activate([
      rowStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      rowStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      rowStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.ms),
      rowStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 72),
      separator.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 60),
      separator.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      separator.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
    ])
    refreshAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      contentView.backgroundColor = isHighlighted
        ? UIColor.label.withAlphaComponent(0.055)
        : .clear
    }
  }

  func refreshAppearance() {
    nameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .semibold)
    levelTag.setFont(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.caption, weight: .medium))
    levelTag.applyTheme()
    levelNameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    // 主题变化只重配颜色/字体；cell 当前高亮留给列表选中态。
    if !isHighlighted { contentView.backgroundColor = .clear }
    nameLabel.textColor = .label
    levelNameLabel.textColor = TiebaAccessibleColors.metadata
    separator.applyTheme()
  }

  override func preferredLayoutAttributesFitting(
    _ layoutAttributes: UICollectionViewLayoutAttributes
  ) -> UICollectionViewLayoutAttributes {
    let width = layoutAttributes.size.width
    guard width > 0 else { return super.preferredLayoutAttributesFitting(layoutAttributes) }
    let stacked = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      || (!levelTag.isHidden && !levelNameLabel.isHidden && width < 340)
    metaRow.axis = stacked ? .vertical : .horizontal
    metaRow.alignment = stacked ? .leading : .center
    let height = memberCachedHeight(prefix: "memberRow", width: width, fingerprint: heightFingerprint)
    layoutAttributes.size = CGSize(width: width, height: height)
    return layoutAttributes
  }

  func configure(member: TiebaForumAPI.TiebaForumMembers.Member, groupTitle: String) {
    let displayName = member.displayName
    heightFingerprint = "\(displayName)|\(member.userLevel)|\(member.levelName)|\(groupTitle)"
    // proto portrait 是裸 id（非 http）：走全仓归一化口径（对完整 URL 幂等）。
    let avatarURL = TiebaSimpleRowParser.avatarURL(member.portrait)?.absoluteString ?? ""
    avatar.configure(url: TiebaForumHeaderMetrics.allowsAvatar ? avatarURL : "", initial: displayName)
    nameLabel.text = displayName
    let hasLevel = member.userLevel > 0
    let trimmedLevelName = member.levelName.trimmingCharacters(in: .whitespacesAndNewlines)
    let levelText = hasLevel ? "Lv.\(member.userLevel)" : ""
    let management = groupTitle == "吧务管理团队" || groupTitle.contains("吧主")
    let tag = management ? (groupTitle == "吧务管理团队" ? "吧务" : groupTitle) : levelText
    let showsTag = !tag.isEmpty
    let details = [management ? levelText : "", trimmedLevelName == levelText ? "" : trimmedLevelName]
      .filter { !$0.isEmpty && $0 != tag }.joined(separator: " · ")
    let showsName = !details.isEmpty
    levelTag.kind = management ? .role : .level
    levelTag.text = showsTag ? tag : nil
    levelTag.isHidden = !showsTag
    levelNameLabel.text = details
    levelNameLabel.isHidden = !showsName
    metaRow.isHidden = !showsTag && !showsName
    refreshAppearance()
    isAccessibilityElement = true
    accessibilityLabel = displayName
    let spokenLevel = [tag, details]
      .filter { !$0.isEmpty }
      .joined(separator: "，")
    accessibilityValue = spokenLevel.isEmpty ? nil : spokenLevel
    accessibilityTraits = member.userId.isEmpty ? .staticText : .button
    accessibilityHint = member.userId.isEmpty ? nil : "打开个人主页"
  }
}

// MARK: - 排行行（连续列表）

/// 等级排行行：小号等宽名次 + 44pt 头像 + 昵称 + 中性 Lv 标签 + VIP 中性皇冠 + 真实经验。
final class RankRowCell: UICollectionViewCell {
  static let reuseIdentifier = "members-rank"

  private static let avatarSize: CGFloat = 44
  private let rankLabel = UILabel()
  private let details = UIStackView()
  private let avatar = TiebaForumAvatarView(size: RankRowCell.avatarSize)
  private let nameLabel = UILabel()
  private let crownView = UIImageView()
  private let subtitleLabel = UILabel()
  private let levelTag = TiebaForumTagView()
  private let rowStack = UIStackView()
  private let separator = TiebaForumHairlineView(tone: .separator)
  private var heightFingerprint = ""

  override init(frame: CGRect) {
    super.init(frame: frame)
    contentView.backgroundColor = .clear
    rankLabel.adjustsFontForContentSizeCategory = true
    rankLabel.textAlignment = .right
    rankLabel.textColor = TiebaAccessibleColors.metadata
    rankLabel.setContentHuggingPriority(.required, for: .horizontal)
    rankLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    avatar.accessibilityElementsHidden = true

    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.numberOfLines = 0
    nameLabel.lineBreakMode = .byWordWrapping
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = TiebaAccessibleColors.metadata
    subtitleLabel.numberOfLines = 0
    subtitleLabel.lineBreakMode = .byWordWrapping

    crownView.image = UIImage(
      systemName: "crown.fill",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .medium))
    crownView.contentMode = .scaleAspectFit
    crownView.tintColor = TiebaAccessibleColors.metadata
    crownView.setContentHuggingPriority(.required, for: .horizontal)
    crownView.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    crownView.accessibilityElementsHidden = true

    levelTag.setContentHuggingPriority(.required, for: .horizontal)
    levelTag.setContentCompressionResistancePriority(.required, for: .horizontal)

    let nameRow = UIStackView(arrangedSubviews: [nameLabel, crownView])
    nameRow.axis = .horizontal
    nameRow.alignment = .center
    nameRow.spacing = TiebaDesignSystem.Space.xs
    let textStack = UIStackView(arrangedSubviews: [nameRow, subtitleLabel])
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)

    rowStack.axis = .horizontal
    rowStack.alignment = .center
    rowStack.spacing = TiebaDesignSystem.Space.ms
    rowStack.addArrangedSubview(rankLabel)
    rowStack.addArrangedSubview(avatar)
    details.addArrangedSubview(textStack)
    details.addArrangedSubview(levelTag)
    details.spacing = TiebaDesignSystem.Space.s
    details.alignment = .center
    rowStack.addArrangedSubview(details)
    rowStack.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(rowStack)
    separator.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(separator)
    NSLayoutConstraint.activate([
      rankLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: TiebaDesignSystem.Space.xl),
      crownView.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaDesignSystem.Space.ms),
      crownView.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Space.ms),
      rowStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      rowStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      rowStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.s),
      rowStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 64),
      separator.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      separator.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      separator.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
    ])
    isAccessibilityElement = true
    refreshAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func applyFonts() {
    rankLabel.font = TiebaForumSubpageTone.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.footnote, weight: .semibold))
    nameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .medium)
    subtitleLabel.font = TiebaForumSubpageTone.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.footnote, weight: .regular))
    levelTag.setFont(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.caption, weight: .medium))
  }

  func refreshAppearance() {
    applyFonts()
    rankLabel.textColor = TiebaAccessibleColors.metadata
    nameLabel.textColor = .label
    subtitleLabel.textColor = TiebaAccessibleColors.metadata
    crownView.tintColor = TiebaAccessibleColors.metadata
    levelTag.kind = .level
    levelTag.applyTheme()
    separator.applyTheme()
  }

  override func preferredLayoutAttributesFitting(
    _ layoutAttributes: UICollectionViewLayoutAttributes
  ) -> UICollectionViewLayoutAttributes {
    let width = layoutAttributes.size.width
    guard width > 0 else { return super.preferredLayoutAttributesFitting(layoutAttributes) }
    let stacked = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      || width - max(rankLabel.intrinsicContentSize.width, 32) - Self.avatarSize
        - levelTag.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width < 190
    details.axis = stacked ? .vertical : .horizontal
    details.alignment = stacked ? .leading : .center
    let height = memberCachedHeight(prefix: "rank", width: width, fingerprint: heightFingerprint)
    layoutAttributes.size = CGSize(width: width, height: height)
    return layoutAttributes
  }

  func configure(user: TiebaForumAPI.TiebaForumRankUser, rank: Int) {
    heightFingerprint = "\(rank)|\(user.userName)|\(user.exp)|\(user.level)|\(user.isVip)"
    rankLabel.text = String(rank)
    let displayName = user.userName.isEmpty ? "未知用户" : user.userName
    avatar.configure(url: "", initial: displayName)
    nameLabel.text = displayName
    crownView.isHidden = !user.isVip
    let expText = user.exp > 0 ? "贡献值 \(TiebaForumFormat.count(user.exp))" : ""
    subtitleLabel.text = expText
    subtitleLabel.isHidden = expText.isEmpty
    let hasLevel = user.level > 0
    levelTag.text = hasLevel ? "Lv.\(user.level)" : nil
    levelTag.isHidden = !hasLevel
    refreshAppearance()
    isAccessibilityElement = true
    accessibilityLabel = "第\(rank)名 \(displayName)"
    var valueParts: [String] = []
    if !expText.isEmpty { valueParts.append("贡献值 \(user.exp)") }
    if hasLevel { valueParts.append("Lv.\(user.level)") }
    if user.isVip { valueParts.append("VIP") }
    accessibilityValue = valueParts.isEmpty ? nil : valueParts.joined(separator: "，")
    accessibilityTraits = .staticText
  }
}

// MARK: - 分组头（中性）

/// 分组标题：中性标题 + 人数标签（无彩色色条，品牌色只留给分段指示线）。
final class MemberGroupHeaderView: UICollectionReusableView {
  static let reuseIdentifier = "members-header"

  private let titleLabel = UILabel()
  private let headerSpacer = UIView()
  private let countTag = TiebaForumTagView()
  private let rowStack = UIStackView()

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = TiebaListAppearance.pageBackground
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    countTag.setContentHuggingPriority(.required, for: .horizontal)
    countTag.setContentCompressionResistancePriority(.required, for: .horizontal)
    rowStack.axis = .horizontal
    rowStack.alignment = .center
    rowStack.spacing = TiebaDesignSystem.Space.s
    rowStack.addArrangedSubview(titleLabel)
    rowStack.addArrangedSubview(headerSpacer)
    rowStack.addArrangedSubview(countTag)
    rowStack.accessibilityElementsHidden = true
    rowStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(rowStack)
    NSLayoutConstraint.activate([
      rowStack.leadingAnchor.constraint(equalTo: leadingAnchor),
      rowStack.trailingAnchor.constraint(equalTo: trailingAnchor),
      rowStack.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.m),
      rowStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.s),
    ])
    isAccessibilityElement = true
    accessibilityTraits = .header
    refreshAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func refreshAppearance() {
    backgroundColor = TiebaListAppearance.pageBackground
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .semibold)
    titleLabel.textColor = .label
    let stacked = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    headerSpacer.isHidden = stacked
    rowStack.axis = stacked ? .vertical : .horizontal
    rowStack.alignment = stacked ? .leading : .center
    countTag.setFont(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.caption, weight: .medium))
    countTag.labelColor = TiebaAccessibleColors.metadata
    countTag.applyTheme()
  }

  func configure(title: String, count: Int) {
    refreshAppearance()
    titleLabel.text = title
    countTag.text = count > 0 ? "\(count)人" : nil
    countTag.isHidden = count <= 0
    accessibilityLabel = title
    accessibilityValue = count > 0 ? "\(count)人" : nil
  }
}

/// 排行页脚：加载中 / 加载更多（可点）/ 没有更多了（原 LoadMoreFooter 三态）。
final class RankFooterView: UICollectionReusableView {
  static let reuseIdentifier = "members-footer"
  private let content = TiebaForumLoadFooter(frame: .zero)
  var onLoadMore: (() -> Void)? {
    didSet { content.onLoadMore = onLoadMore }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    content.translatesAutoresizingMaskIntoConstraints = false
    addSubview(content)
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(equalTo: leadingAnchor),
      content.trailingAnchor.constraint(equalTo: trailingAnchor),
      content.topAnchor.constraint(equalTo: topAnchor),
      content.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(hasMore: Bool, loading: Bool, failed: Bool) {
    content.configure(hasMore: hasMore, loading: loading, failed: failed)
  }
}

final class TiebaForumLoadFooter: UIView {
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let button = TiebaForumHitTargetButton(type: .system)
  var onLoadMore: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    spinner.hidesWhenStopped = true
    button.addTarget(self, action: #selector(loadMoreTapped), for: .touchUpInside)
    button.titleLabel?.adjustsFontForContentSizeCategory = true
    button.titleLabel?.numberOfLines = 0
    let stack = UIStackView(arrangedSubviews: [spinner, button])
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = TiebaDesignSystem.Space.s
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: centerXAnchor),
      stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: TiebaDesignSystem.Space.s),
      stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(hasMore: Bool, loading: Bool, failed: Bool) {
    spinner.color = TiebaChromeTheme.current.tint
    var config = UIButton.Configuration.plain()
    config.baseForegroundColor = TiebaAccessibleColors.metadata
    if loading {
      config.title = "加载中..."
      spinner.startAnimating()
      button.isEnabled = false
    } else if hasMore {
      config.title = failed ? "加载失败，点按重试" : "加载更多"
      config.baseForegroundColor = TiebaChromeTheme.current.tint
      spinner.stopAnimating()
      button.isEnabled = true
    } else {
      config.title = "没有更多了"
      spinner.stopAnimating()
      button.isEnabled = false
    }
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.action, weight: .medium)
      return outgoing
    }
    button.configuration = config
    button.accessibilityLabel = config.title
  }

  @objc private func loadMoreTapped() {
    TiebaSceneHaptics.fire("press")
    onLoadMore?()
  }
}
