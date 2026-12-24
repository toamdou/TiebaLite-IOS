// TiebaHomeViewController 的第二片（由 TiebaHomeViewController.swift 拆出，逐字搬运；成员跨文件可见性只在确实被引用的那一处放宽）。

import UIKit

extension TiebaHomeViewController {
  func saveSortMode() {
    let key = Self.sortKey
    let value = sortMode.rawValue
    let previous = sortSaveTask
    // 排序偏好写盘不阻塞点击反馈；链式等待保证最后一版按点击顺序落盘。
    sortSaveTask = Task.detached(priority: .utility) {
      if let previous { await previous.value }
      try? TiebaKvStore.shared.set(key: key, value: value)
    }
  }
}

// MARK: - 列表代理

extension TiebaHomeViewController: UICollectionViewDelegate {
  /// 轻吸附：回落点已非常接近顶部/底部时收齐最后几十 pt，不做强分页。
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
    guard displayedForums.indices.contains(indexPath.item) else { return }
    TiebaSceneHaptics.fire("press")
    openForum(displayedForums[indexPath.item].forumName)
  }

  /// 首屏入场批次边界：首个布局趟里所有 willDisplay 走完（下个 runloop 清标志），
  /// 之后滚动回填的 cell 不再播入场。
  func collectionView(
    _ collectionView: UICollectionView,
    willDisplay cell: UICollectionViewCell,
    forItemAt indexPath: IndexPath
  ) {
    guard entrancePending, !entranceClearScheduled else { return }
    entranceClearScheduled = true
    DispatchQueue.main.async { [weak self] in
      self?.entrancePending = false
    }
  }
}

// MARK: - 吧单元格

final class TiebaHomeForumCell: UICollectionViewCell {
  static let reuseID = "TiebaHomeForumCell"

  var onUnfollow: (() -> Void)?

  private let card = UIView()
  /// 行底通栏发际线（扁平档用；单列时才是"行与行的分隔"，双列由网格间距分隔）。
  private let rowHairline = UIView()
  /// 34pt 吧徽（D2-1 行高 52pt：34 圆角 10 吧徽 + 15pt 吧名 + 12pt 副文）。
  private let avatar = TiebaForumAvatarView(size: 34)
  private let nameLabel = UILabel()
  private let metaLabel = UILabel()
  private let chip = UIView()
  private let chipStack = UIStackView()
  private let levelLabel = UILabel()
  private let checkIcon = UIImageView()
  private var textToChip: NSLayoutConstraint?
  private var textToEdge: NSLayoutConstraint?
  private var playedEntrance = false
  /// 卡面材质缓存：bounds/显示缩放/主题/外观档/圆角未变时不重复调用 applyTactileSurface
  ///（避免滚动/复用每次 layoutSubviews 重建阴影 path 与 CGColor）。
  private struct SurfaceKey: Equatable {
    var width: CGFloat
    var height: CGFloat
    var displayScale: CGFloat
    var isDark: Bool
    var contrast: UIAccessibilityContrast
    var isFlat: Bool
    var cornerRadius: CGFloat
    var themeBackground: UIColor

    static func == (lhs: SurfaceKey, rhs: SurfaceKey) -> Bool {
      lhs.width == rhs.width
        && lhs.height == rhs.height
        && lhs.displayScale == rhs.displayScale
        && lhs.isDark == rhs.isDark
        && lhs.contrast == rhs.contrast
        && lhs.isFlat == rhs.isFlat
        && lhs.cornerRadius == rhs.cornerRadius
        && lhs.themeBackground.isEqual(rhs.themeBackground)
    }
  }
  private var lastSurfaceKey: SurfaceKey?
  private var lastConfiguredFlat: Bool?
  private var lastConfiguredRadius: CGFloat?
  private var lastConfiguredSurfaceColor: UIColor?
  private var appliedTypographyGeneration: UInt64 = 0

