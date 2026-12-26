// TiebaThreadViewController 的 chrome 片：顶栏吧头像/吧名阅读上下文条目 + 底部阅读工具栏。
//
// 顶部：保留 TiebaThreadForumAvatarItem（吧头像 + 吧名，点击进吧）；滚动后标题渐进出现
// （单行截断，吧名缩为小号次级信息，轻量 alpha/transform，Reduce Motion 直接终态）。
// 底部：内容列宽实色工具栏（16 圆角 + 1px 中性细线，无玻璃/重阴影），
// 「回复（主操作） 点赞 收藏 更多」，52pt 高 / 44pt 命中；回复业务缺失时点击给诚实提示。

import UIKit

// MARK: - 顶栏吧头像 + 吧名 / 滚动后标题上下文

/// 右侧导航条目：吧头像 + 吧名（点击进吧）。滚动后主标题渐显（单行截断），
/// 吧名缩为小号次级信息；宽高在文本变化时一次算好，滚动期只改 alpha/transform。
final class TiebaThreadForumAvatarItem: UIView, UIGestureRecognizerDelegate {
  private static let avatarSide: CGFloat = 30
  private static let spacing: CGFloat = 6
  /// 胶囊内左右内边距：文字/头像不贴着胶囊边缘（需求：别完全贴着）。
  private static let horizontalPadding: CGFloat = 6
  /// 吧名最大宽度：再长就省略（导航栏右侧两侧都要留出返回按钮的空间）。
  private static let maxNameWidth: CGFloat = 92
  /// 滚动后标题最大宽度（单行截断）。
  private static let maxTitleWidth: CGFloat = 140
  /// 两行态（标题 + 小号吧名）需要的最小高度；标准导航栏仍为 44，不抬高栏高。
  private static let itemHeight: CGFloat = 42

  let button = TiebaBarAvatarButton(frame: CGRect(x: 0, y: 0, width: 30, height: 30))
  /// 整块胶囊（吧名文字 / 内边距空白 / 头像）共用同一个点击动作。
  var onTap: (() -> Void)? {
    didSet { button.onTap = onTap }
  }
  private let nameLabel = UILabel()
  private let readingTitleLabel = UILabel()
  private let readingForumLabel = UILabel()
  /// 进帖来源（话题/热榜）次级小字：仅在吧名态与吧名组成两行，滚动后随标题渐显淡出，
  /// 与吧名/标题共用同一 42pt 高度，不新增卡片也不抬高导航栏；长文案单行截断、AX 读完整。
  private let readingSourceLabel = UILabel()
  private var contentWidth = TiebaThreadForumAvatarItem.avatarSide
  private var rawName = ""
  private var rawTitle = ""
  private var rawSource = ""
  /// 已落到 label 的标题（供滚动热路径 O(1) 判断，避免每帧重建富文本/布局）。
  private(set) var readingTitleForCache = ""
  private var readingProgress: CGFloat = 0
  private var contentSizeRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(button)
    nameLabel.font = Self.nameFont()
    nameLabel.textColor = TiebaChromeTheme.current.navTint
    nameLabel.lineBreakMode = .byTruncatingTail
    nameLabel.textAlignment = .left
    nameLabel.isUserInteractionEnabled = false
    nameLabel.isAccessibilityElement = false
    addSubview(nameLabel)

    readingTitleLabel.font = Self.nameFont()
    readingTitleLabel.textColor = TiebaChromeTheme.current.navTint
    readingTitleLabel.lineBreakMode = .byTruncatingTail
    readingTitleLabel.numberOfLines = 1
    readingTitleLabel.isUserInteractionEnabled = false
    readingTitleLabel.isAccessibilityElement = false
    readingTitleLabel.alpha = 0
    addSubview(readingTitleLabel)

    readingForumLabel.font = Self.subtitleFont()
    readingForumLabel.textColor = TiebaAccessibleColors.metadata
    readingForumLabel.lineBreakMode = .byTruncatingTail
    readingForumLabel.numberOfLines = 1
    readingForumLabel.isUserInteractionEnabled = false
    readingForumLabel.isAccessibilityElement = false
    readingForumLabel.alpha = 0
    addSubview(readingForumLabel)

