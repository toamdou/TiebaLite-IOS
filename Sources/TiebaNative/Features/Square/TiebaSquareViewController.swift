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
  private let segmented = TiebaScaledSegmentedControl(scaledTitles: ["找吧", "签到榜"])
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
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint

    segmented.selectedSegmentIndex = 0
    segmented.accessibilityLabel = "广场分区"
    segmented.setContentCompressionResistancePriority(.required, for: .horizontal)
    // 宽度由下方宽度约束定（iPhone 铺满、iPad 封顶居中），不再用 required hugging 把宽度钉在 intrinsic。
    segmented.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    segmented.addTarget(self, action: #selector(handleSegmentChange), for: .valueChanged)
    if #available(iOS 26.0, *) {
      // iOS 26 默认胶囊分段自绘背景，显式置空让系统走 Liquid Glass 版本。
      segmented.selectedSegmentTintColor = nil
    }

    for subview in [segmented, container] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    let safe = view.safeAreaLayoutGuide
    let topConstraint = segmented.topAnchor.constraint(
      equalTo: safe.topAnchor,
      constant: TiebaExploreSurface.pageTopInset
    )
    segmentedTopConstraint = topConstraint
    // iPad 可读宽度：分段封顶 360pt 居中，横屏/刘海屏左右让位安全区。
    let widthFill = segmented.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -32)
    widthFill.priority = UILayoutPriority(999)
    let widthCapped = segmented.widthAnchor.constraint(equalToConstant: 360)
    widthCapped.priority = UILayoutPriority(998)
    NSLayoutConstraint.activate([
      topConstraint,
      segmented.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
      segmented.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
      widthFill,
      widthCapped,
      container.topAnchor.constraint(equalTo: segmented.bottomAnchor, constant: 10),
      container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      container.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      container.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    applyChromeInset()
    show(0)
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyChromeInset()
  }

  /// 外层头部高度（相对安全区顶）= chromeTopInset − safeAreaInsets.top，夹到 ≥0。
  private func applyChromeInset() {
    // `chromeTopInset` 在 Explore 装配阶段就会下发：未加载视图时只记值，
    // 否则读 `view` 会提前触发 viewDidLoad / 首屏请求，破坏广场懒挂载。
    guard isViewLoaded else { return }
    let extra = max(chromeTopInset - view.safeAreaInsets.top, 0)
    segmentedTopConstraint?.constant = TiebaExploreSurface.pageTopInset + extra
  }

  /// 主题变化：容器底色 + 分段色 + 两个子页各自重刷。
  /// 未加载视图时不提前触发 viewDidLoad（Explore 切主题会无条件转发到本容器；
  /// 否则未进过「广场」就提前挂载子页并发出首屏请求）；加载时自会读取最新主题。
  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    for page in pages where page.parent === self {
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
    // 子页只 attach 一次并常驻：切换只切可见性，不 detach/reattach，
    // 这样列表滚动位置、已加载数据与在途请求都不丢（P2-7）。
    for (offset, page) in pages.enumerated() where offset != index {
      guard page.parent === self else { continue }
      page.view.isHidden = true
    }
    if next.parent !== self {
      attach(next)
    }
    view.bringSubviewToFront(container)
    next.view.isHidden = false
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

}

/// 子页首次出现时才发请求（Explore 只有在用户切换到「广场」分段时才会 attach 容器，
/// 因此这里就是「进入广场」的时机；两个子页共用一条协议，各自判 loaded）。
@MainActor
protocol TiebaSquareReloadable: AnyObject {
  func squareReloadIfNeeded()
}
