// 广场吧 / 搜索 / 签到排行的行单元与概览卡。
//
// 视觉口径：
//   · 连续行：整行铺主表面（surface.primary），底部 0.5pt 发丝线（alpha 0.10 / 0.14），
//     不做每行独立圆角卡片；头像 46pt 正圆；路径/名称 16 semibold；元信息 13 regular；
//     关注按钮为 6pt 圆角小型按钮（关注 = 品牌实心，已关注 = 中性浅底）。
//   · 签到排行：排名列固定宽度等宽数字，满三条时前三显示奖章；
//     签到值等宽；被关注吧整行浅品牌底（合成到主表面上）+ 小「我关注」标签。
//   · 搜索行：复用真实 ForumHit（无 forumId），点击进吧，不提供关注开关。
//   · 概览卡：16 圆角中性卡，三栏真实指标；AX 字号档自动改纵向排列，不截断不挤压。
import UIKit

@MainActor
protocol TiebaSquareCellTheming: AnyObject {
  func applySquareTheme()
}

/// 排行接口只有吧名。复用时释放旧绑定，迟到的头像不会覆盖新行。
@MainActor
private final class SquareAvatarBinding {
  let name: String
  let id: String

  init(_ avatar: TiebaForumAvatarView, name: String, id: String = "") {
    self.name = name
    self.id = id
    let initial = String(name.prefix(1))
    guard let key = TiebaForumAvatarCache.key(forumId: id, forumName: name) else {
      avatar.configure(url: "", initial: initial)
      return
    }
    let cache = TiebaForumAvatarCache.shared
    let url = cache.cached(key: key)
    avatar.configure(url: url, initial: initial)
    guard url.isEmpty, !name.isEmpty else { return }
    cache.ensure(entries: [(key: key, name: name)]) { [weak self, weak avatar] in
      guard self != nil else { return }
      avatar?.configure(url: cache.cached(key: key), initial: initial)
    }
  }
}

// MARK: - 广场吧列表行

final class TiebaSquareForumCell: UICollectionViewCell, TiebaSquareCellTheming {
  static let reuseIdentifier = "TiebaSquareForumCell"

  var onTap: (() -> Void)?
  var onFollow: (() -> Void)?
  private var avatarBinding: SquareAvatarBinding?

  private let rowControl = TiebaSquareControl(frame: .zero)
  private let avatar = TiebaForumAvatarView(size: TiebaSquareMetrics.rowAvatarSize)
  private let nameLabel: UILabel
  private let metaLabel: UILabel
  private let followButton = TiebaSquareFollowButton()
  private let hairline = UIView()
  private var normalLayoutConstraints: [NSLayoutConstraint] = []
  private var accessibilityLayoutConstraints: [NSLayoutConstraint] = []
  private var isAccessibilityLayout = false
  private var traitRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    nameLabel = TiebaSquareLabel.make(
      font: TiebaSquareMetrics.rowTitleFont,
      color: TiebaSquarePalette.primaryText,
      lines: 0
    )
    metaLabel = TiebaSquareLabel.make(
      font: TiebaSquareMetrics.rowMetaFont,
      color: TiebaSquarePalette.metaText,
      lines: 0
    )
    super.init(frame: frame)
    backgroundColor = TiebaSquarePalette.surface
    contentView.backgroundColor = TiebaSquarePalette.surface