    readingSourceLabel.font = Self.subtitleFont()
    readingSourceLabel.textColor = TiebaAccessibleColors.metadata
    readingSourceLabel.lineBreakMode = .byTruncatingTail
    readingSourceLabel.numberOfLines = 1
    readingSourceLabel.isUserInteractionEnabled = false
    readingSourceLabel.isAccessibilityElement = false
    readingSourceLabel.alpha = 0
    addSubview(readingSourceLabel)

    // 整块 customView 都由按钮 + 文字组成，文字/空白也进吧（点在哪都进吧）。
    let tap = UITapGestureRecognizer(target: self, action: #selector(handleCapsuleTap))
    tap.delegate = self
    addGestureRecognizer(tap)
    // 导航栏 customView 不随 Dynamic Type 自动重排：字号/最大宽度变了要重算
    // intrinsicContentSize，否则放大字号后吧名仍按旧宽度截断。
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (item: TiebaThreadForumAvatarItem, _: UITraitCollection) in
      item.refreshTypography()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private static func nameFont() -> UIFont {
    // 导航栏 customView 高度有限：字号放大封顶 17pt，避免 AX 档行高超过栏高被裁。
    let appScaled = max(13 * max(TiebaTypography.uiScale(), 0.1), 1)
    let base = UIFont.systemFont(ofSize: appScaled, weight: .semibold)
    return UIFontMetrics(forTextStyle: .footnote).scaledFont(
      for: base,
      maximumPointSize: max(17, appScaled)
    )
  }

  private static func subtitleFont() -> UIFont {
    let appScaled = max(11 * max(TiebaTypography.uiScale(), 0.1), 1)
    let base = UIFont.systemFont(ofSize: appScaled, weight: .regular)
    return UIFontMetrics(forTextStyle: .caption1).scaledFont(
      for: base,
      maximumPointSize: max(13, appScaled)
    )
  }

  private func refreshTypography() {
    nameLabel.font = Self.nameFont()
    readingTitleLabel.font = Self.nameFont()
    readingForumLabel.font = Self.subtitleFont()
    readingSourceLabel.font = Self.subtitleFont()
    reloadMetrics()
  }

  /// 当前主题色（复用缓存 item 时同步刷新）。
  func applyThemeColors() {
    nameLabel.textColor = TiebaChromeTheme.current.navTint
    readingTitleLabel.textColor = TiebaChromeTheme.current.navTint
    readingForumLabel.textColor = TiebaAccessibleColors.metadata
    readingSourceLabel.textColor = TiebaAccessibleColors.metadata
  }

  /// 吧名隐藏偏好生效时（rawName 为空）也不单独露出阅读来源文字，避免违背「只留头像」偏好。
  private var displayedSource: String {
    rawName.isEmpty || rawSource.isEmpty ? "" : rawSource
  }

  /// 进帖来源上下文（话题/热榜）：由页面在 init 一次性消费后同步本地标签（空串 = 深链无来源，不显示）。
  func setReadingSource(_ label: String) {
    let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed != rawSource else { return }
    rawSource = trimmed
    reloadMetrics()
  }

  /// issue #8：头像旁显示吧名（如「iphone吧」→ 已有「吧」后缀时不再重复拼）。
  func setForumName(_ name: String) {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed != rawName else { return }
    rawName = trimmed
    reloadMetrics()
  }

  /// 帖子标题（滚动后渐进显示；空串 = 暂无标题，保持吧名态）。
  func setThreadTitle(_ title: String) {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed != rawTitle else { return }
    rawTitle = trimmed
    reloadMetrics()
  }

  /// 0 = 吧名态；1 = 标题态。直接映射滚动进度，只在变化 > 0.05 时更新；
  /// Reduce Motion 下直接落终态（0 或 1）。
  func setReadingProgress(_ progress: CGFloat) {
    let clamped = min(max(progress, 0), 1)
    let target: CGFloat
    if TiebaReduceMotion.isEnabled {
      target = clamped >= 0.5 ? 1 : 0
    } else {
      target = (clamped * 20).rounded() / 20
    }
    guard abs(target - readingProgress) > 0.0001 else { return }
    readingProgress = target
    applyReadingAppearance()
  }

  private func reloadMetrics() {
    let forumText = rawName.isEmpty
      ? ""
      : (rawName.hasSuffix("吧") ? rawName : rawName + "吧")
    let sourceText = displayedSource
    nameLabel.text = forumText
    readingTitleLabel.text = rawTitle
    readingTitleForCache = rawTitle
    readingForumLabel.text = forumText
    readingSourceLabel.text = sourceText
    let hasText = !forumText.isEmpty || !rawTitle.isEmpty || !sourceText.isEmpty
    if !hasText {
      contentWidth = Self.avatarSide
    } else {
      let nameWidth = min(
        ceil((forumText as NSString).size(withAttributes: [.font: nameLabel.font as Any]).width),
        Self.maxNameWidth
      )
      let subtitleWidth = min(
        ceil((forumText as NSString).size(withAttributes: [.font: readingForumLabel.font as Any]).width),
        Self.maxTitleWidth
      )
      let titleWidth = rawTitle.isEmpty
        ? 0
        : min(
          ceil((rawTitle as NSString).size(withAttributes: [.font: readingTitleLabel.font as Any]).width),
          Self.maxTitleWidth
        )
      let sourceWidth = sourceText.isEmpty
        ? 0
        : min(
          ceil((sourceText as NSString).size(withAttributes: [.font: readingSourceLabel.font as Any]).width),
          Self.maxTitleWidth
        )
      var textWidth = nameWidth
      if !rawTitle.isEmpty {
        textWidth = max(textWidth, titleWidth, subtitleWidth)
      }
      if !sourceText.isEmpty {
        textWidth = max(textWidth, sourceWidth)
      }
      contentWidth =
        Self.horizontalPadding * 2 + Self.avatarSide + Self.spacing + textWidth
    }
    invalidateIntrinsicContentSize()
    setNeedsLayout()
    applyReadingAppearance()
  }

  private func applyReadingAppearance() {
    let p: CGFloat = rawTitle.isEmpty ? 0 : readingProgress
    let sourceText = displayedSource
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    nameLabel.alpha = 1 - p
    readingTitleLabel.alpha = p
    readingForumLabel.alpha = p
    readingSourceLabel.alpha = sourceText.isEmpty ? 0 : 1 - p
    let offset = (1 - p) * 3
    readingTitleLabel.transform = CGAffineTransform(translationX: 0, y: offset)
    readingForumLabel.transform = CGAffineTransform(translationX: 0, y: offset)
    // 完整可读：吧名态下读屏值 = 进帖来源（单行截断只影响视觉）；标题态读标题。
    if !rawTitle.isEmpty && p >= 0.5 {
      button.accessibilityValue = rawTitle
    } else if !sourceText.isEmpty {
      button.accessibilityValue = sourceText
    } else {
      button.accessibilityValue = nil
    }
    CATransaction.commit()
  }

  override var intrinsicContentSize: CGSize {
    CGSize(width: contentWidth, height: Self.itemHeight)
  }

  @objc private func handleCapsuleTap() {
    onTap?()
  }

  /// 头像按钮自己处理 .touchUpInside 与按压高光；其余区域交给整块胶囊手势，避免同一次点击触发两次。
  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldReceive touch: UITouch
  ) -> Bool {
    guard let touched = touch.view else { return true }
    return touched !== button && !touched.isDescendant(of: button)
  }

