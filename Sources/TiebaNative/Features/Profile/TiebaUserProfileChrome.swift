// 用户主页吸顶 chrome（紧凑身份栏 44 + 页内下划线分段 + 不透明页面底 + 细线）
// 与专属骨架（资料主卡 + 分段 + 内容行，与真实页面同几何/圆角/间距）。
import UIKit

// MARK: - 吸顶 chrome

final class TiebaUserProfileStickyChromeView: UIView {
  var onTapIdentity: (() -> Void)?
  var onTabSelected: ((String) -> Void)?

  let compactHeight = TiebaProfileMetrics.compactChromeHeight

  private let contentGuide = UILayoutGuide()
  private let identityControl = UIControl()
  private let avatarView = TiebaForumAvatarView(size: 30)
  private let nameLabel = UILabel()
  let segment = TiebaProfileUnderlineSegmentedControl(
    items: [] as [TiebaProfileUnderlineSegmentedControl.Item])
  private let hairline = TiebaProfileHairlineView()

  private var tabs: [(title: String, value: String)] = []

  var barHeight: CGFloat { compactHeight + segment.barHeight }

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    clipsToBounds = true
    isHidden = true
    alpha = 0
    transform = CGAffineTransform(translationX: 0, y: -8)
    isUserInteractionEnabled = false

    addLayoutGuide(contentGuide)

    identityControl.translatesAutoresizingMaskIntoConstraints = false
    identityControl.isAccessibilityElement = true
    identityControl.accessibilityTraits = .button
    identityControl.addTarget(self, action: #selector(handleIdentityTap), for: .touchUpInside)
    addSubview(identityControl)

    avatarView.translatesAutoresizingMaskIntoConstraints = false
    avatarView.isUserInteractionEnabled = false
    identityControl.addSubview(avatarView)

    nameLabel.translatesAutoresizingMaskIntoConstraints = false
    nameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .semibold)
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.numberOfLines = 1
    nameLabel.lineBreakMode = .byTruncatingTail
    nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    identityControl.addSubview(nameLabel)

    segment.translatesAutoresizingMaskIntoConstraints = false
    segment.onSelect = { [weak self] index in
      guard let self, self.tabs.indices.contains(index) else { return }
      TiebaSceneHaptics.fire("segment")
      self.onTabSelected?(self.tabs[index].value)
    }
    addSubview(segment)

    hairline.translatesAutoresizingMaskIntoConstraints = false
    addSubview(hairline)

