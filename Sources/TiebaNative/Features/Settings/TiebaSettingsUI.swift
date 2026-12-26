// TiebaSettingsUI —— 设置中心专属视觉基础（只在本目录的设置页使用）
//
// 统一基线：
//   · 页面底 = 主题 groupedBackground；卡片 = elevated primary 表面 + 16 圆角 + 发丝边框；
//   · 圆角只取 TiebaDesignSystem.Radius 的 6 / 10 / 16；
//   · 品牌色只用于选中、链接、主按钮与关键状态；不铺大面积品牌底；
//   · 无模糊材质、无渐变、无重阴影；发丝线 alpha 控制在 0.08–0.14；
//   · 页面边距 16，iPad 居中内容列上限 700（TiebaLayout.maxContentWidth）；
//   · 字号：区块标题 16 semibold / 设置项 16 / 说明 13、12 / 数值等宽；
//   · 状态切换 200ms 淡入，Reduce Motion 直接落终态；主题切换只更新颜色。
import UIKit

@MainActor
enum TiebaSettingsStyle {
  // MARK: - 颜色（每次现读当前主题，主题切换后由页面重新下发）

  static var pageBackground: UIColor { TiebaChromeTheme.current.groupedBackground }
  static var cardBackground: UIColor { TiebaChromeTheme.current.surface(.primary) }
  static var insetBackground: UIColor { TiebaChromeTheme.current.surface(.secondary) }
  static var brand: UIColor { TiebaChromeTheme.current.tint }
  static var brandOnCard: UIColor {
    TiebaChromeTheme.current.accessibleTint(on: TiebaChromeTheme.current.surface(.primary))
  }
  static var selectedBackground: UIColor { TiebaChromeTheme.current.selectedBackground }
  static var selectedForeground: UIColor { TiebaChromeTheme.current.selectedForeground }
  static var label: UIColor { .label }
  static var secondaryLabel: UIColor { .secondaryLabel }
  static var metadata: UIColor { TiebaChromeTheme.current.metadataLabel }
  static var tertiaryLabel: UIColor { .tertiaryLabel }

  /// 发丝线 / 分隔线：alpha 限定在 0.08–0.14（增强对比取上限）。
  static var hairline: UIColor {
    UIColor { traits in
      let alpha: CGFloat
      if traits.accessibilityContrast == .high {
        alpha = 0.14
      } else {
        alpha = traits.userInterfaceStyle == .dark ? 0.12 : 0.10
      }
      let base: UIColor = traits.userInterfaceStyle == .dark ? .white : .black
      return base.withAlphaComponent(alpha)
    }
  }

  /// 卡片细边框：alpha 限定在 0.08–0.14。
  static var cardBorder: UIColor {
    UIColor { traits in
      let alpha: CGFloat
      if traits.accessibilityContrast == .high {
        alpha = 0.14
      } else {
        alpha = traits.userInterfaceStyle == .dark ? 0.10 : 0.08
      }
      let base: UIColor = traits.userInterfaceStyle == .dark ? .white : .black
      return base.withAlphaComponent(alpha)
    }
  }

  /// 行按下时的极轻填充（中性，不使用品牌色）。
  static var pressedFill: UIColor {
    UIColor { traits in
      let alpha: CGFloat = traits.userInterfaceStyle == .dark ? 0.10 : 0.05
      return (traits.userInterfaceStyle == .dark ? UIColor.white : UIColor.black)
        .withAlphaComponent(alpha)
    }
  }

  /// 成功 / 失败 / 警告：低饱和、亮暗与增强对比均可读（不抢品牌色）。
  static var success: UIColor {
    UIColor { traits in
      if traits.userInterfaceStyle == .dark {
        return traits.accessibilityContrast == .high
          ? UIColor(red: 0.55, green: 0.88, blue: 0.66, alpha: 1)
          : UIColor(red: 0.44, green: 0.76, blue: 0.56, alpha: 1)
      }
      return traits.accessibilityContrast == .high
        ? UIColor(red: 0.08, green: 0.38, blue: 0.22, alpha: 1)
        : UIColor(red: 0.16, green: 0.48, blue: 0.30, alpha: 1)
    }
  }

  static var danger: UIColor {
    UIColor { traits in
      if traits.userInterfaceStyle == .dark {
        return traits.accessibilityContrast == .high
          ? UIColor(red: 0.98, green: 0.62, blue: 0.56, alpha: 1)
          : UIColor(red: 0.90, green: 0.53, blue: 0.48, alpha: 1)
      }
      return traits.accessibilityContrast == .high
        ? UIColor(red: 0.58, green: 0.12, blue: 0.10, alpha: 1)
        : UIColor(red: 0.68, green: 0.20, blue: 0.17, alpha: 1)
    }
  }

