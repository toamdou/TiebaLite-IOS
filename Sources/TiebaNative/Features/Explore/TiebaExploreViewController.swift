// 动态 tab 根屏（重构版）：固定实色顶部（页面标题「动态」+ 四分段 推荐/关注/热榜/广场）
// + 120Hz 全手势横向分页容器（UIScrollView isPagingEnabled）。
//
// 视觉：
// 1. 顶部为页面底色的实色栏 + 一条极细底部分界线，无磨砂/无玻璃胶囊/无悬浮阴影；
// 2. 纵向滚动时顶部保持固定（不再缩放、变透明或收纳），只保留当前分区可读；
// 3. 支持任意位置左右横滑切换，分段指示器仅做 200ms 平滑横移（无弹簧/液滴拉伸）；
// 4. 懒挂载子页 + 常驻保活：冷启动只挂载首屏「推荐」，横向拖动靠近或点击时才挂载
//    对应子页，兼顾极低内存占用与切换零白屏；各分段独立保留滚动位与数据。
import UIKit

final class TiebaExploreViewController: UIViewController, TiebaTabReselectable, TiebaNativeScreen {
  private let segmented = TiebaExploreSegmentedControl(titles: ["推荐", "关注", "热榜", "广场"])
  private let pagerScrollView = UIScrollView()
  private var pageSlots: [UIView] = []

  // 固定实色顶部：标题「动态」+ 分段栏同一行（页面底色 + 底边 1px 细线，无填充/玻璃/阴影）。
  private let headerContainer = UIView()
  private let headerRow = UIView()
  private let headerTitleLabel = UILabel()
  private let headerHairline = UIView()
  private let headerColumnGuide = UILayoutGuide()
  private var headerRowHeightConstraint: NSLayoutConstraint?

  private let personalized = TiebaExploreFeedViewController(segment: .personalized)
  private let concern = TiebaExploreFeedViewController(segment: .concern)
  private let hot = TiebaHotListViewController()
  private let square = TiebaSquareViewController()
  private lazy var segments: [UIViewController] = [personalized, concern, hot, square]
  private var typographyObservation: TiebaPreferenceObservation?

  private var activeIndex = 0
  private var lastPagerSize: CGSize = .zero
  private var isProgrammaticPageScroll = false
  private var pageScrollAnimator: UIViewPropertyAnimator?
  /// 程序化翻页代际：新动画/手势打断后旧 completion 直接作废，不再通知或提交 activeIndex。
  private var pageScrollGeneration = 0
  /// 最近一次真正通知「已可见」的页：打断后落回原页/落到目标页都能正确补通知。
  private var lastNotifiedPageIndex = 0

  /// 顶部固定栏占据的视觉高度（相对安全区顶）；子页将 safeAreaTop + headerHeight 算入 contentInsetTop。
  /// 缓存：纵向滚动回调每帧会读，不能每帧测量 4 个按钮的 intrinsicContentSize。
  private var cachedHeaderHeight: CGFloat = 48
  private var headerHeight: CGFloat { cachedHeaderHeight }
  private func updateHeaderHeight() {
    let titleH = ceil(headerTitleLabel.font.lineHeight) + TiebaDesignSystem.Space.s
    let segmentH = ceil(segmented.intrinsicContentSize.height)
    let next = max(48, titleH, segmentH)
    headerRowHeightConstraint?.constant = next
    if abs(next - cachedHeaderHeight) > 0.5 { cachedHeaderHeight = next }
  }
  /// Dynamic Type 登记：字号档变化时更新分段高度与子页顶部 inset。
  private var contentSizeRegistration: UITraitChangeRegistration?

  /// 根屏不显示大标题「动态」：整条系统导航栏隐藏，页面自绘固定顶部。
  var screenTitle: String? { "" }
  var screenPrefersNavigationBarHidden: Bool { true }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaForumSurface.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint

