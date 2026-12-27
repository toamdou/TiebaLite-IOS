// TiebaHomeViewController 的第二片（重构版）：单元格 / 独立骨架 / 列表代理。
// 连续关注吧行、我的关注上下文区、最近访问快捷栏、列表标题行与状态列表项。
import UIKit
import Nuke
import NukeExtensions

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
    guard followedForumsUid == TiebaUserAPI.uid, accountGeneration == TiebaSignService.shared.accountGeneration,
      let itemID = dataSource?.itemIdentifier(for: indexPath),
      let forum = displayedForumsByID[itemID]
    else { return }
    TiebaSceneHaptics.fire("press")
    let uid = TiebaBackgroundSnapshot.shared.uid
    let generation = accountGeneration
    TiebaNavigator.shared.openForum(forum.forumName) { [weak self] in
      guard let self, generation == self.accountGeneration, uid == TiebaBackgroundSnapshot.shared.uid,
        let path = self.dataSource?.indexPath(for: itemID),
        let cell = self.collectionView.cellForItem(at: path) as? TiebaHomeForumCell,
        cell.forumID == itemID, cell.window != nil,
        self.collectionView.indexPathsForVisibleItems.contains(path) else { return nil }
      return cell.avatar
    }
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
        height = max(available, 528)
      } else if !isLoggedIn {
        height = welcomeView.fittingHeight(forWidth: width)
      } else {
        height = TiebaHomeStateCell.height
      }
    } else if itemID == Self.contextItemID {
      height = TiebaHomeContextCell.height(traits: traitCollection) + (refreshFailure == nil ? 0 : 44)
    } else if itemID == Self.recentItemID {
      height = TiebaHomeRecentCell.height(expanded: historyExpanded)
    } else if itemID == Self.listTitleItemID {
      height = TiebaHomeListTitleCell.height
    } else {
      let name = TiebaSignCopy.forumDisplayName(displayedForumsByID[itemID]?.displayName ?? "")
      height = TiebaHomeForumCell.height(name: name, width: floor(width), category: traitCollection.preferredContentSizeCategory)
    }
    return CGSize(width: width.rounded(.down), height: ceil(height))
  }
}

// MARK: - 几何

enum TiebaHomeRowMetrics {
  static var rowTitleFont: UIFont {
    TiebaSimpleText.cappedFont(size: 17, weight: .semibold, maximumPointSize: 24)
  }
  static var rowNameFont: UIFont {
    TiebaSimpleText.font(size: 17, weight: .semibold)
  }
  static var rowMetaFont: UIFont {
    TiebaHomeAccessibleColor.tabular(
      TiebaDesignSystem.Typography.footnote, .regular, .footnote)
  }
  static var actionFont: UIFont {
    TiebaSimpleText.cappedFont(size: 15, weight: .medium, maximumPointSize: 20)
  }
  static var buttonFont: UIFont {
    TiebaSimpleText.cappedFont(size: 15, weight: .medium, maximumPointSize: 21)
  }
  static var chipFont: UIFont {
    TiebaSimpleText.cappedFont(size: 13, weight: .regular, maximumPointSize: 20, textStyle: .footnote)
  }
}

// MARK: - 关注吧连续行

final class TiebaHomeForumCell: UICollectionViewCell {
  static let reuseID = "TiebaHomeForumCell"

  var onUnfollow: (() -> Void)?

  var onSign: (() -> Void)?
  private var suppressRowHighlight = false
  fileprivate let avatar = TiebaForumAvatarView(size: 44)
  private let nameLabel = UILabel()
  private let detailLabel = UILabel()
  private let levelLabel = UILabel()
  private let signButton = TiebaHomeSignButton(type: .custom)
  private let rowHairline = UIView()
  private(set) var forumID = ""
  private var signed = false

  private static func stacked(width: CGFloat, category: UIContentSizeCategory) -> Bool {
    category.isAccessibilityCategory || width - 32 - 44 - 12 - 8 - actionWidth < 108
  }