  static var warning: UIColor {
    UIColor { traits in
      if traits.userInterfaceStyle == .dark {
        return traits.accessibilityContrast == .high
          ? UIColor(red: 0.95, green: 0.80, blue: 0.48, alpha: 1)
          : UIColor(red: 0.82, green: 0.68, blue: 0.40, alpha: 1)
      }
      return traits.accessibilityContrast == .high
        ? UIColor(red: 0.45, green: 0.31, blue: 0.06, alpha: 1)
        : UIColor(red: 0.58, green: 0.42, blue: 0.12, alpha: 1)
    }
  }

  // MARK: - 字体（界面字形 + Dynamic Type；数值一律等宽数字）

  static func font(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
    TiebaSimpleText.font(size: size, weight: weight)
  }

  static func tabular(_ font: UIFont) -> UIFont {
    TiebaFont.tabular(font)
  }

  static func sectionTitleFont() -> UIFont { font(16, .semibold) }
  static func rowTitleFont() -> UIFont { font(16, .regular) }
  static func rowTitleEmphasisFont() -> UIFont { font(16, .medium) }
  static func detailFont() -> UIFont { font(13, .regular) }
  static func footerFont() -> UIFont { font(12, .regular) }
  static func statusFont() -> UIFont { tabular(font(13, .regular)) }
  static func valueFont() -> UIFont { tabular(font(14, .regular)) }
  static func actionFont() -> UIFont { font(16, .medium) }
  static func captionFont() -> UIFont { font(12, .regular) }
  static func fieldTitleFont() -> UIFont { font(15, .medium) }
  static func previewTitleFont() -> UIFont { font(20, .semibold) }
  static func previewBodyFont() -> UIFont { font(15, .regular) }
  static func previewMetaFont() -> UIFont { tabular(font(12, .regular)) }
  static func previewActionFont() -> UIFont { font(15, .semibold) }
  static func heroTitleFont() -> UIFont { font(22, .semibold) }

  // MARK: - 数字格式化（滑杆 / 状态）

  static func sliderValueText(_ value: Double) -> String {
    String(format: "%.1f", value)
  }

  static func formattedNumber(_ value: Double) -> String {
    value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
  }
}

/// 主题感知组件协议：页面在主题 / 深浅 / 增强对比变化时递归调用。
@MainActor
protocol TiebaSettingsThemed: AnyObject {
  func applySettingsAppearance()
}

/// 状态切换动效：200ms 淡入淡出；Reduce Motion 直接落终态。
@MainActor
enum TiebaSettingsMotion {
  static let duration: TimeInterval = 0.2

  static func animate(
    _ animations: @escaping () -> Void,
    completion: ((Bool) -> Void)? = nil
  ) {
    if TiebaReduceMotion.isEnabled {
      animations()
      completion?(true)
      return
    }
    UIView.animate(
      withDuration: duration,
      delay: 0,
      options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut],
      animations: animations,
      completion: completion
    )
  }
}

/// 让 stack 里的整段视图（如条件卡片）淡入淡出显示/隐藏；Reduce Motion 直接落终态。
@MainActor
enum TiebaSettingsReveal {
  static func setHidden(
    _ view: UIView, hidden: Bool, in container: UIStackView, animated: Bool
  ) {
    guard view.isHidden != hidden else { return }
    let apply = {
      view.isHidden = hidden
      view.alpha = hidden ? 0 : 1
      container.layoutIfNeeded()
    }
    if animated && !TiebaReduceMotion.isEnabled {
      if !hidden {
        view.isHidden = false
        view.alpha = 0
        container.layoutIfNeeded()
      }
      UIView.animate(
        withDuration: TiebaSettingsMotion.duration,
        delay: 0,
        options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut],
        animations: apply
      )
    } else {
      apply()
    }
  }
}

// MARK: - 设置页基类（滚动 + 居中列 + 主题 / 字号 / 无障碍环境）

class TiebaSettingsPageController: UIViewController, TiebaNativeScreen {
  let scrollView = UIScrollView()
  let contentStack = UIStackView()

  private var settingsTraitRegistration: UITraitChangeRegistration?
  private var builtTypographyGeneration: UInt64 = .max

  /// 子类覆盖本属性以指定宿主导航栏标题；nil = 用路由表标题。
  var settingsScreenTitle: String? { nil }
  var screenTitle: String? { settingsScreenTitle }

