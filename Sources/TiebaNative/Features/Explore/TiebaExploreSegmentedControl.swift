import UIKit

/// 标题与翻页进度共用一行。窄屏和大字体时允许水平滚动。
final class TiebaExploreNativeSegments: UIScrollView {
  var onSelect: ((Int) -> Void)?
  private let buttons: [UIButton]
  private let marker = UIView()
  private var progress: CGFloat = 0
  private var selected = 0
  private var committed = 0
  private var itemWidth: CGFloat = 0
  private var height: CGFloat = 48

  init(titles: [String]) {
    buttons = titles.map { title in
      let button = UIButton(type: .system)
      button.setTitle(title, for: .normal)
      return button
    }
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    contentInsetAdjustmentBehavior = .never
    showsHorizontalScrollIndicator = false
    scrollsToTop = false
    for (index, button) in buttons.enumerated() {
      button.addAction(UIAction { [weak self] _ in self?.onSelect?(index) }, for: .touchUpInside)
      addSubview(button)
    }
    marker.layer.cornerRadius = 1.5
    marker.isUserInteractionEnabled = false
    addSubview(marker)
    applyTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func applyTheme() {
    let font = TiebaSimpleText.font(size: 19, weight: .bold)
    height = max(48, ceil(font.lineHeight) + 22)
    itemWidth = buttons.reduce(56) { width, button in
      let text = (button.currentTitle ?? "") as NSString
      return max(width, ceil(text.size(withAttributes: [.font: font]).width) + 24)
    }
    marker.backgroundColor = TiebaChromeTheme.current.tint
    updateSelection()
    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  private func updateSelection() {
    for (index, button) in buttons.enumerated() {
      let active = selected == index
      button.titleLabel?.font = TiebaSimpleText.font(size: active ? 19 : 16, weight: active ? .bold : .medium)
      button.setTitleColor(active ? .label : TiebaChromeTheme.current.metadataLabel, for: .normal)
      button.accessibilityTraits = committed == index ? [.button, .selected] : .button
    }
  }

  // 字号随真实偏移连续变化，按钮热区和旁白选中态保持独立。
  private func updateTitleScale() {
    for (index, button) in buttons.enumerated() {
      let weight = max(0, 1 - abs(progress - CGFloat(index)))
      let scale = (16 + 3 * weight) / (selected == index ? 19 : 16)
      button.titleLabel?.transform = CGAffineTransform(scaleX: scale, y: scale)
    }
  }

  override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: height) }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard !buttons.isEmpty else { return }
    let width = max(itemWidth, bounds.width / CGFloat(buttons.count))
    let size = CGSize(width: width * CGFloat(buttons.count), height: bounds.height)
    let resized = contentSize != size
    if resized { contentSize = size }
    for (index, button) in buttons.enumerated() {
      button.frame = CGRect(x: CGFloat(index) * width, y: 0, width: width, height: bounds.height - 4)
    }
    marker.frame = CGRect(x: (progress + 0.5) * width - 11, y: bounds.height - 6, width: 22, height: 3)
    if resized { revealSelection() }
  }

  func setScrollProgress(_ value: CGFloat) {
    guard value.isFinite, !buttons.isEmpty else { return }
    progress = min(max(value, 0), CGFloat(buttons.count - 1))
    let index = Int(progress.rounded())
    if selected != index {
      selected = index
      updateSelection()
      revealSelection()
    }
    updateTitleScale()
    setNeedsLayout()
  }

  func finishScrollTracking(at index: Int) {
    guard buttons.indices.contains(index) else { return }
    committed = index
    setScrollProgress(CGFloat(index))
    updateSelection()
    revealSelection()
  }

  private func revealSelection() {
    guard buttons.indices.contains(selected), contentSize.width > bounds.width else { return }
    scrollRectToVisible(buttons[selected].frame, animated: false)
  }
}
