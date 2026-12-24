// TiebaUpdateDialogViewController —— 「检查更新」结果弹窗
//（随关于页一起原生化）
//
// 形态：`.overFullScreen` + `.crossDissolve` + 半透明遮罩（rgba(0,0,0,0.35)），
// 卡片 = iOS 26 液态玻璃（UIGlassEffect）+ 卡片圆角 token（连续曲率）+
// 最大宽 420 / 最大高 78%——不再手绘不透明底与阴影。
//
// 内容与旧实现逐条同源（读数来自 TiebaUpdateService）：
//   title：checking → 正在检查更新… / error → 检查更新失败 / 无 release → 检查更新 /
//          hasUpdate → 发现新版本 v{version} / 否则 已是最新版本 v{currentVersion}
//   meta（done+release）：{最新|当前} v{x}[ · 发布于 yyyy-MM-dd]
//   meta（error）：error ?? 网络异常，请稍后重试
//   notes（done+notes）：AttributedString(markdown:) 属性文本，可滚动
//   按钮：done+release →「在浏览器中打开」（主色底/白字）+「关闭」；
//         error →「重试」（主色底/白字）+「关闭」；其余只有「关闭」。
//
// ⚠️ 状态是**活的**：旧弹窗订阅共享状态，"检查中点两次"时它会从
// 「正在检查更新…」自动变成结果。这里同样订阅 TiebaUpdateService（addObserver），
// 在弹窗存续期间刷新内容。
import UIKit

final class TiebaUpdateDialogViewController: UIViewController {
  private let service = TiebaUpdateService.shared

  private let card = TiebaGlassContainerView.makeEffect()
  private let stack = UIStackView()
  private let titleLabel = UILabel()
  private let metaLabel = UILabel()
  private let notesScroll = UIScrollView()
  private let notesLabel = UILabel()
  private let actionsRow = UIView()
  private let actionsStack = UIStackView()
  private let openReleaseButton = TiebaUpdateDialogButton(type: .system)
  private let retryButton = TiebaUpdateDialogButton(type: .system)
  private let closeButton = TiebaUpdateDialogButton(type: .system)

  private var observerToken: UUID?
  private var traitRegistration: UITraitChangeRegistration?
  /// 弹窗是否已经出现过（错误反馈抖动只在屏上发生，不在呈现动画里抖）。
  private var hasAppeared = false
  /// 上一次刷到的状态（用来判断"刚变成失败"）。
  private var lastStatus: TiebaUpdateStatus?
  private var cardWidthConstraint: NSLayoutConstraint?
  /// 便签区高度的"内容高度"约束（750）：内容短时按内容撑、超长时被卡片上限压回可滚。
  private var notesHeightConstraint: NSLayoutConstraint?

