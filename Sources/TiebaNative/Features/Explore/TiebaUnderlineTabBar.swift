// 页内下划线分段/分类栏（话题页分段与热榜分类共用）：
//   · 无玻璃胶囊 / 无系统 segmented 厚重外观：只有文字 + 底部品牌色短线；
//   · 命中高度 ≥48pt；常规宽度够时等分铺满，超出/AX 字号时自然宽度横向滚动不截断；
//   · 指示线 0.2s easeOut 平滑横向移动，Reduce Motion 直接落终态；
//   · 样式全部走中性/可读语义色与 DesignSystem token。
import UIKit

struct TiebaUnderlineTabItem: Equatable {
  let id: String
  let title: String
}

final class TiebaUnderlineTabBar: UIView {
  var onSelect: ((String) -> Void)?

  private(set) var items: [TiebaUnderlineTabItem] = []
  private(set) var selectedId: String = ""

  private let scrollView = UIScrollView()
  private let contentView = UIView()
  private let indicator = UIView()
  private var buttons: [TiebaUnderlineTabButton] = []
  private var lastLayoutSize: CGSize = .zero
  private var isAnimatingIndicator = false
  private var traitRegistration: UITraitChangeRegistration?
  private var typographyObservation: TiebaPreferenceObservation?
  private static let indicatorWidth: CGFloat = 24
  private static let indicatorHeight: CGFloat = 3
  private static let indicatorAnimationKey = "tieba.underlineTab.indicator"

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isAccessibilityElement = false
    clipsToBounds = false
    scrollView.showsHorizontalScrollIndicator = false
    scrollView.showsVerticalScrollIndicator = false
    scrollView.alwaysBounceHorizontal = false
    scrollView.alwaysBounceVertical = false
    scrollView.contentInsetAdjustmentBehavior = .never
    scrollView.backgroundColor = .clear
    addSubview(scrollView)
    scrollView.addSubview(contentView)
    indicator.isUserInteractionEnabled = false
    indicator.isHidden = true
    indicator.backgroundColor = TiebaExploreSurface.brandForeground
    indicator.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    indicator.layer.cornerCurve = .continuous
    contentView.addSubview(indicator)

    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (bar: TiebaUnderlineTabBar, _: UITraitCollection) in
      bar.applyTheme()
      bar.refreshFonts()
      bar.invalidateIntrinsicContentSize()
      bar.setNeedsLayout()
    }
    typographyObservation = TiebaPreferenceChange.observe(keys: [
      TiebaTypography.uiSizeKey,
      TiebaTypography.bodySizeKey,
      TiebaTypography.followsBodyKey,
    ]) { [weak self] in
      guard let self else { return }
      self.applyTheme()
      self.refreshFonts()
      self.invalidateIntrinsicContentSize()
      self.setNeedsLayout()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var intrinsicContentSize: CGSize {
    CGSize(width: UIView.noIntrinsicMetric, height: Self.barHeight(for: traitCollection))
  }

  static func barHeight(for traits: UITraitCollection) -> CGFloat {
    let font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .semibold)
    return max(48, ceil(font.lineHeight) + 22)
  }

  /// 重建条目（仅在 id/标题序列变化时重建按钮；相同条目只同步选中态与字体）。
  func setItems(_ newItems: [TiebaUnderlineTabItem], selectedId newSelectedId: String) {
    let resolvedSelected: String
    if newItems.contains(where: { $0.id == newSelectedId }) {
      resolvedSelected = newSelectedId
    } else if let first = newItems.first {
      resolvedSelected = first.id
    } else {
      resolvedSelected = ""
    }
    let itemsChanged = newItems != items
    let selectionChanged = resolvedSelected != selectedId || items.isEmpty
    items = newItems
    selectedId = resolvedSelected
    if itemsChanged {
      rebuildButtons()
    }
    applyTheme()
    refreshFonts()
    if itemsChanged || selectionChanged {
      updateSelection(animated: false, scroll: false)
    } else {
      indicator.isHidden = selectedId.isEmpty
      refreshButtonSelectionStyles()
      setNeedsLayout()
    }
    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  func setSelected(_ id: String, animated: Bool) {
    guard items.contains(where: { $0.id == id }) else { return }
    guard id != selectedId else { return }
    selectedId = id
    updateSelection(animated: animated, scroll: true)
  }

  func applyTheme() {
    indicator.backgroundColor = TiebaExploreSurface.brandForeground
    refreshButtonSelectionStyles()
  }

  func refreshTypography() {
    applyTheme()
    refreshFonts()
    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  private static func selectedFont() -> UIFont {
    TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .semibold)
  }

  private static func normalFont() -> UIFont {
    TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .medium)
  }

  private func refreshFonts() {
    let selectedFont = Self.selectedFont()
    let normalFont = Self.normalFont()
    for button in buttons {
      button.titleLabel.font = button.isSelectedTab ? selectedFont : normalFont
    }
  }

  private func refreshButtonSelectionStyles() {
    let selectedColor = TiebaChromeTheme.current.labelColor
    let normalColor = TiebaChromeTheme.current.unselectedControl
    for button in buttons {
      button.applyStyle(selectedColor: selectedColor, normalColor: normalColor)
    }
  }

  private func rebuildButtons() {
    for button in buttons {
      button.removeFromSuperview()
    }
    buttons.removeAll()
    let multiple = items.count > 1
    for (index, item) in items.enumerated() {
      let button = TiebaUnderlineTabButton(title: item.title, id: item.id)
      button.tag = index
      button.accessibilityHint = multiple ? "切换分类" : nil
      button.addTarget(self, action: #selector(handleTap(_:)), for: .touchUpInside)
      contentView.addSubview(button)
      buttons.append(button)
    }
    contentView.bringSubviewToFront(indicator)
    refreshFonts()
  }

  @objc private func handleTap(_ sender: TiebaUnderlineTabButton) {
    guard items.indices.contains(sender.tag) else { return }
    let id = items[sender.tag].id
    guard id != selectedId else { return }
    selectedId = id
    updateSelection(animated: true, scroll: true)
    onSelect?(id)
  }

  private func updateSelection(animated: Bool, scroll: Bool) {
    let selectedFont = Self.selectedFont()
    let normalFont = Self.normalFont()
    var selectedButton: TiebaUnderlineTabButton?
    for button in buttons {
      let isSelected = button.itemId == selectedId
      button.isSelectedTab = isSelected
      button.titleLabel.font = isSelected ? selectedFont : normalFont
      if isSelected { selectedButton = button }
    }
    refreshButtonSelectionStyles()
    guard let selectedButton else {
      indicator.isHidden = true
      isAnimatingIndicator = false
      return
    }
    indicator.isHidden = false
    let previousFrame = indicator.frame
    let canAnimate = animated
      && !TiebaReduceMotion.isEnabled
      && window != nil
      && previousFrame.width > 0
    isAnimatingIndicator = canAnimate
    layoutIfNeeded()
    let targetFrame = indicatorFrame(for: selectedButton)
    if canAnimate {
      indicator.layer.removeAnimation(forKey: Self.indicatorAnimationKey)
      indicator.frame = previousFrame
      UIView.animate(
        withDuration: TiebaAnimationDuration.tapFeedback,
        delay: 0,
        options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
        animations: {
          self.indicator.frame = targetFrame
        },
        completion: { [weak self] _ in
          self?.isAnimatingIndicator = false
        }
      )
    } else {
      isAnimatingIndicator = false
      indicator.layer.removeAnimation(forKey: Self.indicatorAnimationKey)
      indicator.frame = targetFrame
    }
    if scroll {
      let visible = selectedButton.frame.insetBy(dx: -16, dy: 0)
      scrollView.scrollRectToVisible(
        visible, animated: animated && !TiebaReduceMotion.isEnabled)
    }
  }

  private func indicatorFrame(for button: TiebaUnderlineTabButton) -> CGRect {
    let width = Self.indicatorWidth
    let height = Self.indicatorHeight
    let barHeight = max(bounds.height, Self.barHeight(for: traitCollection))
    return CGRect(
      x: button.frame.midX - width / 2,
      y: barHeight - height - 5,
      width: width,
      height: height
    )
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let size = bounds.size
    let barHeight = max(bounds.height, Self.barHeight(for: traitCollection))
    scrollView.frame = CGRect(x: 0, y: 0, width: size.width, height: barHeight)
    guard size.width > 0, !items.isEmpty else {
      contentView.frame = .zero
      scrollView.contentSize = .zero
      return
    }
    let selectedFont = Self.selectedFont()
    let naturalWidths: [CGFloat] = items.map { item in
      let textWidth = ceil(
        (item.title as NSString).size(withAttributes: [.font: selectedFont]).width)
      return max(44, textWidth + 32)
    }
    let totalNatural = naturalWidths.reduce(0, +)
    let equalWidth = items.isEmpty ? 0 : size.width / CGFloat(items.count)
    let distribute = items.count > 1
      && totalNatural <= size.width
      && naturalWidths.allSatisfy { $0 <= equalWidth + 0.5 }
    let widths: [CGFloat]
    let contentWidth: CGFloat
    if distribute {
      widths = Array(repeating: equalWidth, count: items.count)
      contentWidth = size.width
    } else {
      widths = naturalWidths
      contentWidth = max(totalNatural, size.width)
    }
    contentView.frame = CGRect(x: 0, y: 0, width: contentWidth, height: barHeight)
    scrollView.contentSize = CGSize(width: contentWidth, height: barHeight)
    var x: CGFloat = 0
    for (index, button) in buttons.enumerated() {
      let width = widths.indices.contains(index) ? widths[index] : 0
      button.frame = CGRect(x: x, y: 0, width: width, height: barHeight)
      x += width
    }
    if size != lastLayoutSize {
      // 尺寸变化（旋转/分屏/字号变化）时取消在途指示线动画，直接按新布局落位。
      isAnimatingIndicator = false
      indicator.layer.removeAnimation(forKey: Self.indicatorAnimationKey)
    }
    if let selected = buttons.first(where: { $0.itemId == selectedId }) {
      indicator.isHidden = false
      if !isAnimatingIndicator {
        indicator.frame = indicatorFrame(for: selected)
      }
    } else {
      indicator.isHidden = true
    }
    lastLayoutSize = size
  }
}

private final class TiebaUnderlineTabButton: UIControl {
  let titleLabel = UILabel()
  let itemId: String
  var isSelectedTab = false

  init(title: String, id: String) {
    self.itemId = id
    super.init(frame: .zero)
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityLabel = title
    titleLabel.text = title
    titleLabel.textAlignment = .center
    titleLabel.numberOfLines = 1
    titleLabel.lineBreakMode = .byClipping
    titleLabel.isUserInteractionEnabled = false
    addSubview(titleLabel)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyStyle(selectedColor: UIColor, normalColor: UIColor) {
    titleLabel.textColor = isSelectedTab ? selectedColor : normalColor
    var traits = accessibilityTraits
    if isSelectedTab {
      traits.insert(.selected)
    } else {
      traits.remove(.selected)
    }
    accessibilityTraits = traits
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    titleLabel.frame = bounds
  }

  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      alpha = isHighlighted ? 0.6 : 1
    }
  }
}