  func screenPrimaryScrollView() -> UIScrollView? { scrollView }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaSettingsStyle.pageBackground
    additionalSafeAreaInsets.bottom = TiebaDesignSystem.Space.m
    title = settingsScreenTitle
    navigationItem.largeTitleDisplayMode = .never

    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.alwaysBounceVertical = true
    scrollView.showsVerticalScrollIndicator = true
    scrollView.contentInsetAdjustmentBehavior = .automatic
    scrollView.keyboardDismissMode = .onDrag
    scrollView.backgroundColor = .clear
    scrollView.accessibilityIdentifier = "settingsScrollView"
    view.addSubview(scrollView)

    contentStack.translatesAutoresizingMaskIntoConstraints = false
    contentStack.axis = .vertical
    contentStack.alignment = .fill
    contentStack.spacing = TiebaDesignSystem.Space.l
    scrollView.addSubview(contentStack)

    let frameGuide = scrollView.frameLayoutGuide
    let contentGuide = scrollView.contentLayoutGuide
    let widthFill = contentStack.widthAnchor.constraint(
      equalTo: frameGuide.widthAnchor,
      constant: -TiebaDesignSystem.Space.m * 2
    )
    widthFill.priority = UILayoutPriority(999)

    NSLayoutConstraint.activate([
      scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scrollView.topAnchor.constraint(equalTo: view.topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      contentGuide.widthAnchor.constraint(equalTo: frameGuide.widthAnchor),
      contentStack.centerXAnchor.constraint(equalTo: frameGuide.centerXAnchor),
      contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth),
      contentStack.leadingAnchor.constraint(
        greaterThanOrEqualTo: frameGuide.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      contentStack.trailingAnchor.constraint(
        lessThanOrEqualTo: frameGuide.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      contentStack.topAnchor.constraint(
        equalTo: contentGuide.topAnchor, constant: TiebaDesignSystem.Space.m),
      contentStack.bottomAnchor.constraint(
        equalTo: contentGuide.bottomAnchor, constant: -TiebaDesignSystem.Space.l),
      widthFill,
    ])

    settingsTraitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaSettingsPageController, previous: UITraitCollection) in
      controller.settingsTraitCollectionDidChange(previous)
    }

