// 吧页布局与状态面：状态视图/骨架页头、FAB 装配与呈现动画、内边距/调色/偏好应用
// （原 TiebaForumViewController.swift 拆分而来，函数体逐字节搬运，仅把 private 放宽为
// internal，行为不变）。
import UIKit

extension TiebaForumViewController {
  // MARK: - 状态

  enum State {
    case loading
    case empty
    case error(String)
    /// 路由缺少必要身份（吧名/吧 ID）：重试不会改变结果，不提供无意义的重试键。
    case unavailable(String)
  }

  func showState(_ state: State) {
    if case .unavailable(let message) = state {
      if pagingBuilt {
        pagingView.isHidden = true
        boardsBar.isHidden = true
      }
      stateView.state = .custom(
        image: "exclamationmark.triangle",
        text: "无法打开",
        secondary: message,
        buttons: []
      )
      stateView.isHidden = false
      removeStateHeader()
      return
    }
    // 分页就绪后不再用全屏状态页盖住吧头/吸顶栏（否则板块切不了）：
    // 每个板块自己的覆盖层显示骨架/空态/错误重试，切板块仍有可见内容。
    if pagingBuilt {
      guard boards.indices.contains(currentTab) else { return }
      switch state {
      case .loading:
        applyBoardState(for: currentTab)
      case .empty:
        boardLoaded.insert(currentTab)
        boardErrors.removeValue(forKey: currentTab)
        applyBoardState(for: currentTab)
      case .error(let message):
        boardErrors[currentTab] = message
        boardLists[currentTab]?.content.footerState = .retry
        applyBoardState(for: currentTab)
      case .unavailable:
        break
      }
      return
    }
    switch state {
    case .loading:
      stateView.applyListState(.loading)
    case .empty:
      stateView.applyListState(
        .empty(image: "tray", title: "暂无帖子", subtitle: "这个吧还没有帖子", refresh: true)
      )
    case .error(let message):
      stateView.applyListState(.error(message))
    case .unavailable:
      break
    }
    stateView.isHidden = false
    // 空态仍要看到吧名片/分段（旧实现 ListHeaderComponent + EmptyState 同形）。
    if case .empty = state {
      installStateHeader()
    } else {
      removeStateHeader()
    }
  }

  func showList() {
    if pagingBuilt {
      stateView.isHidden = true
      removeStateHeader()
      pagingView.isHidden = false
      boardsBar.isHidden = false
      return
    }
    stateView.isHidden = true
  }

