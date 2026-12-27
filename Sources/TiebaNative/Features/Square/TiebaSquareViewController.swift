// 贴吧广场（F-D）：探索页第 4 分段「广场」的容器页。
//
// 内容导航首页（轻标题 + 一张「签到排行」主卡 + 轻量「吧列表 / 广场吧」入口），
// 子页沿用两个常驻单实例：广场吧列表（找吧）与签到排行（SignRank）。
// 子页只在首次进入时挂载并常驻（切回首页/子页不丢滚动位置、已加载数据与在途请求）；
// 返回入口由容器顶部的轻量上下文条承担，不叠加第二套玻璃/重阴影。
//
// 与 Explore 根屏的集成契约保持不变：
//   · TiebaSquareViewController() 默认构造
//   · chromeTopInset（绝对内白，未加载视图时只记值、不提前触发 viewDidLoad）
//   · screenThemeDidChange()（转发给已挂载子页；未加载时直接返回）
//   · TiebaSquareThemeable / TiebaSquareReloadable 协议签名不变
import UIKit

/// 广场子页的主题刷新协议：Explore 的 screenThemeDidChange 只会打到容器，
/// 由容器转发给两个子页；子页各自重刷背景与已发布行色。
@MainActor
protocol TiebaSquareThemeable: AnyObject {
  func squareThemeDidChange()
}

/// 子页首次出现时才发请求（Explore 只有在用户切换到「广场」分段时才会 attach 容器，
/// 因此这里就是「进入广场」的时机；两个子页共用一条协议，各自判 loaded）。
@MainActor
protocol TiebaSquareReloadable: AnyObject {
  func squareReloadIfNeeded()
}

final class TiebaSquareViewController: UIViewController, TiebaTabReselectable {
  func tabReselected() {
    let scroll = visibleScrollView
    let top = -scroll.adjustedContentInset.top
    guard scroll.contentOffset.y > top + 0.5 else { return }
    scroll.setContentOffset(CGPoint(x: 0, y: top), animated: !TiebaReduceMotion.isEnabled)
  }

  func updateScrollsToTop(active: Bool) {
    guard isViewLoaded else { return }
    let current = visibleScrollView
    homeView.scrollView.scrollsToTop = active && current === homeView.scrollView
    if forums.isViewLoaded { forums.collectionView.scrollsToTop = active && current === forums.collectionView }
    if rank.isViewLoaded { rank.collectionView.scrollsToTop = active && current === rank.collectionView }
  }

  var onVisibleScrollChange: (() -> Void)?
  var visibleScrollView: UIScrollView {
    switch activeDestination {
    case .forums: return forums.collectionView
    case .rank: return rank.collectionView
    case nil: return homeView.scrollView
    }
  }
  private enum Destination {
    case forums
    case rank

    var title: String {
      switch self {
      case .forums: return "广场吧"
      case .rank: return "签到排行"
      }
    }
  }

  private let homeView = TiebaSquareHomeView(frame: .zero)
  private let subpageHost = UIView()
  private let navBar = UIView()
  private let destinationControl = TiebaScaledSegmentedControl(
    scaledTitles: [Destination.forums.title, Destination.rank.title])
  private let backButton = TiebaSquareBackButton(frame: .zero)
  private let container = UIView()
  private let forums = TiebaSquareForumListViewController()
  private let rank = TiebaSignRankViewController()
  private var navBarTopConstraint: NSLayoutConstraint?
  private var activeDestination: Destination?
  private var preferenceObservation: TiebaPreferenceObservation?
  private var traitRegistration: UITraitChangeRegistration?