    rowControl.translatesAutoresizingMaskIntoConstraints = false
    rowControl.accessibilityTraits = .button
    rowControl.addTarget(self, action: #selector(handleRowTap), for: .touchUpInside)
    contentView.addSubview(rowControl)

    avatar.translatesAutoresizingMaskIntoConstraints = false
    avatar.isUserInteractionEnabled = false
    rowControl.addSubview(avatar)

    let textStack = UIStackView(arrangedSubviews: [nameLabel, metaLabel])
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xs
    textStack.translatesAutoresizingMaskIntoConstraints = false
    rowControl.addSubview(textStack)

    hairline.translatesAutoresizingMaskIntoConstraints = false
    hairline.backgroundColor = TiebaSquarePalette.hairline
    hairline.isUserInteractionEnabled = false
    contentView.addSubview(hairline)

    followButton.addTarget(self, action: #selector(handleFollowTap), for: .touchUpInside)
    contentView.addSubview(followButton)
    contentView.accessibilityElements = [rowControl, followButton]

    NSLayoutConstraint.activate([
      rowControl.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      rowControl.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      rowControl.topAnchor.constraint(equalTo: contentView.topAnchor),
      rowControl.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      rowControl.heightAnchor.constraint(greaterThanOrEqualToConstant: 72),

      avatar.leadingAnchor.constraint(equalTo: rowControl.leadingAnchor, constant: TiebaSquareMetrics.pageMargin),
      avatar.centerYAnchor.constraint(equalTo: rowControl.centerYAnchor),
      avatar.topAnchor.constraint(greaterThanOrEqualTo: rowControl.topAnchor, constant: TiebaDesignSystem.Space.ms),
      avatar.bottomAnchor.constraint(lessThanOrEqualTo: rowControl.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),

      textStack.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.topAnchor.constraint(equalTo: rowControl.topAnchor, constant: TiebaDesignSystem.Space.ms),

      followButton.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.xs),
      followButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),

      hairline.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaSquareMetrics.pageMargin),
      hairline.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      hairline.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      hairline.heightAnchor.constraint(equalToConstant: TiebaSquareMetrics.hairline),
    ])
    let textTrailingFollow = textStack.trailingAnchor.constraint(
      equalTo: followButton.leadingAnchor, constant: -TiebaDesignSystem.Space.ms)
    let textBottom = textStack.bottomAnchor.constraint(
      equalTo: rowControl.bottomAnchor, constant: -TiebaDesignSystem.Space.ms)
    let followCenterY = followButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
    NSLayoutConstraint.activate([textTrailingFollow, textBottom, followCenterY])
    normalLayoutConstraints = [textTrailingFollow, textBottom, followCenterY]
    accessibilityLayoutConstraints = [
      textStack.trailingAnchor.constraint(
        equalTo: rowControl.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),
      followButton.topAnchor.constraint(
        equalTo: textStack.bottomAnchor, constant: TiebaDesignSystem.Space.ms),
      followButton.bottomAnchor.constraint(
        equalTo: rowControl.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
    ]
    traitRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (cell: TiebaSquareForumCell, _: UITraitCollection) in
      cell.updateLayoutForContentSize()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func prepareForReuse() {
    super.prepareForReuse()
    avatarBinding = nil
    avatar.cancelImageWork()
    onTap = nil
    onFollow = nil
  }

  private func updateLayoutForContentSize() {
    let accessibility = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    guard accessibility != isAccessibilityLayout else { return }
    isAccessibilityLayout = accessibility
    if accessibility {
      NSLayoutConstraint.deactivate(normalLayoutConstraints)
      NSLayoutConstraint.activate(accessibilityLayoutConstraints)
    } else {
      NSLayoutConstraint.deactivate(accessibilityLayoutConstraints)
      NSLayoutConstraint.activate(normalLayoutConstraints)
    }
  }

  func configure(forum: TiebaSquareAPI.SquareForum, followed: Bool, pending: Bool) {
    updateLayoutForContentSize()
    let members = TiebaSquareFormat.count(forum.memberCount)
    let threads = TiebaSquareFormat.count(forum.threadCount)
    let id = String(forum.forumId)
    if avatarBinding?.id != id || avatarBinding?.name != forum.name {
      avatarBinding = SquareAvatarBinding(avatar, name: forum.name, id: id)
    }
    nameLabel.text = forum.name
    metaLabel.text = "成员 \(members) · 帖子 \(threads)"
    followButton.setFollowed(followed, forumName: forum.name, pending: pending)
    rowControl.accessibilityLabel =
      "\(forum.name)，成员 \(members) 人，帖子 \(threads) 条"
    rowControl.accessibilityHint = "进入\(forum.name)吧"
    applySquareTheme()
  }

  func applySquareTheme() {
    backgroundColor = TiebaSquarePalette.surface
    contentView.backgroundColor = TiebaSquarePalette.surface
    nameLabel.textColor = TiebaSquarePalette.primaryText
    metaLabel.textColor = TiebaSquarePalette.metaText
    hairline.backgroundColor = TiebaSquarePalette.hairline
    followButton.applyTheme()
  }

  @objc private func handleRowTap() {
    onTap?()
  }

  @objc private func handleFollowTap() {
    onFollow?()
  }
}

