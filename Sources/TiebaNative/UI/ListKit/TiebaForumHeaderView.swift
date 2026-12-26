// 吧页滚动头（Hero）：连续阅读面的一部分，不再是独立悬浮卡片。
//
// 结构（自上而下）：
//   头像 56 + 吧名 22 semibold / 会员·帖子元信息 + 关注/签到（视觉 32，命中 ≥44）
//   简介（最多 2 行） + 等级次级信息（Lv 徽标 + 3pt 弱进度条）
//   一级分段（热门/最新/精品，取自真实 boards / 回退语义）：短横线指示器，无系统分段材质
//   底部 1px 细分割线（与吸顶板块栏、帖子流共享同一页面表面）
//
// 交互仍经 onAction 外传（动作 = TiebaForumHeaderAction），payload 只带头像转场测量矩形。
import UIKit

/// 吧页头动作（原字符串动作名的类型化）。
public enum TiebaForumHeaderAction {
  case card
  /// 吧头像：转场矩形是视图测量值，走 onAction 的 payload 字典（frameX/Y/W/H）。
  case avatar
  case follow
  case sign
  case segment(index: Int)
  case sort(sortType: Int)
  case clearClassify
  case classifyPicker
}

/// 吧页统一表面（Hero / 吸顶板块栏 / 帖子流 / 骨架共用，避免多层背景承托与灰带）。
nonisolated enum TiebaForumSurface {
  /// 唯一主背景：主题页面底（亮纯白 / 暗系统黑底 / 自定义主题底优先）。
  static var pageBackground: UIColor { TiebaChromeTheme.current.groupedBackground }

  /// 统一细分割线：1 物理像素、alpha 0.10（增强对比 0.18），亮暗自适应。
  static let hairlineColor: UIColor = UIColor { traits in
    let alpha: CGFloat = traits.accessibilityContrast == .high ? 0.18 : 0.10
    let base: UIColor = traits.userInterfaceStyle == .dark ? .white : .black
    return base.resolvedColor(with: traits).withAlphaComponent(alpha)
  }

  static func hairlineThickness(displayScale: CGFloat) -> CGFloat {
    1 / max(displayScale, 1)
  }
}

/// 吧页头几何常量（视觉规范：页面边距 16、头像 56、吧名 22 semibold、
/// 操作按钮视觉 32 / 命中 ≥44、一级分段高 44、圆角仅 6/10/16）。
enum TiebaForumHeaderMetrics {
  /// 完整 Hero 头像（规范 52–64；滚动收缩后的导航紧凑头像走 28–32）。
  static let avatarSize: CGFloat = 56
  /// 滚动收缩后的紧凑导航头像。
  static let compactAvatarSize: CGFloat = 28
  /// 页面左右边距（全仓唯一对齐线 16pt）。
  static let horizontalInset: CGFloat = TiebaDesignSystem.Space.m
  /// 外层左右边距（语义别名，保持既有调用兼容）。
  static let cardInset: CGFloat = TiebaDesignSystem.Space.m
  /// 主卡圆角（连续面不再画独立卡片，保留常量供旧引用）。
  static let cardCornerRadius: CGFloat = TiebaDesignSystem.Radius.card
  /// 关注/签到按钮视觉高（32；命中区由 TiebaForumHeaderActionButton 外扩到 44）。
  static let actionButtonHeight: CGFloat = 32
  /// 主卡内边距（语义别名）。
  static let cardPadding: CGFloat = TiebaDesignSystem.Space.m
  /// 一级分段默认行高（命中 ≥44）。
  static let primaryRowHeight: CGFloat = 44
  /// 简介最多展示行数（AX 档放开）。
  static let introMaxLines = 2
  /// 等级弱进度条高度。
  static let levelProgressHeight: CGFloat = 3
  /// 一级分段字号（Typography.body）。
  static let primaryFontSize: CGFloat = TiebaDesignSystem.Typography.body
}

/// 页头动作按钮：视觉高 32（命中区纵向外扩到 44）。横向已有最小宽 44，
/// 只做纵向扩展，避免相邻按钮热区重叠。
private final class TiebaForumHeaderActionButton: UIButton {
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return false }
    let dy = max((44 - bounds.height) / 2, 0)
    let dx = max((44 - bounds.width) / 2, 0)
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }
}

// MARK: - 一级分段（页内下划线样式，无 UISegmentedControl 材质/背景）

@MainActor
final class TiebaForumPrimaryTabsView: UIView {
  var onSelect: ((Int) -> Void)?

  private let scrollView = UIScrollView()
  private let indicator = UIView()
  private var buttons: [TiebaForumHitTargetButton] = []
  private var titles: [String] = []
  private var boardIndexes: [Int] = []
  private var selectedBoardIndex: Int?
  private var accentColor: UIColor = TiebaChromeTheme.current.tint
  private var unselectedColor: UIColor = TiebaChromeTheme.current.unselectedControl
  private var lastLayoutSize: CGSize = .zero
  private var needsScrollSelectedIntoView = true
  private var needsIndicatorSync = true
  private var traitRegistration: UITraitChangeRegistration?

  private static let itemSpacing: CGFloat = 20
  private static let horizontalPadding: CGFloat = 0
  private static let indicatorWidth: CGFloat = 22
  private static let indicatorHeight: CGFloat = 2
  private static let minimumHitWidth: CGFloat = 44

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isOpaque = false
    clipsToBounds = false
    scrollView.backgroundColor = .clear
    scrollView.showsHorizontalScrollIndicator = false
    scrollView.showsVerticalScrollIndicator = false
    scrollView.alwaysBounceVertical = false
    scrollView.alwaysBounceHorizontal = false
    scrollView.contentInsetAdjustmentBehavior = .never
    scrollView.isDirectionalLockEnabled = true
    addSubview(scrollView)
    indicator.isUserInteractionEnabled = false
    indicator.layer.cornerCurve = .continuous
    indicator.isHidden = true
    scrollView.addSubview(indicator)
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (view: TiebaForumPrimaryTabsView, _: UITraitCollection) in
      view.refreshForContentSizeChange()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var intrinsicContentSize: CGSize {
    CGSize(width: naturalContentWidth(), height: currentBarHeight())
  }

