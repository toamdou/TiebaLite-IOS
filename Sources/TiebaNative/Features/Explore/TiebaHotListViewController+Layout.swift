// TiebaHotListViewController 的 布局/视图装配 分片（由 TiebaHotListViewController.swift 逐字拆出，行为与原实现完全一致）。
// 拆分纪律：只搬方法/嵌套类型；跨文件访问的 private 成员已放宽为 internal。
import UIKit

extension TiebaHotListViewController {

  func applyInsets() {
    let top = max(view.safeAreaInsets.top, chromeTopInset) + TiebaExploreSurface.pageTopInset
    let bottom = view.safeAreaInsets.bottom + TiebaExploreSurface.pageBottomExtra
    // 骨架与列表同列：iPad 居中列（≤700pt）时左右留白同步加列外边距。
    let width = collectionView.bounds.width > 0 ? collectionView.bounds.width : view.bounds.width
    let columnInset = max((width - TiebaHotMetrics.maxContentWidth) / 2, 0)
    // 布局趟/安全区回调会反复进来：值没变时不再写 contentInset（避免触发多余滚动/布局事务）。
    if abs(top - lastAppliedInsetsTop) < 0.01,
      abs(bottom - lastAppliedInsetsBottom) < 0.01,
      abs(columnInset - lastAppliedColumnInset) < 0.01
    {
      return
    }
    lastAppliedInsetsTop = top
    lastAppliedInsetsBottom = bottom
    lastAppliedColumnInset = columnInset
    collectionView.contentInset.top = top
    collectionView.contentInset.bottom = bottom
    let indicatorInsets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
    if collectionView.verticalScrollIndicatorInsets != indicatorInsets {
      collectionView.verticalScrollIndicatorInsets = indicatorInsets
    }
    stateView.skeletonInsets = UIEdgeInsets(
      top: top, left: 16 + columnInset, bottom: 0, right: 16 + columnInset
    )
  }

  // MARK: - 布局

  /// 单列内容行：全宽 systemBackground 行 + 16pt 内白 + 底部 1 物理像素 hairline，
  /// 不再用带外边距的灰白大卡。行高/页头/页脚仍自撑。
  func makeLayout() -> UICollectionViewCompositionalLayout {
    let configuration = UICollectionViewCompositionalLayoutConfiguration()
    configuration.interSectionSpacing = 0
    return UICollectionViewCompositionalLayout(sectionProvider: { _, environment in
      // iPad 可读宽度：内容列不超过 700pt 并居中（iPhone 上列外边距为 0）。
      let containerWidth = environment.container.effectiveContentSize.width
      let columnInset = max((containerWidth - TiebaHotMetrics.maxContentWidth) / 2, 0)
      let itemSize = NSCollectionLayoutSize(
        widthDimension: .fractionalWidth(1),
        heightDimension: .estimated(150)
      )
      let item = NSCollectionLayoutItem(layoutSize: itemSize)
      let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
      let section = NSCollectionLayoutSection(group: group)
      section.interGroupSpacing = 0
      section.contentInsets = NSDirectionalEdgeInsets(
        top: 0, leading: columnInset, bottom: 0, trailing: columnInset
      )
      section.boundarySupplementaryItems = [
        NSCollectionLayoutBoundarySupplementaryItem(
          layoutSize: NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1),
            heightDimension: .estimated(128)
          ),
          elementKind: UICollectionView.elementKindSectionHeader,
          alignment: .top
        ),
        NSCollectionLayoutBoundarySupplementaryItem(
          layoutSize: NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1),
            heightDimension: .estimated(44)
          ),
          elementKind: UICollectionView.elementKindSectionFooter,
          alignment: .bottom
        ),
      ]
      return section
    }, configuration: configuration)
  }
}

// MARK: - 行

/// 热榜内容行（旧实现 renderHotItem 的 UIKit 直译）：
/// 排名列（38pt 宽、22pt heavy 数字、前三名小色块）+ 正文列（paddingLeft 10）：
/// 标题两行 → 作者行（18pt 圆头像 + 昵称 + 吧名 chip）→ 操作行（回复/赞 +
/// 火焰热度）；全宽 systemBackground、padding 16、底部 hairline，高度自撑。
final class TiebaHotListCell: UICollectionViewCell {
  static let reuseIdentifier = "TiebaHotListCell"
  /// 行高缓存：键 = 内容指纹 + 宽度 + Dynamic Type + 应用字号世代。
  /// 自撑行在滚动/复用时不再每次都跑 systemLayoutSizeFitting（TextKit 自动布局昂贵）。
  private static let heightCache = TiebaMutex<[String: CGFloat]>([:])
  private var heightCacheBaseKey = ""

  /// 热榜前三名排名色：只保留单一语义色（红/橙/琥珀），不再给排名数字垫底色。
  static let topColors: [UIColor] = [
    TiebaExploreSurface.readableLiked,
    TiebaExploreSurface.readableWarning,
    TiebaHotMetrics.thirdRankColor,
  ]

  let cardView = UIView()
  let rowHairline = UIView()
  var rowHairlineHeight: NSLayoutConstraint?
  let rankBadge = UIView()
  let rankLabel = UILabel()
  let titleLabel = UILabel()
  /// 18pt 作者头像：复用吧三页的 TiebaForumAvatarView（Nuke + 首字兜底、
  /// 换图取消在途请求）。
  let avatarView = TiebaForumAvatarView(size: TiebaHotMetrics.avatarSize)
  let authorLabel = UILabel()
  let dotLabel = UILabel()
  let forumChip = UIView()
  let forumLabel = UILabel()
  let replyIcon = UIImageView()
  let replyLabel = UILabel()
  let agreeIcon = UIImageView()
  let agreeLabel = UILabel()
  let flameIcon = UIImageView()
  let hotLabel = UILabel()

  var rankColor: UIColor = TiebaExploreSurface.readableSecondary

