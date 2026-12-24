// TiebaHomeViewController 的 布局/视图装配 分片（由 TiebaHomeViewController.swift 逐字拆出，行为与原实现完全一致）。
// 拆分纪律：只搬方法/嵌套类型；跨文件访问的 private 成员已放宽为 internal。
import UIKit

extension TiebaHomeViewController {

  // MARK: - 顶栏

  /// 顶栏装配（C3）：根屏恢复系统原生可见导航栏后，顶栏全部由宿主 `navigationItem`
  /// 承载 —— 左头像（bar item customView 复用 avatarControl）、右「一键签到 / 排序」
  /// 两个系统 item、搜索走原生 UISearchController（见上方「原生导航栏」段）。
  /// 自绘浮动玻璃行（搜索胶囊 + 两颗圆钮 + UIStackView 安装与约束块）整体删除：
  /// 它只能贴一条「假顶栏」，并且会盖住刚恢复出来的原生栏。
  func buildTopBar() {
    configureAvatarControl()
  }

  /// 头像 control 装配（幂等）。宿主在页面 viewDidLoad **之前**就会读
  /// screenLeftBarItems（TiebaRouteHostViewController.init → syncNativeScreenChrome），
  /// 所以这一步必须能脱离视图树独立执行 —— avatarBarItem 懒建时会补一次。
  func configureAvatarControl() {
    guard !didConfigureAvatarControl else { return }
    didConfigureAvatarControl = true
    // 作为 bar item 的 customView：交给自动布局按下面两条 44x44 约束定尺寸
    //（customView 若无 intrinsicContentSize 又保留 autoresizing，栏会按 0 尺寸摆）。
    avatarControl.translatesAutoresizingMaskIntoConstraints = false
    avatarView.translatesAutoresizingMaskIntoConstraints = false
    avatarView.isUserInteractionEnabled = false
    avatarControl.addSubview(avatarView)
    signedOutAvatarGlyph.image = UIImage(
      systemName: "person.crop.circle",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 25, weight: .regular)
    )
    signedOutAvatarGlyph.tintColor = TiebaHomeAccessibleColor.secondaryText
    signedOutAvatarGlyph.contentMode = .scaleAspectFit
    signedOutAvatarGlyph.isUserInteractionEnabled = false
    signedOutAvatarGlyph.translatesAutoresizingMaskIntoConstraints = false
    avatarControl.addSubview(signedOutAvatarGlyph)
    avatarControl.isAccessibilityElement = true
    avatarControl.accessibilityTraits = .button
    avatarControl.addAction(UIAction { [weak self] _ in self?.handleAvatarTap() }, for: .touchUpInside)
    NSLayoutConstraint.activate([
      avatarView.centerXAnchor.constraint(equalTo: avatarControl.centerXAnchor),
      avatarView.centerYAnchor.constraint(equalTo: avatarControl.centerYAnchor),
      avatarView.widthAnchor.constraint(equalToConstant: 38),
      avatarView.heightAnchor.constraint(equalToConstant: 38),
      signedOutAvatarGlyph.centerXAnchor.constraint(equalTo: avatarControl.centerXAnchor),
      signedOutAvatarGlyph.centerYAnchor.constraint(equalTo: avatarControl.centerYAnchor),
      signedOutAvatarGlyph.widthAnchor.constraint(equalToConstant: 28),
      signedOutAvatarGlyph.heightAnchor.constraint(equalToConstant: 28),
      avatarControl.widthAnchor.constraint(equalToConstant: 44),
      avatarControl.heightAnchor.constraint(equalToConstant: 44),
    ])
    installPressFeedback(on: avatarControl)
  }

  private static let barSymbolConfig = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
  private static let signActiveIcon = UIImage(systemName: "checkmark.seal.fill", withConfiguration: barSymbolConfig)
  private static let signIdleIcon = UIImage(systemName: "checkmark.seal", withConfiguration: barSymbolConfig)
  private static let sortLevelIcon = UIImage(systemName: "arrow.up.arrow.down", withConfiguration: barSymbolConfig)
  private static let sortNameIcon = UIImage(systemName: "textformat.abc", withConfiguration: barSymbolConfig)

  func applySignButton() {
    let signing = TiebaSignService.shared.isSigning
    signBarItem.image = signing ? Self.signActiveIcon : Self.signIdleIcon
    signBarItem.tintColor =
      signing ? TiebaChromeTheme.current.tint : TiebaHomeAccessibleColor.secondaryText
    signBarItem.accessibilityLabel = "一键签到"
    signBarItem.accessibilityValue = signing ? "签到中" : nil
    signBarItem.accessibilityHint = signing ? "正在签到" : "开始一键签到"
    sortBarItem.image = sortMode == .level ? Self.sortLevelIcon : Self.sortNameIcon
    sortBarItem.isEnabled = isLoggedIn
    sortBarItem.tintColor = TiebaHomeAccessibleColor.secondaryText
    sortBarItem.accessibilityLabel = "关注吧排序"
    sortBarItem.accessibilityValue = sortMode == .level ? "按等级" : "按名称"
    sortBarItem.accessibilityHint = isLoggedIn ? "切换排序方式" : "登录后可用"
  }

  func installPressFeedback(on control: UIControl) {
    control.addAction(UIAction { [weak self, weak control] _ in
      self?.setControlPressed(control, pressed: true)
    }, for: .touchDown)
    for event in [UIControl.Event.touchUpInside, .touchUpOutside, .touchCancel] {
      control.addAction(UIAction { [weak self, weak control] _ in
        self?.setControlPressed(control, pressed: false)
      }, for: event)
    }
  }

  func setControlPressed(_ control: UIControl?, pressed: Bool) {
    guard let control else { return }
    // 顶栏头像按压：走全仓统一的液态弹簧（TiebaLiquidAnimation 只动 layer.transform，
    // Reduce Motion 自己判；高速甩动期由 TiebaMotionWiring 闸门降级为直接落终值）。
    TiebaLiquidAnimation.press(
      control,
      isPressed: pressed,
      animated: TiebaMotionWiring.isPressFeedbackAnimated
    )
  }

  /// 搜索占位随 AX 字号切换：标准字号完整占位，AX 用短标签（原生 searchBar 宽度有限）。
  /// C3：搜索已交给原生 UISearchController，不再有自绘搜索胶囊需要重排。
  func updateTopBarTypography() {
    let accessibility = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    searchController.searchBar.placeholder = accessibility ? "搜索" : "搜吧、搜贴、搜人"
    applySignButton()
  }

  func updateHistoryMetricsForContentSize() {
    // header 内部字体均带 adjustsFontForContentSizeCategory，重排交给 flow layout。
    collectionView.collectionViewLayout.invalidateLayout()
  }

  /// 最近访问数据/折叠态变化 → 重新配置当前可见 header 并失效布局（高度变了要重排）。
  func refreshHistoryHeader() {
    historyHeaderView?.configure(recentForums: recentForums, expanded: historyExpanded)
    collectionView.collectionViewLayout.invalidateLayout()
  }

  // MARK: - 列表

  func buildList() {
    layout.scrollDirection = .vertical
    // 外边距 / 行距都是外观档的函数：卡片档 = 16 + 8（卡片浮在分组灰底上），
    // 扁平档 = 0 + 0（**通栏**，行紧贴、由行底发际线分隔）。
    layout.minimumLineSpacing = listLineSpacing
    layout.minimumInteritemSpacing = listColumnSpacing
    collectionView.translatesAutoresizingMaskIntoConstraints = false
    collectionView.backgroundColor = .clear
    collectionView.alwaysBounceVertical = true
    // 原生搜索栏聚焦时上滑列表收起键盘（避免键盘常驻遮住下半屏）。
    collectionView.keyboardDismissMode = .onDrag
    // C3：根屏导航栏可见 ⇒ 列表首行让位交给系统安全区（导航栏 + 原生搜索框高度
    // 会折进 adjustedContentInset），不再手算 safeArea.top + 52 叠两遍。
    collectionView.contentInsetAdjustmentBehavior = .automatic
    collectionView.decelerationRate = TiebaMotionSpec.Scroll.systemDecelerationRate
    collectionView.delegate = self
    collectionView.register(TiebaHomeForumCell.self, forCellWithReuseIdentifier: TiebaHomeForumCell.reuseID)
    collectionView.register(TiebaHomeStateCell.self, forCellWithReuseIdentifier: TiebaHomeStateCell.reuseID)
    collectionView.register(
      TiebaHomeHistoryHeaderView.self,
      forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
      withReuseIdentifier: TiebaHomeHistoryHeaderView.reuseID
    )
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    collectionView.refreshControl = refreshControl
    refreshControl.addTarget(self, action: #selector(handleRefreshControl), for: .valueChanged)
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
    // 首屏骨架：通用列表行（旧实现同款：row 变体、8 行）
    stateView.skeletonVariant = .row
    stateView.skeletonInsets = UIEdgeInsets(top: 8, left: 16, bottom: 24, right: 16)
    stateView.onButtonPress = { [weak self] id in
      if id == "login" {
        TiebaNavigator.shared.navigate(.login)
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
    // 欢迎区嵌在列表状态 cell 内：关掉内层滚动，由外层 collectionView 统一接管滚动。
    welcomeView.setEmbeddedInCell(true)
    collectionView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(collectionView)
    NSLayoutConstraint.activate([
      // 左右贴安全区：全屏自动内白在横屏刘海/灵动岛或分屏下会把 adjustedContentInset
      // 的左右安全区再叠进内容坐标，而 sectionInset/itemSize 按 bounds 宽算，行会整体
      // 偏移/溢出；把列表自身收进安全区后左右 adjusted 恒 0，700pt 列仍在安全区内居中。
      collectionView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      collectionView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      // 全屏穿透：列表铺到屏幕顶，内容从悬浮顶栏（玻璃件）下滚过。
      collectionView.topAnchor.constraint(equalTo: view.topAnchor),
      collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    dataSource = UICollectionViewDiffableDataSource<String, String>(
      collectionView: collectionView
    ) { [weak self] collectionView, indexPath, forumId in
      if forumId == Self.stateItemID {
        let cell = collectionView.dequeueReusableCell(
          withReuseIdentifier: TiebaHomeStateCell.reuseID,
          for: indexPath
        ) as? TiebaHomeStateCell
        if let self {
          cell?.host(self.isLoggedIn ? self.stateView : self.welcomeView)
        }
        return cell
      }
      let cell = collectionView.dequeueReusableCell(
        withReuseIdentifier: TiebaHomeForumCell.reuseID,
        for: indexPath
      ) as? TiebaHomeForumCell
      guard let self, self.displayedForums.indices.contains(indexPath.item) else { return cell }
      let forum = self.displayedForums[indexPath.item]
      cell?.configure(
        forum: forum,
        showsHairline: self.usesSingleColumnLayout && TiebaListAppearance.isFlat
      )
      cell?.onUnfollow = { [weak self] in self?.confirmUnfollow(forum) }
      if self.entrancePending { cell?.playEntrance(index: indexPath.item) }
      return cell
    }
    collectionView.dataSource = dataSource
    // 最近访问 = 第一个可滚 section header（原固定区域 92pt 全部让给内容）。
    dataSource?.supplementaryViewProvider = { [weak self] collectionView, kind, indexPath in
      guard kind == UICollectionView.elementKindSectionHeader, let self else { return nil }
      guard let header = collectionView.dequeueReusableSupplementaryView(
        ofKind: kind,
        withReuseIdentifier: TiebaHomeHistoryHeaderView.reuseID,
        for: indexPath
      ) as? TiebaHomeHistoryHeaderView else { return nil }
      header.onToggle = { [weak self] in self?.toggleHistory() }
      header.onOpenForum = { [weak self] name in
        TiebaSceneHaptics.fire("press")
        self?.openForum(name)
      }
      header.configure(recentForums: self.recentForums, expanded: self.historyExpanded)
      self.historyHeaderView = header
      return header
    }
    updateLayoutMetrics()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // C3：系统栏可见后，顶部让位只有**一个口径** —— 系统安全区。导航栏与原生搜索框
    // 的高度由 contentInsetAdjustmentBehavior = .automatic 自动折进
    // adjustedContentInset；这里再手算 safeArea.top + 52 就是叠两遍（首行被推空）。
    // 只补底部 20pt 呼吸（底部安全区同样由系统自动加）。
    let desiredInset = UIEdgeInsets(top: 0, left: 0, bottom: 20, right: 0)
    if collectionView.contentInset != desiredInset {
      collectionView.contentInset = desiredInset
    }
    updateLayoutMetrics()
  }

  /// 尺寸变化只失效布局：全量 reloadData 会与 diffable dataSource 的快照应用
  /// 打架（每次出现都整屏重载）。iPad 超过可读宽度时左右外边距一并居中。
  func updateLayoutMetrics() {
    let width = collectionView.bounds.width > 0 ? collectionView.bounds.width : view.bounds.width
    let insets = sectionInsets(for: width)
    let size = itemSize(for: width)
    var changed = false
    if layout.sectionInset != insets {
      layout.sectionInset = insets
      changed = true
    }
    if layout.itemSize != size {
      layout.itemSize = size
      changed = true
    }
    if changed { layout.invalidateLayout() }
  }

  /// 列表左右外边距下限：原生 insetGrouped 观感 —— 单列 16（单块大白组 + 发际线 60pt 缩进），
  /// 双列 12（把省下的 8pt 还给两列吧名）。
  var listHorizontalInset: CGFloat { usesSingleColumnLayout ? 16 : 12 }
  /// 生效外边距：宽屏（iPad）按 TiebaLayout.maxContentWidth 居中，窄屏保留下限。
  func effectiveHorizontalInset(for width: CGFloat) -> CGFloat {
    TiebaLayout.columnInset(for: width, minimum: listHorizontalInset)
  }
  func sectionInsets(for width: CGFloat) -> UIEdgeInsets {
    let inset = effectiveHorizontalInset(for: width)
    return UIEdgeInsets(
      top: TiebaListAppearance.isFlat ? 0 : 8,
      left: inset,
      bottom: 24,
      right: inset
    )
  }
  /// 双列列距：8pt（改前 4pt 挤在一起、且按 .fill 半像素算宽会溢出错位）。
  var listColumnSpacing: CGFloat { usesSingleColumnLayout ? 0 : 8 }
  /// 行间距：扁平高密度列表行紧贴，由行底发际线分隔。
  var listLineSpacing: CGFloat { TiebaListAppearance.isFlat ? 0 : 8 }

  /// AX 大字号强制单列：两列时名字/关注数没有足够宽度，会互相挤压。
  var usesSingleColumnLayout: Bool {
    isSingleColumn || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
  }

  func itemSize(for width: CGFloat) -> CGSize {
    let available = max(width - effectiveHorizontalInset(for: width) * 2, 0)
    let nameLine = ceil(TiebaSimpleText.font(size: 15, weight: .semibold).lineHeight)
    let metaLine = ceil(TiebaSimpleText.font(size: 12, weight: .regular).lineHeight)
    let nameLines: CGFloat = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 2 : 1
    let textHeight = nameLine * nameLines + 2 + metaLine
    if usesSingleColumnLayout {
      // 单列 52pt 高密度行（34pt 吧徽 + 15pt semibold 吧名 + 12pt 副文），首屏 11–12 个吧。
      return CGSize(width: available.rounded(.down), height: max(52, textHeight + 16))
    }
    // 双列：宽度按容器整数拆分（floor 半像素 = 改前 .fill 溢出错位的根因）。
    let column = max(((available - listColumnSpacing) / 2).rounded(.down), 0)
    return CGSize(width: column, height: max(52, textHeight + 16))
  }

  /// 主题变化：重刷页面底、刷新控件、顶栏/状态 tint 与已缓存卡面材质，再重配列表色。
  func screenThemeDidChange() {
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    searchController.searchBar.tintColor = TiebaChromeTheme.current.tint
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
    welcomeView.refreshTheme()
    applySignButton()
    for case let cell as TiebaHomeForumCell in collectionView.visibleCells {
      cell.invalidateTheme()
    }
    // 清掉内容指纹，让 applyList 重配所有在屏吧行（卡面/发际线/文字色跟主题）。
    lastAppliedForumSignatures = [:]
    applyAppearance()
    refreshHistoryHeader()
    signGlowView?.backgroundColor = TiebaChromeTheme.current.tint.withAlphaComponent(0.18)
  }

  /// 结束刷新并把程序化拉出的刷新偏移收回静止位（用户手拖时交给橡皮筋自己回）。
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

  /// 外观档落地：TiebaListAppearance.pageBackground 页面 + 列表外边距 / 行距 + 整表重配。
  /// 幂等，可重复调用。
  func applyAppearance() {
    view.backgroundColor = TiebaListAppearance.pageBackground
    layout.minimumLineSpacing = listLineSpacing
    layout.minimumInteritemSpacing = listColumnSpacing
    updateLayoutMetrics()
    applyList()
  }

  /// 首屏入场：只由首批 cell 界定（原 0.6s 时间窗口已删）——批次边界 =
  /// 首个布局趟的 willDisplay 全部走完（下个 runloop 清标志）。
  func startEntrance() {
    guard !entranceDone else { return }
    entranceDone = true
    entrancePending = true
  }
}