// MARK: - 搜索结果行（无 forumId，仅进吧）

final class TiebaSquareSearchForumCell: UICollectionViewCell, TiebaSquareCellTheming {
  static let reuseIdentifier = "TiebaSquareSearchForumCell"

  var onTap: (() -> Void)?

  private let rowControl = TiebaSquareControl(frame: .zero)
  private let avatar = TiebaForumAvatarView(size: TiebaSquareMetrics.rowAvatarSize)
  private let nameLabel: UILabel
  private let metaLabel: UILabel
  private let chevronView = UIImageView()
  private let hairline = UIView()

  override init(frame: CGRect) {
    nameLabel = TiebaSquareLabel.make(
      font: TiebaSquareMetrics.rowTitleFont,
      color: TiebaSquarePalette.primaryText,
      lines: 0
    )
    metaLabel = TiebaSquareLabel.make(
      font: TiebaSquareMetrics.rowMetaFont,
      color: TiebaSquarePalette.metaText,
      lines: 0
    )
    super.init(frame: frame)
    backgroundColor = TiebaSquarePalette.surface
    contentView.backgroundColor = TiebaSquarePalette.surface

    rowControl.translatesAutoresizingMaskIntoConstraints = false
    rowControl.accessibilityTraits = .button
    rowControl.addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    contentView.addSubview(rowControl)

    avatar.translatesAutoresizingMaskIntoConstraints = false
    avatar.isUserInteractionEnabled = false
    rowControl.addSubview(avatar)

    let textStack = UIStackView(arrangedSubviews: [nameLabel, metaLabel])
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xs
    textStack.translatesAutoresizingMaskIntoConstraints = false
    rowControl.addSubview(textStack)

    chevronView.translatesAutoresizingMaskIntoConstraints = false
    chevronView.image = UIImage(
      systemName: "chevron.right",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
    )
    chevronView.contentMode = .scaleAspectFit
    chevronView.isAccessibilityElement = false
    rowControl.addSubview(chevronView)

    hairline.translatesAutoresizingMaskIntoConstraints = false
    hairline.backgroundColor = TiebaSquarePalette.hairline
    hairline.isUserInteractionEnabled = false
    contentView.addSubview(hairline)

    NSLayoutConstraint.activate([
      rowControl.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      rowControl.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      rowControl.topAnchor.constraint(equalTo: contentView.topAnchor),
      rowControl.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      rowControl.heightAnchor.constraint(greaterThanOrEqualToConstant: 72),

      avatar.leadingAnchor.constraint(equalTo: rowControl.leadingAnchor, constant: TiebaSquareMetrics.pageMargin),
      avatar.centerYAnchor.constraint(equalTo: rowControl.centerYAnchor),
      avatar.topAnchor.constraint(greaterThanOrEqualTo: rowControl.topAnchor, constant: TiebaDesignSystem.Space.ms),
      avatar.bottomAnchor.constraint(lessThanOrEqualTo: rowControl.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),

      textStack.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.trailingAnchor.constraint(equalTo: chevronView.leadingAnchor, constant: -TiebaDesignSystem.Space.s),
      textStack.topAnchor.constraint(equalTo: rowControl.topAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.bottomAnchor.constraint(equalTo: rowControl.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),

      chevronView.trailingAnchor.constraint(equalTo: rowControl.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),
      chevronView.centerYAnchor.constraint(equalTo: rowControl.centerYAnchor),
      chevronView.widthAnchor.constraint(equalToConstant: 12),
      chevronView.heightAnchor.constraint(equalToConstant: 18),

      hairline.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaSquareMetrics.pageMargin),
      hairline.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      hairline.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      hairline.heightAnchor.constraint(equalToConstant: TiebaSquareMetrics.hairline),
    ])
    applySquareTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func prepareForReuse() {
    super.prepareForReuse()
    avatar.cancelImageWork()
    onTap = nil
  }

  func configure(hit: TiebaSearchAPI.ForumHit) {
    let title = hit.row.title.isEmpty ? hit.name : hit.row.title
    let subtitle = hit.row.subtitle
    let initial = hit.row.avatarInitial.isEmpty ? String(hit.name.prefix(1)) : hit.row.avatarInitial
    avatar.configure(url: hit.row.avatar, initial: initial)
    nameLabel.text = title
    metaLabel.text = subtitle
    metaLabel.isHidden = subtitle.isEmpty
    rowControl.accessibilityLabel = subtitle.isEmpty ? title : "\(title)，\(subtitle)"
    rowControl.accessibilityHint = "进入\(hit.name)吧"
    applySquareTheme()
  }

  func applySquareTheme() {
    backgroundColor = TiebaSquarePalette.surface
    contentView.backgroundColor = TiebaSquarePalette.surface
    nameLabel.textColor = TiebaSquarePalette.primaryText
    metaLabel.textColor = TiebaSquarePalette.metaText
    chevronView.tintColor = TiebaSquarePalette.metaText
    hairline.backgroundColor = TiebaSquarePalette.hairline
  }

  @objc private func handleTap() {
    onTap?()
  }
}

// MARK: - 签到排行行

final class TiebaSignRankCell: UICollectionViewCell, TiebaSquareCellTheming {
  static let reuseIdentifier = "TiebaSignRankCell"

