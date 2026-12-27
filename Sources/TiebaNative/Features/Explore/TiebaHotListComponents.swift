// 热榜页专用组件：榜单行（TiebaHotListCell）、热榜页头（TiebaHotHeaderView）、
// 热门话题 chip（TiebaHotTopicChip）与榜单骨架（TiebaHotSkeletonView）。
//
// 视觉口径（2026-12 视觉方案）：
//   · 中性页面底 + 轻量榜单列表：无大面积色块、无重卡片、无玻璃胶囊、无装饰渐变；
//   · 等宽排名列，前三名用红、橙、琥珀色数字章；
//   · 行标题 17 semibold 最多 2 行（AX 档放开换行）；标题下 meta 仅展示真实字段
//     「吧名 · 热度 X」（hotNum 缺省时回退真实 replyNum →「回复 X」），不编造参与人数；
//   · 热门话题横向条与分类下划线栏保留横向滚动、AX 不截断、高度缓存与局部刷新；
//   · 骨架按「页头 + 榜单行」结构绘制，与真实行同列（≤700 居中）并带顶部 inset。
import UIKit
import NukeExtensions

// MARK: - 几何 / 字号 / 色板

enum TiebaHotRowPosition: Equatable {
  case single
  case first
  case middle
  case last
}

enum TiebaHotMetrics {
  static let cardRadius: CGFloat = TiebaDesignSystem.Radius.card
  /// iPad 可读宽度：内容列最大 700pt，居中（与全仓 TiebaLayout 同源）。
  static let maxContentWidth: CGFloat = TiebaLayout.maxContentWidth
  static let horizontalPadding: CGFloat = TiebaDesignSystem.Space.m
  static let rowVerticalPadding: CGFloat = TiebaDesignSystem.Space.ms
  static let rankColumnWidth: CGFloat = 34
  static let rankColumnGap: CGFloat = TiebaDesignSystem.Space.ms
  static let topicChipRadius: CGFloat = TiebaDesignSystem.Radius.micro
  static let topicChipPaddingH: CGFloat = TiebaDesignSystem.Space.ms
  static let topicChipPaddingV: CGFloat = TiebaDesignSystem.Space.s
  static let topicChipGap: CGFloat = TiebaDesignSystem.Space.s

  /// 计算属性（不是 static let）：按字号 generation 缓存，避免字号档切换后拿旧字体。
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

  /// 与 Explore 内容面同源的纯语义色板（不额外叠材质/渐变）。
  static var palette: TiebaFeedRowPalette {
    TiebaExploreSurface.palette()
  }

  /// 榜单行/页头之间的细分割线（alpha 0.10–0.14；增强对比在亮色取上限 0.14）。
  static let separatorColor = UIColor { traits in
    let dark = traits.userInterfaceStyle == .dark
    let alpha: CGFloat
    if traits.accessibilityContrast == .high {
      alpha = 0.14
    } else {
      alpha = dark ? 0.14 : 0.10
    }
    let base: UIColor = dark ? .white : .black
    return base.resolvedColor(with: traits).withAlphaComponent(alpha)
  }

  static var topicRowHeight: CGFloat {
    let font = fonts.topicChip
    return max(44, ceil(font.lineHeight) + topicChipPaddingV * 2)
  }

  /// 字号 = 界面级（界面字号 × 系统 Dynamic Type）；style 保留在签名上兼容旧调用点。
  static func font(_ size: CGFloat, _ weight: UIFont.Weight, _ style: UIFont.TextStyle) -> UIFont {
    _ = style
    return TiebaSimpleText.font(size: size, weight: weight)
  }

  struct Fonts {
    let rank: UIFont = TiebaHotMetrics.monoFont(
      TiebaDesignSystem.Typography.titleLarge, .semibold)
    let title: UIFont = TiebaHotMetrics.font(
      TiebaDesignSystem.Typography.title, .semibold, .headline)
    let meta: UIFont = TiebaHotMetrics.font(
      TiebaDesignSystem.Typography.footnote, .regular, .footnote)
    let metaEmphasis: UIFont = TiebaHotMetrics.font(
      TiebaDesignSystem.Typography.footnote, .medium, .footnote)
    let heat: UIFont = TiebaHotMetrics.monoFont(
      TiebaDesignSystem.Typography.footnote, .regular)
    let sectionTitle: UIFont = TiebaHotMetrics.font(
      TiebaDesignSystem.Typography.title, .semibold, .headline)
    let topicsTitle: UIFont = TiebaHotMetrics.font(
      TiebaDesignSystem.Typography.body, .semibold, .subheadline)
    let topicChip: UIFont = TiebaHotMetrics.font(
      TiebaDesignSystem.Typography.action, .medium, .subheadline)
    let footerTitle: UIFont = TiebaHotMetrics.font(
      TiebaDesignSystem.Typography.footnote, .medium, .footnote)
    let footerHint: UIFont = TiebaHotMetrics.font(
      TiebaDesignSystem.Typography.meta, .regular, .caption1)
    let footerRetry: UIFont = TiebaHotMetrics.font(
      TiebaDesignSystem.Typography.footnote, .semibold, .footnote)
  }

  /// 等宽数字字体：套用应用内字号 × Dynamic Type 后给描述符加 monospaced numbers。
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

  /// 真实字段 → meta 文案：优先 hotNum；为 0 时回退 replyNum（不编造参与人数）。
  static func heatText(thread: TiebaFeedAPI.Hot.Thread) -> String {
    if thread.hotNum > 0, thread.hotNum.isFinite {
      return "热度 \(TiebaForumFormat.count(thread.hotNum))"
    }
    let replies = thread.item.replyNum
    guard replies.isFinite, replies > 0 else { return "" }
    return "回复 \(TiebaForumFormat.count(replies))"
  }

  /// 排名展示：固定两位（01/02/03…），三位数原样。
  static func rankText(_ rank: Int) -> String {
    guard rank > 0 else { return "" }
    return String(format: "%02d", rank)
  }
}