  override init(frame: CGRect) {
    super.init(frame: frame)
    isAccessibilityElement = true
    accessibilityTraits = .button
    let palette = TiebaHotMetrics.palette
    let fonts = TiebaHotMetrics.fonts

    cardView.backgroundColor = palette.card
    cardView.isOpaque = true
    cardView.layer.cornerRadius = 0
    cardView.layer.borderWidth = 0
    rowHairline.backgroundColor = palette.separator.withAlphaComponent(0.55)

    rankBadge.layer.cornerRadius = TiebaDesignSystem.Radius.media
    rankBadge.layer.cornerCurve = .continuous
    // 排名只保留等宽数字本身：去掉旧 Top3 彩色圆底（冲突底色）。
    rankBadge.backgroundColor = .clear
    rankLabel.font = fonts.rank
    rankLabel.adjustsFontForContentSizeCategory = true
    rankLabel.textAlignment = .center
    rankLabel.adjustsFontSizeToFitWidth = true
    rankLabel.minimumScaleFactor = 0.7
    rankBadge.addSubview(rankLabel)

    titleLabel.font = fonts.title

    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = palette.text
    titleLabel.numberOfLines = 2
    titleLabel.lineBreakMode = .byTruncatingTail

    authorLabel.font = fonts.author

    authorLabel.adjustsFontForContentSizeCategory = true
    authorLabel.textColor = palette.textSecondary
    authorLabel.numberOfLines = 1
    authorLabel.lineBreakMode = .byTruncatingTail
    // 昵称弹性压缩：空间不够时先让昵称截断，别再写死 80pt 上限。
    authorLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    authorLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
    dotLabel.text = "·"
    dotLabel.font = fonts.author
    dotLabel.adjustsFontForContentSizeCategory = true
    dotLabel.textColor = palette.textTertiary

    forumChip.backgroundColor = palette.placeholder
    forumChip.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    forumChip.layer.cornerCurve = .continuous
    forumLabel.font = fonts.forum
    forumLabel.adjustsFontForContentSizeCategory = true
    forumLabel.textColor = palette.textSecondary
    forumLabel.numberOfLines = 1
    forumLabel.lineBreakMode = .byTruncatingTail
    // chip 按内容收窄贴左，多余宽度交给尾部 spacer（不再拉成 140pt 灰条）。
    forumLabel.setContentHuggingPriority(.required, for: .horizontal)
    forumLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    forumChip.setContentHuggingPriority(.required, for: .horizontal)
    forumChip.addSubview(forumLabel)

    configureActionIcon(replyIcon, systemImage: "bubble.left")
    configureActionIcon(agreeIcon, systemImage: "hand.thumbsup")
    configureActionIcon(flameIcon, systemImage: "flame")
    flameIcon.tintColor = palette.warning
    replyLabel.font = fonts.action
    replyLabel.adjustsFontForContentSizeCategory = true
    agreeLabel.font = fonts.action
    agreeLabel.adjustsFontForContentSizeCategory = true
    replyLabel.textColor = palette.textTertiary
    agreeLabel.textColor = palette.textTertiary
    hotLabel.font = fonts.hot
    hotLabel.adjustsFontForContentSizeCategory = true
    hotLabel.textColor = palette.warning
    replyIcon.tintColor = palette.textTertiary
    agreeIcon.tintColor = palette.textTertiary

    let metaSpacer = UIView()
    metaSpacer.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
    metaSpacer.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
    let metaRow = UIStackView(arrangedSubviews: [avatarView, authorLabel, dotLabel, forumChip, metaSpacer])
    metaRow.axis = .horizontal
    metaRow.alignment = .center
    metaRow.spacing = 6
    let spacer = UIView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let actionRow = UIStackView(arrangedSubviews: [
      replyIcon, replyLabel, agreeIcon, agreeLabel, spacer, flameIcon, hotLabel,
    ])
    actionRow.axis = .horizontal
    actionRow.alignment = .center
    actionRow.spacing = 5
    // 计数与下一个图标 17pt（旧实现：行间距 5 + hotActionText 右边距 12）、
    // 火焰与热度值 8pt（gap 5 + hotHotNumWrap gap 3）。
    actionRow.setCustomSpacing(17, after: replyLabel)
    actionRow.setCustomSpacing(17, after: agreeLabel)
    actionRow.setCustomSpacing(8, after: flameIcon)

    let body = UIStackView(arrangedSubviews: [titleLabel, metaRow, actionRow])
    body.axis = .vertical
    body.alignment = .fill
    body.spacing = 9 // 标题 / meta / 操作区三级留白

    for view in [cardView, rowHairline, rankBadge, body, avatarView, forumChip] as [UIView] {
      view.translatesAutoresizingMaskIntoConstraints = false
    }
    for view in [rankLabel, forumLabel] as [UIView] {
      view.translatesAutoresizingMaskIntoConstraints = false
    }
    contentView.addSubview(cardView)
    contentView.addSubview(rowHairline)
    cardView.addSubview(rankBadge)
    cardView.addSubview(body)
    let hairlineHeight = rowHairline.heightAnchor.constraint(
      equalToConstant: 1 / max(traitCollection.displayScale, 1)
    )
    rowHairlineHeight = hairlineHeight

    NSLayoutConstraint.activate([
      rowHairline.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaHotMetrics.hotCardPadding),
      rowHairline.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaHotMetrics.hotCardPadding),
      rowHairline.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      hairlineHeight,
      // 全宽内容行；内容左右留白由 body/rankBadge 的 16pt 承担。
      cardView.leadingAnchor.constraint(
        equalTo: contentView.leadingAnchor, constant: TiebaHotMetrics.hotCardMarginH),
      cardView.trailingAnchor.constraint(
        equalTo: contentView.trailingAnchor, constant: -TiebaHotMetrics.hotCardMarginH),
      cardView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaHotMetrics.hotCardMarginV),
      cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaHotMetrics.hotCardMarginV),

      // hotRankBadge：宽 38、顶部对齐（paddingTop 2）、圆角 10
      rankBadge.leadingAnchor.constraint(
        equalTo: cardView.leadingAnchor, constant: TiebaHotMetrics.hotCardPadding),
      rankBadge.topAnchor.constraint(equalTo: cardView.topAnchor, constant: TiebaHotMetrics.hotCardPadding),
      rankBadge.widthAnchor.constraint(equalToConstant: TiebaHotMetrics.rankColumnWidth),
      rankLabel.topAnchor.constraint(equalTo: rankBadge.topAnchor, constant: 2),
      rankLabel.leadingAnchor.constraint(equalTo: rankBadge.leadingAnchor),
      rankLabel.trailingAnchor.constraint(equalTo: rankBadge.trailingAnchor),
      rankLabel.bottomAnchor.constraint(equalTo: rankBadge.bottomAnchor),
      rankBadge.bottomAnchor.constraint(
        lessThanOrEqualTo: cardView.bottomAnchor, constant: -TiebaHotMetrics.hotCardPadding),

      // hotCardBody：flex 1 + paddingLeft 10；卡片 padding 16
      body.leadingAnchor.constraint(equalTo: rankBadge.trailingAnchor, constant: TiebaHotMetrics.bodyIndent),
      body.trailingAnchor.constraint(
        equalTo: cardView.trailingAnchor, constant: -TiebaHotMetrics.hotCardPadding),
      body.topAnchor.constraint(equalTo: cardView.topAnchor, constant: TiebaHotMetrics.hotCardPadding),
      body.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -TiebaHotMetrics.hotCardPadding),

      // 昵称不再写死 maxWidth: 80：让吧名 chip 与昵称按内容弹性压缩。
      // hotForumChip：paddingH 8 / paddingV 3
      forumLabel.leadingAnchor.constraint(equalTo: forumChip.leadingAnchor, constant: 8),
      forumLabel.trailingAnchor.constraint(equalTo: forumChip.trailingAnchor, constant: -8),
      forumLabel.topAnchor.constraint(equalTo: forumChip.topAnchor, constant: 3),
      forumLabel.bottomAnchor.constraint(equalTo: forumChip.bottomAnchor, constant: -3),
      forumChip.widthAnchor.constraint(lessThanOrEqualToConstant: 140),

      replyIcon.widthAnchor.constraint(equalToConstant: TiebaHotMetrics.iconSize),
      replyIcon.heightAnchor.constraint(equalToConstant: TiebaHotMetrics.iconSize),
      agreeIcon.widthAnchor.constraint(equalToConstant: TiebaHotMetrics.iconSize),
      agreeIcon.heightAnchor.constraint(equalToConstant: TiebaHotMetrics.iconSize),
      flameIcon.widthAnchor.constraint(equalToConstant: TiebaHotMetrics.iconSize),
      flameIcon.heightAnchor.constraint(equalToConstant: TiebaHotMetrics.iconSize),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func prepareForReuse() {
    super.prepareForReuse()
    // 首屏入场动画可能还在飞就滚出屏：复位动画态，避免复用到新行时闪一下。
    TiebaEntrance.cancel(on: self)
    titleLabel.text = nil
    authorLabel.text = nil
    forumLabel.text = nil
    isHighlighted = false
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let expectedHeight = 1 / max(traitCollection.displayScale, 1)
    if let h = rowHairlineHeight, abs(h.constant - expectedHeight) > 0.01 {
      h.constant = expectedHeight
    }
  }

  func configure(rank: Int, thread: TiebaFeedAPI.Hot.Thread) {
    let palette = TiebaHotMetrics.palette
    let fonts = TiebaHotMetrics.fonts
    // 字体在 configure 时按当前字号档/主题重取：cell 会被复用，只在 init 取一次
    // 会在 Dynamic Type / 换主题后留下旧字号/旧色（行高缓存却按新档算，文字被裁）。
    rankLabel.font = fonts.rank
    titleLabel.font = fonts.title
    authorLabel.font = fonts.author
    dotLabel.font = fonts.author
    forumLabel.font = fonts.forum
    replyLabel.font = fonts.action
    agreeLabel.font = fonts.action
    hotLabel.font = fonts.hot
    titleLabel.textColor = palette.text
    authorLabel.textColor = palette.textSecondary
    dotLabel.textColor = palette.textTertiary
    forumLabel.textColor = palette.textSecondary
    replyLabel.textColor = palette.textTertiary
    agreeLabel.textColor = palette.textTertiary
    replyIcon.tintColor = palette.textTertiary
    agreeIcon.tintColor = palette.textTertiary
    titleLabel.numberOfLines = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 0 : 2
    cardView.backgroundColor = palette.card
    cardView.layer.cornerRadius = 0
    cardView.layer.borderWidth = 0
    rowHairline.backgroundColor = palette.separator.withAlphaComponent(0.55)
    let item = thread.item
    // 标题/作者/吧名的有无决定换行与行高；rank/计数不影响高度，不入键。
    heightCacheBaseKey = "\(item.id)|\(item.title)|\(item.authorName.isEmpty ? 0 : 1)|\(item.forumName.isEmpty ? 0 : 1)"
    rankColor = rank <= 3 ? Self.topColors[rank - 1] : palette.textTertiary
    rankLabel.text = "\(rank)"
    rankLabel.textColor = rankColor
    rankBadge.backgroundColor = .clear

    titleLabel.text = item.title
    let author = item.authorNameShow.isEmpty ? item.authorName : item.authorNameShow
    authorLabel.text = author.isEmpty ? "吧友" : author
    avatarView.configure(
      url: TiebaSimpleRowParser.avatarURL(item.authorPortrait)?.absoluteString ?? "",
      initial: author.isEmpty ? "吧" : author
    )
    forumLabel.text = item.forumName
    forumChip.isHidden = item.forumName.isEmpty
    dotLabel.isHidden = item.forumName.isEmpty
    forumChip.backgroundColor = palette.placeholder

    replyLabel.text = TiebaForumFormat.count(item.replyNum)
    agreeLabel.text = TiebaForumFormat.count(thread.agreeNum)
    hotLabel.text = TiebaForumFormat.count(thread.hotNum)
    hotLabel.textColor = palette.warning
    flameIcon.tintColor = palette.warning

    // 始终写入无障碍文案（不按当前 VoiceOver 开关分支）：使用中开启读屏后，
    // 已在屏上的复用行无需等下一次 configure 才能被正确朗读。
    accessibilityLabel = [
      "第\(rank)名", titleLabel.text ?? "", authorLabel.text ?? "",
      item.forumName.isEmpty ? "" : "\(item.forumName)吧",
      "回复\(replyLabel.text ?? "")", "赞\(agreeLabel.text ?? "")",
      "热度\(hotLabel.text ?? "")",
    ].filter { !$0.isEmpty }.joined(separator: "，")
    accessibilityHint = "打开帖子"
  }

  /// 按压态（旧实现 pressed：opacity 0.9 + scale 0.98）。
  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      let apply = {
        self.cardView.alpha = self.isHighlighted ? 0.86 : 1
        self.cardView.transform = self.isHighlighted
          ? CGAffineTransform(scaleX: 0.98, y: 0.98)
          : .identity
      }
      guard !TiebaReduceMotion.isEnabled else {
        apply()
        return
      }
      TiebaAnimation.animate(
        curve: .easeOut,
        duration: TiebaAnimationDuration.microFeedback,
        options: [.beginFromCurrentState, .allowUserInteraction],
        animations: apply
      )
    }
  }

  override func preferredLayoutAttributesFitting(
    _ layoutAttributes: UICollectionViewLayoutAttributes
  ) -> UICollectionViewLayoutAttributes {
    let width = layoutAttributes.size.width
    let key = "\(heightCacheBaseKey)|\(Int(width.rounded()))|\(traitCollection.preferredContentSizeCategory.rawValue)|\(TiebaTypography.generation)"
    if let cached = Self.heightCache.withLock({ $0[key] }) {
      layoutAttributes.size = CGSize(width: width, height: cached)
      return layoutAttributes
    }
    let size = contentView.systemLayoutSizeFitting(
      CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    )
    let height = ceil(size.height)
    Self.heightCache.withLock { cache in
      if cache.count > 800 { cache.removeAll(keepingCapacity: true) }
      cache[key] = height
    }
    layoutAttributes.size = CGSize(width: width, height: height)
    return layoutAttributes
  }

  func configureActionIcon(_ imageView: UIImageView, systemImage: String) {
    imageView.image = UIImage(
      systemName: systemImage,
      withConfiguration: UIImage.SymbolConfiguration(pointSize: TiebaHotMetrics.iconSize, weight: .regular)
    )
    imageView.contentMode = .scaleAspectFit
  }
}
/// 热榜行/页头共用的几何与字号（对齐旧实现的字号档与 18pt 头像）。
private enum TiebaHotMetrics {
  static let cardRadius: CGFloat = TiebaExploreSurface.cardRadius
  /// iPad 可读宽度：内容列最大 700pt，居中。
  static let maxContentWidth: CGFloat = 700
  static let avatarSize: CGFloat = 18
  static let iconSize: CGFloat = 13
  static let hotCardMarginH: CGFloat = 0
  static let hotCardMarginV: CGFloat = 0
  static let hotCardPadding: CGFloat = 16
  static let rankColumnWidth: CGFloat = 38
  static let bodyIndent: CGFloat = 10