  private func naturalContentWidth() -> CGFloat {
    guard !titles.isEmpty else { return 0 }
    let font = Self.measureFont(selected: true)
    var total: CGFloat = Self.horizontalPadding * 2
    for (index, title) in titles.enumerated() {
      let textWidth = ceil((title as NSString).size(withAttributes: [.font: font]).width)
      total += max(textWidth + 8, Self.minimumHitWidth)
      if index < titles.count - 1 { total += Self.itemSpacing }
    }
    return ceil(total)
  }

  func refreshForContentSizeChange() {
    needsIndicatorSync = true
    invalidateIntrinsicContentSize()
    refreshButtonAppearance()
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    scrollView.frame = bounds
    let height = bounds.height > 0 ? bounds.height : currentBarHeight()
    layoutButtons(height: height)
    let sizeChanged = bounds.size != lastLayoutSize
    // 指示器只在 tick 后更新位置；尺寸不变且不在等待同步时不要打断进行中的横向位移。
    if sizeChanged {
      lastLayoutSize = bounds.size
      needsIndicatorSync = true
      needsScrollSelectedIntoView = true
    }
    if needsIndicatorSync {
      needsIndicatorSync = false
      moveIndicator(animated: false)
    }
    if needsScrollSelectedIntoView, scrollView.bounds.width > 0 {
      needsScrollSelectedIntoView = false
      scrollSelectedIntoView(animated: false)
    }
  }

  // MARK: - 对外 API

  func setItems(titles: [String], boardIndexes: [Int], selectedBoardIndex: Int?, animated: Bool) {
    let normalizedIndexes = boardIndexes.count == titles.count
      ? boardIndexes
      : Array(0..<titles.count)
    let itemsChanged = titles != self.titles || normalizedIndexes != self.boardIndexes
    if itemsChanged {
      self.titles = titles
      self.boardIndexes = normalizedIndexes
      rebuildButtons()
      needsScrollSelectedIntoView = true
      needsIndicatorSync = true
      invalidateIntrinsicContentSize()
      setNeedsLayout()
    }
    let selectionChanged = selectedBoardIndex != self.selectedBoardIndex
    self.selectedBoardIndex = selectedBoardIndex
    refreshButtonAppearance()
    guard !itemsChanged else { return }
    if bounds.width <= 0 {
      needsIndicatorSync = true
    } else {
      moveIndicator(animated: animated && selectionChanged)
      if animated && selectionChanged { scrollSelectedIntoView(animated: true) }
    }
  }

  func applyColors(accent: UIColor, unselected: UIColor) {
    guard accent != accentColor || unselected != unselectedColor else { return }
    accentColor = accent
    unselectedColor = unselected
    indicator.backgroundColor = accentColor
    refreshButtonAppearance()
  }


  // MARK: - 内部

  private func currentBarHeight() -> CGFloat {
    let font = Self.measureFont(selected: true)
    return max(
      TiebaForumHeaderMetrics.primaryRowHeight,
      ceil(font.lineHeight) + TiebaDesignSystem.Space.m * 2
    )
  }

  private static func measureFont(selected: Bool) -> UIFont {
    TiebaSimpleText.font(
      size: TiebaForumHeaderMetrics.primaryFontSize,
      weight: selected ? .semibold : .medium
    )
  }

  private func rebuildButtons() {
    for button in buttons { button.removeFromSuperview() }
    buttons.removeAll(keepingCapacity: true)
    for (index, title) in titles.enumerated() {
      let button = TiebaForumHitTargetButton(type: .system)
      button.tag = index
      button.setTitle(title, for: .normal)
      button.titleLabel?.numberOfLines = 1
      button.titleLabel?.lineBreakMode = .byTruncatingTail
      button.addTarget(self, action: #selector(handleTap(_:)), for: .touchUpInside)
      scrollView.addSubview(button)
      buttons.append(button)
    }
    indicator.isHidden = buttons.isEmpty
    indicator.backgroundColor = accentColor
    refreshButtonAppearance()
  }

  private func selectedButtonIndex() -> Int? {
    if let selectedBoardIndex, let idx = boardIndexes.firstIndex(of: selectedBoardIndex) {
      return idx
    }
    return nil
  }

  private func refreshButtonAppearance() {
    let selected = selectedButtonIndex()
    let selectedFont = Self.measureFont(selected: true)
    let normalFont = Self.measureFont(selected: false)
    for (index, button) in buttons.enumerated() {
      let isSelected = index == selected
      button.titleLabel?.font = isSelected ? selectedFont : normalFont
      button.setTitleColor(isSelected ? accentColor : unselectedColor, for: .normal)
      button.accessibilityTraits = isSelected ? [.button, .selected] : .button
    }
    indicator.backgroundColor = accentColor
  }

  private func layoutButtons(height: CGFloat) {
    guard !buttons.isEmpty else {
      scrollView.contentSize = .zero
      indicator.isHidden = true
      return
    }
    let font = Self.measureFont(selected: true)
    let barHeight = max(height, currentBarHeight())
    var x = Self.horizontalPadding
    for (index, button) in buttons.enumerated() {
      let title = titles[index] as NSString
      let textWidth = ceil(title.size(withAttributes: [.font: font]).width)
      let width = max(textWidth + 8, Self.minimumHitWidth)
      button.frame = CGRect(x: x, y: 0, width: width, height: barHeight)
      x += width + Self.itemSpacing
    }
    let contentWidth = max(x - Self.itemSpacing + Self.horizontalPadding, scrollView.bounds.width)
    scrollView.contentSize = CGSize(width: contentWidth, height: barHeight)
    indicator.isHidden = selectedButtonIndex() == nil
    indicator.layer.cornerRadius = Self.indicatorHeight / 2
  }

  private func indicatorFrame(for button: UIButton, barHeight: CGFloat) -> CGRect {
    let width = min(Self.indicatorWidth, max(button.bounds.width - 16, 14))
    let y = max(barHeight - Self.indicatorHeight - 3, 0)
    return CGRect(
      x: button.frame.midX - width / 2,
      y: y,
      width: width,
      height: Self.indicatorHeight
    )
  }

  private func moveIndicator(animated: Bool) {
    guard let idx = selectedButtonIndex(), buttons.indices.contains(idx) else {
      indicator.isHidden = true
      return
    }
    let height = bounds.height > 0 ? bounds.height : currentBarHeight()
    let target = indicatorFrame(for: buttons[idx], barHeight: height)
    indicator.isHidden = false
    guard target.width > 0, target.height > 0 else { return }
    let apply = {
      self.indicator.frame = target
    }
    guard animated, !TiebaReduceMotion.isEnabled, TiebaMotionWiring.allowsDecorativeMotion,
      window != nil,
      abs(indicator.frame.minX - target.minX) > 0.5 || abs(indicator.frame.width - target.width) > 0.5
    else {
      UIView.performWithoutAnimation(apply)
      return
    }
    UIView.animate(
      withDuration: TiebaAnimationDuration.stateChange,
      delay: 0,
      options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction],
      animations: apply
    )
  }