    NSLayoutConstraint.activate([
      contentGuide.centerXAnchor.constraint(equalTo: centerXAnchor),
      contentGuide.topAnchor.constraint(equalTo: topAnchor),
      contentGuide.bottomAnchor.constraint(equalTo: bottomAnchor),
      contentGuide.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - TiebaDesignSystem.Space.m * 2),
      contentGuide.leadingAnchor.constraint(
        greaterThanOrEqualTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      contentGuide.trailingAnchor.constraint(
        lessThanOrEqualTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),

      identityControl.topAnchor.constraint(equalTo: topAnchor),
      identityControl.leadingAnchor.constraint(equalTo: contentGuide.leadingAnchor),
      identityControl.trailingAnchor.constraint(equalTo: contentGuide.trailingAnchor),
      identityControl.heightAnchor.constraint(equalToConstant: TiebaProfileMetrics.compactChromeHeight),

      avatarView.leadingAnchor.constraint(equalTo: identityControl.leadingAnchor),
      avatarView.centerYAnchor.constraint(equalTo: identityControl.centerYAnchor),

      nameLabel.leadingAnchor.constraint(
        equalTo: avatarView.trailingAnchor, constant: TiebaDesignSystem.Space.s),
      nameLabel.trailingAnchor.constraint(
        lessThanOrEqualTo: identityControl.trailingAnchor, constant: -TiebaDesignSystem.Space.s),
      nameLabel.centerYAnchor.constraint(equalTo: identityControl.centerYAnchor),

      segment.topAnchor.constraint(equalTo: identityControl.bottomAnchor),
      segment.leadingAnchor.constraint(equalTo: contentGuide.leadingAnchor),
      segment.trailingAnchor.constraint(equalTo: contentGuide.trailingAnchor),
      segment.bottomAnchor.constraint(equalTo: bottomAnchor),

      hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
      hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
      hairline.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    let fillWidth = contentGuide.widthAnchor.constraint(
      equalTo: widthAnchor, constant: -TiebaDesignSystem.Space.m * 2)
    fillWidth.priority = UILayoutPriority(999)
    fillWidth.isActive = true

    applyTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(
    name: String,
    portrait: String,
    tabs: [(title: String, value: String)],
    selectedValue: String?
  ) {
    let displayName = name.isEmpty ? "用户" : name
    nameLabel.text = displayName
    avatarView.configure(
      url: portrait.isEmpty ? "" : TiebaSimpleRowParser.avatarURL(portrait)?.absoluteString ?? portrait,
      initial: String(displayName.prefix(2))
    )
    identityControl.accessibilityLabel = "\(displayName)，返回顶部"
    self.tabs = tabs
    let items = tabs.map {
      TiebaProfileUnderlineSegmentedControl.Item(title: $0.title, value: $0.value)
    }
    segment.setItems(items, selectedValue: selectedValue, animated: false)
  }

  func selectTab(value: String) {
    guard let index = tabs.firstIndex(where: { $0.value == value }) else { return }
    segment.setSelectedIndex(index, animated: true)
  }

  func applyTheme() {
    backgroundColor = TiebaListAppearance.pageBackground
    nameLabel.textColor = TiebaChromeTheme.current.labelColor
    segment.applyTheme()
    hairline.applyTheme()
  }

  func refreshTypography() {
    nameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .semibold)
    segment.refreshTypography()
  }

  func setVisible(_ visible: Bool, animated: Bool) {
    guard visible == isHidden else { return }
    if visible {
      isHidden = false
      isUserInteractionEnabled = true
      guard animated, !TiebaReduceMotion.isEnabled, window != nil else {
        alpha = 1
        transform = .identity
        return
      }
      TiebaAnimation.animate(
        curve: .easeOut,
        duration: TiebaAnimationDuration.stateChange,
        options: [.beginFromCurrentState, .allowUserInteraction]
      ) { [weak self] in
        self?.alpha = 1
        self?.transform = .identity
      }
    } else {
      isUserInteractionEnabled = false
      guard animated, !TiebaReduceMotion.isEnabled, window != nil else {
        alpha = 0
        transform = CGAffineTransform(translationX: 0, y: -8)
        isHidden = true
        return
      }
      TiebaAnimation.animate(
        curve: .easeIn,
        duration: TiebaAnimationDuration.stateChange,
        options: [.beginFromCurrentState, .allowUserInteraction]
      ) { [weak self] in
        self?.alpha = 0
        self?.transform = CGAffineTransform(translationX: 0, y: -8)
      } completion: { [weak self] _ in
        guard let self, self.alpha < 0.05 else { return }
        self.isHidden = true
      }
    }
  }

  @objc private func handleIdentityTap() {
    TiebaSceneHaptics.fire("press")
    onTapIdentity?()
  }
}

// MARK: - 专属骨架

final class TiebaUserProfileSkeletonView: TiebaProfileSkeletonContainerView {
  private let contentGuide = UILayoutGuide()
  private let mainStack = UIStackView()
  private let rowsStack = UIStackView()
  private let errorView = TiebaProfileEmptyStateView()
  private var skeletonTab = ""
  private static let cardPadding: CGFloat = TiebaDesignSystem.Space.m
  private static var outerInset: CGFloat {
    TiebaListAppearance.cardMarginH + cardPadding
  }
  private lazy var contentOuterLeading = contentGuide.leadingAnchor.constraint(
    greaterThanOrEqualTo: leadingAnchor, constant: Self.outerInset)
  private lazy var contentOuterTrailing = contentGuide.trailingAnchor.constraint(
    lessThanOrEqualTo: trailingAnchor, constant: -Self.outerInset)
  private lazy var contentMaxWidth = contentGuide.widthAnchor.constraint(
    lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - Self.outerInset * 2)
  private lazy var contentFillWidth: NSLayoutConstraint = {
    let constraint = contentGuide.widthAnchor.constraint(
      equalTo: widthAnchor, constant: -Self.outerInset * 2)
    constraint.priority = UILayoutPriority(999)
    return constraint
  }()

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = true

    addLayoutGuide(contentGuide)
    mainStack.axis = .vertical
    mainStack.alignment = .fill
    mainStack.spacing = TiebaDesignSystem.Space.s
    mainStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(mainStack)
    rowsStack.axis = .vertical
    rowsStack.alignment = .fill
    rowsStack.spacing = TiebaDesignSystem.Space.ms
    rowsStack.translatesAutoresizingMaskIntoConstraints = false