    setupPager()
    setupFixedChrome()
    attachChildIfNeeded(at: 0)
    updateHeaderHeight()
    updateChildInsets()
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (controller: TiebaExploreViewController, _: UITraitCollection) in
      controller.segmented.applyTheme()
      controller.updateHeaderTypography()
      controller.updateHeaderHeight()
      controller.applyHeaderColors()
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
        self.updateHeaderTypography()
        self.updateHeaderHeight()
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
    if let feed = segments[activeIndex] as? TiebaExploreFeedViewController {
      feed.handleFocus()
    } else if let hot = segments[activeIndex] as? TiebaHotListViewController {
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
    segmented.setChromeCompact(false, animated: true)
    (segments[activeIndex] as? TiebaTabReselectable)?.tabReselected()
  }

  func screenThemeDidChange() {
    view.backgroundColor = TiebaForumSurface.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    segmented.applyTheme()
    updateHeaderTypography()
    applyHeaderColors()
    updateHeaderHeight()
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

  private func setupFixedChrome() {
    headerContainer.backgroundColor = TiebaForumSurface.pageBackground
    headerContainer.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(headerContainer)
    headerRow.translatesAutoresizingMaskIntoConstraints = false
    headerRow.backgroundColor = .clear
    headerContainer.addSubview(headerRow)

    headerTitleLabel.text = "动态"
    headerTitleLabel.textColor = TiebaHomeAccessibleColor.primaryText
    headerTitleLabel.numberOfLines = 1
    headerTitleLabel.lineBreakMode = .byTruncatingTail
    headerTitleLabel.setContentHuggingPriority(.required, for: .horizontal)
    headerTitleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    headerTitleLabel.accessibilityTraits = .header
    headerTitleLabel.translatesAutoresizingMaskIntoConstraints = false

    headerHairline.backgroundColor = UIColor.separator.withAlphaComponent(0.10)
    headerHairline.isUserInteractionEnabled = false
    headerHairline.translatesAutoresizingMaskIntoConstraints = false

    segmented.accessibilityLabel = "动态内容分区"
    segmented.addTarget(self, action: #selector(handleSegmentChange), for: .valueChanged)

    headerRow.addSubview(headerTitleLabel)
    headerRow.addSubview(segmented)
    headerContainer.addSubview(headerHairline)
    headerContainer.addLayoutGuide(headerColumnGuide)

    // iPad 内容列居中（≤ 700pt），iPhone 左右 16pt 边距。
    let columnFill = headerColumnGuide.widthAnchor.constraint(
      equalTo: headerContainer.widthAnchor, constant: -TiebaDesignSystem.Space.m * 2)
    columnFill.priority = UILayoutPriority(999)
    let rowHeight = headerRow.heightAnchor.constraint(equalToConstant: 48)
    headerRowHeightConstraint = rowHeight

    NSLayoutConstraint.activate([
      headerContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      headerContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      headerContainer.topAnchor.constraint(equalTo: view.topAnchor),

      headerRow.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor),
      headerRow.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor),
      headerRow.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      headerRow.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor),
      rowHeight,

      headerColumnGuide.centerXAnchor.constraint(equalTo: headerRow.centerXAnchor),
      // 连续阅读行自带 16pt 行内边距：标题/分段列宽 = 700 − 32，与行文字左缘严格对齐。
      headerColumnGuide.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - TiebaDesignSystem.Space.m * 2),
      columnFill,
      headerColumnGuide.leadingAnchor.constraint(
        greaterThanOrEqualTo: headerRow.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      headerColumnGuide.topAnchor.constraint(equalTo: headerRow.topAnchor),
      headerColumnGuide.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),

      headerTitleLabel.leadingAnchor.constraint(equalTo: headerColumnGuide.leadingAnchor),
      headerTitleLabel.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),

