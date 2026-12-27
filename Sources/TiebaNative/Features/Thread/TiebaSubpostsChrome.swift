// 楼中楼页的阅读 chrome：父楼滚出后的吸顶上下文条 + 底部内容工具栏。
//
// 父楼上下文条与原生阅读工具栏独立布局。

import UIKit

// MARK: - 吸顶紧凑上下文条（父楼滚出后出现，可点回父楼）

@MainActor
final class TiebaSubpostsContextBar: UIControl {
  override var intrinsicContentSize: CGSize {
    let detail = secondaryLabel.text?.isEmpty == false ? ceil(secondaryFont.lineHeight) + 1 : 0
    return CGSize(width: UIView.noIntrinsicMetric, height: max(TiebaThreadReadingStyle.contextBarHeight,
      ceil(primaryFont.lineHeight) + detail + 12))
  }
  private let primaryLabel = UILabel()
  private let secondaryLabel = UILabel()
  private let hairlineView = UIView()
  private var primaryFont = TiebaThreadReadingStyle.contextBarPrimaryFont()
  private var secondaryFont = TiebaThreadReadingStyle.contextBarSecondaryFont()
  private var traitRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = false
    backgroundColor = .clear
    clipsToBounds = true
    primaryLabel.numberOfLines = 1
    primaryLabel.lineBreakMode = .byTruncatingTail
    primaryLabel.isUserInteractionEnabled = false
    secondaryLabel.numberOfLines = 1
    secondaryLabel.lineBreakMode = .byTruncatingTail
    secondaryLabel.isUserInteractionEnabled = false
    for label in [primaryLabel, secondaryLabel] {
      label.isAccessibilityElement = false
      addSubview(label)
    }
    hairlineView.isUserInteractionEnabled = false
    addSubview(hairlineView)
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityHint = "回到父楼"
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (bar: TiebaSubpostsContextBar, _: UITraitCollection) in
      bar.refreshTypography()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// 动态字号/应用界面字号变化时重算两行字体（调用方在配置/配色时顺带刷新）。
  func refreshTypography() {
    primaryFont = TiebaThreadReadingStyle.contextBarPrimaryFont()
    secondaryFont = TiebaThreadReadingStyle.contextBarSecondaryFont()
    if primaryLabel.font != primaryFont { primaryLabel.font = primaryFont }
    if secondaryLabel.font != secondaryFont { secondaryLabel.font = secondaryFont }
    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  func applyPalette(_ palette: TiebaFeedRowPalette) {
    refreshTypography()
    if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled,
      !UIAccessibility.isDarkerSystemColorsEnabled {
      backgroundColor = .clear
      hairlineView.isHidden = true
    } else {
      backgroundColor = palette.card
      hairlineView.isHidden = false
    }
    primaryLabel.textColor = palette.text
    secondaryLabel.textColor = TiebaAccessibleColors.metadata
    hairlineView.backgroundColor = TiebaThreadReadingStyle.hairlineColor()
  }

  /// 第一行标识父楼，第二行保留原话。
  func configure(floor: String, authorName: String, summary: String) {
    refreshTypography()
    let trimmedFloor = floor.trimmingCharacters(in: .whitespacesAndNewlines)
    let name = authorName.trimmingCharacters(in: .whitespacesAndNewlines)
    let author = name.isEmpty ? "吧友" : name
    let text = summary.trimmingCharacters(in: .whitespacesAndNewlines)
    let primary = trimmedFloor.isEmpty ? author : "\(trimmedFloor) 楼 · \(author)"
    if primaryLabel.text != primary { primaryLabel.text = primary }
    if secondaryLabel.text != text {
      secondaryLabel.text = text
      invalidateIntrinsicContentSize()
    }
    accessibilityLabel = text.isEmpty ? primary : "\(primary)，\(text)"
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard bounds.width > 0, bounds.height > 0 else { return }
    let inset = TiebaLayout.horizontalContentInset(for: bounds.width)
    let contentX = inset
    let contentW = max(bounds.width - inset * 2, 0)
    let primaryHeight = ceil(primaryFont.lineHeight)
    let secondaryHeight = ceil(secondaryFont.lineHeight)
    let gap: CGFloat = 1
    let total = primaryHeight + (secondaryLabel.text?.isEmpty == false ? gap + secondaryHeight : 0)
    let startY = max((bounds.height - total) / 2, 2)
    primaryLabel.frame = CGRect(
      x: contentX, y: startY, width: contentW, height: primaryHeight
    )
    secondaryLabel.frame = CGRect(
      x: contentX,
      y: primaryLabel.frame.maxY + gap,
      width: contentW,
      height: secondaryHeight
    )
    let line = TiebaThreadReadingStyle.hairline(for: traitCollection.displayScale)
    hairlineView.frame = CGRect(
      x: 0, y: bounds.height - line, width: bounds.width, height: line
    )
  }

  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      primaryLabel.alpha = isHighlighted ? 0.72 : 1
    }
  }
}

// MARK: - 楼中楼底部内容工具栏（点赞 / 更多）

@MainActor
final class TiebaSubpostsBottomBar: TiebaReadingToolbar {
  enum Action {
    case agree
  }

  var onAction: ((Action) -> Void)?
  var onCopyLink: (() -> Void)?
  var onShare: (() -> Void)?
  var onCopyContent: (() -> Void)?

  private var menuHasFloor: Bool?

  override init(frame: CGRect) {
    super.init(frame: frame)
    installItems(target: self, action: #selector(handleAgree))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func configure(hasAgree: Bool, zanNum: Int, canUseFloor: Bool, palette: TiebaFeedRowPalette) {
    updateLike(hasAgree, count: zanNum, palette: palette)
    guard menuHasFloor != canUseFloor else { return }
    menuHasFloor = canUseFloor
    rebuildMoreMenu(canUseFloor: canUseFloor)
  }

  private func rebuildMoreMenu(canUseFloor: Bool) {
    var actions: [UIMenuElement] = [
      UIAction(
        title: "复制链接",
        image: UIImage(systemName: "link")
      ) { [weak self] _ in
        self?.onCopyLink?()
      }
    ]
    if canUseFloor {
      actions.append(
        UIAction(
          title: "复制内容",
          image: UIImage(systemName: "doc.on.doc")
        ) { [weak self] _ in
          self?.onCopyContent?()
        }
      )
      actions.append(
        UIAction(
          title: "分享",
          image: UIImage(systemName: "square.and.arrow.up")
        ) { [weak self] _ in
          self?.onShare?()
        }
      )
    }
    moreButton.menu = UIMenu(children: actions)
  }

  @objc private func handleAgree() { onAction?(.agree) }
}
