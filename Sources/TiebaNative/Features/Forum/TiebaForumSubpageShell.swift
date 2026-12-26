// 吧子页公共壳：导航返回/标题由导航壳负责，本壳在其下固定一条吧上下文栏
// （头像 + 吧名 + 当前子页说明），所有内容（含加载/空/错误态）都落在 contentHost，
// 保证状态切换时上下文栏不闪动、不消失。
//
// 统一几何：页面左右 16pt；宽屏内容封顶 700pt 居中（表格/列表本体 700，
// 内部内容再留 16pt，可见行宽 = 668pt）。所有子页共用这里的表面/发丝线/标签色。
import UIKit

@MainActor
enum TiebaForumSubpageTone {
  static var metadata: UIColor { TiebaAccessibleColors.metadata }
  static var pageBackground: UIColor { TiebaListAppearance.pageBackground }

  /// 连续列表发丝线：默认 10% / 12%，增强对比度时提亮，始终 1 物理像素。
  static var hairline: UIColor {
    UIColor { traits in
      if traits.accessibilityContrast == .high {
        let alpha: CGFloat = traits.userInterfaceStyle == .dark ? 0.30 : 0.22
        return (traits.userInterfaceStyle == .dark ? UIColor.white : UIColor.black)
          .resolvedColor(with: traits).withAlphaComponent(alpha)
      }
      let alpha: CGFloat = traits.userInterfaceStyle == .dark ? 0.12 : 0.10
      return (traits.userInterfaceStyle == .dark ? UIColor.white : UIColor.black)
        .resolvedColor(with: traits).withAlphaComponent(alpha)
    }
  }

  /// 输入框 / 虚线边框：略强于分隔线，仍属中性细边。
  static var fieldBorder: UIColor {
    UIColor { traits in
      if traits.accessibilityContrast == .high {
        let alpha: CGFloat = traits.userInterfaceStyle == .dark ? 0.34 : 0.24
        return (traits.userInterfaceStyle == .dark ? UIColor.white : UIColor.black)
          .resolvedColor(with: traits).withAlphaComponent(alpha)
      }
      let alpha: CGFloat = traits.userInterfaceStyle == .dark ? 0.16 : 0.12
      return (traits.userInterfaceStyle == .dark ? UIColor.white : UIColor.black)
        .resolvedColor(with: traits).withAlphaComponent(alpha)
    }
  }

  /// 等宽数字字体（不改变字号链，只替换数字字形）。
  static func tabular(_ font: UIFont) -> UIFont {
    TiebaFont.tabular(font)
  }

  /// 统一主卡片：elevated 表面 + 16 圆角 + 1px 细边（无阴影/无玻璃）。
  static func applyCard(to view: UIView) {
    TiebaDesignSystem.Surface.applyCard(to: view)
  }

  /// 统一内嵌面：secondary 表面 + 10 圆角，无边框/阴影。
  static func applyInset(to view: UIView) {
    TiebaDesignSystem.Surface.applyInset(to: view)
  }
}

/// 物理 1px 发丝线；随屏幕 scale 更新高度，颜色随亮暗/增强对比度自定义解析。
@MainActor
final class TiebaForumHairlineView: UIView {
  enum Tone {
    case separator
    case field
  }

  private let tone: Tone
  private var heightConstraint: NSLayoutConstraint?
  private var traitRegistration: UITraitChangeRegistration?

  init(tone: Tone = .separator) {
    self.tone = tone
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    let constraint = heightAnchor.constraint(equalToConstant: 0.5)
    constraint.isActive = true
    heightConstraint = constraint
    updateHeight()
    applyTheme()
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
      UITraitDisplayScale.self,
    ]) { (view: TiebaForumHairlineView, _: UITraitCollection) in
      view.updateHeight()
      view.applyTheme()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme() {
    backgroundColor = tone == .field
      ? TiebaForumSubpageTone.fieldBorder
      : TiebaForumSubpageTone.hairline
  }

  private func updateHeight() {
    let height = TiebaDesignSystem.Surface.borderWidth(
      displayScale: traitCollection.displayScale)
    guard let heightConstraint, abs(heightConstraint.constant - height) > 0.001 else { return }
    heightConstraint.constant = height
  }
}

/// 可随系统亮暗/增强对比度/屏幕 scale 自刷新的主卡片容器。
@MainActor
class TiebaForumCardView: UIView {
  private var traitRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    applyTheme()
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
      UITraitDisplayScale.self,
    ]) { (view: TiebaForumCardView, _: UITraitCollection) in
      view.applyTheme()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme() {
    TiebaForumSubpageTone.applyCard(to: self)
  }
}

