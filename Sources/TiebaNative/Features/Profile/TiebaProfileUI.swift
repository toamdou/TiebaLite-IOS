// 个人中心共享视觉组件（账号管理 / 编辑资料 / 收藏 / 历史 / 屏蔽 / 关注粉丝 / 我的 / 用户主页）。
//
import UIKit

// MARK: - 统一度量

enum TiebaProfileMetrics {
  /// 页面左右边距（16pt）。
  static let pageMargin: CGFloat = TiebaDesignSystem.Space.m
  /// 主内容列最大宽（700pt 居中列，两侧各 16pt 边距后的内容宽 = 668）。
  static let contentMaxWidth: CGFloat = TiebaLayout.maxContentWidth - TiebaDesignSystem.Space.m * 2
  /// 分段栏最小高（含指示器命中高度 44+；AX 可随换行增高）。
  static let segmentHeight: CGFloat = 48
  /// 主按钮 / 行最小命中高。
  static let minTapHeight: CGFloat = 44
  /// 列表行纵向内边距（12）。
  static let rowPaddingV: CGFloat = TiebaDesignSystem.Space.ms
  /// 吸顶紧凑身份栏高度。
  static let compactChromeHeight: CGFloat = 44
  /// 发丝线高度（1 物理像素）。实际绘制用 displayScale，默认 0.5。
  static let hairline: CGFloat = 0.5
}

// MARK: - 轻量语义色（跟主题 trait）

enum TiebaSelectionTone {
  /// 次级文字（元信息 / 副标题 / 弱标签）：约 55–68% label，增强对比提亮。
  static var secondaryText: UIColor {
    UIColor { traits in
      let alpha: CGFloat = traits.accessibilityContrast == .high
        ? 0.95 : (traits.userInterfaceStyle == .dark ? 0.68 : 0.58)
      return UIColor.label.resolvedColor(with: traits).withAlphaComponent(alpha)
    }
  }

  /// 三级文字（更弱的提示 / chevron）。
  static var tertiaryText: UIColor {
    UIColor { traits in
      let alpha: CGFloat = traits.accessibilityContrast == .high
        ? 0.82 : (traits.userInterfaceStyle == .dark ? 0.52 : 0.42)
      return UIColor.label.resolvedColor(with: traits).withAlphaComponent(alpha)
    }
  }

  /// 发丝线 / 分隔线：alpha 0.09（暗 0.12），增强对比提到 cardBorder 档。
  static var hairline: UIColor {
    UIColor { traits in
      if traits.accessibilityContrast == .high {
        return TiebaChromeTheme.current.cardBorder.resolvedColor(with: traits)
      }
      let alpha: CGFloat = traits.userInterfaceStyle == .dark ? 0.12 : 0.09
      return (traits.userInterfaceStyle == .dark ? UIColor.white : UIColor.black)
        .resolvedColor(with: traits).withAlphaComponent(alpha)
    }
  }

  /// 输入框 / 嵌套容器的细边（比 hairline 略明显，仍克制）。
  static var fieldBorder: UIColor {
    UIColor { traits in
      let alpha: CGFloat = traits.accessibilityContrast == .high
        ? (traits.userInterfaceStyle == .dark ? 0.20 : 0.16)
        : (traits.userInterfaceStyle == .dark ? 0.14 : 0.10)
      return (traits.userInterfaceStyle == .dark ? UIColor.white : UIColor.black)
        .resolvedColor(with: traits).withAlphaComponent(alpha)
    }
  }
}

/// 低饱和危险色：仅用于退出登录 / 移除账号 / 清除全部等弱危险操作。
enum TiebaDangerTone {
  static var foreground: UIColor {
    UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor(red: 1.0, green: 0.48, blue: 0.44, alpha: 1)
        : UIColor(red: 0.74, green: 0.24, blue: 0.22, alpha: 1)
    }
  }

  static var subtleBackground: UIColor {
    UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor.systemRed.resolvedColor(with: traits).withAlphaComponent(0.16)
        : UIColor.systemRed.resolvedColor(with: traits).withAlphaComponent(0.08)
    }
  }
}

// MARK: - 主卡片表面（16 圆角 / 无阴影，主题自适应）

class TiebaProfileCardView: UIView {
  private var traitRegistration: UITraitChangeRegistration?
  static var allowsPortrait: Bool { TiebaForumHeaderMetrics.allowsAvatar }

  // ListKit 的滚动头在构造完毕后才挂到窗口。仅检查资料主卡内部的排列视图，
  // 复用滚动头自己的头像，吸顶小头像与测量用的离屏副本不参与。
  override func didMoveToWindow() {
    super.didMoveToWindow()
    guard window != nil, superview is TiebaUserProfileHeaderView,
      identityBackground == nil else { return }
    func portrait(in views: [UIView]) -> TiebaForumAvatarView? {
      for view in views {
        if let avatar = view as? TiebaForumAvatarView { return avatar }
        if let stack = view as? UIStackView, let avatar = portrait(in: stack.arrangedSubviews) {
          return avatar
        }
      }
      return nil
    }
    if let avatar = portrait(in: subviews) { installIdentityBackground(for: avatar) }
  }

  /// 只复用头像的解码结果。柔焦层随卡片滚走，文字和操作色保持系统语义。
  func installIdentityBackground(for avatar: TiebaForumAvatarView) {
    let artwork = identityBackground ?? TiebaIdentityBackgroundView()
    if identityBackground == nil {
      identityBackground = artwork
      insertSubview(artwork, at: 0)
      artwork.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        artwork.leadingAnchor.constraint(equalTo: leadingAnchor),
        artwork.trailingAnchor.constraint(equalTo: trailingAnchor),
        artwork.topAnchor.constraint(equalTo: topAnchor),
        artwork.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      clipsToBounds = true
    }
    artwork.surface = backgroundColor ?? TiebaListAppearance.pageBackground
    artwork.bind(to: avatar)
  }

  private var identityBackground: TiebaIdentityBackgroundView?
  let surfaceLevel: TiebaChromeTheme.SurfaceLevel
  /// 跟随列表外观档：扁平 = 页面连续面/直角，卡片 = elevated 表面/16 圆角。
  private let followsListAppearance: Bool

