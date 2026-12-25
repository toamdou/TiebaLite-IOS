import UIKit

/// 吧成员（旧实现）：分段「成员 | 等级排行」。
/// 成员段 = 我的会员卡（isLike && userLevel > 0）+ 分组网格；排行段 = 分页行
/// 列表 + 底部加载更多。数据走 TiebaForumAPI（proto 会员信息 + web 兜底/排行）。
final class TiebaForumMembersViewController: UIViewController, TiebaNativeScreen {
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

  private let forumName: String
  private let forumId: String

  /// 分段 = 原生 UISegmentedControl：系统材质/圆角/命中/无障碍/按压反馈全部交给 UIKit，
  /// 与消息页（TiebaNotificationsViewController）同一实现（TiebaTabSelector 已收敛删除）。
  private let segmented = UISegmentedControl(items: ["成员", "等级排行"])
  private let stateView = UIContentUnavailableView(configuration: .loading())
  /// 首屏骨架：成员段 = card 6 行、排行段 = row 8 行（与旧实现同判据）
  private let skeletonView = TiebaSkeletonList(variant: .card, count: 6)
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
  private var segmentHeightConstraint: NSLayoutConstraint?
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

  init(name: String, forumId: String) {
    // 吧名规范形 = 不带「吧」后缀，会员卡自己补「吧」，避免「我在XX吧吧」。
    self.forumName = name.tiebaForumName
    self.forumId = forumId.trimmingCharacters(in: .whitespacesAndNewlines)
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    applyTheme()

    segmented.selectedSegmentIndex = Segment.members.rawValue
    segmented.accessibilityLabel = "吧成员分类"
    segmented.addTarget(self, action: #selector(segmentChanged), for: .valueChanged)
    segmented.translatesAutoresizingMaskIntoConstraints = false

    collectionView.translatesAutoresizingMaskIntoConstraints = false
    collectionView.backgroundColor = .clear
    collectionView.contentInsetAdjustmentBehavior = .never
    collectionView.alwaysBounceVertical = true
    collectionView.refreshControl = refreshControl
    collectionView.delegate = self
    refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
    registerCells()

    stateView.translatesAutoresizingMaskIntoConstraints = false
    skeletonView.isHidden = true
    // [修复] 分段栏的竖向尺寸由 applySegmentStyle 的高度约束（按 Dynamic Type 字号算）钉死：
    // 此前只靠内在高度（hugging/压缩阻力都是软优先级），而 stateView（UIContentUnavailableView
    // 自带 ~87pt 内在高度、优先 750）与 collectionView 四边同框，求解器可能把高度让给分段栏、
    // 把列表压到只剩内在高度（与「浏览记录」页同一类挤压，那页实测 picker 被顶到屏幕正中）。
    // 高度约束本身是 required，分段栏按字号定高、列表拿走其余全部，挤压在约束层面不可能发生。
    segmented.setContentCompressionResistancePriority(.required, for: .vertical)
    view.addSubview(segmented)
    applySegmentStyle()
    view.addSubview(collectionView)
    view.addSubview(stateView)
    view.addSubview(skeletonView)
    // iPad/宽屏：列表与分段栏收进 700pt 居中可读列，不再通栏拉满。
    TiebaForumReadableColumn.constrain(collectionView, in: view)
    NSLayoutConstraint.activate([
      segmented.leadingAnchor.constraint(equalTo: collectionView.leadingAnchor, constant: 16),
      segmented.trailingAnchor.constraint(equalTo: collectionView.trailingAnchor, constant: -16),
      segmented.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
      collectionView.topAnchor.constraint(equalTo: segmented.bottomAnchor, constant: 4),
      collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: collectionView.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: collectionView.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: collectionView.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: collectionView.bottomAnchor),
      skeletonView.leadingAnchor.constraint(equalTo: collectionView.leadingAnchor),
      skeletonView.trailingAnchor.constraint(equalTo: collectionView.trailingAnchor),
      skeletonView.topAnchor.constraint(equalTo: collectionView.topAnchor),
      skeletonView.bottomAnchor.constraint(equalTo: collectionView.bottomAnchor),
    ])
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
    // 应用内界面字号（设置页滑杆）变化时同步刷新分段标题字体与高度约束。
    preferenceObservation = TiebaPreferenceChange.observe(keys: [
      TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey,
      TiebaTypography.followsBodyKey, TiebaTypography.legacyScaleKey,
    ]) { [weak self] in
      guard let self, self.isViewLoaded else { return }
      self.handleContentSizeChange()
    }
    loadMembers()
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
    rankLoadedOnce = false
    membersState = .loading
    rankState = .loading
    render()
    loadMembers()
    if segmented.selectedSegmentIndex == Segment.rank.rawValue {
      rankLoadedOnce = true
      loadRank(page: 1, refresh: true)
    }
  }

