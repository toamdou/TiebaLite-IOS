// TiebaThreadViewController 的 chrome 片（原 +Part.swift 的视图类部分搬出，逐字搬运；
// 成员跨文件可见性只在确实被引用的那一处放宽）。
//
// 顶栏吧头像外壳（customView 被系统按条形拉伸时头像也不会变胶囊）与底部浮动胶囊
// （复制链接 / 帖点赞 / 收藏 / 更多）。

import UIKit

// MARK: - 顶栏吧头像（方形外壳：customView 被系统按条形拉伸时头像也不会变胶囊）

/// TiebaBarAvatarButton 的圆角按 init 尺寸（30/2）一次算好，栏内 customView 在
/// iOS 26 会被拉伸（宽 > 高）→ 圆角 15 < 宽/2 即药丸。外壳自己可被拉伸，但把按钮
/// 恒钉在 30×30 正方里，头像永远是正圆。
final class TiebaThreadForumAvatarItem: UIView, UIGestureRecognizerDelegate {
  private static let avatarSide: CGFloat = 30
  private static let spacing: CGFloat = 6
  /// 胶囊内左右内边距：文字/头像不贴着胶囊边缘（需求：别完全贴着）。
  private static let horizontalPadding: CGFloat = 6
  /// 吧名最大宽度：再长就省略（导航栏右侧两侧都要留出返回按钮的空间）。
  private static let maxNameWidth: CGFloat = 92

  let button = TiebaBarAvatarButton(frame: CGRect(x: 0, y: 0, width: 30, height: 30))
  /// 整块胶囊（吧名文字 / 内边距空白 / 头像）共用同一个点击动作。
  var onTap: (() -> Void)? {
    didSet { button.onTap = onTap }
  }
  private let nameLabel = UILabel()
  private var contentWidth = TiebaThreadForumAvatarItem.avatarSide
  private var rawName = ""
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
    // 整块 customView 都由按钮 + 文字组成，文字/空白也进吧（点在哪都进吧）。
    addSubview(nameLabel)
    let tap = UITapGestureRecognizer(target: self, action: #selector(handleCapsuleTap))
    tap.delegate = self
    addGestureRecognizer(tap)
    // 导航栏 customView 不随 Dynamic Type 自动重排：字号/最大宽度变了要重算
    // intrinsicContentSize，否则放大字号后吧名仍按旧宽度截断。
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (item: TiebaThreadForumAvatarItem, _: UITraitCollection) in
      item.nameLabel.font = TiebaThreadForumAvatarItem.nameFont()
      item.updateNameMetrics()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private static func nameFont() -> UIFont {
    // 导航栏 customView 高度恒 30pt：字号放大封顶 17pt，避免 AX 档行高超过栏高被裁。
    let appScaled = max(13 * max(TiebaTypography.uiScale(), 0.1), 1)
    let base = UIFont.systemFont(ofSize: appScaled, weight: .semibold)
    return UIFontMetrics(forTextStyle: .footnote).scaledFont(
      for: base,
      maximumPointSize: max(17, appScaled)
    )
  }

  /// issue #8：头像旁显示吧名（如「iphone吧」→ 已有「吧」后缀时不再重复拼）。
  func setForumName(_ name: String) {
    rawName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    updateNameMetrics()
  }

  private func updateNameMetrics() {
    guard !rawName.isEmpty else {
      nameLabel.text = nil
      contentWidth = Self.avatarSide
      invalidateIntrinsicContentSize()
      setNeedsLayout()
      return
    }
    let text = rawName.hasSuffix("吧") ? rawName : rawName + "吧"
    nameLabel.text = text
    let textWidth = ceil(
      (text as NSString).size(
        withAttributes: [.font: nameLabel.font as Any]
      ).width)
    contentWidth =
      Self.horizontalPadding * 2 + Self.avatarSide + Self.spacing
      + min(textWidth, Self.maxNameWidth)
    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  override var intrinsicContentSize: CGSize { CGSize(width: contentWidth, height: Self.avatarSide) }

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

  /// 导航栏里的 customView 高 30pt：扩到 44pt 命中区，避免吧名/头像点不中。
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    let dy = max(0, (44 - bounds.height) / 2)
    let dx = max(0, (44 - bounds.width) / 2)
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let side = Self.avatarSide
    let pad = Self.horizontalPadding
    // 只有头像时保持旧的紧凑尺寸（胶囊贴着头像），带吧名时左右各留 pad。
    let hasName = nameLabel.text?.isEmpty == false
    let left = hasName ? pad : 0
    let right = hasName ? pad : 0
    // 头像钉在最右、文字在左：导航栏右侧 item 的视觉重心与系统返回按钮对称。
    button.frame = CGRect(
      x: bounds.width - right - side, y: (bounds.height - side) / 2, width: side, height: side)
    nameLabel.frame = CGRect(
      x: left,
      y: 0,
      width: max(0, bounds.width - right - side - Self.spacing - left),
      height: bounds.height
    )
  }
}

// MARK: - 底部浮动胶囊（原 ThreadFloatingBar：复制链接 / 帖点赞 / 收藏 / 更多）

final class TiebaThreadFloatingBar: UIView {
  enum Action {
    case copyLink
    case agree
    case collect
    case more
  }

