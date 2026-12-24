// 从 TiebaPhotoBrowser.swift 拆出（H10 千行文件拆分）：缩略图源视图 + 顶栏/页码覆盖层。
// 纯搬运：整类型逐字搬走。

import JXPhotoBrowser
import Nuke
import UIKit

/// 转场源视图的替身：只做 Zoom 转场的几何/图像载体（恒隐藏）。矩形来自
/// 原生列表被点图片视图的窗口 frame；真缩略图在 Modal 底下保持可见。
final class TiebaPhotoSourceThumbnailView: UIImageView {}

// MARK: - 顶栏 chrome overlay（关闭 + 页码/标题 + 保存/分享）

/// 旧查看器顶栏（旧实现 topBar / topBarButton）：黑色玻璃条 +
/// 左侧 40pt 圆形关闭钮（xmark 22 bold、白 10% 底、按压 0.55 透明度）+
/// 中间 "n/N" 16pt semibold 与 13pt 上下文标题 + 右侧保存/分享 40pt 圆钮。
/// 动作（save/share）由 session 转给原生 ActionController 执行。
/// 顶栏底/圆钮走系统液态玻璃（部署底线 iOS 26，UIGlassEffect 恒可用）。
final class TiebaPhotoBrowserChromeOverlay: UIView, JXPhotoBrowserOverlay {
  var onClose: (() -> Void)?
  /// 顶栏动作：与长按菜单同一套枚举（单一事实来源）。
  var onAction: ((TiebaPhotoBrowserAction) -> Void)?

  private static let buttonSize: CGFloat = 40
  private static let horizontalPadding: CGFloat = 16
  private static let bottomPadding: CGFloat = 8
  private static let minimumTopPadding: CGFloat = 30

  /// 顶栏底材质：系统液态玻璃（部署底线 iOS 26，恒可用），装配走全仓唯一入口。
  /// 顶栏恒深色（查看器黑底），玻璃带深色调保证白字/白图标可读。
  private let blur = TiebaGlassContainerView.makeEffect(
    tint: UIColor(red: 28 / 255, green: 28 / 255, blue: 30 / 255, alpha: 0.4))
  /// A1（报告 37 第一优先）：顶栏这一行里的三块玻璃（关闭 + 保存 + 分享，各一枚圆钮）放进同一个
  /// UIGlassContainerEffect 容器 —— 与吧首页顶栏同一做法（见 UI/Components/TiebaGlassContainerView）。
  /// 容器自己没有材质、不参与渲染；相邻两枚圆钮的中心距 = 40 + 8 = 48 ≫ spacing 7.0
  /// ⇒ **稳态观感一字不变**（A1 原来在弹层的落点随 UI/Popups 目录删除，这里重建）。
  private let glassHost = TiebaGlassContainerView()
  private let closeButton = TiebaPhotoBrowserCircleButton(type: .custom)
  /// C3：iPad 指针交互实例必须被**强引用**（UIPointerInteraction.delegate 是 weak），故留一个属性。
  private var closePointer: TiebaPointerInteraction?
  /// 保存 / 分享各自的圆形指针高亮（同 closePointer 的强引用理由）。
  private var actionPointers: [TiebaPointerInteraction] = []
  /// 保存 / 分享：各自一枚 40pt 圆形玻璃钮（用户口径：**每个按钮各自圆形、不共用背景**）。
  /// 改前（C1 移植）：两颗挤在一整块 80×40 玻璃胶囊里（那个分组胶囊组件已随之整文件删除）——
  ///       用户看到的是"一个矩形背景里两个图标"，明确要求退回"各自圆形"。
  /// 改后：与左侧关闭钮**同一套**（TiebaPhotoBrowserCircleButton + .glass() + cornerStyle =
  ///       .capsule，40×40 方形 ⇒ 圆角 = 高度/2 = 20），三颗圆钮同形同材质、各持各的玻璃。
  /// 反馈口径全部保留：按下即时 0.55 + 松开 0.2s 回弹（TiebaPhotoBrowserCircleButton）、
  /// 指针圆形高亮（actionPointers）、入场凝聚（playEntrance，见 setVisible）。
  private let saveButton = TiebaPhotoBrowserCircleButton(type: .custom)
  private let shareButton = TiebaPhotoBrowserCircleButton(type: .custom)
  private let counterLabel = UILabel()
  private let titleLabel = UILabel()
  /// 中间「页码 + 标题」列（持有它才能把这一行聚合成一个可访问单元，见 updateCounter）。
  private let centerStack = UIStackView()
  private let title: String?
  private var totalItems = 0
  private var heightConstraint: NSLayoutConstraint?
  private var topPaddingConstraint: NSLayoutConstraint?
  /// 左右安全区（iPhone 横屏刘海/灵动岛、iPad 分屏）：随安全区更新，避免按钮落进刘海区。
  private var closeLeadingConstraint: NSLayoutConstraint?
  private var saveTrailingConstraint: NSLayoutConstraint?
  private var centerLeadingConstraint: NSLayoutConstraint?
  private var centerTrailingConstraint: NSLayoutConstraint?