  init(
    surface: TiebaChromeTheme.SurfaceLevel = .primary,
    followsListAppearance: Bool = false
  ) {
    self.surfaceLevel = surface
    self.followsListAppearance = followsListAppearance
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    if surface != .page || followsListAppearance {
      applyTheme()
    }
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self,
      UITraitDisplayScale.self,
    ]) { (view: TiebaProfileCardView, _: UITraitCollection) in
      view.applyTheme()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme() {
    defer { identityBackground?.surface = backgroundColor ?? TiebaListAppearance.pageBackground }
    let theme = TiebaChromeTheme.current
    if followsListAppearance {
      backgroundColor = TiebaListAppearance.cardSurface
      layer.cornerRadius = TiebaListAppearance.surfaceRadius()
      layer.cornerCurve = .continuous
      let high = traitCollection.accessibilityContrast == .high
      layer.borderWidth = high
        ? TiebaDesignSystem.Surface.borderWidth(displayScale: traitCollection.displayScale) : 0
      layer.borderColor = theme.cardBorder.resolvedColor(with: traitCollection).cgColor
      layer.shadowOpacity = 0
      layer.shadowRadius = 0
      layer.shadowOffset = .zero
      layer.shadowPath = nil
      return
    }
    switch surfaceLevel {
    case .page:
      backgroundColor = theme.surface(.page)
    case .primary:
      TiebaDesignSystem.Surface.applyCard(
        to: self, theme: theme, traits: traitCollection)
    case .secondary:
      TiebaDesignSystem.Surface.applyInset(to: self, theme: theme)
    }
  }
}

/// 轻量分隔线（随 trait 自适应的发丝线）。
final class TiebaProfileHairlineView: UIView {
  private let tone: TiebaProfileHairlineTone

  enum TiebaProfileHairlineTone {
    case separator
    case field
  }

  init(tone: TiebaProfileHairlineTone = .separator) {
    self.tone = tone
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    isUserInteractionEnabled = false
    applyTheme()
    heightAnchor.constraint(equalToConstant: TiebaProfileMetrics.hairline).isActive = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    applyTheme()
  }

  func applyTheme() {
    backgroundColor = tone == .field
      ? TiebaSelectionTone.fieldBorder : TiebaSelectionTone.hairline
  }
}

// 使用固定快照，避免翻页或刷新改变选中行对应的记录。
final class TiebaProfileSelectionController: UITableViewController {
  struct Row {
    let title: String
    let subtitle: String
  }

  private let rows: [Row]
  private let actionTitle: String
  private let commit: ([Int]) -> Void
  private lazy var applyItem = UIBarButtonItem(
    title: actionTitle, style: .plain, target: self, action: #selector(confirmSelection))

  init(rows: [Row], actionTitle: String, commit: @escaping ([Int]) -> Void) {
    self.rows = rows
    self.actionTitle = actionTitle
    self.commit = commit
    super.init(style: .insetGrouped)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      barButtonSystemItem: .cancel, target: self, action: #selector(closeSelection))
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      title: "全选", style: .plain, target: self, action: #selector(toggleAll))
    applyItem.tintColor = TiebaDangerTone.foreground
    toolbarItems = [.flexibleSpace(), applyItem, .flexibleSpace()]
    navigationController?.setToolbarHidden(false, animated: false)
    tableView.allowsMultipleSelectionDuringEditing = true
    tableView.setEditing(true, animated: false)
    refreshSelection()
  }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    "已加载 \(rows.count) 条"
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "entry")
      ?? UITableViewCell(style: .subtitle, reuseIdentifier: "entry")
    let row = rows[indexPath.row]
    var content = cell.defaultContentConfiguration()
    content.text = row.title
    content.textProperties.numberOfLines = 0
    content.secondaryText = row.subtitle.isEmpty ? nil : row.subtitle
    content.secondaryTextProperties.color = .secondaryLabel
    cell.contentConfiguration = content
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) { refreshSelection() }
  override func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) { refreshSelection() }

  private func refreshSelection() {
    let count = tableView.indexPathsForSelectedRows?.count ?? 0
    title = count == 0 ? "选择记录" : "已选 \(count) 条"
    navigationItem.rightBarButtonItem?.title = count == rows.count ? "取消全选" : "全选"
    applyItem.isEnabled = count > 0
  }

  @objc private func toggleAll() {
    let clear = tableView.indexPathsForSelectedRows?.count == rows.count
    for index in rows.indices {
      let path = IndexPath(row: index, section: 0)
      if clear { tableView.deselectRow(at: path, animated: false) }
      else { tableView.selectRow(at: path, animated: false, scrollPosition: .none) }
    }
    refreshSelection()
  }

  @objc private func closeSelection() { dismiss(animated: true) }

  @objc private func confirmSelection() {
    let indices = (tableView.indexPathsForSelectedRows ?? []).map(\.row).sorted()
    guard !indices.isEmpty else { return }
    TiebaDestructiveConfirm.present(
      title: actionTitle, message: "确定对选中的 \(indices.count) 条记录执行「\(actionTitle)」吗？",
      confirmTitle: actionTitle, from: self
    ) { [weak self] in
      guard let self else { return }
      let commit = self.commit
      self.dismiss(animated: true) { commit(indices) }
    }
  }
}

// MARK: - 页内分段。辅助字号保留可换行标签，常规字号交给系统渲染。

final class TiebaProfileUnderlineSegmentedControl: UIControl {
  struct Item: Equatable {
    let title: String
    let value: String

    init(title: String, value: String) {
      self.title = title
      self.value = value
    }
  }

  var onSelect: ((Int) -> Void)?

  private let segments = UISegmentedControl(items: [])
  private let indicator = UIView()
  private var buttons: [UIButton] = []
  private var items: [Item] = []
  private(set) var selectedIndex = 0
  private var traitRegistration: UITraitChangeRegistration?
  private var usesAccessibilityHeight = false
  private(set) var barHeight: CGFloat = TiebaProfileMetrics.segmentHeight

  var selectedValue: String? {
    items.indices.contains(selectedIndex) ? items[selectedIndex].value : nil
  }

  /// 命中高度 ≥48；AX 换行时按两行高度增高（不截断）。
  override var intrinsicContentSize: CGSize {
    CGSize(width: UIView.noIntrinsicMetric, height: barHeight)
  }