      segmented.leadingAnchor.constraint(
        equalTo: headerTitleLabel.trailingAnchor, constant: TiebaDesignSystem.Space.s),
      segmented.trailingAnchor.constraint(equalTo: headerColumnGuide.trailingAnchor),
      segmented.topAnchor.constraint(equalTo: headerRow.topAnchor),
      segmented.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),

      headerHairline.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor),
      headerHairline.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor),
      headerHairline.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor),
      headerHairline.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Surface.hairline),
    ])
    updateHeaderTypography()
    applyHeaderColors()
  }

  private func updateHeaderTypography() {
    // 固定 44–48pt 顶栏内字号封顶（Dynamic Type 仍跟随，但不把栏撑破裁字）。
    let base = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.heading, weight: .semibold)
    headerTitleLabel.font = UIFontMetrics(forTextStyle: .title2)
      .scaledFont(for: base, maximumPointSize: 26)
  }

  private func applyHeaderColors() {
    headerContainer.backgroundColor = TiebaForumSurface.pageBackground
    headerTitleLabel.textColor = TiebaHomeAccessibleColor.primaryText
    headerHairline.backgroundColor = UIColor.separator.withAlphaComponent(0.10)
  }

  private func layoutPagerIfNeeded() {
    let size = pagerScrollView.bounds.size
    guard size.width > 0, size.height > 0, size != lastPagerSize else { return }
    lastPagerSize = size
    if pageScrollAnimator != nil {
      // 尺寸变化使动画目标失效：停在当前呈现位置并作废旧 completion。
      pageScrollGeneration += 1
      pageScrollAnimator?.stopAnimation(false)
      pageScrollAnimator?.finishAnimation(at: .current)
      pageScrollAnimator = nil
      isProgrammaticPageScroll = false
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
  }

  private func updateChildInsets() {
    let inset = view.safeAreaInsets.top + headerHeight
    for child in segments {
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

  @objc private func handleSegmentChange() {
    let index = segmented.selectedSegmentIndex
    guard segments.indices.contains(index) else { return }
    scrollToPage(index, animated: true)
  }

  /// 中断正在进行的程序化翻页：捕获当前呈现位置（presentation layer），停在当前位置，
  /// 递增 generation 让旧 animator completion 作废；返回捕获偏移供新动画从该处起跑。
  @discardableResult
  private func interruptProgrammaticPageScroll() -> CGFloat {
    guard let animator = pageScrollAnimator else {
      return pagerScrollView.contentOffset.x
    }
    let presentedX = pagerScrollView.layer.presentation()?.bounds.origin.x
      ?? pagerScrollView.contentOffset.x
    pageScrollGeneration += 1
    pageScrollAnimator = nil
    isProgrammaticPageScroll = false
    animator.stopAnimation(false)
    animator.finishAnimation(at: .current)
    // 同步 model 偏移到呈现位置，手势/新动画从当前位置无缝接续。
    if abs(pagerScrollView.contentOffset.x - presentedX) > 0.5 {
      pagerScrollView.contentOffset = CGPoint(
        x: presentedX,
        y: pagerScrollView.contentOffset.y
      )
    }
    return presentedX
  }

  private func scrollToPage(_ index: Int, animated: Bool) {
    guard segments.indices.contains(index) else { return }
    attachChildIfNeeded(at: index)
    let previous = lastNotifiedPageIndex
    activeIndex = index

    let pageWidth = pagerScrollView.bounds.width
    guard pageWidth > 0 else {
      interruptProgrammaticPageScroll()
      segmented.finishScrollTracking(at: index)
      notifyPageBecameVisible(at: index, previous: previous)
      return
    }
    let targetOffset = CGPoint(x: CGFloat(index) * pageWidth, y: 0)
    let startX = interruptProgrammaticPageScroll()

    guard animated, !TiebaReduceMotion.isEnabled, view.window != nil else {
      isProgrammaticPageScroll = false
      pagerScrollView.setContentOffset(targetOffset, animated: false)
      segmented.finishScrollTracking(at: index)
      notifyPageBecameVisible(at: index, previous: previous)
      return
    }

    // 从被中断时的呈现位置起跑（而不是旧目标），连续点击/手势打断都无跳变。
    if abs(pagerScrollView.contentOffset.x - startX) > 0.5 {
      pagerScrollView.contentOffset = CGPoint(x: startX, y: pagerScrollView.contentOffset.y)
    }
    pageScrollGeneration += 1
    let generation = pageScrollGeneration
    isProgrammaticPageScroll = true
    // 平滑切页（200ms ease），无强弹簧/弹跳；Reduce Motion 走上面的直接终态分支。
    let animator = UIViewPropertyAnimator(
      duration: 0.22,
      timingParameters: UICubicTimingParameters(animationCurve: .easeInOut)
    )
    animator.isInterruptible = true
    animator.addAnimations { [weak self] in
      self?.pagerScrollView.contentOffset = targetOffset
    }
    animator.addCompletion { [weak self] _ in
      guard let self, generation == self.pageScrollGeneration else { return }
      self.isProgrammaticPageScroll = false
      self.pageScrollAnimator = nil
      self.segmented.finishScrollTracking(at: self.activeIndex)
      self.notifyPageBecameVisible(at: self.activeIndex, previous: previous)
    }
    pageScrollAnimator = animator
    animator.startAnimation()
  }

  private func attachChildIfNeeded(at index: Int) {
    guard segments.indices.contains(index), pageSlots.indices.contains(index) else { return }
    let child = segments[index]
    guard child.parent !== self else { return }
    let slot = pageSlots[index]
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
      feed.onChromeScrollChange = nil
    } else if let hot = child as? TiebaHotListViewController {
      hot.chromeTopInset = inset
      hot.onChromeScrollChange = nil
    } else if let square = child as? TiebaSquareViewController {
      square.chromeTopInset = inset
    }
  }

  private func notifyPageBecameVisible(at index: Int, previous: Int) {
    guard segments.indices.contains(index) else { return }
    lastNotifiedPageIndex = index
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
      TiebaChrome.markChromeDirty()
      view.setNeedsLayout()
    }
  }
}

