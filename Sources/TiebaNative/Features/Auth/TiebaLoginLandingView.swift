// 登录页引导面（重构版）：
//   贴吧Lite（弱化品牌文字，全页唯一标识）
//   登录百度账号（主标题）
//   同步关注、签到、收藏和个人资料（次级说明）
//   [登录百度账号]（唯一品牌色实心主按钮，10 圆角，≥50pt）
//   隐私说明（可点入口，展开既有凭据存储说明文案）
//
// 视觉约束：中性页面底、大量留白、无图片/渐变/玻璃材质、无多层卡片；
// 内容列最大 700pt 居中（TiebaLayout.maxContentWidth），页面边距 16pt；
// 圆角只用 10（按钮/错误提示）；文字全部走语义字体，支持 Dynamic Type / 深色 /
// 增强对比 / Reduce Motion / VoiceOver。
import UIKit

final class TiebaLoginLandingView: UIView {
  /// 引导面承载的登录流程状态（与控制器 Phase 一一映射，视图不持有业务状态）。
  enum State: Equatable {
    case intro
    case loading(String)
    case extracting(String)
    case success
    case error(String)
  }

  private enum Metrics {
    static let pageMargin: CGFloat = TiebaDesignSystem.Space.m
    static let primaryHeight: CGFloat = 50
    static let minHitHeight: CGFloat = 44
    /// 上下呼吸留白（内容不足一屏时居中，大字号超出时仍保留滚动边距）。
    static let verticalMargin: CGFloat = TiebaDesignSystem.Space.l
    static let errorIconSize: CGFloat = 16
  }

  /// 既有隐私说明文案（原登录页底部提示原文，逐字保留）。
  static let privacyNoticeText =
    "登录凭据仅保存在本机安全存储（Keychain）与 Cookie 存储中，仅用于请求百度接口。"

  var onPrimary: (() -> Void)?
  var onSecondary: (() -> Void)?

  private let scrollView = UIScrollView()
  private let container = UIView()
  private let contentStack = UIStackView()
  private let brandLabel = UILabel()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let formStack = UIStackView()
  private let errorBanner = UIView()
  private let errorIconView = UIImageView()
  private let errorTitleLabel = UILabel()
  private let errorMessageLabel = UILabel()
  private let primaryButton = UIButton(type: .system)
  private let secondaryButton = UIButton(type: .system)
  private let privacyButton = UIButton(type: .system)
  private let privacyNoteLabel = UILabel()

  private var state: State = .intro
  private var privacyExpanded = false
  private var styleRegistration: UITraitChangeRegistration?
  private var typographyObservation: TiebaPreferenceObservation?

  // MARK: - 低饱和错误色（亮/暗 / 增强对比自适应）

  private static let errorForeground = UIColor { traits in
    if traits.accessibilityContrast == .high {
      return traits.userInterfaceStyle == .dark
        ? UIColor(red: 1.0, green: 0.78, blue: 0.76, alpha: 1)
        : UIColor(red: 0.48, green: 0.05, blue: 0.05, alpha: 1)
    }
    return traits.userInterfaceStyle == .dark
      ? UIColor(red: 1.0, green: 0.56, blue: 0.52, alpha: 1)
      : UIColor(red: 0.64, green: 0.13, blue: 0.13, alpha: 1)
  }

  private static let errorBackground = UIColor { traits in
    let alpha: CGFloat
    if traits.accessibilityContrast == .high {
      alpha = traits.userInterfaceStyle == .dark ? 0.26 : 0.14
    } else {
      alpha = traits.userInterfaceStyle == .dark ? 0.16 : 0.08
    }
    return UIColor.systemRed.resolvedColor(with: traits).withAlphaComponent(alpha)
  }

