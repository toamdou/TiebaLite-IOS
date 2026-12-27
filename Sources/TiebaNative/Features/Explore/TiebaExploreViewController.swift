// 分区栏直接承担页首导航。四段内容懒挂载并独立保留滚动位置。
import UIKit

final class TiebaExploreViewController: UIViewController, TiebaTabReselectable, TiebaNativeScreen {
  private let segmented = TiebaExploreNativeSegments(titles: ["推荐", "关注", "热榜", "广场"])
  private let pagerScrollView = UIScrollView()
  private var pageSlots: [UIView] = []

  private let headerContainer = UIView()

  private let personalized = TiebaExploreFeedViewController(segment: .personalized)
  private let concern = TiebaExploreFeedViewController(segment: .concern)
  private let hot = TiebaHotListViewController()
  private let square = TiebaSquareViewController()
  private lazy var segments: [UIViewController] = [personalized, concern, hot, square]
  private var typographyObservation: TiebaPreferenceObservation?

  private var activeIndex = 0
  private var lastPagerSize: CGSize = .zero
  private var isProgrammaticPageScroll = false
  private var pagingByHand = false
  private var settleFallback: Task<Void, Never>?
  /// 最近一次真正通知「已可见」的页：打断后落回原页/落到目标页都能正确补通知。
  private var lastNotifiedPageIndex = 0

  private var headerHeight: CGFloat { segmented.intrinsicContentSize.height }
  /// Dynamic Type 登记：字号档变化时更新分段高度与子页顶部 inset。
  private var contentSizeRegistration: UITraitChangeRegistration?

  var screenPrefersNavigationBarHidden: Bool { true }
  var screenTitle: String? { "" }

  func screenPrimaryScrollView() -> UIScrollView? {
    let page = segments[lastNotifiedPageIndex]
    guard page.isViewLoaded else { return nil }
    if let feed = page as? TiebaExploreFeedViewController { return feed.list.collectionView }
    if page === hot { return hot.collectionView }
    return square.visibleScrollView
  }

  private func syncScrollView() {
    let settled = !isProgrammaticPageScroll && !pagingByHand
    if settled {
      settleFallback?.cancel()
      settleFallback = nil
    }
    for (index, slot) in pageSlots.enumerated() {
      slot.accessibilityElementsHidden = !settled || index != lastNotifiedPageIndex
      slot.isUserInteractionEnabled = settled && index == lastNotifiedPageIndex
    }
    guard let scroll = screenPrimaryScrollView() else { return }
    for feed in [personalized, concern] where feed.isViewLoaded {
      feed.list.collectionView.scrollsToTop = settled && scroll === feed.list.collectionView
    }
    if hot.isViewLoaded { hot.collectionView.scrollsToTop = settled && scroll === hot.collectionView }
    square.updateScrollsToTop(active: settled && segments[lastNotifiedPageIndex] === square)
    // 分段悬在当前纵向列表上方。横滑完成时同步切换系统边缘的跟踪对象。
    if #available(iOS 26.0, *) {
      let edge = headerContainer.interactions.compactMap { $0 as? UIScrollEdgeElementContainerInteraction }.first
        ?? UIScrollEdgeElementContainerInteraction()
      if edge.view == nil {
        edge.edge = .top
        headerContainer.addInteraction(edge)
      }
      if edge.scrollView !== scroll { edge.scrollView = scroll }
    }
    setContentScrollView(scroll, for: .top)
    setContentScrollView(scroll, for: .bottom)
    TiebaChrome.markChromeDirty()
    parent?.viewIfLoaded?.setNeedsLayout()
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaForumSurface.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint

    setupPager()
    square.onVisibleScrollChange = { [weak self] in self?.syncScrollView() }
    setupFixedChrome()
    attachChildIfNeeded(at: 0)
    updateChildInsets()
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (controller: TiebaExploreViewController, _: UITraitCollection) in
      controller.segmented.applyTheme()
      controller.view.setNeedsLayout()
      controller.updateChildInsets()
    }
    typographyObservation = TiebaPreferenceChange.observe(keys: [
      TiebaTypography.bodySizeKey,
      TiebaTypography.uiSizeKey,
      TiebaTypography.followsBodyKey,
    ]) { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.segmented.applyTheme()
        self.updateChildInsets()
      }
    }
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    updateChildInsets()
    view.setNeedsLayout()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    view.bringSubviewToFront(headerContainer)
    layoutPagerIfNeeded()
    updateChildInsets()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if (pagingByHand || isProgrammaticPageScroll), !pagerScrollView.isDragging,
       !pagerScrollView.isDecelerating {
      isProgrammaticPageScroll = false
      pagerScrollView.setContentOffset(pagerScrollView.contentOffset, animated: false)
      commitSettledPage()
    }
    syncScrollView()
    if let feed = segments[lastNotifiedPageIndex] as? TiebaExploreFeedViewController {
      feed.handleFocus()
    } else if let hot = segments[lastNotifiedPageIndex] as? TiebaHotListViewController {
      hot.handleFocus()
    }
    #if DEBUG
    if ProcessInfo.processInfo.environment["TIEBA_UI_AUTO_REFRESH"] == "1" {
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
        self?.tabReselected()
      }
    }
    #endif
  }

  // MARK: - 外部协议

  func tabReselected() {
    guard !isProgrammaticPageScroll, !pagerScrollView.isDragging, !pagerScrollView.isDecelerating else { return }
    (segments[lastNotifiedPageIndex] as? TiebaTabReselectable)?.tabReselected()
  }

  func screenThemeDidChange() {
    view.backgroundColor = TiebaForumSurface.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    segmented.applyTheme()
    applySegmentSurface()
    updateChildInsets()
    for child in segments where child.parent === self {
      if let feed = child as? TiebaExploreFeedViewController {
        feed.screenThemeDidChange()
      } else if let hot = child as? TiebaHotListViewController {
        hot.screenThemeDidChange()
      }
    }
    square.screenThemeDidChange()
  }

  // MARK: - 装配

  private func setupPager() {
    pagerScrollView.isPagingEnabled = true
    pagerScrollView.showsHorizontalScrollIndicator = false
    pagerScrollView.showsVerticalScrollIndicator = false
    pagerScrollView.bounces = true
    pagerScrollView.alwaysBounceVertical = false
    pagerScrollView.alwaysBounceHorizontal = true
    pagerScrollView.isDirectionalLockEnabled = true
    pagerScrollView.scrollsToTop = false
    pagerScrollView.contentInsetAdjustmentBehavior = .never
    pagerScrollView.delegate = self
    pagerScrollView.panGestureRecognizer.addTarget(self, action: #selector(pagerPanChanged(_:)))
    pagerScrollView.backgroundColor = .clear
    pagerScrollView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(pagerScrollView)

    pageSlots = segments.map { _ in
      let slot = UIView()
      slot.backgroundColor = .clear
      pagerScrollView.addSubview(slot)
      return slot
    }

    NSLayoutConstraint.activate([
      pagerScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      pagerScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      pagerScrollView.topAnchor.constraint(equalTo: view.topAnchor),
      pagerScrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
  }

  private func applySegmentSurface() {
    if #available(iOS 26.0, *) {
      headerContainer.backgroundColor = .clear
    } else {
      headerContainer.backgroundColor = TiebaForumSurface.pageBackground
    }
  }

  private func setupFixedChrome() {
    applySegmentSurface()
    headerContainer.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(headerContainer)
    segmented.onSelect = { [weak self] index in self?.scrollToPage(index, animated: true) }
    headerContainer.addSubview(segmented)

    // iPad 内容列居中（≤ 700pt），iPhone 左右 16pt 边距。
    let columnFill = segmented.widthAnchor.constraint(
      equalTo: view.safeAreaLayoutGuide.widthAnchor, constant: -TiebaDesignSystem.Space.m * 2)
    columnFill.priority = UILayoutPriority(999)

    NSLayoutConstraint.activate([
      headerContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      headerContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      headerContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      segmented.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
      segmented.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - TiebaDesignSystem.Space.m * 2),
      columnFill,
      segmented.topAnchor.constraint(equalTo: headerContainer.topAnchor),
      segmented.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor),
    ])
  }

  private func layoutPagerIfNeeded() {
    let size = pagerScrollView.bounds.size
    guard size.width > 0, size.height > 0, size != lastPagerSize else { return }
    if pagingByHand, lastPagerSize.width > 0 {
      activeIndex = nearestPage(width: lastPagerSize.width)
      attachChildIfNeeded(at: activeIndex)
    }
    lastPagerSize = size
    if isProgrammaticPageScroll || pagingByHand {
      pagerScrollView.setContentOffset(pagerScrollView.contentOffset, animated: false)
      isProgrammaticPageScroll = false
      pagingByHand = false
    }
    pagerScrollView.contentSize = CGSize(
      width: size.width * CGFloat(segments.count),
      height: size.height
    )
    for (index, slot) in pageSlots.enumerated() {
      slot.frame = CGRect(
        x: CGFloat(index) * size.width,
        y: 0,
        width: size.width,
        height: size.height
      )
    }
    let targetOffsetX = CGFloat(activeIndex) * size.width
    if abs(pagerScrollView.contentOffset.x - targetOffsetX) > 0.5 {
      pagerScrollView.setContentOffset(CGPoint(x: targetOffsetX, y: 0), animated: false)
    }
    segmented.finishScrollTracking(at: activeIndex)
    if lastNotifiedPageIndex != activeIndex {
      notifyPageBecameVisible(at: activeIndex, previous: lastNotifiedPageIndex)
    } else {
      syncScrollView()
    }
  }

  private func updateChildInsets() {
    let inset = view.safeAreaInsets.top + headerHeight
    for child in segments where child.parent === self {
      if let feed = child as? TiebaExploreFeedViewController {
        feed.chromeTopInset = inset
      } else if let hot = child as? TiebaHotListViewController {
        hot.chromeTopInset = inset
      } else if let square = child as? TiebaSquareViewController {
        square.chromeTopInset = inset
      }
    }
  }

  // MARK: - 分段切换与子页懒挂载

  override var keyCommands: [UIKeyCommand]? {
    let previous = UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: [.command, .alternate],
      action: #selector(previousSection))
    previous.discoverabilityTitle = "上一个动态分区"
    let next = UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: [.command, .alternate],
      action: #selector(nextSection))
    next.discoverabilityTitle = "下一个动态分区"
    return (super.keyCommands ?? []) + [previous, next]
  }

  @objc private func previousSection() { scrollToPage(activeIndex - 1, animated: true) }
  @objc private func nextSection() { scrollToPage(activeIndex + 1, animated: true) }

  private func scrollToPage(_ index: Int, animated: Bool) {
    guard segments.indices.contains(index), !pagerScrollView.isDragging else { return }
    // UIKit 的滚动动画逐帧更新真实偏移。反向点按和手势都从这一帧接手。
    let start = pagerScrollView.contentOffset
    isProgrammaticPageScroll = false
    pagingByHand = false
    pagerScrollView.setContentOffset(start, animated: false)
    attachChildIfNeeded(at: index)
    activeIndex = index
    let width = pagerScrollView.bounds.width
    let target = CGPoint(x: CGFloat(index) * width, y: 0)
    let distance = abs(target.x - start.x)
    isProgrammaticPageScroll = animated && distance > 0.5 && distance <= width + 0.5
      && !TiebaReduceMotion.isEnabled && view.window != nil
    if isProgrammaticPageScroll {
      syncScrollView()
      scheduleSettleFallback()
      pagerScrollView.setContentOffset(target, animated: true)
    } else {
      pagerScrollView.setContentOffset(target, animated: false)
      segmented.finishScrollTracking(at: index)
      notifyPageBecameVisible(at: index, previous: lastNotifiedPageIndex)
    }
  }

  private func attachChildIfNeeded(at index: Int) {
    guard segments.indices.contains(index), pageSlots.indices.contains(index) else { return }
    let child = segments[index]
    guard child.parent !== self else { return }
    let slot = pageSlots[index]
    slot.accessibilityElementsHidden = pagingByHand || isProgrammaticPageScroll || index != lastNotifiedPageIndex
    slot.isUserInteractionEnabled = !pagingByHand && !isProgrammaticPageScroll && index == lastNotifiedPageIndex
    addChild(child)
    child.view.translatesAutoresizingMaskIntoConstraints = false
    slot.addSubview(child.view)
    NSLayoutConstraint.activate([
      child.view.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
      child.view.trailingAnchor.constraint(equalTo: slot.trailingAnchor),
      child.view.topAnchor.constraint(equalTo: slot.topAnchor),
      child.view.bottomAnchor.constraint(equalTo: slot.bottomAnchor),
    ])
    child.didMove(toParent: self)

    let inset = view.safeAreaInsets.top + headerHeight
    if let feed = child as? TiebaExploreFeedViewController {
      feed.chromeTopInset = inset
      feed.list.collectionView.scrollsToTop = slot.isUserInteractionEnabled
      feed.onChromeScrollChange = nil
    } else if let hot = child as? TiebaHotListViewController {
      hot.chromeTopInset = inset
      hot.collectionView.scrollsToTop = slot.isUserInteractionEnabled
      hot.onChromeScrollChange = nil
    } else if let square = child as? TiebaSquareViewController {
      square.chromeTopInset = inset
    }
  }

  private func notifyPageBecameVisible(at index: Int, previous: Int) {
    guard segments.indices.contains(index) else { return }
    lastNotifiedPageIndex = index
    syncScrollView()
    notifyBecameVisible(at: index, previous: previous)
  }

  private func notifyBecameVisible(at index: Int, previous: Int) {
    guard segments.indices.contains(index) else { return }
    if let feed = segments[index] as? TiebaExploreFeedViewController {
      feed.handleBecameVisible()
      if index != previous { feed.handleFocus() }
    } else if let hot = segments[index] as? TiebaHotListViewController {
      hot.handleBecameVisible()
      if index != previous { hot.handleFocus() }
    }
    if index != previous {
      TiebaSceneHaptics.fire("segment")
      view.setNeedsLayout()
    }
  }
}

