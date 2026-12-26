// 广场首页（内容导航）：浅标题 + 一张主卡（签到排行）+ 轻量「吧列表」入口。
//
// 只呈现现有真实能力：
//   · 主卡 → 签到排行（TiebaSignRankViewController）
//   · 吧列表 → 广场吧 / 找吧（TiebaSquareForumListViewController）
// 不伪造「热门吧 / 推荐吧」等不存在的数据源或 tab；无第二套玻璃/重阴影。
import UIKit

final class TiebaSquareHomeView: UIView {
  var onOpenRank: (() -> Void)?
  var onOpenForums: (() -> Void)?

  private let scrollView = UIScrollView()
  private let contentStack = UIStackView()
  private let topSpacer = UIView()
  private var topSpacerHeight: NSLayoutConstraint?
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let rankCard = TiebaSquareHomeRankCard(frame: .zero)
  private let sectionLabel = UILabel()
  private let forumsRow = TiebaSquareHomeForumsRow(frame: .zero)
  private var lastBottomInset: CGFloat = -1
  private var traitRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear
    setup()
    refreshFonts()
    applyTheme()
    traitRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (view: TiebaSquareHomeView, _: UITraitCollection) in
      view.refreshFonts()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func setup() {
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.backgroundColor = .clear
    scrollView.contentInsetAdjustmentBehavior = .never
    scrollView.alwaysBounceVertical = true
    scrollView.showsVerticalScrollIndicator = true
    scrollView.scrollsToTop = false
    addSubview(scrollView)

    contentStack.axis = .vertical
    contentStack.alignment = .fill
    contentStack.spacing = 0
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    scrollView.addSubview(contentStack)

    topSpacer.translatesAutoresizingMaskIntoConstraints = false
    topSpacer.isUserInteractionEnabled = false
    let spacerHeight = topSpacer.heightAnchor.constraint(equalToConstant: 0)
    topSpacerHeight = spacerHeight

    for label in [titleLabel, subtitleLabel, sectionLabel] {
      label.translatesAutoresizingMaskIntoConstraints = false
    }
    titleLabel.text = "广场"
    titleLabel.numberOfLines = 0
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.accessibilityTraits = .header
    subtitleLabel.text = "找吧 · 签到排行"
    subtitleLabel.numberOfLines = 0
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = TiebaSquarePalette.metaText
    sectionLabel.text = "找吧"
    sectionLabel.numberOfLines = 0
    sectionLabel.adjustsFontForContentSizeCategory = true
    sectionLabel.textColor = TiebaSquarePalette.primaryText
    sectionLabel.accessibilityTraits = .header

    rankCard.addTarget(self, action: #selector(handleRankTap), for: .touchUpInside)
    forumsRow.addTarget(self, action: #selector(handleForumsTap), for: .touchUpInside)
    for view in [topSpacer, titleLabel, subtitleLabel, rankCard, sectionLabel, forumsRow] as [UIView] {
      contentStack.addArrangedSubview(view)
    }
    contentStack.setCustomSpacing(TiebaDesignSystem.Space.xs, after: titleLabel)
    contentStack.setCustomSpacing(TiebaDesignSystem.Space.m, after: subtitleLabel)
    contentStack.setCustomSpacing(TiebaDesignSystem.Space.l, after: rankCard)
    contentStack.setCustomSpacing(TiebaDesignSystem.Space.s, after: sectionLabel)

    let widthFill = contentStack.widthAnchor.constraint(
      equalTo: scrollView.frameLayoutGuide.widthAnchor,
      constant: -TiebaSquareMetrics.pageMargin * 2
    )
    widthFill.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
      scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
      scrollView.topAnchor.constraint(equalTo: topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
      scrollView.contentLayoutGuide.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),

      contentStack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
      contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth),
      widthFill,
      contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
      contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
      spacerHeight,
    ])
  }

  /// 顶部让位（状态栏 + Explore 顶栏 + 呼吸间距），由容器按 chromeTopInset 下发。
  func setTopInset(_ inset: CGFloat) {
    let clamped = max(inset, 0)
    guard let topSpacerHeight, abs(topSpacerHeight.constant - clamped) > 0.5 else { return }
    topSpacerHeight.constant = clamped
    scrollView.verticalScrollIndicatorInsets.top = max(clamped, 0)
  }

  private func applyBottomInset() {
    let bottom = safeAreaInsets.bottom + TiebaDesignSystem.Space.l
    guard abs(bottom - lastBottomInset) > 0.5 else { return }
    lastBottomInset = bottom
    scrollView.contentInset.bottom = bottom
    let top = topSpacerHeight?.constant ?? 0
    scrollView.verticalScrollIndicatorInsets = UIEdgeInsets(
      top: top, left: 0, bottom: bottom, right: 0)
  }

  override func safeAreaInsetsDidChange() {
    super.safeAreaInsetsDidChange()
    applyBottomInset()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    applyBottomInset()
  }

  func refreshFonts() {
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.heading, weight: .semibold)
    subtitleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    sectionLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .semibold)
    titleLabel.textColor = TiebaSquarePalette.primaryText
    subtitleLabel.textColor = TiebaSquarePalette.metaText
    sectionLabel.textColor = TiebaSquarePalette.primaryText
    rankCard.refreshFonts()
    forumsRow.refreshFonts()
  }

  func applyTheme() {
    titleLabel.textColor = TiebaSquarePalette.primaryText
    subtitleLabel.textColor = TiebaSquarePalette.metaText
    sectionLabel.textColor = TiebaSquarePalette.primaryText
    rankCard.applyTheme()
    forumsRow.applyTheme()
  }

  @objc private func handleRankTap() {
    onOpenRank?()
  }

  @objc private func handleForumsTap() {
    onOpenForums?()
  }
}

