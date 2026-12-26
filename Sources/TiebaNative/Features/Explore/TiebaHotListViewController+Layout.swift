// TiebaHotListViewController 的 布局/视图装配 分片：
//   · 列表容器与骨架的顶部/底部安全区 inset、iPad 居中列（≤700pt）；
//   · 组合布局（单列榜单、section 左右列居中留白 + 页头/页脚）；
//   · 轻量页脚（三态：全部展示 / 失败重试 / 隐藏；无玻璃胶囊、AX 换行与高度缓存）。
// 行/页头/话题 chip/骨架等专用视图已拆至 TiebaHotListComponents.swift。
import UIKit

extension TiebaHotListViewController {

  func applyInsets() {
    let top = max(view.safeAreaInsets.top, chromeTopInset) + TiebaExploreSurface.pageTopInset
    let bottom = view.safeAreaInsets.bottom + TiebaExploreSurface.pageBottomExtra
    // 列表/骨架同一静止位口径：顶部让出状态栏/父页 chrome + 8pt 呼吸，底部让出安全区。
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
    // 骨架顶部 inset 与列表静止位同源；自身按 ≤700 内容列居中、左右 16 边距排布。
    skeletonView.topInset = top
  }

  // MARK: - 布局

  /// 单列榜单：section 左右留列居中留白（iPhone 0 / iPad (宽−700)/2），
  /// 行内再留 16pt 内容边距；页头/页脚同列自撑高度。
  func makeLayout() -> UICollectionViewCompositionalLayout {
    let configuration = UICollectionViewCompositionalLayoutConfiguration()
    configuration.interSectionSpacing = 0
    return UICollectionViewCompositionalLayout(sectionProvider: { _, environment in
      // iPad 可读宽度：内容列不超过 700pt 并居中（iPhone 上列外边距为 0）。
      let containerWidth = environment.container.effectiveContentSize.width
      let columnInset = max((containerWidth - TiebaHotMetrics.maxContentWidth) / 2, 0)
      let itemSize = NSCollectionLayoutSize(
        widthDimension: .fractionalWidth(1),
        heightDimension: .estimated(84)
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
            heightDimension: .estimated(148)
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

// MARK: - 页脚

/// 轻量页脚：无底色居中提示；无内容时整块收起（高度 0）。与 KindList 共用
/// TiebaKindFooterState 三态口径：.none = 已全部展示，.retry = 唯一可点按钮
/// 「加载失败，点击重试」（刷新失败但旧内容仍在），.more/.hidden 收成 0 高。
/// 重试按钮走 6pt 圆角中性填充（不再使用玻璃胶囊），AX 允许换行并缓存高度。
final class TiebaHotFooterView: UICollectionReusableView {
  static let reuseIdentifier = "TiebaHotFooterView"
  /// 自适应高度缓存（键含状态、宽度、字号档与应用字号世代，避免 AX 换行后仍用旧单行高度）。
  private static let heightCache = TiebaMutex<[String: CGFloat]>([:])

  let stack = UIStackView()
  let titleLabel = UILabel()
  let hintLabel = UILabel()
  let spinner = UIActivityIndicatorView(style: .medium)
  let retryButton = UIButton(type: .system)
  private(set) var state: TiebaKindFooterState = .none
  private var onRetry: (() -> Void)?
  private var traitRegistration: UITraitChangeRegistration?

  /// 页脚目标高度：按当前可用宽度实测标题/提示/重试文案的换行高度（AX 大字号不裁切），
  /// 字号取实际绘制字体（含应用内界面字号倍率）。
  private static func measuredTextHeight(_ text: String?, font: UIFont, width: CGFloat) -> CGFloat {
    guard let text, !text.isEmpty else { return 0 }
    let rect = (text as NSString).boundingRect(
      with: CGSize(width: max(width, 1), height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading],
      attributes: [.font: font],
      context: nil
    )
    return ceil(rect.height)
  }

  static func height(for state: TiebaKindFooterState, width: CGFloat) -> CGFloat {
    let available = max(width, 1)
    let fonts = TiebaHotMetrics.fonts
    switch state {
    case .more, .hidden:
      return 0
    case .retry:
      let font = fonts.footerRetry
      // 按钮左右 contentInsets 各 16，外层页脚左右 16；换行后按实际文本高度撑高。
      let textWidth = max(available - 16 * 2 - 16 * 2, 1)
      let textHeight = max(
        measuredTextHeight("加载失败，点击重试", font: font, width: textWidth),
        ceil(font.lineHeight)
      )
      // 按钮上下 contentInsets 各 8 + 外层上下呼吸 8（与单行/双行公式对齐）；命中高度 ≥44。
      return max(52, max(44, textHeight + 16) + TiebaDesignSystem.Space.s)
    case .loading:
      return max(44, UIFontMetrics(forTextStyle: .footnote).scaledValue(for: 32))
    case .empty, .none:
      let titleFont = fonts.footerTitle
      let hintFont = fonts.footerHint
      let title = state == .empty ? "暂无热榜内容" : "已展示全部热榜内容"
      let hint = state == .empty ? nil : "下拉刷新看看有没有新内容"
      let textWidth = max(available - 16 * 2, 1)
      let titleHeight = max(
        measuredTextHeight(title, font: titleFont, width: textWidth),
        ceil(titleFont.lineHeight)
      )
      let hintHeight = hint.map {
        max(
          measuredTextHeight($0, font: hintFont, width: textWidth),
          ceil(hintFont.lineHeight)
        )
      } ?? 0
      let stackHeight = titleHeight + hintHeight + (hintHeight > 0 ? 2 : 0)
      return max(44, stackHeight + TiebaDesignSystem.Space.s)
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    let palette = TiebaHotMetrics.palette
    let fonts = TiebaHotMetrics.fonts
    titleLabel.font = fonts.footerTitle
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = palette.textTertiary
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.textAlignment = .center
    hintLabel.font = fonts.footerHint
    hintLabel.adjustsFontForContentSizeCategory = true
    hintLabel.textColor = palette.textTertiary
    hintLabel.numberOfLines = 0
    hintLabel.lineBreakMode = .byWordWrapping
    hintLabel.textAlignment = .center
    stack.axis = .vertical
    // fill 让多行标签拿到页脚限宽后能真正按宽度换行（居中由 textAlignment 负责）。
    stack.alignment = .fill
    stack.spacing = 2
    stack.addArrangedSubview(titleLabel)
    stack.addArrangedSubview(hintLabel)

    spinner.hidesWhenStopped = true
    spinner.color = TiebaChromeTheme.current.tint

    buildRetryButton()
    retryButton.addAction(UIAction { [weak self] _ in self?.onRetry?() }, for: .touchUpInside)
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (footer: TiebaHotFooterView, _: UITraitCollection) in
      footer.refreshAppearance(typographyChanged: true)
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
      retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// 重试按钮：6pt 圆角中性填充 + 无玻璃；可换行（AX 不溢出），命中高度 ≥44。
  private func buildRetryButton() {
    var config = UIButton.Configuration.plain()
    config.cornerStyle = .fixed
    config.background.cornerRadius = TiebaDesignSystem.Radius.micro
    config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)
    retryButton.configuration = config
    applyRetryAppearance()
  }

  /// 重试按钮标题字号不会自动跟随 Dynamic Type，须在配置/换档/换主题时重设；
  /// 允许换行避免 AX 下长文案单行溢出。
  private func applyRetryAppearance() {
    let palette = TiebaHotMetrics.palette
    var config = retryButton.configuration ?? .plain()
    config.cornerStyle = .fixed
    config.background.cornerRadius = TiebaDesignSystem.Radius.micro
    config.background.backgroundColor = palette.placeholder
    config.baseForegroundColor = palette.text
    config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)
    var attributedTitle = AttributedString("加载失败，点击重试")
    attributedTitle.font = TiebaHotMetrics.fonts.footerRetry
    config.attributedTitle = attributedTitle
    config.titleLineBreakMode = .byWordWrapping
    config.titleAlignment = .center
    retryButton.configuration = config
    retryButton.titleLabel?.numberOfLines = 0
    retryButton.titleLabel?.textAlignment = .center
    retryButton.accessibilityLabel = "加载失败，点击重试"
    retryButton.accessibilityHint = "重新加载热榜内容"
  }

  /// 主题 / 字号变化：局部刷新页脚字体与色板，不重建列表。
  func refreshAppearance(typographyChanged: Bool) {
    if typographyChanged { refreshTypography() }
    let palette = TiebaHotMetrics.palette
    titleLabel.textColor = palette.textTertiary
    hintLabel.textColor = palette.textTertiary
    spinner.color = TiebaChromeTheme.current.tint
    applyRetryAppearance()
  }

  func refreshTypography() {
    let fonts = TiebaHotMetrics.fonts
    titleLabel.font = fonts.footerTitle
    hintLabel.font = fonts.footerHint
    applyRetryAppearance()
    setNeedsLayout()
  }

  func configure(state: TiebaKindFooterState, onRetry: (() -> Void)? = nil) {
    self.state = state
    self.onRetry = onRetry
    let palette = TiebaHotMetrics.palette
    let fonts = TiebaHotMetrics.fonts
    titleLabel.font = fonts.footerTitle
    hintLabel.font = fonts.footerHint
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
    let width = layoutAttributes.size.width > 0
      ? layoutAttributes.size.width
      : max(bounds.width, 320)
    let stateKey: String
    switch state {
    case .more: stateKey = "more"
    case .hidden: stateKey = "hidden"
    case .loading: stateKey = "loading"
    case .empty: stateKey = "empty"
    case .none: stateKey = "none"
    case .retry: stateKey = "retry"
    }
    let key = "\(stateKey)|\(Int(width.rounded()))|"
      + "\(traitCollection.preferredContentSizeCategory.rawValue)|\(TiebaTypography.generation)"
    let height: CGFloat
    if let cached = Self.heightCache.withLock({ $0[key] }) {
      height = cached
    } else {
      height = Self.height(for: state, width: width)
      Self.heightCache.withLock { cache in
        if cache.count > 120 { cache.removeAll(keepingCapacity: true) }
        cache[key] = height
      }
    }
    layoutAttributes.size = CGSize(width: layoutAttributes.size.width, height: height)
    return layoutAttributes
  }
}