/// 中性小标签（圆角固定 6；无随角色/数据变化的彩色编码）。
@MainActor
final class TiebaForumTagView: UIView {
  private let label = UILabel()
  var text: String? {
    get { label.text }
    set {
      label.text = newValue
      isHidden = (newValue ?? "").isEmpty
    }
  }
  var labelColor: UIColor = TiebaAccessibleColors.metadata {
    didSet { applyTheme() }
  }

  init(
    text: String = "",
    font: UIFont = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.caption, weight: .medium)
  ) {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    layer.cornerRadius = TiebaDesignSystem.Radius.micro
    layer.cornerCurve = .continuous
    layer.masksToBounds = true
    label.font = font
    label.adjustsFontForContentSizeCategory = true
    label.numberOfLines = 0
    label.lineBreakMode = .byWordWrapping
    label.translatesAutoresizingMaskIntoConstraints = false
    addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.s),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.s),
      label.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.xs),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
    ])
    self.text = text
    applyTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func setFont(_ font: UIFont) {
    label.font = font
  }

  func applyTheme() {
    backgroundColor = TiebaChromeTheme.current.surface(.secondary)
    label.textColor = labelColor
  }
}

/// 表格分组标题（中性小标题，不带彩色底）。
@MainActor
final class TiebaForumSectionHeaderView: UITableViewHeaderFooterView {
  static let reuseID = "TiebaForumSectionHeaderView"

  private let titleLabel = UILabel()