  init(items: [Item]) {
    self.items = items
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear
    clipsToBounds = false
    isAccessibilityElement = false
    indicator.isUserInteractionEnabled = false
    indicator.isAccessibilityElement = false
    indicator.backgroundColor = TiebaChromeTheme.current.tint
    addSubview(indicator)
    segments.addTarget(self, action: #selector(handleSegmentChange), for: .valueChanged)
    segments.apportionsSegmentWidthsByContent = true
    addSubview(segments)
    rebuildButtons()
    refreshTypography()
    applyTheme()
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (control: TiebaProfileUnderlineSegmentedControl, _: UITraitCollection) in
      control.refreshTypography()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  convenience init(items: [(title: String, value: String)]) {
    self.init(items: items.map { Item(title: $0.title, value: $0.value) })
  }

  convenience init(titles: [String]) {
    self.init(items: titles.enumerated().map { Item(title: $0.element, value: String($0.offset)) })
  }

  func setItems(_ newItems: [Item], selectedValue: String? = nil, animated: Bool = false) {
    let changed = newItems != items
    let previousIndex = selectedIndex
    if changed {
      items = newItems
      rebuildButtons()
      refreshTypography()
      applyTheme()
    }
    if let selectedValue, let idx = items.firstIndex(where: { $0.value == selectedValue }) {
      selectedIndex = idx
    }
    selectedIndex = min(max(selectedIndex, 0), max(items.count - 1, 0))
    updateButtonStyles()
    setNeedsLayout()
    layoutIfNeeded()
    let shouldAnimate = animated || (!changed && previousIndex != selectedIndex && window != nil)
    moveIndicator(animated: shouldAnimate)
  }

  func setSelectedIndex(_ index: Int, animated: Bool) {
    guard index >= 0, index < items.count else { return }
    guard index != selectedIndex else {
      setNeedsLayout()
      return
    }
    selectedIndex = index
    updateButtonStyles()
    setNeedsLayout()
    layoutIfNeeded()
    moveIndicator(animated: animated)
  }

  func applyTheme() {
    segments.tintColor = TiebaChromeTheme.current.tint
    indicator.backgroundColor = TiebaChromeTheme.current.tint
    updateButtonStyles()
  }

  func refreshTypography() {
    let ax = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    segments.setTitleTextAttributes([.font: TiebaSimpleText.cappedFont(
      size: TiebaDesignSystem.Typography.footnote, weight: .medium, maximumPointSize: 18
    )], for: .normal)
    let font = selectedTitleFont
    let newHeight: CGFloat
    if ax {
      newHeight = max(
        TiebaProfileMetrics.segmentHeight,
        ceil(font.lineHeight) * 2 + TiebaDesignSystem.Space.ms
      )
    } else {
      newHeight = max(
        TiebaProfileMetrics.segmentHeight,
        ceil(font.lineHeight) + TiebaDesignSystem.Space.m
      )
    }
    let heightChanged = newHeight != barHeight
    let axChanged = ax != usesAccessibilityHeight
    barHeight = newHeight
    usesAccessibilityHeight = ax
    for button in buttons {
      button.titleLabel?.numberOfLines = ax ? 0 : 1
      button.titleLabel?.lineBreakMode = ax ? .byWordWrapping : .byTruncatingTail
    }
    updateButtonStyles()
    if heightChanged || axChanged {
      invalidateIntrinsicContentSize()
      setNeedsLayout()
      superview?.setNeedsLayout()
    }
  }

  private var normalTitleFont: UIFont {
    TiebaScaledSegmentedControl.scaledTitleFont(
      size: TiebaDesignSystem.Typography.body, weight: .medium)
  }

  private var selectedTitleFont: UIFont {
    TiebaScaledSegmentedControl.scaledTitleFont(
      size: TiebaDesignSystem.Typography.body, weight: .semibold)
  }

  private func rebuildButtons() {
    segments.removeAllSegments()
    for button in buttons {
      button.removeFromSuperview()
    }
    buttons.removeAll()
    for (index, item) in items.enumerated() {
      segments.insertSegment(withTitle: item.title, at: index, animated: false)
      let button = UIButton(type: .custom)
      button.tag = index
      button.setTitle(item.title, for: .normal)
      button.setTitle(item.title, for: .selected)
      button.titleLabel?.textAlignment = .center
      button.titleLabel?.adjustsFontForContentSizeCategory = false
      button.titleLabel?.numberOfLines = 1
      button.titleLabel?.lineBreakMode = .byTruncatingTail
      button.accessibilityLabel = item.title
      button.isPointerInteractionEnabled = true
      button.addTarget(self, action: #selector(handleButtonTap(_:)), for: .primaryActionTriggered)
      button.addTarget(self, action: #selector(handleTouchDown(_:)), for: .touchDown)
      button.addTarget(
        self,
        action: #selector(handleTouchUp(_:)),
        for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
      )
      addSubview(button)
      buttons.append(button)
    }
    bringSubviewToFront(indicator)
  }

  private func updateButtonStyles() {
    segments.selectedSegmentIndex = items.indices.contains(selectedIndex)
      ? selectedIndex : UISegmentedControl.noSegment
    let theme = TiebaChromeTheme.current
    let selectedColor = TiebaChromeTheme.accessibleForeground(
      from: theme.tint, on: TiebaListAppearance.pageBackground)
    let normalColor = theme.unselectedControl
    let normalFont = normalTitleFont
    let activeFont = selectedTitleFont
    for (index, button) in buttons.enumerated() {
      let isSelected = index == selectedIndex
      button.isSelected = isSelected
      button.titleLabel?.font = isSelected ? activeFont : normalFont
      button.setTitleColor(isSelected ? selectedColor : normalColor, for: .normal)
      button.setTitleColor(isSelected ? selectedColor : normalColor, for: .selected)
      button.accessibilityTraits = isSelected ? [.button, .selected] : .button
      button.accessibilityValue = "第 \(index + 1) 项，共 \(buttons.count) 项"
      button.isAccessibilityElement = true
    }
    indicator.backgroundColor = theme.tint
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let size = segments.intrinsicContentSize
    let useLabels = usesAccessibilityHeight || size.width > bounds.width
    segments.isHidden = useLabels || items.isEmpty
    segments.frame = CGRect(x: 0, y: bounds.midY - size.height / 2, width: bounds.width, height: size.height)
    indicator.isHidden = !useLabels || items.isEmpty
    for button in buttons { button.isHidden = !useLabels }
    guard useLabels else { return }
    let count = max(buttons.count, 1)
    let width = bounds.width / CGFloat(count)
    for (index, button) in buttons.enumerated() {
      button.frame = CGRect(
        x: CGFloat(index) * width, y: 0, width: width, height: bounds.height)
    }
    let lineHeight: CGFloat = 2.5
    let lineWidth: CGFloat = usesAccessibilityHeight ? 32 : 28
    indicator.bounds = CGRect(x: 0, y: 0, width: lineWidth, height: lineHeight)
    indicator.center = CGPoint(
      x: indicatorCenterX(for: selectedIndex),
      y: bounds.height - lineHeight / 2
    )
    indicator.isHidden = items.isEmpty
  }

  private func indicatorCenterX(for index: Int) -> CGFloat {
    let count = max(buttons.count, 1)
    let width = bounds.width / CGFloat(count)
    let clamped = min(max(index, 0), max(count - 1, 0))
    return CGFloat(clamped) * width + width / 2
  }

  private func moveIndicator(animated: Bool) {
    guard bounds.width > 0 else { return }
    let targetX = indicatorCenterX(for: selectedIndex)
    guard abs(indicator.center.x - targetX) > 0.5 else { return }
    guard animated, !TiebaReduceMotion.isEnabled, window != nil else {
      indicator.center.x = targetX
      return
    }
    TiebaAnimation.animate(
      curve: .easeOut,
      duration: TiebaAnimationDuration.stateChange,
      options: [.beginFromCurrentState, .allowUserInteraction],
      animations: { [weak self] in
        self?.indicator.center.x = targetX
      }
    )
  }

  @objc private func handleSegmentChange() {
    let index = segments.selectedSegmentIndex
    guard items.indices.contains(index) else { return }
    onSelect?(index)
  }

  @objc private func handleButtonTap(_ sender: UIButton) {
    let index = sender.tag
    guard index >= 0, index < items.count else { return }
    onSelect?(index)
  }

  @objc private func handleTouchDown(_ sender: UIButton) {
    guard !TiebaReduceMotion.isEnabled else { return }
    UIView.animate(
      withDuration: TiebaAnimationDuration.microFeedback,
      delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]
    ) {
      sender.transform = CGAffineTransform(scaleX: 0.97, y: 0.97)
    }
  }

  @objc private func handleTouchUp(_ sender: UIButton) {
    guard sender.transform != .identity else { return }
    if TiebaReduceMotion.isEnabled {
      sender.transform = .identity
    } else {
      UIView.animate(
        withDuration: TiebaAnimationDuration.tapFeedback,
        delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]
      ) {
        sender.transform = .identity
      }
    }
  }
}

// MARK: - 按钮（10 圆角 / 44 命中 / 轻微按压反馈）

enum TiebaProfileButtonStyle {
  case primary
  case secondary
  case plain
  case destructive
}

final class TiebaProfilePressButton: UIButton {
  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      guard !TiebaReduceMotion.isEnabled else {
        transform = .identity
        return
      }
      UIView.animate(
        withDuration: TiebaAnimationDuration.microFeedback,
        delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]
      ) {
        self.transform = self.isHighlighted
          ? CGAffineTransform(scaleX: 0.97, y: 0.97) : .identity
      }
    }
  }
}