  private func applyTheme() {
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    collectionView.backgroundColor = .clear
    refreshControl.tintColor = TiebaChromeTheme.current.tint
  }

  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    applyTheme()
    render()
    collectionView.reloadData()
  }

  /// 分段标题字体（界面级 footnote + Dynamic Type + 应用内字号）与高度约束：
  /// 系统 UISegmentedControl 不会随标题字体自动增高，AX 大字号下必须按行高同步定高，
  /// 否则标题会被胶囊上下裁切；AX 档按内容分配两段宽度，避免「等级排行」横向截断。
  private func applySegmentStyle() {
    let font = TiebaSimpleText.uiFont(style: .footnote, weight: .medium)
    segmented.setTitleTextAttributes([.font: font], for: .normal)
    segmented.setTitleTextAttributes([.font: font], for: .selected)
    segmented.apportionsSegmentWidthsByContent =
      segmented.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    let height = max(32, ceil(font.lineHeight + 16))
    if let segmentHeightConstraint {
      if abs(segmentHeightConstraint.constant - height) > 0.5 {
        segmentHeightConstraint.constant = height
        segmented.setNeedsLayout()
      }
    } else {
      let constraint = segmented.heightAnchor.constraint(equalToConstant: height)
      constraint.isActive = true
      segmentHeightConstraint = constraint
    }
  }

  private func handleContentSizeChange() {
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    applySegmentStyle()
    collectionView.collectionViewLayout.invalidateLayout()
    collectionView.reloadData()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let width = collectionView.bounds.width
    if width > 0, abs(width - lastLayoutWidth) > 0.5 {
      if lastLayoutWidth > 0 {
        // 旋转/分屏改宽后必须按新列宽重算列数与行高（网格宽由环境宽度推导）。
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
    let bottom = view.safeAreaInsets.bottom + 24
    if abs(collectionView.contentInset.bottom - bottom) > 0.5 {
      collectionView.contentInset.bottom = bottom
    }
    if abs(collectionView.verticalScrollIndicatorInsets.bottom - bottom) > 0.5 {
      collectionView.verticalScrollIndicatorInsets.bottom = bottom
    }
  }

  private func registerCells() {
    collectionView.register(MemberCardCell.self, forCellWithReuseIdentifier: MemberCardCell.reuseIdentifier)
    collectionView.register(MemberGridCell.self, forCellWithReuseIdentifier: MemberGridCell.reuseIdentifier)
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
          primaryError = error
        }
      } else if primaryError == nil {
        primaryError = TiebaForumAPIError.invalidResponse
      }
      guard !Task.isCancelled, let self else { return }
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
          guard !Task.isCancelled else { return }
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
          guard !Task.isCancelled else { return }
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
        if !didFail { TiebaSceneHaptics.fire("toggle") }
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
        guard !Task.isCancelled, let self else { return }
        self.rankItems = refresh
          ? Array(items.prefix(Self.maxRankItems))
          : Array((self.rankItems + items).prefix(Self.maxRankItems))
        self.rankPage = page
        self.rankHasMore = !items.isEmpty && self.rankItems.count < Self.maxRankItems
        self.rankState = self.rankItems.isEmpty ? .empty : .content
      } catch {
        guard !Task.isCancelled, let self else { return }
        didFail = true
        if self.rankItems.isEmpty {
          self.rankState = .error(self.message(for: error))
        } else {
          TiebaStatusPill.shared.show(message: self.message(for: error), style: .error)
        }
      }
      guard !Task.isCancelled, let self else { return }
      self.loadingRank = false
      self.render()
      if wasRefreshing {
        self.refreshControl.endRefreshing()
        if !didFail { TiebaSceneHaptics.fire("toggle") }
      } else if !didFail {
        // 失败后 contentHeight 短于一屏时立即再自动翻页会形成死循环；留给用户点“加载更多”。
        self.loadMoreIfNeeded()
      }
    }
  }

  private func loadMore() {
    guard rankHasMore, !loadingRank, rankItems.count < Self.maxRankItems else { return }
    loadRank(page: rankPage + 1)
  }

  /// 首屏不满一屏时 footer 会一直可见，willDisplay 不再重发——补一次。
  /// P2-11：不在数据回调里同步 layoutIfNeeded，推迟到下一轮 runloop 用布局算出的
  /// contentSize 判断（同轮多次 render 合并成一次检查）。
  private func loadMoreIfNeeded() {
    guard segmented.selectedSegmentIndex == Segment.rank.rawValue, rankHasMore, !loadingRank else { return }
    guard !loadMoreCheckScheduled else { return }
    loadMoreCheckScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.loadMoreCheckScheduled = false
      guard self.segmented.selectedSegmentIndex == Segment.rank.rawValue,
            self.rankHasMore, !self.loadingRank else { return }
      let layoutHeight = self.collectionView.collectionViewLayout.collectionViewContentSize.height
      let contentHeight = layoutHeight > 0 ? layoutHeight : self.collectionView.contentSize.height
      guard contentHeight > 0, contentHeight <= self.collectionView.bounds.height + 1 else { return }
      self.loadMore()
    }
  }

  @objc private func handleRefresh() {
    if segmented.selectedSegmentIndex == Segment.rank.rawValue {
      rankLoadedOnce = true
      loadRank(page: 1, refresh: true)
    } else {
      loadMembers()
    }
  }

  @objc private func segmentChanged() {
    TiebaSceneHaptics.fire("toggle")
    // 段切换是另一份内容：不归位会把上一段的深滚动偏移带进来（先见排行底部/中段）。
    collectionView.setContentOffset(
      CGPoint(x: 0, y: -collectionView.adjustedContentInset.top),
      animated: false
    )
    if segmented.selectedSegmentIndex == Segment.rank.rawValue, !rankLoadedOnce {
      rankLoadedOnce = true
      loadRank(page: 1, refresh: true)
      return
    }
    render()
  }

  // MARK: - 渲染

  private func render() {
    let rank = segmented.selectedSegmentIndex == Segment.rank.rawValue
    switch rank ? rankState : membersState {
    case .content:
      stateView.isHidden = true
      collectionView.isHidden = false
      skeletonView.isHidden = true
    case .loading:
      // 首屏加载：统一 row 骨架（16/12 内边距）。成员段此前用 .card 变体
      // （232pt 全宽大卡），与下方 3 列网格完全不同形，切段时会看到巨幅卡片；
      // 且骨架已承担加载语义，不再叠一层 stateView 的转圈遮在骨架上。
      collectionView.isHidden = true
      skeletonView.variant = .row
      skeletonView.count = 8
      skeletonView.contentInsets = UIEdgeInsets(top: 12, left: 16, bottom: 24, right: 16)
      skeletonView.isHidden = false
      stateView.isHidden = true
    case .empty:
      collectionView.isHidden = true
      skeletonView.isHidden = true
      showState(rank ? .emptyRank : .emptyMembers)
    case .error(let message):
      collectionView.isHidden = true
      skeletonView.isHidden = true
      showState(.error(message, rank: rank))
    case .unavailable(let message):
      collectionView.isHidden = true
      skeletonView.isHidden = true
      showState(.unavailable(message))
    }
    applySnapshot()
  }

  private enum StateKind {
    case loading
    case emptyMembers
    case emptyRank
    case error(String, rank: Bool)
    case unavailable(String)
  }

  private func showState(_ kind: StateKind) {
    switch kind {
    case .loading:
      stateView.configuration = UIContentUnavailableConfiguration.loading()
      stateView.isHidden = false
    case .emptyMembers:
      stateView.showEmpty(
        image: "person.3",
        text: "暂无成员信息",
        secondaryText: "这个吧还没有公开成员数据",
        buttonTitle: "重试",
        onButton: { [weak self] in self?.retryMembers() }
      )
    case .emptyRank:
      // 空态下列表被状态视图盖住，下拉刷新够不到——补一个重试入口。
      stateView.showEmpty(
        image: "trophy",
        text: "暂无排行数据",
        secondaryText: "等级排行解析失败，或该吧暂无公开排行",
        buttonTitle: "重试",
        onButton: { [weak self] in self?.retryRank() }
      )
    case .error(let message, let rank):
      stateView.showError(message) { [weak self] in
        if rank {
          self?.retryRank()
        } else {
          self?.retryMembers()
        }
      }
    case .unavailable(let message):
      stateView.showEmpty(
        image: "exclamationmark.triangle",
        text: "无法打开",
        secondaryText: message
      )
    }
  }

  private func retryMembers() {
    TiebaSceneHaptics.fire("press")
    loadMembers()
  }

  private func retryRank() {
    TiebaSceneHaptics.fire("press")
    loadRank(page: 1, refresh: true)
  }

  private func applySnapshot() {
    var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
    var kinds: [Section] = []
    if segmented.selectedSegmentIndex == Segment.rank.rawValue {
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
    dataSource.apply(snapshot, animatingDifferences: false)
    rankFooterView?.configure(hasMore: rankHasMore, loading: loadingRank)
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
          withReuseIdentifier: MemberGridCell.reuseIdentifier,
          for: indexPath
        ) as? MemberGridCell
        cell?.configure(member: self.groups[group].members[index])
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
        // 计数以实际渲染出的成员数为准，避免服务端只回预览条目时「24人」只画 2 格。
        let count = group.members.isEmpty ? group.num : group.members.count
        view?.configure(title: Self.groupTitle(group.type), count: count)
        return view
      case Self.footerKind:
        let view = collectionView.dequeueReusableSupplementaryView(
          ofKind: kind,
          withReuseIdentifier: RankFooterView.reuseIdentifier,
          for: indexPath
        ) as? RankFooterView
        view?.onLoadMore = { [weak self] in self?.loadMore() }
        view?.configure(hasMore: self.rankHasMore, loading: self.loadingRank)
        self.rankFooterView = view
        return view
      default:
        return nil
      }
    }
  }

  /// 网格段前面可能有一个会员卡 section（分组区号要减去它）。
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

  /// 3 列网格（旧实现公式：宽 - 24 / 96，2...6 列）。
  private static func gridColumns(for width: CGFloat) -> Int {
    max(2, min(6, Int((width - 24) / 96)))
  }

  private func makeLayout() -> UICollectionViewCompositionalLayout {
    UICollectionViewCompositionalLayout { [weak self] index, environment in
      guard let self, index < self.sectionKinds.count else { return Self.plainSection() }
      switch self.sectionKinds[index] {
      case .myCard:
        return Self.cardSection()
      case .group:
        return Self.gridSection(width: environment.container.effectiveContentSize.width)
      case .rank:
        return Self.rankSection()
      }
    }
  }

  private static func plainSection() -> NSCollectionLayoutSection {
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
      layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(76))
    )
    let section = NSCollectionLayoutSection(
      group: NSCollectionLayoutGroup.horizontal(
        layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(76)),
        subitems: [item]
      )
    )
    section.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 16, bottom: 6, trailing: 16)
    return section
  }

  private static func gridSection(width: CGFloat) -> NSCollectionLayoutSection {
    let columns = gridColumns(for: width)
    let inset: CGFloat = 16
    let spacing: CGFloat = 8
    let contentWidth = max(width - inset * 2, 1)
    // 显式绝对宽度：repeatingSubitem + fractionalWidth(1) 在 iOS 27 上不会自动均分，
    // 每个 item 仍拿整行宽，导致只显示第一列、其余列横向溢出到屏外。
    let itemWidth = max((contentWidth - spacing * CGFloat(columns - 1)) / CGFloat(columns), 1)
    let item = NSCollectionLayoutItem(
      layoutSize: NSCollectionLayoutSize(
        widthDimension: .absolute(itemWidth),
        heightDimension: .estimated(108)
      )
    )
    let group = NSCollectionLayoutGroup.horizontal(
      layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(108)),
      repeatingSubitem: item,
      count: columns
    )
    group.interItemSpacing = .fixed(spacing)
    let section = NSCollectionLayoutSection(group: group)
    section.interGroupSpacing = 4
    section.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: inset, bottom: 8, trailing: inset)
    section.boundarySupplementaryItems = [
      NSCollectionLayoutBoundarySupplementaryItem(
        layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(40)),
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
    section.interGroupSpacing = 8
    section.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 18, bottom: 8, trailing: 18)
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

