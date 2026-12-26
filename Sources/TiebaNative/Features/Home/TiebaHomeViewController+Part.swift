// TiebaHomeViewController 的第二片（重构版）：单元格 / 独立骨架 / 列表代理。
// 连续关注吧行、我的关注上下文区、最近访问快捷栏、列表标题行与状态列表项。
import UIKit

extension TiebaHomeViewController {
  func saveSortMode() {
    let key = Self.sortKey
    let value = sortMode.rawValue
    let previous = sortSaveTask
    sortSaveTask = Task.detached(priority: .utility) {
      if let previous { await previous.value }
      try? TiebaKvStore.shared.set(key: key, value: value)
    }
  }
}

// MARK: - 列表代理

extension TiebaHomeViewController: UICollectionViewDelegate {
  func scrollViewWillEndDragging(
    _ scrollView: UIScrollView,
    withVelocity velocity: CGPoint,
    targetContentOffset: UnsafeMutablePointer<CGPoint>
  ) {
    let top = -scrollView.adjustedContentInset.top
    let bottom = max(
      top,
      scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height
    )
    if targetContentOffset.pointee.y > top, targetContentOffset.pointee.y - top < 34 {
      targetContentOffset.pointee.y = top
    } else if bottom - targetContentOffset.pointee.y < 22, targetContentOffset.pointee.y < bottom {
      targetContentOffset.pointee.y = bottom
    }
  }

  func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    collectionView.deselectItem(at: indexPath, animated: false)
    guard let itemID = dataSource?.itemIdentifier(for: indexPath),
      let forum = displayedForumsByID[itemID]
    else { return }
    TiebaSceneHaptics.fire("press")
    openForum(forum.forumName)
  }
}

extension TiebaHomeViewController: UICollectionViewDelegateFlowLayout {
  func collectionView(
    _ collectionView: UICollectionView,
    layout collectionViewLayout: UICollectionViewLayout,
    sizeForItemAt indexPath: IndexPath
  ) -> CGSize {
    let width = max(
      collectionView.bounds.width - layout.sectionInset.left - layout.sectionInset.right, 0)
    guard let itemID = dataSource?.itemIdentifier(for: indexPath) else {
      return CGSize(width: width, height: 44)
    }
    let height: CGFloat
    if itemID == Self.stateItemID {
      if isShowingSkeleton {
        let available = collectionView.bounds.height - collectionView.adjustedContentInset.top
          - collectionView.adjustedContentInset.bottom - layout.sectionInset.top
          - layout.sectionInset.bottom
        height = max(available, 320)
      } else if !isLoggedIn {
        height = welcomeView.fittingHeight(forWidth: width)
      } else {
        height = TiebaHomeStateCell.height
      }
    } else if itemID == Self.contextItemID {
      height = TiebaHomeContextCell.height(traits: traitCollection)
    } else if itemID == Self.recentItemID {
      height = TiebaHomeRecentCell.height(expanded: historyExpanded)
    } else if itemID == Self.listTitleItemID {
      height = TiebaHomeListTitleCell.height
    } else {
      height = TiebaHomeForumCell.height(traits: traitCollection)
    }
    return CGSize(width: width.rounded(.down), height: ceil(height))
  }
}

// MARK: - 几何

enum TiebaHomeRowMetrics {
  static var rowTitleFont: UIFont {
    TiebaSimpleText.font(size: TiebaDesignSystem.Typography.title, weight: .semibold)
  }
  static var rowNameFont: UIFont {
    TiebaSimpleText.font(size: TiebaDesignSystem.Typography.title, weight: .semibold)
  }
  static var rowMetaFont: UIFont {
    TiebaHomeAccessibleColor.tabular(
      TiebaDesignSystem.Typography.footnote, .regular, .footnote)
  }
  static var actionFont: UIFont {
    TiebaSimpleText.font(size: TiebaDesignSystem.Typography.action, weight: .medium)
  }
  static var buttonFont: UIFont {
    TiebaSimpleText.font(size: TiebaDesignSystem.Typography.action, weight: .semibold)
  }
  static var chipFont: UIFont {
    TiebaSimpleText.font(size: TiebaDesignSystem.Typography.action, weight: .medium)
  }

  static func isAccessibility(_ traits: UITraitCollection) -> Bool {
    traits.preferredContentSizeCategory.isAccessibilityCategory
  }
}

// MARK: - 关注吧连续行

final class TiebaHomeForumCell: UICollectionViewCell {
  static let reuseID = "TiebaHomeForumCell"

  var onUnfollow: (() -> Void)?

  private let avatar = TiebaForumAvatarView(size: 48)
  private let nameLabel = UILabel()
  private let metaLabel = UILabel()
  private let chip = UIView()
  private let chipStack = UIStackView()
  private let levelLabel = UILabel()
  private let checkIcon = UIImageView()
  private let rowHairline = UIView()
  private var textTrailingToChip: NSLayoutConstraint?
  private var textTrailingToEdge: NSLayoutConstraint?
  private var lastForum: TiebaForumInfo?
  private var lastShowsHairline = true