  var onAction: ((Action) -> Void)?

  /// 浮动栏是 chrome：iOS 26 直接走系统 `.regular` 液态玻璃（材质自带自适应底色与
  /// 边缘高光，`isInteractive` 由 makeEffect 打开），**不再叠卡片色 tint、不再画
  /// 手写黑投影**（style.txt:161-182 / 232-248：悬浮件零手工白边与黑投影）。
  /// 材质只在 init 建一次，滚动路径绝不新建 UIVisualEffectView / mask / shadow。
  /// iOS 27 白底立体悬浮胶囊：纯白底 + 0.5pt 高光边 + shadowPath 柔和阴影（零 120Hz 实时模糊耗电）。
  private let glass = UIView()
  private static let cornerRadius: CGFloat = 27
  private static let agreeSymbolConfig = UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)
  private static let heartFillIcon = UIImage(systemName: "heart.fill", withConfiguration: agreeSymbolConfig)
  private static let heartIcon = UIImage(systemName: "heart", withConfiguration: agreeSymbolConfig)
  private static let starFillIcon = UIImage(systemName: "star.fill")
  private static let starIcon = UIImage(systemName: "star")
  private let copyButton = TiebaThreadFloatingBar.makeButton("link")
  // 点赞图标与计数水平并排（不再上下堆叠：纵向排布在大字号下会顶出 54pt 胶囊顶边）。
  private let agreeButton = TiebaThreadFloatingBar.makeButton(nil)
  private let agreeIcon = UIImageView()
  private let agreeCount = UILabel()
  private let collectButton = TiebaThreadFloatingBar.makeButton("star")
  private let moreButton = TiebaThreadFloatingBar.makeButton("ellipsis")
  private let agreeHighlight = UIView()
  private let collectHighlight = UIView()
  private let buttonStack = UIStackView()
  private var palette: TiebaFeedRowPalette = .default
  /// 只在真正变化时播选中弹簧；每次数据落地/主题重配不重复起动画。
  private var observedHasAgree: Bool?
  private var observedIsCollected: Bool?
  private var observedZanNum: Int?

  /// 上次已装配的玻璃表面参数：configure / layoutSubviews 每帧都会来，
  /// 只有尺寸/圆角/深浅/缩放/降低透明度任一变化时才重跑 applyTactileSurface。
  private struct AppliedSurface: Equatable {
    var size: CGSize
    var cornerRadius: CGFloat
    var isDark: Bool
    var displayScale: CGFloat
    var reduceTransparency: Bool
  }
  private var appliedSurface: AppliedSurface?
  /// registerForTraitChanges 的返回值需持有，否则登记会随令牌释放失效。
  private var traitRegistration: UITraitChangeRegistration?