  /// 计算属性（不是 static let）：static let 会在进程内首次访问时把六个字号档解析死，
  /// 之后改 Dynamic Type 新建的 cell 仍拿旧档字体。按字号 generation 缓存结果，
  /// 稳定期每次 configure 不再重复取六次字体。
  nonisolated(unsafe) private static var cachedFonts: (generation: UInt64, value: Fonts)?
  static var fonts: Fonts {
    let generation = TiebaTypography.generation
    if let cached = cachedFonts, cached.generation == generation {
      return cached.value
    }
    let value = Fonts()
    cachedFonts = (generation, value)
    return value
  }

  /// 与动态流同源的纯 systemBackground 内容面（chrome 玻璃不进入列表）。
  static var palette: TiebaFeedRowPalette {
    TiebaExploreSurface.palette()
  }

  /// 字号 = **界面级**（界面字号 × 系统 Dynamic Type）。style 参数保留在签名上
  /// 只为不动 6 个调用点的实参顺序；缩放统一走 TiebaSimpleText（全仓唯一换算）。
  static func font(_ size: CGFloat, _ weight: UIFont.Weight, _ style: UIFont.TextStyle) -> UIFont {
    _ = style
    return TiebaSimpleText.font(size: size, weight: weight)
  }

  struct Fonts {
    // 排名 20pt .bold 等宽（原 22pt heavy），12.5/11.5 非标字号收敛到 13/12。
    let rank = TiebaHotMetrics.monoFont(20, .bold)
    let title = TiebaHotMetrics.font(17, .semibold, .headline)
    let author = TiebaHotMetrics.font(13, .medium, .footnote)
    let forum = TiebaHotMetrics.font(12, .medium, .caption1)
    let action = TiebaHotMetrics.monoFont(12, .regular)
    let hot = TiebaHotMetrics.monoFont(12, .bold)
  }