  static func height(traits: UITraitCollection) -> CGFloat {
    let ax = TiebaHomeRowMetrics.isAccessibility(traits)
    let nameLines: CGFloat = ax ? 2 : 1
    let metaLines: CGFloat = ax ? 2 : 1
    let textHeight = ceil(TiebaHomeRowMetrics.rowNameFont.lineHeight) * nameLines
      + TiebaDesignSystem.Space.xxs
      + ceil(TiebaHomeRowMetrics.rowMetaFont.lineHeight) * metaLines
    return max(72, textHeight + TiebaDesignSystem.Space.l)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityCustomActions = [UIAccessibilityCustomAction(
      name: "取消关注"
    ) { [weak self] _ in
      guard let self, let onUnfollow = self.onUnfollow else { return false }
      onUnfollow()
      return true
    }]

    avatar.translatesAutoresizingMaskIntoConstraints = false
    avatar.isUserInteractionEnabled = false
    nameLabel.numberOfLines = 1
    nameLabel.lineBreakMode = .byTruncatingTail
    nameLabel.textColor = TiebaHomeAccessibleColor.primaryText
    metaLabel.numberOfLines = 1
    metaLabel.lineBreakMode = .byTruncatingTail
    metaLabel.textColor = TiebaHomeAccessibleColor.secondaryText

    chip.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    chip.layer.cornerCurve = .continuous
    chip.backgroundColor = UIColor.tertiarySystemFill
    chip.translatesAutoresizingMaskIntoConstraints = false
    chipStack.axis = .horizontal
    chipStack.alignment = .center
    chipStack.spacing = TiebaDesignSystem.Space.xxs
    chipStack.translatesAutoresizingMaskIntoConstraints = false
    levelLabel.textColor = TiebaHomeAccessibleColor.secondaryText
    checkIcon.contentMode = .center
    checkIcon.image = TiebaSymbols.image("checkmark", pointSize: 10, weight: .semibold)
    checkIcon.tintColor = TiebaChromeTheme.current.tint
    chipStack.addArrangedSubview(levelLabel)
    chipStack.addArrangedSubview(checkIcon)
    chip.addSubview(chipStack)

    let textColumn = UIStackView(arrangedSubviews: [nameLabel, metaLabel])
    textColumn.axis = .vertical
    textColumn.alignment = .fill
    textColumn.spacing = TiebaDesignSystem.Space.xxs
    textColumn.translatesAutoresizingMaskIntoConstraints = false

    contentView.addSubview(avatar)
    contentView.addSubview(textColumn)
    contentView.addSubview(chip)
    rowHairline.backgroundColor = UIColor.separator.withAlphaComponent(0.10)
    rowHairline.isUserInteractionEnabled = false
    rowHairline.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(rowHairline)

    let toChip = textColumn.trailingAnchor.constraint(
      lessThanOrEqualTo: chip.leadingAnchor, constant: -TiebaDesignSystem.Space.s)
    let toEdge = textColumn.trailingAnchor.constraint(
      lessThanOrEqualTo: contentView.trailingAnchor)
    textTrailingToChip = toChip
    textTrailingToEdge = toEdge

    NSLayoutConstraint.activate([
      avatar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      avatar.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      avatar.widthAnchor.constraint(equalToConstant: 48),
      avatar.heightAnchor.constraint(equalToConstant: 48),

      textColumn.leadingAnchor.constraint(
        equalTo: avatar.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
      textColumn.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      textColumn.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: 8),
      textColumn.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -8),

      chip.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      chip.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      chipStack.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: TiebaDesignSystem.Space.s),
      chipStack.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -TiebaDesignSystem.Space.s),
      chipStack.topAnchor.constraint(equalTo: chip.topAnchor, constant: TiebaDesignSystem.Space.xs),
      chipStack.bottomAnchor.constraint(equalTo: chip.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),

      rowHairline.leadingAnchor.constraint(
        equalTo: contentView.leadingAnchor, constant: 48 + TiebaDesignSystem.Space.ms),
      rowHairline.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      rowHairline.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      rowHairline.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Surface.hairline),
    ])
    contentView.addInteraction(UIContextMenuInteraction(delegate: self))
    registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
      UITraitPreferredContentSizeCategory.self,
    ]) { (cell: TiebaHomeForumCell, _: UITraitCollection) in
      cell.checkIcon.tintColor = TiebaChromeTheme.current.tint
      cell.rowHairline.backgroundColor = UIColor.separator.withAlphaComponent(0.10)
      if let forum = cell.lastForum {
        cell.configure(forum: forum, showsHairline: cell.lastShowsHairline)
      } else {
        cell.applyTypography()
      }
      cell.setNeedsLayout()
    }
    applyTypography()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func applyTypography() {
    nameLabel.font = TiebaHomeRowMetrics.rowNameFont
    metaLabel.font = TiebaHomeRowMetrics.rowMetaFont
    levelLabel.font = TiebaHomeAccessibleColor.tabular(
      TiebaDesignSystem.Typography.caption, .semibold, .caption1)
  }

  func configure(forum: TiebaForumInfo, showsHairline: Bool) {
    lastForum = forum
    lastShowsHairline = showsHairline
    applyTypography()
    nameLabel.font = TiebaHomeRowMetrics.rowNameFont
    metaLabel.font = TiebaHomeRowMetrics.rowMetaFont
    levelLabel.font = TiebaHomeAccessibleColor.tabular(
      TiebaDesignSystem.Typography.caption, .semibold, .caption1)
    let ax = TiebaHomeRowMetrics.isAccessibility(traitCollection)
    nameLabel.numberOfLines = ax ? 2 : 1
    metaLabel.numberOfLines = ax ? 2 : 1
    rowHairline.isHidden = !showsHairline
    rowHairline.backgroundColor = UIColor.separator.withAlphaComponent(0.10)
    avatar.configure(
      url: TiebaSimpleRowParser.avatarURL(forum.avatar)?.absoluteString ?? "",
      initial: forum.displayName.isEmpty ? "吧" : String(forum.displayName.prefix(1))
    )
    nameLabel.text = "\(forum.displayName)吧"
    let memberText = forum.memberCount > 0 ? TiebaForumFormat.count(forum.memberCount) : nil
    var parts: [String] = []
    if let memberText { parts.append("\(memberText) 关注") }
    parts.append(forum.isSign ? "已签到" : "未签到")
    metaLabel.text = parts.joined(separator: " · ")
    metaLabel.textColor = forum.isSign
      ? TiebaHomeAccessibleColor.secondaryText
      : TiebaHomeAccessibleColor.secondaryText
    levelLabel.text = forum.levelId > 0 ? "Lv.\(forum.levelId)" : nil
    checkIcon.isHidden = !forum.isSign
    chip.isHidden = forum.levelId <= 0 && forum.isSign == false
    let useChip = !ax && !chip.isHidden
    if textTrailingToChip?.isActive != useChip { textTrailingToChip?.isActive = useChip }
    if textTrailingToEdge?.isActive != !useChip { textTrailingToEdge?.isActive = !useChip }
    var spoken: [String] = ["\(forum.displayName)吧"]
    if let memberText { spoken.append("\(memberText)关注") }
    if forum.levelId > 0 { spoken.append("等级\(forum.levelId)") }
    spoken.append(forum.isSign ? "已签到" : "未签到")
    accessibilityLabel = spoken.joined(separator: "，")
    accessibilityHint = "打开贴吧"
  }

  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      UIView.animate(
        withDuration: 0.12,
        delay: 0,
        options: [.beginFromCurrentState, .allowUserInteraction]
      ) {
        self.contentView.alpha = self.isHighlighted ? 0.72 : 1
      }
    }
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    alpha = 1
    contentView.alpha = 1
    transform = .identity
    onUnfollow = nil
  }
}