  /// 导航栏里的 customView 高 42pt：扩到 44pt 命中区，避免吧名/头像点不中。
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    let dy = max(0, (44 - bounds.height) / 2)
    let dx = max(0, (44 - bounds.width) / 2)
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let side = Self.avatarSide
    let pad = Self.horizontalPadding
    let hasName = nameLabel.text?.isEmpty == false
    let hasTitle = rawTitle.isEmpty == false
    let hasSource = readingSourceLabel.text?.isEmpty == false
    let hasText = hasName || hasTitle || hasSource
    let left = hasText ? pad : 0
    let right = hasText ? pad : 0
    // 头像钉在最右、文字在左：导航栏右侧 item 的视觉重心与系统返回按钮对称。
    button.frame = CGRect(
      x: bounds.width - right - side,
      y: (bounds.height - side) / 2,
      width: side,
      height: side
    )
    let textX = left
    let textWidth = max(bounds.width - left - right - side - Self.spacing, 0)
    let titleHeight = ceil(readingTitleLabel.font.lineHeight)
    let subtitleHeight = ceil(readingForumLabel.font.lineHeight)
    if hasSource {
      // 有来源上下文时初始态与标题态同为「主行 + 次级小字」两行：共用 42pt 高度，
      // 吧名/标题与来源/吧名分别在同一基线上交叉淡入淡出，不移动、不裁切、不增高栏。
      let total = titleHeight + subtitleHeight
      let y0 = max((bounds.height - total) / 2, 0)
      nameLabel.frame = CGRect(x: textX, y: y0, width: textWidth, height: titleHeight)
      readingTitleLabel.frame = CGRect(x: textX, y: y0, width: textWidth, height: titleHeight)
      readingSourceLabel.frame = CGRect(
        x: textX, y: y0 + titleHeight, width: textWidth, height: subtitleHeight
      )
      readingForumLabel.frame = CGRect(
        x: textX, y: y0 + titleHeight, width: textWidth, height: subtitleHeight
      )
    } else {
      nameLabel.frame = CGRect(x: textX, y: 0, width: textWidth, height: bounds.height)
      let total = titleHeight + subtitleHeight
      let y0 = max((bounds.height - total) / 2, 0)
      readingTitleLabel.frame = CGRect(
        x: textX, y: y0, width: textWidth, height: titleHeight
      )
      readingForumLabel.frame = CGRect(
        x: textX, y: y0 + titleHeight, width: textWidth, height: subtitleHeight
      )
      readingSourceLabel.frame = .zero
    }
  }
}