// MARK: - 榜单行

/// 热榜内容行：
///   [固定宽排名 01/02/03] + 标题（17 semibold，≤2 行 / AX 放开）+ meta
///   （吧名 · 热度/回复，使用真实字段；吧名可点进吧）。
/// 平铺中性页面底 + 16pt 内容边距 + 细分割线；高度走内容键缓存；快速滚动不做重活。
final class TiebaHotListCell: UICollectionViewCell {
  static let reuseIdentifier = "TiebaHotListCell"
  /// 行高缓存：键 = 内容指纹 + 宽度 + Dynamic Type + 应用字号/外观档世代。
  private static let heightCache = TiebaMutex<[String: CGFloat]>([:])
  private var heightCacheBaseKey = ""

  let rankLabel = UILabel()
  let titleLabel = UILabel()
  let forumLink = TiebaHotForumLink()
  let dotLabel = UILabel()
  let heatLabel = UILabel()
  let separator = UIView()
  private let rowStack = UIStackView()
  private let bodyStack = UIStackView()
  private let metaRow = UIStackView()
  private let thumbnail = UIImageView()
  private var thumbnailURL: URL?
  private var separatorHeight: NSLayoutConstraint?
  private var currentRank = 1
  private var currentForumName = ""
  private var currentThreadId = ""
  private var accessibilityLayout = false

  /// 点击吧名进入吧（由宿主按当前线程 id 现查，避免删行/换 tab 下标错位）。
  var onOpenForum: (() -> Void)? {
    didSet { updateAccessibilityActions() }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    isAccessibilityElement = true
    accessibilityTraits = .button
    contentView.backgroundColor = .clear
    backgroundColor = .clear

    rankLabel.textAlignment = .center
    rankLabel.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    rankLabel.layer.cornerCurve = .continuous
    rankLabel.clipsToBounds = true
    rankLabel.adjustsFontForContentSizeCategory = true
    rankLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    rankLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.numberOfLines = 2
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)

    dotLabel.text = "·"
    dotLabel.textAlignment = .center
    dotLabel.setContentHuggingPriority(.required, for: .horizontal)
    dotLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    heatLabel.textAlignment = .natural
    heatLabel.adjustsFontForContentSizeCategory = true
    heatLabel.numberOfLines = 1
    heatLabel.lineBreakMode = .byTruncatingTail
    heatLabel.setContentHuggingPriority(.required, for: .horizontal)
    heatLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    forumLink.setContentHuggingPriority(.defaultLow, for: .horizontal)
    forumLink.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    forumLink.onTap = { [weak self] in self?.onOpenForum?() }

    metaRow.axis = .horizontal
    metaRow.alignment = .center
    metaRow.spacing = TiebaDesignSystem.Space.xs
    metaRow.addArrangedSubview(forumLink)
    metaRow.addArrangedSubview(dotLabel)
    metaRow.addArrangedSubview(heatLabel)

    bodyStack.axis = .vertical
    bodyStack.alignment = .fill
    bodyStack.spacing = TiebaDesignSystem.Space.xs
    bodyStack.addArrangedSubview(titleLabel)
    bodyStack.addArrangedSubview(metaRow)

    rowStack.axis = .horizontal
    rowStack.alignment = .top
    rowStack.spacing = TiebaHotMetrics.rankColumnGap
    rowStack.addArrangedSubview(rankLabel)
    rowStack.addArrangedSubview(bodyStack)
    thumbnail.contentMode = .scaleAspectFit
    thumbnail.clipsToBounds = true
    thumbnail.layer.cornerRadius = 10
    thumbnail.isAccessibilityElement = false
    rowStack.addArrangedSubview(thumbnail)
    let thumbnailWidth = thumbnail.widthAnchor.constraint(equalToConstant: 56)
    thumbnailWidth.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([thumbnailWidth, thumbnail.heightAnchor.constraint(equalTo: thumbnail.widthAnchor)])

    for view in [rowStack, separator] as [UIView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(view)
    }
    let separatorH = separator.heightAnchor.constraint(
      equalToConstant: 1 / max(traitCollection.displayScale, 1))
    separatorHeight = separatorH
    let metaHeight = metaRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
    metaHeight.priority = UILayoutPriority(999)
    metaHeight.isActive = true
    let rankMinWidth = rankLabel.widthAnchor.constraint(
      greaterThanOrEqualToConstant: TiebaHotMetrics.rankColumnWidth)
    NSLayoutConstraint.activate([
      rowStack.leadingAnchor.constraint(
        equalTo: contentView.leadingAnchor, constant: TiebaHotMetrics.horizontalPadding),
      rowStack.trailingAnchor.constraint(
        equalTo: contentView.trailingAnchor, constant: -TiebaHotMetrics.horizontalPadding),
      rowStack.topAnchor.constraint(
        equalTo: contentView.topAnchor, constant: TiebaHotMetrics.rowVerticalPadding),
      rowStack.bottomAnchor.constraint(
        equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),

      rankMinWidth,
      rankLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
      separator.leadingAnchor.constraint(
        equalTo: contentView.leadingAnchor, constant: TiebaHotMetrics.horizontalPadding),
      separator.trailingAnchor.constraint(
        equalTo: contentView.trailingAnchor, constant: -TiebaHotMetrics.horizontalPadding),
      separator.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      separatorH,
    ])

    registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
      UITraitDisplayScale.self,
      UITraitPreferredContentSizeCategory.self,
    ]) { (cell: TiebaHotListCell, _: UITraitCollection) in
      cell.applyTextLayoutPolicy()
      cell.applyAppearance()
      cell.setNeedsLayout()
    }
    applyTextLayoutPolicy()
    applyAppearance()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  // MARK: 配置

  func configure(
    rank: Int,
    thread: TiebaFeedAPI.Hot.Thread,
    availableWidth: CGFloat,
    position: TiebaHotRowPosition
  ) {
    let fonts = TiebaHotMetrics.fonts
    rankLabel.font = fonts.rank
    titleLabel.font = fonts.title
    heatLabel.font = fonts.heat
    let item = thread.item
    currentRank = rank
    currentThreadId = item.id
    currentForumName = item.forumName.trimmingCharacters(in: .whitespacesAndNewlines)
    let rankText = TiebaHotMetrics.rankText(rank)
    let heatText = TiebaHotMetrics.heatText(thread: thread)
    rankLabel.text = rankText
    let headline = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
    titleLabel.text = headline.isEmpty ? item.abstractText : headline
    configureThumbnail(item, width: availableWidth)
    let forum = currentForumName.isEmpty || currentForumName.hasSuffix("吧")
      ? currentForumName : currentForumName + "吧"
    forumLink.titleLabel.text = forum
    forumLink.isHidden = forum.isEmpty
    heatLabel.text = heatText
    heatLabel.isHidden = heatText.isEmpty
    metaRow.isHidden = forum.isEmpty && heatText.isEmpty
    dotLabel.font = fonts.meta
    forumLink.applyFont(
      fonts.metaEmphasis,
      accessibilityLayout: traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    )
    separator.isHidden = position == .last || position == .single
    applyTextLayoutPolicy()
    applyAppearance()
    applyFonts()

    heightCacheBaseKey = "\(rankText)|\(titleLabel.text ?? "")|\(forum)|\(heatText)|\(thumbnail.isHidden)"

    var spoken: [String] = []
    if rank > 0 { spoken.append("第\(rank)名") }
    if let title = titleLabel.text, !title.isEmpty { spoken.append(title) }
    if !forum.isEmpty { spoken.append(forum) }
    if !heatText.isEmpty { spoken.append(heatText) }
    accessibilityLabel = spoken.joined(separator: "，")
    accessibilityHint = "打开帖子"
    updateAccessibilityActions()
  }

  private func configureThumbnail(_ item: TiebaTypedFeedItem, width: CGFloat) {
    let options = TiebaTypedFeedRowOptions.current()
    let textWidth = width - 2 * TiebaHotMetrics.horizontalPadding - TiebaHotMetrics.rankColumnWidth
      - 2 * TiebaHotMetrics.rankColumnGap - 56
    guard (1...3).contains(currentRank), textWidth >= 210,
          !traitCollection.preferredContentSizeCategory.isAccessibilityCategory,
          !options.hideMedia, !options.disableImages, !item.isDeleted, !item.isShareThread,
          item.resolvedThreadTarget().replyPostId == nil, !item.isVideo,
          item.mediaList.count == 1, let media = item.mediaList.first, !media.isLongPic,
          let url = TiebaRowDict.sanitizedURL(media.smallSrc.isEmpty ? media.src : media.smallSrc)
    else {
      clearThumbnail()
      return
    }
    thumbnail.alpha = TiebaChromeTheme.current.dark && TiebaPreferenceSnapshot.bool("imageDarkenWhenNight", default: false) ? 0.6 : 1
    guard thumbnailURL != url else { return }
    clearThumbnail()
    thumbnailURL = url
    thumbnail.isHidden = false
    loadImage(
      with: TiebaNuke.secureURL(url),
      options: TiebaNuke.options(maxPixel: 56 * traitCollection.displayScale, mode: .fit),
      into: thumbnail
    ) { [weak self] result in
      guard let self, self.thumbnailURL == url, case .failure = result else { return }
      self.thumbnail.isHidden = true
      self.heightCacheBaseKey += "|failed"
      self.setNeedsLayout()
    }
  }

  private func clearThumbnail() {
    cancelRequest(for: thumbnail)
    thumbnailURL = nil
    thumbnail.image = nil
    thumbnail.isHidden = true
  }

  /// 主题 / 字号 / 外观档变化：只重配在屏复用行，不整表 reloadData。
  func refreshPresentation(typographyChanged: Bool) {
    if typographyChanged {
      let fonts = TiebaHotMetrics.fonts
      rankLabel.font = fonts.rank
      titleLabel.font = fonts.title
      heatLabel.font = fonts.heat
      dotLabel.font = fonts.meta
      forumLink.applyFont(
        fonts.metaEmphasis,
        accessibilityLayout: traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      )
    }
    applyTextLayoutPolicy()
    applyAppearance()
    applyFonts()
    setNeedsLayout()
  }

  private func applyFonts() {
    let fonts = TiebaHotMetrics.fonts
    rankLabel.font = fonts.rank
    titleLabel.font = fonts.title
    heatLabel.font = fonts.heat
    dotLabel.font = fonts.meta
  }

  private func applyAppearance() {
    let palette = TiebaHotMetrics.palette
    let badge: UIColor? = switch currentRank {
    case 1: .systemRed
    case 2: .systemOrange
    case 3: UIColor(red: 0.93, green: 0.67, blue: 0.08, alpha: 1)
    default: nil
    }
    rankLabel.backgroundColor = badge?.withAlphaComponent(traitCollection.accessibilityContrast == .high ? 0.4 : 0.22)
    rankLabel.textColor = badge == nil ? palette.textSecondary : .label
    titleLabel.textColor = palette.text
    dotLabel.textColor = palette.textTertiary
    heatLabel.textColor = palette.textTertiary
    forumLink.applyColor(palette.textSecondary)
    separator.backgroundColor = TiebaHotMetrics.separatorColor
  }

  private func applyTextLayoutPolicy() {
    let ax = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    accessibilityLayout = ax
    titleLabel.numberOfLines = ax ? 0 : 2
    titleLabel.lineBreakMode = ax ? .byWordWrapping : .byTruncatingTail
    heatLabel.numberOfLines = ax ? 0 : 1
    heatLabel.lineBreakMode = ax ? .byWordWrapping : .byTruncatingTail
    dotLabel.numberOfLines = ax ? 0 : 1
    dotLabel.lineBreakMode = ax ? .byWordWrapping : .byTruncatingTail
    metaRow.axis = ax ? .vertical : .horizontal
    metaRow.alignment = ax ? .fill : .center
    metaRow.spacing = TiebaDesignSystem.Space.xs
    dotLabel.isHidden = ax || currentForumName.isEmpty || heatLabel.isHidden
    forumLink.applyLayout(accessibilityLayout: ax)
  }

  private func updateAccessibilityActions() {
    let trimmed = currentForumName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, onOpenForum != nil, !currentThreadId.isEmpty else {
      accessibilityCustomActions = nil
      return
    }
    accessibilityCustomActions = [
      UIAccessibilityCustomAction(name: "进入\(forumLink.titleLabel.text ?? trimmed)") { [weak self] _ in
        guard let self, self.onOpenForum != nil else { return false }
        self.onOpenForum?()
        return true
      }
    ]
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    clearThumbnail()
    TiebaEntrance.cancel(on: self)
    titleLabel.text = nil
    rankLabel.text = nil
    forumLink.titleLabel.text = nil
    heatLabel.text = nil
    currentForumName = ""
    currentThreadId = ""
    onOpenForum = nil
    isHighlighted = false
    contentView.alpha = 1
    accessibilityCustomActions = nil
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let expectedHeight = 1 / max(traitCollection.displayScale, 1)
    if let h = separatorHeight, abs(h.constant - expectedHeight) > 0.01 {
      h.constant = expectedHeight
    }
  }

  /// 按压态：只做轻微透明度反馈，不做强缩放/弹跳；Reduce Motion 直接落位。
  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      let apply = { self.contentView.alpha = self.isHighlighted ? 0.72 : 1 }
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
    let accessibility = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    let layoutKey = accessibility ? "ax" : "compact"
    let key = "\(heightCacheBaseKey)|\(Int(width.rounded()))|"
      + "\(traitCollection.preferredContentSizeCategory.rawValue)|\(layoutKey)|"
      + "\(TiebaTypography.generation)|\(TiebaListAppearance.generation)"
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
}