@MainActor
enum TiebaProfileButtons {
  /// 统一配置按钮（10pt 圆角，图标 + 文案，14 semibold，Dynamic Type）。
  static func configure(
    _ button: UIButton,
    title: String,
    systemImage: String? = nil,
    style: TiebaProfileButtonStyle,
    theme: TiebaChromeTheme = .current
  ) {
    var config: UIButton.Configuration
    switch style {
    case .primary, .secondary, .destructive:
      config = .filled()
    case .plain:
      config = .plain()
    }
    config.title = title
    if let systemImage {
      config.image = UIImage(
        systemName: systemImage,
        withConfiguration: UIImage.SymbolConfiguration(
          pointSize: TiebaDesignSystem.Typography.action, weight: .semibold))
      config.imagePadding = TiebaDesignSystem.Space.xs
    }
    config.imagePlacement = .leading
    config.titleLineBreakMode = .byWordWrapping
    config.titleAlignment = .center
    config.cornerStyle = .fixed
    config.background.cornerRadius = TiebaDesignSystem.Radius.media
    config.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.ms,
      leading: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.ms,
      trailing: TiebaDesignSystem.Space.m
    )
    let font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.action, weight: .semibold)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var out = incoming
      out.font = font
      return out
    }
    let scale = max(button.traitCollection.displayScale, 3)
    let borderWidth = TiebaDesignSystem.Surface.borderWidth(displayScale: scale)
    switch style {
    case .primary:
      config.baseBackgroundColor = theme.tint
      config.baseForegroundColor = theme.onTint
    case .secondary:
      config.baseForegroundColor = theme.labelColor
      config.baseBackgroundColor = theme.surface(.secondary)
      config.background.strokeColor = theme.cardBorder
      config.background.strokeWidth = borderWidth
    case .plain:
      config.baseForegroundColor = TiebaChromeTheme.accessibleForeground(
        from: theme.tint, on: theme.surface(.primary))
      config.background.backgroundColor = .clear
    case .destructive:
      config.baseForegroundColor = TiebaDangerTone.foreground
      config.baseBackgroundColor = TiebaDangerTone.subtleBackground
      config.background.strokeColor = theme.cardBorder
      config.background.strokeWidth = borderWidth
    }
    button.configuration = config
    button.titleLabel?.adjustsFontForContentSizeCategory = true
    button.titleLabel?.numberOfLines = 0
    button.titleLabel?.textAlignment = .center
    button.accessibilityLabel = title
  }

  static func make(
    title: String,
    systemImage: String? = nil,
    style: TiebaProfileButtonStyle,
    theme: TiebaChromeTheme = .current
  ) -> TiebaProfilePressButton {
    let button = TiebaProfilePressButton(type: .system)
    button.translatesAutoresizingMaskIntoConstraints = false
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: TiebaProfileMetrics.minTapHeight)
      .isActive = true
    configure(button, title: title, systemImage: systemImage, style: style, theme: theme)
    return button
  }
}

