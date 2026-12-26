// TiebaUpdateDialogViewController —— 「检查更新」结果弹窗
//（随关于页一起原生化）
//
// 形态：`.overFullScreen` + `.crossDissolve` + 半透明遮罩（rgba(0,0,0,0.35)），
// 卡片 = 三层表面的主卡片（elevated 白/暗表面 + 16 圆角 + 1px 细边框，无玻璃/黑投影）+
// 最大宽 420 / 最大高 78%——与设计 token 一致，内容克制可读。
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

  private let card = UIView()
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
    // Dynamic Type / 深浅 / 增强对比换档：标签字体重排 + 按钮字体/排列 + 卡片配色重算。
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) {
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
    cardWidthConstraint?.constant = max(
      min(TiebaLayout.modalMaxWidth, view.bounds.width - TiebaDesignSystem.Space.l * 2), 0)
  }

  // MARK: - 布局

  private func setUpCard() {
    // 卡片材质：三层表面的主卡片（elevated 底色 + 16 圆角 + 1px 细边框，无玻璃/阴影），
    // 具体配色在 applyCardAppearance() 按当前主题 trait 落定。
    card.layer.cornerRadius = TiebaDesignSystem.Radius.card
    card.layer.cornerCurve = .continuous
    card.clipsToBounds = true
    card.translatesAutoresizingMaskIntoConstraints = false

    stack.axis = .vertical
    stack.spacing = TiebaDesignSystem.Space.ms
    stack.alignment = .fill
    stack.translatesAutoresizingMaskIntoConstraints = false

    titleLabel.font = TiebaTypography.uiFont(.mainTitle)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 0

    metaLabel.numberOfLines = 0
    metaLabel.adjustsFontForContentSizeCategory = true

    notesLabel.font = TiebaTypography.uiFont(.footnote)
    notesLabel.adjustsFontForContentSizeCategory = true
    notesLabel.numberOfLines = 0
    notesLabel.translatesAutoresizingMaskIntoConstraints = false
    notesScroll.translatesAutoresizingMaskIntoConstraints = false
    notesScroll.addSubview(notesLabel)
    notesScroll.contentInset = UIEdgeInsets(
      top: 0, left: 0, bottom: TiebaDesignSystem.Space.xs, right: 0)

    configure(button: openReleaseButton, title: "在浏览器中打开")
    configure(button: retryButton, title: "重试")
    configure(button: closeButton, title: "关闭")
    openReleaseButton.addTarget(self, action: #selector(openReleasePressed), for: .touchUpInside)
    retryButton.addTarget(self, action: #selector(retryPressed), for: .touchUpInside)
    closeButton.addTarget(self, action: #selector(closePressed), for: .touchUpInside)

    actionsStack.axis = .horizontal
    actionsStack.spacing = TiebaDesignSystem.Space.ms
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
    stack.setCustomSpacing(TiebaDesignSystem.Space.ms, after: metaLabel)
    stack.setCustomSpacing(TiebaDesignSystem.Space.m, after: notesScroll)

    card.addSubview(stack)
    view.addSubview(card)

    notesHeightConstraint = notesScroll.heightAnchor.constraint(equalTo: notesLabel.heightAnchor)
    notesHeightConstraint?.priority = .defaultHigh
    cardWidthConstraint = card.widthAnchor.constraint(equalToConstant: 320)

    NSLayoutConstraint.activate([
      card.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      card.heightAnchor.constraint(lessThanOrEqualTo: view.heightAnchor, multiplier: 0.78),

      stack.leadingAnchor.constraint(
        equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      stack.trailingAnchor.constraint(
        equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      stack.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),
      stack.bottomAnchor.constraint(
        equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),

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
    actionsStack.spacing = TiebaDesignSystem.Space.ms
  }

  /// 按钮形态：操作字号 token（14 semibold）+ 小按钮圆角（Radius.micro=6），
  /// 不再用胶囊圆角。主色底/前景色由刷新时按当前主题填（对比度安全前景见 reload）。
  private func configure(button: UIButton, title: String) {
    var config = UIButton.Configuration.filled()
    config.title = title
    config.cornerStyle = .fixed
    config.background.cornerRadius = TiebaDesignSystem.Radius.micro
    config.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.s,
      leading: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.s,
      trailing: TiebaDesignSystem.Space.m
    )
    let actionFont = TiebaTypography.uiFont(.action, weight: .semibold)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = actionFont
      return outgoing
    }
    button.configuration = config
    button.setContentHuggingPriority(.required, for: .horizontal)
    button.setContentCompressionResistancePriority(.required, for: .horizontal)
  }

  /// 卡片表面按当前主题 / 形态 / 增强对比落定（elevated + 16 圆角 + 细边框，无玻璃/阴影）。
  private func applyCardAppearance() {
    TiebaDesignSystem.Surface.applyCard(
      to: card, theme: TiebaChromeTheme.current, traits: traitCollection)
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

    let metaFont = TiebaTypography.uiFont(.footnote)
    let metaLineHeight = TiebaSimpleText.lineHeight(
      18, font: metaFont, scale: TiebaTypography.uiScale(),
      textStyle: TiebaSimpleText.textStyle(for: TiebaDesignSystem.Typography.footnote))
    if status == .done, let release {
      let prefix = hasUpdate ? "最新 v\(release.version)" : "当前 v\(currentVersion)"
      let date = Self.formatDate(release.publishedAt)
      metaLabel.isHidden = false
      metaLabel.attributedText = Self.lineHeightAttributed(
        date.isEmpty ? prefix : "\(prefix) · 发布于 \(date)",
        font: metaFont,
        lineHeight: metaLineHeight,
        color: theme.metadataLabel
      )
    } else if status == .error {
      metaLabel.isHidden = false
      metaLabel.attributedText = Self.lineHeightAttributed(
        service.error ?? "网络异常，请稍后重试",
        font: metaFont,
        lineHeight: metaLineHeight,
        color: theme.metadataLabel
      )
    } else {
      metaLabel.isHidden = true
      metaLabel.attributedText = nil
    }

    let notes = (status == .done) ? (release?.notes ?? "") : ""
    if !notes.isEmpty {
      notesScroll.isHidden = false
      notesLabel.attributedText = Self.notesAttributed(notes, color: theme.metadataLabel)
    } else {
      notesScroll.isHidden = true
      notesLabel.attributedText = nil
    }

    openReleaseButton.isHidden = !(status == .done && release != nil)
    // 失败态给出直接重试入口，不必关闭弹窗再回关于页重点。
    retryButton.isHidden = status != .error
    applyCardAppearance()
    // 主色跟随应用内主题（旧实现的主色 / 文字色 / 背景色三元组）。
    // 填充上的前景按相对亮度选白/近黑，浅色主色（如暗夜蓝 #64A5FF）上不再硬塞白字。
    openReleaseButton.configuration?.baseForegroundColor = theme.onTint
    openReleaseButton.configuration?.background.backgroundColor = theme.tint
    openReleaseButton.configuration?.background.strokeColor = nil
    retryButton.configuration?.baseForegroundColor = theme.onTint
    retryButton.configuration?.background.backgroundColor = theme.tint
    retryButton.configuration?.background.strokeColor = nil
    // 关闭是次级操作：内嵌 secondary surface + 主文字色，不抢主操作品牌色。
    closeButton.configuration?.baseForegroundColor = theme.labelColor
    closeButton.configuration?.background.backgroundColor = theme.surface(.secondary)
    closeButton.configuration?.background.strokeColor = theme.cardBorder
    closeButton.configuration?.background.strokeWidth = TiebaDesignSystem.Surface.borderWidth(
      displayScale: traitCollection.displayScale)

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
  private static func notesAttributed(_ markdown: String, color: UIColor) -> NSAttributedString {
    let baseFont = TiebaTypography.uiFont(.footnote)
    let scaledLineHeight = TiebaSimpleText.lineHeight(
      19, font: baseFont, scale: TiebaTypography.uiScale(),
      textStyle: TiebaSimpleText.textStyle(for: TiebaDesignSystem.Typography.footnote))
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = scaledLineHeight
    paragraph.maximumLineHeight = scaledLineHeight
    let baseAttributes: [NSAttributedString.Key: Any] = [
      .font: baseFont, .paragraphStyle: paragraph, .foregroundColor: color,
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

/// 弹窗按钮：视觉高约 35pt（8pt 内边距 + 14pt 字），命中区上下外扩到 44pt。
private final class TiebaUpdateDialogButton: UIButton {
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return false }
    let dy = max((44 - bounds.height) / 2, 0)
    let dx = max((44 - bounds.width) / 2, 0)
    return bounds.insetBy(dx: -min(dx, 6), dy: -dy).contains(point)
  }
}