// MARK: - 单元格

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

/// 带内边距的等级徽标（chip 形态；未设背景色时就是普通文字标签）。

/// 「我的会员卡」：Lv 徽标 + 我在吧名 + 等级/进度 + 星标。
final class MemberCardCell: UICollectionViewCell {
  static let reuseIdentifier = "members-card"

  private let badge = TiebaMemberBadgeLabel()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let starView = UIImageView()
  private let progress = UIProgressView(progressViewStyle: .default)
  private let card = UIView()
  private var heightFingerprint = ""

  override init(frame: CGRect) {
    super.init(frame: frame)
    card.translatesAutoresizingMaskIntoConstraints = false
    card.layer.cornerRadius = TiebaDesignSystem.Radius.card
    card.layer.cornerCurve = .continuous
    // 卡片底 = 旧 colors.groupFill（自适应浅/深；.secondarySystemBackground
    // 在浅色下与页面背景同色，卡片会消失）。
    // 自适应卡底：浅色 #F2F2F7 / 深色 #1C1C1E，在纯白/纯黑页面底上都清晰分层。
    card.backgroundColor = TiebaSimpleRowPalette.default.surfaceSecondary
    contentView.addSubview(card)

    badge.font = TiebaSimpleText.font(size: 12, weight: .bold)
    badge.adjustsFontForContentSizeCategory = true
    badge.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    badge.layer.masksToBounds = true
    badge.setContentHuggingPriority(.required, for: .horizontal)

    titleLabel.font = TiebaSimpleText.uiFont(style: .subheadline)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 0
    subtitleLabel.font = TiebaSimpleText.uiFont(style: .caption1)
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = TiebaAccessibleColors.metadata
    subtitleLabel.numberOfLines = 0

    starView.image = UIImage(
      systemName: "star.fill",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)
    )
    starView.tintColor = .systemOrange
    starView.setContentHuggingPriority(.required, for: .horizontal)