  /// 第三名琥珀色（比 warning 更沉一档，避免和橙、黄一起变成彩虹）。
  static let thirdRankColor = UIColor { trait in
    if trait.userInterfaceStyle == .dark {
      return trait.accessibilityContrast == .high
        ? UIColor(red: 1.0, green: 0.88, blue: 0.62, alpha: 1)
        : UIColor(red: 1.0, green: 0.78, blue: 0.42, alpha: 1)
    }
    return trait.accessibilityContrast == .high
      ? UIColor(red: 0.44, green: 0.28, blue: 0.0, alpha: 1)
      : UIColor(red: 0.66, green: 0.42, blue: 0.0, alpha: 1)
  }

  /// 等宽数字字体（D2-6）：套用 TitiebaSimpleText 的应用内字号 × Dynamic Type
  /// 之后，再给描述符加 kMonospacedNumbersSelector —— 计数/排名纵向对齐不抖动。
  static func monoFont(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
    let base = TiebaSimpleText.font(size: size, weight: weight)
    let descriptor = base.fontDescriptor.addingAttributes([
      .featureSettings: [[
        UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
        UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector,
      ]]
    ])
    return UIFont(descriptor: descriptor, size: base.pointSize)
  }
}
// MARK: - 页头（热门话题 + 分类）

