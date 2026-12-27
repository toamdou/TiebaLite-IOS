// TiebaHomeViewController 的 布局/视图装配 分片（重构版）。
import UIKit

extension TiebaHomeViewController {

  var failedSignCount: Int {
    let failed = failedSingles.union(failedBatch).subtracting(batchSuccess)
    return forums.filter { !$0.isSign && failed.contains($0.forumId) }.count
  }

  func applySignButton() {
    let service = TiebaSignService.shared
    let signing = service.isSigning
    batchSignItem.title = signing ? (service.cancelRequested ? "正在取消" : "取消签到") : "一键签到"
    batchSignItem.isEnabled = signingForumIDs.isEmpty && !(signing && service.cancelRequested)
    failedBatch.removeAll(keepingCapacity: true)
    batchSuccess.removeAll(keepingCapacity: true)
    batchActive.removeAll(keepingCapacity: true)
    if service.progressDay == TiebaFollowedForums.today(), service.accountGeneration == accountGeneration {
      if !signing, service.progressItems.isEmpty, let retryIDs = service.retryIDs {
        failedBatch.formUnion(retryIDs)
      }
      for item in service.progressItems {
        switch item.status {
        case "failed": failedBatch.insert(item.forumId)
        case "success": batchSuccess.insert(item.forumId)
        case "signing" where signing: batchActive.insert(item.forumId)
        case "signing", "unconfirmed": failedBatch.insert(item.forumId)
        default: break
        }
      }
    }
    for cell in collectionView.visibleCells {
      if let context = cell as? TiebaHomeContextCell {
        configureContext(context)
      } else if let row = cell as? TiebaHomeForumCell {
        configureSigning(row)
      }
    }
  }

  private func configureSigning(_ row: TiebaHomeForumCell) {
    let id = row.forumID
    row.updateSigning(batch: TiebaSignService.shared.isSigning,
      busy: signingForumIDs.contains(id) || batchActive.contains(id),
      failed: failedSingles.contains(id) || failedBatch.contains(id), success: batchSuccess.contains(id))
  }

  private func configureContext(_ cell: TiebaHomeContextCell) {
    cell.configure(forumCount: forums.count, signedCount: forums.filter { $0.isSign || batchSuccess.contains($0.forumId) }.count,
      failed: failedSignCount, isSigning: TiebaSignService.shared.isSigning,
      enabled: signingForumIDs.isEmpty, cancelling: TiebaSignService.shared.cancelRequested, refreshFailure: refreshFailure)
  }

  // MARK: - 列表