  var onTap: (() -> Void)?

  private let rowControl = TiebaSquareControl(frame: .zero)
  private let rankLabel = UILabel()
  private var avatarBinding: SquareAvatarBinding?
  private let avatar = TiebaForumAvatarView(size: TiebaSquareMetrics.rowAvatarSize)
  private let nameLabel: UILabel
  private let metaLabel: UILabel
  private let followTagLabel = UILabel()
  private let signValueLabel = UILabel()
  private let signUnitLabel = UILabel()
  private let hairline = UIView()
  private var rankWidthConstraint: NSLayoutConstraint?
  private var normalLayoutConstraints: [NSLayoutConstraint] = []
  private var accessibilityLayoutConstraints: [NSLayoutConstraint] = []
  private var isAccessibilityLayout = false
  private var traitRegistration: UITraitChangeRegistration?
  private var isFollowedRow = false
  private var medalColor: UIColor?

  override init(frame: CGRect) {
    nameLabel = TiebaSquareLabel.make(
      font: TiebaSquareMetrics.rowTitleFont,
      color: TiebaSquarePalette.primaryText,
      lines: 0
    )
    metaLabel = TiebaSquareLabel.make(
      font: TiebaSquareMetrics.rowMetaFont,
      color: TiebaSquarePalette.metaText,
      lines: 0
    )
    super.init(frame: frame)
    backgroundColor = TiebaSquarePalette.surface
    contentView.backgroundColor = TiebaSquarePalette.surface

    rowControl.translatesAutoresizingMaskIntoConstraints = false
    rowControl.accessibilityTraits = .button
    rowControl.addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    contentView.addSubview(rowControl)

    rankLabel.translatesAutoresizingMaskIntoConstraints = false
    rankLabel.adjustsFontForContentSizeCategory = true
    rankLabel.textAlignment = .center
    rankLabel.layer.cornerRadius = TiebaDesignSystem.Radius.icon
    rankLabel.layer.cornerCurve = .continuous
    rankLabel.clipsToBounds = true
    rankLabel.setContentHuggingPriority(.required, for: .horizontal)
    rankLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    rowControl.addSubview(rankLabel)
    avatar.translatesAutoresizingMaskIntoConstraints = false
    avatar.isUserInteractionEnabled = false
    rowControl.addSubview(avatar)

    followTagLabel.text = "我关注"
    followTagLabel.adjustsFontForContentSizeCategory = true
    followTagLabel.font = TiebaSquareMetrics.badgeFont
    followTagLabel.textColor = TiebaSquarePalette.brandText
    followTagLabel.isAccessibilityElement = false
    followTagLabel.setContentHuggingPriority(.required, for: .horizontal)
    followTagLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    let nameRow = UIStackView(arrangedSubviews: [nameLabel, followTagLabel])
    nameRow.axis = .horizontal
    nameRow.alignment = .firstBaseline
    nameRow.spacing = TiebaDesignSystem.Space.s

    let textStack = UIStackView(arrangedSubviews: [nameRow, metaLabel])
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xs
    textStack.translatesAutoresizingMaskIntoConstraints = false
    rowControl.addSubview(textStack)

    signValueLabel.adjustsFontForContentSizeCategory = true
    signValueLabel.textAlignment = .right
    signValueLabel.numberOfLines = 1
    signValueLabel.setContentHuggingPriority(.required, for: .horizontal)
    signValueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    signUnitLabel.text = "签到"
    signUnitLabel.font = TiebaSquareMetrics.badgeFont
    signUnitLabel.adjustsFontForContentSizeCategory = true
    signUnitLabel.textColor = TiebaSquarePalette.metaText
    signUnitLabel.textAlignment = .right
    signUnitLabel.isAccessibilityElement = false
    let rightStack = UIStackView(arrangedSubviews: [signValueLabel, signUnitLabel])
    rightStack.axis = .vertical
    rightStack.alignment = .trailing
    rightStack.spacing = TiebaDesignSystem.Space.xxs
    rightStack.translatesAutoresizingMaskIntoConstraints = false
    rightStack.setContentHuggingPriority(.required, for: .horizontal)
    rightStack.setContentCompressionResistancePriority(.required, for: .horizontal)
    rowControl.addSubview(rightStack)

    hairline.translatesAutoresizingMaskIntoConstraints = false
    hairline.backgroundColor = TiebaSquarePalette.hairline
    hairline.isUserInteractionEnabled = false
    contentView.addSubview(hairline)

    let rankWidth = rankLabel.widthAnchor.constraint(equalToConstant: TiebaSquareMetrics.rankColumnWidth())
    rankWidthConstraint = rankWidth
    NSLayoutConstraint.activate([
      rowControl.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      rowControl.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      rowControl.topAnchor.constraint(equalTo: contentView.topAnchor),
      rowControl.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      rowControl.heightAnchor.constraint(greaterThanOrEqualToConstant: 72),

      rankWidth,
      rankLabel.leadingAnchor.constraint(equalTo: rowControl.leadingAnchor, constant: TiebaSquareMetrics.pageMargin),
      rankLabel.centerYAnchor.constraint(equalTo: rowControl.centerYAnchor),
      rankLabel.topAnchor.constraint(greaterThanOrEqualTo: rowControl.topAnchor, constant: TiebaDesignSystem.Space.ms),
      rankLabel.bottomAnchor.constraint(lessThanOrEqualTo: rowControl.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),

      avatar.leadingAnchor.constraint(equalTo: rankLabel.trailingAnchor, constant: TiebaDesignSystem.Space.s),
      avatar.centerYAnchor.constraint(equalTo: rowControl.centerYAnchor),
      avatar.topAnchor.constraint(greaterThanOrEqualTo: rowControl.topAnchor, constant: TiebaDesignSystem.Space.ms),
      avatar.bottomAnchor.constraint(lessThanOrEqualTo: rowControl.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),

      textStack.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.topAnchor.constraint(equalTo: rowControl.topAnchor, constant: TiebaDesignSystem.Space.ms),

      rightStack.trailingAnchor.constraint(equalTo: rowControl.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),
      rightStack.topAnchor.constraint(greaterThanOrEqualTo: rowControl.topAnchor, constant: TiebaDesignSystem.Space.ms),
      rightStack.bottomAnchor.constraint(lessThanOrEqualTo: rowControl.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),

      hairline.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaSquareMetrics.pageMargin),
      hairline.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      hairline.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      hairline.heightAnchor.constraint(equalToConstant: TiebaSquareMetrics.hairline),
    ])
    let textTrailingRight = textStack.trailingAnchor.constraint(
      equalTo: rightStack.leadingAnchor, constant: -TiebaDesignSystem.Space.s)
    let textBottomRow = textStack.bottomAnchor.constraint(
      equalTo: rowControl.bottomAnchor, constant: -TiebaDesignSystem.Space.ms)
    let rightCenterY = rightStack.centerYAnchor.constraint(equalTo: rowControl.centerYAnchor)
    NSLayoutConstraint.activate([textTrailingRight, textBottomRow, rightCenterY])
    normalLayoutConstraints = [textTrailingRight, textBottomRow, rightCenterY]
    accessibilityLayoutConstraints = [
      textStack.trailingAnchor.constraint(
        equalTo: rowControl.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),
      rightStack.topAnchor.constraint(
        equalTo: textStack.bottomAnchor, constant: TiebaDesignSystem.Space.s),
      rightStack.bottomAnchor.constraint(
        equalTo: rowControl.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
    ]
    traitRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (cell: TiebaSignRankCell, _: UITraitCollection) in
      cell.updateLayoutForContentSize()
    }
    applySquareTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func prepareForReuse() {
    super.prepareForReuse()
    avatarBinding = nil
    avatar.cancelImageWork()
    onTap = nil
  }