    reloadSettingsContent(preservingOffset: false)
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    title = settingsScreenTitle
    let generation = TiebaTypography.generation &+ TiebaTypography.titleGeneration
    if generation != builtTypographyGeneration {
      reloadSettingsContent(preservingOffset: true)
    } else {
      refreshSettingsValues()
    }
    applySettingsAppearanceRecursively()
  }

  func screenThemeDidChange() {
    applySettingsAppearanceRecursively()
  }

  /// 子类返回页面内容（从上到下的分组视图；分组之间由 contentStack 的 24pt spacing 分隔）。
  func makeSettingsContent() -> [UIView] { [] }

  /// 偏好 / 值变化后的就地刷新（默认不重建视图，避免打断开关与滑杆手势）。
  func refreshSettingsValues() {}

  /// 动态字体档位变化：默认整页按新字号重建，保持滚动位置。
  func settingsContentSizeCategoryDidChange() {
    reloadSettingsContent(preservingOffset: true)
  }

  private func settingsTraitCollectionDidChange(_ previous: UITraitCollection) {
    view.backgroundColor = TiebaSettingsStyle.pageBackground
    if previous.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
      settingsContentSizeCategoryDidChange()
      return
    }
    applySettingsAppearanceRecursively()
    if previous.userInterfaceStyle != traitCollection.userInterfaceStyle {
      refreshSettingsValues()
    }
  }

  func reloadSettingsContent(preservingOffset: Bool = true) {
    let offset = scrollView.contentOffset
    let hadLayout = view.bounds.width > 0
    contentStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    for subview in makeSettingsContent() {
      contentStack.addArrangedSubview(subview)
    }
    builtTypographyGeneration = TiebaTypography.generation &+ TiebaTypography.titleGeneration
    applySettingsAppearanceRecursively()
    if preservingOffset && hadLayout {
      view.layoutIfNeeded()
      let minY = -scrollView.adjustedContentInset.top
      let maxY = max(
        minY,
        scrollView.contentSize.height - scrollView.bounds.height
          + scrollView.adjustedContentInset.bottom
      )
      let targetY = min(max(offset.y, minY), maxY)
      if abs(scrollView.contentOffset.y - targetY) > 0.5 {
        scrollView.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
      }
    }
  }

  func applySettingsAppearanceRecursively() {
    view.backgroundColor = TiebaSettingsStyle.pageBackground
    applySettingsAppearance(to: contentStack)
  }

  private func applySettingsAppearance(to root: UIView) {
    if let themed = root as? TiebaSettingsThemed {
      themed.applySettingsAppearance()
    }
    for subview in root.subviews {
      applySettingsAppearance(to: subview)
    }
  }

  // MARK: - 内容构造辅助

  func makeSettingsSection(title: String?, footer: String?, card: UIView) -> UIView {
    TiebaSettingsSectionView(title: title, footer: footer, card: card)
  }

  /// 卡片内的小标题（如单选组名称）：15 medium、弱文字色、可被 VoiceOver 当标题聚焦。
  func makeSettingsFieldLabel(_ text: String) -> UILabel {
    let label = UILabel()
    label.numberOfLines = 0
    label.font = TiebaSettingsStyle.fieldTitleFont()
    label.textColor = TiebaSettingsStyle.metadata
    label.text = text
    label.isAccessibilityElement = true
    label.accessibilityTraits = .header
    return label
  }

  func makeSettingsTextSection(
    title: String?, text: String, footer: String? = nil
  ) -> UIView {
    let label = UILabel()
    label.numberOfLines = 0
    label.font = TiebaSettingsStyle.detailFont()
    label.textColor = TiebaSettingsStyle.metadata
    label.text = text
    let card = TiebaSettingsCardView(content: label, padding: TiebaDesignSystem.Space.m)
    return makeSettingsSection(title: title, footer: footer, card: card)
  }

  // MARK: - 偏好读写（写失败统一反馈；控制状态由调用侧按返回值回弹）

  @discardableResult
  func writeBool(_ key: String, _ value: Bool) -> Bool {
    guard TiebaPreferences.set(key, bool: value) else {
      reportWriteFailure()
      return false
    }
    return true
  }

  @discardableResult
  func writeString(_ key: String, _ value: String) -> Bool {
    guard TiebaPreferences.set(key, string: value) else {
      reportWriteFailure()
      return false
    }
    return true
  }

  @discardableResult
  func writeNumber(_ key: String, _ value: Double) -> Bool {
    guard TiebaPreferences.set(key, number: value) else {
      reportWriteFailure()
      return false
    }
    return true
  }

  func reportWriteFailure() {
    TiebaSceneHaptics.fire("action-fail")
    TiebaToast.show("设置保存失败，请重试", success: false)
  }

  // MARK: - 导航 / 确认框

  func pushLocal(_ viewController: UIViewController) {
    if let navigationController {
      navigationController.pushViewController(viewController, animated: true)
    } else {
      present(UINavigationController(rootViewController: viewController), animated: true)
    }
  }

  func presentSettingsConfirm(
    title: String,
    message: String?,
    confirmLabel: String,
    destructive: Bool,
    onConfirm: @escaping () -> Void
  ) {
    guard let presenter = TiebaTopViewController.find() else { return }
    TiebaSceneHaptics.fire("sheet-present")
    if destructive {
      // 统一危险确认弹层：自身负责确认行的 destructive 触觉、单次回调与取消语义。
      TiebaDestructiveConfirm.present(
        title: title,
        message: message,
        confirmTitle: confirmLabel,
        from: presenter,
        onConfirm: onConfirm
      )
    } else {
      // 普通确认同样走统一操作菜单弹层（原 actionSheet 的标题/说明/确认/取消语义不变）。
      TiebaActionSheetViewController.present(
        title: title,
        message: message,
        actions: [
          TiebaActionSheetViewController.Action(
            title: confirmLabel,
            isDestructive: false,
            onSelect: onConfirm
          )
        ],
        cancelTitle: "取消",
        from: presenter
      )
    }
  }
}

/// 横排卡片组：AX 字号档位下自动改为纵向堆叠，避免卡片被挤压换行。
final class TiebaSettingsAdaptiveCardRow: UIStackView {
  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    axis = .horizontal
    spacing = TiebaDesignSystem.Space.s
    alignment = .fill
    distribution = .fillEqually
    updateResponsiveAxis()
  }

  @available(*, unavailable)
  required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    updateResponsiveAxis()
  }

  private func updateResponsiveAxis() {
    let isAX = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    let nextAxis: NSLayoutConstraint.Axis = isAX ? .vertical : .horizontal
    guard axis != nextAxis else { return }
    axis = nextAxis
    distribution = isAX ? .fill : .fillEqually
  }
}

// MARK: - 分组（标题 + 卡片 + 说明）

final class TiebaSettingsSectionView: UIStackView, TiebaSettingsThemed {
  private let headerLabel: UILabel
  private let footerLabel: UILabel