/// 热榜页头（旧实现的 ListHeader：重载行 → 热门话题 →
/// 分类 Tab → 「排名按热度计算」提示）。旧实现侧横向滚动区各自带 14pt 内白与
/// 16pt 标题内白，这里逐项复刻；容器自撑高度（preferredLayoutAttributesFitting）。
final class TiebaHotHeaderView: UICollectionReusableView {
  static let reuseIdentifier = "TiebaHotHeaderView"
  private static let heightCache = TiebaMutex<[String: CGFloat]>([:])
  private var topicEntries: [(topic: TiebaFeedAPI.Hot.Topic, chip: TiebaHotTopicChip)] = []
  private var tabTitles: [String] = []
  private var lastChipTint: UIColor?
  private var lastContentSizeCategory: UIContentSizeCategory?
  private var topicRowHeightConstraint: NSLayoutConstraint?
  private var tabRowHeightConstraint: NSLayoutConstraint?
  private var onTopicHandler: ((TiebaFeedAPI.Hot.Topic) -> Void)?
  private var onTabHandler: ((String) -> Void)?

  let spinnerRow = UIView()
  let spinner = UIActivityIndicatorView(style: .medium)
  let contentStack = UIStackView()
  let topicsContainer = UIView()
  let topicsHeader = UIStackView()
  let topicsTitle = UILabel()
  let topicScroll = UIScrollView()
  let topicRow = UIStackView()
  let tabsContainer = UIView()
  let tabScroll = UIScrollView()
  let tabRow = UIStackView()
  let tipContainer = UIView()
  let tipLabel = UILabel()

  override init(frame: CGRect) {
    super.init(frame: frame)
    let palette = TiebaHotMetrics.palette

    spinner.hidesWhenStopped = true
    spinner.color = palette.primary

    let flame = UIImageView(image: UIImage(
      systemName: "flame.fill",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)
    ))
    // 去彩虹：话题图标跟着唯一强调色走，不再用 systemRed。
    flame.tintColor = TiebaExploreSurface.brandForeground
    flame.contentMode = .scaleAspectFit
    topicsTitle.text = "热门话题"
    topicsTitle.font = TiebaHotMetrics.font(15, .semibold, .subheadline)
    topicsTitle.adjustsFontForContentSizeCategory = true
    topicsTitle.textColor = palette.text
    topicsHeader.axis = .horizontal
    topicsHeader.spacing = 6
    topicsHeader.alignment = .center
    topicsHeader.addArrangedSubview(flame)
    topicsHeader.addArrangedSubview(topicsTitle)

    // 头部压缩（D2-4）：话题/分类胶囊视觉 32pt，但命中行高放到 44pt（HIG 最小命中）。
    // 胶囊居中绘制，视觉不变，上下多出的透明带归命中区。Dynamic Type 大字号下
    // 胶囊与命中行一起增高（字号撑不下 32pt 死高度）。
    topicRowHeightConstraint = configureScroll(
      topicScroll, row: topicRow, spacing: 8, horizontalInset: 16,
      height: Self.topicRowHeight()
    )
    tabRowHeightConstraint = configureScroll(
      tabScroll, row: tabRow, spacing: 8, horizontalInset: 16,
      height: Self.tabRowHeight()
    )

    spinnerRow.addSubview(spinner)
    topicsContainer.addSubview(topicsHeader)
    topicsContainer.addSubview(topicScroll)
    tabsContainer.addSubview(tabScroll)
    contentStack.axis = .vertical
    contentStack.spacing = 0
    contentStack.alignment = .fill
    for view in [spinnerRow, topicsContainer, tabsContainer] as [UIView] {
      contentStack.addArrangedSubview(view)
    }
    for view in [
      contentStack, spinnerRow, topicsContainer, tabsContainer,
      spinner, topicsHeader,
    ] as [UIView] {
      view.translatesAutoresizingMaskIntoConstraints = false
    }
    addSubview(contentStack)

