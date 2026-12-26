// 消息根屏的页内轻量分段栏（回复我的 / 提到我的 / 收到的赞）。
//
// 取代系统 UISegmentedControl / 玻璃胶囊：中性文字 + 选中项品牌可读色，
// 2pt 下划线指示器在换段落定时 0.2s 平滑横移（Reduce Motion 直接落终态），
// 标题旁保留真实未读计数（TiebaNotificationCounts，0 隐藏 / 99+ 上限）。
// Dynamic Type 放大后三段放不下时整栏横向滚动，不裁切标题与徽章。
import UIKit

@MainActor
final class TiebaMessageTabBar: UIView {
  let titles: [String]
  var onSelect: ((Int) -> Void)?

  private let scrollView = UIScrollView()
  private let contentView = UIView()
  private let indicatorView = UIView()
  private let hairlineView = UIView()
  private var items: [TiebaMessageTabItem] = []
  private(set) var selectedIndex = 0
  private var counts = TiebaNotificationCounts()
  private var heightConstraint: NSLayoutConstraint?
  private var typographyObservation: TiebaPreferenceObservation?
  private var contentSizeRegistration: UITraitChangeRegistration?

  /// 下划线指示器宽度（三段等宽固定，换段只做纯横向位移）。
  private let indicatorWidth: CGFloat = 24
  private let indicatorHeight: CGFloat = 2

  init(titles: [String]) {
    self.titles = titles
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

    contentView.backgroundColor = .clear
    scrollView.addSubview(contentView)

    for (index, title) in titles.enumerated() {
      let item = TiebaMessageTabItem(title: title)
      item.tag = index
      item.addTarget(self, action: #selector(handleItemTap(_:)), for: .touchUpInside)
      contentView.addSubview(item)
      items.append(item)
    }

    indicatorView.isUserInteractionEnabled = false
    indicatorView.backgroundColor = TiebaMessageStyle.accent
    contentView.addSubview(indicatorView)

    hairlineView.backgroundColor = TiebaMessageStyle.hairline
    addSubview(hairlineView)

    let height = heightAnchor.constraint(equalToConstant: preferredHeight())
    height.isActive = true
    heightConstraint = height

    applyTheme()
    applySelectionToItems()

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
    let hairline = TiebaMessageStyle.hairlineHeight
    let scrollHeight = max(bounds.height - hairline, 0)
    scrollView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: scrollHeight)
    hairlineView.frame = CGRect(
      x: 0, y: scrollHeight, width: bounds.width, height: min(hairline, max(bounds.height, 0)))

    let available = bounds.width
    guard available > 0, !items.isEmpty else {
      contentView.frame = .zero
      scrollView.contentSize = .zero
      return
    }

    let preferred = items.map { $0.preferredWidth() }
    let totalPreferred = preferred.reduce(0, +)
    let widths: [CGFloat]
    let contentWidth: CGFloat
    if totalPreferred <= available {
      // 放得下：在每项自然宽度上均分剩余空间，避免长标题项被平均宽裁切。
      let extra = (available - totalPreferred) / CGFloat(items.count)
      widths = preferred.map { $0 + extra }
      contentWidth = available
    } else {
      widths = preferred
      contentWidth = totalPreferred
    }

    contentView.frame = CGRect(x: 0, y: 0, width: contentWidth, height: scrollHeight)
    var x: CGFloat = 0
    for (index, item) in items.enumerated() {
      let width = widths[index]
      item.frame = CGRect(x: x, y: 0, width: width, height: scrollHeight)
      x += width
    }
    scrollView.contentSize = CGSize(width: contentWidth, height: scrollHeight)
    indicatorView.frame = indicatorFrame()
  }

  // MARK: - 接口