extension TiebaHomeForumCell: UIContextMenuInteractionDelegate {
  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configurationForMenuAtLocation location: CGPoint
  ) -> UIContextMenuConfiguration? {
    UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
      UIMenu(children: [
        UIAction(
          title: "取消关注",
          image: UIImage(systemName: "person.badge.minus"),
          attributes: .destructive
        ) { _ in self?.onUnfollow?() }
      ])
    }
  }
}

// MARK: - 「我的关注」上下文区

final class TiebaHomeContextCell: UICollectionViewCell {
  static let reuseID = "TiebaHomeContextCell"

  var onSign: (() -> Void)?

  private let card = UIView()
  private let titleLabel = UILabel()
  private let statusLabel = UILabel()
  private let signButton = UIButton(type: .system)
  private var forumCount = 0
  private var signedCount = 0
  private var isSigning = false

  static func height(traits: UITraitCollection) -> CGFloat {
    let ax = TiebaHomeRowMetrics.isAccessibility(traits)
    let lines: CGFloat = ax ? 2 : 1
    let titleLine = ceil(
      TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.title, weight: .semibold).lineHeight) * lines
    let statusLine = ceil(
      TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.footnote, weight: .regular).lineHeight) * lines
    let buttonLine = max(
      44, ceil(TiebaHomeRowMetrics.buttonFont.lineHeight) + TiebaDesignSystem.Space.l)
    return TiebaDesignSystem.Space.m + titleLine + TiebaDesignSystem.Space.xs
      + statusLine + TiebaDesignSystem.Space.ms + buttonLine
      + TiebaDesignSystem.Space.m + TiebaDesignSystem.Space.ms
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    contentView.backgroundColor = .clear

    card.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(card)
    titleLabel.text = "我的关注"
    titleLabel.textColor = TiebaHomeAccessibleColor.primaryText
    titleLabel.numberOfLines = 1
    titleLabel.accessibilityTraits = .header

    statusLabel.numberOfLines = 2
    statusLabel.lineBreakMode = .byWordWrapping
    statusLabel.textColor = TiebaHomeAccessibleColor.secondaryText

    signButton.translatesAutoresizingMaskIntoConstraints = false
    signButton.accessibilityHint = "为关注的贴吧批量签到"
    signButton.addAction(UIAction { [weak self] _ in self?.onSign?() }, for: .touchUpInside)
    signButton.configurationUpdateHandler = { button in
      let pressed = button.isHighlighted && button.isEnabled
      let apply = {
        button.alpha = pressed ? 0.86 : (button.isEnabled ? 1 : 0.6)
        button.transform = pressed
          ? CGAffineTransform(scaleX: 0.985, y: 0.985) : .identity
      }
      guard !TiebaReduceMotion.isEnabled else {
        apply()
        return
      }
      UIView.animate(
        withDuration: 0.12, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
        animations: apply)
    }

    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    statusLabel.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(titleLabel)
    card.addSubview(statusLabel)
    card.addSubview(signButton)

    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      card.topAnchor.constraint(equalTo: contentView.topAnchor),
      card.bottomAnchor.constraint(
        equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),

      titleLabel.leadingAnchor.constraint(
        equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      titleLabel.trailingAnchor.constraint(
        equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      titleLabel.topAnchor.constraint(
        equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),

      statusLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
      statusLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
      statusLabel.topAnchor.constraint(
        equalTo: titleLabel.bottomAnchor, constant: TiebaDesignSystem.Space.xs),

      signButton.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
      signButton.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
      signButton.topAnchor.constraint(
        equalTo: statusLabel.bottomAnchor, constant: TiebaDesignSystem.Space.ms),
      signButton.bottomAnchor.constraint(
        equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
      signButton.heightAnchor.constraint(
        greaterThanOrEqualToConstant: max(
          44, ceil(TiebaHomeRowMetrics.buttonFont.lineHeight) + TiebaDesignSystem.Space.l)),
    ])
    registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
      UITraitDisplayScale.self,
      UITraitPreferredContentSizeCategory.self,
    ]) { (cell: TiebaHomeContextCell, _: UITraitCollection) in
      cell.applySurface()
      cell.applyText()
      cell.updateContent()
    }
    applySurface()
    applyText()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func applySurface() {
    TiebaDesignSystem.Surface.applyCard(to: card, traits: traitCollection)
  }

  private func applyText() {
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold)
    statusLabel.font = TiebaHomeRowMetrics.rowMetaFont
    let ax = TiebaHomeRowMetrics.isAccessibility(traitCollection)
    titleLabel.numberOfLines = ax ? 2 : 1
  }

  func configure(forumCount: Int, signedCount: Int, isSigning: Bool) {
    self.forumCount = forumCount
    self.signedCount = signedCount
    self.isSigning = isSigning
    applySurface()
    applyText()
    updateContent()
  }

  func updateSignState(isSigning: Bool, forumCount: Int, signedCount: Int) {
    self.isSigning = isSigning
    self.forumCount = forumCount
    self.signedCount = signedCount
    updateContent()
  }

  private func updateContent() {
    if forumCount == 0 {
      statusLabel.text = "0 个贴吧 · 今日暂无可签到"
    } else {
      statusLabel.text = "\(forumCount) 个贴吧 · 今日已签 \(signedCount)/\(forumCount)"
    }
    let allSigned = forumCount > 0 && signedCount >= forumCount
    let title: String
    if isSigning {
      title = "签到中…"
    } else if allSigned {
      title = "今日已全部签到"
    } else {
      title = "一键签到"
    }
    var config = UIButton.Configuration.filled()
    config.title = title
    config.image = UIImage(
      systemName: allSigned ? "checkmark.seal.fill" : "checkmark.seal",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
    config.imagePadding = TiebaDesignSystem.Space.s
    config.cornerStyle = .fixed
    config.background.cornerRadius = TiebaDesignSystem.Radius.media
    config.baseBackgroundColor = TiebaHomeAccessibleColor.brand
    config.baseForegroundColor = TiebaHomeAccessibleColor.onBrand
    config.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.s,
      leading: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.s,
      trailing: TiebaDesignSystem.Space.m)
    config.titleLineBreakMode = .byTruncatingTail
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = TiebaHomeRowMetrics.buttonFont
      return outgoing
    }
    signButton.configuration = config
    signButton.isEnabled = !isSigning
    signButton.accessibilityLabel = "一键签到"
    signButton.accessibilityValue = forumCount == 0
      ? "今日暂无可签到" : "已签到 \(signedCount) / \(forumCount)"
    signButton.accessibilityHint = isSigning ? "正在签到" : "为关注的贴吧批量签到"
  }
}