  func configure(forum: TiebaSquareAPI.RankForum, followed: Bool, showsMedals: Bool, avatarURL: String? = nil) {
    updateLayoutForContentSize()
    isFollowedRow = followed
    switch showsMedals ? forum.rank : 0 {
    case 1: medalColor = .systemYellow
    case 2: medalColor = .systemGray
    case 3: medalColor = .systemBrown
    default: medalColor = nil
    }
    let rankText = String(format: "%02d", forum.rank)
    let signText = TiebaSquareFormat.count(forum.signCount)
    let memberText = TiebaSquareFormat.count(forum.memberCount)
    let rateText = forum.signRate.map { TiebaSquareFormat.percent($0) } ?? "—"

    rankLabel.font = TiebaSquareMetrics.rankFont(topThree: medalColor != nil)
    rankLabel.text = rankText
    rankLabel.backgroundColor = medalColor?.withAlphaComponent(0.22)
    rankWidthConstraint?.constant = max(TiebaSquareMetrics.rankColumnWidth(), ceil(rankLabel.intrinsicContentSize.width))
    if let avatarURL, !avatarURL.isEmpty {
      avatarBinding = nil
      avatar.configure(url: avatarURL, initial: String(forum.name.prefix(1)))
    } else if avatarBinding?.name != forum.name {
      avatarBinding = SquareAvatarBinding(avatar, name: forum.name)
    }
    nameLabel.text = forum.name
    metaLabel.text = "会员 \(memberText)" + (forum.signRate == nil ? "" : " · 签到率 \(rateText)")
    followTagLabel.isHidden = !followed
    signValueLabel.font = TiebaSquareMetrics.signCountFont()
    signValueLabel.text = signText
    rowControl.accessibilityLabel = "第 \(forum.rank) 名，\(forum.name)\(followed ? "，我关注" : "")，签到 \(signText) 人，会员 \(memberText) 人\(rateText == "—" ? "" : "，签到率 \(rateText)")"
    rowControl.accessibilityHint = "进入\(forum.name)吧"
    applySquareTheme()
  }

