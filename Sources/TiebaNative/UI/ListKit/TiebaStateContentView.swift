// TiebaLite — 系统状态块（TiebaStateContentView）
//
// 纯 UIKit 视图，可被原生 UIViewController 直接使用
// 状态块（空态/加载/失败）的 UIKit 实现，原生页面直接使用。
//
// 替 @expo/ui 的三个系统状态组件（登录页 / 消息页 空态与加载态）：
//   ContentUnavailableView  → UIContentUnavailableConfiguration（系统空态排版：
//                             图标尺寸、标题/说明字号、行距、次级色全部由系统给）
//   ProgressView()          → UIActivityIndicatorView（系统转圈）
//                             [回滚记录 2026-10-05] 一度换成本仓自绘的 TiebaActivityIndicator，
//                             按「用系统接口更优的就别动了」回滚：系统指示器本来就支持 color 与
//                             两档尺寸（.medium/.large，需要更小用 transform 缩放），
//                             自绘版没有任何系统给不了的能力，留着就是第二套。
//   Button(borderedProminent/bordered/glassProminent) → 经典 UIButton.Configuration
//                            （2026-12 视觉规范：不再叠系统玻璃材质；filled/tinted/gray
//                             统一 6pt 圆角，与主按钮 / 表单按钮同一套形状）
//
// 布局（与迁移前的 VStack 结构逐条对应）：
//   [转圈]  ← spacing 12（loading 态的 ProgressView + Text 间距）
//   [状态块：图标 / 标题 / 说明]  ← UIContentUnavailableView
//   [按钮列] ← spacing 16（错误页 ContentUnavailableView 与按钮的 VStack 间距）
// 按钮 fullWidth（原 `frame({ maxWidth: 9999 })`）时铺满容器宽度；否则按内容宽度
// 居中（消息页未登录空态的原形态）。

import UIKit

/// 状态块里的一个按钮。
struct TiebaStateButton {
  let id: String
  /// SwiftUI buttonStyle 名：borderedProminent / bordered / glassProminent / plain
  let style: String
  let title: String
  let icon: String?
  let color: UIColor?
  let capsule: Bool
  let fullWidth: Bool
  let disabled: Bool
  /// controlSize large（原登录页两个按钮）
  let large: Bool

  /// 无 JSON 边界可失败：调用点全是本仓的字面量，缺 id/title 即构造错了。
  /// 历史上这里是 `init?` 逼调用点写 `!`；改为非可选但不再 precondition，
  /// 缺字段时按空 id/title 构造，由按钮列渲染前过滤，避免远端配置异常直接崩进程。
  init(raw: [String: Any]) {
    let id = raw["id"] as? String ?? ""
    let title = raw["title"] as? String ?? ""
    self.id = id
    self.title = title
    self.style = raw["style"] as? String ?? "borderedProminent"
    self.icon = raw["icon"] as? String
    // 颜色解析统一走全仓 canonical 实现（#RRGGBB / #RRGGBBAA / rgb()/rgba()）。
    self.color = (raw["color"] as? String).flatMap(tiebaColor(from:))
    self.capsule = raw["capsule"] as? Bool ?? false
    self.fullWidth = raw["fullWidth"] as? Bool ?? false
    self.disabled = raw["disabled"] as? Bool ?? false
    self.large = raw["large"] as? Bool ?? false
  }
}

/// 状态块的类型化状态：装配（图标/文案/按钮）集中在本文件，各列表页只声明状态，
/// 不再各自 switch 拼同样的视图。自定义态保留全量字段出口。
enum TiebaState {
  case loading
  /// 空态；retryTitle 非空 = 追加标准「刷新」按钮（id = "retry"）。
  case empty(image: String, text: String, secondary: String? = nil, retryTitle: String? = nil)
  /// 错误态统一图标 = 三角感叹号（与 TiebaContentUnavailable.error / applyListState 一致）。
  case error(message: String, image: String = "exclamationmark.triangle", retryTitle: String = "重试")
  /// 未登录引导（图标与登录按钮固定，两处登录空态逐字相同）。
  case login(text: String, secondary: String)
  case custom(image: String?, text: String?, secondary: String?, buttons: [TiebaStateButton])
}

