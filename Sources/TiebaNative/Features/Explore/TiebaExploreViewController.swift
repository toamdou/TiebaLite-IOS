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
  private let pagerScrollView = UIScrollView()
  /// 悬浮分段背后的顶部渐隐遮罩：内容滚到胶囊背后时柔和溶入页面底色，
  /// 不挡手势（isUserInteractionEnabled = false），也不破坏胶囊悬浮观感。
  private let topScrim = TiebaExploreTopScrim()
  private let topScrimFadeHeight: CGFloat = 18
  private var pageSlots: [UIView] = []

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

  /// 悬浮玻璃胶囊占据的视觉高度（含上下呼吸留白）；子页将 safeAreaTop + headerHeight 算入 contentInsetTop。
  /// 随分段控件 Dynamic Type 字号高度自适应（默认 52pt，大字号下自动增高，避免子页首行被胶囊盖住）。
  /// 缓存：纵向滚动回调每帧会读，不能每帧测量 4 个按钮的 intrinsicContentSize。
  private var cachedHeaderHeight: CGFloat = 52
  private var headerHeight: CGFloat { cachedHeaderHeight }
  private func updateHeaderHeight() {
    let next = max(52, ceil(segmented.intrinsicContentSize.height) + 8)
    if abs(next - cachedHeaderHeight) > 0.5 { cachedHeaderHeight = next }
  }
  /// Dynamic Type 登记：字号档变化时更新分段高度与子页顶部 inset。
  private var contentSizeRegistration: UITraitChangeRegistration?
  /// 纵向滚动方向滞回累积（与 TiebaMotionSpec.Scroll.directionFlipThreshold 同源，防止抖动）。
  private var lastVerticalScrollOffsetY: CGFloat = 0
  private var accumulatedVerticalDeltaY: CGFloat = 0

  /// 根屏不显示大标题「动态」：整条系统导航栏隐藏，分段胶囊直接贴在状态栏下方。
  var screenTitle: String? { "" }
  var screenPrefersNavigationBarHidden: Bool { true }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint

    setupPager()
    setupFloatingChrome()
    attachChildIfNeeded(at: 0)
    updateHeaderHeight()
    updateChildInsets()
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (controller: TiebaExploreViewController, _: UITraitCollection) in
      controller.segmented.applyTheme()
      controller.updateHeaderHeight()
      controller.applyTopScrim()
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
    layoutTopChrome()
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
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    segmented.applyTheme()
    updateHeaderHeight()
    updateChildInsets()
    applyTopScrim()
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

  private func setupFloatingChrome() {
    segmented.accessibilityLabel = "动态内容分区"
    segmented.addTarget(self, action: #selector(handleSegmentChange), for: .valueChanged)
    view.addSubview(topScrim)
    view.addSubview(segmented)

    NSLayoutConstraint.activate([
      segmented.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      segmented.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
      segmented.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      segmented.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
    ])
  }

  private func layoutTopChrome() {
    applyTopScrim()
    view.bringSubviewToFront(segmented)
  }

  /// 顶部遮罩：不透明覆盖状态栏/导航栏 + 胶囊带（到子页首行静止位），
  /// 下沿再留一段渐隐，滚动内容淡出在胶囊背后而不是从边缘透出。
  private func applyTopScrim() {
    let width = view.bounds.width
    let solidBottom = min(view.bounds.height, view.safeAreaInsets.top + headerHeight)
    let totalHeight = min(view.bounds.height, solidBottom + topScrimFadeHeight)
    guard width > 0, totalHeight > 0 else { return }
    topScrim.frame = CGRect(x: 0, y: 0, width: width, height: totalHeight)
    topScrim.apply(
      color: TiebaListAppearance.pageBackground,
      solidHeight: solidBottom,
      traits: traitCollection
    )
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
    segmented.setChromeCompact(false, animated: true)
    resetVerticalScrollTracker(for: index)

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
    let animator = UIViewPropertyAnimator(
      duration: TiebaMotionSpec.fluidSpring.settlingDuration,
      timingParameters: TiebaMotionSpec.fluidSpring.timingParameters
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
    segmented.setChromeCompact(false, animated: true)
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
    resetVerticalScrollTracker(for: settled)
    notifyPageBecameVisible(at: settled, previous: lastNotifiedPageIndex)
  }
}

/// 发现页顶部渐隐遮罩：纯单层 CAGradientLayer（无实时模糊），顶部到胶囊带底部
/// 与页面底色同色不透明，下沿渐隐到透明；随主题/浅深/纯黑 AMOLED/尺寸变化重烘。
private final class TiebaExploreTopScrim: UIView {
  private let gradient = CAGradientLayer()
  private var appliedKey = ""

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isOpaque = false
    backgroundColor = .clear
    gradient.startPoint = CGPoint(x: 0.5, y: 0)
    gradient.endPoint = CGPoint(x: 0.5, y: 1)
    layer.addSublayer(gradient)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func apply(color: UIColor, solidHeight: CGFloat, traits: UITraitCollection) {
    let height = bounds.height
    guard bounds.width > 0, height > 0 else { return }
    let resolved = color.resolvedColor(with: traits)
    var r: CGFloat = 0
    var g: CGFloat = 0
    var b: CGFloat = 0
    var a: CGFloat = 0
    if !resolved.getRed(&r, green: &g, blue: &b, alpha: &a) {
      var white: CGFloat = 0
      if resolved.getWhite(&white, alpha: &a) {
        r = white
        g = white
        b = white
      }
    }
    let solid = min(max(solidHeight, 0), height)
    let key = [
      "\(Int((r * 255).rounded()))",
      "\(Int((g * 255).rounded()))",
      "\(Int((b * 255).rounded()))",
      "\(Int((a * 255).rounded()))",
      "\(traits.userInterfaceStyle.rawValue)",
      "\(Int(solid.rounded()))",
      "\(Int(bounds.width.rounded()))",
      "\(Int(height.rounded()))",
    ].joined(separator: "|")
    guard key != appliedKey else { return }
    appliedKey = key
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    gradient.frame = bounds
    gradient.colors = [
      resolved.cgColor,
      resolved.cgColor,
      resolved.withAlphaComponent(0).cgColor,
    ]
    gradient.locations = [0, NSNumber(value: solid / height), 1]
    CATransaction.commit()
  }
}