// MARK: - 最近访问横向快捷栏

final class TiebaHomeRecentCell: UICollectionViewCell {
  static let reuseID = "TiebaHomeRecentCell"

  var onToggleExpand: (() -> Void)?
  var onOpenForum: ((String) -> Void)?
  var onMore: (() -> Void)?

  private let headerRow = UIView()
  private let titleLabel = UILabel()
  private let toggleButton = UIButton(type: .system)
  private let moreButton = UIButton(type: .system)
  private let pillsScroll = UIScrollView()
  private let pillsStack = UIStackView()
  private var headerHeightConstraint: NSLayoutConstraint?
  private var pillsHeightConstraint: NSLayoutConstraint?
  private var lastSignature = ""
  private var lastExpanded: Bool?
  private var lastForums: [TiebaHomeViewController.RecentForum] = []

  static func headerHeight() -> CGFloat {
    // 标题行内「更多 / 展开」按钮命中区 ≥44pt，行高不能低于 44 以免裁掉热区。
    max(44, ceil(TiebaHomeRowMetrics.rowTitleFont.lineHeight) + 8)
  }
  static func chipRowHeight() -> CGFloat {
    max(44, ceil(TiebaHomeRowMetrics.chipFont.lineHeight) + 16)
  }
  static func height(expanded: Bool) -> CGFloat {
    let base = TiebaDesignSystem.Space.s * 2 + headerHeight() + TiebaDesignSystem.Space.xs
    return expanded ? base + chipRowHeight() : base
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    contentView.backgroundColor = .clear

    titleLabel.text = "最近访问"
    titleLabel.textColor = TiebaHomeAccessibleColor.primaryText
    titleLabel.numberOfLines = 1
    titleLabel.accessibilityTraits = .header
    titleLabel.translatesAutoresizingMaskIntoConstraints = false

    toggleButton.translatesAutoresizingMaskIntoConstraints = false
    var toggleConfig = UIButton.Configuration.plain()
    toggleConfig.image = UIImage(
      systemName: "chevron.up",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
    toggleConfig.baseForegroundColor = TiebaHomeAccessibleColor.secondaryText
    toggleConfig.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.s, leading: TiebaDesignSystem.Space.s,
      bottom: TiebaDesignSystem.Space.s, trailing: TiebaDesignSystem.Space.s)
    toggleButton.configuration = toggleConfig
    toggleButton.accessibilityLabel = "收起最近访问"
    toggleButton.addAction(UIAction { [weak self] _ in self?.onToggleExpand?() }, for: .touchUpInside)

    moreButton.translatesAutoresizingMaskIntoConstraints = false
    var moreConfig = UIButton.Configuration.plain()
    moreConfig.title = "更多"
    moreConfig.baseForegroundColor = TiebaHomeAccessibleColor.brandForeground
    moreConfig.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.s, leading: TiebaDesignSystem.Space.s,
      bottom: TiebaDesignSystem.Space.s, trailing: TiebaDesignSystem.Space.s)
    moreConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = TiebaHomeRowMetrics.actionFont
      return outgoing
    }
    moreButton.configuration = moreConfig
    moreButton.accessibilityLabel = "查看全部访问历史"
    moreButton.addAction(UIAction { [weak self] _ in self?.onMore?() }, for: .touchUpInside)

    headerRow.translatesAutoresizingMaskIntoConstraints = false
    headerRow.addSubview(titleLabel)
    headerRow.addSubview(toggleButton)
    headerRow.addSubview(moreButton)
    contentView.addSubview(headerRow)

    pillsScroll.translatesAutoresizingMaskIntoConstraints = false
    pillsScroll.showsHorizontalScrollIndicator = false
    pillsScroll.alwaysBounceHorizontal = true
    pillsScroll.showsVerticalScrollIndicator = false
    pillsScroll.contentInsetAdjustmentBehavior = .never
    pillsScroll.scrollsToTop = false
    pillsStack.translatesAutoresizingMaskIntoConstraints = false
    pillsStack.axis = .horizontal
    pillsStack.alignment = .center
    pillsStack.spacing = TiebaDesignSystem.Space.s
    pillsScroll.addSubview(pillsStack)
    contentView.addSubview(pillsScroll)

    let hh = headerRow.heightAnchor.constraint(equalToConstant: Self.headerHeight())
    headerHeightConstraint = hh
    let ph = pillsScroll.heightAnchor.constraint(equalToConstant: Self.chipRowHeight())
    pillsHeightConstraint = ph

    NSLayoutConstraint.activate([
      headerRow.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      headerRow.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      headerRow.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.s),
      hh,

      titleLabel.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
      titleLabel.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),

      toggleButton.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
      toggleButton.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
      toggleButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
      toggleButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

      moreButton.trailingAnchor.constraint(equalTo: toggleButton.leadingAnchor),
      moreButton.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
      moreButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      titleLabel.trailingAnchor.constraint(
        lessThanOrEqualTo: moreButton.leadingAnchor, constant: -TiebaDesignSystem.Space.s),

      pillsScroll.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      pillsScroll.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      pillsScroll.topAnchor.constraint(
        equalTo: headerRow.bottomAnchor, constant: TiebaDesignSystem.Space.xs),
      ph,
      pillsScroll.bottomAnchor.constraint(
        equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.s),

      pillsStack.leadingAnchor.constraint(equalTo: pillsScroll.contentLayoutGuide.leadingAnchor),
      pillsStack.trailingAnchor.constraint(equalTo: pillsScroll.contentLayoutGuide.trailingAnchor),
      pillsStack.topAnchor.constraint(equalTo: pillsScroll.contentLayoutGuide.topAnchor),
      pillsStack.bottomAnchor.constraint(equalTo: pillsScroll.contentLayoutGuide.bottomAnchor),
      pillsStack.heightAnchor.constraint(equalTo: pillsScroll.frameLayoutGuide.heightAnchor),
    ])
    registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (cell: TiebaHomeRecentCell, _: UITraitCollection) in
      cell.lastSignature = ""
      cell.lastExpanded = nil
      cell.configure(recentForums: cell.lastForums, expanded: !cell.pillsScroll.isHidden)
    }
    applyTypography()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func applyTypography() {
    titleLabel.font = TiebaHomeRowMetrics.rowTitleFont
    headerHeightConstraint?.constant = Self.headerHeight()
    pillsHeightConstraint?.constant = Self.chipRowHeight()
  }

  func configure(recentForums: [TiebaHomeViewController.RecentForum], expanded: Bool) {
    lastForums = recentForums
    applyTypography()
    pillsScroll.isHidden = !expanded
    pillsHeightConstraint?.constant = expanded ? Self.chipRowHeight() : 0
    if lastExpanded != expanded {
      lastExpanded = expanded
      var config = toggleButton.configuration ?? .plain()
      config.image = UIImage(
        systemName: expanded ? "chevron.up" : "chevron.down",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
      toggleButton.configuration = config
      toggleButton.accessibilityLabel = expanded ? "收起最近访问" : "展开最近访问"
    }
    let signature = (expanded ? "1|" : "0|")
      + recentForums.map { "\($0.forumName)|\($0.avatar)" }.joined(separator: "\u{1F}")
    if signature != lastSignature {
      lastSignature = signature
      rebuildPills(recentForums)
    }
  }

  private func rebuildPillsIfNeeded(force: Bool) {
    guard force, !pillsStack.arrangedSubviews.isEmpty else { return }
    // 字号变化后按当前胶囊重测高度，标签字形自动跟随；胶囊高度由内部约束决定。
    pillsStack.setNeedsLayout()
    setNeedsLayout()
  }

  private func rebuildPills(_ forums: [TiebaHomeViewController.RecentForum]) {
    pillsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    for forum in forums {
      let chip = TiebaHomeRecentChip()
      chip.configure(name: forum.forumName, avatar: forum.avatar)
      chip.addAction(UIAction { [weak self] _ in
        self?.onOpenForum?(forum.forumName)
      }, for: .touchUpInside)
      pillsStack.addArrangedSubview(chip)
    }
  }
}