// MARK: - 主卡：签到排行

private final class TiebaSquareHomeRankCard: TiebaSquareControl {
  private let cardBackground = TiebaSquareCardView()
  private let iconBox = UIView()
  private let iconView = UIImageView()
  private let textStack = UIStackView()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let chevronView = UIImageView()

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    highlightAlpha = 0.68
    accessibilityLabel = "签到排行，查看各目录贴吧签到排行"
    accessibilityHint = "进入签到排行"

    cardBackground.translatesAutoresizingMaskIntoConstraints = false
    cardBackground.isUserInteractionEnabled = false
    addSubview(cardBackground)

    iconBox.translatesAutoresizingMaskIntoConstraints = false
    iconBox.layer.cornerRadius = TiebaDesignSystem.Radius.media
    iconBox.layer.cornerCurve = .continuous
    iconBox.isUserInteractionEnabled = false

    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.image = UIImage(
      systemName: "trophy",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)
    )
    iconView.contentMode = .scaleAspectFit
    iconView.isAccessibilityElement = false

    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.text = "签到排行"
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.isAccessibilityElement = false
    subtitleLabel.text = "各目录贴吧的签到排行，按今日 / 昨日 / 本周 / 本月查看"
    subtitleLabel.numberOfLines = 0
    subtitleLabel.lineBreakMode = .byWordWrapping
    subtitleLabel.isAccessibilityElement = false
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xs
    textStack.translatesAutoresizingMaskIntoConstraints = false
    textStack.addArrangedSubview(titleLabel)
    textStack.addArrangedSubview(subtitleLabel)

    chevronView.translatesAutoresizingMaskIntoConstraints = false
    chevronView.image = UIImage(
      systemName: "chevron.right",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
    )
    chevronView.contentMode = .scaleAspectFit
    chevronView.setContentHuggingPriority(.required, for: .horizontal)
    chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)
    chevronView.isAccessibilityElement = false

    iconBox.addSubview(iconView)
    for subview in [iconBox, textStack, chevronView] as [UIView] {
      addSubview(subview)
    }
    NSLayoutConstraint.activate([
      cardBackground.leadingAnchor.constraint(equalTo: leadingAnchor),
      cardBackground.trailingAnchor.constraint(equalTo: trailingAnchor),
      cardBackground.topAnchor.constraint(equalTo: topAnchor),
      cardBackground.bottomAnchor.constraint(equalTo: bottomAnchor),

      iconBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaSquareMetrics.pageMargin),
      iconBox.centerYAnchor.constraint(equalTo: centerYAnchor),
      iconBox.widthAnchor.constraint(equalToConstant: 44),
      iconBox.heightAnchor.constraint(equalToConstant: 44),
      iconBox.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: TiebaDesignSystem.Space.m),
      iconBox.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -TiebaDesignSystem.Space.m),

      iconView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
      iconView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
      iconView.widthAnchor.constraint(equalToConstant: 22),
      iconView.heightAnchor.constraint(equalToConstant: 22),

      textStack.leadingAnchor.constraint(equalTo: iconBox.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.trailingAnchor.constraint(equalTo: chevronView.leadingAnchor, constant: -TiebaDesignSystem.Space.s),
      textStack.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.m),
      textStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.m),

      chevronView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      chevronView.centerYAnchor.constraint(equalTo: centerYAnchor),
      chevronView.widthAnchor.constraint(equalToConstant: 14),
      chevronView.heightAnchor.constraint(equalToConstant: 18),
    ])
    refreshFonts()
    applyTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func refreshFonts() {
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold)
    subtitleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    applyTheme()
  }

  func applyTheme() {
    cardBackground.applyTheme()
    iconBox.backgroundColor = TiebaSquarePalette.brandSoftFill
    iconView.tintColor = TiebaSquarePalette.brandText
    titleLabel.textColor = TiebaSquarePalette.primaryText
    subtitleLabel.textColor = TiebaSquarePalette.metaText
    chevronView.tintColor = TiebaSquarePalette.metaText
  }
}