/// 行内吧名链接：轻量无底色文本，命中区扩到 44pt，点击进入吧；AX 可换行不截断。
final class TiebaHotForumLink: UIControl {
  let titleLabel = UILabel()
  var onTap: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    isAccessibilityElement = false
    titleLabel.isAccessibilityElement = false
    titleLabel.textAlignment = .natural
    titleLabel.numberOfLines = 1
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    addSubview(titleLabel)
    NSLayoutConstraint.activate([
      titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
      titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
      titleLabel.topAnchor.constraint(equalTo: topAnchor),
      titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    isHighlighted = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyFont(_ font: UIFont, accessibilityLayout: Bool) {
    titleLabel.font = font
    applyLayout(accessibilityLayout: accessibilityLayout)
  }

  func applyLayout(accessibilityLayout: Bool) {
    titleLabel.numberOfLines = accessibilityLayout ? 0 : 1
    titleLabel.lineBreakMode = accessibilityLayout ? .byWordWrapping : .byTruncatingTail
  }

  func applyColor(_ color: UIColor) {
    titleLabel.textColor = color
  }

  /// 视觉只有单行文字高度，命中区扩到 ≥44pt。
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    let dy = max(44 - bounds.height, 0) / 2
    let dx = max(44 - bounds.width, 0) / 2
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }

  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      alpha = isHighlighted ? 0.6 : 1
    }
  }

  @objc private func handleTap() {
    onTap?()
  }
}

// MARK: - 热榜页头

/// 热榜页头：标题「热榜」+ 内联重载 spinner → 热门话题轻量中性横向条 → 分类下划线栏。
/// 不含玻璃胶囊/重卡片；高度通过 preferredLayoutAttributesFitting 缓存；
/// 主题/字号变化只局部刷新视图树（不重建整表）。
final class TiebaHotHeaderView: UICollectionReusableView {
  static let reuseIdentifier = "TiebaHotHeaderView"
  private static let heightCache = TiebaMutex<[String: CGFloat]>([:])

  private let contentStack = UIStackView()
  private let titleBar = UIStackView()
  private let titleLabel = UILabel()
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let topicsContainer = UIView()
  private let topicsTitle = UILabel()
  private let topicScroll = UIScrollView()
  private let topicRow = UIStackView()
  private let tabsContainer = UIView()
  private let tabBar = TiebaUnderlineTabBar()

  private var topicEntries: [(topic: TiebaFeedAPI.Hot.Topic, chip: TiebaHotTopicChip)] = []
  private var topicRowHeightConstraint: NSLayoutConstraint?
  private var onTopicHandler: ((TiebaFeedAPI.Hot.Topic) -> Void)?
  private var onTabHandler: ((String) -> Void)?
  private var configuredTopics: [TiebaFeedAPI.Hot.Topic] = []
  private var configuredTabs: [TiebaFeedAPI.Hot.Tab] = []
  private var configuredActiveTab = "all"
  private var configuredTint: UIColor = TiebaChromeTheme.current.tint
  private var configuredReloading = false
  private var appliedTypographyGeneration: UInt64 = 0
  private var lastContentSizeCategory: UIContentSizeCategory?
  private var lastAccessibilityLayout = false
  private var traitRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isOpaque = false

    titleLabel.text = "热榜"
    titleLabel.numberOfLines = 1
    titleLabel.lineBreakMode = .byClipping
    titleLabel.setContentHuggingPriority(.required, for: .horizontal)
    titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    spinner.hidesWhenStopped = true
    spinner.setContentHuggingPriority(.required, for: .horizontal)
    spinner.setContentCompressionResistancePriority(.required, for: .horizontal)