final class TiebaHomeRecentChip: UIControl {
  private let avatar = TiebaForumAvatarView(size: 24)
  private let label = UILabel()

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = TiebaChromeTheme.current.surface(.secondary)
    layer.cornerRadius = TiebaDesignSystem.Radius.media
    layer.cornerCurve = .continuous
    avatar.translatesAutoresizingMaskIntoConstraints = false
    avatar.isUserInteractionEnabled = false
    label.font = TiebaHomeRowMetrics.chipFont
    label.textColor = TiebaHomeAccessibleColor.primaryText
    label.numberOfLines = 1
    label.lineBreakMode = .byTruncatingTail
    let stack = UIStackView(arrangedSubviews: [avatar, label])
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = TiebaDesignSystem.Space.s
    stack.isUserInteractionEnabled = false
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.ms),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.ms),
      stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: TiebaDesignSystem.Space.s),
      stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
      avatar.widthAnchor.constraint(equalToConstant: 24),
      avatar.heightAnchor.constraint(equalToConstant: 24),
      label.widthAnchor.constraint(lessThanOrEqualToConstant: 150),
      widthAnchor.constraint(greaterThanOrEqualToConstant: 88),
    ])
    isAccessibilityElement = true
    accessibilityTraits = .button
    registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
      UITraitPreferredContentSizeCategory.self,
    ]) {
      (chip: TiebaHomeRecentChip, _: UITraitCollection) in
      chip.backgroundColor = TiebaChromeTheme.current.surface(.secondary)
      chip.label.font = TiebaHomeRowMetrics.chipFont
      chip.setNeedsLayout()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(name: String, avatar portrait: String) {
    label.text = name
    label.font = TiebaHomeRowMetrics.chipFont
    backgroundColor = TiebaChromeTheme.current.surface(.secondary)
    avatar.configure(
      url: TiebaSimpleRowParser.avatarURL(portrait)?.absoluteString ?? "",
      initial: name.isEmpty ? "吧" : String(name.prefix(1))
    )
    accessibilityLabel = "进入\(name)吧"
  }

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    let dy = max(44 - bounds.height, 0) / 2
    return bounds.insetBy(dx: 0, dy: -dy).contains(point)
  }

  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      let apply = {
        self.alpha = self.isHighlighted ? 0.72 : 1
        self.transform = self.isHighlighted
          ? CGAffineTransform(scaleX: 0.97, y: 0.97) : .identity
      }
      guard !TiebaReduceMotion.isEnabled else {
        apply()
        return
      }
      UIView.animate(
        withDuration: 0.12, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
        animations: apply)
    }
  }
}