  func select(index: Int, animated: Bool) {
    guard items.indices.contains(index) else { return }
    let changed = selectedIndex != index
    let previousFrame = indicatorView.frame
    selectedIndex = index
    applySelectionToItems()
    guard bounds.width > 0 else {
      setNeedsLayout()
      return
    }
    // 选中态字重会改变各项自然宽度：先同步重排拿到准确目标帧，再把指示器放回旧帧
    // 做横移动画，避免布局在动画期间跑动把指示器直接写回终点。
    setNeedsLayout()
    layoutIfNeeded()
    let target = indicatorFrame()
    let shouldAnimate =
      animated && changed && !TiebaReduceMotion.isEnabled
      && previousFrame.width > 0 && target.width > 0 && window != nil
    if shouldAnimate {
      indicatorView.frame = previousFrame
      TiebaAnimation.animate(
        curve: .easeInOut,
        duration: TiebaAnimationDuration.tapFeedback,
        options: [.beginFromCurrentState, .allowUserInteraction]
      ) {
        self.indicatorView.frame = target
      }
    } else {
      indicatorView.frame = target
    }
    scrollSelectedIntoView(animated: shouldAnimate)
  }

  func updateCounts(_ counts: TiebaNotificationCounts) {
    self.counts = counts
    for (index, item) in items.enumerated() {
      item.setCount(count(for: index))
    }
    setNeedsLayout()
    if window != nil {
      layoutIfNeeded()
    }
  }

  func refreshTypography() {
    for item in items {
      item.applyStyle(selected: item.tag == selectedIndex)
    }
    let height = preferredHeight()
    if let heightConstraint, abs(heightConstraint.constant - height) > 0.5 {
      heightConstraint.constant = height
    }
    setNeedsLayout()
  }

  func applyTheme() {
    hairlineView.backgroundColor = TiebaMessageStyle.hairline
    indicatorView.backgroundColor = TiebaMessageStyle.accent
    for (index, item) in items.enumerated() {
      item.setCount(count(for: index))
      item.applyStyle(selected: index == selectedIndex)
    }
    setNeedsLayout()
  }

  // MARK: - 内部

  private func count(for index: Int) -> Int {
    switch index {
    case 0: return counts.reply
    case 1: return counts.at
    case 2: return counts.agree
    default: return 0
    }
  }

  private func preferredHeight() -> CGFloat {
    let titleFont = TiebaMessageStyle.tabTitleFont(selected: true)
    let badgeFont = TiebaMessageStyle.tabBadgeFont
    let badgeHeight = ceil(badgeFont.lineHeight) + TiebaDesignSystem.Space.xxs * 2
    let contentHeight = max(ceil(titleFont.lineHeight), badgeHeight)
    return max(
      48,
      contentHeight + TiebaDesignSystem.Space.m
    )
  }

  private func applySelectionToItems() {
    for (index, item) in items.enumerated() {
      item.applyStyle(selected: index == selectedIndex)
    }
  }

  private func indicatorFrame() -> CGRect {
    guard items.indices.contains(selectedIndex) else { return .zero }
    let itemFrame = items[selectedIndex].frame
    let width = min(indicatorWidth, max(itemFrame.width, 0))
    return CGRect(
      x: itemFrame.midX - width / 2,
      y: max(contentView.bounds.height - indicatorHeight, 0),
      width: width,
      height: indicatorHeight
    )
  }

  private func scrollSelectedIntoView(animated: Bool) {
    guard scrollView.contentSize.width > scrollView.bounds.width + 0.5,
      items.indices.contains(selectedIndex)
    else { return }
    let frame = items[selectedIndex].frame.insetBy(dx: -TiebaDesignSystem.Space.s, dy: 0)
    scrollView.scrollRectToVisible(frame, animated: animated && !TiebaReduceMotion.isEnabled)
  }

  @objc private func handleItemTap(_ sender: UIControl) {
    guard sender.tag != selectedIndex else { return }
    onSelect?(sender.tag)
  }
}

/// 单个页内分段：标题 + 真实未读数徽章；命中区为整栏高度（>= 48pt）。
@MainActor
private final class TiebaMessageTabItem: UIControl {
  private let title: String
  private let titleLabel = UILabel()
  private let badgeContainer = UIView()
  private let badgeLabel = UILabel()
  private let stack = UIStackView()
  private var count = 0

