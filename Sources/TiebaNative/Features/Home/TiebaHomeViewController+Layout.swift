// TiebaHomeViewController 的 布局/视图装配 分片（重构版）。
import UIKit

extension TiebaHomeViewController {

  // MARK: - 自绘顶部（标题 + 轻量搜索入口）

  /// 顶部只保留页面标题「关注」与轻量搜索入口；头像/签到/排序/原生搜索栏都不再堆在顶部。
  func buildHeader() {
    headerContainer.backgroundColor = TiebaListAppearance.pageBackground
    headerContainer.translatesAutoresizingMaskIntoConstraints = false
    headerRow.translatesAutoresizingMaskIntoConstraints = false
    headerRow.backgroundColor = .clear

    headerTitleLabel.text = "关注"
    headerTitleLabel.textColor = TiebaHomeAccessibleColor.primaryText
    headerTitleLabel.numberOfLines = 1
    headerTitleLabel.lineBreakMode = .byClipping
    headerTitleLabel.setContentHuggingPriority(.required, for: .horizontal)
    headerTitleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    headerTitleLabel.accessibilityTraits = .header
    headerTitleLabel.translatesAutoresizingMaskIntoConstraints = false

    headerSearchButton.translatesAutoresizingMaskIntoConstraints = false
    headerSearchButton.contentHorizontalAlignment = .leading
    headerSearchButton.accessibilityLabel = "搜索贴吧、帖子和用户"
    headerSearchButton.accessibilityHint = "打开搜索页"
    headerSearchButton.addAction(UIAction { [weak self] _ in
      self?.openSearch()
    }, for: .touchUpInside)

    headerHairline.backgroundColor = UIColor.separator.withAlphaComponent(0.10)
    headerHairline.isUserInteractionEnabled = false
    headerHairline.translatesAutoresizingMaskIntoConstraints = false

    view.addSubview(headerContainer)
    headerContainer.addSubview(headerRow)
    headerContainer.addSubview(headerHairline)
    headerRow.addSubviews(headerTitleLabel, headerSearchButton)
    headerRow.addLayoutGuide(headerColumnGuide)

    let columnFill = headerColumnGuide.widthAnchor.constraint(
      equalTo: headerRow.widthAnchor, constant: -TiebaDesignSystem.Space.m * 2)
    columnFill.priority = UILayoutPriority(999)
    let searchHeight = headerSearchButton.heightAnchor.constraint(equalToConstant: 44)
    searchHeight.priority = .required

    NSLayoutConstraint.activate([
      headerContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      headerContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      headerContainer.topAnchor.constraint(equalTo: view.topAnchor),

      headerRow.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor),
      headerRow.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor),
      headerRow.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
      headerRow.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor, constant: -8),
      // 顶栏行高必须显式定死：row 只有 >=44 时 headerContainer 的高度/row 高度
      // 都是自由变量，Auto Layout 会把 row 拉满整屏并把 collectionView 压成 0 高。
      headerRow.heightAnchor.constraint(equalToConstant: 44),