final class TiebaStateContentView: UIView {
  // MARK: - 数据（整份替换 → 重画；视图不做业务判断）

  /// 类型化状态（写入即装配整套视图）；nil = 调用方仍走逐属性 API。
  var state: TiebaState? {
    didSet {
      guard let state else { return }
      apply(state)
    }
  }

  var imageName: String? { didSet { rebuild() } }
  var imageColor: UIColor? { didSet { rebuild() } }
  /// 图标最大边长（pt）。nil = 系统空态默认尺寸。
  var imageSize: CGFloat? { didSet { rebuild() } }
  var text: String? { didSet { rebuild() } }
  /// 标题字号档：title3 / headline / body / subheadline / footnote / caption（默认 headline，即系统空态默认）
  var textStyle: String? { didSet { rebuild() } }
  var textWeight: String? { didSet { rebuild() } }
  var textColor: UIColor? { didSet { rebuild() } }
  var secondaryText: String? { didSet { rebuild() } }
  var secondaryStyle: String? { didSet { rebuild() } }
  var secondaryColor: UIColor? { didSet { rebuild() } }
  /// 顶部转圈（原 ProgressView）
  var showsSpinner: Bool = false { didSet { rebuild() } }
  var spinnerColor: UIColor? { didSet { rebuild() } }
  /// 按钮列（原 Button 们）
  var buttons: [TiebaStateButton] = [] { didSet { rebuildButtons() } }

  /// 加载骨架（旧实现原生重建）：置变体后 loading 态（showsSpinner）
  /// 显示同形骨架；空态/错误态/登录态（showsSpinner = false）不受影响。
  var skeletonVariant: TiebaSkeletonVariant? { didSet { rebuild() } }
  /// 骨架单元数量（默认与 TiebaSkeletonList 同一口径）。
  var skeletonCount: Int = TiebaSkeletonList.defaultCount {
    didSet {
      guard skeletonCount != oldValue else { return }
      skeletonView.count = skeletonCount
    }
  }
  /// 骨架列表内边距（对应旧实现各页骨架列表的 style padding）。
  var skeletonInsets: UIEdgeInsets = .zero {
    didSet { skeletonView.contentInsets = skeletonInsets }
  }

  /// 应用内深浅（调用方语义输入）。**不再写 overrideUserInterfaceStyle、也不再
  /// 转给骨架**：深浅由窗口级 override（TiebaChrome.setChromeDarkMode）+ 宿主
  /// 子页的 trait 覆盖整棵树，本视图（含骨架）全用系统语义色/动态字色，trait
  /// 一变自己就跟上；属性保留是因为页面仍按旧签名下发它（写入无副作用）。
  var isDark: Bool = false

  override var isHidden: Bool {
    didSet { skeletonView.isSuspended = isHidden }
  }

  /// 按钮按下：{ id }
  var onButtonPress: ((String) -> Void)?

  // MARK: - Private