    let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
    textStack.axis = .vertical
    textStack.spacing = 1
    textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)

    let topRow = UIStackView(arrangedSubviews: [badge, textStack, starView])
    topRow.axis = .horizontal
    topRow.alignment = .center
    topRow.spacing = 10

    progress.progressTintColor = .tintColor
    progress.trackTintColor = .separator
    progress.translatesAutoresizingMaskIntoConstraints = false

    let stack = UIStackView(arrangedSubviews: [topRow, progress])
    stack.axis = .vertical
    stack.spacing = 11
    stack.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(stack)

    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      card.topAnchor.constraint(equalTo: contentView.topAnchor),
      card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
      stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
      stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 13),
      stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -13),
      progress.heightAnchor.constraint(equalToConstant: 4),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func preferredLayoutAttributesFitting(
    _ layoutAttributes: UICollectionViewLayoutAttributes
  ) -> UICollectionViewLayoutAttributes {
    let width = layoutAttributes.size.width
    guard width > 0 else { return super.preferredLayoutAttributesFitting(layoutAttributes) }
    let height = memberCachedHeight(prefix: "card", width: width, fingerprint: heightFingerprint)
    layoutAttributes.size = CGSize(width: width, height: height)
    return layoutAttributes
  }

  func configure(info: TiebaForumAPI.TiebaForumMembers.MyInfo?, forumName: String) {
    guard let info else { return }
    heightFingerprint = "\(info.userLevel)|\(info.levelName)|\(info.curScore)|\(info.levelupScore)|\(forumName)"
    let tint = TiebaChromeTheme.current.tint
    progress.progressTintColor = tint
    badge.textColor = tint
    badge.backgroundColor = tint.withAlphaComponent(0.15)
    badge.text = "Lv.\(info.userLevel)"
    let forumLabel = forumName.isEmpty ? "本吧" : "\(forumName)吧"
    titleLabel.text = "我在\(forumLabel)"
    var subtitle = info.levelName.isEmpty ? " " : info.levelName
    if info.levelupScore > 0 {
      subtitle += "  ·  \(info.curScore)/\(info.levelupScore)"
    }
    subtitleLabel.text = subtitle
    let showsProgress = info.levelupScore > 0
    progress.isHidden = !showsProgress
    progress.setProgress(Float(info.progress), animated: false)
    isAccessibilityElement = true
    accessibilityLabel = "我在\(forumLabel)"
    var valueParts: [String] = ["Lv.\(info.userLevel)"]
    if !info.levelName.isEmpty { valueParts.append(info.levelName) }
    if info.levelupScore > 0 {
      valueParts.append("\(info.curScore)/\(info.levelupScore)")
    }
    accessibilityValue = valueParts.joined(separator: "，")
  }
}

