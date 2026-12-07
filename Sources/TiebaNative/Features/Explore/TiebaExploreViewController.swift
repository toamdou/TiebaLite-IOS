// 发现/动态 tab 根屏：悬浮原生 Liquid Glass 分段胶囊（推荐 | 关注 | 热榜 | 广场）+
// 120Hz 全手势横向分页容器（UIScrollView isPagingEnabled）。
//
// 视觉与体验升级：
// 1. 彻底遵循 iOS 26 UIKit 规范（零手写 UIBlurEffect + CAGradientLayer 渐变遮罩）：
//    顶部滚动边缘交由系统 UIScrollEdgeEffect 原生渲染，内容全屏出血从交互式液态玻璃胶囊下方滚过，
//    同时彻底消除每帧全宽实时高斯模糊 + 遮罩的 GPU 离屏合成开销。
// 2. 支持任意位置左右横滑切换「推荐 ↔ 关注 ↔ 热榜 ↔ 广场」，顶部分段胶囊与手指 1:1
//    实时联动并带液滴拉伸微动效；点击分段以 iOS 26 Fluid 弹簧丝滑滑页。
// 3. 懒挂载子页 + 常驻保活：冷启动只挂载首屏「推荐」，横向拖动靠近或点击时才挂载
//    对应子页，兼顾极低内存占用与切换零白屏；各分段独立保留滚动位与数据。
// 4. 纵向滚动智能轻收纳：向下浏览时胶囊轻柔缩至 95% 让出视野，回滚或贴顶即刻复原。
import UIKit

final class TiebaExploreViewController: UIViewController, TiebaTabReselectable, TiebaNativeScreen {
  private let segmented = TiebaExploreSegmentedControl(titles: ["推荐", "关注", "热榜", "广场"])
  /// 顶部静态渐隐面纱：零实时模糊开销，让列表文字平滑溶入悬浮分段胶囊下方。
  private let topFadeVeil = UIView()
  private let topFadeGradient = CAGradientLayer()
  private let pagerScrollView = UIScrollView()
  private var pageSlots: [UIView] = []

  private let personalized = TiebaExploreFeedViewController(segment: .personalized)
  private let concern = TiebaExploreFeedViewController(segment: .concern)
  private let hot = TiebaHotListViewController()
  private let square = TiebaSquareViewController()
  private var segments: [UIViewController] { [personalized, concern, hot, square] }

  private var activeIndex = 0
  private var lastPagerSize: CGSize = .zero
  private var isProgrammaticPageScroll = false
  private var pageScrollAnimator: UIViewPropertyAnimator?

  /// 悬浮玻璃胶囊占据的视觉高度（含上下呼吸留白）；子页将 safeAreaTop + headerHeight 算入 contentInsetTop。
  private let headerHeight: CGFloat = 52
  /// 纵向滚动方向滞回累积（与 TiebaMotionSpec.Scroll.directionFlipThreshold 同源，防止抖动）。
  private var lastVerticalScrollOffsetY: CGFloat = 0
  private var accumulatedVerticalDeltaY: CGFloat = 0

  /// 顶栏由悬浮 Liquid Glass 胶囊承载，系统导航栏不重复输出标题。
  var screenTitle: String? { "" }
  var screenTitleView: UIView? { nil }
  var screenPrefersLargeTitle: Bool { false }
  /// 顶栏就是本屏的悬浮分段胶囊：整条系统栏隐藏，胶囊贴在状态栏/灵动岛下方。
  var screenPrefersNavigationBarHidden: Bool { true }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaListAppearance.pageBackground