  private func scrollSelectedIntoView(animated: Bool) {
    guard let idx = selectedButtonIndex(), buttons.indices.contains(idx),
      scrollView.bounds.width > 0
    else { return }
    let target = buttons[idx].frame
    let centeredX = target.midX - scrollView.bounds.width / 2
    let maxOffset = max(scrollView.contentSize.width - scrollView.bounds.width, 0)
    let clamped = min(max(centeredX, 0), maxOffset)
    scrollView.setContentOffset(
      CGPoint(x: clamped, y: 0),
      animated: animated && !TiebaReduceMotion.isEnabled
    )
  }

  @objc private func handleTap(_ sender: UIButton) {
    let index = sender.tag
    guard buttons.indices.contains(index), boardIndexes.indices.contains(index) else { return }
    let boardIndex = boardIndexes[index]
    guard boardIndex != selectedBoardIndex else { return }
    TiebaSceneHaptics.fire("segment")
    selectedBoardIndex = boardIndex
    refreshButtonAppearance()
    moveIndicator(animated: true)
    scrollSelectedIntoView(animated: true)
    onSelect?(boardIndex)
  }
}

// MARK: - 紧凑导航标题（页头收起后随折叠进度显隐）

@MainActor
final class TiebaForumCompactTitleView: UIView {
  private let avatarView = TiebaForumAvatarView(
    size: TiebaForumHeaderMetrics.compactAvatarSize
  )
  private let nameLabel = UILabel()
  private var forumName = ""
  private var avatarURL = ""
  private var appliedVisibility: CGFloat = -1
  private var traitRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isOpaque = false
    avatarView.isUserInteractionEnabled = false
    nameLabel.font = Self.titleFont()
    nameLabel.textColor = .label
    nameLabel.numberOfLines = 1
    nameLabel.lineBreakMode = .byTruncatingTail
    nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    nameLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let stack = UIStackView(arrangedSubviews: [avatarView, nameLabel])
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = TiebaDesignSystem.Space.s
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
      heightAnchor.constraint(equalToConstant: 32),
      avatarView.widthAnchor.constraint(equalToConstant: TiebaForumHeaderMetrics.compactAvatarSize),
      avatarView.heightAnchor.constraint(equalToConstant: TiebaForumHeaderMetrics.compactAvatarSize),
    ])
    isAccessibilityElement = false
    accessibilityTraits = .header
    alpha = 0
    accessibilityElementsHidden = true
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (view: TiebaForumCompactTitleView, _: UITraitCollection) in
      view.refreshForContentSizeChange()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private static func titleFont() -> UIFont {
    TiebaSimpleText.cappedFont(
      size: TiebaDesignSystem.Typography.title,
      weight: .semibold,
      maximumPointSize: 24,
      textStyle: .headline
    )
  }

  override var intrinsicContentSize: CGSize {
    let font = Self.titleFont()
    let textWidth = ceil(((nameLabel.text ?? "") as NSString).size(withAttributes: [.font: font]).width)
    let natural = TiebaForumHeaderMetrics.compactAvatarSize
      + TiebaDesignSystem.Space.s + textWidth
    return CGSize(
      width: min(max(natural, TiebaForumHeaderMetrics.compactAvatarSize), 220),
      height: 32
    )
  }

  func update(forumName: String, avatarURL: String) {
    let name = forumName.trimmingCharacters(in: .whitespacesAndNewlines)
    let nameChanged = self.forumName != name
    let urlChanged = self.avatarURL != avatarURL
    guard nameChanged || urlChanged else { return }
    self.forumName = name
    self.avatarURL = avatarURL
    let display = name.isEmpty ? "" : "\(name)吧"
    nameLabel.text = display
    accessibilityLabel = display
    nameLabel.font = Self.titleFont()
    invalidateIntrinsicContentSize()
    superview?.setNeedsLayout()
    avatarView.configure(url: avatarURL, initial: name)
  }

  func setVisibility(_ progress: CGFloat) {
    let clamped = min(max(progress.isFinite ? progress : 0, 0), 1)
    guard abs(clamped - appliedVisibility) > 0.001 else { return }
    appliedVisibility = clamped
    alpha = clamped
    let hidden = clamped < 0.02
    accessibilityElementsHidden = hidden
    isAccessibilityElement = !hidden
  }

  func refreshForContentSizeChange() {
    nameLabel.font = Self.titleFont()
    nameLabel.textColor = .label
    invalidateIntrinsicContentSize()
    setNeedsLayout()
    superview?.setNeedsLayout()
  }
}

// MARK: - 吧页头视图

final class TiebaForumHeaderView: UIView, TiebaKindListHeaderView {
  var onAction: ((TiebaKindListHeaderAction, [String: Any]) -> Void)?