      headerHairline.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor),
      headerHairline.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor),
      headerHairline.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor),
      headerHairline.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Surface.hairline),

      headerColumnGuide.centerXAnchor.constraint(equalTo: headerRow.centerXAnchor),
      headerColumnGuide.topAnchor.constraint(equalTo: headerRow.topAnchor),
      headerColumnGuide.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),
      headerColumnGuide.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth),
      columnFill,

      headerTitleLabel.leadingAnchor.constraint(equalTo: headerColumnGuide.leadingAnchor),
      headerTitleLabel.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),

      headerSearchButton.leadingAnchor.constraint(
        equalTo: headerTitleLabel.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
      headerSearchButton.trailingAnchor.constraint(equalTo: headerColumnGuide.trailingAnchor),
      headerSearchButton.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
      searchHeight,
    ])
    updateHeaderTypography()
  }

  /// 顶部字体/占位随应用内字号与 Dynamic Type 刷新；配置重写不重建按钮。
  func updateHeaderTypography() {
    headerTitleLabel.font = TiebaSimpleText.cappedFont(
      size: TiebaDesignSystem.Typography.heading,
      weight: .semibold,
      maximumPointSize: 26
    )
    let accessibility = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    var config = UIButton.Configuration.filled()
    config.title = accessibility ? "搜索" : "搜吧、搜贴、搜人"
    config.image = UIImage(
      systemName: "magnifyingglass",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .regular))
    config.imagePadding = TiebaDesignSystem.Space.s
    config.cornerStyle = .fixed
    config.background.cornerRadius = TiebaDesignSystem.Radius.media
    config.baseBackgroundColor = TiebaChromeTheme.current.surface(.secondary)
    config.baseForegroundColor = TiebaHomeAccessibleColor.secondaryText
    config.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.s,
      leading: TiebaDesignSystem.Space.ms,
      bottom: TiebaDesignSystem.Space.s,
      trailing: TiebaDesignSystem.Space.ms)
    config.titleLineBreakMode = .byTruncatingTail
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = TiebaSimpleText.cappedFont(
        size: TiebaDesignSystem.Typography.action,
        weight: .regular,
        maximumPointSize: 18,
        textStyle: .footnote
      )
      return outgoing
    }
    headerSearchButton.configuration = config
    headerSearchButton.titleLabel?.lineBreakMode = .byTruncatingTail
    headerSearchButton.titleLabel?.numberOfLines = 1
    headerSearchButton.accessibilityLabel = "搜索贴吧、帖子和用户"
  }

  func applySignButton() {
    let signing = TiebaSignService.shared.isSigning
    let signed = forums.filter(\.isSign).count
    for case let cell as TiebaHomeContextCell in collectionView.visibleCells {
      cell.updateSignState(isSigning: signing, forumCount: forums.count, signedCount: signed)
    }
  }

  // MARK: - 列表

  func buildList() {
    layout.scrollDirection = .vertical
    layout.minimumLineSpacing = 0
    layout.minimumInteritemSpacing = 0
    layout.sectionInset = UIEdgeInsets(
      top: TiebaDesignSystem.Space.s, left: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.l, right: TiebaDesignSystem.Space.m)
    collectionView.translatesAutoresizingMaskIntoConstraints = false
    collectionView.backgroundColor = .clear
    collectionView.alwaysBounceVertical = true
    collectionView.keyboardDismissMode = .onDrag
    // 自己统一管理底部安全区（见 viewDidLayoutSubviews）：自动模式在横屏刘海机
    // 会给左右再叠一次安全区，导致列表行与自绘顶栏左缘错位。
    collectionView.contentInsetAdjustmentBehavior = .never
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
      collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      collectionView.topAnchor.constraint(equalTo: headerContainer.bottomAnchor),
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
        let signed = self.forums.filter(\.isSign).count
        cell?.configure(
          forumCount: self.forums.count,
          signedCount: signed,
          isSigning: TiebaSignService.shared.isSigning
        )
        cell?.onSign = { [weak self] in self?.handleSignTap() }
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
      cell?.configure(forum: forum, showsHairline: true)
      cell?.onUnfollow = { [weak self] in self?.confirmUnfollow(forum) }
      return cell ?? UICollectionViewCell()
    }
    collectionView.dataSource = dataSource
    updateLayoutMetrics()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let bottom = view.safeAreaInsets.bottom + TiebaDesignSystem.Space.l
    let desiredInset = UIEdgeInsets(top: 0, left: 0, bottom: bottom, right: 0)
    if collectionView.contentInset != desiredInset {
      collectionView.contentInset = desiredInset
    }
    updateLayoutMetrics()
  }

  func updateLayoutMetrics() {
    let width = max(collectionView.bounds.width, view.bounds.width)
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
      top: TiebaDesignSystem.Space.s,
      left: inset,
      bottom: TiebaDesignSystem.Space.l,
      right: inset
    )
  }

  /// 连续列表始终单列；设置项中的单/双列偏好仍被读取保存，不再影响本页网格结构。
  var usesSingleColumnLayout: Bool { true }

  /// 加载骨架：用独立骨架（上下文区 + 最近访问栏 + 关注吧行）替换通用行。
  var isShowingSkeleton: Bool {
    guard let state = activeState, case .loading = state else { return false }
    return isLoggedIn && forums.isEmpty
  }

  /// 主题变化：重刷页面底、顶栏、刷新控件、状态 tint、欢迎区与列表色。
  func screenThemeDidChange() {
    let page = TiebaListAppearance.pageBackground
    view.backgroundColor = page
    headerContainer.backgroundColor = page
    headerHairline.backgroundColor = UIColor.separator.withAlphaComponent(0.10)
    view.tintColor = TiebaChromeTheme.current.tint
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
    welcomeView.refreshTheme()
    updateHeaderTypography()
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
    view.backgroundColor = TiebaListAppearance.pageBackground
    headerContainer.backgroundColor = TiebaListAppearance.pageBackground
    updateLayoutMetrics()
    applyList()
  }

  /// 最近访问数据/折叠态变化 → 重新配置列表项（有无/高度/胶囊由 applyList 处理）。
  func refreshHistoryHeader() {
    guard isViewLoaded else { return }
    applyList()
  }
}

private extension UIView {
  func addSubviews(_ views: UIView...) {
    for item in views { addSubview(item) }
  }
}