  init() {
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .overFullScreen
    modalTransitionStyle = .crossDissolve
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    // 遮罩：rgba(0,0,0,0.35)，点遮罩不关闭（旧弹窗同样没有遮罩点击关闭）。
    view.backgroundColor = UIColor.black.withAlphaComponent(0.35)
    view.accessibilityViewIsModal = true
    setUpCard()
    reload()
    // Dynamic Type 换档：标签字体重排 + 按钮字体/排列（辅助功能字号下按钮改竖排）+ 内容重算。
    traitRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (vc: TiebaUpdateDialogViewController, _: UITraitCollection) in
      vc.applyAccessibleLayout()
      vc.configure(button: vc.openReleaseButton, title: "在浏览器中打开")
      vc.configure(button: vc.retryButton, title: "重试")
      vc.configure(button: vc.closeButton, title: "关闭")
      vc.reload()
    }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    hasAppeared = true
    if UIAccessibility.isVoiceOverRunning {
      UIAccessibility.post(notification: .screenChanged, argument: titleLabel)
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    // 与旧实现的订阅同义：弹窗存续期间跟着服务状态走。
    // 重复 viewWillAppear（未配对 disappear）不换 token，避免旧订阅泄漏。
    if observerToken == nil {
      observerToken = service.addObserver { [weak self] in self?.reload() }
    }
    reload()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    if let observerToken {
      service.removeObserver(observerToken)
      self.observerToken = nil
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // 卡片满宽，最大 420（遮罩左右各留 24）；iPad 上已经窄于可读宽度，不会拉成长条。
    cardWidthConstraint?.constant = max(min(420, view.bounds.width - 48), 0)
  }

  // MARK: - 布局

  private func setUpCard() {
    // 卡片材质：iOS 26 液态玻璃（不手写不透明底/阴影）；圆角归一到卡片 token。
    card.layer.cornerRadius = TiebaDesignSystem.Radius.card
    card.layer.cornerCurve = .continuous
    card.clipsToBounds = true
    card.translatesAutoresizingMaskIntoConstraints = false

    stack.axis = .vertical
    stack.spacing = 10  // card gap: 10
    stack.alignment = .fill
    stack.translatesAutoresizingMaskIntoConstraints = false

    titleLabel.font = TiebaSimpleText.uiFont(style: .headline, weight: .semibold)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 0

    metaLabel.numberOfLines = 0
    metaLabel.adjustsFontForContentSizeCategory = true

    notesLabel.font = TiebaSimpleText.font(size: 13, weight: .regular)
    notesLabel.adjustsFontForContentSizeCategory = true
    notesLabel.numberOfLines = 0
    notesLabel.translatesAutoresizingMaskIntoConstraints = false
    notesScroll.translatesAutoresizingMaskIntoConstraints = false
    notesScroll.addSubview(notesLabel)
    notesScroll.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 2, right: 0)  // notesContent paddingBottom: 2

    configure(button: openReleaseButton, title: "在浏览器中打开")
    configure(button: retryButton, title: "重试")
    configure(button: closeButton, title: "关闭")
    openReleaseButton.addTarget(self, action: #selector(openReleasePressed), for: .touchUpInside)
    retryButton.addTarget(self, action: #selector(retryPressed), for: .touchUpInside)
    closeButton.addTarget(self, action: #selector(closePressed), for: .touchUpInside)

    actionsStack.axis = .horizontal
    actionsStack.spacing = 10  // actions gap: 10
    actionsStack.alignment = .fill
    actionsStack.translatesAutoresizingMaskIntoConstraints = false
    actionsStack.addArrangedSubview(retryButton)
    actionsStack.addArrangedSubview(openReleaseButton)
    actionsStack.addArrangedSubview(closeButton)
    actionsRow.translatesAutoresizingMaskIntoConstraints = false
    actionsRow.addSubview(actionsStack)

    for subview in [titleLabel, metaLabel, notesScroll, actionsRow] {
      stack.addArrangedSubview(subview)
    }
    // 间距例外（原样式：notesScroll marginTop 2、actions marginTop 6）。
    stack.setCustomSpacing(12, after: metaLabel)
    stack.setCustomSpacing(16, after: notesScroll)

    card.contentView.addSubview(stack)
    view.addSubview(card)

    notesHeightConstraint = notesScroll.heightAnchor.constraint(equalTo: notesLabel.heightAnchor)
    notesHeightConstraint?.priority = .defaultHigh
    cardWidthConstraint = card.widthAnchor.constraint(equalToConstant: 320)

    NSLayoutConstraint.activate([
      card.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      card.heightAnchor.constraint(lessThanOrEqualTo: view.heightAnchor, multiplier: 0.78),

      stack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 20),  // card padding 20
      stack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -20),
      stack.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 20),
      stack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -20),

      notesLabel.leadingAnchor.constraint(equalTo: notesScroll.contentLayoutGuide.leadingAnchor),
      notesLabel.trailingAnchor.constraint(equalTo: notesScroll.contentLayoutGuide.trailingAnchor),
      notesLabel.topAnchor.constraint(equalTo: notesScroll.contentLayoutGuide.topAnchor),
      notesLabel.bottomAnchor.constraint(equalTo: notesScroll.contentLayoutGuide.bottomAnchor),
      notesLabel.widthAnchor.constraint(equalTo: notesScroll.frameLayoutGuide.widthAnchor),

      // 按钮行右对齐（旧实现的 actions 行：横向排列、主端对齐）。
      actionsStack.leadingAnchor.constraint(greaterThanOrEqualTo: actionsRow.leadingAnchor),
      actionsStack.trailingAnchor.constraint(equalTo: actionsRow.trailingAnchor),
      actionsStack.topAnchor.constraint(equalTo: actionsRow.topAnchor),
      actionsStack.bottomAnchor.constraint(equalTo: actionsRow.bottomAnchor),
    ])
    notesHeightConstraint?.isActive = true
    cardWidthConstraint?.isActive = true
    applyAccessibleLayout()
  }

  /// 大字档下把按钮行改竖排（横向两个标题在辅助功能字号会被挤断/溢出）；
  /// 常规档保持原右对齐横排。
  private func applyAccessibleLayout() {
    let ax = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    actionsStack.axis = ax ? .vertical : .horizontal
    actionsStack.alignment = .fill
    actionsStack.spacing = 10
  }

  /// 按钮形态：padding 16/9 + 胶囊圆角 + 14pt semibold（旧实现的按钮 / 按钮文字样式）。
  /// 主色底/前景色由刷新时按当前主题填（对比度安全前景见 reload）。
  private func configure(button: UIButton, title: String) {
    var config = UIButton.Configuration.plain()
    config.title = title
    config.background.cornerRadius = 0
    config.cornerStyle = .capsule  // RadiusStyle.capsule
    config.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 16, bottom: 9, trailing: 16)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = TiebaSimpleText.font(size: 14, weight: .semibold)
      return outgoing
    }
    button.configuration = config
    button.setContentHuggingPriority(.required, for: .horizontal)
    button.setContentCompressionResistancePriority(.required, for: .horizontal)
  }

  // MARK: - 内容

  private func reload() {
    let status = service.status
    let release = service.release
    let hasUpdate = service.hasUpdate
    let currentVersion = service.currentVersion
    let theme = TiebaChromeTheme.current

    titleLabel.text = Self.dialogTitle(
      status: status,
      release: release,
      hasUpdate: hasUpdate,
      currentVersion: currentVersion
    )

    let metaFont = TiebaSimpleText.font(size: 13, weight: .regular)
    let metaLineHeight = TiebaSimpleText.lineHeight(
      18, font: metaFont, scale: TiebaTypography.uiScale(),
      textStyle: TiebaSimpleText.textStyle(for: 13))
    if status == .done, let release {
      let prefix = hasUpdate ? "最新 v\(release.version)" : "当前 v\(currentVersion)"
      let date = Self.formatDate(release.publishedAt)
      metaLabel.isHidden = false
      metaLabel.attributedText = Self.lineHeightAttributed(
        date.isEmpty ? prefix : "\(prefix) · 发布于 \(date)",
        font: metaFont,
        lineHeight: metaLineHeight,
        color: .secondaryLabel
      )
    } else if status == .error {
      metaLabel.isHidden = false
      metaLabel.attributedText = Self.lineHeightAttributed(
        service.error ?? "网络异常，请稍后重试",
        font: metaFont,
        lineHeight: metaLineHeight,
        color: .secondaryLabel
      )
    } else {
      metaLabel.isHidden = true
      metaLabel.attributedText = nil
    }

    let notes = (status == .done) ? (release?.notes ?? "") : ""
    if !notes.isEmpty {
      notesScroll.isHidden = false
      notesLabel.attributedText = Self.notesAttributed(notes)
    } else {
      notesScroll.isHidden = true
      notesLabel.attributedText = nil
    }

    openReleaseButton.isHidden = !(status == .done && release != nil)
    // 失败态给出直接重试入口，不必关闭弹窗再回关于页重点。
    retryButton.isHidden = status != .error
    // 主色跟随应用内主题（旧实现的主色 / 文字色 / 背景色三元组）。
    // 填充上的前景按相对亮度选白/近黑，浅色主色（如暗夜蓝 #64A5FF）上不再硬塞白字。
    openReleaseButton.configuration?.baseForegroundColor = theme.onTint
    openReleaseButton.configuration?.background.backgroundColor = theme.tint
    retryButton.configuration?.baseForegroundColor = theme.onTint
    retryButton.configuration?.background.backgroundColor = theme.tint
    closeButton.configuration?.baseForegroundColor = .label
    closeButton.configuration?.background.backgroundColor = theme.background

    // 错误反馈抖动（UI/Drawing/TiebaShakeAnimation.swift）：只在「屏上由非失败变成失败」时抖一次。
    // 打开时就已经失败不抖 —— 那时正在播呈现动画，抖了会打架；标题本身已写明"检查更新失败"。
    if hasAppeared, status == .error, lastStatus != .error {
      card.layer.addShakeAnimation(amplitude: 8.0, duration: 0.35, count: 4)
    }
    lastStatus = status
  }

  /// 旧实现的标题计算（逐字）。
  static func dialogTitle(
    status: TiebaUpdateStatus,
    release: TiebaReleaseInfo?,
    hasUpdate: Bool,
    currentVersion: String
  ) -> String {
    if status == .checking { return "正在检查更新…" }
    if status == .error { return "检查更新失败" }
    guard let release else { return "检查更新" }
    return hasUpdate ? "发现新版本 v\(release.version)" : "已是最新版本 v\(currentVersion)"
  }

  // MARK: - 动作（两处都带 press 触觉，与旧实现的调用点一致）

  @objc private func openReleasePressed() {
    TiebaSceneHaptics.fire("press")
    guard let url = service.release?.url else { return }
    // 旧实现：以强制系统浏览器方式打开 release 链接。
    TiebaLinkOpener.openExternal(url)
  }

  @objc private func retryPressed() {
    TiebaSceneHaptics.fire("press")
    Task { @MainActor [weak self] in
      guard let self else { return }
      await self.service.check()
    }
  }

  @objc private func closePressed() {
    TiebaSceneHaptics.fire("press")
    dismiss(animated: true)
  }

  // MARK: - 文本处理

  private static let releaseDateParser = ISO8601DateFormatter()
  private static let releaseDateFormatter: DateFormatter = TiebaDateFormats.fixed("yyyy-MM-dd")

  /// 2026-09-01T14:13:52Z → 2026-09-01；不合规范回空串。
  static func formatDate(_ iso: String?) -> String {
    guard let iso, let date = releaseDateParser.date(from: iso) else { return "" }
    return releaseDateFormatter.string(from: date)
  }

  /// Release 说明（markdown）→ 属性文本：解析交给系统 AttributedString(markdown:)，
  /// 不再手写正则逐条"洗"符号；强调按 inlinePresentationIntent 映射字体，
  /// 列表项补回"· "前缀（UILabel 不渲染块级缩进）。
  private static func notesAttributed(_ markdown: String) -> NSAttributedString {
    let baseFont = TiebaSimpleText.font(size: 13, weight: .regular)
    let scaledLineHeight = TiebaSimpleText.lineHeight(
      19, font: baseFont, scale: TiebaTypography.uiScale(),
      textStyle: TiebaSimpleText.textStyle(for: 13))
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = scaledLineHeight
    paragraph.maximumLineHeight = scaledLineHeight
    let baseAttributes: [NSAttributedString.Key: Any] = [
      .font: baseFont, .paragraphStyle: paragraph, .foregroundColor: UIColor.secondaryLabel,
    ]
    guard let parsed = try? AttributedString(markdown: markdown) else {
      // 解析失败极罕见（markdown 是本地字符串）：按原文展示，不做有损清洗。
      return NSAttributedString(string: markdown, attributes: baseAttributes)
    }
    let output = NSMutableAttributedString()
    var previousIntent: PresentationIntent?
    for run in parsed.runs {
      var font = baseFont
      if let inline = run.inlinePresentationIntent {
        if inline.contains(.code) {
          font = .monospacedSystemFont(ofSize: baseFont.pointSize, weight: .regular)
        } else {
          var traits: UIFontDescriptor.SymbolicTraits = []
          if inline.contains(.stronglyEmphasized) { traits.insert(.traitBold) }
          if inline.contains(.emphasized) { traits.insert(.traitItalic) }
          if let descriptor = baseFont.fontDescriptor.withSymbolicTraits(traits) {
            font = UIFont(descriptor: descriptor, size: baseFont.pointSize)
          }
        }
      }
      var text = String(parsed[run.range].characters)
      let intent = run.presentationIntent
      let isListItem = intent?.components.contains(where: { component in
        if case .listItem = component.kind { return true }
        return false
      }) ?? false
      // 列表项补回"· "前缀（UILabel 不渲染块级缩进；旧实现同样用"· "）。
      // 同一项被行内样式（加粗/斜体/代码）切成多个 run 时共享同一个
      // presentationIntent，只在首段补一次，避免 "· 粗体· 正文"。
      if isListItem, intent != previousIntent {
        text = "· " + text
      }
      previousIntent = intent
      var attributes = baseAttributes
      attributes[.font] = font
      output.append(NSAttributedString(string: text, attributes: attributes))
    }
    return output
  }

  /// 行高对齐（原样式 lineHeight 18）：UILabel 没有 lineHeight，用段落样式给；
  /// 颜色也一并写进属性串（UILabel 对 attributedText 不保证回落 textColor）。
  private static func lineHeightAttributed(
    _ text: String,
    font: UIFont,
    lineHeight: CGFloat,
    color: UIColor
  ) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = lineHeight
    paragraph.maximumLineHeight = lineHeight
    return NSAttributedString(
      string: text,
      attributes: [.font: font, .paragraphStyle: paragraph, .foregroundColor: color]
    )
  }
}

/// 弹窗胶囊按钮：视觉高约 35pt（9pt 内边距 + 14pt 字），命中区上下外扩到 44pt。
private final class TiebaUpdateDialogButton: UIButton {
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return false }
    let dy = max((44 - bounds.height) / 2, 0)
    let dx = max((44 - bounds.width) / 2, 0)
    return bounds.insetBy(dx: -min(dx, 6), dy: -dy).contains(point)
  }
}