  private var spec: [String: Any] = [:]
  private var palette: TiebaSimpleRowPalette = .default
  private var heightCache: (width: CGFloat, category: UIContentSizeCategory, height: CGFloat)?
  private var appliedCapsuleFont: UIFont?
  private var appliedSortMenuType: Int?
  private var appliedPrimaryTab: Int?
  private var traitRegistration: UITraitChangeRegistration?

  // 根容器：页面边距 16，无卡片/无阴影/无玻璃；底部由 1px 细线收口。
  private let root = UIStackView()
  private let headerRow = TiebaAvatarHeaderRow(
    avatarSize: TiebaForumHeaderMetrics.avatarSize,
    avatarSpacing: TiebaDesignSystem.Space.ms,
    columnSpacing: TiebaDesignSystem.Space.ms,
    titleSpacing: TiebaDesignSystem.Space.xxs
  )
  private let nameLabel = UILabel()
  private let metaLabel = UILabel()
  private let followButton = TiebaForumHeaderActionButton(type: .system)
  private let followedChip = TiebaForumHeaderActionButton(type: .system)
  private let signButton = TiebaForumHeaderActionButton(type: .system)
  private let signedChip = TiebaForumHeaderActionButton(type: .system)
  private let axActionStack = UIStackView()
  private let introLabel = UILabel()

  // 等级次级信息（从主视觉降级：小徽标 + 3pt 弱进度条 + 经验值；不改数据/功能）
  private let levelRow = UIStackView()
  private let levelBadge = TiebaMemberBadgeLabel()
  private let levelTrack = UIView()
  private let levelFill = UIView()
  private let levelLabel = UILabel()
  private var levelFillWidth: NSLayoutConstraint?

  // 一级分段（热门/最新/精品，取自真实 boards / 回退）+ 行尾上下文排序/分类入口
  private let primaryRow = UIStackView()
  private let primaryTabs = TiebaForumPrimaryTabsView()
  private let primarySpacer = UIView()
  private let contextRow = UIStackView()
  private let sortButton = TiebaForumHitTargetButton(type: .system)
  private let classifyChip = TiebaForumHitTargetButton(type: .system)
  private let classifyButton = TiebaForumHitTargetButton(type: .system)
  private let hairline = UIView()

  private var hidesBoardRows = false

  private var avatar: TiebaForumAvatarView { headerRow.avatarView }
  private var titleColumn: UIStackView { headerRow.titleColumn }
  private var buttonRow: UIStackView { headerRow.actionRow }