// MARK: - 个人中心与设置共用的功能图标

enum TiebaMenuIcon: String {
  case okSign, threadstore, history, forums, threads, editProfile, block, account, settings, about
  case theme, image, readingLayout, habit, hapticFeedback, haptics, hiddenFeature, autoCheckUpdate, more
  case switchAccount, addAccount, logout, forumCard

  enum Color: Int {
    case blue = 0x2176ED, green = 0x009D77, amber = 0xDB7808, purple = 0x8050DE
    case coral = 0xE44063, cyan = 0x038BAF, indigo = 0x505ACE, slate = 0x62748D, red = 0xD52F3D

    var background: UIColor {
      let rgb = rawValue
      return UIColor { traits in
        let scale: CGFloat = traits.accessibilityContrast == .high ? 0.78
          : traits.userInterfaceStyle == .dark ? 0.94 : 1
        return UIColor(red: CGFloat(rgb >> 16) * scale / 255,
                       green: CGFloat((rgb >> 8) & 255) * scale / 255,
                       blue: CGFloat(rgb & 255) * scale / 255, alpha: 1)
      }
    }
  }

  var descriptor: (symbol: String, fallback: String, color: Color) {
    switch self {
    case .okSign: ("checkmark.seal.fill", "checkmark.circle.fill", .green)
    case .threadstore: ("bookmark.fill", "bookmark", .amber)
    case .history: ("clock.fill", "clock", .blue)
    case .forums: ("square.grid.2x2.fill", "square.grid.2x2", .purple)
    case .threads: ("doc.text.fill", "doc.fill", .blue)
    case .editProfile: ("pencil", "square.and.pencil", .cyan)
    case .block: ("hand.raised.fill", "nosign", .red)
    case .account: ("person.2.fill", "person.fill", .indigo)
    case .settings: ("gearshape.fill", "gear", .slate)
    case .about: ("info.circle.fill", "info.circle", .blue)
    case .theme: ("paintpalette.fill", "paintbrush.fill", .purple)
    case .image: ("photo.fill", "photo", .cyan)
    case .readingLayout: ("textformat.size", "textformat", .indigo)
    case .habit: ("slider.horizontal.3", "gear", .blue)
    case .hapticFeedback: ("hand.tap.fill", "hand.point.up.fill", .coral)
    case .haptics: ("waveform", "slider.horizontal.3", .purple)
    case .hiddenFeature: ("eye.slash.fill", "eye.slash", .slate)
    case .autoCheckUpdate: ("arrow.triangle.2.circlepath", "arrow.clockwise", .green)
    case .more: ("ellipsis", "ellipsis.circle", .slate)
    case .switchAccount: ("arrow.left.arrow.right", "person.2.fill", .indigo)
    case .addAccount: ("person.badge.plus", "person.fill", .indigo)
    case .logout: ("rectangle.portrait.and.arrow.right", "arrow.right", .red)
    case .forumCard: ("person.text.rectangle.fill", "person.fill", .indigo)
    }
  }
}

final class TiebaMenuIconView: UIView {
  private let glyph = UIImageView()
  private var glyphInset: CGFloat = 6
  private static let appIcon = UIImage(named: "AboutIcon")

  override init(frame: CGRect) {
    super.init(frame: frame)
    isHidden = true
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    layer.cornerRadius = TiebaDesignSystem.Radius.icon
    layer.cornerCurve = .continuous
    clipsToBounds = true
    glyph.tintColor = .white
    glyph.contentMode = .scaleAspectFit
    addSubview(glyph)
    let width = widthAnchor.constraint(equalToConstant: 30)
    width.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([width, heightAnchor.constraint(equalToConstant: 30)])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layoutSubviews() {
    super.layoutSubviews()
    glyph.frame = bounds.insetBy(dx: glyphInset, dy: glyphInset)
  }

  func configure(_ icon: TiebaMenuIcon?) {
    isHidden = icon == nil
    guard let icon else {
      glyph.image = nil
      backgroundColor = .clear
      return
    }
    if icon == .about, let image = Self.appIcon {
      glyphInset = 0
      glyph.image = image.withRenderingMode(.alwaysOriginal)
      backgroundColor = .clear
    } else {
      glyphInset = 6
      let descriptor = icon.descriptor
      let config = UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)
      glyph.image = (UIImage(systemName: descriptor.symbol, withConfiguration: config)
        ?? UIImage(systemName: descriptor.fallback, withConfiguration: config))?.withRenderingMode(.alwaysTemplate)
      backgroundColor = descriptor.color.background
    }
    setNeedsLayout()
  }
}

final class TiebaProfileRowControl: UIControl {
  private let iconBox = TiebaMenuIconView()
  private let headerRow = UIStackView()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let trailingLabel = UILabel()
  private let chevronView = UIImageView()
  private let textStack = UIStackView()
  private let stack = UIStackView()
  private let separator = TiebaProfileHairlineView()
  private lazy var minimumHeight = heightAnchor.constraint(greaterThanOrEqualToConstant: 52)
  private var destructive = false

  var onTap: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear

    titleLabel.font = TiebaSimpleText.font(
      size: 17, weight: .regular)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping

    subtitleLabel.font = TiebaSimpleText.font(
      size: 14, weight: .regular)
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = TiebaSelectionTone.secondaryText
    subtitleLabel.numberOfLines = 0
    subtitleLabel.lineBreakMode = .byWordWrapping

    textStack.axis = .vertical
    textStack.alignment = .leading
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.isUserInteractionEnabled = false
    titleLabel.isUserInteractionEnabled = false
    subtitleLabel.isUserInteractionEnabled = false
    textStack.addArrangedSubview(titleLabel)
    textStack.addArrangedSubview(subtitleLabel)

    trailingLabel.font = TiebaSimpleText.font(
      size: 14, weight: .regular)
    trailingLabel.adjustsFontForContentSizeCategory = true
    trailingLabel.textColor = TiebaSelectionTone.secondaryText
    trailingLabel.textAlignment = .right
    trailingLabel.numberOfLines = 0
    trailingLabel.isUserInteractionEnabled = false
    trailingLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    trailingLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    headerRow.spacing = 8
    headerRow.alignment = .center
    headerRow.addArrangedSubview(textStack)
    headerRow.addArrangedSubview(trailingLabel)