// MARK: - 列表标题行（排序入口）

final class TiebaHomeListTitleCell: UICollectionViewCell {
  static let reuseID = "TiebaHomeListTitleCell"

  var onSort: (() -> Void)?

  private let titleLabel = UILabel()
  private let countLabel = UILabel()
  private let sortButton = UIButton(type: .system)
  private let hairline = UIView()
  private var lastSortMode: TiebaHomeViewController.SortMode = .level

  static var height: CGFloat {
    max(44, ceil(TiebaHomeRowMetrics.rowTitleFont.lineHeight) + 18)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    contentView.backgroundColor = .clear

    titleLabel.text = "关注的贴吧"
    titleLabel.textColor = TiebaHomeAccessibleColor.primaryText
    titleLabel.numberOfLines = 1
    titleLabel.accessibilityTraits = .header
    titleLabel.translatesAutoresizingMaskIntoConstraints = false

    countLabel.textColor = TiebaHomeAccessibleColor.secondaryText
    countLabel.numberOfLines = 1
    countLabel.translatesAutoresizingMaskIntoConstraints = false

    sortButton.translatesAutoresizingMaskIntoConstraints = false
    sortButton.showsMenuAsPrimaryAction = false
    sortButton.addAction(UIAction { [weak self] _ in self?.onSort?() }, for: .touchUpInside)

    hairline.backgroundColor = UIColor.separator.withAlphaComponent(0.08)
    hairline.isUserInteractionEnabled = false
    hairline.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(titleLabel)
    contentView.addSubview(countLabel)
    contentView.addSubview(sortButton)
    contentView.addSubview(hairline)

    titleLabel.setContentHuggingPriority(.required, for: .horizontal)
    titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    countLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    countLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    NSLayoutConstraint.activate([
      titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      titleLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      countLabel.leadingAnchor.constraint(
        equalTo: titleLabel.trailingAnchor, constant: TiebaDesignSystem.Space.s),
      countLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      countLabel.trailingAnchor.constraint(
        lessThanOrEqualTo: sortButton.leadingAnchor, constant: -TiebaDesignSystem.Space.s),
      sortButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      sortButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      sortButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      sortButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
      hairline.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      hairline.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      hairline.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      hairline.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Surface.hairline),
    ])
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (cell: TiebaHomeListTitleCell, _: UITraitCollection) in
      cell.applyFonts()
    }
    applyFonts()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func applyFonts() {
    titleLabel.font = TiebaHomeRowMetrics.rowTitleFont
    countLabel.font = TiebaHomeRowMetrics.rowMetaFont
    applySortButton()
  }

  private func applySortButton() {
    var config = UIButton.Configuration.plain()
    let title = lastSortMode == .level ? "按等级" : "按名称"
    config.title = title
    config.image = UIImage(
      systemName: "arrow.up.arrow.down",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium))
    config.imagePadding = TiebaDesignSystem.Space.xs
    config.baseForegroundColor = TiebaHomeAccessibleColor.secondaryText
    config.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.s, leading: TiebaDesignSystem.Space.s,
      bottom: TiebaDesignSystem.Space.s, trailing: 0)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = TiebaHomeRowMetrics.actionFont
      return outgoing
    }
    sortButton.configuration = config
    sortButton.accessibilityLabel = "关注吧排序"
    sortButton.accessibilityValue = title
    sortButton.accessibilityHint = "切换排序方式"
    hairline.backgroundColor = UIColor.separator.withAlphaComponent(0.08)
  }

  func configure(sortMode: TiebaHomeViewController.SortMode, count: Int) {
    lastSortMode = sortMode
    countLabel.text = "\(count) 个"
    applyFonts()
  }
}