/// 成员网格单元：头像 + 昵称 + 等级徽标/等级名。
final class MemberGridCell: UICollectionViewCell {
  static let reuseIdentifier = "members-grid"

  private let avatar = TiebaForumAvatarView(size: 58)
  private let nameLabel = UILabel()
  /// 不可见占位：钉出固定两行昵称高度，避免同行 1 行/2 行昵称把 Lv 徽标挤到不同高度。
  private let nameGuide = UILabel()
  private let levelNameLabel = UILabel()
  private let levelBadge = TiebaMemberBadgeLabel()
  private var heightFingerprint = ""

  override init(frame: CGRect) {
    super.init(frame: frame)
    nameLabel.font = TiebaSimpleText.uiFont(style: .footnote)
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.textAlignment = .center
    nameLabel.numberOfLines = 2
    nameLabel.lineBreakMode = .byTruncatingTail
    nameGuide.font = nameLabel.font
    nameGuide.adjustsFontForContentSizeCategory = true
    nameGuide.numberOfLines = 2
    nameGuide.text = "国\n国"
    nameGuide.isHidden = true
    nameGuide.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(nameGuide)
    levelNameLabel.font = TiebaSimpleText.uiFont(style: .caption2)
    levelNameLabel.adjustsFontForContentSizeCategory = true
    levelNameLabel.textColor = TiebaAccessibleColors.metadata
    levelNameLabel.textAlignment = .center
    levelNameLabel.numberOfLines = 2
    levelNameLabel.lineBreakMode = .byTruncatingTail
    levelBadge.font = TiebaSimpleText.font(size: 10, weight: .bold)
    levelBadge.adjustsFontForContentSizeCategory = true
    levelBadge.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    levelBadge.layer.masksToBounds = true

    let stack = UIStackView(arrangedSubviews: [avatar, nameLabel, levelBadge, levelNameLabel])
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 5
    stack.setCustomSpacing(8, after: avatar)
    stack.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
      stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
      stack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -10),
      stack.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 4),
      stack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -4),
      nameGuide.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
      nameGuide.topAnchor.constraint(equalTo: contentView.topAnchor),
      nameGuide.widthAnchor.constraint(equalTo: nameLabel.widthAnchor),
      nameLabel.heightAnchor.constraint(greaterThanOrEqualTo: nameGuide.heightAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func preferredLayoutAttributesFitting(
    _ layoutAttributes: UICollectionViewLayoutAttributes
  ) -> UICollectionViewLayoutAttributes {
    let width = layoutAttributes.size.width
    guard width > 0 else { return super.preferredLayoutAttributesFitting(layoutAttributes) }
    let height = memberCachedHeight(prefix: "grid", width: width, fingerprint: heightFingerprint)
    layoutAttributes.size = CGSize(width: width, height: height)
    return layoutAttributes
  }

  func configure(member: TiebaForumAPI.TiebaForumMembers.Member) {
    let displayName = member.displayName
    heightFingerprint = "\(displayName)|\(member.userLevel)|\(member.levelName)"
    // [N6] proto portrait 是裸 id（非 http）：直塞 URL(string:) 得到的是无 scheme 的相对 URL，
    // 请求必然 NSURLErrorUnsupportedURL → 首字占位永远不消失。走全仓同一归一化口径（对完整 URL 幂等）。
    avatar.configure(url: TiebaSimpleRowParser.avatarURL(member.portrait)?.absoluteString ?? "", initial: displayName)
    nameLabel.text = displayName
    let hasLevel = member.userLevel > 0
    levelBadge.isHidden = !hasLevel
    levelNameLabel.isHidden = hasLevel
    if hasLevel {
      let tint = TiebaChromeTheme.current.tint
      levelBadge.text = "Lv.\(member.userLevel)"
      levelBadge.textColor = tint
      levelBadge.backgroundColor = tint.withAlphaComponent(0.15)
    } else {
      levelNameLabel.text = member.levelName.isEmpty ? " " : member.levelName
    }
    isAccessibilityElement = true
    accessibilityLabel = displayName
    let levelText = hasLevel ? "Lv.\(member.userLevel)" : member.levelName
    accessibilityValue = levelText.isEmpty ? nil : levelText
    accessibilityTraits = member.userId.isEmpty ? .staticText : .button
  }
}