    chevronView.translatesAutoresizingMaskIntoConstraints = false
    chevronView.image = UIImage(
      systemName: "chevron.forward",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
    chevronView.tintColor = TiebaSelectionTone.tertiaryText
    chevronView.contentMode = .center
    chevronView.isUserInteractionEnabled = false
    chevronView.setContentHuggingPriority(.required, for: .horizontal)
    chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)

    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = TiebaDesignSystem.Space.ms
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.isUserInteractionEnabled = false
    stack.addArrangedSubview(iconBox)
    stack.addArrangedSubview(headerRow)
    stack.setCustomSpacing(8, after: headerRow)
    stack.addArrangedSubview(chevronView)
    addSubview(stack)
    separator.isUserInteractionEnabled = false
    addSubview(separator)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 11),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -11),
      minimumHeight,

      separator.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
      separator.trailingAnchor.constraint(equalTo: trailingAnchor),
      separator.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    isAccessibilityElement = true
    accessibilityTraits = .button
    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    addTarget(self, action: #selector(handleDown), for: .touchDown)
    addTarget(
      self, action: #selector(handleUp),
      for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
    )
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(
    title: String,
    subtitle: String? = nil,
    icon: TiebaMenuIcon? = nil,
    trailingText: String? = nil,
    showsChevron: Bool = true,
    destructive: Bool = false,
    showsSeparator: Bool = true,
    isEnabled: Bool = true
  ) {
    self.destructive = destructive
    self.isEnabled = isEnabled
    alpha = isEnabled ? 1 : 0.45
    titleLabel.text = title
    titleLabel.font = TiebaSimpleText.font(
      size: 17, weight: .regular)
    subtitleLabel.font = TiebaSimpleText.font(
      size: 14, weight: .regular)
    subtitleLabel.text = subtitle
    subtitleLabel.isHidden = (subtitle ?? "").isEmpty
    minimumHeight.constant = subtitleLabel.isHidden ? 52 : 68
    trailingLabel.font = TiebaSimpleText.font(
      size: 14, weight: .regular)
    trailingLabel.text = trailingText
    trailingLabel.isHidden = (trailingText ?? "").isEmpty
    chevronView.isHidden = !showsChevron
    iconBox.configure(icon)
    separator.isHidden = !showsSeparator
    applyTheme()
    accessibilityValue = trailingText
    accessibilityLabel = [title, subtitle].compactMap { $0 }.filter { !$0.isEmpty }
      .joined(separator: "，")
    accessibilityTraits = isEnabled ? .button : [.button, .notEnabled]
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let stacked = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      || (!trailingLabel.isHidden && titleLabel.intrinsicContentSize.width
        + trailingLabel.intrinsicContentSize.width + 8 > headerRow.bounds.width)
    let axis: NSLayoutConstraint.Axis = stacked ? .vertical : .horizontal
    guard headerRow.axis != axis else { return }
    headerRow.axis = axis
    headerRow.alignment = stacked ? .fill : .center
    headerRow.spacing = stacked ? 2 : 8
    trailingLabel.textAlignment = stacked ? .natural : .right
  }

  func applyTheme() {
    titleLabel.textColor = destructive ? TiebaDangerTone.foreground : .label
    subtitleLabel.textColor = TiebaSelectionTone.secondaryText
    trailingLabel.textColor = TiebaSelectionTone.secondaryText
    chevronView.tintColor = TiebaSelectionTone.tertiaryText
    separator.applyTheme()
  }

  @objc private func handleTap() {
    guard isEnabled else { return }
    onTap?()
  }

  @objc private func handleDown() {
    guard isEnabled else { return }
    backgroundColor = .tertiarySystemFill
  }

  @objc private func handleUp() {
    backgroundColor = .clear
  }
}

// MARK: - 分组标题

enum TiebaProfileSectionHeader {
  @MainActor
  static func make(_ text: String) -> UILabel {
    let label = UILabel()
    label.text = text
    label.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .semibold)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = TiebaSelectionTone.secondaryText
    label.numberOfLines = 0
    label.accessibilityTraits = .header
    return label
  }
}

// MARK: - 6 圆角轻量标签（屏蔽词 / 状态标签，命中区 44）

final class TiebaProfileTagView: UIView {
  private let titleLabel = UILabel()
  private let deleteButton = UIButton(type: .system)
  private let pill = UIView()
  private let deleteHandler: (() -> Void)?
  private let tapHandler: (() -> Void)?
  private let destructiveTint: Bool
  private let showsDelete: Bool
  private var traitRegistration: UITraitChangeRegistration?

  private static let visualHeight: CGFloat = 32

  init(
    title: String,
    showsDelete: Bool = false,
    destructiveTint: Bool = false,
    onTap: (() -> Void)? = nil,
    onDelete: (() -> Void)? = nil
  ) {
    self.tapHandler = onTap
    self.deleteHandler = onDelete
    self.destructiveTint = destructiveTint
    self.showsDelete = showsDelete
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear

    pill.translatesAutoresizingMaskIntoConstraints = false
    pill.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    pill.layer.cornerCurve = .continuous
    pill.layer.borderWidth = TiebaDesignSystem.Surface.borderWidth(displayScale: 3)
    pill.isUserInteractionEnabled = false
    addSubview(pill)

    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.text = title
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.action, weight: .regular)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = destructiveTint ? TiebaDangerTone.foreground : .label
    titleLabel.numberOfLines = 1
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    pill.addSubview(titleLabel)