  private var barHidden = false
  /// 滚动方向门：累积 ΔY > 14pt 才翻转（上游 ListView.swift:1023-1029），见 TiebaScrollDirectionGate。
  private var scrollDirectionGate = TiebaScrollDirectionGate()

  override init(frame: CGRect) {
    super.init(frame: frame)
    // 玻璃自裁圆角（子视图都在界内）；没有投影，宿主层不需要 shadowPath。
    clipsToBounds = false
    glass.isUserInteractionEnabled = false
    glass.clipsToBounds = true
    glass.layer.cornerRadius = TiebaThreadFloatingBar.cornerRadius
    glass.layer.cornerCurve = .continuous
    addSubview(glass)
    for highlight in [agreeHighlight, collectHighlight] {
      highlight.isUserInteractionEnabled = false
      highlight.isHidden = true
      highlight.layer.cornerCurve = .continuous
      addSubview(highlight)
    }
    // 四个按钮等宽排布（原手摆 frame 的等价）：fillEqually 的槽心 = 原 itemWidth 槽心，
    // 高度锁 44 后垂直居中，图标位置与手摆完全一致。
    buttonStack.axis = .horizontal
    buttonStack.distribution = .fillEqually
    buttonStack.alignment = .center
    for button in [copyButton, agreeButton, collectButton, moreButton] {
      button.heightAnchor.constraint(equalToConstant: 44).isActive = true
      buttonStack.addArrangedSubview(button)
    }
    addSubview(buttonStack)
    agreeIcon.contentMode = .scaleAspectFit
    agreeIcon.isUserInteractionEnabled = false
    addSubview(agreeIcon)
    // 帖子详情的点赞数：界面字号 + Dynamic Type 缩放，等宽数字，与心形图标水平并排。
    agreeCount.font = TiebaThreadFloatingBar.countFont()
    agreeCount.textAlignment = .center
    agreeCount.numberOfLines = 1
    // 极大字号下计数宽度可能超过单个按钮槽（4 等分）：先按槽宽收窄，再由
    // UILabel 自动缩字，避免数字压到相邻收藏按钮上。
    agreeCount.adjustsFontSizeToFitWidth = true
    agreeCount.minimumScaleFactor = 0.62
    agreeCount.lineBreakMode = .byClipping
    agreeCount.isUserInteractionEnabled = false
    agreeCount.isAccessibilityElement = false
    addSubview(agreeCount)
    copyButton.addTarget(self, action: #selector(handleCopy), for: .touchUpInside)
    agreeButton.addTarget(self, action: #selector(handleAgree), for: .touchUpInside)
    collectButton.addTarget(self, action: #selector(handleCollect), for: .touchUpInside)
    moreButton.addTarget(self, action: #selector(handleMore), for: .touchUpInside)
    for button in [copyButton, agreeButton, collectButton, moreButton] {
      button.addTarget(self, action: #selector(handlePressDown(_:)), for: [.touchDown, .touchDragEnter])
      button.addTarget(
        self,
        action: #selector(handlePressUp(_:)),
        for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
      )
    }
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self, UITraitDisplayScale.self,
      UITraitPreferredContentSizeCategory.self,
    ]) {
      (self: TiebaThreadFloatingBar, _: UITraitCollection) in
      self.appliedSurface = nil
      self.agreeCount.font = TiebaThreadFloatingBar.countFont()
      self.setNeedsLayout()
    }
    // 控制中心/设置里实时切换「降低透明度」不会触发 trait 变化：
    // 兜底不透明表面要当场重算（与 TiebaStatusPill 同口径），否则浮条仍停在半透。
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleReduceTransparencyChange),
      name: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
      object: nil
    )
  }

  @objc private func handleReduceTransparencyChange() {
    appliedSurface = nil
    applySurfaceIfNeeded()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// 胶囊高度恒 54pt：点赞数封顶 18pt，避免 AX 档文字纵向顶出胶囊被裁。
  private static func countFont() -> UIFont {
    let appScaled = max(12 * max(TiebaTypography.uiScale(), 0.1), 1)
    let base = UIFont.systemFont(ofSize: appScaled, weight: .semibold)
    let capped = UIFontMetrics(forTextStyle: .caption1).scaledFont(
      for: base,
      maximumPointSize: max(18, appScaled)
    )
    return TiebaFont.tabular(capped)
  }

  private func applySurfaceIfNeeded() {
    let isDark = palette.isNight || traitCollection.userInterfaceStyle == .dark
    let state = AppliedSurface(
      size: bounds.size,
      cornerRadius: TiebaThreadFloatingBar.cornerRadius,
      isDark: isDark,
      displayScale: traitCollection.displayScale,
      reduceTransparency: UIAccessibility.isReduceTransparencyEnabled
    )
    guard state != appliedSurface else { return }
    appliedSurface = state
    let surfaceTraits = traitCollection.modifyingTraits { traits in
      traits.userInterfaceStyle = isDark ? .dark : .light
    }
    TiebaGlassContainerView.applyTactileSurface(
      to: glass,
      cornerRadius: TiebaThreadFloatingBar.cornerRadius,
      elevation: .floatingBar,
      traits: surfaceTraits
    )
  }

  func configure(hasAgree: Bool, zanNum: Int, isCollected: Bool, palette: TiebaFeedRowPalette) {
    let previousHasAgree = observedHasAgree
    let previousIsCollected = observedIsCollected
    let previousZanNum = observedZanNum
    // 数据落地/翻页会反复以同一状态调用 configure：状态与色板都没变时直接返回，
    // 不再每页重设图片/字体/无障碍属性并 setNeedsLayout 触发浮条重排。
    if let previousHasAgree, let previousIsCollected, let previousZanNum,
       previousHasAgree == hasAgree,
       previousIsCollected == isCollected,
       previousZanNum == zanNum,
       self.palette == palette
    {
      return
    }
    observedHasAgree = hasAgree
    observedIsCollected = isCollected
    observedZanNum = zanNum
    self.palette = palette
    applySurfaceIfNeeded()
    agreeIcon.image = hasAgree ? Self.heartFillIcon : Self.heartIcon
    agreeIcon.tintColor = hasAgree ? palette.liked : palette.text
    agreeHighlight.backgroundColor = palette.liked.withAlphaComponent(0.12)
    agreeHighlight.isHidden = hasAgree == false
    collectButton.setImage(isCollected ? Self.starFillIcon : Self.starIcon, for: .normal)
    collectButton.tintColor = isCollected ? UIColor.systemYellow : palette.text
    collectHighlight.backgroundColor = UIColor.systemYellow.withAlphaComponent(0.14)
    collectHighlight.isHidden = isCollected == false
    copyButton.tintColor = palette.text
    moreButton.tintColor = palette.text
    agreeCount.font = TiebaFont.tabular(agreeCount.font)
    agreeCount.text = zanNum > 0 ? TiebaForumFormat.count(zanNum) : ""
    agreeCount.textColor = TiebaAccessibleColors.metadata
    // 四颗主操作键此前都没有名字：读屏只能念出无名「按钮」，点赞态又画在非交互的图标/计数上。
    // 标题随状态走，点赞/收藏另加 .selected 与计数值，读屏才拿得到当前态。
    copyButton.accessibilityLabel = "复制链接"
    agreeButton.accessibilityLabel = hasAgree ? "取消点赞" : "点赞"
    agreeButton.accessibilityTraits = hasAgree ? [.button, .selected] : .button
    agreeButton.accessibilityValue = zanNum > 0 ? "\(zanNum)" : nil
    collectButton.accessibilityLabel = isCollected ? "取消收藏" : "收藏"
    collectButton.accessibilityTraits = isCollected ? [.button, .selected] : .button
    collectButton.accessibilityValue = isCollected ? "已收藏" : nil
    moreButton.accessibilityLabel = "更多操作"
    if window != nil, let previousHasAgree {
      if previousHasAgree != hasAgree {
        TiebaInteractiveMotion.pulse(agreeIcon, from: 0.82)
        TiebaInteractiveMotion.pulse(agreeCount, from: 0.92)
      } else if let previousZanNum, previousZanNum != zanNum {
        TiebaInteractiveMotion.pulse(agreeCount, from: 0.92)
      }
    }
    if window != nil, let previousIsCollected, previousIsCollected != isCollected {
      if let star = collectButton.imageView {
        TiebaInteractiveMotion.pulse(star, from: 0.84)
      } else {
        TiebaInteractiveMotion.pulse(collectButton, from: 0.84)
      }
    }
    setNeedsLayout()
  }

  /// 滚动自动隐藏（旧实现的上下阈值 ±0.3）。
  ///
  /// ⚠️ 方向按**手指**判，而 pan 手势的 velocity 与 contentOffset 增量符号相反：
  /// 手指上滑（翻看后面的楼）⇒ velocity.y < 0，此时收起；手指下滑（往回翻）⇒
  /// velocity.y > 0，此时露出。旧实现判的是 contentOffset 增量（上滑为正），
  /// 原生照抄阈值时用了 pan 速度却没翻符号，方向正好是反的（2026-09-17 修）。
  ///
  /// [按上游改判据] 改前是**瞬时 pan 速度 ±0.3pt/s** —— 0.3pt/s 等于"凡动必判"，
  /// 手指抖一下浮条就翻一次（0.3 这个数只起了"非零"的作用）。
  /// 改后走上游的**累积位移**判据：带符号 ΔY 累加，越过 14.0pt 才翻方向
  ///（submodules/Display/Source/ListView.swift:1023-1029，见 TiebaScrollDirectionGate）。
  /// 手感变化：显隐**更稳、更可预期** —— 轻轻抖不再切换；真的要往下看/往回翻时才收放，
  /// 且同方向连读滚动只翻转一次（累加清零），不再每帧重判。
  func handleScroll(_ scrollView: UIScrollView) {
    let y = scrollView.contentOffset.y
    // contentOffset 静止位 = -adjustedContentInset.top；按相对内容顶的位移判回顶，
    // 不再把 inset 重复加进阈值（旧式 y < inset + 10 在顶部区多算了一整段 inset）。
    let isAtTop = y + scrollView.adjustedContentInset.top <= 10
    if isAtTop {
      if barHidden { setBarHidden(false) }
      // 回顶 = 位置被外力重置，换新方向门清掉累加量与已认定方向：只 reset()
      // 不清 direction，回顶后再往下滚同一方向不会再次翻转，浮条就再也收不起来。
      scrollDirectionGate = TiebaScrollDirectionGate()
      return
    }
    // 先夹到有效滚动区间：底部/顶部橡皮筋越界帧若原样喂给方向门，回弹回落段会被
    // 当成「反向滚动」把刚收起的浮条重新弹出，压住末行。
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
    // 显隐只由 TiebaScrollDirectionGate 的方向翻转触发；同一方向连续滚动不会重复
    // 进入这里。动画本身可中断：新方向到来时从 presentation 当前位置接新弹簧。
    TiebaInteractiveMotion.springTransform(
      self,
      to: CATransform3DMakeTranslation(0, offset, 0),
      key: "tieba.floating.visibility"
    )
  }

  /// 返回帖子页 / 首次上屏时来一记很短的浮入：只位移 10pt、0.98→1，
  /// 与 Hero 返回落位错开，不抢主贴卡的视觉焦点。Reduce Motion 下保持静态。
  func playEntranceIfNeeded() {
    guard window != nil, isHidden == false, barHidden == false else { return }
    let start = CATransform3DConcat(
      CATransform3DMakeScale(0.98, 0.98, 1),
      CATransform3DMakeTranslation(0, 10, 0)
    )
    TiebaInteractiveMotion.springTransform(
      self,
      to: CATransform3DIdentity,
      key: "tieba.floating.visibility",
      from: start
    )
  }

  /// 浮条只让四颗按钮吃触摸，圆角/空白区域穿透给列表滚动；避免 chrome 边缘
  /// 形成一条看不见的 54pt 死带。
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let hit = super.hitTest(point, with: event)
    if hit === self || hit === buttonStack || hit === glass {
      return nil
    }
    return hit
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    glass.frame = bounds
    applySurfaceIfNeeded()
    // 先让 stack 落位：下面 layoutAgreeContent 读的是 agreeButton.frame（箭头/计数）。
    buttonStack.frame = bounds
    buttonStack.layoutIfNeeded()
    layoutSelectionHighlights()
    layoutAgreeContent()
  }

  private func layoutSelectionHighlights() {
    let side: CGFloat = 36
    let pairs: [(UIView, UIButton)] = [
      (agreeHighlight, agreeButton),
      (collectHighlight, collectButton),
    ]
    for (highlight, button) in pairs {
      highlight.frame = CGRect(
        x: button.frame.midX - side / 2,
        y: button.frame.midY - side / 2,
        width: side,
        height: side
      )
      highlight.layer.cornerRadius = side / 2
    }
  }

  /// 点赞态 = 心形 + 计数**水平并排**，整组居中在按钮槽内；图标恒为垂直中心。
  /// 改前症状：计数钉在 20pt 心形正上方 2pt，纵向往外溢 —— 54pt 胶囊顶边把计数裁掉，
  /// 大字号时整个数字只剩半截（style.txt:161-182）。
  /// 改后行为：横向排列，计数有无只改组宽，不影响图标位置，也不会再顶出胶囊。
  private func layoutAgreeContent() {
    let iconSide: CGFloat = 20
    let gap: CGFloat = 4
    let hasCount = !(agreeCount.text ?? "").isEmpty
    agreeCount.isHidden = !hasCount
    var countWidth: CGFloat = 0
    var countHeight: CGFloat = 0
    if hasCount {
      agreeCount.sizeToFit()
      let maxCountWidth = max(0, agreeButton.bounds.width - iconSide - gap - 8)
      countWidth = min(ceil(agreeCount.bounds.width) + 2, maxCountWidth)
      countHeight = ceil(agreeCount.font.lineHeight)
    }
    let totalWidth = iconSide + (hasCount ? gap + countWidth : 0)
    let startX = agreeButton.frame.midX - totalWidth / 2
    let midY = agreeButton.frame.midY
    agreeIcon.frame = CGRect(
      x: startX,
      y: midY - iconSide / 2,
      width: iconSide,
      height: iconSide
    ).integral
    if hasCount {
      agreeCount.frame = CGRect(
        x: startX + iconSide + gap,
        y: midY - countHeight / 2,
        width: countWidth,
        height: countHeight
      ).integral
    }
  }

  @objc private func handlePressDown(_ sender: UIButton) {
    // 统一到液态按压（M-A）：0.97 弹簧 + 甩动期直接落终值（见 TiebaMotionWiring）。
    TiebaLiquidAnimation.press(
      sender,
      isPressed: true,
      animated: TiebaMotionWiring.isPressFeedbackAnimated
    )
  }

  @objc private func handlePressUp(_ sender: UIButton) {
    TiebaLiquidAnimation.press(
      sender,
      isPressed: false,
      animated: TiebaMotionWiring.isPressFeedbackAnimated
    )
  }

  @objc private func handleCopy() { onAction?(.copyLink) }
  @objc private func handleAgree() { onAction?(.agree) }
  @objc private func handleCollect() { onAction?(.collect) }
  @objc private func handleMore() { onAction?(.more) }

  private static func makeButton(_ symbol: String?) -> UIButton {
    let button = UIButton(type: .system)
    if let symbol {
      button.setImage(
        UIImage(
          systemName: symbol,
          withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)
        ),
        for: .normal
      )
    }
    return button
  }
}