/// 等级排行行：名次 + 头像 + 昵称/贡献 + 等级徽标。
final class RankRowCell: UICollectionViewCell {
  static let reuseIdentifier = "members-rank"

  private let card = UIView()
  private let rankLabel = UILabel()
  private let avatar = TiebaForumAvatarView(size: 40)
  private let nameLabel = UILabel()
  private let crownView = UIImageView()
  private let subtitleLabel = UILabel()
  private let levelBadge = TiebaMemberBadgeLabel()
  private let placeholderSlot = UIImageView()
  private var heightFingerprint = ""

  override init(frame: CGRect) {
    super.init(frame: frame)
    card.translatesAutoresizingMaskIntoConstraints = false
    card.layer.cornerRadius = TiebaDesignSystem.Radius.card
    card.layer.cornerCurve = .continuous
    card.backgroundColor = TiebaSimpleRowPalette.default.surfaceSecondary
    contentView.addSubview(card)

    rankLabel.font = TiebaSimpleText.font(size: 17, weight: .heavy)
    rankLabel.adjustsFontForContentSizeCategory = true
    rankLabel.textAlignment = .center
    rankLabel.setContentHuggingPriority(.required, for: .horizontal)

    nameLabel.font = TiebaSimpleText.uiFont(style: .subheadline)
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.numberOfLines = 2
    nameLabel.lineBreakMode = .byTruncatingTail
    subtitleLabel.font = TiebaSimpleText.uiFont(style: .caption1)
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = TiebaAccessibleColors.metadata
    subtitleLabel.numberOfLines = 2
    subtitleLabel.lineBreakMode = .byTruncatingTail

    crownView.image = UIImage(
      systemName: "crown.fill",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .regular)
    )
    crownView.tintColor = .systemOrange
    crownView.setContentHuggingPriority(.required, for: .horizontal)