// MARK: - 状态列表项

final class TiebaHomeStateCell: UICollectionViewCell {
  static let reuseID = "TiebaHomeStateCell"
  static var height: CGFloat {
    max(210, ceil(TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold).lineHeight) * 2 + 156)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    contentView.backgroundColor = .clear
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func host(_ hostedView: UIView?) {
    guard let hostedView, hostedView.superview !== contentView else { return }
    for child in contentView.subviews where child !== hostedView {
      child.removeFromSuperview()
    }
    if let welcome = hostedView as? TiebaHomeWelcomeView {
      welcome.setEmbeddedInCell(true)
    }
    hostedView.removeFromSuperview()
    hostedView.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(hostedView)
    NSLayoutConstraint.activate([
      hostedView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      hostedView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      hostedView.topAnchor.constraint(equalTo: contentView.topAnchor),
      hostedView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
    ])
    // 状态切换（骨架 → 空/错/欢迎/加载）：内容 200ms 淡入；Reduce Motion 直接终态。
    guard !TiebaReduceMotion.isEnabled, window != nil else {
      hostedView.alpha = 1
      return
    }
    hostedView.alpha = 0
    UIView.animate(
      withDuration: 0.20,
      delay: 0,
      options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]
    ) {
      hostedView.alpha = 1
    }
  }
}

// MARK: - 独立骨架（上下文区 + 最近访问栏 + 关注吧行）