  func buildList() {
    layout.scrollDirection = .vertical
    layout.minimumLineSpacing = 0
    layout.minimumInteritemSpacing = 0
    layout.sectionInset = UIEdgeInsets(
      top: 0, left: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.l, right: TiebaDesignSystem.Space.m)
    collectionView.translatesAutoresizingMaskIntoConstraints = false
    collectionView.backgroundColor = .clear
    collectionView.alwaysBounceVertical = true
    collectionView.keyboardDismissMode = .onDrag
    collectionView.contentInsetAdjustmentBehavior = .automatic
    collectionView.decelerationRate = TiebaMotionSpec.Scroll.systemDecelerationRate
    collectionView.delegate = self
    collectionView.register(
      TiebaHomeForumCell.self, forCellWithReuseIdentifier: TiebaHomeForumCell.reuseID)
    collectionView.register(
      TiebaHomeStateCell.self, forCellWithReuseIdentifier: TiebaHomeStateCell.reuseID)
    collectionView.register(
      TiebaHomeContextCell.self, forCellWithReuseIdentifier: TiebaHomeContextCell.reuseID)
    collectionView.register(
      TiebaHomeRecentCell.self, forCellWithReuseIdentifier: TiebaHomeRecentCell.reuseID)
    collectionView.register(
      TiebaHomeListTitleCell.self, forCellWithReuseIdentifier: TiebaHomeListTitleCell.reuseID)
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    collectionView.refreshControl = refreshControl
    refreshControl.addTarget(self, action: #selector(handleRefreshControl), for: .valueChanged)

    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
    stateView.onButtonPress = { [weak self] id in
      if id == "login" {
        TiebaNavigator.shared.navigate(.login)
      } else if id == "explore" {
        TiebaNavigator.shared.selectTab(1)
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
    welcomeView.setEmbeddedInCell(true)

    view.addSubview(collectionView)
    NSLayoutConstraint.activate([
      collectionView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      collectionView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      collectionView.topAnchor.constraint(equalTo: view.topAnchor),
      collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])

    dataSource = UICollectionViewDiffableDataSource<String, String>(
      collectionView: collectionView
    ) { [weak self] collectionView, indexPath, itemID in
      guard let self else { return UICollectionViewCell() }
      if itemID == Self.stateItemID {
        let cell = collectionView.dequeueReusableCell(
          withReuseIdentifier: TiebaHomeStateCell.reuseID,
          for: indexPath
        ) as? TiebaHomeStateCell
        if self.isShowingSkeleton {
          cell?.host(self.skeletonView)
        } else if !self.isLoggedIn {
          cell?.host(self.welcomeView)
        } else {
          cell?.host(self.stateView)
        }
        return cell ?? UICollectionViewCell()
      }
      if itemID == Self.contextItemID {
        let cell = collectionView.dequeueReusableCell(
          withReuseIdentifier: TiebaHomeContextCell.reuseID,
          for: indexPath
        ) as? TiebaHomeContextCell
        if let cell { self.configureContext(cell) }
        let generation = self.accountGeneration
        cell?.onRetryRefresh = { [weak self] in
          guard let self, self.accountGeneration == generation, !self.isLoading else { return }
          self.isUserRefresh = true
          self.refreshFailure = nil
          self.applyList()
          self.loadFollowedForums(force: true)
        }
        cell?.onSign = { [weak self] in
          guard self?.accountGeneration == generation else { return }
          self?.handleSignTap()
        }
        return cell ?? UICollectionViewCell()
      }
      if itemID == Self.recentItemID {
        let cell = collectionView.dequeueReusableCell(
          withReuseIdentifier: TiebaHomeRecentCell.reuseID,
          for: indexPath
        ) as? TiebaHomeRecentCell
        cell?.configure(recentForums: self.recentForums, expanded: self.historyExpanded)
        cell?.onToggleExpand = { [weak self] in self?.toggleHistory() }
        cell?.onOpenForum = { [weak self] name in
          TiebaSceneHaptics.fire("press")
          self?.openForum(name)
        }
        cell?.onMore = { [weak self] in
          guard self != nil else { return }
          TiebaSceneHaptics.fire("press")
          TiebaNavigator.shared.navigate(.history())
        }
        return cell ?? UICollectionViewCell()
      }
      if itemID == Self.listTitleItemID {
        let cell = collectionView.dequeueReusableCell(
          withReuseIdentifier: TiebaHomeListTitleCell.reuseID,
          for: indexPath
        ) as? TiebaHomeListTitleCell
        cell?.configure(sortMode: self.sortMode, count: self.displayedForums.count)
        cell?.onSort = { [weak self] in self?.handleSortTap() }
        return cell ?? UICollectionViewCell()
      }
      let cell = collectionView.dequeueReusableCell(
        withReuseIdentifier: TiebaHomeForumCell.reuseID,
        for: indexPath
      ) as? TiebaHomeForumCell
      guard let forum = self.displayedForumsByID[itemID] else {
        return cell ?? UICollectionViewCell()
      }
      cell?.configure(forum: forum, first: self.displayedForums.first?.forumId == itemID,
        last: self.displayedForums.last?.forumId == itemID)
      if let cell { self.configureSigning(cell) }
      let generation = self.accountGeneration
      cell?.onSign = { [weak self] in
        guard self?.accountGeneration == generation else { return }
        self?.signForum(forum)
      }
      cell?.onUnfollow = { [weak self] in
        guard self?.accountGeneration == generation else { return }
        self?.confirmUnfollow(forum)
      }
      return cell ?? UICollectionViewCell()
    }
    collectionView.dataSource = dataSource
    updateLayoutMetrics()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    updateLayoutMetrics()
  }

  func updateLayoutMetrics() {
    let width = collectionView.bounds.width > 0 ? collectionView.bounds.width : view.bounds.width
    let insets = sectionInsets(for: width)
    if layout.sectionInset != insets {
      layout.sectionInset = insets
      layout.invalidateLayout()
    }
  }

  /// 页面左右外边距恒为 16；宽屏（iPad）按 TiebaLayout.maxContentWidth 居中。
  var listHorizontalInset: CGFloat { TiebaDesignSystem.Space.m }
  func effectiveHorizontalInset(for width: CGFloat) -> CGFloat {
    TiebaLayout.columnInset(for: width, minimum: listHorizontalInset)
  }
  func sectionInsets(for width: CGFloat) -> UIEdgeInsets {
    let inset = effectiveHorizontalInset(for: width)
    return UIEdgeInsets(
      top: 0,
      left: inset,
      bottom: TiebaDesignSystem.Space.l,
      right: inset
    )
  }

  /// 加载骨架：用独立骨架（上下文区 + 最近访问栏 + 关注吧行）替换通用行。
  var isShowingSkeleton: Bool {
    guard let state = activeState, case .loading = state else { return false }
    return isLoggedIn && forums.isEmpty
  }

  /// 主题变化：重刷页面底、顶栏、刷新控件、状态 tint、欢迎区与列表色。
  func screenThemeDidChange() {
    let page = TiebaChromeTheme.current.groupedBackground
    view.backgroundColor = page
    view.tintColor = TiebaChromeTheme.current.tint
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
    welcomeView.refreshTheme()
    applySignButton()
    invalidateAppliedForumsCache()
    lastAppliedContextSignature = ""
    lastAppliedRecentSignature = ""
    lastAppliedListTitleSignature = ""
    lastAppliedStateSignature = ""
    lastAppliedStateShown = false
    applyAppearance()
  }

  /// 结束刷新并把程序化拉出的刷新偏移收回静止位。
  func endRefreshingAndRestoreTopIfNeeded() {
    refreshControl.endRefreshing()
    let top = -collectionView.adjustedContentInset.top
    guard !collectionView.isDragging, !collectionView.isDecelerating,
      collectionView.contentOffset.y < top - 0.5
    else { return }
    collectionView.setContentOffset(
      CGPoint(x: collectionView.contentOffset.x, y: top),
      animated: !TiebaReduceMotion.isEnabled
    )
  }

  /// 外观档落地：页面底色 + 列表外边距 + 整表重配。
  func applyAppearance() {
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    updateLayoutMetrics()
    applyList()
  }

  /// 最近访问数据/折叠态变化 → 重新配置列表项（有无/高度/胶囊由 applyList 处理）。
  func refreshHistoryHeader() {
    guard isViewLoaded else { return }
    applyList()
  }
}