  private func updateLayoutForContentSize() {
    let accessibility = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    guard accessibility != isAccessibilityLayout else { return }
    isAccessibilityLayout = accessibility
    if accessibility {
      NSLayoutConstraint.deactivate(normalLayoutConstraints)
      NSLayoutConstraint.activate(accessibilityLayoutConstraints)
    } else {
      NSLayoutConstraint.deactivate(accessibilityLayoutConstraints)
      NSLayoutConstraint.activate(normalLayoutConstraints)
    }
  }

  func applySquareTheme() {
    let background = isFollowedRow
      ? TiebaSquarePalette.selectedRowBackground
      : TiebaSquarePalette.surface
    backgroundColor = background
    contentView.backgroundColor = background
    rankLabel.textColor = medalColor == nil ? TiebaSquarePalette.metaText : TiebaSquarePalette.primaryText
    nameLabel.textColor = TiebaSquarePalette.primaryText
    metaLabel.textColor = TiebaSquarePalette.metaText
    followTagLabel.textColor = TiebaSquarePalette.brandText
    signValueLabel.textColor = TiebaSquarePalette.primaryText
    signUnitLabel.textColor = TiebaSquarePalette.metaText
    hairline.backgroundColor = TiebaSquarePalette.hairline
  }

  @objc private func handleTap() {
    onTap?()
  }
}

// MARK: - 签到排行概览卡

struct TiebaSignRankOverview: Equatable {
  struct Metric: Equatable {
    let title: String
    let value: String
    let caption: String
  }

  let metrics: [Metric]