// MARK: - UIScrollViewDelegate（120Hz 横向分页跟手联动）

extension TiebaExploreViewController: UIScrollViewDelegate {
  private func nearestPage(width: CGFloat) -> Int {
    min(max(Int((pagerScrollView.contentOffset.x / width).rounded()), 0), segments.count - 1)
  }

  // 系统取消手势或中断滚动动画时可能没有结束回调。只收尾最新一次切页。
  private func scheduleSettleFallback() {
    settleFallback?.cancel()
    settleFallback = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
      guard let self, !Task.isCancelled else { return }
      let pager = self.pagerScrollView
      if pager.isDragging || (self.pagingByHand && pager.isDecelerating) {
        self.scheduleSettleFallback()
        return
      }
      self.isProgrammaticPageScroll = false
      pager.setContentOffset(pager.contentOffset, animated: false)
      self.commitSettledPage()
    }
  }

  @objc private func pagerPanChanged(_ pan: UIPanGestureRecognizer) {
    guard pagingByHand, pan.state == .cancelled || pan.state == .failed else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.pagingByHand, !self.pagerScrollView.isDecelerating else { return }
      self.commitSettledPage()
    }
  }

  func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
    guard scrollView === pagerScrollView else { return }
    isProgrammaticPageScroll = false
    activeIndex = lastNotifiedPageIndex
    pagingByHand = true
    scheduleSettleFallback()
    syncScrollView()
  }

  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    guard scrollView === pagerScrollView else { return }
    let width = scrollView.bounds.width
    guard width > 0 else { return }
    let progress = scrollView.contentOffset.x / width
    segmented.setScrollProgress(progress)

    // 跨过边界时按需懒挂载即将入屏的分段。
    let low = Int(floor(progress))
    let high = Int(ceil(progress))
    attachChildIfNeeded(at: low)
    attachChildIfNeeded(at: high)
  }

  func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
    guard scrollView === pagerScrollView, isProgrammaticPageScroll,
          abs(scrollView.contentOffset.x - CGFloat(activeIndex) * scrollView.bounds.width) < 0.5 else { return }
    isProgrammaticPageScroll = false
    commitSettledPage()
  }

  func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
    guard scrollView === pagerScrollView, pagingByHand else { return }
    commitSettledPage()
  }

  func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
    guard scrollView === pagerScrollView, pagingByHand, !decelerate else { return }
    commitSettledPage()
  }

  private func commitSettledPage() {
    guard !isProgrammaticPageScroll, !pagerScrollView.isDragging else { return }
    let width = pagerScrollView.bounds.width
    guard width > 0 else { return }
    pagingByHand = false
    let settled = nearestPage(width: width)
    let x = CGFloat(settled) * width
    if abs(pagerScrollView.contentOffset.x - x) > 0.5 {
      pagerScrollView.setContentOffset(CGPoint(x: x, y: 0), animated: false)
    }
    activeIndex = settled
    attachChildIfNeeded(at: settled)
    segmented.finishScrollTracking(at: settled)
    // 以「上次真正通知可见的页」为准：程序化翻页被手势打断后落回原页/落到目标页都能补通知。
    guard settled != lastNotifiedPageIndex else {
      syncScrollView()
      return
    }
    notifyPageBecameVisible(at: settled, previous: lastNotifiedPageIndex)
  }
}
