import UIKit

/// 未登录关注页的内容区引导（重构版）：
/// 与内容区共享页面底色与 16pt 边距，顶对齐紧凑排布（不居中大空白）；
/// 文案固定为「登录后管理你的关注贴吧 / 同步关注列表、签到状态和浏览记录」
/// + 两个轻量按钮 [登录百度账号] [先去逛逛]。
final class TiebaHomeWelcomeView: UIView {
  var onLogin: (() -> Void)?
  var onExplore: (() -> Void)?

  private let scrollView = UIScrollView()
  private let content = UIStackView()
  private let titleLabel = UILabel()
  private let detailLabel = UILabel()
  private let actions = UIStackView()
  private let loginButton = UIButton(type: .system)
  private let exploreButton = UIButton(type: .system)
  private var styleRegistration: UITraitChangeRegistration?
  private var isEmbeddedInCell = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    build()
    applyTypography()
    applyColors()
    styleRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (view: TiebaHomeWelcomeView, _: UITraitCollection) in
      view.applyTypography()
      view.applyColors()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func build() {
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.alwaysBounceVertical = true
    scrollView.showsVerticalScrollIndicator = false
    scrollView.scrollsToTop = false
    scrollView.contentInsetAdjustmentBehavior = .never
    scrollView.isAccessibilityElement = false
    addSubview(scrollView)

    content.translatesAutoresizingMaskIntoConstraints = false
    content.axis = .vertical
    content.alignment = .fill
    content.spacing = TiebaDesignSystem.Space.m
    scrollView.addSubview(content)

    let emblem = UIImageView(image: UIImage(named: "AboutIcon") ?? UIImage(named: "SplashScreenLogo"))
    emblem.translatesAutoresizingMaskIntoConstraints = false
    emblem.contentMode = .scaleAspectFit
    emblem.layer.cornerCurve = .continuous
    emblem.layer.cornerRadius = 16
    emblem.clipsToBounds = true
    let brand = UIView()
    brand.addSubview(emblem)
    NSLayoutConstraint.activate([
      emblem.widthAnchor.constraint(equalToConstant: 68),
      emblem.heightAnchor.constraint(equalToConstant: 68),
      emblem.centerXAnchor.constraint(equalTo: brand.centerXAnchor),
      emblem.topAnchor.constraint(equalTo: brand.topAnchor),
      emblem.bottomAnchor.constraint(equalTo: brand.bottomAnchor),
    ])
    if emblem.image != nil { content.addArrangedSubview(brand) }
    titleLabel.textAlignment = .center
    detailLabel.textAlignment = .center
    titleLabel.text = "登录后管理关注的贴吧"
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.accessibilityTraits = .header
    titleLabel.translatesAutoresizingMaskIntoConstraints = false

    detailLabel.text = "同步关注列表、签到状态和浏览记录"
    detailLabel.numberOfLines = 0
    detailLabel.lineBreakMode = .byWordWrapping
    detailLabel.translatesAutoresizingMaskIntoConstraints = false

    loginButton.translatesAutoresizingMaskIntoConstraints = false
    loginButton.accessibilityLabel = "登录百度账号"
    loginButton.accessibilityHint = "登录后同步关注贴吧与签到状态"
    loginButton.addAction(UIAction { [weak self] _ in
      TiebaSceneHaptics.fire("press")
      self?.onLogin?()
    }, for: .touchUpInside)

    exploreButton.translatesAutoresizingMaskIntoConstraints = false
    exploreButton.accessibilityLabel = "先去逛逛"
    exploreButton.accessibilityHint = "前往动态页浏览推荐内容"
    exploreButton.addAction(UIAction { [weak self] _ in
      TiebaSceneHaptics.fire("press")
      self?.onExplore?()
    }, for: .touchUpInside)

    actions.translatesAutoresizingMaskIntoConstraints = false
    actions.axis = .vertical
    actions.alignment = .fill
    actions.spacing = TiebaDesignSystem.Space.s
    actions.addArrangedSubview(loginButton)
    actions.addArrangedSubview(exploreButton)

    content.addArrangedSubview(titleLabel)
    content.addArrangedSubview(detailLabel)
    content.addArrangedSubview(actions)
    content.setCustomSpacing(TiebaDesignSystem.Space.xs, after: titleLabel)
    content.setCustomSpacing(TiebaDesignSystem.Space.l, after: detailLabel)

    // 顶对齐、左右 16pt；容器高度至少铺满视口以便嵌入状态 cell 时保持可滚动。
    NSLayoutConstraint.activate([
      scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
      scrollView.topAnchor.constraint(equalTo: topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

      // 宿主状态 cell 已落在外层列表 16pt 页面边距（宽屏 700pt 居中列）内：
      // 这里不再叠加第二层横向内缩，保持全页统一左边线。
      content.leadingAnchor.constraint(
        equalTo: scrollView.contentLayoutGuide.leadingAnchor),
      content.trailingAnchor.constraint(
        equalTo: scrollView.contentLayoutGuide.trailingAnchor),
      content.topAnchor.constraint(
        equalTo: scrollView.contentLayoutGuide.topAnchor,
        constant: TiebaDesignSystem.Space.m),
      content.bottomAnchor.constraint(
        equalTo: scrollView.contentLayoutGuide.bottomAnchor,
        constant: -TiebaDesignSystem.Space.m),
      content.widthAnchor.constraint(
        equalTo: scrollView.frameLayoutGuide.widthAnchor),

      loginButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      exploreButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
  }

  private func applyTypography() {
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.heading, weight: .semibold)
    detailLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    configureButtons()
    setNeedsLayout()
    invalidateIntrinsicContentSize()
  }

  private func configureButtons() {
    let ax = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    var login = UIButton.Configuration.filled()
    login.title = "登录百度账号"
    login.titleLineBreakMode = .byTruncatingTail
    login.cornerStyle = .fixed
    login.background.cornerRadius = TiebaDesignSystem.Radius.media
    login.baseBackgroundColor = TiebaHomeAccessibleColor.brand
    login.baseForegroundColor = TiebaHomeAccessibleColor.onBrand
    login.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.ms,
      leading: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.ms,
      trailing: TiebaDesignSystem.Space.m)
    login.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.body, weight: .semibold)
      return outgoing
    }
    loginButton.configuration = login
    loginButton.titleLabel?.numberOfLines = ax ? 2 : 1
    loginButton.tintColor = TiebaHomeAccessibleColor.brand