    NSLayoutConstraint.activate([
      contentStack.leadingAnchor.constraint(equalTo: leadingAnchor),
      contentStack.trailingAnchor.constraint(equalTo: trailingAnchor),
      contentStack.topAnchor.constraint(equalTo: topAnchor),
      contentStack.bottomAnchor.constraint(equalTo: bottomAnchor),

      // 重载行：paddingVertical 12 的居中 spinner（stale-while-revalidate）。
      spinner.centerXAnchor.constraint(equalTo: spinnerRow.centerXAnchor),
      spinner.topAnchor.constraint(equalTo: spinnerRow.topAnchor, constant: 12),
      spinner.bottomAnchor.constraint(equalTo: spinnerRow.bottomAnchor, constant: -12),

      // 热门话题：顶部 8、标题行与横滑带 6、横滑带 ≥44（含 44pt 命中）、底部 2；滚动区 paddingH 16。
      topicsHeader.leadingAnchor.constraint(equalTo: topicsContainer.leadingAnchor, constant: 16),
      topicsHeader.trailingAnchor.constraint(lessThanOrEqualTo: topicsContainer.trailingAnchor, constant: -16),
      topicsHeader.topAnchor.constraint(equalTo: topicsContainer.topAnchor, constant: 8),
      topicScroll.leadingAnchor.constraint(equalTo: topicsContainer.leadingAnchor),
      topicScroll.trailingAnchor.constraint(equalTo: topicsContainer.trailingAnchor),
      topicScroll.topAnchor.constraint(equalTo: topicsHeader.bottomAnchor, constant: 6),
      topicScroll.bottomAnchor.constraint(equalTo: topicsContainer.bottomAnchor, constant: -2),

      // 分类 Tab：顶部 6 / 高 44（含 44pt 命中）/ 底部 2（与话题带留白合并）。
      tabScroll.leadingAnchor.constraint(equalTo: tabsContainer.leadingAnchor),
      tabScroll.trailingAnchor.constraint(equalTo: tabsContainer.trailingAnchor),
      tabScroll.topAnchor.constraint(equalTo: tabsContainer.topAnchor, constant: 6),
      tabScroll.bottomAnchor.constraint(equalTo: tabsContainer.bottomAnchor, constant: -2),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  static func topicRowHeight() -> CGFloat {
    max(44, ceil(TiebaSimpleText.font(size: 13, weight: .medium).lineHeight) + 14)
  }

  static func tabRowHeight() -> CGFloat {
    max(44, ceil(TiebaSimpleText.font(size: 14, weight: .semibold).lineHeight) + 18)
  }

  func configure(
    topics: [TiebaFeedAPI.Hot.Topic],
    tabs: [TiebaFeedAPI.Hot.Tab],
    activeTab: String,
    tint: UIColor,
    isReloading: Bool,
    onTopic: @escaping (TiebaFeedAPI.Hot.Topic) -> Void,
    onTab: @escaping (String) -> Void
  ) {
    spinner.color = TiebaChromeTheme.current.tint
    let category = traitCollection.preferredContentSizeCategory
    let categoryChanged = lastContentSizeCategory != category
    if categoryChanged {
      lastContentSizeCategory = category
      topicRowHeightConstraint?.constant = Self.topicRowHeight()
      tabRowHeightConstraint?.constant = Self.tabRowHeight()
    }
    setLoading(isReloading)
    onTopicHandler = onTopic
    onTabHandler = onTab

    // 话题 chip 按名称序列复用：数据未变时不重建视图树（只更新点击闭包里的 topic 引用）；
    // 字号档变化时强制重建，让芯片字体/高度按新档重取。
    let visibleTopics = Array(topics.prefix(8))
    topicsContainer.isHidden = visibleTopics.isEmpty
    let topicNames = visibleTopics.map(\.name)
    if categoryChanged || topicNames != topicEntries.map(\.topic.name) {
      clear(topicRow)
      topicEntries.removeAll()
      for (index, topic) in visibleTopics.enumerated() {
        let chip = TiebaHotTopicChip(index: index, title: topic.name)
        chip.onTap = { [weak self] in
          guard let self, self.topicEntries.indices.contains(index) else { return }
          self.onTopicHandler?(self.topicEntries[index].topic)
        }
        topicRow.addArrangedSubview(chip)
        topicEntries.append((topic: topic, chip: chip))
      }
    } else {
      for (index, topic) in visibleTopics.enumerated() {
        topicEntries[index] = (topic: topic, chip: topicEntries[index].chip)
      }
    }

    // 分类 chip 同理：仅当 code/标题序列或 tint/字号档变化时才重建；切 tab 只改 isSelected。
    tabsContainer.isHidden = tabs.isEmpty
    let desired: [(code: String, title: String)] = tabs.isEmpty
      ? []
      : [("all", "全部")] + tabs.prefix(6).map { (code: $0.code, title: $0.name) }
    let desiredCodes = desired.map(\.code)
    let desiredTitles = desired.map(\.title)
    let tintChanged = lastChipTint.map { !$0.isEqual(tint) } ?? false
    if categoryChanged || desiredCodes != tabChipCodes.map(\.code)
      || desiredTitles != tabTitles || tintChanged
    {
      clear(tabRow)
      tabChipCodes.removeAll()
      tabTitles = desiredTitles
      lastChipTint = tint
      for item in desired {
        let chip = TiebaHotTabChip(title: item.title, tint: tint)
        chip.onTap = { [weak self] in self?.onTabHandler?(item.code) }
        tabRow.addArrangedSubview(chip)
        tabChipCodes.append((code: item.code, chip: chip))
      }
    }
    for entry in tabChipCodes {
      entry.chip.isSelected = entry.code == activeTab
    }
  }

  /// 分类 chip 的 code：configure 时与 chip 一起记下来，供「只改选中态」的局部更新用。
  var tabChipCodes: [(code: String, chip: TiebaHotTabChip)] = []

  /// 只刷新「重载中」外观（spinner 行 + 旧内容半透明），不重建话题/分类 chip。
  /// 返回 spinner 行可见性是否变化 —— 变了才会改页头自撑高度，宿主据此决定是否失效布局。
  /// 供宿主在请求发出/失败时做页头局部更新，替代整表 `reloadData()`。
  @discardableResult
  func setLoading(_ isReloading: Bool) -> Bool {
    let heightChanged = spinnerRow.isHidden == isReloading
    spinnerRow.isHidden = !isReloading
    if isReloading { spinner.startAnimating() } else { spinner.stopAnimating() }
    // stale-while-revalidate：换 tab 期间旧内容半透明（旧实现 opacity 0.5）。
    for container in [topicsContainer, tabsContainer] {
      container.alpha = isReloading ? 0.5 : 1
    }
    return heightChanged
  }

  /// 只更新分类 chip 的选中态：切 Tab 时立即反馈，不必等数据回来整块重建页头。
  func setActiveTab(_ code: String) {
    for entry in tabChipCodes {
      entry.chip.isSelected = entry.code == code
    }
  }

  /// 横向滚动区：内容行贴 contentLayoutGuide，左右内白 + 行高（随字号档）+ 间距。
  @discardableResult
  func configureScroll(
    _ scroll: UIScrollView,
    row: UIStackView,
    spacing: CGFloat,
    horizontalInset: CGFloat,
    height: CGFloat
  ) -> NSLayoutConstraint {
    scroll.translatesAutoresizingMaskIntoConstraints = false
    row.translatesAutoresizingMaskIntoConstraints = false
    scroll.showsHorizontalScrollIndicator = false
    scroll.alwaysBounceHorizontal = true
    row.axis = .horizontal
    row.spacing = spacing
    row.alignment = .center
    scroll.addSubview(row)
    let heightConstraint = scroll.heightAnchor.constraint(equalToConstant: height)
    NSLayoutConstraint.activate([
      heightConstraint,
      row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: horizontalInset),
      row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -horizontalInset),
      row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
    ])
    return heightConstraint
  }