// MARK: - UIScrollViewDelegate（120Hz 横向分页跟手联动）

extension TiebaExploreViewController: UIScrollViewDelegate {
  func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
    guard scrollView === pagerScrollView else { return }
    // 手势打断程序化翻页：捕获呈现位置、停在当前位置，旧 completion 按 generation 作废。
    _ = interruptProgrammaticPageScroll()
    // 拖动开始即预挂载当前可见页与目标页左右相邻页，避免划入过程出现空白帧。
    let width = pagerScrollView.bounds.width
    if width > 0 {
      let current = Int((pagerScrollView.contentOffset.x / width).rounded())
      attachChildIfNeeded(at: current - 1)
      attachChildIfNeeded(at: current + 1)
    }
    attachChildIfNeeded(at: activeIndex - 1)
    attachChildIfNeeded(at: activeIndex + 1)
  }

  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    guard scrollView === pagerScrollView, !isProgrammaticPageScroll else { return }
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

  func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
    guard scrollView === pagerScrollView else { return }
    commitSettledPage()
  }

  func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
    guard scrollView === pagerScrollView, !decelerate else { return }
    commitSettledPage()
  }

  private func commitSettledPage() {
    let width = pagerScrollView.bounds.width
    guard width > 0 else { return }
    let settled = min(max(Int((pagerScrollView.contentOffset.x / width).rounded()), 0), segments.count - 1)
    activeIndex = settled
    attachChildIfNeeded(at: settled)
    segmented.finishScrollTracking(at: settled)
    // 以「上次真正通知可见的页」为准：程序化翻页被手势打断后落回原页/落到目标页都能补通知。
    guard settled != lastNotifiedPageIndex else { return }
    TiebaSceneHaptics.fire("segment")
    notifyPageBecameVisible(at: settled, previous: lastNotifiedPageIndex)
  }
}