    deleteButton.translatesAutoresizingMaskIntoConstraints = false
    deleteButton.setImage(
      UIImage(
        systemName: "xmark",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)),
      for: .normal)
    deleteButton.tintColor = TiebaSelectionTone.secondaryText
    deleteButton.accessibilityLabel = "删除\(title)"
    deleteButton.isHidden = !showsDelete
    deleteButton.addTarget(self, action: #selector(handleDelete), for: .touchUpInside)
    deleteButton.isUserInteractionEnabled = true
    pill.addSubview(deleteButton)

    let pillHeight: CGFloat = Self.visualHeight
    var constraints: [NSLayoutConstraint] = [
      heightAnchor.constraint(greaterThanOrEqualToConstant: TiebaProfileMetrics.minTapHeight),
      pill.centerYAnchor.constraint(equalTo: centerYAnchor),
      pill.leadingAnchor.constraint(equalTo: leadingAnchor),
      pill.trailingAnchor.constraint(equalTo: trailingAnchor),
      pill.heightAnchor.constraint(equalToConstant: pillHeight),
      pill.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: (44 - pillHeight) / 2),

      titleLabel.leadingAnchor.constraint(
        equalTo: pill.leadingAnchor, constant: TiebaDesignSystem.Space.ms),
      titleLabel.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
      titleLabel.topAnchor.constraint(greaterThanOrEqualTo: pill.topAnchor, constant: TiebaDesignSystem.Space.xs),
    ]
    if showsDelete {
      constraints += [
        titleLabel.trailingAnchor.constraint(
          lessThanOrEqualTo: deleteButton.leadingAnchor, constant: -TiebaDesignSystem.Space.xs),
        deleteButton.trailingAnchor.constraint(
          equalTo: pill.trailingAnchor, constant: -TiebaDesignSystem.Space.xs),
        deleteButton.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
        deleteButton.widthAnchor.constraint(equalToConstant: 32),
        deleteButton.heightAnchor.constraint(equalToConstant: 32),
      ]
      self.heightAnchor.constraint(greaterThanOrEqualToConstant: TiebaProfileMetrics.minTapHeight)
        .isActive = true
      titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    } else {
      constraints.append(
        titleLabel.trailingAnchor.constraint(
          lessThanOrEqualTo: pill.trailingAnchor, constant: -TiebaDesignSystem.Space.ms)
      )
      titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    NSLayoutConstraint.activate(constraints)

    if onTap != nil {
      let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
      tap.cancelsTouchesInView = false
      addGestureRecognizer(tap)
      isAccessibilityElement = true
      accessibilityTraits = .button
      accessibilityLabel = title
    } else {
      isAccessibilityElement = false
    }
    applyTheme()
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self,
    ]) { (view: TiebaProfileTagView, _: UITraitCollection) in
      view.applyTheme()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    applyTheme()
  }

  func applyTheme() {
    let theme = TiebaChromeTheme.current
    pill.backgroundColor = theme.surface(.secondary)
    pill.layer.borderColor = TiebaSelectionTone.fieldBorder.resolvedColor(with: traitCollection).cgColor
    pill.layer.borderWidth = TiebaDesignSystem.Surface.borderWidth(
      displayScale: traitCollection.displayScale > 0 ? traitCollection.displayScale : 3)
    titleLabel.textColor = destructiveTint ? TiebaDangerTone.foreground : .label
    deleteButton.tintColor = TiebaSelectionTone.secondaryText
  }

  @objc private func handleTap() {
    guard let tapHandler else { return }
    TiebaSceneHaptics.fire("press")
    tapHandler()
  }

  @objc private func handleDelete() {
    TiebaSceneHaptics.fire("press")
    deleteHandler?()
  }
}

// MARK: - 空态 / 未登录引导（保持页面上下文，支持按钮）

final class TiebaProfileEmptyStateView: UIView {
  private let iconView = UIImageView()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let button = TiebaProfilePressButton(type: .system)
  private let stack = UIStackView()
  private var onButton: (() -> Void)?
  private var buttonTitle: String?
  private var buttonImage: String?
  private var buttonStyle: TiebaProfileButtonStyle = .primary

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.contentMode = .scaleAspectFit
    iconView.tintColor = TiebaSelectionTone.tertiaryText

    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 0
    titleLabel.textAlignment = .center

    subtitleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = TiebaSelectionTone.secondaryText
    subtitleLabel.numberOfLines = 0
    subtitleLabel.textAlignment = .center

    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = TiebaDesignSystem.Space.s
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(iconView)
    stack.setCustomSpacing(TiebaDesignSystem.Space.ms, after: iconView)
    stack.addArrangedSubview(titleLabel)
    stack.addArrangedSubview(subtitleLabel)
    stack.setCustomSpacing(TiebaDesignSystem.Space.m, after: subtitleLabel)
    stack.addArrangedSubview(button)
    addSubview(stack)

    button.translatesAutoresizingMaskIntoConstraints = false
    button.addTarget(self, action: #selector(handleButton), for: .touchUpInside)
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: TiebaProfileMetrics.minTapHeight)
      .isActive = true
    NSLayoutConstraint.activate([
      iconView.widthAnchor.constraint(equalToConstant: 40),
      iconView.heightAnchor.constraint(equalToConstant: 40),
      stack.centerXAnchor.constraint(equalTo: centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      stack.leadingAnchor.constraint(
        greaterThanOrEqualTo: leadingAnchor, constant: TiebaDesignSystem.Space.l),
      stack.trailingAnchor.constraint(
        lessThanOrEqualTo: trailingAnchor, constant: -TiebaDesignSystem.Space.l),
      stack.topAnchor.constraint(
        greaterThanOrEqualTo: topAnchor, constant: TiebaDesignSystem.Space.m
      ).withPriority(UILayoutPriority(750)),
      stack.bottomAnchor.constraint(
        lessThanOrEqualTo: bottomAnchor, constant: -TiebaDesignSystem.Space.m
      ).withPriority(UILayoutPriority(750)),
      stack.widthAnchor.constraint(lessThanOrEqualToConstant: 320).withPriority(UILayoutPriority(750)),
      button.widthAnchor.constraint(greaterThanOrEqualToConstant: 132),
    ])
    isAccessibilityElement = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var iconTint: UIColor?

  func configure(
    icon: String,
    iconTint: UIColor? = nil,
    title: String,
    subtitle: String,
    buttonTitle: String? = nil,
    buttonImage: String? = nil,
    buttonStyle: TiebaProfileButtonStyle = .primary,
    onButton: (() -> Void)? = nil
  ) {
    self.iconTint = iconTint
    iconView.tintColor = iconTint ?? TiebaSelectionTone.tertiaryText
    iconView.image = UIImage(
      systemName: icon,
      withConfiguration: UIImage.SymbolConfiguration(
        pointSize: TiebaDesignSystem.Typography.titleLarge, weight: .regular))
    titleLabel.text = title
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold)
    subtitleLabel.text = subtitle
    subtitleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    subtitleLabel.isHidden = subtitle.isEmpty
    self.onButton = onButton
    self.buttonTitle = buttonTitle
    self.buttonImage = buttonImage
    self.buttonStyle = buttonStyle
    if let buttonTitle, !buttonTitle.isEmpty {
      button.isHidden = false
      TiebaProfileButtons.configure(
        button, title: buttonTitle, systemImage: buttonImage, style: buttonStyle)
    } else {
      button.isHidden = true
    }
    accessibilityLabel = [title, subtitle].filter { !$0.isEmpty }.joined(separator: "，")
  }