  init(spec: [String: Any]) {
    self.spec = spec
    super.init(frame: .zero)
    backgroundColor = TiebaForumSurface.pageBackground
    clipsToBounds = false
    build()
    applySpec()
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (view: TiebaForumHeaderView, _: UITraitCollection) in
      TiebaTypography.invalidateForSystemContentSizeCategoryChange()
      view.backgroundColor = TiebaForumSurface.pageBackground
      view.applySpec()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyPalette(_ palette: TiebaSimpleRowPalette) {
    guard palette != self.palette else {
      backgroundColor = TiebaForumSurface.pageBackground
      return
    }
    self.palette = palette
    applySpec()
  }

  /// 数据落地只更新字段，不换视图（关注/签到后重建会把展开中的菜单顶掉）。
  func update(spec: [String: Any]) {
    self.spec = spec
    applySpec()
  }

  private static func contentWidth(forHeaderWidth width: CGFloat) -> CGFloat {
    max(width - TiebaForumHeaderMetrics.horizontalInset * 2, 1)
  }

  func headerHeight(forWidth width: CGFloat) -> CGFloat {
    let category = traitCollection.preferredContentSizeCategory
    if let cache = heightCache, cache.width == width, cache.category == category {
      return cache.height
    }
    let contentWidth = Self.contentWidth(forHeaderWidth: width)
    let ax = category.isAccessibilityCategory
    let avatarColumn =
      TiebaForumHeaderMetrics.avatarSize + TiebaDesignSystem.Space.ms
    if ax {
      let column = max(contentWidth - avatarColumn, 1)
      nameLabel.preferredMaxLayoutWidth = column
      metaLabel.preferredMaxLayoutWidth = column
    } else {
      let buttonWidth = buttonRow.isHidden
        ? 0
        : buttonRow.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width
      let buttonColumn = buttonWidth > 0
        ? buttonWidth + TiebaDesignSystem.Space.ms
        : 0
      let column = max(contentWidth - avatarColumn - buttonColumn, 1)
      nameLabel.preferredMaxLayoutWidth = column
      metaLabel.preferredMaxLayoutWidth = column
    }
    introLabel.preferredMaxLayoutWidth = contentWidth
    let target = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
    let height = ceil(
      systemLayoutSizeFitting(
        target,
        withHorizontalFittingPriority: .required,
        verticalFittingPriority: .fittingSizeLevel
      ).height
    )
    heightCache = (width, category, height)
    return height
  }

  // MARK: - 构建

  private func build() {
    root.axis = .vertical
    root.spacing = TiebaDesignSystem.Space.s
    root.alignment = .fill
    root.isLayoutMarginsRelativeArrangement = true
    root.layoutMargins = UIEdgeInsets(
      top: TiebaForumHeaderMetrics.horizontalInset,
      left: TiebaForumHeaderMetrics.horizontalInset,
      bottom: 0,
      right: TiebaForumHeaderMetrics.horizontalInset
    )
    root.insetsLayoutMarginsFromSafeArea = false
    root.translatesAutoresizingMaskIntoConstraints = false
    addSubview(root)
    NSLayoutConstraint.activate([
      root.leadingAnchor.constraint(equalTo: leadingAnchor),
      root.trailingAnchor.constraint(equalTo: trailingAnchor),
      root.topAnchor.constraint(equalTo: topAnchor),
      root.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    // 吧名 + 元信息
    avatar.isUserInteractionEnabled = true
    avatar.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleAvatarTap)))
    avatar.setContentHuggingPriority(.required, for: .horizontal)
    avatar.setContentCompressionResistancePriority(.required, for: .horizontal)
    titleColumn.isUserInteractionEnabled = true
    titleColumn.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleCardTap)))
    nameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.heading, weight: .semibold
    )
    nameLabel.textColor = palette.base.text
    // 长吧名完整换行，不截断；行数交给压缩换行自然撑高。
    nameLabel.numberOfLines = 0
    nameLabel.lineBreakMode = .byWordWrapping
    metaLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular
    )
    metaLabel.textColor = TiebaAccessibleColors.metadata
    metaLabel.numberOfLines = 0
    metaLabel.lineBreakMode = .byWordWrapping
    titleColumn.addArrangedSubview(nameLabel)
    titleColumn.addArrangedSubview(metaLabel)

    configureCapsuleButton(followButton, style: .prominent)
    configureCapsuleButton(followedChip, style: .quiet)
    configureCapsuleButton(signButton, style: .quiet)
    configureCapsuleButton(signedChip, style: .quiet)
    signedChip.isUserInteractionEnabled = false
    followButton.addAction(
      UIAction { [weak self] _ in self?.onAction?(.forum(.follow), [:]) },
      for: .touchUpInside
    )
    followedChip.addAction(
      UIAction { [weak self] _ in self?.onAction?(.forum(.follow), [:]) },
      for: .touchUpInside
    )
    signButton.addAction(
      UIAction { [weak self] _ in self?.onAction?(.forum(.sign), [:]) },
      for: .touchUpInside
    )
    buttonRow.spacing = TiebaDesignSystem.Space.s
    for button in [followButton, followedChip, signButton, signedChip] {
      button.heightAnchor.constraint(
        greaterThanOrEqualToConstant: TiebaForumHeaderMetrics.actionButtonHeight
      ).isActive = true
      button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
      buttonRow.addArrangedSubview(button)
    }
    root.addArrangedSubview(headerRow)

    axActionStack.axis = .vertical
    axActionStack.alignment = .fill
    axActionStack.spacing = max(
      TiebaDesignSystem.Space.s,
      44 - TiebaForumHeaderMetrics.actionButtonHeight
    )
    axActionStack.isHidden = true
    root.addArrangedSubview(axActionStack)

    // 简介（最多 2 行；AX 档放开）
    introLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular
    )
    introLabel.textColor = TiebaAccessibleColors.metadata
    introLabel.numberOfLines = TiebaForumHeaderMetrics.introMaxLines
    introLabel.lineBreakMode = .byTruncatingTail
    introLabel.isUserInteractionEnabled = true
    introLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleCardTap)))
    root.addArrangedSubview(introLabel)

    // 等级次级信息：弱化的一行（不再是首屏主视觉）
    levelBadge.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.caption, weight: .semibold
    )
    levelBadge.contentInsets = UIEdgeInsets(top: 1, left: 5, bottom: 1, right: 5)
    levelBadge.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    levelBadge.layer.cornerCurve = .continuous
    levelBadge.clipsToBounds = true
    levelBadge.setContentHuggingPriority(.required, for: .horizontal)
    levelBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

    levelTrack.layer.cornerRadius = TiebaForumHeaderMetrics.levelProgressHeight / 2
    levelTrack.layer.cornerCurve = .continuous
    levelTrack.clipsToBounds = false
    levelTrack.setContentHuggingPriority(.defaultLow, for: .horizontal)
    levelTrack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    levelFill.layer.cornerRadius = TiebaForumHeaderMetrics.levelProgressHeight / 2
    levelFill.layer.cornerCurve = .continuous
    levelFill.translatesAutoresizingMaskIntoConstraints = false
    levelTrack.addSubview(levelFill)
    let trackHeight = levelTrack.heightAnchor.constraint(
      equalToConstant: TiebaForumHeaderMetrics.levelProgressHeight
    )
    NSLayoutConstraint.activate([
      trackHeight,
      levelTrack.widthAnchor.constraint(equalToConstant: 120),
      levelFill.heightAnchor.constraint(equalTo: levelTrack.heightAnchor),
      levelFill.leadingAnchor.constraint(equalTo: levelTrack.leadingAnchor),
      levelFill.topAnchor.constraint(equalTo: levelTrack.topAnchor),
    ])
    levelLabel.font = TiebaFont.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.caption, weight: .regular)
    )
    levelLabel.textColor = TiebaAccessibleColors.metadata
    levelLabel.setContentHuggingPriority(.required, for: .horizontal)
    levelLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    levelLabel.numberOfLines = 1
    levelRow.axis = .horizontal
    levelRow.spacing = TiebaDesignSystem.Space.s
    levelRow.alignment = .center
    levelRow.addArrangedSubview(levelBadge)
    levelRow.addArrangedSubview(levelTrack)
    levelRow.addArrangedSubview(levelLabel)
    root.addArrangedSubview(levelRow)

    // 一级分段 + 行尾上下文排序/分类（同一行，底部分割线由 hairline 统一收口）
    configureContextButtons()
    primaryRow.axis = .horizontal
    primaryRow.alignment = .center
    primaryRow.spacing = TiebaDesignSystem.Space.xs
    primaryTabs.setContentHuggingPriority(.defaultLow, for: .horizontal)
    primaryTabs.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    primaryTabs.onSelect = { [weak self] boardIndex in
      self?.onAction?(.forum(.segment(index: boardIndex)), [:])
    }
    contextRow.axis = .horizontal
    contextRow.alignment = .center
    contextRow.spacing = 2
    contextRow.setContentHuggingPriority(.required, for: .horizontal)
    contextRow.setContentCompressionResistancePriority(.required, for: .horizontal)
    contextRow.addArrangedSubview(sortButton)
    contextRow.addArrangedSubview(classifyChip)
    contextRow.addArrangedSubview(classifyButton)
    // 分页加载后一级分段由吸顶板块栏承担，Hero 只保留右对齐的排序/分类入口；
    // spacer 吃掉剩余宽度，避免 contextRow 被横向 stack 拉满。
    primarySpacer.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
    primarySpacer.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
    primarySpacer.isHidden = true
    primaryRow.addArrangedSubview(primaryTabs)
    primaryRow.addArrangedSubview(primarySpacer)
    primaryRow.addArrangedSubview(contextRow)
    root.addArrangedSubview(primaryRow)

    // 底部唯一分割线
    hairline.isUserInteractionEnabled = false
    hairline.backgroundColor = TiebaForumSurface.hairlineColor
    addSubview(hairline)

    for control in [followButton, followedChip, signButton, signedChip] {
      wirePressFeedback(control)
    }
  }

  private enum CapsuleStyle {
    case prominent
    case tinted
    case quiet
  }

  private func configureCapsuleButton(_ button: UIButton, style: CapsuleStyle) {
    var config: UIButton.Configuration
    switch style {
    case .prominent: config = .filled()
    case .tinted, .quiet: config = .tinted()
    }
    config.cornerStyle = .fixed
    config.background.cornerRadius = TiebaDesignSystem.Radius.micro
    // 视觉高 32：footnote 行高约 16 + 上下 8 → 32；命中区由子类外扩到 44。
    config.contentInsets = NSDirectionalEdgeInsets(
      top: 8, leading: style == .quiet ? 12 : 14, bottom: 8, trailing: style == .quiet ? 12 : 14
    )
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var out = incoming
      out.font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.footnote, weight: .semibold
      )
      return out
    }
    config.titleLineBreakMode = .byTruncatingTail
    button.configuration = config
  }

  private func configureContextButtons() {
    var sortConfig = UIButton.Configuration.plain()
    sortConfig.image = UIImage(systemName: "arrow.up.arrow.down")
    sortConfig.imagePadding = TiebaDesignSystem.Space.xs
    sortConfig.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4)
    sortConfig.titleLineBreakMode = .byTruncatingTail
    sortConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var out = incoming
      out.font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.footnote, weight: .medium
      )
      return out
    }
    sortButton.configuration = sortConfig
    sortButton.contentHorizontalAlignment = .leading
    sortButton.showsMenuAsPrimaryAction = true
    sortButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

    var chipConfig = UIButton.Configuration.plain()
    chipConfig.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
    chipConfig.imagePlacement = .trailing
    chipConfig.imagePadding = TiebaDesignSystem.Space.xs
    chipConfig.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4)
    chipConfig.titleLineBreakMode = .byTruncatingTail
    chipConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var out = incoming
      out.font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.footnote, weight: .semibold
      )
      return out
    }
    classifyChip.configuration = chipConfig
    classifyChip.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    classifyChip.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    classifyChip.widthAnchor.constraint(lessThanOrEqualToConstant: 140).isActive = true
    classifyChip.addAction(
      UIAction { [weak self] _ in
        TiebaSceneHaptics.fire("press")
        self?.onAction?(.forum(.clearClassify), [:])
      }, for: .touchUpInside
    )

    var classifyConfig = UIButton.Configuration.plain()
    classifyConfig.image = UIImage(systemName: "line.3.horizontal.decrease.circle")
    classifyConfig.imagePadding = TiebaDesignSystem.Space.xs
    classifyConfig.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4)
    classifyConfig.titleLineBreakMode = .byTruncatingTail
    classifyConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var out = incoming
      out.font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.footnote, weight: .medium
      )
      return out
    }
    classifyButton.configuration = classifyConfig
    classifyButton.contentHorizontalAlignment = .leading
    classifyButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    classifyButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    classifyButton.addAction(
      UIAction { [weak self] _ in
        TiebaSceneHaptics.fire("sheet-present")
        self?.onAction?(.forum(.classifyPicker), [:])
      }, for: .touchUpInside
    )
  }

  // MARK: - spec → 视图

  private func applySpec() {
    applyAccessibleLayout()
    let cardSpec = spec["card"] as? [String: Any] ?? [:]
    let tab = TiebaNumericSafety.int(spec["tab"])
    let loggedIn = TiebaSimpleRowParser.bool(spec["loggedIn"]) ?? false
    let isLike = TiebaSimpleRowParser.bool(cardSpec["isLike"]) ?? false
    let isSigned = TiebaSimpleRowParser.bool(cardSpec["isSignIn"]) ?? false
    let contSignNum = TiebaNumericSafety.int(cardSpec["contSignNum"])
    let levelId = TiebaNumericSafety.int(cardSpec["levelId"])
    let curScore = TiebaNumericSafety.int(cardSpec["curScore"])
    let levelupScore = TiebaNumericSafety.int(cardSpec["levelupScore"])
    hidesBoardRows = TiebaSimpleRowParser.bool(spec["hideBoardRows"]) ?? false

    backgroundColor = TiebaForumSurface.pageBackground
    applyRootMargins()

    let forumName = TiebaSimpleRowParser.nonEmpty(cardSpec["name"])
      ?? TiebaSimpleRowParser.string(spec["forumName"])
      ?? ""
    nameLabel.text = forumName.isEmpty ? "" : "\(forumName)吧"
    nameLabel.textColor = palette.base.text
    avatar.accessibilityLabel = "查看\(forumName)吧头像"
    metaLabel.textColor = TiebaAccessibleColors.metadata
    metaLabel.text =
      "会员 \(TiebaForumFormat.count(TiebaNumericSafety.int(cardSpec["memberCount"]))) · 帖子 \(TiebaForumFormat.count(TiebaNumericSafety.int(cardSpec["threadCount"])))"
    avatar.configure(url: TiebaSimpleRowParser.string(cardSpec["avatar"]) ?? "", initial: forumName)

    // 等级徽标（登录 + 已关注 + 有等级才显示，与旧口径一致）
    let levelColor = levelId > 0 ? TiebaPostRowLayout.levelColor(levelId) : nil
    let showsLevel = loggedIn && isLike && levelColor != nil
    levelRow.isHidden = !showsLevel
    levelBadge.isHidden = !showsLevel
    if let levelColor, showsLevel {
      levelBadge.text = "Lv.\(levelId)"
      let badgeAlpha: CGFloat = traitCollection.accessibilityContrast == .high ? 0.28 : 0.16
      levelBadge.textColor = palette.base.text
      levelBadge.backgroundColor = levelColor.withAlphaComponent(badgeAlpha)
    }
    if showsLevel {
      let hasProgress = levelupScore > 0
      levelTrack.isHidden = !hasProgress
      levelLabel.text = hasProgress
        ? "\(min(curScore, levelupScore))/\(levelupScore)"
        : "经验 \(curScore)"
      levelTrack.backgroundColor = palette.surfaceSecondary
      levelFillWidth?.isActive = false
      levelFillWidth = levelFill.widthAnchor.constraint(
        equalTo: levelTrack.widthAnchor,
        multiplier: hasProgress
          ? min(max(Double(curScore) / Double(levelupScore), 0.0001), 1)
          : 0.0001
      )
      levelFillWidth?.isActive = true
      levelFill.backgroundColor = levelColor
      levelRow.isAccessibilityElement = true
      levelRow.accessibilityLabel = "等级 \(levelId)，经验 \(levelLabel.text ?? "")"
    } else {
      levelRow.isAccessibilityElement = false
    }

    // 关注 / 已关注 + 签到 / 已签到
    followButton.isHidden = isLike
    followedChip.isHidden = !isLike
    signButton.isHidden = !isLike || isSigned
    signedChip.isHidden = !isLike || !isSigned
    var followConfig = followButton.configuration
    followConfig?.title = "关注"
    followConfig?.image = UIImage(
      systemName: "plus",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)
    )
    followConfig?.imagePadding = 4
    followConfig?.baseBackgroundColor = palette.base.primary
    followConfig?.baseForegroundColor = TiebaChromeTheme.onTint(for: palette.base.primary)
    followButton.configuration = followConfig
    followButton.accessibilityLabel = "关注\(forumName)吧"
    var followedConfig = followedChip.configuration
    followedConfig?.title = "已关注"
    followedConfig?.baseBackgroundColor = TiebaChromeTheme.current.selectedBackground
    followedConfig?.baseForegroundColor = palette.base.primary
    followedChip.configuration = followedConfig
    followedChip.accessibilityLabel = "取消关注\(forumName)吧"
    var signConfig = signButton.configuration
    signConfig?.title = "签到"
    signConfig?.baseBackgroundColor = TiebaDesignSystem.Surface.color(.secondary)
    signConfig?.baseForegroundColor = TiebaAccessibleColors.metadata
    signButton.configuration = signConfig
    signButton.accessibilityLabel = "签到"
    var signedConfig = signedChip.configuration
    signedConfig?.title = contSignNum > 0 ? "已签到 \(contSignNum)天" : "已签到"
    signedConfig?.baseBackgroundColor = TiebaDesignSystem.Surface.color(.secondary)
    signedConfig?.baseForegroundColor = TiebaAccessibleColors.metadata
    signedChip.configuration = signedConfig
    signedChip.accessibilityLabel = "已签到"
    signedChip.accessibilityValue = contSignNum > 0 ? "连续\(contSignNum)天" : nil

    let intro = TiebaSimpleRowParser.string(cardSpec["intro"]) ?? ""
    introLabel.isHidden = intro.isEmpty
    introLabel.text = intro
    introLabel.textColor = TiebaAccessibleColors.metadata

    applyPrimaryTabsSpec(tab: tab)
    applyContextControlsSpec(tab: tab)
    applyRootMargins()
  }

  private func applyPrimaryTabsSpec(tab: Int) {
    let rawTitles = (spec["primaryTitles"] as? [Any])?.compactMap {
      TiebaSimpleRowParser.string($0)
    } ?? []
    let rawIndexes = (spec["primaryBoardIndexes"] as? [Any])?.map {
      TiebaNumericSafety.int($0)
    } ?? []
    let titles: [String]
    let indexes: [Int]
    if rawTitles.isEmpty {
      // 兼容旧 spec（未带 primaryTitles）：固定三档回退语义
      titles = ["热门", "最新", "精品"]
      indexes = [0, 1, 2]
    } else {
      titles = rawTitles
      indexes = rawIndexes.count == rawTitles.count ? rawIndexes : Array(0..<rawTitles.count)
    }
    let hidePrimaryTabs = TiebaSimpleRowParser.bool(spec["hidePrimaryTabs"]) ?? false
    primaryTabs.isHidden = titles.isEmpty || hidesBoardRows || hidePrimaryTabs
    primaryTabs.applyColors(
      accent: palette.base.primary,
      unselected: TiebaChromeTheme.current.unselectedControl
    )
    let shouldAnimate = appliedPrimaryTab != nil && appliedPrimaryTab != tab
    appliedPrimaryTab = tab
    primaryTabs.setItems(
      titles: titles,
      boardIndexes: indexes,
      selectedBoardIndex: tab,
      animated: shouldAnimate
    )
  }

  private func applyContextControlsSpec(tab: Int) {
    let showSort = TiebaSimpleRowParser.bool(spec["showSortControl"]) ?? (tab == 1)
    let showClassify = TiebaSimpleRowParser.bool(spec["showClassifyControl"]) ?? (tab == 2)
    let hasClassifies = TiebaSimpleRowParser.bool(spec["hasClassifies"]) ?? false
    let classifyLabel = TiebaSimpleRowParser.nonEmpty(spec["classifyLabel"]) ?? ""

    sortButton.isHidden = !showSort
    if showSort {
      let sortType = TiebaNumericSafety.int(spec["sortType"])
      var config = sortButton.configuration
      config?.title = sortType == 1 ? "按发帖时间" : "按回复时间"
      config?.baseForegroundColor = TiebaAccessibleColors.metadata
      sortButton.configuration = config
      sortButton.accessibilityLabel = "帖子排序"
      sortButton.accessibilityValue = sortType == 1 ? "按发帖时间" : "按回复时间"
      sortButton.accessibilityHint = "打开排序菜单"
      if appliedSortMenuType != sortType {
        appliedSortMenuType = sortType
        sortButton.menu = UIMenu(children: [
          sortAction(title: "按回复时间", value: 0, selected: sortType == 0),
          sortAction(title: "按发帖时间", value: 1, selected: sortType == 1),
        ])
      }
    }

    classifyChip.isHidden = !showClassify || classifyLabel.isEmpty
    if showClassify {
      var chipConfig = classifyChip.configuration
      chipConfig?.title = classifyLabel
      chipConfig?.baseForegroundColor = palette.base.primary
      classifyChip.configuration = chipConfig
      classifyChip.accessibilityLabel = classifyLabel.isEmpty ? nil : "清除分类：\(classifyLabel)"
    }

    let showsClassifyButton = showClassify && hasClassifies
    classifyButton.isHidden = !showsClassifyButton
    if showClassify {
      var config = classifyButton.configuration
      config?.title = "分类"
      config?.baseForegroundColor = TiebaAccessibleColors.metadata
      classifyButton.configuration = config
      classifyButton.accessibilityLabel = "选择分类"
    }
    let showsContextRow = showSort || !classifyChip.isHidden || showsClassifyButton
    contextRow.isHidden = !showsContextRow
    primarySpacer.isHidden = !(primaryTabs.isHidden && showsContextRow)
    primaryRow.isHidden = primaryTabs.isHidden && contextRow.isHidden
    applyRootMargins()
  }

  private func applyRootMargins() {
    root.layoutMargins = UIEdgeInsets(
      top: TiebaForumHeaderMetrics.horizontalInset,
      left: TiebaForumHeaderMetrics.horizontalInset,
      bottom: primaryRow.isHidden ? TiebaForumHeaderMetrics.horizontalInset : 0,
      right: TiebaForumHeaderMetrics.horizontalInset
    )
  }

  private func applyAccessibleLayout() {
    let ax = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    nameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.heading, weight: .semibold
    )
    metaLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular
    )
    introLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular
    )
    levelBadge.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.caption, weight: .semibold
    )
    levelLabel.font = TiebaFont.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.caption, weight: .regular)
    )
    levelLabel.numberOfLines = ax ? 0 : 1
    nameLabel.numberOfLines = 0
    nameLabel.lineBreakMode = .byWordWrapping
    metaLabel.numberOfLines = ax ? 0 : 2
    metaLabel.lineBreakMode = ax ? .byWordWrapping : .byTruncatingTail
    introLabel.numberOfLines = ax ? 0 : TiebaForumHeaderMetrics.introMaxLines
    introLabel.lineBreakMode = ax ? .byWordWrapping : .byTruncatingTail
    levelRow.axis = ax ? .vertical : .horizontal
    levelRow.alignment = ax ? .leading : .center
    levelRow.spacing = ax ? TiebaDesignSystem.Space.xs : TiebaDesignSystem.Space.s

    buttonRow.isHidden = ax
    axActionStack.isHidden = ax == false
    let targetStack = ax ? axActionStack : buttonRow
    for button in [followButton, followedChip, signButton, signedChip] {
      if button.superview !== targetStack {
        button.removeFromSuperview()
        targetStack.addArrangedSubview(button)
      }
    }

    let capsuleFont = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .semibold
    )
    if appliedCapsuleFont != capsuleFont {
      appliedCapsuleFont = capsuleFont
      let transformer = UIConfigurationTextAttributesTransformer { incoming in
        var out = incoming
        out.font = capsuleFont
        return out
      }
      for button in [followButton, followedChip, signButton, signedChip] {
        button.configuration?.titleTextAttributesTransformer = transformer
      }
    }
    primaryTabs.refreshForContentSizeChange()
    heightCache = nil
    invalidateIntrinsicContentSize()
    setNeedsLayout()
    superview?.setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let thickness = TiebaForumSurface.hairlineThickness(displayScale: traitCollection.displayScale)
    let inset = TiebaForumHeaderMetrics.horizontalInset
    hairline.backgroundColor = TiebaForumSurface.hairlineColor
    hairline.frame = CGRect(
      x: inset,
      y: max(bounds.height - thickness, 0),
      width: max(bounds.width - inset * 2, 0),
      height: thickness
    )
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    applyAccessibleLayout()
  }

  // MARK: - 排序菜单 / 按压反馈

  private func sortAction(title: String, value: Int, selected: Bool) -> UIAction {
    UIAction(title: title, state: selected ? .on : .off) { [weak self] _ in
      TiebaSceneHaptics.fire("toggle")
      self?.onAction?(.forum(.sort(sortType: value)), [:])
    }
  }

  private func wirePressFeedback(_ control: UIControl) {
    for event in [UIControl.Event.touchDown, .touchDragEnter] {
      control.addTarget(self, action: #selector(handlePressDown(_:)), for: event)
    }
    for event in [
      UIControl.Event.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit,
      .primaryActionTriggered,
    ] {
      control.addTarget(self, action: #selector(handlePressUp(_:)), for: event)
    }
  }

  @objc private func handlePressDown(_ control: UIControl) {
    TiebaLiquidAnimation.press(
      control, isPressed: true, animated: TiebaMotionWiring.isPressFeedbackAnimated)
  }

  @objc private func handlePressUp(_ control: UIControl) {
    TiebaLiquidAnimation.press(
      control, isPressed: false, animated: TiebaMotionWiring.isPressFeedbackAnimated)
  }

  @objc private func handleAvatarTap() {
    let frame = avatar.convert(avatar.bounds, to: nil)
    var payload: [String: Any] = [
      "frameX": Double(frame.minX),
      "frameY": Double(frame.minY),
      "frameW": Double(frame.width),
      "frameH": Double(frame.height),
    ]
    if let image = avatar.displayedImage { payload["sourceImage"] = image }
    onAction?(.forum(.avatar), payload)
  }

  @objc private func handleCardTap() {
    onAction?(.forum(.card), [:])
  }
}