  override init(reuseIdentifier: String?) {
    super.init(reuseIdentifier: reuseIdentifier)
    contentView.backgroundColor = .clear
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(titleLabel)
    NSLayoutConstraint.activate([
      titleLabel.leadingAnchor.constraint(
        equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      titleLabel.trailingAnchor.constraint(
        lessThanOrEqualTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      titleLabel.topAnchor.constraint(
        equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.ms),
      titleLabel.bottomAnchor.constraint(
        equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
    ])
    refreshAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(title: String) {
    refreshAppearance()
    titleLabel.text = title
    titleLabel.accessibilityLabel = title
    titleLabel.accessibilityTraits = .header
  }

  func refreshAppearance() {
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .semibold)
    titleLabel.textColor = TiebaAccessibleColors.metadata
  }
}

/// 页内下划线分段（成员 / 等级排行）：48pt 基准命中、品牌色只做短指示线，
/// 未选中文字中性；点击/无障碍切换不依赖颜色，Dynamic Type 下按行高自动增高。
@MainActor
final class TiebaForumUnderlineSegmentedControl: UIControl {
  var onSelect: ((Int) -> Void)?

  private let titles: [String]
  private let stack = UIStackView()
  private var buttons: [UIButton] = []
  private let indicator = UIView()
  private(set) var selectedIndex = 0
  private var isAnimatingIndicator = false
  private var traitRegistration: UITraitChangeRegistration?
  private static let indicatorWidth: CGFloat = 24
  private static let indicatorHeight: CGFloat = 3
  private static let minimumHeight: CGFloat = 48

  init(titles: [String]) {
    self.titles = titles
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    isAccessibilityElement = false
    backgroundColor = .clear
    stack.axis = .horizontal
    stack.alignment = .fill
    stack.distribution = .fillEqually
    stack.spacing = 0
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    indicator.isUserInteractionEnabled = false
    indicator.isAccessibilityElement = false
    indicator.layer.cornerRadius = Self.indicatorHeight / 2
    indicator.layer.cornerCurve = .continuous
    addSubview(indicator)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    rebuildButtons()
    refreshTypography()
    applyTheme()
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (control: TiebaForumUnderlineSegmentedControl, _: UITraitCollection) in
      control.refreshTypography()
      control.applyTheme()
      control.invalidateIntrinsicContentSize()
      control.setNeedsLayout()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var intrinsicContentSize: CGSize {
    let font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .semibold)
    return CGSize(
      width: UIView.noIntrinsicMetric,
      height: max(Self.minimumHeight, ceil(font.lineHeight) + TiebaDesignSystem.Space.l)
    )
  }

  private func rebuildButtons() {
    for button in buttons {
      stack.removeArrangedSubview(button)
      button.removeFromSuperview()
    }
    buttons.removeAll()
    for (index, title) in titles.enumerated() {
      let button = UIButton(type: .system)
      button.setTitle(title, for: .normal)
      button.titleLabel?.adjustsFontForContentSizeCategory = true
      button.titleLabel?.numberOfLines = 1
      button.titleLabel?.lineBreakMode = .byTruncatingTail
      button.contentHorizontalAlignment = .center
      button.accessibilityLabel = title
      button.tag = index
      button.addAction(UIAction { [weak self] _ in
        self?.handleTap(index: index)
      }, for: .touchUpInside)
      stack.addArrangedSubview(button)
      buttons.append(button)
    }
    updateButtonStyles()
  }

  private func handleTap(index: Int) {
    guard index != selectedIndex else { return }
    setSelectedIndex(index, animated: true, notify: true)
  }

  func setSelectedIndex(_ index: Int, animated: Bool, notify: Bool) {
    guard buttons.indices.contains(index) else { return }
    if index != selectedIndex {
      selectedIndex = index
      updateButtonStyles()
      setNeedsLayout()
      positionIndicator(animated: animated)
      if notify { onSelect?(index) }
    } else if notify {
      onSelect?(index)
    }
  }

  func refreshTypography() {
    guard buttons.count == titles.count else { return }
    updateButtonStyles()
    invalidateIntrinsicContentSize()
  }

  func applyTheme() {
    indicator.backgroundColor = TiebaChromeTheme.current.tint
    updateButtonStyles()
  }

  private func updateButtonStyles() {
    let selectedFont = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .semibold)
    let normalFont = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    let normalColor = TiebaAccessibleColors.metadata
    for (index, button) in buttons.enumerated() {
      let selected = index == selectedIndex
      button.titleLabel?.font = selected ? selectedFont : normalFont
      button.setTitleColor(selected ? .label : normalColor, for: .normal)
      button.setTitleColor(selected ? .label : normalColor, for: .selected)
      button.accessibilityTraits = selected ? [.button, .selected] : .button
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    stack.layoutIfNeeded()
    if !isAnimatingIndicator {
      positionIndicator(animated: false)
    }
  }

  private func positionIndicator(animated: Bool) {
    guard buttons.indices.contains(selectedIndex), bounds.width > 0 else { return }
    let button = buttons[selectedIndex]
    let centerX = button.convert(CGPoint(x: button.bounds.midX, y: 0), to: self).x
    let target = CGRect(
      x: centerX - Self.indicatorWidth / 2,
      y: max(bounds.height - Self.indicatorHeight, 0),
      width: Self.indicatorWidth,
      height: Self.indicatorHeight
    )
    let shouldAnimate = animated && window != nil && !TiebaReduceMotion.isEnabled
      && !indicator.isHidden && indicator.frame.width > 0
    guard shouldAnimate else {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      indicator.frame = target
      CATransaction.commit()
      return
    }
    isAnimatingIndicator = true
    UIView.animate(
      withDuration: 0.2,
      delay: 0,
      options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]
    ) {
      self.indicator.frame = target
    } completion: { _ in
      self.isAnimatingIndicator = false
    }
  }
}

/// 子页上下文栏：36pt 吧头像 + 吧名 + 当前子页说明。
/// 独立不参与滚动，加载/错误/空态期间始终可见。
@MainActor
final class TiebaForumSubpageContextBar: UIView {
  private let avatarView = TiebaForumAvatarView(size: 36)
  private let titleLabel = UILabel()
  private let detailLabel = UILabel()
  private let hairline = TiebaForumHairlineView(tone: .separator)
  private let textStack = UIStackView()
  private let row = UIStackView()
  private let bodyStack = UIStackView()
  private let columnGuide = UILayoutGuide()
  private var accessoryView: UIView?
  private var traitRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    clipsToBounds = false
    isAccessibilityElement = false
    avatarView.accessibilityElementsHidden = true
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    detailLabel.numberOfLines = 0
    detailLabel.lineBreakMode = .byWordWrapping
    detailLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular)
    detailLabel.adjustsFontForContentSizeCategory = true
    detailLabel.textColor = TiebaAccessibleColors.metadata
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.addArrangedSubview(titleLabel)
    textStack.addArrangedSubview(detailLabel)
    row.axis = .horizontal
    row.alignment = .center
    row.spacing = TiebaDesignSystem.Space.ms
    row.addArrangedSubview(avatarView)
    row.addArrangedSubview(textStack)
    row.accessibilityElementsHidden = false
    row.isAccessibilityElement = true
    row.accessibilityTraits = .header
    row.translatesAutoresizingMaskIntoConstraints = false
    bodyStack.axis = .vertical
    bodyStack.alignment = .fill
    bodyStack.spacing = TiebaDesignSystem.Space.s
    bodyStack.translatesAutoresizingMaskIntoConstraints = false
    bodyStack.addArrangedSubview(row)
    addLayoutGuide(columnGuide)
    addSubview(bodyStack)
    addSubview(hairline)
    let fill = columnGuide.widthAnchor.constraint(
      equalTo: widthAnchor, constant: -TiebaDesignSystem.Space.m * 2)
    fill.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
      columnGuide.centerXAnchor.constraint(equalTo: centerXAnchor),
      columnGuide.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - TiebaDesignSystem.Space.m * 2),
      columnGuide.leadingAnchor.constraint(
        greaterThanOrEqualTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      columnGuide.topAnchor.constraint(equalTo: topAnchor),
      columnGuide.bottomAnchor.constraint(equalTo: bottomAnchor),
      fill,
      bodyStack.leadingAnchor.constraint(equalTo: columnGuide.leadingAnchor),
      bodyStack.trailingAnchor.constraint(equalTo: columnGuide.trailingAnchor),
      bodyStack.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      bodyStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
      hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
      hairline.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    applyTheme()
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (bar: TiebaForumSubpageContextBar, _: UITraitCollection) in
      bar.refreshTypography()
      bar.applyTheme()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(displayName: String, description: String, avatarURL: String, initial: String) {
    titleLabel.text = displayName
    detailLabel.text = description
    row.accessibilityLabel = "\(displayName)，\(description)"
    accessibilityLabel = "\(displayName)，\(description)"
    avatarView.configure(url: avatarURL, initial: initial)
  }

  func updateAvatar(url: String, initial: String) {
    avatarView.configure(url: url, initial: initial)
  }

  /// 可选扩展行（如吧内搜索输入框）：排在吧上下文行下方、随栏自增高，
  /// 仍保持固定不滚动且无障碍子控件可聚焦。
  func setAccessory(_ view: UIView?) {
    if let old = accessoryView {
      bodyStack.removeArrangedSubview(old)
      old.removeFromSuperview()
    }
    accessoryView = view
    guard let view else { return }
    view.translatesAutoresizingMaskIntoConstraints = false
    bodyStack.addArrangedSubview(view)
  }

  func refreshTypography() {
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold)
    detailLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular)
  }

  func applyTheme() {
    backgroundColor = TiebaChromeTheme.current.surface(.primary)
    hairline.applyTheme()
    titleLabel.textColor = .label
    detailLabel.textColor = TiebaAccessibleColors.metadata
  }
}