  // MARK: - 生命周期

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    buildHierarchy()
    applyTypography()
    applyTheme()
    styleRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (view: TiebaLoginLandingView, _: UITraitCollection) in
      view.applyTypography()
      view.applyTheme()
    }
    // 应用内界面字号（设置 → 个性化）变化时同步重排字体（不改业务状态）。
    typographyObservation = TiebaPreferenceChange.observe(keys: [
      TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey,
      TiebaTypography.followsBodyKey, TiebaTypography.legacyScaleKey,
    ]) { [weak self] in
      guard let self else { return }
      self.applyTypography()
      self.applyTheme()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  // MARK: - 对外接口

  /// 刷新为最新登录状态（错误内联在按钮上方，加载/成功禁用主按钮）。
  func setState(_ newState: State, animated: Bool) {
    let previous = state
    state = newState

    switch newState {
    case .error(let message):
      errorMessageLabel.text = message
      errorBanner.accessibilityLabel = "登录失败：\(message)"
      let wasHidden = errorBanner.isHidden
      errorBanner.isHidden = false
      if wasHidden {
        if animated, !TiebaReduceMotion.isEnabled, window != nil {
          errorBanner.alpha = 0
          errorBanner.transform = CGAffineTransform(translationX: 0, y: -4)
          TiebaAnimation.animate(
            duration: TiebaAnimationDuration.tapFeedback,
            options: [.beginFromCurrentState, .allowUserInteraction],
            animations: {
              self.errorBanner.alpha = 1
              self.errorBanner.transform = .identity
            })
        } else {
          errorBanner.alpha = 1
          errorBanner.transform = .identity
        }
      } else {
        errorBanner.alpha = 1
        errorBanner.transform = .identity
      }
    case .intro, .loading, .extracting, .success:
      errorBanner.isHidden = true
      errorBanner.alpha = 1
      errorBanner.transform = .identity
      errorMessageLabel.text = nil
      errorBanner.accessibilityLabel = nil
    }
    applyButtonConfigurations()
    if previous != newState { setNeedsLayout() }
  }

  /// 主题切换（导航壳回调）重取主题色；系统 trait 变化由内部登记处理。
  func refreshTheme() {
    applyTheme()
  }

  // MARK: - 构建

  private func buildHierarchy() {
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.contentInsetAdjustmentBehavior = .never
    scrollView.alwaysBounceVertical = false
    scrollView.showsVerticalScrollIndicator = true
    scrollView.delaysContentTouches = false
    addSubview(scrollView)

    container.translatesAutoresizingMaskIntoConstraints = false
    scrollView.addSubview(container)

    contentStack.translatesAutoresizingMaskIntoConstraints = false
    contentStack.axis = .vertical
    contentStack.alignment = .fill
    contentStack.spacing = 0
    container.addSubview(contentStack)

    brandLabel.translatesAutoresizingMaskIntoConstraints = false
    brandLabel.text = "贴吧Lite"
    brandLabel.numberOfLines = 0
    brandLabel.textAlignment = .center
    brandLabel.lineBreakMode = .byWordWrapping
    brandLabel.adjustsFontForContentSizeCategory = true

    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.text = "登录百度账号"
    titleLabel.numberOfLines = 0
    titleLabel.textAlignment = .center
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.accessibilityTraits = .header
    titleLabel.adjustsFontForContentSizeCategory = true

    subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
    subtitleLabel.text = "同步关注、签到、收藏和个人资料"
    subtitleLabel.numberOfLines = 0
    subtitleLabel.textAlignment = .center
    subtitleLabel.lineBreakMode = .byWordWrapping
    subtitleLabel.adjustsFontForContentSizeCategory = true

    buildErrorBanner()

    formStack.translatesAutoresizingMaskIntoConstraints = false
    formStack.axis = .vertical
    formStack.alignment = .fill
    formStack.spacing = TiebaDesignSystem.Space.ms
    formStack.addArrangedSubview(errorBanner)
    formStack.addArrangedSubview(primaryButton)
    formStack.addArrangedSubview(secondaryButton)

    configurePrimaryButton()
    configureSecondaryButton()
    configurePrivacyButton()

    privacyNoteLabel.translatesAutoresizingMaskIntoConstraints = false
    privacyNoteLabel.text = Self.privacyNoticeText
    privacyNoteLabel.numberOfLines = 0
    privacyNoteLabel.lineBreakMode = .byWordWrapping
    privacyNoteLabel.textAlignment = .center
    privacyNoteLabel.adjustsFontForContentSizeCategory = true
    privacyNoteLabel.isHidden = true

    contentStack.addArrangedSubview(brandLabel)
    contentStack.addArrangedSubview(titleLabel)
    contentStack.addArrangedSubview(subtitleLabel)
    contentStack.addArrangedSubview(formStack)
    contentStack.addArrangedSubview(privacyButton)
    contentStack.addArrangedSubview(privacyNoteLabel)

    contentStack.setCustomSpacing(TiebaDesignSystem.Space.l, after: brandLabel)
    contentStack.setCustomSpacing(TiebaDesignSystem.Space.s, after: titleLabel)
    contentStack.setCustomSpacing(TiebaDesignSystem.Space.xl, after: subtitleLabel)
    contentStack.setCustomSpacing(TiebaDesignSystem.Space.l, after: formStack)
    contentStack.setCustomSpacing(TiebaDesignSystem.Space.xs, after: privacyButton)

    // 内容列：两侧至少 16pt，宽屏收进 700pt 并居中；内容短时垂直居中留白，
    // 大字号/横屏内容超高时可滚动不裁切。
    let fillWidth = contentStack.widthAnchor.constraint(
      equalTo: container.widthAnchor, constant: -Metrics.pageMargin * 2)
    fillWidth.priority = UILayoutPriority(999)
    let preferredMaxWidth = contentStack.widthAnchor.constraint(
      equalToConstant: TiebaLayout.maxContentWidth)
    preferredMaxWidth.priority = UILayoutPriority(998)
    let fillHeight = container.heightAnchor.constraint(
      equalTo: scrollView.frameLayoutGuide.heightAnchor)
    fillHeight.priority = UILayoutPriority(250)
    let centerY = contentStack.centerYAnchor.constraint(equalTo: container.centerYAnchor)
    centerY.priority = UILayoutPriority(750)

    NSLayoutConstraint.activate([
      scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
      scrollView.topAnchor.constraint(equalTo: topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

      container.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
      container.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
      container.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
      container.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
      container.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
      container.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.heightAnchor),
      fillHeight,

      contentStack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
      contentStack.leadingAnchor.constraint(
        greaterThanOrEqualTo: container.leadingAnchor, constant: Metrics.pageMargin),
      contentStack.trailingAnchor.constraint(
        lessThanOrEqualTo: container.trailingAnchor, constant: -Metrics.pageMargin),
      contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth),
      fillWidth,
      preferredMaxWidth,
      contentStack.topAnchor.constraint(
        greaterThanOrEqualTo: container.topAnchor, constant: Metrics.verticalMargin),
      contentStack.bottomAnchor.constraint(
        lessThanOrEqualTo: container.bottomAnchor, constant: -Metrics.verticalMargin),
      centerY,
    ])
  }

  private func buildErrorBanner() {
    errorBanner.translatesAutoresizingMaskIntoConstraints = false
    errorBanner.layer.cornerRadius = TiebaDesignSystem.Radius.media
    errorBanner.layer.cornerCurve = .continuous
    errorBanner.backgroundColor = Self.errorBackground
    errorBanner.isHidden = true
    errorBanner.isAccessibilityElement = true
    errorBanner.accessibilityTraits = .staticText

    errorIconView.translatesAutoresizingMaskIntoConstraints = false
    errorIconView.image = UIImage(
      systemName: "exclamationmark.circle",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
    errorIconView.tintColor = Self.errorForeground
    errorIconView.contentMode = .scaleAspectFit
    errorIconView.setContentCompressionResistancePriority(.required, for: .horizontal)
    errorIconView.setContentHuggingPriority(.required, for: .horizontal)

    errorTitleLabel.translatesAutoresizingMaskIntoConstraints = false
    errorTitleLabel.text = "登录失败"
    errorTitleLabel.numberOfLines = 0
    errorTitleLabel.lineBreakMode = .byWordWrapping
    errorTitleLabel.textColor = Self.errorForeground
    errorTitleLabel.adjustsFontForContentSizeCategory = true

    errorMessageLabel.translatesAutoresizingMaskIntoConstraints = false
    errorMessageLabel.numberOfLines = 0
    errorMessageLabel.lineBreakMode = .byWordWrapping
    errorMessageLabel.textColor = .label
    errorMessageLabel.adjustsFontForContentSizeCategory = true

    let textStack = UIStackView(arrangedSubviews: [errorTitleLabel, errorMessageLabel])
    textStack.translatesAutoresizingMaskIntoConstraints = false
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xxs

    let row = UIStackView(arrangedSubviews: [errorIconView, textStack])
    row.translatesAutoresizingMaskIntoConstraints = false
    row.axis = .horizontal
    row.alignment = .top
    row.spacing = TiebaDesignSystem.Space.s
    errorBanner.addSubview(row)

    NSLayoutConstraint.activate([
      errorIconView.widthAnchor.constraint(equalToConstant: Metrics.errorIconSize),
      errorIconView.heightAnchor.constraint(equalToConstant: Metrics.errorIconSize),
      row.leadingAnchor.constraint(equalTo: errorBanner.leadingAnchor, constant: TiebaDesignSystem.Space.ms),
      row.trailingAnchor.constraint(equalTo: errorBanner.trailingAnchor, constant: -TiebaDesignSystem.Space.ms),
      row.topAnchor.constraint(equalTo: errorBanner.topAnchor, constant: TiebaDesignSystem.Space.ms),
      row.bottomAnchor.constraint(equalTo: errorBanner.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
    ])
  }

  private func configurePrimaryButton() {
    primaryButton.translatesAutoresizingMaskIntoConstraints = false
    primaryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: Metrics.primaryHeight).isActive = true
    primaryButton.titleLabel?.numberOfLines = 0
    primaryButton.titleLabel?.textAlignment = .center
    primaryButton.addAction(UIAction { [weak self] _ in
      self?.onPrimary?()
    }, for: .touchUpInside)
  }

  private func configureSecondaryButton() {
    secondaryButton.translatesAutoresizingMaskIntoConstraints = false
    secondaryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: Metrics.minHitHeight).isActive = true
    secondaryButton.titleLabel?.numberOfLines = 0
    secondaryButton.titleLabel?.textAlignment = .center
    secondaryButton.isHidden = true
    secondaryButton.addAction(UIAction { [weak self] _ in
      self?.onSecondary?()
    }, for: .touchUpInside)
  }

  private func configurePrivacyButton() {
    privacyButton.translatesAutoresizingMaskIntoConstraints = false
    privacyButton.heightAnchor.constraint(greaterThanOrEqualToConstant: Metrics.minHitHeight).isActive = true
    privacyButton.addAction(UIAction { [weak self] _ in
      self?.togglePrivacy()
    }, for: .touchUpInside)
  }

  // MARK: - 排版 / 主题

  private func applyTypography() {
    brandLabel.font = TiebaSimpleText.uiFont(style: .subheadline, weight: .semibold)
    titleLabel.font = TiebaTypography.uiFont(.pageTitle)
    subtitleLabel.font = TiebaSimpleText.uiFont(style: .subheadline)
    errorTitleLabel.font = TiebaSimpleText.uiFont(style: .footnote, weight: .semibold)
    errorMessageLabel.font = TiebaSimpleText.uiFont(style: .footnote)
    privacyNoteLabel.font = TiebaSimpleText.uiFont(style: .footnote)
    applyButtonConfigurations()
  }

  private func applyTheme() {
    let theme = TiebaChromeTheme.current
    brandLabel.textColor = theme.metadataLabel
    titleLabel.textColor = .label
    subtitleLabel.textColor = theme.metadataLabel
    privacyNoteLabel.textColor = theme.metadataLabel
    errorTitleLabel.textColor = Self.errorForeground
    errorMessageLabel.textColor = .label
    errorIconView.tintColor = Self.errorForeground
    errorBanner.backgroundColor = Self.errorBackground
    applyButtonConfigurations()
  }

  /// 链接色按当前主题底做对比安全处理（≥ 4.5:1），并随 trait 动态解析。
  private func linkColor(theme: TiebaChromeTheme) -> UIColor {
    let tint = theme.tint
    let background = theme.pageBackground
    return UIColor { traits in
      TiebaChromeTheme.accessibleForeground(from: tint, on: background, traits: traits)
    }
  }

  private func privacyChevron() -> UIImage? {
    let name = privacyExpanded ? "chevron.up" : "chevron.down"
    return UIImage(
      systemName: name,
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
  }

  private func applyButtonConfigurations() {
    let theme = TiebaChromeTheme.current
    let link = linkColor(theme: theme)
    let primaryFont = TiebaSimpleText.uiFont(style: .callout, weight: .semibold)
    let secondaryFont = TiebaSimpleText.uiFont(style: .subheadline, weight: .medium)

    // 主按钮：全页唯一品牌色区域；加载/提取/成功态禁用并收起交互，防重复提交。
    var primary = UIButton.Configuration.filled()
    primary.cornerStyle = .fixed
    primary.background.cornerRadius = TiebaDesignSystem.Radius.media
    let busy: Bool
    let interactive: Bool
    switch state {
    case .intro:
      primary.title = "登录百度账号"
      busy = false
      interactive = true
      primaryButton.accessibilityLabel = "登录百度账号"
      primaryButton.accessibilityHint = "打开百度账号登录页面"
    case .loading(let message):
      primary.title = message
      busy = true
      interactive = false
      primaryButton.accessibilityLabel = message
      primaryButton.accessibilityHint = "正在加载，请稍候"
    case .extracting(let message):
      primary.title = message
      busy = true
      interactive = false
      primaryButton.accessibilityLabel = message
      primaryButton.accessibilityHint = "正在获取用户信息，请稍候"
    case .success:
      primary.title = "登录成功"
      busy = false
      interactive = false
      primaryButton.accessibilityLabel = "登录成功"
      primaryButton.accessibilityHint = "正在返回"
    case .error:
      primary.title = "重新加载"
      busy = false
      interactive = true
      primaryButton.accessibilityLabel = "重新加载"
      primaryButton.accessibilityHint = "重新打开百度账号登录页面"
    }
    // 加载/成功等禁用态仍保持满不透明品牌底 + 对比前景（不降透明度，避免白字
    // 压浅蓝对比不足）；忙碌状态由转圈、文案变化与禁用态共同表达。
    primary.baseBackgroundColor = theme.tint
    primary.baseForegroundColor = theme.onTint
    primary.background.backgroundColor = theme.tint
    primary.background.backgroundColorTransformer = UIConfigurationColorTransformer { _ in theme.tint }
    primary.contentInsets = NSDirectionalEdgeInsets(
      top: 14, leading: TiebaDesignSystem.Space.m,
      bottom: 14, trailing: TiebaDesignSystem.Space.m)
    primary.titleAlignment = .center
    primary.titleLineBreakMode = .byWordWrapping
    primary.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = primaryFont
      // 禁用态（加载/提取/成功）仍保持主按钮上的品牌对比前景，不随系统禁用态变灰。
      outgoing.foregroundColor = theme.onTint
      return outgoing
    }
    primary.showsActivityIndicator = busy
    if busy {
      primary.image = nil
      primary.imagePadding = 0
      primary.activityIndicatorColorTransformer = UIConfigurationColorTransformer { _ in theme.onTint }
    } else if state == .success {
      primary.image = UIImage(
        systemName: "checkmark.circle.fill",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
      primary.imagePlacement = .leading
      primary.imagePadding = TiebaDesignSystem.Space.s
    } else if case .error = state {
      primary.image = UIImage(
        systemName: "arrow.clockwise",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
      primary.imagePlacement = .leading
      primary.imagePadding = TiebaDesignSystem.Space.s
    } else {
      primary.image = nil
      primary.imagePadding = 0
    }
    primaryButton.configuration = primary
    primaryButton.isEnabled = interactive
    primaryButton.titleLabel?.numberOfLines = 0
    primaryButton.titleLabel?.lineBreakMode = .byWordWrapping
    primaryButton.titleLabel?.textAlignment = .center

    // 次级操作：加载/提取中「取消」，失败「返回」；其余状态隐藏。
    var secondary = UIButton.Configuration.plain()
    switch state {
    case .loading, .extracting:
      secondary.title = "取消"
      secondaryButton.accessibilityHint = "取消登录并返回"
      secondaryButton.isHidden = false
    case .error:
      secondary.title = "返回"
      secondaryButton.accessibilityHint = "返回上一页"
      secondaryButton.isHidden = false
    case .intro, .success:
      secondary.title = nil
      secondaryButton.isHidden = true
    }
    secondary.baseForegroundColor = link
    secondary.contentInsets = NSDirectionalEdgeInsets(
      top: 10, leading: TiebaDesignSystem.Space.m,
      bottom: 10, trailing: TiebaDesignSystem.Space.m)
    secondary.titleAlignment = .center
    secondary.titleLineBreakMode = .byWordWrapping
    secondary.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = secondaryFont
      outgoing.foregroundColor = link
      return outgoing
    }
    secondaryButton.configuration = secondary
    secondaryButton.titleLabel?.numberOfLines = 0
    secondaryButton.titleLabel?.lineBreakMode = .byWordWrapping

    // 隐私说明入口：小字号链接，可展开既有隐私说明文案。
    var privacy = UIButton.Configuration.plain()
    privacy.title = "隐私说明"
    privacy.image = privacyChevron()
    privacy.imagePlacement = .trailing
    privacy.imagePadding = TiebaDesignSystem.Space.xs
    privacy.baseForegroundColor = link
    privacy.contentInsets = NSDirectionalEdgeInsets(
      top: 10, leading: TiebaDesignSystem.Space.ms,
      bottom: 10, trailing: TiebaDesignSystem.Space.ms)
    privacy.titleAlignment = .center
    privacy.titleLineBreakMode = .byWordWrapping
    privacy.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = TiebaSimpleText.uiFont(style: .footnote, weight: .medium)
      outgoing.foregroundColor = link
      return outgoing
    }
    privacyButton.configuration = privacy
    privacyButton.titleLabel?.numberOfLines = 0
    privacyButton.titleLabel?.lineBreakMode = .byWordWrapping
    privacyButton.accessibilityLabel = "隐私说明"
    privacyButton.accessibilityValue = privacyExpanded ? "已展开" : "已收起"
    privacyButton.accessibilityHint = privacyExpanded
      ? "收起登录凭据存储说明" : "展开登录凭据存储说明"
  }

  // MARK: - 隐私说明展开

  private func togglePrivacy() {
    privacyExpanded.toggle()
    applyButtonConfigurations()
    if privacyExpanded {
      privacyNoteLabel.isHidden = false
      if !TiebaReduceMotion.isEnabled, window != nil {
        privacyNoteLabel.alpha = 0
        privacyNoteLabel.transform = CGAffineTransform(translationX: 0, y: -4)
        TiebaAnimation.animate(
          duration: TiebaAnimationDuration.tapFeedback,
          options: [.beginFromCurrentState, .allowUserInteraction],
          animations: {
            self.privacyNoteLabel.alpha = 1
            self.privacyNoteLabel.transform = .identity
          })
      } else {
        privacyNoteLabel.alpha = 1
        privacyNoteLabel.transform = .identity
      }
      if UIAccessibility.isVoiceOverRunning {
        UIAccessibility.post(
          notification: .announcement, argument: "隐私说明：\(Self.privacyNoticeText)")
      }
    } else if !TiebaReduceMotion.isEnabled, window != nil {
      TiebaAnimation.animate(
        duration: TiebaAnimationDuration.tapFeedback,
        options: [.beginFromCurrentState, .allowUserInteraction],
        animations: {
          self.privacyNoteLabel.alpha = 0
          self.privacyNoteLabel.transform = CGAffineTransform(translationX: 0, y: -4)
        },
        completion: { _ in
          guard !self.privacyExpanded else { return }
          self.privacyNoteLabel.isHidden = true
          self.privacyNoteLabel.alpha = 1
          self.privacyNoteLabel.transform = .identity
        })
    } else {
      privacyNoteLabel.isHidden = true
      privacyNoteLabel.alpha = 1
      privacyNoteLabel.transform = .identity
    }
  }
}