    var explore = UIButton.Configuration.plain()
    explore.title = "先去逛逛"
    explore.titleLineBreakMode = .byTruncatingTail
    explore.cornerStyle = .fixed
    explore.background.cornerRadius = TiebaDesignSystem.Radius.media
    explore.baseForegroundColor = TiebaHomeAccessibleColor.brandForeground
    explore.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.ms,
      leading: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.ms,
      trailing: TiebaDesignSystem.Space.m)
    explore.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.body, weight: .medium)
      return outgoing
    }
    exploreButton.configuration = explore
    exploreButton.titleLabel?.numberOfLines = ax ? 2 : 1
    exploreButton.tintColor = TiebaHomeAccessibleColor.brandForeground
  }

  /// 嵌入列表状态 cell 时关掉内层滚动，避免与首页外层 collectionView 抢手势；
  /// 外层通过 fittingHeight 决定状态项高度来承载 AX 下的超长内容。
  func setEmbeddedInCell(_ embedded: Bool) {
    guard isEmbeddedInCell != embedded else { return }
    isEmbeddedInCell = embedded
    scrollView.isScrollEnabled = !embedded
    scrollView.alwaysBounceVertical = !embedded
    scrollView.showsVerticalScrollIndicator = !embedded
  }

  /// 当前宽度下内容所需的总高度（含上下各 16pt 内边距）。
  func fittingHeight(forWidth width: CGFloat) -> CGFloat {
    let size = content.systemLayoutSizeFitting(
      CGSize(width: max(width, 0), height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    )
    return ceil(size.height) + TiebaDesignSystem.Space.m * 2
  }

  /// 主题变化时重刷自绘色（动态语义色由 trait 驱动，这里同步重新应用一次）。
  func refreshTheme() {
    applyTypography()
    applyColors()
    configureButtons()
  }

  private func applyColors() {
    titleLabel.textColor = TiebaHomeAccessibleColor.primaryText
    detailLabel.textColor = TiebaHomeAccessibleColor.secondaryText
  }
}