    levelBadge.font = TiebaSimpleText.font(size: 11, weight: .bold)
    levelBadge.adjustsFontForContentSizeCategory = true
    levelBadge.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    levelBadge.layer.masksToBounds = true
    // 徽标按内容收窄并贴右：不能让水平栈把隐藏占位槽留下的余量拉伸成横条。
    levelBadge.setContentHuggingPriority(.required, for: .horizontal)
    levelBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

    placeholderSlot.image = UIImage(
      systemName: "person.fill",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .regular)
    )
    placeholderSlot.tintColor = TiebaAccessibleColors.metadata
    placeholderSlot.contentMode = .center
    placeholderSlot.setContentHuggingPriority(.required, for: .horizontal)

    let nameRow = UIStackView(arrangedSubviews: [nameLabel, crownView])
    nameRow.axis = .horizontal
    nameRow.alignment = .center
    nameRow.spacing = 6
    let textStack = UIStackView(arrangedSubviews: [nameRow, subtitleLabel])
    textStack.axis = .vertical
    textStack.spacing = 2
    textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)

    let row = UIStackView(arrangedSubviews: [rankLabel, avatar, textStack, levelBadge, placeholderSlot])
    row.axis = .horizontal
    row.alignment = .center
    row.spacing = 10
    row.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(row)

    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      card.topAnchor.constraint(equalTo: contentView.topAnchor),
      card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      // ≥26：17pt heavy 的三位数（「100」）约 29pt，定宽会被截成「1…」；
      // 排行最多 200 名，放到 stack 里按内容自然放宽。
      rankLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 26),
      levelBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 48),
      placeholderSlot.widthAnchor.constraint(greaterThanOrEqualToConstant: 48),
      row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
      row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
      row.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
      row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func preferredLayoutAttributesFitting(
    _ layoutAttributes: UICollectionViewLayoutAttributes
  ) -> UICollectionViewLayoutAttributes {
    let width = layoutAttributes.size.width
    guard width > 0 else { return super.preferredLayoutAttributesFitting(layoutAttributes) }
    let height = memberCachedHeight(prefix: "rank", width: width, fingerprint: heightFingerprint)
    layoutAttributes.size = CGSize(width: width, height: height)
    return layoutAttributes
  }

  func configure(user: TiebaForumAPI.TiebaForumRankUser, rank: Int) {
    heightFingerprint = "\(rank)|\(user.userName)|\(user.exp)|\(user.level)|\(user.isVip)"
    rankLabel.text = String(rank)
    // 名次本身已用 heavy 字形表达层级；不再用黄/橙等低对比色做唯一前景。
    rankLabel.textColor = TiebaAccessibleColors.metadata
    let displayName = user.userName.isEmpty ? "未知用户" : user.userName
    avatar.configure(url: "", initial: displayName)
    nameLabel.text = displayName
    crownView.isHidden = !user.isVip
    subtitleLabel.text = user.exp > 0 ? "贡献值 \(TiebaForumFormat.count(user.exp))" : (user.level > 0 ? "本吧等级成员" : "吧友")
    let hasLevel = user.level > 0
    levelBadge.isHidden = !hasLevel
    placeholderSlot.isHidden = hasLevel
    if hasLevel {
      let tint = TiebaChromeTheme.current.tint
      levelBadge.text = "Lv.\(user.level)"
      levelBadge.textColor = tint
      levelBadge.backgroundColor = tint.withAlphaComponent(0.15)
    }
    isAccessibilityElement = true
    accessibilityLabel = "第\(rank)名 \(displayName)"
    var valueParts: [String] = []
    if let subtitle = subtitleLabel.text, !subtitle.isEmpty { valueParts.append(subtitle) }
    if hasLevel { valueParts.append("Lv.\(user.level)") }
    accessibilityValue = valueParts.isEmpty ? nil : valueParts.joined(separator: "，")
  }
}