// MARK: - 底部阅读工具栏（回复主操作 / 点赞 / 收藏 / 更多）

final class TiebaThreadFloatingBar: TiebaReadingBarSurfaceView {
  enum Action {
    case reply
    case copyLink
    case agree
    case collect
    case more
  }

  var onAction: ((Action) -> Void)?

  /// 内容列宽工具栏：保持 52pt 高 + 44pt 命中；宽度与内容列一致（iPhone 16 边距 /
  /// iPad 700 居中），不再 84% 悬浮胶囊。
  static let height: CGFloat = TiebaThreadReadingStyle.bottomBarHeight
  /// 距安全区底部的固定间隙（与列表底部预留同一组常量，避免显隐跳动/遮挡末行）。
  static let bottomMargin: CGFloat = TiebaThreadReadingStyle.bottomBarBottomMargin
  /// 列表内容与操作栏之间的呼吸间距。
  static let contentClearance: CGFloat = TiebaThreadReadingStyle.bottomBarClearance
  /// 列表底部为操作栏预留的总高度（不含 safeAreaInsets.bottom）。
  static var contentInset: CGFloat { TiebaThreadReadingStyle.bottomBarContentInset }

  private let replyButton = TiebaReadingBarButton(frame: .zero)
  private let agreeButton = TiebaReadingBarButton(frame: .zero)
  private let collectButton = TiebaReadingBarButton(frame: .zero)
  private let moreButton = TiebaReadingBarButton(frame: .zero)
  private let buttonStack = UIStackView()
  private var palette: TiebaFeedRowPalette = .default
  /// 只在真正变化时播选中脉冲；每次数据落地/主题重配不重复起动画。
  private var observedHasAgree: Bool?
  private var observedIsCollected: Bool?
  private var observedZanNum: Int?
  private var observedPalette: TiebaFeedRowPalette?

  /// registerForTraitChanges 的返回值需持有，否则登记会随令牌释放失效。
  private var traitRegistration: UITraitChangeRegistration?
  /// 应用内界面字号偏好观察：设置页改字号时实时更新栏内文字并重排。
  private var typographyObservation: TiebaPreferenceObservation?

  private var barHidden = false
  /// 滚动方向门：累积 ΔY > 14pt 才翻转（上游 ListView.swift:1023-1029），见 TiebaScrollDirectionGate。
  private var scrollDirectionGate = TiebaScrollDirectionGate()