    NSLayoutConstraint.activate([
      contentGuide.centerXAnchor.constraint(equalTo: centerXAnchor),
      contentOuterLeading,
      contentOuterTrailing,
      contentMaxWidth,
      contentFillWidth,

      mainStack.topAnchor.constraint(
        equalTo: safeAreaLayoutGuide.topAnchor,
        constant: TiebaDesignSystem.Space.s + TiebaDesignSystem.Space.xs),
      mainStack.leadingAnchor.constraint(equalTo: contentGuide.leadingAnchor),
      mainStack.trailingAnchor.constraint(equalTo: contentGuide.trailingAnchor),
      mainStack.bottomAnchor.constraint(
        lessThanOrEqualTo: bottomAnchor, constant: -TiebaDesignSystem.Space.l),
    ])

    errorView.isHidden = true
    mainStack.addArrangedSubview(makeProfileCardSkeleton())
    mainStack.addArrangedSubview(makeSegmentSkeleton())
    mainStack.addArrangedSubview(rowsStack)
    mainStack.addArrangedSubview(errorView)
    configure(tab: "threads")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    let inset = Self.outerInset
    if abs(contentOuterLeading.constant - inset) > 0.5 {
      contentOuterLeading.constant = inset
      contentOuterTrailing.constant = -inset
      contentMaxWidth.constant = TiebaLayout.maxContentWidth - inset * 2
      contentFillWidth.constant = -inset * 2
    }
    super.layoutSubviews()
  }

  func showLoading(tab: String) {
    isAccessibilityElement = true
    accessibilityLabel = "内容加载中"
    errorView.isHidden = true
    rowsStack.isHidden = false
    configure(tab: tab)
  }

  func showBlocked(onUnblock: @escaping () -> Void) {
    isAccessibilityElement = false
    rowsStack.isHidden = true
    errorView.isHidden = false
    errorView.configure(
      icon: "person.crop.circle.badge.minus", title: "已拉黑该用户",
      subtitle: "解除拉黑后可查看个人资料与动态", buttonTitle: "解除拉黑",
      buttonStyle: .primary, onButton: onUnblock)
    setNeedsLayout()
  }

  func showLoadError(_ message: String, onRetry: @escaping () -> Void) {
    isAccessibilityElement = false
    rowsStack.isHidden = true
    errorView.isHidden = false
    errorView.configure(
      icon: "exclamationmark.triangle",
      title: "加载失败",
      subtitle: message,
      buttonTitle: "重试",
      buttonStyle: .primary,
      onButton: onRetry
    )
    setNeedsLayout()
  }