  init(title: String?) {
    self.title = title
    super.init(frame: .zero)
    build()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  private func build() {
    backgroundColor = .clear

    blur.isUserInteractionEnabled = false
    blur.translatesAutoresizingMaskIntoConstraints = false
    addSubview(blur)

    // A1：容器铺满整条顶栏（玻璃件都在它的 contentView 里，空白区照旧由本视图接管命中，
    // 与改前逐点相同 —— 容器的 hitTest 只认内容子视图，见 TiebaGlassContainerView）。
    glassHost.translatesAutoresizingMaskIntoConstraints = false
    addSubview(glassHost)
    NSLayoutConstraint.activate([
      glassHost.leadingAnchor.constraint(equalTo: leadingAnchor),
      glassHost.trailingAnchor.constraint(equalTo: trailingAnchor),
      glassHost.topAnchor.constraint(equalTo: topAnchor),
      glassHost.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    configureButton(closeButton, symbol: "xmark", weight: .bold, label: "关闭图片查看器")
    closeButton.addTarget(self, action: #selector(handleClose), for: .touchUpInside)
    // C1 退回用户口径：保存 / 分享 = 两枚**各自独立**的圆形玻璃钮（同一个 configureButton，
    // 与关闭钮同形同材质；不再有共用背景的胶囊）。
    configureButton(saveButton, symbol: "square.and.arrow.down", weight: .medium, label: "保存到相册")
    saveButton.addTarget(self, action: #selector(handleSave), for: .touchUpInside)
    configureButton(shareButton, symbol: "square.and.arrow.up", weight: .medium, label: "分享图片")
    shareButton.addTarget(self, action: #selector(handleShare), for: .touchUpInside)

    counterLabel.textColor = .white
    // 页码 = 数字：等宽 tabular + Dynamic Type（与列表数字同一口径）。
    counterLabel.font = TiebaFont.tabular(TiebaSimpleText.font(size: 16, weight: .semibold))
    counterLabel.adjustsFontForContentSizeCategory = true
    counterLabel.textAlignment = .center

    titleLabel.text = title
    titleLabel.textColor = UIColor.white.withAlphaComponent(0.85)
    titleLabel.font = TiebaSimpleText.font(size: 13, weight: .medium)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textAlignment = .center
    titleLabel.numberOfLines = 1
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.isHidden = (title?.isEmpty ?? true)

    centerStack.addArrangedSubview(counterLabel)
    centerStack.addArrangedSubview(titleLabel)
    // ③-6 一行一可访问单元：中间「页码 + 标题」聚合成**一个**元素（原来 VoiceOver 读成
    // 「3/9」「标题」两段孤立文本）。文案随页码在 updateCounter 里更新。
    centerStack.isAccessibilityElement = true
    centerStack.accessibilityTraits = .staticText
    centerStack.axis = .vertical
    centerStack.alignment = .center
    centerStack.spacing = 2
    centerStack.isUserInteractionEnabled = false
    centerStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(centerStack)

    let centerLeading = centerStack.leadingAnchor.constraint(
      greaterThanOrEqualTo: leadingAnchor, constant: 96)
    // 右边界 = 两颗圆钮的占位宽（16 + 40 + 8 + 40 = 104；旧胶囊是 16 + 80 = 96），
    // 否则长标题会钻到分享钮底下。
    let centerTrailing = centerStack.trailingAnchor.constraint(
      lessThanOrEqualTo: trailingAnchor, constant: -104)
    centerLeadingConstraint = centerLeading
    centerTrailingConstraint = centerTrailing
    NSLayoutConstraint.activate([
      blur.topAnchor.constraint(equalTo: topAnchor),
      blur.leadingAnchor.constraint(equalTo: leadingAnchor),
      blur.trailingAnchor.constraint(equalTo: trailingAnchor),
      blur.bottomAnchor.constraint(equalTo: bottomAnchor),
      centerStack.centerXAnchor.constraint(equalTo: centerXAnchor),
      centerStack.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
      centerLeading,
      centerTrailing,
    ])
  }

  private func configureButton(
    _ button: TiebaPhotoBrowserCircleButton,
    symbol: String,
    weight: UIImage.SymbolWeight,
    label: String
  ) {
    button.translatesAutoresizingMaskIntoConstraints = false
    button.tintColor = .white
    let image = UIImage(
      systemName: symbol,
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: weight)
    )
    // 系统液态玻璃圆钮；17 退回经典 gray（白前景/胶囊/尺寸逐值不变）。
    // 降级：.glass() 是 iOS 26 起。
    var config: UIButton.Configuration =
      if #available(iOS 26.0, *) { .glass() } else { .gray() }
    config.image = image
    config.baseForegroundColor = .white
    config.cornerStyle = .capsule
    button.configuration = config
    button.accessibilityLabel = label
    // M-B：按压液态反馈（只动 layer.transform；高速滚动期 TiebaMotionWiring 直接落终值，
    // Reduce Motion 由 TiebaLiquidAnimation 内部兜底）。
    button.addTarget(self, action: #selector(handleButtonPressDown(_:)), for: [.touchDown, .touchDragEnter])
    button.addTarget(
      self,
      action: #selector(handleButtonPressUp(_:)),
      for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
    )
    // A1：玻璃圆钮进顶栏的玻璃容器（三枚圆钮同一个 UIGlassContainerEffect）。
    glassHost.contentView.addSubview(button)
    NSLayoutConstraint.activate([
      button.widthAnchor.constraint(equalToConstant: Self.buttonSize),
      button.heightAnchor.constraint(equalToConstant: Self.buttonSize),
    ])
  }

  @objc private func handleButtonPressDown(_ control: UIControl) {
    TiebaLiquidAnimation.press(
      control,
      isPressed: true,
      animated: TiebaMotionWiring.isPressFeedbackAnimated
    )
  }

  @objc private func handleButtonPressUp(_ control: UIControl) {
    TiebaLiquidAnimation.press(
      control,
      isPressed: false,
      animated: TiebaMotionWiring.isPressFeedbackAnimated
    )
  }

  // MARK: JXPhotoBrowserOverlay

  func setup(with browser: JXPhotoBrowserViewController) {
    translatesAutoresizingMaskIntoConstraints = false
    let container = browser.view!
    let top = topAnchor.constraint(equalTo: container.topAnchor)
    let leading = leadingAnchor.constraint(equalTo: container.leadingAnchor)
    let trailing = trailingAnchor.constraint(equalTo: container.trailingAnchor)
    let height = heightAnchor.constraint(equalToConstant: 78)
    NSLayoutConstraint.activate([top, leading, trailing, height])
    heightConstraint = height

    // A1：几何锚点从本视图换成玻璃容器（容器与 bounds 等值 ⇒ 位置逐值不变）。
    let closeLeading = closeButton.leadingAnchor.constraint(
      equalTo: glassHost.leadingAnchor,
      constant: Self.horizontalPadding
    )
    closeLeadingConstraint = closeLeading
    closeLeading.isActive = true
    topPaddingConstraint = closeButton.topAnchor.constraint(equalTo: glassHost.topAnchor, constant: Self.minimumTopPadding)
    topPaddingConstraint?.isActive = true
    // 保存 / 分享各自贴右排开（右→左：保存、分享），8pt 缝（= 旧两圆钮的间距）；
    // 高度由 configureButton 的 40×40 + cornerStyle .capsule 给（方形 ⇒ 圆角 = 高度/2 = 20）。
    let saveTrailing = saveButton.trailingAnchor.constraint(
      equalTo: glassHost.trailingAnchor,
      constant: -Self.horizontalPadding
    )
    saveTrailingConstraint = saveTrailing
    saveTrailing.isActive = true
    saveButton.topAnchor.constraint(equalTo: closeButton.topAnchor).isActive = true
    shareButton.trailingAnchor.constraint(equalTo: saveButton.leadingAnchor, constant: -8).isActive = true
    shareButton.topAnchor.constraint(equalTo: closeButton.topAnchor).isActive = true
    // C3：三枚圆钮各一枚圆形指针高亮（强引用见 closePointer / actionPointers 的声明）。
    closePointer = TiebaPointerInteraction(view: closeButton, style: .circle(nil))
    actionPointers = [saveButton, shareButton].map {
      TiebaPointerInteraction(view: $0, style: .circle(nil))
    }

    updateMetrics()
  }

  func reloadData(numberOfItems: Int, pageIndex: Int) {
    totalItems = numberOfItems
    updateCounter(pageIndex: pageIndex)
  }

  func didChangedPageIndex(_ index: Int) {
    updateCounter(pageIndex: index)
    updateMetrics()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    updateMetrics()
  }

  override func safeAreaInsetsDidChange() {
    super.safeAreaInsetsDidChange()
    updateMetrics()
  }

  /// 顶栏内容下缘 = max(安全区顶, 30)（旧 topBar paddingTop: max(insets.top,30)）。
  /// 左右同样让到安全区：iPhone 横屏刘海/灵动岛与 iPad 分屏下，关闭/保存/分享
  /// 三枚圆钮不能压进圆角或传感器区。
  private func updateMetrics() {
    let insets = superview?.safeAreaInsets ?? safeAreaInsets
    let top = max(insets.top, Self.minimumTopPadding)
    topPaddingConstraint?.constant = top
    heightConstraint?.constant = top + Self.buttonSize + Self.bottomPadding
    closeLeadingConstraint?.constant = insets.left + Self.horizontalPadding
    saveTrailingConstraint?.constant = -(insets.right + Self.horizontalPadding)
    centerLeadingConstraint?.constant = insets.left + 96
    centerTrailingConstraint?.constant = -(insets.right + 104)
  }

  private func updateCounter(pageIndex: Int) {
    // 改前症状：单图会话的页码圆点已 hidesForSinglePage，顶栏计数却仍无条件写「1/1」——
    // 同一 chrome 两种页码口径（复检 A7-6）。
    // 改后行为：只有多图会话才写页码；单图/空会话清空并隐藏（counterLabel 在 stack 里，
    // isHidden 会一并收掉它占的宽度）。
    guard totalItems > 1 else {
      counterLabel.text = nil
      counterLabel.isHidden = true
      centerStack.accessibilityLabel = (title?.isEmpty ?? true) ? nil : title
      return
    }
    let safeIndex = max(0, min(pageIndex, max(totalItems - 1, 0)))
    counterLabel.isHidden = false
    counterLabel.text = "\(safeIndex + 1)/\(totalItems)"
    // ③-6：这一行读成一句自然语句（页码 + 上下文标题），而不是两段孤立文本。
    var parts = ["第 \(safeIndex + 1) 张，共 \(totalItems) 张"]
    if let title, !title.isEmpty { parts.append(title) }
    centerStack.accessibilityLabel = parts.joined(separator: "，")
  }

  // MARK: 显隐 / 动作

  /// chrome 显隐：系统 UIView 动画淡入/淡出（原 ControlledTransition 已删除，改用系统原生）。
  /// 时长与曲线与旧值同形：0.2s + easeInOut。`beginFromCurrentState` 保证连点时从当前呈现值
  /// 续跑，不会跳回 0/1 再重播；`allowUserInteraction` 让动画期间仍可点按。
  func setVisible(_ visible: Bool, animated: Bool) {
    isUserInteractionEnabled = visible
    // C5（按报告给的 scale + alpha 近似，**不引私有 CAFilter**）：保存/分享两枚圆钮从"略小 +
    // 透明"凝聚出来，几何与材质各有各的节奏（B1 的烘焙关键帧；逐字搬自原分组件的 playEntrance，
    // 分组形态退回两枚独立圆钮后节奏参数不能跟着丢）。关闭钮照旧不参与（与改前一致）。
    if visible {
      saveButton.playEntrance(staggerIndex: 0)
      shareButton.playEntrance(staggerIndex: 1)
    }
    let target: CGFloat = visible ? 1 : 0
    guard animated else {
      alpha = target
      return
    }
    UIView.animate(
      withDuration: TiebaAnimationDuration.tapFeedback,
      delay: 0,
      options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut],
      animations: { self.alpha = target },
      completion: nil
    )
  }

  @objc private func handleClose() {
    TiebaSceneHaptics.fire("press")
    onClose?()
  }

  @objc private func handleSave() {
    TiebaSceneHaptics.fire("press")
    onAction?(.save)
  }

  @objc private func handleShare() {
    TiebaSceneHaptics.fire("press")
    onAction?(.share)
  }
}

/// 圆形按钮：按压 0.55 透明度（旧实现 topBarButtonPressed，旧查看器
/// 顶栏按钮无高光，仅按压微降不透明度）。
/// 顶栏三枚圆钮（关闭 / 保存 / 分享）共用本类 ⇒ 形态与反馈只有一份实现。
final class TiebaPhotoBrowserCircleButton: UIButton {
  /// C2：按下**即时**、松开才走 0.2s 缓出（报告 ToolbarNode.swift:83-119 的六行配方）。
  /// 两个细节都不能省：
  ///   · 按下先 removeAnimation("opacity") —— 上一次松开的回弹还在跑时，动画会把 alpha 拉回去，
  ///     表现就是"按了不变暗"；
  ///   · 松开用 animateAlpha(0.55 → 1, 0.2) 而不是直接赋值 —— 快速点击时按下已经即时可见，
  ///     松开这一下是"回弹"的情绪，两者不对称才是跟手的关键。
  /// 按压档位 0.55 保持本仓原值（旧实现 topBarButtonPressed），只改时序。
  override var isHighlighted: Bool {
    didSet {
      if isHighlighted {
        layer.removeAnimation(forKey: "opacity")
        alpha = 0.55
      } else {
        alpha = 1.0
        layer.animateAlpha(from: 0.55, to: 1.0, duration: TiebaAnimationDuration.tapFeedback)
      }
    }
  }

  /// 视觉 40pt，命中区扩到 44pt（与 TiebaUpdateDialogButton 同一口径）。
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return false }
    let inset = max((44 - min(bounds.width, bounds.height)) / 2, 0)
    return bounds.insetBy(dx: -inset, dy: -inset).contains(point)
  }

  /// 入场动画键（重播前先摘掉在途的一段）。
  private static let entranceKey = "tieba.glassControl.entrance"
  /// 进场关键帧数组静态缓存（缓动烘进采样点；每次播放只建动画对象）。
  private static let entranceOpacityValues = TiebaBakedKeyframes.numbers(
    from: 0.0, to: 1.0, count: 12, easing: .easeOutStrong)
  private static let entranceScaleValues = TiebaBakedKeyframes.numbers(
    from: 0.92, to: 1.0, count: 12, easing: .easeOut)

  /// C5：入场"凝聚"（scale 0.92 → 1 与透明度各走各的节奏）。
  ///
  /// 逐字搬自原分组胶囊组件的 `playEntrance()`（用户要求退回"每个按钮各自圆形"后，
  /// 那个组件连同它的入场一起消失 —— 节奏参数按"只改分组形态"的口径原样保留）：
  /// 缓动**烘进关键帧数组**、播放端一律 .linear（B1 的做法，上游 LensTransitionContainer
  /// .swift:961-1015 同款），于是同一条时间轴上材质先到位、几何后落定。
  /// - parameter staggerIndex: 级联序号（原组内每颗 +0.03s）。
  func playEntrance(staggerIndex: Int) {
    let key = Self.entranceKey
    guard !TiebaReduceMotion.isEnabled else {
      layer.removeAnimation(forKey: key)
      return
    }
    let group = CAAnimationGroup()
    let opacityAnimation = CAKeyframeAnimation(keyPath: "opacity")
    opacityAnimation.values = Self.entranceOpacityValues
    let scaleAnimation = CAKeyframeAnimation(keyPath: "transform.scale")
    scaleAnimation.values = Self.entranceScaleValues
    group.animations = [opacityAnimation, scaleAnimation]
    group.duration = TiebaAnimationDuration.overlayAppear
    group.beginTime = CACurrentMediaTime() + 0.03 * Double(staggerIndex)
    group.fillMode = .backwards
    group.timingFunction = CAMediaTimingFunction(name: .linear)
    TiebaAnimationFrameRate.align(group, to: self)
    layer.removeAnimation(forKey: key)
    layer.add(group, forKey: key)
  }
}

// MARK: - 页变化事件 overlay（框架的页码通知通道）

/// 页码变化 → chrome 自动收起计时。用 overlay 而不是 KVO：
/// JXPhotoBrowserViewController.pageIndex 的 didSet 只通知 overlays
/// （JXPhotoBrowserViewController.swift:16-30）。
final class TiebaPhotoBrowserEventOverlay: UIView, JXPhotoBrowserOverlay {
  var onPageChanged: ((Int) -> Void)?
  private var lastIndex: Int?

  func setup(with browser: JXPhotoBrowserViewController) {
    isUserInteractionEnabled = false
    isHidden = true
  }

  func reloadData(numberOfItems: Int, pageIndex: Int) {
    // reloadData 在初始定位/布局后触发：只记录基线，不发首帧事件。
    lastIndex = pageIndex
  }

  func didChangedPageIndex(_ index: Int) {
    guard index != lastIndex else { return }
    lastIndex = index
    onPageChanged?(index)
  }
}