  func clear(_ stack: UIStackView) {
    for view in stack.arrangedSubviews {
      stack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
  }

  override func preferredLayoutAttributesFitting(
    _ layoutAttributes: UICollectionViewLayoutAttributes
  ) -> UICollectionViewLayoutAttributes {
    let width = layoutAttributes.size.width
    let key = "\(Int(width.rounded()))|\(traitCollection.preferredContentSizeCategory.rawValue)|\(TiebaTypography.generation)|\(topicsContainer.isHidden)|\(tabsContainer.isHidden)|\(spinnerRow.isHidden)"
    if let cached = Self.heightCache.withLock({ $0[key] }) {
      layoutAttributes.size = CGSize(width: width, height: cached)
      return layoutAttributes
    }
    let size = systemLayoutSizeFitting(
      CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    )
    let height = ceil(size.height)
    Self.heightCache.withLock { cache in
      if cache.count > 200 { cache.removeAll(keepingCapacity: true) }
      cache[key] = height
    }
    layoutAttributes.size = CGSize(width: width, height: height)
    return layoutAttributes
  }
}
/// 热门话题 chip（D2-4 去彩虹版）：统一 `.tertiarySystemFill` 无描边圆角胶囊，
/// 32pt 高；`#` 淡色前缀 + 13pt .medium 标题。仅首项用唯一品牌色做 10% 微点缀，
/// 不再有 8 色轮换实心圆标 + 1pt 彩色描边。
///
/// 用自绘 UIControl 而不是 UIButton.Configuration：`#` 前缀与标题需要两种颜色，
/// UIButton.Configuration 的 attributedTitle 会把整段样式压在一条 Transformer 上。
final class TiebaHotTopicChip: UIControl {
  var onTap: (() -> Void)?

  let prefixLabel = UILabel()
  let titleLabel = UILabel()
  let stack = UIStackView()

  init(index: Int, title: String) {
    super.init(frame: .zero)
    let palette = TiebaHotMetrics.palette
    let isFirst = index == 0
    let font = TiebaHotMetrics.font(13, .medium, .subheadline)
    backgroundColor = isFirst
      ? TiebaExploreSurface.brandForeground.withAlphaComponent(0.10)
      : .tertiarySystemFill
    layer.cornerCurve = .continuous
    prefixLabel.text = "#"
    prefixLabel.font = font
    prefixLabel.textColor = isFirst
      ? TiebaExploreSurface.brandForeground
      : palette.textTertiary
    prefixLabel.setContentHuggingPriority(.required, for: .horizontal)
    titleLabel.text = title
    titleLabel.font = font
    titleLabel.textColor = palette.text
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.numberOfLines = 1
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = 2
    stack.addArrangedSubview(prefixLabel)
    stack.addArrangedSubview(titleLabel)
    stack.isUserInteractionEnabled = false
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: max(32, ceil(font.lineHeight) + 10)),
      widthAnchor.constraint(lessThanOrEqualToConstant: 186),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    accessibilityLabel = "第\(index + 1)名 \(title)"
    accessibilityTraits = .button
    isAccessibilityElement = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    layer.cornerRadius = bounds.height / 2
  }

  /// 命中区扩到至少 44pt 高（视觉胶囊仍 32pt，父行 44pt 居中承接）。
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    let dx = max(44 - bounds.width, 0) / 2
    let dy = max(44 - bounds.height, 0) / 2
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }

  override var isHighlighted: Bool {
    didSet {
      // 旧实现 pressed：opacity 0.8 + 全仓统一的液态按压（只动 layer.transform；
      // 快速滚动中被闸门拦下时直接落位，不排队补动画）。
      alpha = isHighlighted ? 0.8 : 1
      TiebaLiquidAnimation.press(
        self,
        isPressed: isHighlighted,
        animated: TiebaMotionWiring.isPressFeedbackAnimated
      )
    }
  }

  @objc func handleTap() {
    onTap?()
  }
}
/// 分类 Tab chip（旧实现 tabItem）：paddingH 18 / paddingV 9 / 胶囊；
/// 选中 = primary 底 + 白字，未选中 = surfaceSecondary 底 + 次要字（isSelected 驱动
/// configurationUpdateHandler，选中/按压态不再手写 backgroundColor）。
final class TiebaHotTabChip: UIButton {
  let tint: UIColor
  var onTap: (() -> Void)?

  init(title: String, tint: UIColor) {
    self.tint = tint
    super.init(frame: .zero)
    var config = UIButton.Configuration.plain()
    config.title = title
    config.cornerStyle = .capsule
    config.titleLineBreakMode = .byTruncatingTail
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var out = incoming
      out.font = TiebaHotMetrics.font(14, .semibold, .subheadline)
      return out
    }
    config.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 18, bottom: 9, trailing: 18)
    configuration = config
    configurationUpdateHandler = { [weak self] button in
      guard let self else { return }
      let palette = TiebaHotMetrics.palette
      var config = button.configuration
      config?.background.backgroundColor = button.isSelected ? self.tint : palette.placeholder
      config?.baseForegroundColor = button.isSelected
        ? TiebaChromeTheme.current.onTint
        : palette.textSecondary
      button.configuration = config
      var traits = button.accessibilityTraits
      if button.isSelected {
        traits.insert(.selected)
      } else {
        traits.remove(.selected)
      }
      button.accessibilityTraits = traits
      // 旧实现 pressed：opacity 0.8 + 全仓统一的液态按压（含 Reduce Motion / 滚动闸门）。
      button.alpha = button.isHighlighted ? 0.8 : 1
      TiebaLiquidAnimation.press(
        button,
        isPressed: button.isHighlighted,
        animated: TiebaMotionWiring.isPressFeedbackAnimated
      )
    }
    setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    addAction(UIAction { [weak self] _ in self?.onTap?() }, for: .touchUpInside)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// 命中区扩到至少 44pt 高（视觉胶囊 32pt，父行 44pt 居中承接）。
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    let dx = max(44 - bounds.width, 0) / 2
    let dy = max(44 - bounds.height, 0) / 2
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }
}
// MARK: - 页脚

