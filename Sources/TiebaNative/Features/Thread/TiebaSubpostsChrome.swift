// 楼中楼页的阅读 chrome：父楼滚出后的吸顶上下文条 + 底部内容工具栏。
//
// 与帖子页同一套语言：单层实色 + 1px 中性细线、16pt 页面边距 / iPad 700 居中列、
// 无玻璃/无重阴影；吸顶条过渡 200ms 透明 + 4pt 位移，Reduce Motion 直接终态。

import UIKit

// MARK: - 吸顶紧凑上下文条（父楼滚出后出现，可点回父楼）

@MainActor
final class TiebaSubpostsContextBar: UIControl {
  static let height: CGFloat = TiebaThreadReadingStyle.contextBarHeight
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
    setNeedsLayout()
  }

  func applyPalette(_ palette: TiebaFeedRowPalette) {
    refreshTypography()
    backgroundColor = palette.card
    primaryLabel.textColor = palette.text
    secondaryLabel.textColor = TiebaAccessibleColors.metadata
    hairlineView.backgroundColor = TiebaThreadReadingStyle.hairlineColor()
  }

  /// 父楼上下文：楼层标题 +「用户名 · 父楼摘要」。
  func configure(floor: String, authorName: String, summary: String) {
    refreshTypography()
    let trimmedFloor = floor.trimmingCharacters(in: .whitespacesAndNewlines)
    let primary = trimmedFloor.isEmpty ? "回复此楼" : "回复第\(trimmedFloor)楼"
    let name = authorName.trimmingCharacters(in: .whitespacesAndNewlines)
    let author = name.isEmpty ? "吧友" : name
    let text = summary.trimmingCharacters(in: .whitespacesAndNewlines)
    let secondary = text.isEmpty ? author : "\(author) · \(text)"
    if primaryLabel.text != primary { primaryLabel.text = primary }
    if secondaryLabel.text != secondary { secondaryLabel.text = secondary }
    accessibilityLabel = text.isEmpty
      ? "\(primary)，\(author)"
      : "\(primary)，\(author)，\(text)"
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
    let total = primaryHeight + gap + secondaryHeight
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

// MARK: - 楼中楼底部内容工具栏（回复此楼 / 点赞 / 更多）

@MainActor
final class TiebaSubpostsBottomBar: TiebaReadingBarSurfaceView {
  enum Action {
    case reply
    case agree
  }

  var onAction: ((Action) -> Void)?
  var onCopyLink: (() -> Void)?
  var onShare: (() -> Void)?
  var onCopyContent: (() -> Void)?

  static let height: CGFloat = TiebaThreadReadingStyle.bottomBarHeight
  static let bottomMargin: CGFloat = TiebaThreadReadingStyle.bottomBarBottomMargin
  static let contentClearance: CGFloat = TiebaThreadReadingStyle.bottomBarClearance
  static var contentInset: CGFloat { TiebaThreadReadingStyle.bottomBarContentInset }

  private let replyButton = TiebaReadingBarButton(frame: .zero)
  private let likeButton = TiebaReadingBarButton(frame: .zero)
  private let moreButton = TiebaReadingBarButton(frame: .zero)
  private let buttonStack = UIStackView()
  private var palette: TiebaFeedRowPalette = .default
  private var observedHasAgree: Bool?
  private var observedZanNum: Int?
  private var observedCanUseFloor: Bool?
  private var observedPalette: TiebaFeedRowPalette?
  private var observedTypographyGeneration: UInt64 = .max
  private var traitRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    buttonStack.axis = .horizontal
    buttonStack.distribution = .fillEqually
    buttonStack.alignment = .fill
    addSubview(buttonStack)
    for button in [replyButton, likeButton, moreButton] {
      buttonStack.addArrangedSubview(button)
    }
    replyButton.addTarget(self, action: #selector(handleReply), for: .touchUpInside)
    likeButton.addTarget(self, action: #selector(handleAgree), for: .touchUpInside)
    moreButton.showsMenuAsPrimaryAction = true
    moreButton.accessibilityLabel = "更多操作"
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (bar: TiebaSubpostsBottomBar, _: UITraitCollection) in
      bar.refreshColorsAndTypography()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func layoutSubviews() {
    super.layoutSubviews()
    buttonStack.frame = bounds.insetBy(dx: 4, dy: 4)
    applySurface(palette: palette)
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let hit = super.hitTest(point, with: event)
    if hit === self { return nil }
    return hit
  }

  func configure(
    hasAgree: Bool,
    zanNum: Int,
    canUseFloor: Bool,
    palette: TiebaFeedRowPalette
  ) {
    let typography = TiebaTypography.generation
    if observedHasAgree == hasAgree, observedZanNum == zanNum,
       observedCanUseFloor == canUseFloor, observedPalette == palette,
       observedTypographyGeneration == typography
    {
      return
    }
    observedHasAgree = hasAgree
    observedZanNum = zanNum
    observedCanUseFloor = canUseFloor
    observedPalette = palette
    observedTypographyGeneration = typography
    self.palette = palette
    applyPaletteInternal()
  }

  func applyPalette(_ palette: TiebaFeedRowPalette) {
    observedPalette = palette
    self.palette = palette
    applyPaletteInternal()
  }

  private func refreshColorsAndTypography() {
    applyPaletteInternal()
  }

  private func applyPaletteInternal() {
    applySurface(palette: palette)
    let hasAgree = observedHasAgree ?? false
    let zanNum = observedZanNum ?? 0
    replyButton.configure(
      icon: "bubble.left",
      title: "回复此楼",
      count: nil,
      emphasis: .primary,
      iconTint: palette.primary,
      titleTint: palette.primary,
      fill: palette.primary.withAlphaComponent(0.14),
      palette: palette
    )
    replyButton.accessibilityLabel = "回复此楼"
    replyButton.accessibilityHint = "当前版本暂不支持回复"
    likeButton.configure(
      icon: hasAgree ? "heart.fill" : "heart",
      title: hasAgree ? "已赞" : "点赞",
      count: zanNum > 0 ? TiebaForumFormat.count(zanNum) : nil,
      emphasis: .standard,
      iconTint: hasAgree ? palette.liked : TiebaAccessibleColors.icon,
      titleTint: TiebaAccessibleColors.metadata,
      fill: .clear,
      palette: palette
    )
    likeButton.accessibilityLabel = hasAgree ? "取消点赞" : "点赞"
    likeButton.accessibilityTraits = hasAgree ? [.button, .selected] : .button
    likeButton.accessibilityValue = zanNum > 0 ? "\(zanNum)" : nil
    moreButton.configure(
      icon: "ellipsis",
      title: "更多",
      count: nil,
      emphasis: .standard,
      iconTint: TiebaAccessibleColors.metadata,
      titleTint: TiebaAccessibleColors.metadata,
      fill: .clear,
      palette: palette
    )
    moreButton.accessibilityLabel = "更多操作"
    moreButton.accessibilityHint = "复制链接、分享或复制内容"
    rebuildMoreMenu(canUseFloor: observedCanUseFloor ?? false)
    setNeedsLayout()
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

  @objc private func handleReply() { onAction?(.reply) }
  @objc private func handleAgree() { onAction?(.agree) }
}