    titleBar.axis = .horizontal
    titleBar.alignment = .center
    titleBar.spacing = TiebaDesignSystem.Space.s
    titleBar.isLayoutMarginsRelativeArrangement = true
    titleBar.layoutMargins = UIEdgeInsets(
      top: TiebaDesignSystem.Space.ms,
      left: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.s,
      right: TiebaDesignSystem.Space.m
    )
    let flame = UIImageView(image: UIImage(systemName: "flame.fill"))
    flame.tintColor = .systemRed
    flame.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .headline)
    flame.adjustsImageSizeForAccessibilityContentSizeCategory = true
    flame.isAccessibilityElement = false
    flame.setContentHuggingPriority(.required, for: .horizontal)
    titleBar.addArrangedSubview(flame)
    titleLabel.accessibilityTraits.insert(.header)
    titleBar.addArrangedSubview(titleLabel)
    let titleSpacer = UIView()
    titleSpacer.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
    titleSpacer.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
    titleBar.addArrangedSubview(titleSpacer)
    titleBar.addArrangedSubview(spinner)

    topicsTitle.text = "热门话题"
    topicsTitle.numberOfLines = 0
    topicsTitle.lineBreakMode = .byWordWrapping

    topicScroll.translatesAutoresizingMaskIntoConstraints = false
    topicScroll.scrollsToTop = false
    topicScroll.showsHorizontalScrollIndicator = false
    topicScroll.showsVerticalScrollIndicator = false
    topicScroll.alwaysBounceHorizontal = true
    topicScroll.alwaysBounceVertical = false
    topicScroll.contentInsetAdjustmentBehavior = .never
    topicScroll.backgroundColor = .clear
    topicRow.axis = .horizontal
    topicRow.alignment = .center
    topicRow.spacing = TiebaHotMetrics.topicChipGap
    topicRow.translatesAutoresizingMaskIntoConstraints = false
    topicScroll.addSubview(topicRow)

    topicsTitle.translatesAutoresizingMaskIntoConstraints = false
    topicsContainer.addSubview(topicsTitle)
    topicsContainer.addSubview(topicScroll)
    let topicHeight = topicScroll.heightAnchor.constraint(
      equalToConstant: TiebaHotMetrics.topicRowHeight)
    topicRowHeightConstraint = topicHeight
    NSLayoutConstraint.activate([
      topicsTitle.leadingAnchor.constraint(
        equalTo: topicsContainer.leadingAnchor, constant: TiebaHotMetrics.horizontalPadding),
      topicsTitle.trailingAnchor.constraint(
        lessThanOrEqualTo: topicsContainer.trailingAnchor, constant: -TiebaHotMetrics.horizontalPadding),
      topicsTitle.topAnchor.constraint(
        equalTo: topicsContainer.topAnchor, constant: TiebaDesignSystem.Space.xs),
      topicScroll.leadingAnchor.constraint(equalTo: topicsContainer.leadingAnchor),
      topicScroll.trailingAnchor.constraint(equalTo: topicsContainer.trailingAnchor),
      topicScroll.topAnchor.constraint(
        equalTo: topicsTitle.bottomAnchor, constant: TiebaDesignSystem.Space.xs),
      topicScroll.bottomAnchor.constraint(
        equalTo: topicsContainer.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
      topicHeight,
      topicRow.leadingAnchor.constraint(
        equalTo: topicScroll.contentLayoutGuide.leadingAnchor,
        constant: TiebaHotMetrics.horizontalPadding),
      topicRow.trailingAnchor.constraint(
        equalTo: topicScroll.contentLayoutGuide.trailingAnchor,
        constant: -TiebaHotMetrics.horizontalPadding),
      topicRow.topAnchor.constraint(equalTo: topicScroll.contentLayoutGuide.topAnchor),
      topicRow.bottomAnchor.constraint(equalTo: topicScroll.contentLayoutGuide.bottomAnchor),
      topicRow.heightAnchor.constraint(equalTo: topicScroll.frameLayoutGuide.heightAnchor),
    ])

    tabBar.onSelect = { [weak self] code in
      self?.onTabHandler?(code)
    }
    tabBar.translatesAutoresizingMaskIntoConstraints = false
    tabsContainer.addSubview(tabBar)
    NSLayoutConstraint.activate([
      tabBar.leadingAnchor.constraint(
        equalTo: tabsContainer.leadingAnchor, constant: TiebaHotMetrics.horizontalPadding),
      tabBar.trailingAnchor.constraint(
        equalTo: tabsContainer.trailingAnchor, constant: -TiebaHotMetrics.horizontalPadding),
      tabBar.topAnchor.constraint(equalTo: tabsContainer.topAnchor),
      tabBar.bottomAnchor.constraint(equalTo: tabsContainer.bottomAnchor),
    ])

    contentStack.axis = .vertical
    contentStack.alignment = .fill
    contentStack.spacing = 0
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(contentStack)
    for view in [titleBar, topicsContainer, tabsContainer] as [UIView] {
      contentStack.addArrangedSubview(view)
    }
    NSLayoutConstraint.activate([
      contentStack.leadingAnchor.constraint(equalTo: leadingAnchor),
      contentStack.trailingAnchor.constraint(equalTo: trailingAnchor),
      contentStack.topAnchor.constraint(equalTo: topAnchor),
      contentStack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (header: TiebaHotHeaderView, _: UITraitCollection) in
      header.applyConfigured(forceChipRebuild: true)
    }
    applyConfigured(forceChipRebuild: true)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(
    topics: [TiebaFeedAPI.Hot.Topic],
    tabs: [TiebaFeedAPI.Hot.Tab],
    activeTab: String,
    tint: UIColor,
    isReloading: Bool,
    onTopic: @escaping (TiebaFeedAPI.Hot.Topic) -> Void,
    onTab: @escaping (String) -> Void
  ) {
    onTopicHandler = onTopic
    onTabHandler = onTab
    configuredTopics = topics
    configuredTabs = tabs
    configuredActiveTab = activeTab
    configuredTint = tint
    configuredReloading = isReloading
    applyConfigured(forceChipRebuild: false)
  }

  /// 主题变化：只刷新页头色板/spinner/选题文字色与分类栏，不重建整表。
  func refreshTheme() {
    configuredTint = TiebaChromeTheme.current.tint
    applyConfigured(forceChipRebuild: false)
  }

  /// 应用内字号变化：刷新标题/chip/分类栏 token 字体与行高并局部重配。
  func refreshTypography() {
    Self.heightCache.withLock { $0.removeAll(keepingCapacity: true) }
    applyConfigured(forceChipRebuild: true)
  }

  private func applyConfigured(forceChipRebuild: Bool) {
    let palette = TiebaHotMetrics.palette
    let fonts = TiebaHotMetrics.fonts
    let category = traitCollection.preferredContentSizeCategory
    let categoryChanged = lastContentSizeCategory != category
    let accessibilityLayout = category.isAccessibilityCategory
    let accessibilityChanged = lastAccessibilityLayout != accessibilityLayout
    let typographyGeneration = TiebaTypography.generation
    let typographyChanged = appliedTypographyGeneration != typographyGeneration
    appliedTypographyGeneration = typographyGeneration
    let rebuildChips = forceChipRebuild || categoryChanged || typographyChanged || accessibilityChanged
    if rebuildChips {
      lastContentSizeCategory = category
      lastAccessibilityLayout = accessibilityLayout
      topicRowHeightConstraint?.constant = TiebaHotMetrics.topicRowHeight
      tabBar.refreshTypography()
    }

    titleLabel.font = fonts.sectionTitle
    titleLabel.textColor = palette.text
    spinner.color = configuredTint
    topicsTitle.font = fonts.topicsTitle
    topicsTitle.textColor = palette.text
    topicRow.spacing = TiebaHotMetrics.topicChipGap
    setLoading(configuredReloading)

    var seenTopics = Set<String>()
    let visibleTopics = Array(configuredTopics.filter {
      !$0.id.isEmpty && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && seenTopics.insert($0.id).inserted
    }.prefix(8))
    topicsContainer.isHidden = visibleTopics.isEmpty
    let topicNames = visibleTopics.map(\.name)
    if rebuildChips || topicNames != topicEntries.map(\.topic.name) {
      clear(topicRow)
      topicEntries.removeAll()
      for (index, topic) in visibleTopics.enumerated() {
        let chip = TiebaHotTopicChip(topicName: topic.name)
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
    for entry in topicEntries {
      entry.chip.apply(
        font: fonts.topicChip,
        palette: palette,
        accessibilityLayout: accessibilityLayout
      )
    }

    // 分类 tabs：全部 + 服务端真实 tabs（按 code 去重；无真实 tabs 时整条隐藏，不造档位）。
    let desired: [TiebaUnderlineTabItem]
    if configuredTabs.isEmpty {
      desired = []
    } else {
      var items: [TiebaUnderlineTabItem] = []
      var seen = Set<String>()
      if !configuredTabs.contains(where: { $0.code == "all" }) {
        items.append(TiebaUnderlineTabItem(id: "all", title: "全部"))
        seen.insert("all")
      }
      for tab in configuredTabs where !tab.code.isEmpty && !tab.name.isEmpty {
        guard seen.insert(tab.code).inserted else { continue }
        items.append(TiebaUnderlineTabItem(id: tab.code, title: tab.name))
      }
      desired = items.count > 1 ? items : []
    }
    tabsContainer.isHidden = desired.isEmpty
    tabBar.setItems(desired, selectedId: configuredActiveTab)
    tabBar.applyTheme()

    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  /// 只刷新「重载中」外观（内联 spinner + 旧内容半透明），不重建话题/分类。
  /// spinner 在标题行内联，不改变页头高度，返回 false（宿主无需失效布局）。
  @discardableResult
  func setLoading(_ isReloading: Bool) -> Bool {
    configuredReloading = isReloading
    spinner.isHidden = !isReloading
    if isReloading {
      spinner.startAnimating()
    } else {
      spinner.stopAnimating()
    }
    for container in [topicsContainer, tabsContainer] {
      container.alpha = isReloading ? 0.5 : 1
    }
    return false
  }

  /// 只更新分类栏选中态（切 Tab 立即反馈，不必整块重建页头）。
  func setActiveTab(_ code: String) {
    configuredActiveTab = code
    tabBar.setSelected(code, animated: window != nil && !TiebaReduceMotion.isEnabled)
  }

  private func clear(_ stack: UIStackView) {
    for view in stack.arrangedSubviews {
      stack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
  }

  override func preferredLayoutAttributesFitting(
    _ layoutAttributes: UICollectionViewLayoutAttributes
  ) -> UICollectionViewLayoutAttributes {
    let width = layoutAttributes.size.width
    let key = "\(Int(width.rounded()))|\(traitCollection.preferredContentSizeCategory.rawValue)|"
      + "\(TiebaTypography.generation)|\(topicsContainer.isHidden)|\(tabsContainer.isHidden)"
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

/// 热门话题 chip：轻量中性底（6pt 圆角，非胶囊/非玻璃），`#` 淡色前缀 + 话题名；
/// 常规档最宽 186 尾部省略，AX 档取消宽度上限（横向滚动看全，不截断），命中区 ≥44。
final class TiebaHotTopicChip: UIControl {
  var onTap: (() -> Void)?

  let prefixLabel = UILabel()
  let titleLabel = UILabel()
  private let stack = UIStackView()
  private var heightConstraint: NSLayoutConstraint?
  private var maxWidthConstraint: NSLayoutConstraint?
  private let topicName: String
  private var currentFont: UIFont = TiebaSimpleText.font(
    size: TiebaDesignSystem.Typography.action, weight: .medium)
  private var usesAccessibilityLayout = false

  init(topicName: String) {
    self.topicName = topicName
    super.init(frame: .zero)
    layer.cornerCurve = .continuous
    backgroundColor = .tertiarySystemFill
    prefixLabel.text = "#"
    prefixLabel.setContentHuggingPriority(.required, for: .horizontal)
    prefixLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    titleLabel.text = topicName
    titleLabel.numberOfLines = 1
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = TiebaDesignSystem.Space.xxs
    stack.addArrangedSubview(prefixLabel)
    stack.addArrangedSubview(titleLabel)
    stack.isUserInteractionEnabled = false
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    let height = heightAnchor.constraint(equalToConstant: 32)
    heightConstraint = height
    let maxWidth = widthAnchor.constraint(lessThanOrEqualToConstant: 186)
    maxWidthConstraint = maxWidth
    NSLayoutConstraint.activate([
      height,
      stack.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaHotMetrics.topicChipPaddingH),
      stack.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaHotMetrics.topicChipPaddingH),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    accessibilityLabel = topicName
    accessibilityHint = "打开话题"
    accessibilityTraits = .button
    isAccessibilityElement = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func apply(
    font: UIFont,
    palette: TiebaFeedRowPalette,
    accessibilityLayout: Bool
  ) {
    currentFont = font
    usesAccessibilityLayout = accessibilityLayout
    prefixLabel.font = font
    titleLabel.font = font
    prefixLabel.textColor = palette.textTertiary
    titleLabel.textColor = palette.text
    backgroundColor = palette.placeholder
    titleLabel.numberOfLines = 1
    titleLabel.lineBreakMode = accessibilityLayout ? .byClipping : .byTruncatingTail
    maxWidthConstraint?.isActive = !accessibilityLayout
    let height = max(32, ceil(font.lineHeight) + TiebaHotMetrics.topicChipPaddingV * 2)
    if let heightConstraint, abs(heightConstraint.constant - height) > 0.5 {
      heightConstraint.constant = height
    }
    accessibilityLabel = topicName
    invalidateIntrinsicContentSize()
  }

  override var intrinsicContentSize: CGSize {
    let prefixWidth = ceil(
      ("#" as NSString).size(withAttributes: [.font: currentFont]).width)
    let titleWidth = ceil(
      (topicName as NSString).size(withAttributes: [.font: currentFont]).width)
    let natural = prefixWidth + titleWidth + TiebaDesignSystem.Space.xxs
      + TiebaHotMetrics.topicChipPaddingH * 2
    let width = usesAccessibilityLayout ? natural : min(natural, 186)
    let height = max(32, ceil(currentFont.lineHeight) + TiebaHotMetrics.topicChipPaddingV * 2)
    return CGSize(width: max(44, width), height: height)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    layer.cornerRadius = TiebaHotMetrics.topicChipRadius
  }

  /// 命中区扩到至少 44pt 高（视觉 chip 32pt，父行 44pt 居中承接）。
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    let dx = max(44 - bounds.width, 0) / 2
    let dy = max(44 - bounds.height, 0) / 2
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }

  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      alpha = isHighlighted ? 0.7 : 1
    }
  }

  @objc private func handleTap() {
    onTap?()
  }
}

// MARK: - 榜单骨架

/// 热榜加载骨架：与最终页头 + 榜单行同形（标题/热门话题 chip/分类栏 + 排名行），
/// 静态中性骨块（不闪动/不耗电），内容列 ≤700 居中、顶部 inset 与列表静止位一致。
final class TiebaHotSkeletonView: UIView {
  private let container = UIView()
  private let stack = UIStackView()
  private var topConstraint: NSLayoutConstraint?
  private var boneViews: [UIView] = []

  var topInset: CGFloat = 0 {
    didSet {
      guard abs(topInset - oldValue) > 0.5 else { return }
      topConstraint?.constant = topInset
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isOpaque = false
    clipsToBounds = true
    isUserInteractionEnabled = false
    isAccessibilityElement = true
    accessibilityLabel = "正在加载热榜"
    accessibilityTraits = .updatesFrequently

    container.translatesAutoresizingMaskIntoConstraints = false
    addSubview(container)
    let top = container.topAnchor.constraint(equalTo: topAnchor)
    topConstraint = top
    let fillWidth = container.widthAnchor.constraint(equalTo: widthAnchor, constant: -32)
    fillWidth.priority = UILayoutPriority(999)
    let edgeLeading = container.leadingAnchor.constraint(
      greaterThanOrEqualTo: leadingAnchor, constant: 16)
    edgeLeading.priority = UILayoutPriority(998)
    let edgeTrailing = container.trailingAnchor.constraint(
      lessThanOrEqualTo: trailingAnchor, constant: -16)
    edgeTrailing.priority = UILayoutPriority(998)
    // 与榜单内容列同宽：列表 section 最大 700、行内再留 16 边距 ⇒ 骨块内容列最多 700-32。
    let contentWidth = TiebaHotMetrics.maxContentWidth - TiebaHotMetrics.horizontalPadding * 2
    NSLayoutConstraint.activate([
      container.centerXAnchor.constraint(equalTo: centerXAnchor),
      container.widthAnchor.constraint(lessThanOrEqualToConstant: contentWidth),
      edgeLeading,
      edgeTrailing,
      fillWidth,
      top,
    ])

    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = TiebaDesignSystem.Space.ms
    stack.isLayoutMarginsRelativeArrangement = true
    stack.layoutMargins = UIEdgeInsets(
      top: TiebaDesignSystem.Space.ms,
      left: 0,
      bottom: TiebaDesignSystem.Space.ms,
      right: 0
    )
    stack.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      stack.topAnchor.constraint(equalTo: container.topAnchor),
      stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
    buildSkeleton()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private static let boneColor = UIColor.systemGray5

  private func makeBone(height: CGFloat, radius: CGFloat? = nil) -> UIView {
    let view = UIView()
    view.translatesAutoresizingMaskIntoConstraints = false
    view.backgroundColor = Self.boneColor
    view.layer.cornerRadius = radius ?? TiebaDesignSystem.Radius.micro
    view.layer.cornerCurve = .continuous
    view.heightAnchor.constraint(equalToConstant: height).isActive = true
    boneViews.append(view)
    return view
  }

  private func leadingWrapper(_ view: UIView) -> UIView {
    let wrapper = UIView()
    wrapper.translatesAutoresizingMaskIntoConstraints = false
    view.translatesAutoresizingMaskIntoConstraints = false
    wrapper.addSubview(view)
    NSLayoutConstraint.activate([
      view.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
      view.topAnchor.constraint(equalTo: wrapper.topAnchor),
      view.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
    ])
    return wrapper
  }

  private func ratioWrapper(height: CGFloat, ratio: CGFloat) -> UIView {
    let wrapper = UIView()
    wrapper.translatesAutoresizingMaskIntoConstraints = false
    let bone = makeBone(height: height)
    wrapper.addSubview(bone)
    NSLayoutConstraint.activate([
      bone.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
      bone.topAnchor.constraint(equalTo: wrapper.topAnchor),
      bone.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
      bone.widthAnchor.constraint(equalTo: wrapper.widthAnchor, multiplier: ratio),
    ])
    return wrapper
  }

  private func fixedBone(width: CGFloat, height: CGFloat, radius: CGFloat? = nil) -> UIView {
    let bone = makeBone(height: height, radius: radius)
    bone.widthAnchor.constraint(equalToConstant: width).isActive = true
    return bone
  }

  private func buildSkeleton() {
    // 页头骨架：标题 + 热门话题标题 + 横向 chip 行 + 分类栏占位
    stack.addArrangedSubview(leadingWrapper(fixedBone(width: 56, height: 18)))
    stack.setCustomSpacing(TiebaDesignSystem.Space.s, after: stack.arrangedSubviews.last!)
    stack.addArrangedSubview(leadingWrapper(fixedBone(width: 72, height: 14)))

    let chipsRow = UIStackView()
    chipsRow.axis = .horizontal
    chipsRow.alignment = .center
    chipsRow.spacing = TiebaHotMetrics.topicChipGap
    for width in [84, 112, 92] as [CGFloat] {
      chipsRow.addArrangedSubview(fixedBone(width: width, height: 28, radius: TiebaHotMetrics.topicChipRadius))
    }
    let chipSpacer = UIView()
    chipSpacer.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
    chipSpacer.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
    chipsRow.addArrangedSubview(chipSpacer)
    stack.addArrangedSubview(chipsRow)
    stack.setCustomSpacing(TiebaDesignSystem.Space.m, after: chipsRow)

    let tabRow = UIView()
    tabRow.translatesAutoresizingMaskIntoConstraints = false
    let tabStack = UIStackView()
    tabStack.axis = .horizontal
    tabStack.alignment = .center
    tabStack.spacing = 24
    tabStack.translatesAutoresizingMaskIntoConstraints = false
    for width in [36, 48, 36] as [CGFloat] {
      tabStack.addArrangedSubview(fixedBone(width: width, height: 14))
    }
    let tabSpacer = UIView()
    tabSpacer.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
    tabSpacer.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
    tabStack.addArrangedSubview(tabSpacer)
    let underline = fixedBone(width: 24, height: 3)
    tabRow.addSubview(tabStack)
    tabRow.addSubview(underline)
    NSLayoutConstraint.activate([
      tabRow.heightAnchor.constraint(equalToConstant: 48),
      tabStack.leadingAnchor.constraint(equalTo: tabRow.leadingAnchor),
      tabStack.trailingAnchor.constraint(equalTo: tabRow.trailingAnchor),
      tabStack.topAnchor.constraint(equalTo: tabRow.topAnchor),
      underline.leadingAnchor.constraint(equalTo: tabRow.leadingAnchor),
      underline.bottomAnchor.constraint(equalTo: tabRow.bottomAnchor, constant: -5),
    ])
    stack.addArrangedSubview(tabRow)
    stack.setCustomSpacing(TiebaDesignSystem.Space.s, after: tabRow)

    // 榜单行骨架：排名 + 两行标题 + meta + 细分割线
    let rowCount = 6
    for index in 0..<rowCount {
      let rowWrapper = UIView()
      rowWrapper.translatesAutoresizingMaskIntoConstraints = false
      let row = UIStackView()
      row.axis = .horizontal
      row.alignment = .top
      row.spacing = TiebaHotMetrics.rankColumnGap
      row.translatesAutoresizingMaskIntoConstraints = false
      let rankBone = fixedBone(width: 22, height: 16)
      let body = UIStackView()
      body.axis = .vertical
      body.alignment = .fill
      body.spacing = TiebaDesignSystem.Space.s
      body.addArrangedSubview(ratioWrapper(height: 14, ratio: 0.92))
      body.addArrangedSubview(ratioWrapper(height: 14, ratio: 0.58))
      body.addArrangedSubview(ratioWrapper(height: 10, ratio: 0.36))
      row.addArrangedSubview(rankBone)
      row.addArrangedSubview(body)
      rowWrapper.addSubview(row)
      NSLayoutConstraint.activate([
        row.leadingAnchor.constraint(equalTo: rowWrapper.leadingAnchor),
        row.trailingAnchor.constraint(equalTo: rowWrapper.trailingAnchor),
        row.topAnchor.constraint(
          equalTo: rowWrapper.topAnchor, constant: TiebaHotMetrics.rowVerticalPadding),
        row.bottomAnchor.constraint(
          equalTo: rowWrapper.bottomAnchor, constant: -TiebaHotMetrics.rowVerticalPadding),
      ])
      stack.addArrangedSubview(rowWrapper)
      stack.setCustomSpacing(0, after: rowWrapper)
      if index < rowCount - 1 {
        let separator = UIView()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.backgroundColor = TiebaHotMetrics.separatorColor
        separator.heightAnchor.constraint(
          equalToConstant: 1 / max(traitCollection.displayScale, 1)).isActive = true
        stack.addArrangedSubview(separator)
        stack.setCustomSpacing(TiebaDesignSystem.Space.ms, after: separator)
      }
    }
  }
}