  func installStateHeader() {
    if stateHeader == nil {
      let header = TiebaForumHeaderView(spec: headerSpec())
      header.onAction = { [weak self] action, payload in
        self?.handleHeaderAction(action, payload)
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
      header.onIntroChange = { [weak self] in self?.updateHeader() }
      header.onIdentityLayout = { [weak self, weak header] in
        guard let self else { return }
        _ = header?.updateIdentity(in: self.view)
      }
      headerHeightNeedsUpdate = true
      view.setNeedsLayout()
    }
    stateHeader?.applyPalette(currentHeaderPalette)
    stateHeaderHost.isHidden = false
  }

  func removeStateHeader() {
    stateHeaderHost.isHidden = true
    guard stateHeader != nil else { return }
    stateHeader?.removeFromSuperview()
    stateHeader = nil
    stateHeaderHeight?.constant = 0
  }

  func message(from error: Error) -> String {
    TiebaErrorCopy.message(for: error)
  }

  // MARK: - FAB

  func setupFab() {
    applyFabConfiguration()
    fab.addAction(UIAction { [weak self] _ in self?.handleFabPress() }, for: .touchUpInside)
    fab.addTarget(self, action: #selector(fabTouchDown), for: [.touchDown, .touchDragEnter])
    fab.addTarget(
      self,
      action: #selector(fabTouchUp),
      for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
    )
    // C3：iPad + 触控板/鼠标悬停时给一圈圆形指针高亮。
    fabPointer = TiebaPointerInteraction(view: fab, style: .circle(nil))
  }

  func applyFabConfiguration() {
    // 降低存在感：圆形 + 单色中性表面 + 发丝描边，无玻璃/无投影/无强材质。
    var config = UIButton.Configuration.filled()
    config.cornerStyle = .capsule
    config.image = UIImage(
      systemName: fabFunction == "back_to_top" ? "arrow.up" : "arrow.clockwise",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
    )
    let foreground = TiebaChromeTheme.current.labelColor
    config.baseForegroundColor = foreground
    config.baseBackgroundColor = TiebaDesignSystem.Surface.color(.secondary)
    config.background.strokeColor = TiebaForumSurface.hairlineColor
    config.background.strokeWidth = 1 / max(fab.traitCollection.displayScale, 1)
    config.contentInsets = .zero
    fab.tintColor = foreground
    fab.backgroundColor = .clear
    fab.configuration = config
    fab.layer.shadowOpacity = 0
    fab.layer.shadowRadius = 0
    fab.layer.shadowOffset = .zero
    fab.layer.shadowPath = nil
    fab.accessibilityLabel = fabFunction == "back_to_top" ? "回到顶部" : "刷新"
    fab.accessibilityHint = fabFunction == "back_to_top" ? "回到列表顶部" : "刷新当前分段"
  }

  func setFabPresentation(scale: CGFloat, animated: Bool, spring: Bool) {
    let translation: CGFloat = fabHidden ? 120 : 0
    let target = CATransform3DConcat(
      CATransform3DMakeScale(scale, scale, 1),
      CATransform3DMakeTranslation(0, translation, 0)
    )
    let key = "tieba.fab.presentation"
    guard animated, TiebaReduceMotion.allowsDecorations else {
      fab.layer.removeAnimation(forKey: key)
      fab.layer.transform = target
      return
    }
    if spring {
      TiebaInteractiveMotion.springTransform(fab, to: target, key: key)
      return
    }
    let from = fab.layer.presentation()?.transform ?? fab.layer.transform
    fab.layer.removeAnimation(forKey: key)
    fab.layer.transform = target
    let animation = CABasicAnimation(keyPath: "transform")
    animation.fromValue = NSValue(caTransform3D: from)
    animation.toValue = NSValue(caTransform3D: target)
    animation.duration = TiebaAnimationDuration.microFeedback
    animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
    TiebaAnimationFrameRate.align(animation, to: fab)
    fab.layer.add(animation, forKey: key)
  }

  func revealFabIfHidden(animated: Bool = true) {
    guard fabHidden, fabFunction != "hide", fab.isHidden == false else { return }
    fabHidden = false
    fab.isUserInteractionEnabled = true
    fab.accessibilityElementsHidden = false
    fab.isAccessibilityElement = true
    setFabPresentation(scale: 1, animated: animated, spring: false)
  }

  func hideFabIfVisible(animated: Bool = true) {
    guard fabFunction != "hide", fab.isHidden == false, fabHidden == false else { return }
    fabHidden = true
    // 藏出屏幕后同步退出命中/读屏焦点，避免 VoiceOver 仍聚焦到屏外按钮。
    fab.isUserInteractionEnabled = false
    fab.accessibilityElementsHidden = true
    fab.isAccessibilityElement = false
    setFabPresentation(scale: 1, animated: animated, spring: false)
  }

  /// 刷新符号转一圈：只在 FAB 刷新入口触发，不改滚动路径；Reduce Motion 下不动。
  func animateRefreshGlyph() {
    guard TiebaReduceMotion.allowsDecorations, let icon = fab.imageView else { return }
    icon.layer.removeAnimation(forKey: "tieba.fab.refresh")
    let animation = CABasicAnimation(keyPath: "transform.rotation.z")
    animation.fromValue = 0
    animation.toValue = CGFloat.pi * 2
    animation.duration = TiebaAnimationDuration.largeSlide
    animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    TiebaAnimationFrameRate.align(animation, to: icon)
    icon.layer.add(animation, forKey: "tieba.fab.refresh")
  }

  // MARK: - 生命周期（布局 / 外观 / 偏好）

  /// 右下 FAB 可见时给列表底部留出的让位高度；FAB 固定隐藏时只留紧凑内白。
  var fabBottomClearance: CGFloat {
    fabFunction == "hide" ? 20 : 78
  }

  func applyInsets() {
    lastLayoutSafeAreaInsets = view.safeAreaInsets
    guard pagingBuilt else { return }
    // 吧页通栏：pagingView 铺满全屏（含状态栏/导航栏背后），由主表 contentInset.top
    // 把初始页头放到安全区下方；滚上去后页头/正文从导航栏背后穿过。
    // JXPagingView 在 pinSectionHeaderVerticalOffset == 0 时不会清 mainTableView.contentInset。
    let safeTop = max(view.safeAreaInsets.top, 0)
    let main = pagingView.mainTableView
    pagingView.pinSectionHeaderVerticalOffset = 0
    pagingView.mainTableHeaderCollapseInsetTop = safeTop
    let oldTop = main.contentInset.top
    if abs(oldTop - safeTop) > 0.5 {
      let collapsedDistance = max(main.contentOffset.y + oldTop, 0)
      main.contentInset.top = safeTop
      setMainTableOffsetY(collapsedDistance - safeTop)
    }
    // 右下 FAB（50pt，距安全区底 12pt）会压住末行操作栏：给列表底部留出
    // 让位高度；FAB 设为隐藏时恢复紧凑内白。
    let fabClearance = fabBottomClearance
    let bottomInset = view.safeAreaInsets.bottom + fabClearance
    let topInset = boardListTopContentInset
    let indicatorInsets = UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
    for board in boardLists.values {
      // 子列表全屏出血：滚动视图从屏幕顶开始（内容可从导航栏/吸顶栏背后穿过），
      // 顶部用真实 contentInset.top 让出安全区 + 吸顶板块栏高度，首行停在吸顶栏下方。
      board.content.contentInsetTop = topInset
      board.content.contentInsetBottom = bottomInset
      board.contentTopInset = topInset
      if board.content.collectionView.verticalScrollIndicatorInsets != indicatorInsets {
        board.content.collectionView.verticalScrollIndicatorInsets = indicatorInsets
      }
    }
    updateCompactTitleVisibility()
  }

  /// 子列表顶部内容内缩 = 安全区顶 + 吸顶板块栏高度。
  var boardListTopContentInset: CGFloat {
    let safeTop = max(view.safeAreaInsets.top, 0)
    let barHeight = max(CGFloat(Int(boardsBar.preferredHeight.rounded())), 1)
    return safeTop + barHeight
  }

  /// 主色跟导航壳的主题（自定义主题的强调色与底栏一致；其余为默认语义色）。
  /// 主题变化（含跟随系统时的实时切换）→ 重取主题重刷自绘色（页面底色/列表色板/页头）。
  func screenThemeDidChange() {
    applyPalette()
  }

  func applyPalette() {
    // 统一连续页面表面：Hero / 吸顶板块栏 / 帖子流 / 骨架共用同一页面底。
    let pageBackground = TiebaForumSurface.pageBackground
    view.backgroundColor = pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    var palette = TiebaChromePalette.listPalette()
    palette.base.card = TiebaAccessibleColors.elevatedSurface
    palette.base.chip = .secondarySystemFill
    palette.base.onChip = TiebaAccessibleColors.metadata
    currentPalette = palette
    let dark = TiebaChromeTheme.current.dark
    var headerPalette = palette
    // 页头关注按钮以 primary 作实心填充 + onTint 前景；暗色主题强调色偏亮
    // （如 #60A5FA），白字对比不足，因此在暗色下把页头填充色压到白字 ≥4.5:1。
    headerPalette.base.primary = Self.accessibleHeaderPrimary(
      palette.base.primary,
      dark: dark
    )
    currentHeaderPalette = headerPalette
    for board in boardLists.values {
      board.content.palette = palette
      // 扁平档容器表面按旧主题底色烘焙；主题切换后重刷容器与在屏行，再把容器
      // 置透明让页面底透出来（连续阅读面由页面统一承托）。
      board.content.refreshVisibleRowsSurface()
      clearBoardListSurface(board.content)
      board.stateView.backgroundColor = pageBackground
      board.stateView.isDark = dark
      board.pinnedHeader.applyPalette(palette)
    }
    // 板块列表自身的 listAppearance 观察者可能晚于页面观察者回调，异步再收一次透明，
    // 保证切到旧「扁平」档后容器也不会回铺不透明底（页面底由外层统一承托）。
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      for board in self.boardLists.values { self.clearBoardListSurface(board.content) }
    }
    pagingHeader?.applyPalette(headerPalette)
    // 吸顶二级板块栏：浅品牌选中底 + 品牌文字，未选中中性次级文字，底透明。
    boardsBar.applyColors(
      chip: .secondarySystemFill,
      onChip: palette.base.onChip,
      accent: palette.base.primary
    )
    pinHeaderHost.backgroundColor = .clear
    stateView.backgroundColor = pageBackground
    stateView.isDark = dark
    stateHeaderHost.backgroundColor = .clear
    fab.tintColor = TiebaChromeTheme.current.labelColor
    applyFabConfiguration()
    // pagingView 是 lazy：分页器装好前这里不要碰它，否则 viewDidLoad 的 applyPalette
    // 就会提前构造 JXPagingView（此时页头/板块子页都还没装配好）。
    if pagingBuilt {
      pagingView.mainTableView.backgroundColor = .clear
      pagingView.backgroundColor = .clear
    }
    stateHeader?.applyPalette(headerPalette)
  }

  /// 列表容器透明：分组页面底由外层视图绘制，卡片行自己画 16pt 圆角表面。
  func clearBoardListSurface(_ content: TiebaKindListContentView) {
    content.backgroundColor = .clear
    content.isOpaque = false
    content.collectionView.backgroundColor = .clear
    content.collectionView.isOpaque = false
  }

  /// 暗色下把作为填充色的主题主色压深，直到白字对比度 ≥4.5:1（保持色相）。
  private static func accessibleHeaderPrimary(_ color: UIColor, dark: Bool) -> UIColor {
    guard dark else { return color }
    let traits = UITraitCollection(userInterfaceStyle: .dark)
    let resolved = color.resolvedColor(with: traits)
    if TiebaChromeTheme.contrastRatio(.white, resolved) >= 4.6 { return resolved }
    var r: CGFloat = 0
    var g: CGFloat = 0
    var b: CGFloat = 0
    var a: CGFloat = 1
    guard resolved.getRed(&r, green: &g, blue: &b, alpha: &a) else { return resolved }
    for step in 1...20 {
      let factor = 1 - CGFloat(step) / 20
      let candidate = UIColor(
        red: r * factor,
        green: g * factor,
        blue: b * factor,
        alpha: a
      )
      if TiebaChromeTheme.contrastRatio(.white, candidate) >= 4.6 {
        return candidate
      }
    }
    return .black
  }

  /// 页面级偏好（原生只读，见 docs/native-migration-plan.md「过渡期共享偏好」）。
  func applyPreferences() {
    fabFunction = TiebaPreferenceSnapshot.string("forumFabFunction") ?? "refresh"
    let hidesFab = fabFunction == "hide"
    let wasHiddenByPreference = fab.isHidden
    fab.isHidden = hidesFab
    applyFabConfiguration()
    fabPressActive = false
    fabDirectionGate = TiebaScrollDirectionGate()
    if hidesFab {
      fabHidden = true
      fab.isUserInteractionEnabled = false
      fab.accessibilityElementsHidden = true
      fab.isAccessibilityElement = false
      setFabPresentation(scale: 0.92, animated: false, spring: false)
    } else {
      // 近顶部默认隐藏：只有当前滚动已较深才允许出现，不在页首露头。
      let shouldShow = pagingBuilt && combinedScrollOffsetY() >= fabRevealThreshold()
      let shouldHide = !shouldShow
      let changed = fabHidden != shouldHide
      fabHidden = shouldHide
      fab.isUserInteractionEnabled = !shouldHide
      fab.accessibilityElementsHidden = shouldHide
      fab.isAccessibilityElement = !shouldHide
      setFabPresentation(
        scale: 1,
        animated: changed && !wasHiddenByPreference,
        spring: false
      )
    }
    // 帖子/吧内帖子/楼中楼固定骨架→内容一次性落地：行级入场在此三页关闭。
    for board in boardLists.values { board.content.entranceAnimationEnabled = false }
    if pagingBuilt { applyInsets() }
  }
}