/// 轻量页脚（D2-4）：旧版 130pt 巨型空白圆角卡片压掉整整一条热榜，现在收敛为
/// 无底色居中提示；无内容时整块收起（高度 0）。与 KindList 共用
/// TiebaKindFooterState 三态口径：.none = 已全部展示，.retry = 唯一可点药丸
/// 「加载失败，点击重试」（刷新失败但旧内容仍在），.more/.hidden 收成 0 高。
final class TiebaHotFooterView: UICollectionReusableView {
  static let reuseIdentifier = "TiebaHotFooterView"

  let stack = UIStackView()
  let titleLabel = UILabel()
  let hintLabel = UILabel()
  let spinner = UIActivityIndicatorView(style: .medium)
  let retryButton = UIButton(type: .system)
  private(set) var state: TiebaKindFooterState = .none
  private var onRetry: (() -> Void)?
  private var traitRegistration: UITraitChangeRegistration?

  /// 页脚目标高度：一行标题 + 一行提示（随 Dynamic Type 增高）；重试态预留两行药丸高度，
  /// 字号取实际绘制字体（含应用内界面字号倍率），避免与绘制字号不一致时裁切。
  static func height(for state: TiebaKindFooterState) -> CGFloat {
    switch state {
    case .more, .hidden:
      return 0
    case .retry:
      let line = ceil(TiebaHotMetrics.font(13, .semibold, .footnote).lineHeight)
      return max(52, line * 2 + 16)
    case .loading:
      return max(44, UIFontMetrics(forTextStyle: .footnote).scaledValue(for: 32))
    case .empty, .none:
      let titleLine = ceil(TiebaHotMetrics.font(12, .medium, .footnote).lineHeight)
      let hintLine = ceil(TiebaHotMetrics.font(11, .regular, .caption1).lineHeight)
      return max(44, titleLine + hintLine + 11)
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    let palette = TiebaHotMetrics.palette
    titleLabel.font = TiebaHotMetrics.font(12, .medium, .footnote)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = palette.textTertiary
    hintLabel.font = TiebaHotMetrics.font(11, .regular, .caption1)
    hintLabel.adjustsFontForContentSizeCategory = true
    hintLabel.textColor = palette.textTertiary
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 2
    stack.addArrangedSubview(titleLabel)
    stack.addArrangedSubview(hintLabel)

    spinner.hidesWhenStopped = true
    spinner.color = palette.primary

    var config: UIButton.Configuration
    if #available(iOS 26.0, *) {
      config = .glass()
    } else {
      config = .gray()
    }
    config.cornerStyle = .capsule
    config.baseForegroundColor = palette.text
    config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 28, bottom: 4, trailing: 28)
    retryButton.configuration = config
    applyRetryAppearance()
    retryButton.addAction(UIAction { [weak self] _ in self?.onRetry?() }, for: .touchUpInside)
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
    ]) { (footer: TiebaHotFooterView, _: UITraitCollection) in
      footer.refreshTypography()
    }

    for view in [stack, spinner, retryButton] as [UIView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
      spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
      spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
      retryButton.centerXAnchor.constraint(equalTo: centerXAnchor),
      retryButton.centerYAnchor.constraint(equalTo: centerYAnchor),
      retryButton.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
      retryButton.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// 重试药丸：attributedTitle 的字号不会自动跟随 Dynamic Type，须在配置/换档时重设；
  /// 允许换行避免 AX 下长文案单行溢出。
  private func applyRetryAppearance() {
    var config = retryButton.configuration ?? .plain()
    var attributedTitle = AttributedString("加载失败，点击重试")
    attributedTitle.font = TiebaHotMetrics.font(13, .semibold, .footnote)
    config.attributedTitle = attributedTitle
    config.titleLineBreakMode = .byWordWrapping
    config.titleAlignment = .center
    retryButton.configuration = config
    retryButton.titleLabel?.numberOfLines = 0
    retryButton.titleLabel?.textAlignment = .center
    retryButton.accessibilityLabel = "加载失败，点击重试"
    retryButton.accessibilityHint = "重新加载热榜内容"
  }

  func refreshTypography() {
    titleLabel.font = TiebaHotMetrics.font(12, .medium, .footnote)
    hintLabel.font = TiebaHotMetrics.font(11, .regular, .caption1)
    applyRetryAppearance()
    setNeedsLayout()
  }

  func configure(state: TiebaKindFooterState, onRetry: (() -> Void)? = nil) {
    self.state = state
    self.onRetry = onRetry
    let palette = TiebaHotMetrics.palette
    titleLabel.font = TiebaHotMetrics.font(12, .medium, .footnote)
    hintLabel.font = TiebaHotMetrics.font(11, .regular, .caption1)
    applyRetryAppearance()
    titleLabel.textColor = palette.textTertiary
    hintLabel.textColor = palette.textTertiary
    spinner.color = TiebaChromeTheme.current.tint
    let showsText = state == .none || state == .empty
    stack.isHidden = !showsText
    retryButton.isHidden = state != .retry
    spinner.isHidden = state != .loading
    if state == .loading {
      spinner.startAnimating()
    } else {
      spinner.stopAnimating()
    }
    switch state {
    case .none:
      titleLabel.text = "已展示全部热榜内容"
      hintLabel.text = "下拉刷新看看有没有新内容"
    case .empty:
      titleLabel.text = "暂无热榜内容"
      hintLabel.text = nil
    default:
      break
    }
    hintLabel.isHidden = !showsText || (hintLabel.text?.isEmpty ?? true)
    setNeedsLayout()
  }

  override func preferredLayoutAttributesFitting(
    _ layoutAttributes: UICollectionViewLayoutAttributes
  ) -> UICollectionViewLayoutAttributes {
    layoutAttributes.size = CGSize(
      width: layoutAttributes.size.width,
      height: Self.height(for: state)
    )
    return layoutAttributes
  }
}