  override init(frame: CGRect) {
    super.init(frame: frame)
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityCustomActions = [UIAccessibilityCustomAction(
      name: "取消关注"
    ) { [weak self] _ in
      guard let self, let onUnfollow = self.onUnfollow else { return false }
      onUnfollow()
      return true
    }]
    // 卡面几何/底色由外观档给（扁平档 = 无圆角、底色 = 页面底色，见 TiebaListAppearance）。
    card.layer.cornerRadius = TiebaListAppearance.surfaceRadius(TiebaDesignSystem.Radius.card)
    card.layer.cornerCurve = .continuous
    card.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(card)
    nameLabel.font = TiebaSimpleText.font(size: 15, weight: .semibold)
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.numberOfLines = 1
    // 计数（关注数）等宽数字：数值变化不左右抖。
    metaLabel.font = TiebaHomeAccessibleColor.tabular(12, .regular, .caption1)
    metaLabel.adjustsFontForContentSizeCategory = true
    metaLabel.textColor = TiebaHomeAccessibleColor.secondaryText
    // D2-6：等级数字等宽（tabular figures），换级不左右抖。
    levelLabel.font = TiebaHomeAccessibleColor.tabular(11, .semibold, .caption1)
    levelLabel.adjustsFontForContentSizeCategory = true
    appliedTypographyGeneration = TiebaTypography.generation
    checkIcon.contentMode = .center
    checkIcon.image = TiebaSymbols.image("checkmark", pointSize: 10, weight: .semibold)
    checkIcon.tintColor = .systemGreen
    let textColumn = UIStackView(arrangedSubviews: [nameLabel, metaLabel])
    textColumn.axis = .vertical
    textColumn.spacing = 2
    textColumn.translatesAutoresizingMaskIntoConstraints = false
    // 去掉灰绿方框：极细 6pt 低饱和胶囊，仅承载 Lv 数字。
    chip.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    chip.layer.cornerCurve = .continuous
    chip.translatesAutoresizingMaskIntoConstraints = false
    chipStack.axis = .horizontal
    chipStack.spacing = 2
    chipStack.alignment = .center
    chipStack.translatesAutoresizingMaskIntoConstraints = false
    chipStack.addArrangedSubview(levelLabel)
    chipStack.addArrangedSubview(checkIcon)
    chip.addSubview(chipStack)
    avatar.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(avatar)
    card.addSubview(textColumn)
    card.addSubview(chip)
    let toChip = textColumn.trailingAnchor.constraint(
      lessThanOrEqualTo: chip.leadingAnchor, constant: -8)
    let toEdge = textColumn.trailingAnchor.constraint(
      lessThanOrEqualTo: card.trailingAnchor, constant: -14)
    textToChip = toChip
    textToEdge = toEdge
    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      card.topAnchor.constraint(equalTo: contentView.topAnchor),
      card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      avatar.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
      avatar.centerYAnchor.constraint(equalTo: card.centerYAnchor),
      textColumn.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 10),
      textColumn.centerYAnchor.constraint(equalTo: card.centerYAnchor),
      toChip,
      chip.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
      chip.centerYAnchor.constraint(equalTo: card.centerYAnchor),
      chipStack.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 5),
      chipStack.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -5),
      chipStack.topAnchor.constraint(equalTo: chip.topAnchor, constant: 2),
      chipStack.bottomAnchor.constraint(equalTo: chip.bottomAnchor, constant: -2),
    ])
    card.addInteraction(UIContextMenuInteraction(delegate: self))
    rowHairline.isHidden = true
    // 裸 UIView 默认吃触摸：发际线叠在 card 之上，不关掉会吞掉行底 1px 带上的长按。
    rowHairline.isUserInteractionEnabled = false
    contentView.addSubview(rowHairline)
    registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
      UITraitDisplayScale.self,
      UITraitPreferredContentSizeCategory.self,
    ]) { (cell: TiebaHomeForumCell, _: UITraitCollection) in
      cell.lastSurfaceKey = nil
      cell.setNeedsLayout()
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let thickness = 1 / max(traitCollection.displayScale, 1)
    // insetGrouped 语义：发际线从文字列起点缩进（吧徽 38 + 左 14 + 间 10 ≈ 62pt），
    // 不再从屏幕左缘拉满一条"断线"。
    let indent: CGFloat = rowHairline.isHidden ? 0 : 58
    rowHairline.frame = CGRect(
      x: indent,
      y: bounds.height - thickness,
      width: max(bounds.width - indent, 0),
      height: thickness
    )
    let flat = TiebaListAppearance.isFlat
    let radius = TiebaListAppearance.surfaceRadius(TiebaDesignSystem.Radius.card)
    let key = SurfaceKey(
      width: bounds.width,
      height: bounds.height,
      displayScale: traitCollection.displayScale,
      isDark: traitCollection.userInterfaceStyle == .dark,
      contrast: traitCollection.accessibilityContrast,
      isFlat: flat,
      cornerRadius: radius,
      themeBackground: TiebaListAppearance.pageBackground
    )
    guard key != lastSurfaceKey else { return }
    lastSurfaceKey = key
    if flat == false {
      TiebaGlassContainerView.applyTactileSurface(
        to: card,
        cornerRadius: radius,
        elevation: .card,
        traits: traitCollection
      )
    } else {
      card.layer.borderWidth = 0
      card.layer.borderColor = nil
      card.layer.shadowOpacity = 0
      card.layer.shadowPath = nil
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// - Parameter showsHairline: 扁平档 + 单列时才画行底发际线（双列由 4pt 网格间距
  ///   分隔，画半宽线反而像断线）。
  /// 主题变化时由页面调用：清掉卡面/底色缓存，下一次布局与配置重新取色。
  func invalidateTheme() {
    lastSurfaceKey = nil
    lastConfiguredFlat = nil
    lastConfiguredRadius = nil
    lastConfiguredSurfaceColor = nil
    if TiebaListAppearance.isFlat {
      card.backgroundColor = TiebaListAppearance.rowSurface(card: .systemBackground)
    }
    setNeedsLayout()
  }

  func configure(forum: TiebaForumInfo, showsHairline: Bool) {
    let typographyGeneration = TiebaTypography.generation
    if appliedTypographyGeneration != typographyGeneration {
      appliedTypographyGeneration = typographyGeneration
      nameLabel.font = TiebaSimpleText.font(size: 15, weight: .semibold)
      metaLabel.font = TiebaHomeAccessibleColor.tabular(12, .regular, .caption1)
      levelLabel.font = TiebaHomeAccessibleColor.tabular(11, .semibold, .caption1)
    }
    let flat = TiebaListAppearance.isFlat
    let radius = TiebaListAppearance.surfaceRadius(TiebaDesignSystem.Radius.card)
    let surfaceColor = TiebaListAppearance.rowSurface(card: .systemBackground)
    // 外观档/圆角/主题底色变化才重写底色与圆角；同档复用时保留已应用的表层材质，
    // 让 layoutSubviews 的 SurfaceKey 命中缓存、不再重建阴影。
    if lastConfiguredFlat != flat || lastConfiguredRadius != radius
      || (flat && !(lastConfiguredSurfaceColor?.isEqual(surfaceColor) ?? false))
    {
      lastConfiguredFlat = flat
      lastConfiguredRadius = radius
      lastConfiguredSurfaceColor = surfaceColor
      if card.isOpaque != flat { card.isOpaque = flat }
      card.layer.cornerRadius = radius
      if flat {
        card.backgroundColor = surfaceColor
      } else {
        lastSurfaceKey = nil
      }
    }
    rowHairline.backgroundColor = .separator
    rowHairline.isHidden = !showsHairline
    avatar.configure(
      url: TiebaSimpleRowParser.avatarURL(forum.avatar)?.absoluteString ?? "",
      initial: forum.displayName.isEmpty ? "吧" : String(forum.displayName.prefix(1))
    )
    let accessibilityLayout = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    let lines = accessibilityLayout ? 2 : 1
    if nameLabel.numberOfLines != lines { nameLabel.numberOfLines = lines }
    nameLabel.text = "\(forum.displayName)吧"
    let memberText = forum.memberCount > 0 ? TiebaForumFormat.count(forum.memberCount) : nil
    metaLabel.text = memberText.map { "\($0) 关注" }
    metaLabel.isHidden = memberText == nil
    let wantChip = !accessibilityLayout
    if textToChip?.isActive != wantChip { textToChip?.isActive = wantChip }
    if textToEdge?.isActive != accessibilityLayout { textToEdge?.isActive = accessibilityLayout }
    levelLabel.text = forum.levelId > 0 ? "Lv.\(forum.levelId)" : nil
    levelLabel.textColor = TiebaHomeAccessibleColor.secondaryText
    checkIcon.isHidden = !forum.isSign
    chip.isHidden = accessibilityLayout || (forum.levelId <= 0 && forum.isSign == false)
    chip.backgroundColor = UIColor.tertiarySystemFill.withAlphaComponent(0.72)
    // 始终写入无障碍文案（不按当前 VoiceOver 开关分支）：使用中开启读屏后，
    // 已在屏上的复用行无需等下一次 configure 才能被正确朗读。
    var spoken: [String] = ["\(forum.displayName)吧"]
    if let memberText { spoken.append("\(memberText)关注") }
    if forum.levelId > 0 { spoken.append("等级\(forum.levelId)") }
    if forum.isSign { spoken.append("已签到") }
    accessibilityLabel = spoken.joined(separator: "，")
    accessibilityHint = "打开贴吧"
  }

  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      let apply = {
        self.card.alpha = self.isHighlighted ? 0.86 : 1
        self.card.transform = self.isHighlighted
          ? CGAffineTransform(scaleX: 0.975, y: 0.975)
          : .identity
      }
      guard TiebaMotionWiring.isPressFeedbackAnimated else {
        apply()
        return
      }
      TiebaMotionSpec.animate(
        .snappy,
        motion: {
          self.card.transform = self.isHighlighted
            ? CGAffineTransform(scaleX: 0.975, y: 0.975)
            : .identity
        },
        fade: { self.card.alpha = self.isHighlighted ? 0.86 : 1 }
      )
    }
  }

  /// 首屏入场（原 EntranceRow）：参数与其余三族共用 TiebaEntrance。
  func playEntrance(index: Int) {
    guard !playedEntrance else { return }
    playedEntrance = true
    TiebaEntrance.play(on: self, index: index)
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    // 复用复位是 TiebaEntrance 的明写契约：只清标记不清 layer 上的在途动画的话，
    // 首屏入场后立刻滚动，旧动画的 from 值（opacity 0 / y+12）会压住新行的内容。
    TiebaEntrance.cancel(on: self)
    playedEntrance = false
    alpha = 1
    transform = .identity
    card.layer.removeAllAnimations()
    card.alpha = 1
    card.transform = .identity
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

// MARK: - 最近访问药丸

final class TiebaHistoryPill: UIControl {
  private let surface = UIView()
  private let avatar = TiebaForumAvatarView(size: 20)
  private let label = UILabel()
  private var surfaceHeightConstraint: NSLayoutConstraint?

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    // 父级行高 44pt 承接命中；视觉胶囊仍保持 26pt 居中（Dynamic Type 下随行高放大）。
    surface.backgroundColor = .tertiarySystemFill
    surface.layer.cornerRadius = 13
    surface.layer.cornerCurve = .continuous
    surface.isUserInteractionEnabled = false
    label.font = TiebaSimpleText.font(size: 13, weight: .medium)
    label.adjustsFontForContentSizeCategory = true
    label.numberOfLines = 1
    let stack = UIStackView(arrangedSubviews: [avatar, label])
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = 6
    stack.isUserInteractionEnabled = false
    stack.translatesAutoresizingMaskIntoConstraints = false
    surface.addSubview(stack)
    addSubview(surface)
    surface.translatesAutoresizingMaskIntoConstraints = false
    let heightConstraint = surface.heightAnchor.constraint(equalToConstant: 26)
    surfaceHeightConstraint = heightConstraint
    NSLayoutConstraint.activate([
      surface.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      surface.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
      surface.centerYAnchor.constraint(equalTo: centerYAnchor),
      heightConstraint,
      stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 8),
      stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -10),
      stack.topAnchor.constraint(equalTo: surface.topAnchor),
      stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
      label.widthAnchor.constraint(lessThanOrEqualToConstant: 140),
    ])
    isAccessibilityElement = true
    accessibilityTraits = .button
  }

  /// 按当前字号更新视觉胶囊高度（默认 26pt，AX 下随行高增长）。
  func applyContentSizeMetrics() {
    label.font = TiebaSimpleText.font(size: 13, weight: .medium)
    let line = ceil(TiebaSimpleText.font(size: 13, weight: .medium).lineHeight)
    surfaceHeightConstraint?.constant = max(26, line + 10)
    setNeedsLayout()
  }

  /// 命中区至少 44pt（父行高 44pt 时垂直方向已满，这里兜底横向/字号更大时）。
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    let dx = max(44 - bounds.width, 0) / 2
    let dy = max(44 - bounds.height, 0) / 2
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    surface.layer.cornerRadius = surface.bounds.height / 2
  }

  func configure(name: String, avatar portrait: String) {
    label.text = name
    avatar.configure(
      url: TiebaSimpleRowParser.avatarURL(portrait)?.absoluteString ?? "",
      initial: name.isEmpty ? "吧" : String(name.prefix(1))
    )
    accessibilityLabel = "进入\(name)吧"
  }

  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      let apply = {
        self.alpha = self.isHighlighted ? 0.72 : 1
        self.transform = self.isHighlighted
          ? CGAffineTransform(scaleX: 0.96, y: 0.96)
          : .identity
      }
      guard TiebaMotionWiring.isPressFeedbackAnimated else {
        apply()
        return
      }
      TiebaMotionSpec.animate(
        .snappy,
        motion: {
          self.transform = self.isHighlighted
            ? CGAffineTransform(scaleX: 0.96, y: 0.96)
            : .identity
        },
        fade: { self.alpha = self.isHighlighted ? 0.72 : 1 }
      )
    }
  }
}

