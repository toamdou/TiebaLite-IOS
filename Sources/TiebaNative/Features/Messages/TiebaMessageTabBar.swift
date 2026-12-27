// 消息三段沿用深链顺序，字号或未读数超出可用宽度时允许横滚。
import UIKit

@MainActor
final class TiebaMessageTabBar: UIView {
  let titles: [String]
  var onSelect: ((Int) -> Void)?

  private let scrollView = UIScrollView()
  private let segments: UISegmentedControl
  private var heightConstraint: NSLayoutConstraint?
  private var typographyObservation: TiebaPreferenceObservation?
  private var contentSizeRegistration: UITraitChangeRegistration?

  init(titles: [String]) {
    self.titles = titles
    segments = UISegmentedControl(items: titles)
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear
    clipsToBounds = true
    setUp()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func setUp() {
    scrollView.showsHorizontalScrollIndicator = false
    scrollView.showsVerticalScrollIndicator = false
    scrollView.alwaysBounceHorizontal = false
    scrollView.alwaysBounceVertical = false
    scrollView.isDirectionalLockEnabled = true
    scrollView.contentInsetAdjustmentBehavior = .never
    scrollView.backgroundColor = .clear
    scrollView.delaysContentTouches = false
    scrollView.canCancelContentTouches = true
    addSubview(scrollView)

    segments.selectedSegmentIndex = 0
    segments.apportionsSegmentWidthsByContent = true
    segments.addTarget(self, action: #selector(handleSelection), for: .valueChanged)
    scrollView.addSubview(segments)
    let height = heightAnchor.constraint(equalToConstant: 48)
    height.isActive = true
    heightConstraint = height
    applyTheme()
    refreshTypography()

    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (bar: TiebaMessageTabBar, _: UITraitCollection) in
      TiebaTypography.invalidateForSystemContentSizeCategoryChange()
      bar.refreshTypography()
    }
    typographyObservation = TiebaPreferenceChange.observe(
      keys: TiebaMessageSurface.typographyKeys
    ) { [weak self] in
      self?.refreshTypography()
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let viewportChanged = scrollView.bounds.size != bounds.size
    scrollView.frame = bounds
    let size = segments.intrinsicContentSize
    let width = max(bounds.width, ceil(size.width))
    let resized = viewportChanged || segments.bounds.width != width
    segments.frame = CGRect(x: 0, y: (bounds.height - size.height) / 2, width: width, height: size.height)
    scrollView.contentSize = CGSize(width: width, height: bounds.height)
    if resized { revealSelection(animated: false) }
  }

  func select(index: Int, animated: Bool) {
    guard titles.indices.contains(index) else { return }
    segments.selectedSegmentIndex = index
    revealSelection(animated: animated)
  }

  private func revealSelection(animated: Bool) {
    guard segments.bounds.width > scrollView.bounds.width, titles.count > 1 else { return }
    let fraction = CGFloat(segments.selectedSegmentIndex) / CGFloat(titles.count - 1)
    let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
    let offset = (segments.bounds.width - scrollView.bounds.width) * (rtl ? 1 - fraction : fraction)
    scrollView.setContentOffset(CGPoint(x: offset, y: 0), animated: animated && !TiebaReduceMotion.isEnabled)
  }

  func updateCounts(_ counts: TiebaNotificationCounts) {
    for (index, count) in [counts.reply, counts.at, counts.agree].enumerated() where titles.indices.contains(index) {
      let number = count > 99 ? "99+" : String(count)
      let title = count > 0 ? "\(titles[index]) · \(number)" : titles[index]
      if segments.titleForSegment(at: index) != title {
        segments.setTitle(title, forSegmentAt: index)
      }
    }
    setNeedsLayout()
  }

  func refreshTypography() {
    let font = TiebaSimpleText.cappedFont(
      size: TiebaDesignSystem.Typography.footnote, weight: .medium, maximumPointSize: 20)
    segments.setTitleTextAttributes([.font: font], for: .normal)
    heightConstraint?.constant = max(48, segments.intrinsicContentSize.height + 16)
    setNeedsLayout()
  }

  func applyTheme() {
    segments.tintColor = TiebaChromeTheme.current.tint
  }

  @objc private func handleSelection() {
    onSelect?(segments.selectedSegmentIndex)
  }
}