/// 吧五个子页的公共基类：
/// - 导航标题/右侧按钮仍走 TiebaNativeScreen（路由标题兜底），不另绘系统栏；
/// - 上下文栏固定在安全区顶部，contentHost 从栏底铺到屏底；
/// - 自动把吧名规范为不带「吧」后缀，并避免「XX吧吧」。
@MainActor
class TiebaForumSubpageViewController: UIViewController, TiebaNativeScreen {
  let forumName: String
  let forumId: String
  let subpageDescription: String

  let contentHost = UIView()
  let contextBar = TiebaForumSubpageContextBar()

  private var loadedAvatarRaw = ""

  init(name: String, forumId: String, subpageDescription: String) {
    self.forumName = name.tiebaForumName
    self.forumId = forumId.trimmingCharacters(in: .whitespacesAndNewlines)
    self.subpageDescription = subpageDescription
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    contextBar.translatesAutoresizingMaskIntoConstraints = false
    contentHost.translatesAutoresizingMaskIntoConstraints = false
    contentHost.backgroundColor = .clear
    view.addSubview(contextBar)
    view.addSubview(contentHost)
    NSLayoutConstraint.activate([
      contextBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      contextBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      contextBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      contentHost.topAnchor.constraint(equalTo: contextBar.bottomAnchor),
      contentHost.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      contentHost.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      contentHost.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    applyShellTheme()
    configureContextText()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    refreshContextAvatar()
  }

  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    applyShellTheme()
  }

  /// 子类在主题/字号变化时调用：页面底 + tint + 上下文栏。
  func applyShellTheme() {
    guard isViewLoaded else { return }
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    contextBar.applyTheme()
    refreshContextAvatar()
  }

  /// 页面拿到真实吧头像（如吧详情接口）时覆盖缓存值；空串回到缓存/首字占位。
  func updateContextAvatar(raw: String) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed != loadedAvatarRaw else { return }
    loadedAvatarRaw = trimmed
    refreshContextAvatar()
  }

  private var displayForumName: String {
    let trimmed = forumName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "本吧" }
    return trimmed.hasSuffix("吧") ? trimmed : "\(trimmed)吧"
  }

  private func configureContextText() {
    let initial = String((forumName.isEmpty ? "吧" : forumName).prefix(1))
    contextBar.configure(
      displayName: displayForumName,
      description: subpageDescription,
      avatarURL: resolvedAvatarURLString(),
      initial: initial
    )
  }

  func refreshContextAvatar() {
    guard isViewLoaded else { return }
    configureContextText()
  }

  /// 头像优先：接口真实头像 → 吧头像缓存 → 首字占位（不发新请求/不造数据）。
  private func resolvedAvatarURLString() -> String {
    if !loadedAvatarRaw.isEmpty {
      return TiebaSimpleRowParser.avatarURL(loadedAvatarRaw)?.absoluteString ?? ""
    }
    if let key = TiebaForumAvatarCache.key(forumId: forumId, forumName: forumName) {
      let cached = TiebaForumAvatarCache.shared.cached(key: key)
      if !cached.isEmpty {
        return TiebaSimpleRowParser.avatarURL(cached)?.absoluteString ?? ""
      }
    }
    return ""
  }
}