// MARK: - 状态列表项

/// 把 TiebaStateContentView 装成列表项的宿主 cell（报告 31 §一-1：空态/加载态是"列表里的一项"）。
/// 页面同时只存在一个状态项，所以状态视图实例由页面持有、这里只负责挂进来。
final class TiebaHomeStateCell: UICollectionViewCell {
  static let reuseID = "TiebaHomeStateCell"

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
  }
}

extension TiebaHomeViewController: UICollectionViewDelegateFlowLayout {
  /// 「最近访问」= 列表第一个可滚 Section Header：高度由登录态/偏好/折叠态派生；
  /// 0 = 不出现（原先固定占掉的 92pt 全部还给内容）。
  func collectionView(
    _ collectionView: UICollectionView,
    layout collectionViewLayout: UICollectionViewLayout,
    referenceSizeForHeaderInSection section: Int
  ) -> CGSize {
    let height = historyHeaderHeight
    guard height > 0 else { return .zero }
    return CGSize(width: collectionView.bounds.width, height: height)
  }

  /// 状态项高度 = 列表可见区高度（状态块因此在可见区居中，且列表仍可下拉刷新）；
  /// 吧卡片仍用 viewDidLayoutSubviews 算出的 itemSize。
  func collectionView(
    _ collectionView: UICollectionView,
    layout collectionViewLayout: UICollectionViewLayout,
    sizeForItemAt indexPath: IndexPath
  ) -> CGSize {
    guard dataSource?.itemIdentifier(for: indexPath) == Self.stateItemID else {
      return layout.itemSize
    }
    let inset = collectionView.adjustedContentInset
    let width = max(
      collectionView.bounds.width - layout.sectionInset.left - layout.sectionInset.right, 0
    )
    // 状态项占满可见区：扣掉列表 section 上下内白，否则内容比视口高 32pt，
    // 空/欢迎态静止时也能被多拖出一段（多余滚动 + 底部留白）。
    let sectionVertical = layout.sectionInset.top + layout.sectionInset.bottom
    let viewportHeight = max(
      collectionView.bounds.height - inset.top - inset.bottom - sectionVertical, 320
    )
    // 未登录欢迎区嵌在状态项里（内层已关滚动）：AX 大字号下让状态项随内容增高，
    // 由外层列表承接滚动，避免内容被裁掉。
    let height = isLoggedIn
      ? viewportHeight
      : max(viewportHeight, welcomeView.fittingHeight(forWidth: width))
    return CGSize(width: width, height: height)
  }
}