  override init(frame: CGRect) {
    super.init(frame: frame)
    buttonStack.axis = .horizontal
    buttonStack.distribution = .fillEqually
    buttonStack.alignment = .fill
    for button in [replyButton, agreeButton, collectButton, moreButton] {
      buttonStack.addArrangedSubview(button)
    }
    addSubview(buttonStack)
    replyButton.addTarget(self, action: #selector(handleReply), for: .touchUpInside)
    agreeButton.addTarget(self, action: #selector(handleAgree), for: .touchUpInside)
    collectButton.addTarget(self, action: #selector(handleCollect), for: .touchUpInside)
    moreButton.addTarget(self, action: #selector(handleMore), for: .touchUpInside)
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (bar: TiebaThreadFloatingBar, _: UITraitCollection) in
      bar.applyPaletteInternal()
    }
    typographyObservation = TiebaPreferenceChange.observe(keys: [
      TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey,
      TiebaTypography.followsBodyKey, TiebaTypography.legacyScaleKey,
    ]) { [weak self] in
      self?.applyPaletteInternal()
    }
    applyPaletteInternal()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func configure(hasAgree: Bool, zanNum: Int, isCollected: Bool, palette: TiebaFeedRowPalette) {
    let previousHasAgree = observedHasAgree
    let previousIsCollected = observedIsCollected
    let previousZanNum = observedZanNum
    // 数据落地/翻页会反复以同一状态调用 configure：状态与色板都没变时直接返回。
    if let previousHasAgree, let previousIsCollected, let previousZanNum,
       previousHasAgree == hasAgree,
       previousIsCollected == isCollected,
       previousZanNum == zanNum,
       observedPalette == palette
    {
      return
    }
    observedHasAgree = hasAgree
    observedIsCollected = isCollected
    observedZanNum = zanNum
    observedPalette = palette
    self.palette = palette
    applyPaletteInternal()
    if window != nil, let previousHasAgree {
      if previousHasAgree != hasAgree {
        TiebaInteractiveMotion.pulse(agreeButton, from: 0.9)
      } else if let previousZanNum, previousZanNum != zanNum {
        TiebaInteractiveMotion.pulse(agreeButton, from: 0.92)
      }
    }
    if window != nil, let previousIsCollected, previousIsCollected != isCollected {
      TiebaInteractiveMotion.pulse(collectButton, from: 0.9)
    }
  }

  private func applyPaletteInternal() {
    let hasAgree = observedHasAgree ?? false
    let zanNum = observedZanNum ?? 0
    let isCollected = observedIsCollected ?? false
    let palette = palette
    applySurface(palette: palette, traits: traitCollection)
    replyButton.configure(
      icon: "bubble.left",
      title: "回复",
      count: nil,
      emphasis: .primary,
      iconTint: palette.primary,
      titleTint: palette.primary,
      fill: palette.primary.withAlphaComponent(0.14),
      palette: palette
    )
    replyButton.accessibilityLabel = "回复"
    replyButton.accessibilityHint = "当前版本暂不支持回复"
    agreeButton.configure(
      icon: hasAgree ? "heart.fill" : "heart",
      title: hasAgree ? "已赞" : "点赞",
      count: zanNum > 0 ? TiebaForumFormat.count(zanNum) : nil,
      emphasis: .standard,
      iconTint: hasAgree ? palette.liked : TiebaAccessibleColors.icon,
      titleTint: TiebaAccessibleColors.metadata,
      fill: .clear,
      palette: palette
    )
    agreeButton.accessibilityLabel = hasAgree ? "取消点赞" : "点赞"
    agreeButton.accessibilityTraits = hasAgree ? [.button, .selected] : .button
    agreeButton.accessibilityValue = zanNum > 0 ? "\(zanNum)" : nil
    collectButton.configure(
      icon: isCollected ? "star.fill" : "star",
      title: "收藏",
      count: nil,
      emphasis: .standard,
      iconTint: isCollected ? palette.warning : TiebaAccessibleColors.icon,
      titleTint: TiebaAccessibleColors.metadata,
      fill: .clear,
      palette: palette
    )
    collectButton.accessibilityLabel = isCollected ? "取消收藏" : "收藏"
    collectButton.accessibilityTraits = isCollected ? [.button, .selected] : .button
    collectButton.accessibilityValue = isCollected ? "已收藏" : nil
    moreButton.configure(
      icon: "ellipsis",
      title: "更多",
      count: nil,
      emphasis: .standard,
      iconTint: TiebaAccessibleColors.metadata,
      titleTint: TiebaAccessibleColors.metadata,
      fill: .clear,
      palette: palette
    )
    moreButton.accessibilityLabel = "更多操作"
    moreButton.accessibilityHint = "复制链接、收藏、排序或分享"
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    buttonStack.frame = bounds.insetBy(dx: 4, dy: 4)
  }

  /// 滚动自动隐藏（旧实现的上下阈值 ±0.3）。
  /// 方向按手指判：手指上滑（翻看后面的楼）⇒ 收起；手指下滑（往回翻）⇒ 露出。
  func handleScroll(_ scrollView: UIScrollView) {
    let y = scrollView.contentOffset.y
    let isAtTop = y + scrollView.adjustedContentInset.top <= 10
    if isAtTop {
      if barHidden { setBarHidden(false) }
      scrollDirectionGate = TiebaScrollDirectionGate()
      return
    }
    let inset = scrollView.adjustedContentInset
    let minY = -inset.top
    let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
    let clampedY = min(max(y, minY), maxY)
    guard let direction = scrollDirectionGate.update(
      contentOffsetY: clampedY,
      validRange: minY...maxY
    ) else { return }
    switch direction {
    case .forward:
      if !barHidden { setBarHidden(true) }
    case .backward:
      if barHidden { setBarHidden(false) }
    }
  }

  /// 程序化回顶后同步浮条：scrollToTop 会掐掉 didScroll 回调，若不显式复位，
  /// 排序/跳页落顶后浮条可能仍停在屏幕外。
  func resetAtTop() {
    scrollDirectionGate = TiebaScrollDirectionGate()
    if barHidden { setBarHidden(false) }
  }

  private func setBarHidden(_ value: Bool) {
    guard value != barHidden else { return }
    barHidden = value
    // 滑出屏幕后同步退出读屏焦点与命中，避免 VoiceOver 仍聚焦/触发屏外按钮。
    isUserInteractionEnabled = !value
    accessibilityElementsHidden = value
    let offset: CGFloat = value ? 120 : 0
    // 显隐只由方向门翻转触发；短 easeOut 纯位移（无弹簧），Reduce Motion 直接落终态。
    animateBarTransform(
      to: CATransform3DMakeTranslation(0, offset, 0),
      duration: TiebaAnimationDuration.fastFade
    )
  }

  /// 返回帖子页 / 首次上屏时来一记很短的浮入：位移 10pt、0.98→1，无弹跳，
  /// Reduce Motion 直接终态。
  func playEntranceIfNeeded() {
    guard window != nil, isHidden == false, barHidden == false else { return }
    let start = CATransform3DConcat(
      CATransform3DMakeScale(0.98, 0.98, 1),
      CATransform3DMakeTranslation(0, 10, 0)
    )
    animateBarTransform(
      from: start,
      to: CATransform3DIdentity,
      duration: TiebaAnimationDuration.tapFeedback
    )
  }

  /// 浮条位移过渡统一入口（纯位移、短 easeOut、可从 presentation 当前位置打断）。
  private func animateBarTransform(
    from explicitFrom: CATransform3D? = nil,
    to target: CATransform3D,
    duration: CFTimeInterval
  ) {
    let key = "tieba.floating.visibility"
    let from = explicitFrom ?? layer.presentation()?.transform ?? layer.transform
    layer.removeAnimation(forKey: key)
    layer.transform = target
    guard duration > 0, !TiebaReduceMotion.isEnabled else { return }
    let animation = CABasicAnimation(keyPath: "transform")
    animation.fromValue = NSValue(caTransform3D: from)
    animation.toValue = NSValue(caTransform3D: target)
    animation.duration = duration
    animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
    animation.fillMode = .forwards
    animation.isRemovedOnCompletion = true
    TiebaAnimationFrameRate.align(animation, to: self)
    layer.add(animation, forKey: key)
  }

  @objc private func handleReply() { onAction?(.reply) }
  @objc private func handleAgree() { onAction?(.agree) }
  @objc private func handleCollect() { onAction?(.collect) }
  @objc private func handleMore() { onAction?(.more) }
}