  init(title: String) {
    self.title = title
    super.init(frame: .zero)
    backgroundColor = .clear
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityLabel = title

    titleLabel.text = title
    titleLabel.numberOfLines = 1
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.isAccessibilityElement = false

    badgeLabel.numberOfLines = 1
    badgeLabel.textAlignment = .center
    badgeLabel.isAccessibilityElement = false
    badgeLabel.translatesAutoresizingMaskIntoConstraints = false
    badgeContainer.addSubview(badgeLabel)
    badgeContainer.layer.cornerRadius = TiebaMessageStyle.microRadius
    badgeContainer.layer.cornerCurve = .continuous
    badgeContainer.clipsToBounds = true
    badgeContainer.isHidden = true
    badgeContainer.isAccessibilityElement = false

    NSLayoutConstraint.activate([
      badgeLabel.leadingAnchor.constraint(
        equalTo: badgeContainer.leadingAnchor, constant: TiebaDesignSystem.Space.xs),
      badgeLabel.trailingAnchor.constraint(
        equalTo: badgeContainer.trailingAnchor, constant: -TiebaDesignSystem.Space.xs),
      badgeLabel.topAnchor.constraint(
        equalTo: badgeContainer.topAnchor, constant: TiebaDesignSystem.Space.xxs),
      badgeLabel.bottomAnchor.constraint(
        equalTo: badgeContainer.bottomAnchor, constant: -TiebaDesignSystem.Space.xxs),
    ])

    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = TiebaDesignSystem.Space.xs
    stack.isUserInteractionEnabled = false
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(titleLabel)
    stack.addArrangedSubview(badgeContainer)
    addSubview(stack)

    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      stack.leadingAnchor.constraint(
        greaterThanOrEqualTo: leadingAnchor, constant: TiebaDesignSystem.Space.s),
      stack.trailingAnchor.constraint(
        lessThanOrEqualTo: trailingAnchor, constant: -TiebaDesignSystem.Space.s),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func preferredWidth() -> CGFloat {
    let titleWidth = ceil(
      titleLabel.sizeThatFits(
        CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
      ).width
    )
    var contentWidth = titleWidth
    if count > 0 {
      let labelWidth = ceil(
        badgeLabel.sizeThatFits(
          CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        ).width
      )
      let badgeWidth = labelWidth + TiebaDesignSystem.Space.xs * 2
      contentWidth += TiebaDesignSystem.Space.xs + badgeWidth
    }
    // 两侧各 8pt 内边距 + 1pt 计算余量，避免贴边截字。
    return max(44, ceil(contentWidth) + TiebaDesignSystem.Space.s * 2 + 1)
  }

  func setCount(_ count: Int) {
    self.count = max(count, 0)
    let hasUnread = self.count > 0
    badgeContainer.isHidden = !hasUnread
    badgeLabel.text = hasUnread ? (self.count > 99 ? "99+" : String(self.count)) : nil
    updateAccessibilityLabel()
  }

  func applyStyle(selected: Bool) {
    titleLabel.font = TiebaMessageStyle.tabTitleFont(selected: selected)
    titleLabel.textColor = selected
      ? TiebaMessageStyle.accent
      : TiebaChromeTheme.current.unselectedControl
    badgeLabel.font = TiebaMessageStyle.tabBadgeFont
    badgeLabel.textColor = TiebaMessageStyle.accent
    badgeContainer.backgroundColor = TiebaMessageStyle.badgeBackground
    accessibilityTraits = selected ? [.button, .selected] : [.button]
    updateAccessibilityLabel()
  }

  private func updateAccessibilityLabel() {
    accessibilityLabel = count > 0 ? "\(title)，\(count) 条未读" : title
  }

  override func accessibilityActivate() -> Bool {
    guard isEnabled else { return false }
    sendActions(for: .touchUpInside)
    return true
  }
}