  func applyTheme() {
    iconView.tintColor = iconTint ?? TiebaSelectionTone.tertiaryText
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold)
    subtitleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    subtitleLabel.textColor = TiebaSelectionTone.secondaryText
    if !button.isHidden, let buttonTitle, !buttonTitle.isEmpty {
      TiebaProfileButtons.configure(
        button, title: buttonTitle, systemImage: buttonImage, style: buttonStyle)
    }
  }

  @objc private func handleButton() {
    TiebaSceneHaptics.fire("press")
    onButton?()
  }
}

private extension NSLayoutConstraint {
  func withPriority(_ priority: UILayoutPriority) -> NSLayoutConstraint {
    self.priority = priority
    return self
  }
}

// MARK: - 自定义骨架容器（几何与真实页面同构 + 统一扫光）

class TiebaProfileSkeletonContainerView: UIView {
  private(set) var bones: [TiebaSkeletonBoneView] = []
  private var isPulsing = false
  private var observers: [NSObjectProtocol] = []

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear
    isAccessibilityElement = true
    accessibilityLabel = "内容加载中"
    accessibilityTraits = .updatesFrequently
    clipsToBounds = true
    let center = NotificationCenter.default
    for name in [
      UIApplication.didEnterBackgroundNotification,
      UIApplication.willEnterForegroundNotification,
      UIApplication.didBecomeActiveNotification,
      UIAccessibility.reduceMotionStatusDidChangeNotification,
      .NSProcessInfoPowerStateDidChange,
    ] {
      let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.updatePulse() }
      }
      observers.append(token)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  isolated deinit {
    for token in observers { NotificationCenter.default.removeObserver(token) }
  }

  /// 造一个骨块（统一占位色 + 高光）。
  func makeBone(radius: CGFloat = TiebaDesignSystem.Radius.micro) -> TiebaSkeletonBoneView {
    let bone = TiebaSkeletonBoneView(radius: radius)
    bone.translatesAutoresizingMaskIntoConstraints = false
    bone.backgroundColor = .systemGray5
    bone.setShimmerHighlight(UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor.white.withAlphaComponent(0.14)
        : UIColor.white.withAlphaComponent(0.55)
    })
    bones.append(bone)
    if isPulsing {
      bone.setShimmering(true, delay: Double((bones.count - 1) % 8) * 0.08)
    }
    return bone
  }

  func makeBar(height: CGFloat, radius: CGFloat = TiebaDesignSystem.Radius.micro) -> UIView {
    let view = makeBone(radius: radius)
    view.heightAnchor.constraint(equalToConstant: height).isActive = true
    return view
  }

  override var isHidden: Bool {
    didSet { updatePulse() }
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    updatePulse()
  }

  private func updatePulse() {
    let shouldRun = TiebaReduceMotion.allowsDecorations
      && !isHidden
      && window != nil
      && !ProcessInfo.processInfo.isLowPowerModeEnabled
      && UIApplication.shared.applicationState == .active
    guard shouldRun != isPulsing else { return }
    isPulsing = shouldRun
    for (index, bone) in bones.enumerated() {
      bone.setShimmering(shouldRun, delay: shouldRun ? Double(index % 8) * 0.08 : 0)
    }
  }
}

// MARK: - 小型状态标签（6 圆角 / 11 semibold / 主色 12% 底）

final class TiebaProfileStatusTagView: UIView {
  private let label = UILabel()
  private let customTint: UIColor?
  private var traitRegistration: UITraitChangeRegistration?

  init(text: String, tint: UIColor? = nil) {
    self.customTint = tint
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    layer.cornerRadius = TiebaDesignSystem.Radius.micro
    layer.cornerCurve = .continuous
    clipsToBounds = true
    label.translatesAutoresizingMaskIntoConstraints = false
    label.text = text
    label.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.caption, weight: .semibold)
    label.adjustsFontForContentSizeCategory = true
    label.numberOfLines = 0
    label.lineBreakMode = .byWordWrapping
    addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.s),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.s),
      label.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.xs),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
    ])
    isAccessibilityElement = false
    applyTheme()
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self,
    ]) { (view: TiebaProfileStatusTagView, _: UITraitCollection) in
      view.applyTheme()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func setText(_ text: String) {
    label.text = text
  }

  func applyTheme() {
    let theme = TiebaChromeTheme.current
    let color = customTint ?? theme.tint
    backgroundColor = color.resolvedColor(with: traitCollection).withAlphaComponent(0.12)
    label.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.caption, weight: .semibold)
    label.textColor = TiebaChromeTheme.accessibleForeground(
      from: color, on: theme.surface(.primary))
  }
}

// MARK: - 圆形头像占位（未登录 / 空账号）

final class TiebaProfileAvatarPlaceholderView: UIView {
  private let iconView = UIImageView()
  private var traitRegistration: UITraitChangeRegistration?

  init(size: CGFloat, symbol: String = "person.fill") {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    layer.cornerRadius = size / 2
    layer.cornerCurve = .continuous
    clipsToBounds = true
    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.image = UIImage(
      systemName: symbol,
      withConfiguration: UIImage.SymbolConfiguration(
        pointSize: size * 0.4, weight: .regular))
    iconView.contentMode = .scaleAspectFit
    iconView.tintColor = TiebaSelectionTone.tertiaryText
    addSubview(iconView)
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: size),
      heightAnchor.constraint(equalToConstant: size),
      iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
      iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    isAccessibilityElement = false
    applyTheme()
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self,
    ]) { (view: TiebaProfileAvatarPlaceholderView, _: UITraitCollection) in
      view.applyTheme()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme() {
    backgroundColor = TiebaChromeTheme.current.surface(.secondary)
    iconView.tintColor = TiebaSelectionTone.tertiaryText
  }
}