// MARK: - 最近访问 section header

/// 「最近访问」从"固定钉在顶栏下方、不可滚动的一整块"收编为列表第一个可滚
/// Section Header：标题行 28pt（13pt .semibold 次级标题 + 极简折叠 chevron），
/// 展开时再叠一条 30pt 横向吧胶囊行。高度由 TiebaHomeViewController.historyHeaderHeight
/// 统一给出（flow layout 代理），内部只负责摆内容。
final class TiebaHomeHistoryHeaderView: UICollectionReusableView {
  static let reuseID = "TiebaHomeHistoryHeaderView"

  var onToggle: (() -> Void)?
  var onOpenForum: ((String) -> Void)?

  private let titleLabel = UILabel()
  private let toggleButton = TiebaHomeHitButton(type: .system)
  private let pillsScroll = UIScrollView()
  private let pillsStack = UIStackView()
  /// iPad 可读宽度列：标题/折叠钮/最近访问胶囊与 700pt 居中列表列对齐。
  private let columnGuide = UILayoutGuide()
  /// 标题行/药丸行至少 44pt（HIG 最小命中）；AX 下按 13pt 实际行高继续放宽。
  private lazy var toggleHeightConstraint = toggleButton.heightAnchor.constraint(equalToConstant: 44)
  private lazy var pillsHeightConstraint = pillsScroll.heightAnchor.constraint(equalToConstant: 44)
  private var pillHeightConstraints: [NSLayoutConstraint] = []