final class TiebaHomeSkeletonView: UIView {
  private var bones: [TiebaSkeletonBoneView] = []
  private var rowHairlines: [UIView] = []
  private let highlightColor = UIColor { traits in
    traits.userInterfaceStyle == .dark
      ? UIColor.white.withAlphaComponent(0.14)
      : UIColor.white.withAlphaComponent(0.55)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    translatesAutoresizingMaskIntoConstraints = false
    isAccessibilityElement = true
    accessibilityLabel = "内容加载中"
    accessibilityTraits = .updatesFrequently
    build()
    registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (view: TiebaHomeSkeletonView, _: UITraitCollection) in
      view.refreshColors()
    }
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleReduceMotionChange),
      name: UIAccessibility.reduceMotionStatusDidChangeNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleReduceMotionChange),
      name: UIApplication.didBecomeActiveNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleReduceMotionChange),
      name: UIApplication.didEnterBackgroundNotification,
      object: nil
    )
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  isolated deinit {
    NotificationCenter.default.removeObserver(self)
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    updateShimmer()
  }

  override var isHidden: Bool {
    didSet { updateShimmer() }
  }

  @objc private func handleReduceMotionChange() {
    updateShimmer()
  }

  private func makeBone(radius: CGFloat) -> TiebaSkeletonBoneView {
    let bone = TiebaSkeletonBoneView(radius: radius)
    bone.backgroundColor = .systemGray5
    bone.setShimmerHighlight(highlightColor)
    bone.translatesAutoresizingMaskIntoConstraints = false
    bones.append(bone)
    return bone
  }

  private func build() {
    let stack = UIStackView()
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = TiebaDesignSystem.Space.ms
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
    ])

    // 1) 上下文区占位卡
    let card = UIView()
    TiebaDesignSystem.Surface.applyCard(to: card)
    card.translatesAutoresizingMaskIntoConstraints = false
    let cardTitle = makeBone(radius: TiebaDesignSystem.Radius.micro)
    let cardMeta = makeBone(radius: TiebaDesignSystem.Radius.micro)
    let cardButton = makeBone(radius: TiebaDesignSystem.Radius.media)
    card.addSubview(cardTitle)
    card.addSubview(cardMeta)
    card.addSubview(cardButton)
    NSLayoutConstraint.activate([
      cardTitle.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      cardTitle.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),
      cardTitle.widthAnchor.constraint(equalToConstant: 96),
      cardTitle.heightAnchor.constraint(equalToConstant: 20),
      cardMeta.leadingAnchor.constraint(equalTo: cardTitle.leadingAnchor),
      cardMeta.topAnchor.constraint(equalTo: cardTitle.bottomAnchor, constant: TiebaDesignSystem.Space.xs),
      cardMeta.widthAnchor.constraint(equalToConstant: 190),
      cardMeta.heightAnchor.constraint(equalToConstant: 14),
      cardButton.leadingAnchor.constraint(equalTo: cardTitle.leadingAnchor),
      cardButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      cardButton.topAnchor.constraint(equalTo: cardMeta.bottomAnchor, constant: TiebaDesignSystem.Space.ms),
      cardButton.heightAnchor.constraint(equalToConstant: 44),
      cardButton.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
    ])
    stack.addArrangedSubview(card)

    // 2) 最近访问栏占位
    let recentBox = UIView()
    recentBox.translatesAutoresizingMaskIntoConstraints = false
    let recentTitle = makeBone(radius: TiebaDesignSystem.Radius.micro)
    recentTitle.heightAnchor.constraint(equalToConstant: 16).isActive = true
    recentTitle.widthAnchor.constraint(equalToConstant: 76).isActive = true
    let pills = UIStackView()
    pills.axis = .horizontal
    pills.alignment = .center
    pills.spacing = TiebaDesignSystem.Space.s
    pills.translatesAutoresizingMaskIntoConstraints = false
    for width in [94.0, 118.0, 88.0] as [CGFloat] {
      let pill = makeBone(radius: TiebaDesignSystem.Radius.media)
      pill.widthAnchor.constraint(equalToConstant: width).isActive = true
      pill.heightAnchor.constraint(equalToConstant: 36).isActive = true
      pills.addArrangedSubview(pill)
    }
    let titleHolder = UIStackView(arrangedSubviews: [recentTitle, UIView()])
    titleHolder.axis = .horizontal
    titleHolder.translatesAutoresizingMaskIntoConstraints = false
    recentBox.addSubview(titleHolder)
    recentBox.addSubview(pills)
    NSLayoutConstraint.activate([
      titleHolder.leadingAnchor.constraint(equalTo: recentBox.leadingAnchor),
      titleHolder.trailingAnchor.constraint(equalTo: recentBox.trailingAnchor),
      titleHolder.topAnchor.constraint(equalTo: recentBox.topAnchor),
      titleHolder.heightAnchor.constraint(equalToConstant: 24),
      pills.leadingAnchor.constraint(equalTo: recentBox.leadingAnchor),
      pills.trailingAnchor.constraint(lessThanOrEqualTo: recentBox.trailingAnchor),
      pills.topAnchor.constraint(equalTo: titleHolder.bottomAnchor, constant: 4),
      pills.heightAnchor.constraint(equalToConstant: 44),
      pills.bottomAnchor.constraint(equalTo: recentBox.bottomAnchor),
    ])
    stack.addArrangedSubview(recentBox)

    // 3) 关注吧行占位（与真实连续行同几何：48 头像 + 两行文本 + 细分割线）
    for index in 0..<5 {
      let row = UIView()
      row.translatesAutoresizingMaskIntoConstraints = false
      let avatar = makeBone(radius: 24)
      let name = makeBone(radius: TiebaDesignSystem.Radius.micro)
      let meta = makeBone(radius: TiebaDesignSystem.Radius.micro)
      let line = UIView()
      line.backgroundColor = UIColor.separator.withAlphaComponent(0.10)
      line.translatesAutoresizingMaskIntoConstraints = false
      rowHairlines.append(line)
      row.addSubview(avatar)
      row.addSubview(name)
      row.addSubview(meta)
      row.addSubview(line)
      NSLayoutConstraint.activate([
        row.heightAnchor.constraint(equalToConstant: 72),
        avatar.leadingAnchor.constraint(equalTo: row.leadingAnchor),
        avatar.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        avatar.widthAnchor.constraint(equalToConstant: 48),
        avatar.heightAnchor.constraint(equalToConstant: 48),
        name.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
        name.topAnchor.constraint(equalTo: row.topAnchor, constant: 16),
        name.widthAnchor.constraint(equalToConstant: index % 2 == 0 ? 132 : 108),
        name.heightAnchor.constraint(equalToConstant: 16),
        meta.leadingAnchor.constraint(equalTo: name.leadingAnchor),
        meta.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 6),
        meta.widthAnchor.constraint(equalToConstant: 186),
        meta.heightAnchor.constraint(equalToConstant: 12),
        line.leadingAnchor.constraint(equalTo: name.leadingAnchor),
        line.trailingAnchor.constraint(equalTo: row.trailingAnchor),
        line.bottomAnchor.constraint(equalTo: row.bottomAnchor),
        line.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Surface.hairline),
      ])
      stack.addArrangedSubview(row)
    }
    refreshColors()
  }

  private func refreshColors() {
    for bone in bones {
      bone.backgroundColor = .systemGray5
      bone.setShimmerHighlight(highlightColor)
      bone.refreshShimmerColors()
    }
    for line in rowHairlines {
      line.backgroundColor = UIColor.separator.withAlphaComponent(0.10)
    }
    if let card = bones.first?.superview {
      let container = card
      for sub in container.subviews where sub is UIStackView { continue }
      if !(container is UIStackView) {
        TiebaDesignSystem.Surface.applyCard(to: container)
      }
    }
  }

  private func updateShimmer() {
    let on = window != nil && !isHidden && !TiebaReduceMotion.isEnabled
      && !ProcessInfo.processInfo.isLowPowerModeEnabled
      && UIApplication.shared.applicationState == .active
    for (index, bone) in bones.enumerated() {
      bone.setShimmering(on, delay: Double(index % 6) * 0.04)
    }
  }
}