    setupPager()
    setupFloatingChrome()
    attachChildIfNeeded(at: 0)
    updateChildInsets()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    updateChildInsets()
    view.setNeedsLayout()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    layoutTopChrome()
    layoutPagerIfNeeded()
    updateChildInsets()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    (segments[activeIndex] as? TiebaExploreFeedViewController)?.handleFocus()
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
    view.backgroundColor = TiebaListAppearance.pageBackground
    for child in segments where child.parent === self {
      if let feed = child as? TiebaExploreFeedViewController {
        feed.screenThemeDidChange()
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

  private func setupFloatingChrome() {
    topFadeVeil.isUserInteractionEnabled = false
    topFadeVeil.backgroundColor = .clear
    TiebaGlassContainerView.configureTopFadeGradient(topFadeGradient, traits: traitCollection)
    topFadeVeil.layer.addSublayer(topFadeGradient)
    view.addSubview(topFadeVeil)

    segmented.accessibilityLabel = "动态内容分区"
    segmented.addTarget(self, action: #selector(handleSegmentChange), for: .valueChanged)
    view.addSubview(segmented)

    NSLayoutConstraint.activate([
      segmented.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      segmented.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
      segmented.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      segmented.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
    ])
  }

  private func layoutTopChrome() {
    let veilHeight = view.safeAreaInsets.top + 60
    topFadeVeil.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: veilHeight)
    topFadeGradient.frame = topFadeVeil.bounds
    TiebaGlassContainerView.configureTopFadeGradient(topFadeGradient, traits: traitCollection)
    view.bringSubviewToFront(topFadeVeil)
    view.bringSubviewToFront(segmented)
  }

  private func layoutPagerIfNeeded() {
    let size = pagerScrollView.bounds.size
    guard size.width > 0, size.height > 0, size != lastPagerSize else { return }
    lastPagerSize = size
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

  // MARK: - 纵向滚动胶囊轻收纳

  private func handleChildVerticalScroll(_ offsetY: CGFloat, from child: UIViewController) {
    guard child === segments[activeIndex] else { return }
    let inset = view.safeAreaInsets.top + headerHeight
    let traveledFromTop = offsetY + inset
    if traveledFromTop <= 12 {
      accumulatedVerticalDeltaY = 0
      lastVerticalScrollOffsetY = offsetY
      segmented.setChromeCompact(false, animated: true)
      return
    }
    let delta = offsetY - lastVerticalScrollOffsetY
    lastVerticalScrollOffsetY = offsetY
    if (delta > 0 && accumulatedVerticalDeltaY < 0) || (delta < 0 && accumulatedVerticalDeltaY > 0) {
      accumulatedVerticalDeltaY = delta
    } else {
      accumulatedVerticalDeltaY += delta
    }
    let threshold = TiebaMotionSpec.Scroll.directionFlipThreshold
    if accumulatedVerticalDeltaY > threshold, traveledFromTop > 48 {
      segmented.setChromeCompact(true, animated: true)
      accumulatedVerticalDeltaY = 0
    } else if accumulatedVerticalDeltaY < -threshold {
      segmented.setChromeCompact(false, animated: true)
      accumulatedVerticalDeltaY = 0
    }
  }

  // MARK: - 分段切换与子页懒挂载

  @objc private func handleSegmentChange() {
    let index = segmented.selectedSegmentIndex
    guard segments.indices.contains(index) else { return }
    TiebaSceneHaptics.fire("segment")
    scrollToPage(index, animated: true)
  }

  private func scrollToPage(_ index: Int, animated: Bool) {
    guard segments.indices.contains(index) else { return }
    attachChildIfNeeded(at: index)
    let previous = activeIndex
    activeIndex = index
    segmented.setChromeCompact(false, animated: true)
    resetVerticalScrollTracker(for: index)

    let pageWidth = pagerScrollView.bounds.width
    guard pageWidth > 0 else {
      notifyBecameVisible(at: index, previous: previous)
      return
    }
    let targetOffset = CGPoint(x: CGFloat(index) * pageWidth, y: 0)
    pageScrollAnimator?.stopAnimation(true)
    pageScrollAnimator = nil

    guard animated, !TiebaReduceMotion.isEnabled, view.window != nil else {
      isProgrammaticPageScroll = false
      pagerScrollView.setContentOffset(targetOffset, animated: false)
      segmented.finishScrollTracking(at: index)
      notifyBecameVisible(at: index, previous: previous)
      return
    }

    isProgrammaticPageScroll = true
    let animator = UIViewPropertyAnimator(
      duration: TiebaMotionSpec.fluidSpring.settlingDuration,
      timingParameters: TiebaMotionSpec.fluidSpring.timingParameters
    )
    animator.addAnimations { [weak self] in
      self?.pagerScrollView.contentOffset = targetOffset
    }
    animator.addCompletion { [weak self] _ in
      guard let self else { return }
      self.isProgrammaticPageScroll = false
      self.pageScrollAnimator = nil
      self.segmented.finishScrollTracking(at: self.activeIndex)
      self.notifyBecameVisible(at: self.activeIndex, previous: previous)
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
      feed.onChromeScrollChange = { [weak self, weak feed] offsetY in
        guard let self, let feed else { return }
        self.handleChildVerticalScroll(offsetY, from: feed)
      }
    } else if let hot = child as? TiebaHotListViewController {
      hot.chromeTopInset = inset
      hot.onChromeScrollChange = { [weak self, weak hot] offsetY in
        guard let self, let hot else { return }
        self.handleChildVerticalScroll(offsetY, from: hot)
      }
    } else if let square = child as? TiebaSquareViewController {
      square.chromeTopInset = inset
    }
  }

  private func resetVerticalScrollTracker(for index: Int) {
    accumulatedVerticalDeltaY = 0
    if let feed = segments[index] as? TiebaExploreFeedViewController {
      lastVerticalScrollOffsetY = feed.chromeScrollOffsetY
    } else if let hot = segments[index] as? TiebaHotListViewController {
      lastVerticalScrollOffsetY = hot.chromeScrollOffsetY
    } else {
      lastVerticalScrollOffsetY = 0
    }
  }

  private func notifyBecameVisible(at index: Int, previous: Int) {
    guard segments.indices.contains(index) else { return }
    if let feed = segments[index] as? TiebaExploreFeedViewController {
      feed.handleBecameVisible()
      if index != previous { feed.handleFocus() }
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
    pageScrollAnimator?.stopAnimation(true)
    pageScrollAnimator = nil
    isProgrammaticPageScroll = false
    segmented.setChromeCompact(false, animated: true)
    // 拖动开始即预挂载左右相邻页，避免划入过程出现空白帧。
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
    let previous = activeIndex
    activeIndex = settled
    attachChildIfNeeded(at: settled)
    segmented.finishScrollTracking(at: settled)
    if settled != previous {
      TiebaSceneHaptics.fire("segment")
      resetVerticalScrollTracker(for: settled)
      notifyBecameVisible(at: settled, previous: previous)
    }
  }
}