  var accessibilityText: String {
    metrics.map { "\($0.title) \($0.value)，\($0.caption)" }.joined(separator: "；")
  }
}

final class TiebaSignRankOverviewCell: UICollectionViewCell, TiebaSquareCellTheming {
  static let reuseIdentifier = "TiebaSignRankOverviewCell"

  private let card = TiebaSquareCardView()
  private let metricsStack = UIStackView()
  private var columns: [TiebaSignRankMetricColumn] = []
  private var traitRegistration: UITraitChangeRegistration?
  private var isVerticalLayout = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    contentView.backgroundColor = .clear

    card.translatesAutoresizingMaskIntoConstraints = false
    card.isAccessibilityElement = true
    card.accessibilityTraits = .staticText
    contentView.addSubview(card)

    metricsStack.axis = .horizontal
    metricsStack.alignment = .top
    metricsStack.distribution = .fillEqually
    metricsStack.spacing = TiebaDesignSystem.Space.ms
    metricsStack.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(metricsStack)
    for _ in 0..<3 {
      let column = TiebaSignRankMetricColumn()
      columns.append(column)
      metricsStack.addArrangedSubview(column)
    }

    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaSquareMetrics.pageMargin),
      card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),
      card.topAnchor.constraint(equalTo: contentView.topAnchor),
      card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),

      metricsStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TiebaSquareMetrics.pageMargin),
      metricsStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TiebaSquareMetrics.pageMargin),
      metricsStack.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaSquareMetrics.pageMargin),
      metricsStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TiebaSquareMetrics.pageMargin),
    ])
    traitRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (cell: TiebaSignRankOverviewCell, _: UITraitCollection) in
      cell.updateLayoutForContentSize()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(overview: TiebaSignRankOverview) {
    for (index, column) in columns.enumerated() {
      if overview.metrics.indices.contains(index) {
        column.configure(metric: overview.metrics[index])
        column.isHidden = false
      } else {
        column.isHidden = true
      }
    }
    card.accessibilityLabel = overview.accessibilityText
    updateLayoutForContentSize()
    applySquareTheme()
  }

  private func updateLayoutForContentSize() {
    let vertical = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    guard vertical != isVerticalLayout else { return }
    isVerticalLayout = vertical
    if vertical {
      metricsStack.axis = .vertical
      metricsStack.alignment = .fill
      metricsStack.distribution = .fill
      metricsStack.spacing = TiebaDesignSystem.Space.ms
    } else {
      metricsStack.axis = .horizontal
      metricsStack.alignment = .top
      metricsStack.distribution = .fillEqually
      metricsStack.spacing = TiebaDesignSystem.Space.ms
    }
    setNeedsLayout()
  }

  func applySquareTheme() {
    card.applyTheme()
    for column in columns {
      column.applySquareTheme()
    }
  }
}

private final class TiebaSignRankMetricColumn: UIView {
  private let titleLabel = UILabel()
  private let valueLabel = UILabel()
  private let captionLabel = UILabel()
  private let stack = UIStackView()

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.isAccessibilityElement = false
    valueLabel.adjustsFontForContentSizeCategory = true
    valueLabel.numberOfLines = 0
    valueLabel.lineBreakMode = .byWordWrapping
    valueLabel.isAccessibilityElement = false
    captionLabel.adjustsFontForContentSizeCategory = true
    captionLabel.numberOfLines = 0
    captionLabel.lineBreakMode = .byWordWrapping
    captionLabel.isAccessibilityElement = false
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = TiebaDesignSystem.Space.xs
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(titleLabel)
    stack.addArrangedSubview(valueLabel)
    stack.addArrangedSubview(captionLabel)
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    applySquareTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(metric: TiebaSignRankOverview.Metric) {
    titleLabel.font = TiebaSquareMetrics.overviewTitleFont
    valueLabel.font = TiebaSquareMetrics.overviewValueFont
    captionLabel.font = TiebaSquareMetrics.overviewCaptionFont
    titleLabel.text = metric.title
    valueLabel.text = metric.value
    captionLabel.text = metric.caption
    applySquareTheme()
  }

  func applySquareTheme() {
    titleLabel.textColor = TiebaSquarePalette.metaText
    valueLabel.textColor = TiebaSquarePalette.primaryText
    captionLabel.textColor = TiebaSquarePalette.metaText
  }
}
