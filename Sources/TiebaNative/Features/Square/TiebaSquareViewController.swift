// 贴吧广场（F-D）：探索页第 4 分段「广场」的容器页。
//
// 顶部一条系统分段「找吧 / 签到榜」，两个子页常驻单实例（对齐探索页三子页的
// attach/detach 口径：切回不丢滚动位置与已加载数据）。
// 之所以不做成独立路由：F-D 允许「导航栏菜单或分段内新板块」，内嵌分段既满足
// 需求，又不必给 TiebaRoute / TiebaNativeRouteTable 加 case（那是 App 层写域，
// 属于跨域需求；路由表加 case 由 root 接线，见报告）。
import UIKit

/// 广场子页的主题刷新协议：Explore 的 screenThemeDidChange 只会打到容器，
/// 由容器转发给两个子页；子页各自重刷背景与已发布行色。
@MainActor
protocol TiebaSquareThemeable: AnyObject {
  func squareThemeDidChange()
}

final class TiebaSquareViewController: UIViewController {
  private let segmented = UISegmentedControl(items: ["找吧", "签到榜"])
  private let container = UIView()
  private let forums = TiebaSquareForumListViewController()
  private let rank = TiebaSignRankViewController()
  private var activeIndex = -1
  /// 外层（动态页）页内头部占用的高度：本页分段要往下让，避免与 4 段控件重叠。
  /// 值是「从 view 顶算起的绝对内白」，由 TiebaExploreViewController 下发。
  var chromeTopInset: CGFloat = 0 {
    didSet {
      guard abs(oldValue - chromeTopInset) > 0.5 else { return }
      applyChromeInset()
    }
  }
  private var segmentedTopConstraint: NSLayoutConstraint?

  private var pages: [UIViewController] { [forums, rank] }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaChromeTheme.current.background

    segmented.selectedSegmentIndex = 0
    segmented.accessibilityLabel = "广场分区"
    segmented.setContentCompressionResistancePriority(.required, for: .horizontal)
    segmented.setContentHuggingPriority(.required, for: .horizontal)
    segmented.addTarget(self, action: #selector(handleSegmentChange), for: .valueChanged)
    if #available(iOS 26.0, *) {
      // iOS 26 默认胶囊分段自绘背景，显式置空让系统走 Liquid Glass 版本。
      segmented.selectedSegmentTintColor = nil
    }

    for subview in [segmented, container] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    let topConstraint = segmented.topAnchor.constraint(
      equalTo: view.safeAreaLayoutGuide.topAnchor,
      constant: TiebaExploreSurface.pageTopInset
    )
    segmentedTopConstraint = topConstraint
    NSLayoutConstraint.activate([
      topConstraint,
      segmented.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
      segmented.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
      container.topAnchor.constraint(equalTo: segmented.bottomAnchor, constant: 10),
      container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      container.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      container.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    show(0)
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyChromeInset()
  }

  /// 外层头部高度（相对安全区顶）= chromeTopInset − safeAreaInsets.top，夹到 ≥0。
  private func applyChromeInset() {
    let extra = max(chromeTopInset - view.safeAreaInsets.top, 0)
    segmentedTopConstraint?.constant = TiebaExploreSurface.pageTopInset + extra
  }

  /// 主题变化：容器底色 + 分段色 + 两个子页各自重刷。
  func screenThemeDidChange() {
    view.backgroundColor = TiebaChromeTheme.current.background
    for page in pages {
      (page as? TiebaSquareThemeable)?.squareThemeDidChange()
    }
  }

  @objc private func handleSegmentChange() {
    guard segmented.selectedSegmentIndex != activeIndex else { return }
    TiebaSceneHaptics.fire("segment")
    show(segmented.selectedSegmentIndex)
  }

  private func show(_ index: Int) {
    guard index >= 0, index < pages.count else { return }
    let next = pages[index]
    if activeIndex >= 0, pages.indices.contains(activeIndex), pages[activeIndex] === next {
      return
    }
    for child in children where child !== next {
      detach(child)
    }
    if next.parent !== self {
      attach(next)
    }
    view.bringSubviewToFront(container)
    next.view.isHidden = false
    if activeIndex >= 0, pages.indices.contains(activeIndex), pages[activeIndex] !== next {
      pages[activeIndex].view.isHidden = true
    }
    activeIndex = index
    (next as? TiebaSquareReloadable)?.squareReloadIfNeeded()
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

  private func detach(_ child: UIViewController) {
    guard child.parent === self else { return }
    child.willMove(toParent: nil)
    child.view.removeFromSuperview()
    child.removeFromParent()
  }
}

/// 子页首次出现时才发请求（Explore 只有在用户切换到「广场」分段时才会 attach 容器，
/// 因此这里就是「进入广场」的时机；两个子页共用一条协议，各自判 loaded）。
@MainActor
protocol TiebaSquareReloadable: AnyObject {
  func squareReloadIfNeeded()
}