// MARK: - 轻量列表入口：广场吧 / 吧列表

private final class TiebaSquareHomeForumsRow: TiebaSquareControl {
  private let topHairline = UIView()
  private let bottomHairline = UIView()
  private let iconBox = UIView()
  private let iconView = UIImageView()
  private let textStack = UIStackView()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let chevronView = UIImageView()

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    highlightAlpha = 0.68
    accessibilityLabel = "广场吧，按分类找吧，关注感兴趣的吧"
    accessibilityHint = "进入广场吧列表"

    for hairline in [topHairline, bottomHairline] as [UIView] {
      hairline.translatesAutoresizingMaskIntoConstraints = false
      hairline.backgroundColor = TiebaSquarePalette.hairline
      hairline.isUserInteractionEnabled = false
      addSubview(hairline)
    }

    iconBox.translatesAutoresizingMaskIntoConstraints = false
    iconBox.layer.cornerRadius = TiebaDesignSystem.Radius.media
    iconBox.layer.cornerCurve = .continuous
    iconBox.backgroundColor = .tertiarySystemFill
    iconBox.isUserInteractionEnabled = false

    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.image = UIImage(
      systemName: "square.grid.2x2",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
    )
    iconView.tintColor = TiebaSquarePalette.metaText
    iconView.contentMode = .scaleAspectFit
    iconView.isAccessibilityElement = false

    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.text = "广场吧"
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.isAccessibilityElement = false
    subtitleLabel.text = "按分类找吧，关注感兴趣的吧"
    subtitleLabel.numberOfLines = 0
    subtitleLabel.lineBreakMode = .byWordWrapping
    subtitleLabel.isAccessibilityElement = false
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xs
    textStack.translatesAutoresizingMaskIntoConstraints = false
    textStack.addArrangedSubview(titleLabel)
    textStack.addArrangedSubview(subtitleLabel)

    chevronView.translatesAutoresizingMaskIntoConstraints = false
    chevronView.image = UIImage(
      systemName: "chevron.right",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
    )
    chevronView.tintColor = TiebaSquarePalette.metaText
    chevronView.contentMode = .scaleAspectFit
    chevronView.setContentHuggingPriority(.required, for: .horizontal)
    chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)
    chevronView.isAccessibilityElement = false

    iconBox.addSubview(iconView)
    for subview in [iconBox, textStack, chevronView] as [UIView] {
      addSubview(subview)
    }
    NSLayoutConstraint.activate([
      topHairline.leadingAnchor.constraint(equalTo: leadingAnchor),
      topHairline.trailingAnchor.constraint(equalTo: trailingAnchor),
      topHairline.topAnchor.constraint(equalTo: topAnchor),
      topHairline.heightAnchor.constraint(equalToConstant: TiebaSquareMetrics.hairline),

      bottomHairline.leadingAnchor.constraint(equalTo: leadingAnchor),
      bottomHairline.trailingAnchor.constraint(equalTo: trailingAnchor),
      bottomHairline.bottomAnchor.constraint(equalTo: bottomAnchor),
      bottomHairline.heightAnchor.constraint(equalToConstant: TiebaSquareMetrics.hairline),

      iconBox.leadingAnchor.constraint(equalTo: leadingAnchor),
      iconBox.centerYAnchor.constraint(equalTo: centerYAnchor),
      iconBox.widthAnchor.constraint(equalToConstant: 40),
      iconBox.heightAnchor.constraint(equalToConstant: 40),
      iconBox.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      iconBox.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -TiebaDesignSystem.Space.ms),

      iconView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
      iconView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
      iconView.widthAnchor.constraint(equalToConstant: 20),
      iconView.heightAnchor.constraint(equalToConstant: 20),

      textStack.leadingAnchor.constraint(equalTo: iconBox.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.trailingAnchor.constraint(equalTo: chevronView.leadingAnchor, constant: -TiebaDesignSystem.Space.s),
      textStack.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.ms),

      chevronView.trailingAnchor.constraint(equalTo: trailingAnchor),
      chevronView.centerYAnchor.constraint(equalTo: centerYAnchor),
      chevronView.widthAnchor.constraint(equalToConstant: 14),
      chevronView.heightAnchor.constraint(equalToConstant: 18),
    ])
    refreshFonts()
    applyTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func refreshFonts() {
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .semibold)
    subtitleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    applyTheme()
  }

  func applyTheme() {
    titleLabel.textColor = TiebaSquarePalette.primaryText
    subtitleLabel.textColor = TiebaSquarePalette.metaText
    iconView.tintColor = TiebaSquarePalette.metaText
    chevronView.tintColor = TiebaSquarePalette.metaText
    topHairline.backgroundColor = TiebaSquarePalette.hairline
    bottomHairline.backgroundColor = TiebaSquarePalette.hairline
  }
}