  private static func titleLineHeight() -> CGFloat {
    ceil(TiebaSimpleText.font(size: 13, weight: .semibold).lineHeight)
  }

  private static func titleRowHeight() -> CGFloat {
    max(44, ceil(TiebaSimpleText.font(size: 13, weight: .semibold).lineHeight + 12.5))
  }

  private static func pillRowHeight() -> CGFloat {
    max(44, ceil(TiebaSimpleText.font(size: 13, weight: .medium).lineHeight + 14))
  }

  /// Section Header 高度（flow layout 代理消费）：默认字号下 44 / 92（两行各 44 命中），
  /// AX 随字号放大。
  static func height(expanded: Bool) -> CGFloat {
    let titleRow = titleRowHeight()
    guard expanded else { return titleRow }
    return max(92, ceil(titleRow + pillRowHeight() + 4))
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    titleLabel.text = "最近访问"
    titleLabel.font = TiebaSimpleText.font(size: 13, weight: .semibold)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = TiebaHomeAccessibleColor.secondaryText
    titleLabel.numberOfLines = 1
    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    addSubview(titleLabel)

    var toggle = UIButton.Configuration.plain()
    toggle.image = UIImage(systemName: "chevron.up")
    toggle.imagePadding = 3
    toggle.baseForegroundColor = TiebaHomeAccessibleColor.brandForeground
    toggle.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 8, bottom: 2, trailing: 10)
    toggle.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = TiebaSimpleText.font(size: 13, weight: .semibold)
      return outgoing
    }
    toggleButton.configuration = toggle
    toggleButton.addAction(UIAction { [weak self] _ in self?.onToggle?() }, for: .touchUpInside)
    // 无障碍：按钮是纯图标 + 动态标题，补 label/trait（VoiceOver 读"展开/收起最近访问"）。
    toggleButton.accessibilityLabel = "展开最近访问"
    toggleButton.accessibilityTraits = .button
    toggleButton.translatesAutoresizingMaskIntoConstraints = false
    addSubview(toggleButton)

    pillsScroll.showsHorizontalScrollIndicator = false
    pillsScroll.contentInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
    pillsScroll.clipsToBounds = true
    pillsScroll.translatesAutoresizingMaskIntoConstraints = false
    pillsStack.axis = .horizontal
    pillsStack.spacing = 8
    pillsStack.alignment = .center
    pillsStack.translatesAutoresizingMaskIntoConstraints = false
    pillsScroll.addSubview(pillsStack)
    addSubview(pillsScroll)
    addLayoutGuide(columnGuide)
    let columnFill = columnGuide.widthAnchor.constraint(equalTo: widthAnchor)
    columnFill.priority = UILayoutPriority(999)

    NSLayoutConstraint.activate([
      columnGuide.centerXAnchor.constraint(equalTo: centerXAnchor),
      columnGuide.topAnchor.constraint(equalTo: topAnchor),
      columnGuide.bottomAnchor.constraint(equalTo: bottomAnchor),
      columnGuide.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
      columnGuide.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
      columnGuide.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth),
      columnFill,
      titleLabel.leadingAnchor.constraint(equalTo: columnGuide.leadingAnchor, constant: 16),
      titleLabel.centerYAnchor.constraint(equalTo: toggleButton.centerYAnchor),
      toggleButton.trailingAnchor.constraint(equalTo: columnGuide.trailingAnchor, constant: -6),
      toggleButton.topAnchor.constraint(equalTo: topAnchor),
      toggleHeightConstraint,
      titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: toggleButton.leadingAnchor, constant: -4),
      pillsScroll.leadingAnchor.constraint(equalTo: columnGuide.leadingAnchor),
      pillsScroll.trailingAnchor.constraint(equalTo: columnGuide.trailingAnchor),
      pillsScroll.topAnchor.constraint(equalTo: toggleButton.bottomAnchor, constant: 1),
      pillsHeightConstraint,
      pillsStack.leadingAnchor.constraint(equalTo: pillsScroll.contentLayoutGuide.leadingAnchor),
      pillsStack.trailingAnchor.constraint(equalTo: pillsScroll.contentLayoutGuide.trailingAnchor),
      pillsStack.topAnchor.constraint(equalTo: pillsScroll.contentLayoutGuide.topAnchor),
      pillsStack.bottomAnchor.constraint(equalTo: pillsScroll.contentLayoutGuide.bottomAnchor),
    ])
    applyContentSizeMetrics()
    // Dynamic Type 变化：行高约束就地重算（列表由页面统一 invalidateLayout 触发）。
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (view: Self, _: UITraitCollection) in
      view.applyContentSizeMetrics()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var lastExpandedState: Bool?
  private var lastForumSignature: [String] = []
  private static let chevronUpIcon = UIImage(systemName: "chevron.up")
  private static let chevronDownIcon = UIImage(systemName: "chevron.down")

  func configure(recentForums: [TiebaHomeViewController.RecentForum], expanded: Bool) {
    pillsScroll.isHidden = expanded == false
    if lastExpandedState != expanded {
      lastExpandedState = expanded
      var toggle = toggleButton.configuration ?? .plain()
      toggle.image = expanded ? Self.chevronUpIcon : Self.chevronDownIcon
      toggle.title = expanded ? "收起" : "展开"
      toggleButton.configuration = toggle
      toggleButton.accessibilityLabel = expanded ? "收起最近访问" : "展开最近访问"
    }
    let signature = recentForums.map { "\($0.forumName)|\($0.avatar)" }
    if signature != lastForumSignature {
      lastForumSignature = signature
      pillsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
      pillHeightConstraints.removeAll()
      let pillHeight = Self.pillRowHeight()
      for forum in recentForums {
        let pill = TiebaHistoryPill()
        pill.configure(name: forum.forumName, avatar: forum.avatar)
        pill.addAction(UIAction { [weak self] _ in
          self?.onOpenForum?(forum.forumName)
        }, for: .touchUpInside)
        let pillHeightConstraint = pill.heightAnchor.constraint(equalToConstant: pillHeight)
        pillHeightConstraint.isActive = true
        pillHeightConstraints.append(pillHeightConstraint)
        pillsStack.addArrangedSubview(pill)
      }
    }
    applyTypography()
    applyContentSizeMetrics()
  }

  /// 应用内字号变化后重刷标题与折叠按钮字体（内置字体不随 TiebaSimpleText 自动重算）。
  private func applyTypography() {
    titleLabel.font = TiebaSimpleText.font(size: 13, weight: .semibold)
    var toggle = toggleButton.configuration ?? .plain()
    toggle.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = TiebaSimpleText.font(size: 13, weight: .semibold)
      return outgoing
    }
    toggleButton.configuration = toggle
  }

  /// 按当前字号重算标题行/药丸行高度（含已生成的胶囊高度与视觉胶囊高度）。
  private func applyContentSizeMetrics() {
    toggleHeightConstraint.constant = Self.titleRowHeight()
    pillsHeightConstraint.constant = Self.pillRowHeight()
    for constraint in pillHeightConstraints {
      constraint.constant = Self.pillRowHeight()
    }
    for case let pill as TiebaHistoryPill in pillsStack.arrangedSubviews {
      pill.applyContentSizeMetrics()
    }
    setNeedsLayout()
  }
}

/// 命中区至少 44×44 的按钮（视觉尺寸不变，透明扩展命中）。
final class TiebaHomeHitButton: UIButton {
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    let dx = max(44 - bounds.width, 0) / 2
    let dy = max(44 - bounds.height, 0) / 2
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }
}