  /// 外层（动态页）页内头部占用的高度：本页内容要往下让，避免与 4 段控件重叠。
  /// 值是「从 view 顶算起的绝对内白」，由 TiebaExploreViewController 下发。
  var chromeTopInset: CGFloat = 0 {
    didSet {
      guard abs(oldValue - chromeTopInset) > 0.5 else { return }
      applyChromeMetrics()
    }
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    setupHome()
    setupSubpageHost()
    NotificationCenter.default.addObserver(
      self, selector: #selector(motionPreferenceChanged(_:)),
      name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    applyChromeMetrics()
    refreshTypography()
    applyTheme()
    preferenceObservation = TiebaPreferenceChange.observe(keys: [
      TiebaTypography.bodySizeKey,
      TiebaTypography.uiSizeKey,
      TiebaTypography.followsBodyKey,
      TiebaListAppearance.key,
    ]) { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.isViewLoaded else { return }
        self.applyTheme()
        self.refreshTypography()
        for page in self.pages where page.parent === self {
          (page as? TiebaSquareThemeable)?.squareThemeDidChange()
        }
      }
    }
    traitRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (controller: TiebaSquareViewController, _: UITraitCollection) in
      guard controller.isViewLoaded else { return }
      TiebaTypography.invalidateForSystemContentSizeCategoryChange()
      controller.refreshTypography()
      controller.applyChromeMetrics()
    }
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyChromeMetrics()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyChromeMetrics()
  }

  private var pages: [UIViewController] { [forums, rank] }

  // MARK: - 装配

  private func setupHome() {
    view.addSubview(homeView)
    homeView.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      homeView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      homeView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      homeView.topAnchor.constraint(equalTo: view.topAnchor),
      homeView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    homeView.onOpenRank = { [weak self] in
      self?.setDestination(.rank, animated: true)
    }
    homeView.onOpenForums = { [weak self] in
      self?.setDestination(.forums, animated: true)
    }
    homeView.onCategory = { [weak self] title in
      self?.forums.openCategory(title)
      self?.setDestination(.forums, animated: true)
    }
  }

  private func setupSubpageHost() {
    subpageHost.translatesAutoresizingMaskIntoConstraints = false
    subpageHost.backgroundColor = .clear
    subpageHost.isHidden = true
    view.addSubview(subpageHost)

    navBar.translatesAutoresizingMaskIntoConstraints = false
    navBar.backgroundColor = .clear
    subpageHost.addSubview(navBar)

    destinationControl.translatesAutoresizingMaskIntoConstraints = false
    destinationControl.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      self.setDestination(self.destinationControl.selectedSegmentIndex == 0 ? .forums : .rank, animated: false)
    }, for: .valueChanged)
    backButton.translatesAutoresizingMaskIntoConstraints = false
    backButton.addTarget(self, action: #selector(handleBack), for: .touchUpInside)
    navBar.addSubview(backButton)
    navBar.addSubview(destinationControl)

    container.translatesAutoresizingMaskIntoConstraints = false
    container.backgroundColor = .clear
    subpageHost.addSubview(container)

    let navTop = navBar.topAnchor.constraint(equalTo: subpageHost.topAnchor, constant: TiebaDesignSystem.Space.xs)
    navBarTopConstraint = navTop
    let fillWidth = destinationControl.trailingAnchor.constraint(
      equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin)
    fillWidth.priority = .defaultHigh
    fillWidth.isActive = true
    // 导航条高度随 Dynamic Type 增长：默认 52；返回按钮/标题更大时自动撑开，不截断不重叠。
    let navHeightDefault = navBar.heightAnchor.constraint(equalToConstant: 52)
    navHeightDefault.priority = UILayoutPriority(999)
    let navHeightFromButton = navBar.heightAnchor.constraint(
      equalTo: backButton.heightAnchor, constant: TiebaDesignSystem.Space.xs * 2)
    navHeightFromButton.priority = UILayoutPriority(998)
    let navHeightFromTitle = navBar.heightAnchor.constraint(
      equalTo: destinationControl.heightAnchor, constant: TiebaDesignSystem.Space.xs * 2)
    navHeightFromTitle.priority = UILayoutPriority(997)

    NSLayoutConstraint.activate([
      subpageHost.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      subpageHost.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      subpageHost.topAnchor.constraint(equalTo: view.topAnchor),
      subpageHost.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      navTop,
      navBar.leadingAnchor.constraint(equalTo: subpageHost.leadingAnchor),
      navBar.trailingAnchor.constraint(equalTo: subpageHost.trailingAnchor),
      navBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
      navBar.heightAnchor.constraint(greaterThanOrEqualTo: backButton.heightAnchor, constant: TiebaDesignSystem.Space.xs * 2),
      navBar.heightAnchor.constraint(greaterThanOrEqualTo: destinationControl.heightAnchor, constant: TiebaDesignSystem.Space.xs * 2),
      navHeightDefault,
      navHeightFromButton,
      navHeightFromTitle,

      backButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: TiebaSquareMetrics.pageMargin),
      backButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
      backButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      backButton.topAnchor.constraint(greaterThanOrEqualTo: navBar.topAnchor, constant: TiebaDesignSystem.Space.xs),
      backButton.bottomAnchor.constraint(lessThanOrEqualTo: navBar.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
      backButton.centerYAnchor.constraint(equalTo: navBar.centerYAnchor),

      destinationControl.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: TiebaDesignSystem.Space.s),
      destinationControl.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),
      destinationControl.centerYAnchor.constraint(equalTo: navBar.centerYAnchor),
      destinationControl.widthAnchor.constraint(lessThanOrEqualToConstant: 420),

      container.leadingAnchor.constraint(equalTo: subpageHost.leadingAnchor),
      container.trailingAnchor.constraint(equalTo: subpageHost.trailingAnchor),
      container.topAnchor.constraint(equalTo: navBar.bottomAnchor, constant: TiebaDesignSystem.Space.xs),
      container.bottomAnchor.constraint(equalTo: subpageHost.bottomAnchor),
    ])
  }

  /// 外层头部高度（绝对内白）+ 子页导航条让位；未加载视图时不触发 viewDidLoad。
  private func applyChromeMetrics() {
    guard isViewLoaded else { return }
    let base = max(view.safeAreaInsets.top, chromeTopInset)
    navBarTopConstraint?.constant = base + TiebaDesignSystem.Space.xs
    homeView.setTopInset(base + TiebaExploreSurface.pageTopInset)
  }

  private func applyTheme() {
    guard isViewLoaded else { return }
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    homeView.applyTheme()
    destinationControl.tintColor = view.tintColor
    backButton.applyTheme()
  }

  private func refreshTypography() {
    guard isViewLoaded else { return }
    destinationControl.applyScaledTitleFont(TiebaScaledSegmentedControl.scaledTitleFont(
      size: TiebaDesignSystem.Typography.footnote))
    backButton.refreshFonts()
    homeView.refreshFonts()
  }

  /// 主题变化：容器底色 + 首页 + 已挂载子页各自重刷。
  /// 未加载视图时不提前触发 viewDidLoad（Explore 切主题会无条件转发到本容器；
  /// 否则未进过「广场」就提前挂载子页并发出首屏请求）；加载时自会读取最新主题。
  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    applyTheme()
    for page in pages where page.parent === self {
      (page as? TiebaSquareThemeable)?.squareThemeDidChange()
    }
  }

  // MARK: - 内容导航

  @objc private func handleBack() {
    setDestination(nil, animated: true)
  }

  private func page(for destination: Destination) -> UIViewController {
    switch destination {
    case .forums: return forums
    case .rank: return rank
    }
  }

  @objc private func motionPreferenceChanged(_ notification: Notification) {
    finishTransition()
  }

  private func finishTransition() {
    // 打断进行中的页面淡入动画，先落到确定状态再开始下一次切换。
    homeView.layer.removeAllAnimations()
    subpageHost.layer.removeAllAnimations()
    homeView.alpha = 1
    homeView.transform = .identity
    subpageHost.alpha = 1
    subpageHost.transform = .identity
  }

  private func setDestination(_ destination: Destination?, animated: Bool) {
    guard destination != activeDestination else { return }
    finishTransition()

    if let destination {
      let child = page(for: destination)
      if child.parent !== self {
        attach(child)
      }
      for page in pages where page.parent === self {
        if page !== child { page.view.endEditing(true) }
        page.view.isHidden = page !== child
      }
      destinationControl.selectedSegmentIndex = destination == .forums ? 0 : 1
      navBar.accessibilityLabel = destination.title
      subpageHost.isHidden = false
      homeView.isHidden = true
      activeDestination = destination
      // 子页常驻：只切可见性；首次挂载或错误态回来时按各自 guard 重试首屏。
      (child as? TiebaSquareReloadable)?.squareReloadIfNeeded()
    } else {
      container.endEditing(true)
      homeView.isHidden = false
      subpageHost.isHidden = true
      activeDestination = nil
    }

    onVisibleScrollChange?()
    let assistive = UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
    let incoming: UIView = destination == nil ? homeView : subpageHost
    if animated, !assistive, !TiebaReduceMotion.isEnabled, view.window != nil {
      incoming.alpha = 0
      incoming.transform = CGAffineTransform(translationX: 0, y: 6)
      UIView.animate(
        withDuration: TiebaSquareMotion.pageDuration,
        delay: 0,
        options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
      ) {
        incoming.alpha = 1
        incoming.transform = .identity
      }
    }
    if assistive {
      let focus: UIControl = destination == nil ? homeView.returnFocus : destinationControl
      UIAccessibility.post(notification: .layoutChanged, argument: focus)
    }
  }

  private func attach(_ child: UIViewController) {
    addChild(child)
    child.view.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(child.view)
    NSLayoutConstraint.activate([
      child.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      child.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      child.view.topAnchor.constraint(equalTo: container.topAnchor),
      child.view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
    child.didMove(toParent: self)
  }
}

// MARK: - 子页返回按钮

private final class TiebaSquareBackButton: TiebaSquareControl {
  private let chevronView = UIImageView()
  private let titleLabel = UILabel()

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    accessibilityLabel = "返回广场"
    accessibilityHint = "返回广场首页"

    chevronView.translatesAutoresizingMaskIntoConstraints = false
    chevronView.image = UIImage(
      systemName: "chevron.left",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
    )
    chevronView.contentMode = .scaleAspectFit
    chevronView.isAccessibilityElement = false
    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.text = "广场"
    titleLabel.numberOfLines = 1
    titleLabel.isAccessibilityElement = false
    titleLabel.setContentHuggingPriority(.required, for: .horizontal)
    titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    addSubview(chevronView)
    addSubview(titleLabel)
    NSLayoutConstraint.activate([
      chevronView.leadingAnchor.constraint(equalTo: leadingAnchor),
      chevronView.centerYAnchor.constraint(equalTo: centerYAnchor),
      chevronView.widthAnchor.constraint(equalToConstant: 10),
      chevronView.heightAnchor.constraint(equalToConstant: 16),

      titleLabel.leadingAnchor.constraint(equalTo: chevronView.trailingAnchor, constant: TiebaDesignSystem.Space.xs),
      titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
      titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
      titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: TiebaDesignSystem.Space.s),
      titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
    let contentHeight = heightAnchor.constraint(
      equalTo: titleLabel.heightAnchor, constant: TiebaDesignSystem.Space.s * 2)
    contentHeight.priority = UILayoutPriority(999)
    contentHeight.isActive = true
    refreshFonts()
    applyTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func refreshFonts() {
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .medium)
    applyTheme()
  }

  func applyTheme() {
    chevronView.tintColor = TiebaSquarePalette.brandText
    titleLabel.textColor = TiebaSquarePalette.brandText
  }
}