  init(title: String?, footer: String?, card: UIView) {
    let header = UILabel()
    header.numberOfLines = 0
    header.font = TiebaSettingsStyle.sectionTitleFont()
    header.textColor = TiebaSettingsStyle.label
    header.text = title
    header.accessibilityTraits = .header
    header.isHidden = (title?.isEmpty ?? true)
    headerLabel = header

    let footerLabel = UILabel()
    footerLabel.numberOfLines = 0
    footerLabel.font = TiebaSettingsStyle.footerFont()
    footerLabel.textColor = TiebaSettingsStyle.metadata
    footerLabel.text = footer
    footerLabel.isHidden = (footer?.isEmpty ?? true)
    self.footerLabel = footerLabel

    super.init(frame: .zero)
    axis = .vertical
    spacing = TiebaDesignSystem.Space.s
    alignment = .fill
    addArrangedSubview(header)
    addArrangedSubview(card)
    addArrangedSubview(footerLabel)
    setCustomSpacing(TiebaDesignSystem.Space.xs, after: header)
    setCustomSpacing(TiebaDesignSystem.Space.xs, after: card)
    applySettingsAppearance()
  }

  @available(*, unavailable)
  required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applySettingsAppearance() {
    headerLabel.textColor = TiebaSettingsStyle.label
    footerLabel.textColor = TiebaSettingsStyle.metadata
  }
}

// MARK: - 卡片（16 圆角中性表面 + 发丝边框 + 行间 0.5pt 发丝线）

final class TiebaSettingsHairlineView: UIView {
  init() {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = TiebaSettingsStyle.hairline
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Surface.hairline).isActive = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

final class TiebaSettingsCardView: UIView, TiebaSettingsThemed {
  private let stack = UIStackView()
  private var rows: [UIView] = []
  private var slots: [UIView] = []
  private var hairlines: [UIView?] = []

  init(rows: [UIView]) {
    super.init(frame: .zero)
    commonInit()
    for row in rows { addRow(row) }
  }

  init(content: UIView, padding: CGFloat = TiebaDesignSystem.Space.m) {
    super.init(frame: .zero)
    commonInit()
    stack.isLayoutMarginsRelativeArrangement = true
    stack.directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: padding, leading: padding, bottom: padding, trailing: padding)
    stack.addArrangedSubview(content)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func commonInit() {
    translatesAutoresizingMaskIntoConstraints = false
    clipsToBounds = true
    layer.cornerRadius = TiebaDesignSystem.Radius.card
    layer.cornerCurve = .continuous
    layer.borderWidth = TiebaDesignSystem.Surface.hairline
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 0
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    applySettingsAppearance()
  }

  func addRow(_ row: UIView) {
    let slot = UIStackView()
    slot.axis = .vertical
    slot.alignment = .fill
    slot.spacing = 0
    let hairline = TiebaSettingsHairlineView()
    hairline.isHidden = true
    slot.addArrangedSubview(hairline)
    slot.addArrangedSubview(row)
    rows.append(row)
    slots.append(slot)
    hairlines.append(hairline)
    stack.addArrangedSubview(slot)
    updateSeparators()
  }

  func setRowHidden(_ row: UIView, hidden: Bool, animated: Bool) {
    guard let index = rows.firstIndex(where: { $0 === row }) else { return }
    let slot = slots[index]
    guard slot.isHidden != hidden else { return }
    let apply = {
      slot.isHidden = hidden
      slot.alpha = hidden ? 0 : 1
      self.updateSeparators()
      self.stack.layoutIfNeeded()
    }
    if animated && !TiebaReduceMotion.isEnabled {
      if !hidden {
        slot.isHidden = false
        slot.alpha = 0
        updateSeparators()
        stack.layoutIfNeeded()
      }
      UIView.animate(
        withDuration: TiebaSettingsMotion.duration,
        delay: 0,
        options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut],
        animations: apply
      )
    } else {
      apply()
    }
  }

  private func updateSeparators() {
    var hasVisibleBefore = false
    for index in slots.indices {
      let visible = !slots[index].isHidden
      if visible {
        hairlines[index]?.isHidden = !hasVisibleBefore
        hasVisibleBefore = true
      } else {
        hairlines[index]?.isHidden = true
      }
    }
  }

  func applySettingsAppearance() {
    backgroundColor = TiebaSettingsStyle.cardBackground
    layer.borderColor = TiebaSettingsStyle.cardBorder
      .resolvedColor(with: traitCollection).cgColor
  }
}