/// 分组标题：色条 + 标题 + 人数 chip。
final class MemberGroupHeaderView: UICollectionReusableView {
  static let reuseIdentifier = "members-header"

  private let dot = UIView()
  private let titleLabel = UILabel()
  private let countChip = TiebaMemberBadgeLabel()

  override init(frame: CGRect) {
    super.init(frame: frame)
    dot.layer.cornerRadius = 2
    dot.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.font = TiebaSimpleText.font(size: 15, weight: .bold)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    countChip.font = TiebaSimpleText.font(size: 11, weight: .bold)
    countChip.adjustsFontForContentSizeCategory = true
    countChip.textColor = TiebaAccessibleColors.metadata
    countChip.backgroundColor = TiebaSimpleRowPalette.default.surfaceSecondary
    countChip.setContentCompressionResistancePriority(.required, for: .horizontal)
    countChip.setContentHuggingPriority(.required, for: .horizontal)
    countChip.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    countChip.layer.masksToBounds = true

    let spacer = UIView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let row = UIStackView(arrangedSubviews: [dot, titleLabel, spacer, countChip])
    row.axis = .horizontal
    row.alignment = .center
    row.spacing = 7
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      dot.widthAnchor.constraint(equalToConstant: 4),
      dot.heightAnchor.constraint(equalToConstant: 14),
      row.leadingAnchor.constraint(equalTo: leadingAnchor),
      row.trailingAnchor.constraint(equalTo: trailingAnchor),
      row.topAnchor.constraint(equalTo: topAnchor, constant: 12),
      row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(title: String, count: Int) {
    dot.backgroundColor = TiebaChromeTheme.current.tint
    titleLabel.text = title
    countChip.text = count > 0 ? "\(count)人" : ""
    countChip.isHidden = count <= 0
    isAccessibilityElement = true
    accessibilityLabel = title
    accessibilityValue = count > 0 ? "\(count)人" : nil
    accessibilityTraits = .header
  }
}

/// 排行页脚：加载中 / 加载更多（可点）/ 没有更多了（原 LoadMoreFooter 三态）。
final class RankFooterView: UICollectionReusableView {
  static let reuseIdentifier = "members-footer"

  private let spinner = UIActivityIndicatorView(style: .medium)
  private let button = TiebaForumHitTargetButton(type: .system)
  var onLoadMore: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    spinner.hidesWhenStopped = true
    button.addTarget(self, action: #selector(loadMoreTapped), for: .touchUpInside)
    let stack = UIStackView(arrangedSubviews: [spinner, button])
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 6),
      stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -6),
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(hasMore: Bool, loading: Bool) {
    spinner.color = TiebaChromeTheme.current.tint
    var config = UIButton.Configuration.plain()
    config.baseForegroundColor = TiebaAccessibleColors.metadata
    if loading {
      config.title = "加载中..."
      spinner.startAnimating()
      button.isEnabled = false
    } else if hasMore {
      config.title = "加载更多"
      config.baseForegroundColor = TiebaChromeTheme.current.tint
      spinner.stopAnimating()
      button.isEnabled = true
    } else {
      config.title = "没有更多了"
      spinner.stopAnimating()
      button.isEnabled = false
    }
    button.configuration = config
  }

  @objc private func loadMoreTapped() {
    TiebaSceneHaptics.fire("press")
    onLoadMore?()
  }
}