  func configure(tab: String) {
    let normalized = ["threads", "replies", "forums"].contains(tab) ? tab : "threads"
    guard normalized != skeletonTab else { return }
    skeletonTab = normalized
    for view in rowsStack.arrangedSubviews {
      rowsStack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
    if normalized == "forums" {
      rowsStack.addArrangedSubview(makeForumRowsSkeleton())
    } else {
      rowsStack.addArrangedSubview(makeFeedRowSkeleton(withMedia: true))
      rowsStack.addArrangedSubview(makeFeedRowSkeleton(withMedia: false))
    }
    setNeedsLayout()
  }

  /// 骨架卡片跟随列表外观档：内容列落在 contentGuide（单层 16pt 栅格），卡面
  /// 向左/右各外扩 16pt，扁平档与页面连续、卡片档恢复卡面边距，与真实页头一致。
  private func wrapCard(_ card: TiebaProfileCardView) -> UIView {
    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false
    card.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(card)
    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(
        equalTo: container.leadingAnchor, constant: -Self.cardPadding),
      card.trailingAnchor.constraint(
        equalTo: container.trailingAnchor, constant: Self.cardPadding),
      card.topAnchor.constraint(equalTo: container.topAnchor),
      card.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
    return container
  }

  private func makeListCard() -> TiebaProfileCardView {
    TiebaProfileCardView(surface: .primary, followsListAppearance: true)
  }

  private func makeProfileCardSkeleton() -> UIView {
    let card = makeListCard()
    let stack = UIStackView()
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = TiebaDesignSystem.Space.ms
    stack.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(
        equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      stack.trailingAnchor.constraint(
        equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      stack.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),
      stack.bottomAnchor.constraint(
        equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
    ])

    let avatar = makeBone(radius: 38)
    NSLayoutConstraint.activate([
      avatar.widthAnchor.constraint(equalToConstant: 76),
      avatar.heightAnchor.constraint(equalToConstant: 76),
    ])
    let info = UIStackView()
    info.axis = .vertical
    info.alignment = .leading
    info.spacing = TiebaDesignSystem.Space.s
    let name = makeBar(height: 20)
    let handle = makeBar(height: 12)
    let intro1 = makeBar(height: 12)
    let intro2 = makeBar(height: 12)
    NSLayoutConstraint.activate([
      name.widthAnchor.constraint(equalToConstant: 132),
      handle.widthAnchor.constraint(equalToConstant: 92),
      intro1.widthAnchor.constraint(equalToConstant: 168),
      intro2.widthAnchor.constraint(equalToConstant: 118),
    ])
    for bar in [name, handle, intro1, intro2] { info.addArrangedSubview(bar) }
    let topRow = UIStackView(arrangedSubviews: [avatar, info])
    topRow.axis = .horizontal
    topRow.alignment = .top
    topRow.spacing = TiebaDesignSystem.Space.ms
    stack.addArrangedSubview(topRow)

    let follow = makeBar(height: 44, radius: TiebaDesignSystem.Radius.media)
    stack.addArrangedSubview(follow)
    // 固定宽骨块必须包一层 holder：纵向 .fill 栈会要求 arrangedSubview 铺满整列，
    // 直接把 width == 88 下在它身上会把整列骨架压成 88pt 宽。
    let details = makeBar(height: 14)
    let detailsHolder = UIView()
    detailsHolder.translatesAutoresizingMaskIntoConstraints = false
    detailsHolder.addSubview(details)
    stack.addArrangedSubview(detailsHolder)
    NSLayoutConstraint.activate([
      details.leadingAnchor.constraint(equalTo: detailsHolder.leadingAnchor),
      details.topAnchor.constraint(equalTo: detailsHolder.topAnchor),
      details.bottomAnchor.constraint(equalTo: detailsHolder.bottomAnchor),
      details.widthAnchor.constraint(equalToConstant: 88),
    ])
    let line = TiebaProfileHairlineView()
    stack.addArrangedSubview(line)
    let stats = UIStackView()
    stats.axis = .horizontal
    stats.distribution = .fillEqually
    stats.alignment = .center
    for _ in 0..<3 {
      let column = UIStackView()
      column.axis = .vertical
      column.alignment = .center
      column.spacing = TiebaDesignSystem.Space.xs
      let value = makeBar(height: 16)
      let label = makeBar(height: 10)
      value.widthAnchor.constraint(equalToConstant: 34).isActive = true
      label.widthAnchor.constraint(equalToConstant: 26).isActive = true
      column.addArrangedSubview(value)
      column.addArrangedSubview(label)
      stats.addArrangedSubview(column)
    }
    stack.addArrangedSubview(stats)
    return wrapCard(card)
  }

  private func makeSegmentSkeleton() -> UIView {
    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false
    let row = UIStackView()
    row.axis = .horizontal
    row.distribution = .fillEqually
    row.alignment = .center
    row.translatesAutoresizingMaskIntoConstraints = false
    for _ in 0..<3 {
      let bar = makeBar(height: 14)
      bar.widthAnchor.constraint(equalToConstant: 44).isActive = true
      let holder = UIView()
      holder.translatesAutoresizingMaskIntoConstraints = false
      holder.addSubview(bar)
      NSLayoutConstraint.activate([
        bar.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
        bar.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
      ])
      row.addArrangedSubview(holder)
    }
    let line = TiebaProfileHairlineView()
    container.addSubview(row)
    container.addSubview(line)
    NSLayoutConstraint.activate([
      container.heightAnchor.constraint(equalToConstant: TiebaProfileMetrics.segmentHeight),
      row.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      row.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      row.topAnchor.constraint(equalTo: container.topAnchor),
      row.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      line.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      line.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      line.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
    return container
  }

  private func makeForumRowsSkeleton() -> UIView {
    let card = makeListCard()
    let stack = UIStackView()
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 0
    stack.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
      stack.topAnchor.constraint(equalTo: card.topAnchor),
      stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
    ])
    for index in 0..<4 {
      let row = UIView()
      let avatar = makeBone(radius: 22)
      let name = makeBar(height: 16)
      let meta = makeBar(height: 11)
      NSLayoutConstraint.activate([
        avatar.widthAnchor.constraint(equalToConstant: 44),
        avatar.heightAnchor.constraint(equalToConstant: 44),
        name.widthAnchor.constraint(equalToConstant: 136),
        meta.widthAnchor.constraint(equalToConstant: 84),
      ])
      let text = UIStackView(arrangedSubviews: [name, meta])
      text.axis = .vertical
      text.alignment = .leading
      text.spacing = TiebaDesignSystem.Space.s
      let rowStack = UIStackView(arrangedSubviews: [avatar, text])
      rowStack.axis = .horizontal
      rowStack.alignment = .center
      rowStack.spacing = TiebaDesignSystem.Space.ms
      rowStack.translatesAutoresizingMaskIntoConstraints = false
      row.addSubview(rowStack)
      NSLayoutConstraint.activate([
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 64),
        rowStack.leadingAnchor.constraint(
          equalTo: row.leadingAnchor, constant: TiebaDesignSystem.Space.m),
        rowStack.trailingAnchor.constraint(
          lessThanOrEqualTo: row.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
        rowStack.topAnchor.constraint(
          greaterThanOrEqualTo: row.topAnchor, constant: TiebaDesignSystem.Space.ms),
        rowStack.bottomAnchor.constraint(
          lessThanOrEqualTo: row.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
        rowStack.centerYAnchor.constraint(equalTo: row.centerYAnchor),
      ])
      stack.addArrangedSubview(row)
      if index < 3 {
        let line = TiebaProfileHairlineView()
        line.setContentHuggingPriority(.required, for: .vertical)
        stack.addArrangedSubview(line)
      }
    }
    return wrapCard(card)
  }

  private func makeFeedRowSkeleton(withMedia: Bool) -> UIView {
    let card = makeListCard()
    let stack = UIStackView()
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = TiebaDesignSystem.Space.s
    stack.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(
        equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      stack.trailingAnchor.constraint(
        equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      stack.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),
      stack.bottomAnchor.constraint(
        equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
    ])
    let avatar = makeBone(radius: 16)
    NSLayoutConstraint.activate([
      avatar.widthAnchor.constraint(equalToConstant: 32),
      avatar.heightAnchor.constraint(equalToConstant: 32),
    ])
    let author = makeBar(height: 14)
    author.widthAnchor.constraint(equalToConstant: 96).isActive = true
    let time = makeBar(height: 10)
    time.widthAnchor.constraint(equalToConstant: 52).isActive = true
    let authorStack = UIStackView(arrangedSubviews: [author, time])
    authorStack.axis = .vertical
    authorStack.alignment = .leading
    authorStack.spacing = TiebaDesignSystem.Space.xs
    let header = UIStackView(arrangedSubviews: [avatar, authorStack])
    header.axis = .horizontal
    header.alignment = .center
    header.spacing = TiebaDesignSystem.Space.s
    stack.addArrangedSubview(header)

    let title = makeBar(height: 17)
    stack.addArrangedSubview(title)
    let line1 = makeBar(height: 13)
    stack.addArrangedSubview(line1)
    // 第二行只占 62%：不能把宽度比例约束直接下在 .fill 纵向栈的 arrangedSubview 上
    // （栈本身要求它铺满 stack 宽，两个 required 约束互相冲突会把整列骨架压窄），
    // 必须包一层容器再让骨块左对齐取比例宽。
    let line2 = makeBar(height: 13)
    let line2Holder = UIView()
    line2Holder.translatesAutoresizingMaskIntoConstraints = false
    line2Holder.addSubview(line2)
    stack.addArrangedSubview(line2Holder)
    NSLayoutConstraint.activate([
      line2Holder.heightAnchor.constraint(equalToConstant: 13),
      line2.leadingAnchor.constraint(equalTo: line2Holder.leadingAnchor),
      line2.topAnchor.constraint(equalTo: line2Holder.topAnchor),
      line2.bottomAnchor.constraint(equalTo: line2Holder.bottomAnchor),
      line2.widthAnchor.constraint(equalTo: stack.widthAnchor, multiplier: 0.62),
    ])
    if withMedia {
      let media = makeBar(height: 132, radius: TiebaDesignSystem.Radius.media)
      stack.addArrangedSubview(media)
    }
    let footer = makeBar(height: 12)
    let footerHolder = UIView()
    footerHolder.translatesAutoresizingMaskIntoConstraints = false
    footerHolder.addSubview(footer)
    stack.addArrangedSubview(footerHolder)
    NSLayoutConstraint.activate([
      footer.leadingAnchor.constraint(equalTo: footerHolder.leadingAnchor),
      footer.topAnchor.constraint(equalTo: footerHolder.topAnchor),
      footer.bottomAnchor.constraint(equalTo: footerHolder.bottomAnchor),
      footer.widthAnchor.constraint(equalToConstant: 140),
    ])
    return wrapCard(card)
  }
}