  static func height(name: String, width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
    let stacked = stacked(width: width, category: category)
    let available = max(1, width - 32 - 44 - 12 - (stacked ? 0 : 8 + actionWidth))
    let font = TiebaHomeRowMetrics.rowNameFont
    let measured = (name as NSString).boundingRect(
      with: CGSize(width: available, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil)
    let nameHeight = category.isAccessibilityCategory ? ceil(measured.height)
      : min(ceil(measured.height), 2 * ceil(font.lineHeight))
    let detail = ceil(max(levelFont.lineHeight + 4, TiebaHomeRowMetrics.rowMetaFont.lineHeight))
    return max(74, nameHeight + detail + 24) + (stacked ? 48 : 0)
  }

  // 为最长的进行中文案和指示器留位，签到变化时吧名不重新换行。
  private static var actionWidth: CGFloat {
    ceil(TiebaHomeRowMetrics.buttonFont.pointSize * 3) + 42
  }

  private static var levelFont: UIFont {
    TiebaHomeAccessibleColor.tabular(12, .semibold, .caption2)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    isAccessibilityElement = true
    accessibilityTraits = .button
    avatar.isUserInteractionEnabled = false
    nameLabel.textColor = TiebaHomeAccessibleColor.primaryText
    levelLabel.textAlignment = .center
    levelLabel.layer.cornerRadius = TiebaDesignSystem.Radius.badge
    levelLabel.clipsToBounds = true
    rowHairline.backgroundColor = .separator
    detailLabel.textColor = TiebaChromeTheme.current.metadataLabel
    signButton.onTrackingChanged = { [weak self] tracking in
      self?.suppressRowHighlight = tracking
      self?.updateRowHighlight()
    }
    signButton.addAction(UIAction { [weak self] _ in self?.onSign?() }, for: .touchUpInside)
    for view in [avatar, nameLabel, levelLabel, detailLabel, signButton, rowHairline] { contentView.addSubview(view) }
    addInteraction(UIContextMenuInteraction(delegate: self))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layoutSubviews() {
    super.layoutSubviews()
    let box = contentView.bounds.insetBy(dx: 16, dy: 0)
    let category = traitCollection.preferredContentSizeCategory
    let stacked = Self.stacked(width: contentView.bounds.width, category: category)
    let center = box.midY - (stacked ? 24 : 0)
    avatar.frame = CGRect(x: box.minX, y: center - 22, width: 44, height: 44)
    let buttonWidth = min(box.width, Self.actionWidth)
    signButton.frame = CGRect(x: box.maxX - buttonWidth, y: stacked ? box.maxY - 48 : center - 22,
      width: buttonWidth, height: 44)
    let start = avatar.frame.maxX + 12
    let available = max(0, (stacked ? box.maxX : signButton.frame.minX - 8) - start)
    nameLabel.numberOfLines = category.isAccessibilityCategory ? 0 : 2
    let levelWidth = levelLabel.isHidden ? 0 : min(available, levelLabel.intrinsicContentSize.width + 12)
    let detailX = start + (levelWidth > 0 ? levelWidth + 6 : 0)
    let infoHeight = max(levelLabel.isHidden ? 0 : levelLabel.intrinsicContentSize.height + 4,
      detailLabel.isHidden ? 0 : detailLabel.intrinsicContentSize.height)
    let name = nameLabel.sizeThatFits(CGSize(width: available, height: box.height))
    let y = floor(center - (name.height + (infoHeight > 0 ? infoHeight + 4 : 0)) / 2)
    nameLabel.frame = CGRect(x: start, y: y, width: available, height: name.height)
    levelLabel.frame = CGRect(x: start, y: nameLabel.frame.maxY + 4, width: levelWidth, height: infoHeight)
    detailLabel.frame = CGRect(x: detailX, y: levelLabel.frame.minY,
      width: max(0, start + available - detailX), height: infoHeight)
    let pixel = TiebaDesignSystem.Surface.hairline
    rowHairline.frame = CGRect(x: start, y: box.height - pixel, width: max(0, contentView.bounds.width - start), height: pixel)
  }

  func configure(forum: TiebaForumInfo, first: Bool, last: Bool) {
    contentView.backgroundColor = TiebaChromeTheme.current.cardSurface
    contentView.layer.cornerCurve = .continuous
    contentView.layer.cornerRadius = TiebaDesignSystem.Radius.card
    var corners: CACornerMask = []
    if first { corners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
    if last { corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
    contentView.layer.maskedCorners = corners
    forumID = forum.forumId
    signed = forum.isSign
    nameLabel.font = TiebaHomeRowMetrics.rowNameFont
    nameLabel.numberOfLines = 2
    nameLabel.text = TiebaSignCopy.forumDisplayName(forum.displayName)
    levelLabel.font = Self.levelFont
    levelLabel.text = "Lv.\(forum.levelId)"
    detailLabel.font = TiebaHomeRowMetrics.rowMetaFont
    let nickname = forum.levelName.trimmingCharacters(in: .whitespacesAndNewlines)
    detailLabel.text = !nickname.isEmpty ? nickname : (forum.memberCount > 0
      ? "\(TiebaForumFormat.count(forum.memberCount)) 人关注" : nil)
    detailLabel.isHidden = detailLabel.text == nil
    let levelColor: UIColor = forum.levelId >= 10 ? .systemOrange : (forum.levelId >= 4 ? .systemBlue : .systemTeal)
    levelLabel.backgroundColor = levelColor.withAlphaComponent(0.13)
    levelLabel.textColor = forum.levelId >= 10 ? TiebaHomeAccessibleColor.warning : TiebaHomeAccessibleColor.brandForeground
    levelLabel.isHidden = forum.levelId <= 0
    rowHairline.isHidden = last
    avatar.configure(url: TiebaSimpleRowParser.avatarURL(forum.avatar)?.absoluteString ?? "",
      initial: String(forum.displayName.prefix(1)))
    var spoken = [TiebaSignCopy.forumDisplayName(forum.displayName)]
    if forum.memberCount > 0 { spoken.append("\(forum.memberCount)人关注") }
    if forum.levelId > 0 { spoken.append("等级\(forum.levelId)") }
    if !nickname.isEmpty { spoken.append(nickname) }
    accessibilityLabel = spoken.joined(separator: "，")
    accessibilityHint = "打开贴吧"
  }

  func updateSigning(batch: Bool, busy: Bool, failed: Bool, success: Bool) {
    let signed = self.signed || success
    let title = signed ? "已签" : busy ? "签到中" : batch ? "批量中" : failed ? "重试" : "签到"
    let color = signed ? TiebaOKSignTheme.success : TiebaHomeAccessibleColor.brandForeground
    var config = UIButton.Configuration.plain()
    config.title = title
    config.baseForegroundColor = color
    config.image = signed ? UIImage(systemName: "checkmark.circle.fill") : nil
    config.imagePadding = 4
    config.showsActivityIndicator = !signed && busy && !batch
    config.background.backgroundColor = signed ? .clear : color.withAlphaComponent(0.10)
    config.background.backgroundInsets = .init(top: 6, leading: 0, bottom: 6, trailing: 0)
    config.cornerStyle = .capsule
    config.contentInsets = .init(top: 0, leading: 8, bottom: 0, trailing: 8)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { input in
      var output = input
      output.font = TiebaHomeRowMetrics.buttonFont
      output.foregroundColor = color
      return output
    }
    if signButton.configuration?.title != title { signButton.cancelTracking(with: nil) }
    signButton.configuration = config
    signButton.isEnabled = !signed && !busy && !batch
    signButton.alpha = 1
    accessibilityValue = title == "签到" ? "未签到" : (title == "重试" ? "待核对，可重试签到" : title)
    var actions = [UIAccessibilityCustomAction(name: "取消关注") { [weak self] _ in
      self?.onUnfollow?()
      return true
    }]
    if signButton.isEnabled {
      actions.insert(UIAccessibilityCustomAction(name: failed ? "重试签到" : "签到") { [weak self] _ in
        guard let self, self.signButton.isEnabled, let onSign = self.onSign else { return false }
        onSign()
        return true
      }, at: 0)
    }
    accessibilityCustomActions = actions
    setNeedsLayout()
  }

  override var isHighlighted: Bool {
    didSet { updateRowHighlight() }
  }

  /// 整行只用不透明语义底色响应按压，不调 alpha（避免影响模糊祖先与材质）；
  /// 签到按钮被跟踪时只让按钮自身改变，整行保持静止。
  private func updateRowHighlight() {
    let active = isHighlighted && !suppressRowHighlight
    contentView.backgroundColor = active ? TiebaListAppearance.insetSurface : TiebaChromeTheme.current.cardSurface
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    suppressRowHighlight = false
    contentView.backgroundColor = nil
    transform = .identity
    signButton.cancelTracking(with: nil)
    onSign = nil
    onUnfollow = nil
  }
}

extension TiebaHomeForumCell: UIContextMenuInteractionDelegate {
  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configurationForMenuAtLocation location: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard !signButton.frame.contains(location) else { return nil }
    let unfollow = onUnfollow
    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
      UIMenu(children: [
        UIAction(
          title: "取消关注",
          image: UIImage(systemName: "person.badge.minus"),
          attributes: .destructive
        ) { _ in unfollow?() }
      ])
    }
  }
}

// MARK: - 今日签到

final class TiebaHomeContextCell: UICollectionViewCell {
  static let reuseID = "TiebaHomeContextCell"
  var onSign: (() -> Void)?
  private let status = UILabel()
  private let action = TiebaHomeSignButton(type: .system)
  private let refreshButton = UIButton(type: .system)
  var onRetryRefresh: (() -> Void)?

  static func height(traits: UITraitCollection) -> CGFloat {
    traits.preferredContentSizeCategory.isAccessibilityCategory ? 88 : 44
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    status.adjustsFontSizeToFitWidth = true
    status.minimumScaleFactor = 0.72
    action.addAction(UIAction { [weak self] _ in self?.onSign?() }, for: .touchUpInside)
    contentView.addSubview(status)
    contentView.addSubview(action)
    refreshButton.addAction(UIAction { [weak self] _ in self?.onRetryRefresh?() }, for: .touchUpInside)
    contentView.addSubview(refreshButton)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layoutSubviews() {
    super.layoutSubviews()
    var box = contentView.bounds
    if !refreshButton.isHidden {
      box.size.height -= 44
      refreshButton.frame = CGRect(x: 0, y: box.maxY, width: box.width, height: 44)
    }
    let stacked = box.height > 44 && !action.isHidden
    let width = max(64, ceil(action.intrinsicContentSize.width))
    action.frame = CGRect(x: box.width - width, y: box.height - 44, width: width, height: 44)
    status.frame = CGRect(x: 0, y: 0, width: stacked || action.isHidden ? box.width : max(0, box.width - width - 8),
      height: stacked ? 44 : box.height)
  }

  func configure(forumCount: Int, signedCount: Int, failed: Int, isSigning: Bool, enabled: Bool, cancelling: Bool, refreshFailure: String?) {
    refreshButton.isHidden = refreshFailure == nil
    if let refreshFailure {
      refreshButton.setTitle(refreshFailure == "网络不可用" ? "网络不可用，重试刷新" : "刷新失败，重试", for: .normal)
      refreshButton.accessibilityLabel = "\(refreshFailure)，重新加载关注列表"
    }
    let complete = forumCount > 0 && signedCount == forumCount
    let retry = failed > 0 && !isSigning
    status.font = TiebaHomeRowMetrics.buttonFont
    status.textColor = complete ? TiebaOKSignTheme.success : TiebaHomeAccessibleColor.primaryText
    let count = "\(signedCount)/\(forumCount)"
    status.text = complete ? "✓ 今日已全签 \(count)" : "已签 \(count)" + (retry ? " · \(failed) 待重试" : "")
    action.isHidden = complete
    action.isEnabled = enabled && !(isSigning && cancelling) && !complete
    action.accessibilityHint = isSigning ? "当前请求结束后停止" : (retry ? "仅重试失败或未确认的吧" : "为尚未签到的吧签到")
    var config = UIButton.Configuration.plain()
    config.contentInsets = .zero
    config.title = isSigning ? (cancelling ? "正在取消" : "取消签到") : (retry ? "重试" : "一键签到")
    config.image = isSigning ? nil : UIImage(systemName: retry ? "arrow.clockwise" : "checkmark.seal.fill")
    config.imagePadding = 4
    config.baseForegroundColor = TiebaHomeAccessibleColor.brandForeground
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
      var result = attributes
      result.font = TiebaHomeRowMetrics.buttonFont
      return result
    }
    if action.configuration?.title != config.title { action.cancelTracking(with: nil) }
    action.configuration = config
    setNeedsLayout()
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
    56 + 2 * ceil(TiebaHomeRowMetrics.chipFont.lineHeight)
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

  private func rebuildPills(_ forums: [TiebaHomeViewController.RecentForum]) {
    pillsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    guard lastExpanded == true else { return }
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
  private let avatar = UIImageView()
  private let initial = UILabel()
  private let label = UILabel()

  override init(frame: CGRect) {
    super.init(frame: frame)
    initial.textAlignment = .center
    initial.font = .systemFont(ofSize: 19, weight: .semibold)
    avatar.contentMode = .scaleAspectFill
    for view in [initial, avatar] {
      view.layer.cornerRadius = 11
      view.layer.cornerCurve = .continuous
      view.clipsToBounds = true
    }
    label.textColor = TiebaHomeAccessibleColor.primaryText
    label.textAlignment = .center
    for view in [initial, avatar, label] { addSubview(view) }
    label.numberOfLines = 2
    widthAnchor.constraint(equalToConstant: 76).isActive = true
    isAccessibilityElement = true
    accessibilityTraits = .button
  }

  override var intrinsicContentSize: CGSize {
    CGSize(width: 76, height: TiebaHomeRecentCell.chipRowHeight())
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    avatar.frame = CGRect(x: bounds.midX - 25, y: 0, width: 50, height: 50)
    initial.frame = avatar.frame
    label.frame = CGRect(x: 0, y: 56, width: bounds.width, height: min(max(0, bounds.height - 56), ceil(label.sizeThatFits(CGSize(width: bounds.width, height: bounds.height)).height)))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func configure(name: String, avatar portrait: String) {
    label.text = name
    label.font = TiebaHomeRowMetrics.chipFont
    initial.text = String(name.prefix(1))
    TiebaForumAvatarView.styleInitial(initial, text: name)
    cancelRequest(for: avatar)
    avatar.image = nil
    initial.isHidden = false
    if let url = TiebaSimpleRowParser.avatarURL(portrait) {
      loadImage(with: TiebaNuke.secureURL(url),
        options: TiebaNuke.options(maxPixel: 50 * max(traitCollection.displayScale, 1)), into: avatar
      ) { [weak self] result in
        if case .success = result, self?.label.text == name { self?.initial.isHidden = true }
      }
    }
    accessibilityLabel = "进入\(TiebaSignCopy.forumDisplayName(name))"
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
        withDuration: TiebaReduceMotion.isEnabled ? 0 : 0.12, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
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

    contentView.addSubview(titleLabel)
    contentView.addSubview(countLabel)
    contentView.addSubview(sortButton)

    titleLabel.setContentHuggingPriority(.required, for: .horizontal)
    titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    sortButton.setContentCompressionResistancePriority(.required, for: .horizontal)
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
    config.baseForegroundColor = TiebaChromeTheme.current.selectedForeground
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
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
    ])

    func placeholder(_ width: CGFloat, _ height: CGFloat, radius: CGFloat = 4) -> UIView {
      let bone = makeBone(radius: radius)
      let preferred = bone.widthAnchor.constraint(equalToConstant: width)
      preferred.priority = .defaultHigh
      preferred.isActive = true
      bone.heightAnchor.constraint(equalToConstant: height).isActive = true
      return bone
    }
    func addRow(_ views: [UIView], height: CGFloat) {
      let row = UIStackView(arrangedSubviews: views)
      row.alignment = .center
      row.spacing = 12
      row.heightAnchor.constraint(equalToConstant: height).isActive = true
      stack.addArrangedSubview(row)
    }
    addRow([placeholder(144, 15), UIView(), placeholder(82, 15)], height: 44)
    addRow([placeholder(76, 16), UIView()], height: 52)
    let recent = (0..<5).map { _ -> UIView in
      let item = UIStackView(arrangedSubviews: [placeholder(50, 50, radius: 11), placeholder(44, 13)])
      item.axis = .vertical
      item.alignment = .center
      item.spacing = 6
      return item
    }
    addRow(recent, height: TiebaHomeRecentCell.chipRowHeight())
    addRow([placeholder(98, 16), UIView(), placeholder(60, 14)], height: 56)
    for index in 0..<5 {
      addRow([placeholder(48, 48, radius: 24), placeholder(index.isMultiple(of: 2) ? 132 : 108, 16),
        UIView(), placeholder(44, 14)], height: 74)
    }
    refreshColors()
  }

  private func refreshColors() {
    for bone in bones {
      bone.backgroundColor = .systemGray5
      bone.setShimmerHighlight(highlightColor)
      bone.refreshShimmerColors()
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

// 离开按钮即放弃本次按压，即使手指又移回也不提交。
class TiebaHomeSignButton: UIButton {
  var onTrackingChanged: ((Bool) -> Void)?

  override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
    let began = super.beginTracking(touch, with: event)
    if began { onTrackingChanged?(true) }
    return began
  }

  override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
    guard let touch, bounds.contains(touch.location(in: self)) else {
      cancelTracking(with: event)
      return
    }
    super.endTracking(touch, with: event)
    onTrackingChanged?(false)
  }

  override func cancelTracking(with event: UIEvent?) {
    super.cancelTracking(with: event)
    isHighlighted = false
    onTrackingChanged?(false)
  }

  override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
    guard bounds.contains(touch.location(in: self)) else {
      cancelTracking(with: event)
      return false
    }
    return super.continueTracking(touch, with: event)
  }
}

final class TiebaHomeCollectionView: UICollectionView {
  override func touchesShouldCancel(in view: UIView) -> Bool {
    view is TiebaHomeSignButton || super.touchesShouldCancel(in: view)
  }
}