  /// 大字号（辅助功能档）下状态内容可滚动：普通字号仍垂直居中，超出可视区时
  /// 不裁切、不与约束打架。滚动区钉在安全区，避免压到导航栏/底栏下面。
  private let scrollView = UIScrollView()
  private let contentStack = UIStackView()
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let stateContainer = UIView()
  private let buttonsStack = UIStackView()
  private var buttonsWidthConstraint: NSLayoutConstraint?
  private var buttonViews: [String: UIButton] = [:]
  private let stateView = UIContentUnavailableView(configuration: .empty())
  private let skeletonView = TiebaSkeletonList()
  /// trait 登记令牌（registerForTraitChanges 的返回值需持有）。
  private var traitRegistration: UITraitChangeRegistration?
  /// 批量装配标记：`apply(_:)` 连续写多个属性时合并为末尾一次 rebuild/rebuildButtons。
  private var isBatchingUpdates = false
  private var needsRebuild = false
  private var needsButtonsRebuild = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    setUp()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func setUp() {
    scrollView.contentInsetAdjustmentBehavior = .never
    scrollView.showsVerticalScrollIndicator = false
    scrollView.alwaysBounceVertical = false
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(scrollView)

    contentStack.axis = .vertical
    contentStack.alignment = .center
    contentStack.spacing = 12   // loading 态 ProgressView 与文字的原 VStack 间距
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    scrollView.addSubview(contentStack)

    stateView.translatesAutoresizingMaskIntoConstraints = false
    stateContainer.addSubview(stateView)

    spinner.hidesWhenStopped = true
    buttonsStack.axis = .vertical
    buttonsStack.alignment = .center
    buttonsStack.spacing = 16   // 错误页 ContentUnavailableView 与按钮的原 VStack 间距

    contentStack.addArrangedSubview(spinner)
    contentStack.addArrangedSubview(stateContainer)
    contentStack.addArrangedSubview(buttonsStack)

    // 骨架铺满容器（顶对齐；loading 态替代居中转圈）
    skeletonView.isHidden = true
    addSubview(skeletonView)

    // 内容区高度 = max(视口高, 内容高)：常规档按钮/说明不超高 → 仍垂直居中；
    // AX 档内容超高 → 内容区随内容增高、滚动承接，不裁切。
    let viewportHeight = scrollView.contentLayoutGuide.heightAnchor.constraint(
      equalTo: scrollView.frameLayoutGuide.heightAnchor
    )
    viewportHeight.priority = .defaultLow
    NSLayoutConstraint.activate([
      scrollView.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
      scrollView.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor),
      scrollView.contentLayoutGuide.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
      scrollView.contentLayoutGuide.heightAnchor.constraint(
        greaterThanOrEqualTo: scrollView.frameLayoutGuide.heightAnchor
      ),
      scrollView.contentLayoutGuide.heightAnchor.constraint(
        greaterThanOrEqualTo: contentStack.heightAnchor
      ),
      viewportHeight,

      contentStack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
      contentStack.centerYAnchor.constraint(equalTo: scrollView.contentLayoutGuide.centerYAnchor),
      contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.contentLayoutGuide.leadingAnchor),
      contentStack.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.contentLayoutGuide.trailingAnchor),
      contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),

      // 状态块铺满容器宽度：SwiftUI 的 ContentUnavailableView 在 VStack(maxWidth:
      // 10000) 里同样占满可用宽度（内容自居中）。
      stateContainer.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor),
      stateContainer.trailingAnchor.constraint(equalTo: contentStack.trailingAnchor),
      stateView.leadingAnchor.constraint(equalTo: stateContainer.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: stateContainer.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: stateContainer.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: stateContainer.bottomAnchor),

      skeletonView.leadingAnchor.constraint(equalTo: leadingAnchor),
      skeletonView.trailingAnchor.constraint(equalTo: trailingAnchor),
      skeletonView.topAnchor.constraint(equalTo: topAnchor),
      skeletonView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    rebuild()
    rebuildButtons()
    // 空/错态的标题/说明字体随 Dynamic Type 档刷新（UIContentUnavailableView 的
    // 字体写在配置里，不随 trait 自动重解析；档位变化时重新下发配置）。
    traitRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (view: TiebaStateContentView, _: UITraitCollection) in
      view.rebuild()
      view.rebuildButtons()
    }
  }

  private func rebuild() {
    if isBatchingUpdates {
      needsRebuild = true
      return
    }
    // 配置对象（SDK 的 Swift 接口按值语义导入）：改完属性再交给状态视图。
    var config = UIContentUnavailableConfiguration.empty()
    if let imageName, !imageName.isEmpty {
      config.image = TiebaSymbols.stateImage(imageName, size: imageSize ?? 48, tint: imageColor)
      config.imageProperties.tintColor = imageColor
      if let imageSize {
        config.imageProperties.maximumSize = CGSize(width: imageSize, height: imageSize)
      }
    }
    config.text = text
    if let style = textStyle {
      config.textProperties.font = Self.font(style: style, weight: textWeight ?? "regular")
    }
    if let textColor { config.textProperties.color = textColor }
    config.secondaryText = secondaryText
    if let style = secondaryStyle {
      config.secondaryTextProperties.font = Self.font(style: style, weight: "regular")
    }
    if let secondaryColor { config.secondaryTextProperties.color = secondaryColor }
    stateView.configuration = config
    spinner.color = spinnerColor
    spinner.accessibilityLabel = secondaryText ?? text ?? "加载中"
    // 骨架变体存在时 loading 态改用骨架（空/错/登录态 showsSpinner=false 不触发）
    let showSkeleton = showsSpinner && skeletonVariant != nil
    if let skeletonVariant { skeletonView.variant = skeletonVariant }
    skeletonView.isHidden = !showSkeleton
    skeletonView.isSuspended = isHidden || !showSkeleton
    scrollView.isHidden = showSkeleton
    contentStack.isHidden = showSkeleton
    if showsSpinner && !showSkeleton {
      spinner.startAnimating()
    } else {
      spinner.stopAnimating()
    }
    spinner.isHidden = !showsSpinner || showSkeleton
  }

  private func rebuildButtons() {
    if isBatchingUpdates {
      needsButtonsRebuild = true
      return
    }
    for view in buttonsStack.arrangedSubviews {
      buttonsStack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
    buttonViews.removeAll()
    buttonsWidthConstraint?.isActive = false
    buttonsWidthConstraint = nil

    let visibleButtons = buttons.filter { !$0.id.isEmpty && !$0.title.isEmpty }
    for item in visibleButtons {
      let button = TiebaStateActionButton(type: .system)
      button.configuration = Self.configuration(for: item)
      button.titleLabel?.numberOfLines = 0
      button.isEnabled = !item.disabled
      button.addAction(UIAction { [weak self] _ in
        TiebaSceneHaptics.fire("press")
        self?.onButtonPress?(item.id)
      }, for: .touchUpInside)
      buttonViews[item.id] = button
      buttonsStack.addArrangedSubview(button)
      if item.fullWidth {
        button.widthAnchor.constraint(equalTo: buttonsStack.widthAnchor).isActive = true
      }
    }
    if visibleButtons.contains(where: { $0.fullWidth }) {
      let width = buttonsStack.widthAnchor.constraint(
        equalTo: scrollView.frameLayoutGuide.widthAnchor
      )
      width.isActive = true
      buttonsWidthConstraint = width
    }
  }

  // MARK: - 类型化状态装配

  private func apply(_ state: TiebaState) {
    // 一次状态装配会连续改 3–5 个属性：批量提交，末尾只重建/刷新一次，
    // 避免中间态重复解析 UIContentUnavailableConfiguration 与重建按钮栈。
    isBatchingUpdates = true
    defer {
      isBatchingUpdates = false
      let shouldRebuild = needsRebuild
      let shouldRebuildButtons = needsButtonsRebuild
      needsRebuild = false
      needsButtonsRebuild = false
      if shouldRebuild { rebuild() }
      if shouldRebuildButtons { rebuildButtons() }
    }
    switch state {
    case .loading:
      imageName = nil
      text = nil
      secondaryText = nil
      showsSpinner = true
      buttons = []
    case .empty(let image, let text, let secondary, let retryTitle):
      showsSpinner = false
      imageName = image
      self.text = text
      secondaryText = secondary
      buttons = retryTitle.map { [Self.retryButton(title: $0)] } ?? []
    case .error(let message, let image, let retryTitle):
      showsSpinner = false
      let failure = TiebaContentUnavailable.failurePresentation(for: message)
      imageName = image == "exclamationmark.triangle" ? failure.symbol : image
      text = failure.title
      secondaryText = message
      buttons = [Self.retryButton(title: retryTitle)]
    case .login(let text, let secondary):
      showsSpinner = false
      imageName = "person.crop.circle.badge.questionmark"
      self.text = text
      secondaryText = secondary
      buttons = [
        TiebaStateButton(raw: [
          "id": "login",
          "title": "登录百度账号",
          "style": "glassProminent",
          "icon": "person.crop.circle.badge.checkmark",
          "capsule": true,
        ])
      ]
    case .custom(let image, let text, let secondary, let buttons):
      showsSpinner = false
      imageName = image
      self.text = text
      secondaryText = secondary
      self.buttons = buttons
    }
  }

  /// 标准重试/刷新按钮（各页 error / empty 的同一形态）。
  static func retryButton(title: String) -> TiebaStateButton {
    TiebaStateButton(raw: ["id": "retry", "title": title, "style": "borderedProminent", "capsule": true])
  }

  /// 按钮配置：旧 SwiftUI buttonStyle 名 → 经典 UIButton.Configuration。
  /// 2026-12 视觉规范：玻璃材质统一收敛为实心/中性面 + 6pt 圆角；plain 保持无底。
  static func configuration(for item: TiebaStateButton) -> UIButton.Configuration {
    var config: UIButton.Configuration
    switch item.style {
    case "bordered":
      config = .gray()
    case "glassProminent":
      config = .filled()
    case "plain":
      config = .plain()
    default:
      config = .filled()
    }
    config.title = item.title
    // 辅助功能字号下长标题换行而不是被截断。
    config.titleLineBreakMode = .byWordWrapping
    config.image = item.icon.flatMap {
      UIImage(
        systemName: $0,
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
      )
    }
    config.imagePadding = item.icon == nil ? 0 : TiebaDesignSystem.Space.s
    config.buttonSize = item.large ? .large : .medium
    config.cornerStyle = .fixed
    config.background.cornerRadius = TiebaDesignSystem.Radius.micro
    if let color = item.color {
      switch item.style {
      case "bordered", "plain":
        config.baseForegroundColor = color
      default:
        config.baseBackgroundColor = color
        config.baseForegroundColor = TiebaChromeTheme.onTint(for: color)
      }
    }
    return config
  }

  /// SwiftUI textStyle 名 → 动态字体（可叠加字重）。
  static func font(style: String, weight: String) -> UIFont {
    let textStyle: UIFont.TextStyle
    switch style {
    case "title3": textStyle = .title3
    case "headline": textStyle = .headline
    case "subheadline": textStyle = .subheadline
    case "footnote": textStyle = .footnote
    case "caption": textStyle = .caption1
    case "largeTitle": textStyle = .largeTitle
    case "title": textStyle = .title1
    default: textStyle = .body
    }
    let base = UIFont.preferredFont(forTextStyle: textStyle)
    let value: UIFont.Weight
    switch weight {
    case "medium": value = .medium
    case "semibold": value = .semibold
    case "bold": value = .bold
    default: value = .regular
    }
    guard value != .regular else { return base }
    let descriptor = base.fontDescriptor.addingAttributes([
      .traits: [UIFontDescriptor.TraitKey.weight: value],
    ])
    return UIFont(descriptor: descriptor, size: 0)
  }
}

/// 状态按钮命中区外扩到 44pt（视觉尺寸仍由 UIButton.Configuration 决定；
/// 纵向栈间距 16pt，上下各扩最多 5pt 不会重叠）。
private final class TiebaStateActionButton: UIButton {
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return false }
    let dy = max((44 - bounds.height) / 2, 0)
    let dx = max((44 - bounds.width) / 2, 0)
    return bounds.insetBy(dx: -min(dx, 6), dy: -dy).contains(point)
  }
}
