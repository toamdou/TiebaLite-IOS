// TiebaLite — 骨架屏（TiebaSkeletonView）
//
// 迁移前旧实现骨架组件的 UIKit 重建：thread/post/card/row
// 四种变体逐值复刻其 StyleSheet 几何（「同形」原则——尺寸不对的骨架比没有
// 更糟，真数据落地时页面会跳）；thread/post 行高由内容自然撑出，card/row 用
// 真实行高（232/88）。**高光扫过**（旧实现的呼吸 opacity 已换掉，见
// TiebaSkeletonBoneView）：每格骨块自带一条斜向光带横掠，相邻格错开 0.12s
// 连成一道光波；Reduce Motion 时静态，且只在骨架真正可见（窗口 + 未隐藏 +
// 前台）时运行（旧实现 2026-09-12 发热审查的同款治理，避免后台空转）。
//
// 占位色 = surfaceTertiary（systemGray5）。禁用 surfaceSecondary /
// secondarySystemBackground（亮色下接近纯白页面底，骨架块容易发虚隐形）。

import UIKit

// MARK: - 变体

/// 骨架形状（对齐旧实现骨架组件的变体枚举）。
enum TiebaSkeletonVariant: String {
  /// 信息流卡片（旧卡片同形，含媒体块，半数带图交替）
  case thread
  /// 楼层卡（PostCard 同形）
  case post
  /// 大图 160 + 标题 + 两行
  case card
  /// 36 圆头像 + 两行文本
  case row
  /// 帖子详情阅读态：首格 16 圆主贴卡（元信息/标题/正文/媒体/卡内工具栏），其余为连续回复行
  case threadReading
  /// 楼中楼阅读态：首格父楼 16 圆主卡 + 「全部回复」标题条，其余为紧凑子回复连续行
  case subpostsReading
  /// 吧页整页骨架：Hero + 一级分段 + 二级板块栏 + 置顶区 + 帖子流（单个复合 cell）
  case forum
  /// 吧页板块子页骨架：置顶区 + 帖子流（不含 Hero/板块栏，单个复合 cell）
  case forumBoard

  /// 自然高度变体由内容自然撑高（与真实行同构，真卡片落地零位移）。
  var isNaturalHeight: Bool {
    switch self {
    case .thread, .post, .threadReading, .subpostsReading, .forum, .forumBoard: return true
    case .card, .row: return false
    }
  }

  /// 吧页复合骨架变体：整块只渲染一个 cell（忽略外部传入的 count）。
  var isCompositeForumVariant: Bool { self == .forum || self == .forumBoard }

  /// 固定行高变体的缺省行高 = 各界面真实行高（card 大图 232 / row 通用行 88）。
  var defaultItemHeight: CGFloat? {
    switch self {
    case .card: return 232
    case .row: return 88
    case .thread, .post, .threadReading, .subpostsReading, .forum, .forumBoard: return nil
    }
  }
}

// MARK: - 几何常量（旧实现骨架样式表 / 旧卡片 / 旧帖子卡单一来源）

/// 卡片行几何（外边距/内距/头像/内容列/操作栏）**直接引用 TiebaFeedRowLayout**，
/// 不在本文件另抄一套；这里只放骨架独有的圆角/间距/post 卡几何。
private enum TiebaSkeletonMetrics {
  /// 小控件/条块圆角统一 6pt（Radius.micro）。
  static let chipRadius: CGFloat = TiebaDesignSystem.Radius.micro
  /// 卡面圆角 = TiebaFeedRowLayout.cardRadius（扁平档 0 / 卡片档 Radius.card=16）。
  static var cardRadius: CGFloat { TiebaFeedRowLayout.cardRadius }
  /// 大图块沿用真实媒体的圆角。
  static let cardLargeRadius: CGFloat = TiebaDesignSystem.Radius.media
  /// 媒体块圆角与信息流同步。
  static var mediaRadius: CGFloat { TiebaFeedRowLayout.cardMediaCornerRadius }
  /// 列表行距（SkeletonList list gap = 12，Space.ms）。
  static let listGap: CGFloat = TiebaDesignSystem.Space.ms
  static let gapSmall: CGFloat = TiebaDesignSystem.Space.s
  static let gapTiny: CGFloat = TiebaDesignSystem.Space.xs
  // post 楼层卡（PostCard 同形：padding 16 / 头像 36 / 头部到正文 12）
  static let postHeaderBottom: CGFloat = TiebaDesignSystem.Space.ms
  static let postBodyGap: CGFloat = TiebaDesignSystem.Space.s
  /// 扫光时长与相邻格错峰（统一语义常量，避免各页各写一套时长）。
  static let shimmerDuration: CFTimeInterval = 1.6
  static let shimmerDelay: CFTimeInterval = 0.15
  static let shimmerLimit: CFTimeInterval = 5
  static let shimmerStagger: CFTimeInterval = 0.12
  /// 卡片细描边 = hairline（StyleSheet.hairlineWidth）：取调用视图 trait 的
  /// displayScale（UIScreen.main 自 iOS 26 起废弃）。
  static func hairline(for traits: UITraitCollection) -> CGFloat {
    1 / max(traits.displayScale, 1)
  }
}

// MARK: - 骨块（高光扫过）

/// 骨架占位块。高光扫过 = 一条斜向光带横掠而过。
///
/// 【04-21 改造】原来每个骨块自建一条 `CAGradientLayer` 并动画 `locations`。
/// `locations` **不是纯合成属性** —— 每一拍都要在渲染服务器上重新栅格化该渐变层。
/// 一格骨架 6-8 个骨块、7 格 ≈ 40-55 条无限动画同时重绘，恰好压在首屏最忙的几百毫秒。
///
/// 现在：
///   ① 渐变**位图化**：`sweepImage(for:)` 按解析后的高光色生成一次并静态缓存（同色共享同一张
///      `CGImage`），光带层只做 `contents = 这张图`；
///   ② 扫光改动画 `position.x`（纯合成属性，纹理坐标映射，CPU 零重绘）；
///   ③ 斜向观感靠 `transform` 旋转（也是合成阶段的事），不是靠渐变控制点。
///
/// 光带仍是 sublayer，只有 `masksToBounds` 能把它裁进圆角（含连续曲率）——本文件唯一
/// 裁切点。骨块是纯色小块、无位图内容，且骨架只在首屏加载期可见，代价可忽略。
final class TiebaSkeletonBoneView: UIView {
  /// 光带层：`contents` 是共享渐变位图，扫光靠动画 `position.x`。
  private let shimmer = CALayer()
  private var isShimmering = false
  private var shimmerDelay: CFTimeInterval = 0
  private var sweepDeadline: CFTimeInterval?
  private var shimmerHighlight: UIColor = .white

  // MARK: 共享渐变位图

  /// 按解析后的颜色缓存。键 = RGBA 打包值（动态色已 `resolvedColor`，这里只处理具体色）。
  private static var sweepImageCache: [UInt32: CGImage] = [:]

  /// 生成一条横向「透明 → 高光 → 透明」的 1px 高渐变图。
  ///
  /// 宽度固定 64：光带层会把它拉伸到 2× 骨块宽（见 `layoutSubviews`），
  /// 所以图本身不需要按骨块尺寸生成 —— 同一张图全 App 通用。
  private static func sweepImage(for color: UIColor) -> CGImage? {
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var alpha: CGFloat = 0
    guard color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
    let key =
      (UInt32((red * 255).rounded()) << 24) | (UInt32((green * 255).rounded()) << 16)
      | (UInt32((blue * 255).rounded()) << 8) | UInt32((alpha * 255).rounded())
    if let cached = sweepImageCache[key] { return cached }

    let width = 64
    let height = 1
    guard
      let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    else { return nil }
    // 五档：透明 → 透明 → 高光 → 透明 → 透明。中间那档窄，扫过去才是一条带，不是一片雾。
    let colors = [
      UIColor.clear.cgColor,
      UIColor.clear.cgColor,
      color.cgColor,
      UIColor.clear.cgColor,
      UIColor.clear.cgColor,
    ] as CFArray
    let locations: [CGFloat] = [0, 0.42, 0.5, 0.58, 1]
    guard
      let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: colors,
        locations: locations
      )
    else { return nil }
    context.drawLinearGradient(
      gradient,
      start: CGPoint(x: 0, y: 0),
      end: CGPoint(x: width, y: 0),
      options: []
    )
    guard let image = context.makeImage() else { return nil }
    sweepImageCache[key] = image
    return image
  }

  /// 内存告警清理：共享渐变位图是按色缓存的自绘 CGImage，`TiebaAppBootstrap` 的
  /// 内存告警处理在 D 队列上按需释放（下次骨架重建时按需重绘，代价可忽略）。
  static func clearMemoryCache() {
    sweepImageCache.removeAll(keepingCapacity: false)
  }

  init(radius: CGFloat) {
    super.init(frame: .zero)
    layer.cornerRadius = radius
    layer.cornerCurve = .continuous
    layer.masksToBounds = true
    accessibilityElementsHidden = true
    isUserInteractionEnabled = false
    shimmer.isHidden = true
    shimmer.contentsGravity = .resize
    // 斜向扫过：旋转 -18°。旋转是合成阶段的事，不会让纹理重新栅格化。
    shimmer.transform = CATransform3DMakeRotation(-0.32, 0, 0, 1)
    layer.addSublayer(shimmer)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard bounds.width > 0, bounds.height > 0 else {
      stopSweep()
      return
    }
    // 光带比骨块宽一倍：渐变图里的高光核心只占 16%，拉伸后 ≈ 骨块宽的 32%（与改造前同宽）。
    // 高度溢出 2.2 倍：旋转后仍能盖满四角，不会在上下边缘露出缺口。
    let bandWidth = max(bounds.width * 2, 32)
    let bandHeight = max(bounds.height * 2.2, 8)
    let sizeChanged =
      abs(shimmer.bounds.width - bandWidth) > 0.5
      || abs(shimmer.bounds.height - bandHeight) > 0.5
    // 尺寸没变就别碰图层：首屏会走多趟布局（安全区内白、media 高度约束），
    // 以前每趟都 remove+add 一次无限动画 ⇒ 每趟都从起点重扫，肉眼看到的就是
    // "扫光一顿一顿"。只有尺寸真的变了才重算起止点。
    guard sizeChanged || !isShimmering || shimmer.isHidden else { return }
    CATransaction.begin()
    // 裸 CALayer 改 bounds/position 会带 0.25s 隐式动画，和 position.x 的关键帧
    // 同时作用在同一属性族上会互相拉扯 —— 显式关掉。
    CATransaction.setDisableActions(true)
    shimmer.bounds = CGRect(x: 0, y: 0, width: bandWidth, height: bandHeight)
    // 模型值始终在画外，延迟期间和停播后都不留下亮斑。
    shimmer.position = CGPoint(
      x: -bandWidth,
      y: bounds.midY
    )
    CATransaction.commit()
    if isShimmering {
      startSweep()
    }
  }

  /// 高光色（动态色：CGImage 不随外观走，trait 变化时由调用方重解析）。
  func setShimmerHighlight(_ color: UIColor) {
    shimmerHighlight = color
    refreshShimmerColors()
  }

  func refreshShimmerColors() {
    shimmer.contents = Self.sweepImage(for: shimmerHighlight.resolvedColor(with: traitCollection))
  }

  /// 可见才扫。delay 用于让相邻骨架格错开一点，看着像一道光波往下走。
  func setShimmering(_ on: Bool, delay: CFTimeInterval = 0, deadline: CFTimeInterval? = nil) {
    guard on != isShimmering || (on && delay != shimmerDelay) else { return }
    if on && !isShimmering {
      sweepDeadline = deadline ?? (CACurrentMediaTime() + TiebaSkeletonMetrics.shimmerLimit)
    }
    isShimmering = on
    shimmerDelay = delay + (on && deadline == nil ? TiebaSkeletonMetrics.shimmerDelay : 0)
    if on {
      _ = Self.visibilityObservers
      Self.requested.add(self)
      startSweep()
    } else {
      Self.requested.remove(self)
      stopSweep()
    }
  }

  // 搜索、消息等页面也单独使用骨块。共享一组监听，保留宿主的播放意图。
  private static let requested = NSHashTable<TiebaSkeletonBoneView>.weakObjects()
  private static let visibilityObservers = (TiebaDecorationAnimationGate.visibilityNotifications
    + [ProcessInfo.thermalStateDidChangeNotification, TiebaPerformanceCenter.stateDidChange]).map { name in
    NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated {
        for bone in TiebaSkeletonBoneView.requested.allObjects { bone.startSweep() }
      }
    }
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if isShimmering { startSweep() }
  }

  private func stopSweep() {
    shimmer.removeAnimation(forKey: "sweep")
    shimmer.isHidden = true
  }

  private func startSweep() {
    let startTime = CACurrentMediaTime() + shimmerDelay
    let thermal = ProcessInfo.processInfo.thermalState
    guard let sweepDeadline, sweepDeadline > startTime,
          thermal != .serious, thermal != .critical,
          TiebaPerformanceCenter.currentSnapshot().actions.skeletonShimmer < .restricted,
          isShimmering, window != nil, !bounds.isEmpty, !shimmer.bounds.isEmpty,
          UIApplication.shared.applicationState == .active,
          TiebaMotionWiring.allowsDecorativeMotion else {
      stopSweep()
      return
    }
    if shimmer.contents == nil { refreshShimmerColors() }
    shimmer.isHidden = false
    shimmer.removeAnimation(forKey: "sweep")
    let band = shimmer.bounds.width
    let start = -band / 2
    let end = bounds.width + band / 2
    let sweep = CAKeyframeAnimation(keyPath: "position.x")
    // 三档值 + keyTimes：0 → 0.78 走完全程，0.78 → 1 停在画外（两次扫光之间的静默期）。
    sweep.values = [start, end, end]
    sweep.keyTimes = [0, 0.78, 1]
    sweep.duration = TiebaSkeletonMetrics.shimmerDuration
    sweep.repeatDuration = sweepDeadline - startTime
    sweep.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut)]
    sweep.beginTime = shimmer.convertTime(startTime, from: nil)
    shimmer.add(sweep, forKey: "sweep")
  }
}

// MARK: - 单个骨架单元

/// 单个骨架单元（对齐旧实现骨架组件的单元）。
final class TiebaSkeletonCellView: UIView {
  let variant: TiebaSkeletonVariant
  /// 全部占位块（每块自带扫光；卡面/描边不在其中，不闪）。
  private var bones: [TiebaSkeletonBoneView] = []

  private let placeholderColor: UIColor
  private let cardColor: UIColor
  private let borderColor: UIColor
  private var borderSurfaces: [UIView] = []
  private var mediaBlock: UIView?
  private var mediaHeightConstraint: NSLayoutConstraint?
  /// 随行宽动态调整的边距约束（iPhone 16 / iPad 行宽 700 时卡片外距归 0），
  /// 与真实行 TiebaThreadReadingStyle.cardMarginH 同源，落地不横向跳。
  private var dynamicMarginConstraints: [(constraint: NSLayoutConstraint, base: CGFloat, sign: CGFloat)] = []
  /// 外观档变化登记（registerForTraitChanges；traitCollectionDidChange 已废弃）。
  private var styleRegistration: UITraitChangeRegistration?

  /// 扫光高光色：浅色下白带压在 #E5E5EA 骨块上；深色下只给极淡一档。
  private static let shimmerHighlight = UIColor { traits in
    traits.userInterfaceStyle == .dark
      ? UIColor.white.withAlphaComponent(0.14)
      : UIColor.white.withAlphaComponent(0.55)
  }

  init(
    variant: TiebaSkeletonVariant,
    withMedia: Bool,
    position: Int = 0,
    placeholderColor: UIColor,
    cardColor: UIColor,
    borderColor: UIColor
  ) {
    self.variant = variant
    self.placeholderColor = placeholderColor
    self.cardColor = cardColor
    self.borderColor = borderColor
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    isAccessibilityElement = false
    switch variant {
    case .thread: buildThread(withMedia: withMedia)
    case .post: buildPost()
    case .card: buildCard()
    case .row: buildRow()
    case .forum: buildForum(includeHero: true)
    case .forumBoard: buildForum(includeHero: false)
    case .threadReading:
      if position == 0 {
        buildThreadReadingHero(withMedia: withMedia)
      } else {
        buildReadingReply(compact: false, withMedia: withMedia)
      }
    case .subpostsReading:
      if position == 0 {
        buildSubpostsReadingParent()
      } else {
        buildReadingReply(compact: true, withMedia: withMedia)
      }
    }
    // 动态色转 CGColor 后不随外观走：首帧解析 + trait 真变时重解析。
    styleRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self, UITraitDisplayScale.self,
    ]) {
      (view: TiebaSkeletonCellView, _) in
      view.refreshBorderColors()
      view.refreshShimmerColors()
    }
    refreshBorderColors()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    // 卡片/回复边距随行宽动态（与真实 plan 同源）：iPhone 16pt 页距、iPad 行宽 700 时归 0。
    if bounds.width > 0, dynamicMarginConstraints.isEmpty == false {
      let margin = TiebaThreadReadingStyle.cardMarginH(forRowWidth: bounds.width)
      for entry in dynamicMarginConstraints {
        let next = entry.sign * (margin + entry.base)
        if abs(entry.constraint.constant - next) > 0.25 {
          entry.constraint.constant = next
        }
      }
    }
    // thread 媒体块高 = min(round(内容列宽 × 0.75), 单图上限)：上限取自
    // TiebaFeedRowLayout.singleMediaHeight 的同一常量，否则首帧灰块比真图高、落地跳一次。
    if let mediaBlock, let mediaHeightConstraint, let container = mediaBlock.superview {
      let height = min(
        (max(container.bounds.width, 0) * 0.75).rounded(),
        TiebaFeedRowLayout.mediaHeightMax
      )
      if abs(mediaHeightConstraint.constant - height) > 0.5 {
        mediaHeightConstraint.constant = height
      }
    }
  }

  // MARK: 块工厂

  func setShimmering(_ on: Bool, delay: CFTimeInterval = 0, deadline: CFTimeInterval? = nil) {
    for bone in bones {
      bone.setShimmering(on, delay: delay, deadline: deadline)
    }
  }

  private func refreshShimmerColors() {
    for bone in bones {
      bone.refreshShimmerColors()
    }
  }

  private func makeBlock(radius: CGFloat) -> UIView {
    let view = TiebaSkeletonBoneView(radius: radius)
    view.backgroundColor = placeholderColor
    view.setShimmerHighlight(Self.shimmerHighlight)
    view.translatesAutoresizingMaskIntoConstraints = false
    bones.append(view)
    return view
  }

  private func makeBar(height: CGFloat, width: CGFloat? = nil) -> UIView {
    let view = makeBlock(radius: TiebaSkeletonMetrics.chipRadius)
    view.heightAnchor.constraint(equalToConstant: height).isActive = true
    if let width {
      view.widthAnchor.constraint(equalToConstant: width).isActive = true
    }
    return view
  }

  /// 卡片面（背景 card + hairline 描边；layer 色随外观在 trait 变化时刷新）。
  private func makeSurface(radius: CGFloat) -> UIView {
    let view = UIView()
    view.backgroundColor = cardColor
    view.layer.cornerRadius = radius
    view.layer.cornerCurve = .continuous
    view.translatesAutoresizingMaskIntoConstraints = false
    borderSurfaces.append(view)
    return view
  }

  /// layer 的 CGColor 不跟随动态色：外观档变化（styleRegistration）时重解析。
  private func refreshBorderColors() {
    let color = borderColor.resolvedColor(with: traitCollection).cgColor
    for surface in borderSurfaces {
      surface.layer.borderWidth = traitCollection.accessibilityContrast == .high
        ? TiebaSkeletonMetrics.hairline(for: traitCollection) : 0
      surface.layer.borderColor = color
    }
  }

  // MARK: thread（旧卡片同形）

  private func buildThread(withMedia: Bool) {
    let surface = makeSurface(radius: TiebaSkeletonMetrics.cardRadius)
    addSubview(surface)
    let inner = UIView()
    inner.translatesAutoresizingMaskIntoConstraints = false
    surface.addSubview(inner)
    NSLayoutConstraint.activate([
      surface.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaFeedRowLayout.cardMarginH),
      surface.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TiebaFeedRowLayout.cardMarginH),
      surface.topAnchor.constraint(equalTo: topAnchor, constant: TiebaFeedRowLayout.cardMarginV),
      surface.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaFeedRowLayout.cardMarginV),
      inner.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: TiebaFeedRowLayout.cardPaddingX),
      inner.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -TiebaFeedRowLayout.cardPaddingX),
      inner.topAnchor.constraint(equalTo: surface.topAnchor, constant: TiebaFeedRowLayout.cardPaddingTop),
      inner.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -TiebaFeedRowLayout.cardPaddingBottom),
    ])

    let avatar = makeBlock(radius: TiebaFeedRowLayout.avatarSize / 2)
    let nameBar = makeBar(height: 13, width: 132)
    let timeBar = makeBar(height: 11, width: 56)
    for view in [avatar, nameBar, timeBar] {
      inner.addSubview(view)
    }
    NSLayoutConstraint.activate([
      avatar.leadingAnchor.constraint(equalTo: inner.leadingAnchor),
      avatar.topAnchor.constraint(equalTo: inner.topAnchor),
      avatar.widthAnchor.constraint(equalToConstant: TiebaFeedRowLayout.avatarSize),
      avatar.heightAnchor.constraint(equalToConstant: TiebaFeedRowLayout.avatarSize),
      nameBar.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: TiebaFeedRowLayout.avatarGap),
      nameBar.centerYAnchor.constraint(equalTo: avatar.centerYAnchor),
      timeBar.leadingAnchor.constraint(equalTo: nameBar.trailingAnchor, constant: TiebaFeedRowLayout.avatarGap),
      timeBar.centerYAnchor.constraint(equalTo: avatar.centerYAnchor),
    ])

    let content = UIStackView()
    content.axis = .vertical
    content.spacing = TiebaFeedRowLayout.contentColumnGap
    // 百分比宽条不能被 fill 对齐拉伸：统一 leading + 显式宽度约束
    content.alignment = .leading
    content.translatesAutoresizingMaskIntoConstraints = false
    inner.addSubview(content)
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(
        equalTo: inner.leadingAnchor,
        constant: TiebaFeedRowLayout.contentIndent
      ),
      content.trailingAnchor.constraint(equalTo: inner.trailingAnchor),
      content.topAnchor.constraint(
        equalTo: inner.topAnchor,
        constant: TiebaFeedRowLayout.avatarSize + TiebaFeedRowLayout.contentColumnTopOffset
      ),
      content.bottomAnchor.constraint(equalTo: inner.bottomAnchor),
    ])

    let title = makeBar(height: 16)
    let line1 = makeBar(height: 14)
    let line2 = makeBar(height: 14)
    content.addArrangedSubview(title)
    content.addArrangedSubview(line1)
    content.addArrangedSubview(line2)
    // 宽度约束必须在加入层级之后激活（否则无共同祖先，激活即崩）
    title.widthAnchor.constraint(equalTo: content.widthAnchor, multiplier: 0.88).isActive = true
    line1.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
    line2.widthAnchor.constraint(equalTo: content.widthAnchor, multiplier: 0.72).isActive = true

    var lastBodyBlock: UIView = line2
    if withMedia {
      let media = makeBlock(radius: TiebaSkeletonMetrics.mediaRadius)
      content.addArrangedSubview(media)
      media.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
      let height = media.heightAnchor.constraint(equalToConstant: 0)
      height.isActive = true
      mediaBlock = media
      mediaHeightConstraint = height
      lastBodyBlock = media
    }

    let actions = makeActionsRow()
    content.addArrangedSubview(actions)
    actions.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
    // 操作栏 marginTop 2（叠加 contentCol gap 6）
    content.setCustomSpacing(TiebaFeedRowLayout.contentColumnGap + 2, after: lastBodyBlock)
  }

  /// 操作栏：三等分，每组 17 圆图标 + 30×9 文本条（水平居中）。
  private func makeActionsRow() -> UIView {
    let row = UIStackView()
    row.axis = .horizontal
    row.distribution = .fillEqually
    row.translatesAutoresizingMaskIntoConstraints = false
    row.heightAnchor.constraint(equalToConstant: TiebaFeedRowLayout.actionRowMinHeight).isActive = true
    for _ in 0..<3 {
      let slot = UIView()
      slot.translatesAutoresizingMaskIntoConstraints = false
      let icon = makeBlock(radius: TiebaFeedRowLayout.actionIconSize / 2)
      icon.widthAnchor.constraint(equalToConstant: TiebaFeedRowLayout.actionIconSize).isActive = true
      icon.heightAnchor.constraint(equalToConstant: TiebaFeedRowLayout.actionIconSize).isActive = true
      let text = makeBar(height: 9, width: 30)
      let group = UIStackView(arrangedSubviews: [icon, text])
      group.axis = .horizontal
      group.spacing = TiebaFeedRowLayout.actionIconGap
      group.alignment = .center
      group.translatesAutoresizingMaskIntoConstraints = false
      slot.addSubview(group)
      NSLayoutConstraint.activate([
        group.centerXAnchor.constraint(equalTo: slot.centerXAnchor),
        group.centerYAnchor.constraint(equalTo: slot.centerYAnchor),
      ])
      row.addArrangedSubview(slot)
    }
    return row
  }

  // MARK: post（PostCard 同形）

  private func buildPost() {
    // 帖子页楼层行统一卡片：页边距 16、上下各 6（相邻卡净距 12）、16 圆角卡面 + 细边框，
    // 卡内留白 16（回复上 12）、头像 36、正文列从头像列右侧 12 起排。
    // 骨架与 TiebaPostRowPlan 共用 TiebaPostRowLayout 常量，落地换内容不换形状。
    let card = makeSurface(radius: TiebaPostRowLayout.cardRadius)
    addSubview(card)
    let inner = UIView()
    inner.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(inner)
    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(
        equalTo: leadingAnchor,
        constant: TiebaPostRowLayout.cardMarginH
      ),
      card.trailingAnchor.constraint(
        equalTo: trailingAnchor,
        constant: -TiebaPostRowLayout.cardMarginH
      ),
      card.topAnchor.constraint(equalTo: topAnchor, constant: TiebaPostRowLayout.cardMarginV),
      card.bottomAnchor.constraint(
        equalTo: bottomAnchor,
        constant: -TiebaPostRowLayout.cardMarginV
      ),
      inner.leadingAnchor.constraint(
        equalTo: card.leadingAnchor,
        constant: TiebaPostRowLayout.cardPadding
      ),
      inner.trailingAnchor.constraint(
        equalTo: card.trailingAnchor,
        constant: -TiebaPostRowLayout.cardPadding
      ),
      inner.topAnchor.constraint(
        equalTo: card.topAnchor,
        constant: TiebaPostRowLayout.replyTopPadding
      ),
      inner.bottomAnchor.constraint(
        equalTo: card.bottomAnchor,
        constant: -TiebaPostRowLayout.replyBottomPadding
      ),
    ])

    let avatar = makeBlock(radius: TiebaPostRowLayout.avatarSide / 2)
    let nickBar = makeBar(height: 12, width: 110)
    for view in [avatar, nickBar] {
      inner.addSubview(view)
    }
    NSLayoutConstraint.activate([
      avatar.leadingAnchor.constraint(equalTo: inner.leadingAnchor),
      avatar.topAnchor.constraint(equalTo: inner.topAnchor),
      avatar.widthAnchor.constraint(equalToConstant: TiebaPostRowLayout.avatarSide),
      avatar.heightAnchor.constraint(equalToConstant: TiebaPostRowLayout.avatarSide),
      nickBar.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: TiebaPostRowLayout.avatarGap),
      nickBar.centerYAnchor.constraint(equalTo: avatar.centerYAnchor),
    ])

    let body = UIStackView()
    body.axis = .vertical
    body.spacing = TiebaSkeletonMetrics.postBodyGap
    body.alignment = .leading
    body.translatesAutoresizingMaskIntoConstraints = false
    inner.addSubview(body)
    let body1 = makeBar(height: 14)
    let body2 = makeBar(height: 14)
    for bar in [body1, body2] {
      body.addArrangedSubview(bar)
    }
    body1.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
    body2.widthAnchor.constraint(equalTo: body.widthAnchor, multiplier: 0.64).isActive = true
    NSLayoutConstraint.activate([
      // 正文列与真实行同源：头像列右边 12pt 起。
      body.leadingAnchor.constraint(
        equalTo: inner.leadingAnchor,
        constant: TiebaPostRowLayout.avatarSide + TiebaDesignSystem.Space.ms
      ),
      body.trailingAnchor.constraint(equalTo: inner.trailingAnchor),
      body.topAnchor.constraint(
        equalTo: avatar.bottomAnchor,
        constant: TiebaSkeletonMetrics.postHeaderBottom
      ),
      body.bottomAnchor.constraint(equalTo: inner.bottomAnchor),
    ])
  }

  // MARK: card（大图 + 标题 + 两行；行高由列表的 itemHeight 固定）

  private func buildCard() {
    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false
    addSubview(container)

    let media = makeBlock(radius: TiebaSkeletonMetrics.cardLargeRadius)
    let title = makeBar(height: 16)
    let line1 = makeBar(height: 12)
    let line2 = makeBar(height: 12)
    for view in [media, title, line1, line2] {
      container.addSubview(view)
    }
    line2.widthAnchor.constraint(equalTo: container.widthAnchor, multiplier: 0.56).isActive = true
    NSLayoutConstraint.activate([
      container.leadingAnchor.constraint(equalTo: leadingAnchor),
      container.trailingAnchor.constraint(equalTo: trailingAnchor),
      container.centerYAnchor.constraint(equalTo: centerYAnchor),
      media.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      media.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      media.topAnchor.constraint(equalTo: container.topAnchor),
      media.heightAnchor.constraint(equalToConstant: 160),
      title.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      title.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      title.topAnchor.constraint(equalTo: media.bottomAnchor, constant: TiebaSkeletonMetrics.gapSmall),
      line1.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      line1.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      line1.topAnchor.constraint(equalTo: title.bottomAnchor, constant: TiebaSkeletonMetrics.gapTiny),
      line2.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      line2.topAnchor.constraint(equalTo: line1.bottomAnchor, constant: TiebaSkeletonMetrics.gapTiny),
      container.bottomAnchor.constraint(equalTo: line2.bottomAnchor),
    ])
  }

  // MARK: row（36 圆头像 + 两行；行高由列表的 itemHeight 固定）

  private func buildRow() {
    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false
    addSubview(container)

    let avatarSide: CGFloat = 36
    let avatar = makeBlock(radius: avatarSide / 2)
    let column = UIStackView()
    column.axis = .vertical
    column.spacing = TiebaSkeletonMetrics.gapTiny
    // 百分比宽条不能被 fill 对齐拉伸：leading + 显式宽度约束
    column.alignment = .leading
    column.translatesAutoresizingMaskIntoConstraints = false
    let bar1 = makeBar(height: 12)
    let bar2 = makeBar(height: 10)
    column.addArrangedSubview(bar1)
    column.addArrangedSubview(bar2)
    bar1.widthAnchor.constraint(equalTo: column.widthAnchor, multiplier: 0.52).isActive = true
    bar2.widthAnchor.constraint(equalTo: column.widthAnchor, multiplier: 0.78).isActive = true
    for view in [avatar, column] {
      container.addSubview(view)
    }
    NSLayoutConstraint.activate([
      container.leadingAnchor.constraint(equalTo: leadingAnchor),
      container.trailingAnchor.constraint(equalTo: trailingAnchor),
      container.centerYAnchor.constraint(equalTo: centerYAnchor),
      avatar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      avatar.centerYAnchor.constraint(equalTo: container.centerYAnchor),
      avatar.widthAnchor.constraint(equalToConstant: avatarSide),
      avatar.heightAnchor.constraint(equalToConstant: avatarSide),
      container.heightAnchor.constraint(greaterThanOrEqualToConstant: avatarSide),
      column.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: TiebaSkeletonMetrics.gapSmall),
      column.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      column.centerYAnchor.constraint(equalTo: container.centerYAnchor),
    ])
  }

  // MARK: threadReading / subpostsReading（与 TiebaPostRowPlan 最终结构同形）

  /// 记录随行宽变化的边距约束：初始取 iPhone 16pt 页面边距，layoutSubviews 按
  /// 实际 bounds.width 更新为 `cardMarginH(forRowWidth:)` + base（iPad 700 列时卡片外距归 0）。
  private func registerDynamicMargin(
    _ constraint: NSLayoutConstraint,
    base: CGFloat,
    sign: CGFloat
  ) {
    constraint.constant = sign * (TiebaDesignSystem.Space.m + base)
    dynamicMarginConstraints.append((constraint, base, sign))
  }

  /// 主贴 16pt 主卡骨架：元信息 → 标题（两行示意）→ 正文 → 媒体 → 细分隔线 → 回复数/筛选胶囊。
  /// 行高自然撑出，与落地后的 TiebaPostRowPlan .hero 结构对应。
  private func buildThreadReadingHero(withMedia: Bool) {
    let card = makeSurface(radius: TiebaThreadReadingStyle.cardRadius)
    addSubview(card)
    let inner = UIView()
    inner.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(inner)

    let cardLeading = card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16)
    let cardTrailing = card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
    registerDynamicMargin(cardLeading, base: 0, sign: 1)
    registerDynamicMargin(cardTrailing, base: 0, sign: -1)
    NSLayoutConstraint.activate([
      cardLeading, cardTrailing,
      card.topAnchor.constraint(equalTo: topAnchor, constant: TiebaPostRowLayout.cardMarginV),
      // 与 TiebaPostRowPlan .hero rowHeight = cardFrame.maxY + cardMarginV 同高，
      // 真实主贴落地时骨架高度不跳。
      card.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -TiebaPostRowLayout.cardMarginV
      ),
      inner.leadingAnchor.constraint(
        equalTo: card.leadingAnchor, constant: TiebaPostRowLayout.cardPadding
      ),
      inner.trailingAnchor.constraint(
        equalTo: card.trailingAnchor, constant: -TiebaPostRowLayout.cardPadding
      ),
      inner.topAnchor.constraint(
        equalTo: card.topAnchor, constant: TiebaPostRowLayout.cardPadding
      ),
      // 主贴卡底呼吸 8pt（视觉与 plan 的 toolbar 下留白一致）。
      inner.bottomAnchor.constraint(
        equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.s
      ),
    ])

    let meta = makeBar(height: 12, width: 156)
    let titleStack = UIStackView()
    titleStack.axis = .vertical
    titleStack.spacing = 5
    titleStack.alignment = .leading
    titleStack.translatesAutoresizingMaskIntoConstraints = false
    let title1 = makeBar(height: 18)
    let title2 = makeBar(height: 18)
    titleStack.addArrangedSubview(title1)
    titleStack.addArrangedSubview(title2)
    title1.widthAnchor.constraint(equalTo: titleStack.widthAnchor, multiplier: 0.92).isActive = true
    title2.widthAnchor.constraint(equalTo: titleStack.widthAnchor, multiplier: 0.58).isActive = true

    let bodyStack = UIStackView()
    bodyStack.axis = .vertical
    bodyStack.spacing = 6
    bodyStack.alignment = .leading
    bodyStack.translatesAutoresizingMaskIntoConstraints = false
    let body1 = makeBar(height: 14)
    let body2 = makeBar(height: 14)
    bodyStack.addArrangedSubview(body1)
    bodyStack.addArrangedSubview(body2)
    body1.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
    body2.widthAnchor.constraint(equalTo: bodyStack.widthAnchor, multiplier: 0.78).isActive = true

    let divider = makeBlock(radius: 0)
    divider.translatesAutoresizingMaskIntoConstraints = false

    let toolbar = UIView()
    toolbar.translatesAutoresizingMaskIntoConstraints = false
    let replyCount = makeBar(height: 10, width: 92)
    let lzChip = makeBar(height: 12, width: 44)
    let sortChip = makeBar(height: 12, width: 40)
    for view in [replyCount, lzChip, sortChip] {
      toolbar.addSubview(view)
    }
    for view in [meta, titleStack, bodyStack, divider, toolbar] {
      inner.addSubview(view)
    }
    NSLayoutConstraint.activate([
      meta.leadingAnchor.constraint(equalTo: inner.leadingAnchor),
      meta.topAnchor.constraint(equalTo: inner.topAnchor),
      titleStack.leadingAnchor.constraint(equalTo: inner.leadingAnchor),
      titleStack.trailingAnchor.constraint(equalTo: inner.trailingAnchor),
      titleStack.topAnchor.constraint(equalTo: meta.bottomAnchor, constant: 10),
      bodyStack.leadingAnchor.constraint(equalTo: inner.leadingAnchor),
      bodyStack.trailingAnchor.constraint(equalTo: inner.trailingAnchor),
      bodyStack.topAnchor.constraint(equalTo: titleStack.bottomAnchor, constant: 16),
      divider.leadingAnchor.constraint(equalTo: inner.leadingAnchor),
      divider.trailingAnchor.constraint(equalTo: inner.trailingAnchor),
      divider.heightAnchor.constraint(equalToConstant: 1),
      toolbar.leadingAnchor.constraint(equalTo: inner.leadingAnchor),
      toolbar.trailingAnchor.constraint(equalTo: inner.trailingAnchor),
      toolbar.heightAnchor.constraint(equalToConstant: 22),
      toolbar.bottomAnchor.constraint(equalTo: inner.bottomAnchor),
      replyCount.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
      replyCount.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
      sortChip.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor),
      sortChip.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
      lzChip.trailingAnchor.constraint(equalTo: sortChip.leadingAnchor, constant: -8),
      lzChip.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
    ])

    var lastBlock: UIView = bodyStack
    if withMedia {
      let media = makeBlock(radius: TiebaThreadReadingStyle.mediaRadius)
      inner.addSubview(media)
      let height = media.heightAnchor.constraint(equalToConstant: 0)
      NSLayoutConstraint.activate([
        media.leadingAnchor.constraint(equalTo: inner.leadingAnchor),
        media.trailingAnchor.constraint(equalTo: inner.trailingAnchor),
        media.topAnchor.constraint(equalTo: bodyStack.bottomAnchor, constant: 16),
        height,
      ])
      mediaBlock = media
      mediaHeightConstraint = height
      lastBlock = media
    }
    let dividerTop = divider.topAnchor.constraint(equalTo: lastBlock.bottomAnchor, constant: 16)
    dividerTop.isActive = true
    toolbar.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 6).isActive = true
  }

  /// 连续回复行骨架（同帖/楼中楼共用）：
  ///   · 帖内回复：头像 36 + 内容列 12，无外卡，行底发丝线对齐内容列；
  ///   · 楼中楼子回复 compact：头像 30 + gap 8 + 8pt 缩进、上下 4pt、左侧 2pt 轻关系线。
  private func buildReadingReply(compact: Bool, withMedia: Bool) {
    let avatarSide: CGFloat = compact
      ? TiebaPostRowLayout.subReplyAvatarSide
      : TiebaPostRowLayout.avatarSide
    let avatarGap: CGFloat = compact
      ? TiebaPostRowLayout.subReplyAvatarGap
      : TiebaPostRowLayout.avatarGap
    let indent: CGFloat = compact ? TiebaPostRowLayout.subReplyIndent : 0
    let topPad: CGFloat = compact
      ? TiebaPostRowLayout.subReplyTopPadding
      : TiebaPostRowLayout.replyTopPadding
    let bottomPad: CGFloat = compact
      ? TiebaPostRowLayout.subReplyBottomPadding
      : TiebaPostRowLayout.replyBottomPadding
    // 与 plan 同式：头像列 x = cardMarginH + cardPadding + indent（iPhone 另加 16 页边距的
    // 部分是动态 cardMarginH 本身，不能把 TiebaPostRowLayout.replyInset 再叠一次）。
    let contentBase = TiebaPostRowLayout.cardPadding

    let avatar = makeBlock(radius: avatarSide / 2)
    addSubview(avatar)
    let column = UIStackView()
    column.axis = .vertical
    column.spacing = 6
    column.alignment = .leading
    column.translatesAutoresizingMaskIntoConstraints = false
    let name = makeBar(height: 12, width: compact ? 84 : 104)
    let body1 = makeBar(height: 14)
    let body2 = makeBar(height: 14)
    column.addArrangedSubview(name)
    column.addArrangedSubview(body1)
    column.addArrangedSubview(body2)
    body1.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
    body2.widthAnchor.constraint(
      equalTo: column.widthAnchor,
      multiplier: withMedia ? 0.58 : 0.78
    ).isActive = true
    if withMedia {
      let media = makeBlock(radius: TiebaThreadReadingStyle.mediaRadius)
      column.addArrangedSubview(media)
      media.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
      let height = media.heightAnchor.constraint(equalToConstant: 0)
      height.isActive = true
      mediaBlock = media
      mediaHeightConstraint = height
    }
    addSubview(column)

    let hairline = makeBlock(radius: 0)
    hairline.translatesAutoresizingMaskIntoConstraints = false
    addSubview(hairline)

    let avatarLeading = avatar.leadingAnchor.constraint(
      equalTo: leadingAnchor,
      constant: TiebaDesignSystem.Space.m + contentBase + indent
    )
    registerDynamicMargin(avatarLeading, base: contentBase + indent, sign: 1)
    let columnTrailing = column.trailingAnchor.constraint(
      equalTo: trailingAnchor,
      constant: -(TiebaDesignSystem.Space.m + TiebaPostRowLayout.cardPadding)
    )
    registerDynamicMargin(columnTrailing, base: TiebaPostRowLayout.cardPadding, sign: -1)
    NSLayoutConstraint.activate([
      avatarLeading,
      avatar.topAnchor.constraint(equalTo: topAnchor, constant: topPad),
      avatar.widthAnchor.constraint(equalToConstant: avatarSide),
      avatar.heightAnchor.constraint(equalToConstant: avatarSide),
      column.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: avatarGap),
      columnTrailing,
      column.topAnchor.constraint(equalTo: topAnchor, constant: topPad),
      hairline.leadingAnchor.constraint(equalTo: column.leadingAnchor),
      hairline.trailingAnchor.constraint(equalTo: column.trailingAnchor),
      hairline.heightAnchor.constraint(equalToConstant: 1),
      hairline.bottomAnchor.constraint(equalTo: bottomAnchor),
      column.bottomAnchor.constraint(
        equalTo: hairline.topAnchor,
        constant: -max(bottomPad - 1, 0)
      ),
    ])

  }

  /// 楼中楼首格：父楼 16pt 上下文主卡（头像 36 / 正文列 48 + 「展开全文」位置省略）+
  /// 卡外「全部 N 条回复」标题条 + 内容列底发丝线（与子回复连续行相接）。
  private func buildSubpostsReadingParent() {
    let card = makeSurface(radius: TiebaThreadReadingStyle.cardRadius)
    addSubview(card)
    let inner = UIView()
    inner.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(inner)
    let cardLeading = card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16)
    let cardTrailing = card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
    registerDynamicMargin(cardLeading, base: 0, sign: 1)
    registerDynamicMargin(cardTrailing, base: 0, sign: -1)
    NSLayoutConstraint.activate([
      cardLeading, cardTrailing,
      card.topAnchor.constraint(equalTo: topAnchor, constant: TiebaPostRowLayout.cardMarginV),
      inner.leadingAnchor.constraint(
        equalTo: card.leadingAnchor, constant: TiebaPostRowLayout.cardPadding
      ),
      inner.trailingAnchor.constraint(
        equalTo: card.trailingAnchor, constant: -TiebaPostRowLayout.cardPadding
      ),
      inner.topAnchor.constraint(
        equalTo: card.topAnchor, constant: TiebaPostRowLayout.replyTopPadding
      ),
      inner.bottomAnchor.constraint(
        equalTo: card.bottomAnchor, constant: -TiebaPostRowLayout.replyBottomPadding
      ),
    ])

    let avatar = makeBlock(radius: TiebaPostRowLayout.avatarSide / 2)
    let name = makeBar(height: 12, width: 104)
    let chip = makeBar(height: 12, width: 30)
    let meta = makeBar(height: 10, width: 132)
    let bodyStack = UIStackView()
    bodyStack.axis = .vertical
    bodyStack.spacing = 6
    bodyStack.alignment = .leading
    bodyStack.translatesAutoresizingMaskIntoConstraints = false
    let body1 = makeBar(height: 14)
    let body2 = makeBar(height: 14)
    bodyStack.addArrangedSubview(body1)
    bodyStack.addArrangedSubview(body2)
    body1.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
    body2.widthAnchor.constraint(equalTo: bodyStack.widthAnchor, multiplier: 0.7).isActive = true
    for view in [avatar, name, chip, meta, bodyStack] {
      inner.addSubview(view)
    }
    let contentIndent = TiebaPostRowLayout.avatarSide + TiebaPostRowLayout.avatarGap
    NSLayoutConstraint.activate([
      avatar.leadingAnchor.constraint(equalTo: inner.leadingAnchor),
      avatar.topAnchor.constraint(equalTo: inner.topAnchor),
      avatar.widthAnchor.constraint(equalToConstant: TiebaPostRowLayout.avatarSide),
      avatar.heightAnchor.constraint(equalToConstant: TiebaPostRowLayout.avatarSide),
      name.leadingAnchor.constraint(equalTo: inner.leadingAnchor, constant: contentIndent),
      name.topAnchor.constraint(equalTo: inner.topAnchor),
      chip.leadingAnchor.constraint(equalTo: name.trailingAnchor, constant: 6),
      chip.centerYAnchor.constraint(equalTo: name.centerYAnchor),
      meta.leadingAnchor.constraint(equalTo: name.leadingAnchor),
      meta.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 6),
      bodyStack.leadingAnchor.constraint(equalTo: inner.leadingAnchor, constant: contentIndent),
      bodyStack.trailingAnchor.constraint(equalTo: inner.trailingAnchor),
      bodyStack.topAnchor.constraint(equalTo: meta.bottomAnchor, constant: 12),
      bodyStack.bottomAnchor.constraint(equalTo: inner.bottomAnchor),
    ])

    let section = UIView()
    section.translatesAutoresizingMaskIntoConstraints = false
    addSubview(section)
    let sectionTitle = makeBar(height: 12, width: 126)
    section.addSubview(sectionTitle)
    // 与 TiebaSubpostsParentHeaderView 同几何：「全部 N 条回复」标题/发丝线固定在行内
    // 16pt 页边距（iPad 行宽本身已是 700 居中列，不再叠动态卡片外边距）。
    let sectionLeading = sectionTitle.leadingAnchor.constraint(
      equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m
    )
    NSLayoutConstraint.activate([
      section.leadingAnchor.constraint(equalTo: leadingAnchor),
      section.trailingAnchor.constraint(equalTo: trailingAnchor),
      section.topAnchor.constraint(equalTo: card.bottomAnchor, constant: TiebaPostRowLayout.cardMarginV),
      section.heightAnchor.constraint(equalToConstant: 34),
      sectionLeading,
      sectionTitle.centerYAnchor.constraint(equalTo: section.centerYAnchor),
    ])

    let hairline = makeBlock(radius: 0)
    hairline.translatesAutoresizingMaskIntoConstraints = false
    addSubview(hairline)
    NSLayoutConstraint.activate([
      hairline.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      hairline.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      hairline.heightAnchor.constraint(equalToConstant: 1),
      hairline.topAnchor.constraint(equalTo: section.bottomAnchor),
      hairline.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  // MARK: forum / forumBoard（吧页连续阅读面复合骨架）

  private func makeForumBar(
    height: CGFloat,
    width: CGFloat? = nil,
    radius: CGFloat = TiebaDesignSystem.Radius.micro
  ) -> UIView {
    let view = makeBlock(radius: radius)
    view.heightAnchor.constraint(equalToConstant: height).isActive = true
    if let width {
      // 低于 required：极端窄屏（分屏最小宽）下允许压缩，避免约束冲突。
      let widthConstraint = view.widthAnchor.constraint(equalToConstant: width)
      widthConstraint.priority = .defaultHigh
      widthConstraint.isActive = true
    }
    return view
  }

  private func makeForumLine() -> UIView {
    let height = 1 / max(traitCollection.displayScale, 1)
    let line = makeBlock(radius: 0)
    line.heightAnchor.constraint(equalToConstant: height).isActive = true
    return line
  }

  private func makeForumHeroBlock() -> UIView {
    let stack = UIStackView()
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = TiebaDesignSystem.Space.s
    stack.translatesAutoresizingMaskIntoConstraints = false

    let headerRow = UIStackView()
    headerRow.axis = .horizontal
    headerRow.alignment = .center
    headerRow.spacing = TiebaDesignSystem.Space.ms
    let side = TiebaForumHeaderMetrics.avatarSize
    let avatar = makeForumBar(height: side, width: side, radius: side / 2)
    let titleColumn = UIStackView()
    titleColumn.axis = .vertical
    titleColumn.alignment = .leading
    titleColumn.spacing = 6
    titleColumn.addArrangedSubview(makeForumBar(height: 24, width: 100))
    titleColumn.addArrangedSubview(makeForumBar(height: 13, width: 128))
    titleColumn.setContentHuggingPriority(.defaultLow, for: .horizontal)
    titleColumn.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let actions = UIStackView()
    actions.axis = .horizontal
    actions.alignment = .center
    actions.spacing = TiebaDesignSystem.Space.s
    actions.setContentHuggingPriority(.required, for: .horizontal)
    actions.setContentCompressionResistancePriority(.required, for: .horizontal)
    actions.addArrangedSubview(makeForumBar(height: 36, width: 64, radius: 18))
    headerRow.addArrangedSubview(avatar)
    headerRow.addArrangedSubview(titleColumn)
    headerRow.addArrangedSubview(actions)
    stack.addArrangedSubview(headerRow)

    return stack
  }

  private func makeForumPrimaryTabsBlock() -> UIView {
    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false
    container.heightAnchor.constraint(equalToConstant: 44).isActive = true
    let row = UIStackView()
    row.axis = .horizontal
    row.alignment = .center
    row.spacing = 24
    row.translatesAutoresizingMaskIntoConstraints = false
    row.addArrangedSubview(makeForumBar(height: 14, width: 44))
    row.addArrangedSubview(makeForumBar(height: 14, width: 44))
    row.addArrangedSubview(makeForumBar(height: 14, width: 44))
    container.addSubview(row)
    let line = makeForumLine()
    line.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(line)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      row.centerYAnchor.constraint(equalTo: container.centerYAnchor, constant: -2),
      line.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      line.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      line.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
    return container
  }

  private func makeForumBoardsBarBlock() -> UIView {
    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false
    container.heightAnchor.constraint(equalToConstant: 44).isActive = true
    let row = UIStackView()
    row.axis = .horizontal
    row.alignment = .center
    row.spacing = TiebaDesignSystem.Space.s
    row.translatesAutoresizingMaskIntoConstraints = false
    row.addArrangedSubview(makeForumBar(height: 32, width: 56))
    row.addArrangedSubview(makeForumBar(height: 32, width: 64))
    row.addArrangedSubview(makeForumBar(height: 32, width: 56))
    container.addSubview(row)
    let line = makeForumLine()
    line.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(line)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      row.centerYAnchor.constraint(equalTo: container.centerYAnchor),
      line.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      line.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      line.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
    return container
  }

  private func makeForumPinnedHeaderBlock() -> UIView {
    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false
    container.heightAnchor.constraint(equalToConstant: 36).isActive = true
    let icon = makeForumBar(height: 12, width: 12)
    let label = makeForumBar(height: 12, width: 40)
    let line = makeForumLine()
    for subview in [icon, label, line] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      container.addSubview(subview)
    }
    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      icon.centerYAnchor.constraint(equalTo: container.centerYAnchor),
      label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
      label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
      line.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 10),
      line.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      line.centerYAnchor.constraint(equalTo: container.centerYAnchor),
    ])
    return container
  }

  private func makeForumRowPlaceholder() -> UIView {
    let row = UIView()
    row.translatesAutoresizingMaskIntoConstraints = false
    let inner = UIStackView()
    inner.axis = .vertical
    inner.alignment = .fill
    inner.spacing = TiebaDesignSystem.Space.s
    inner.isLayoutMarginsRelativeArrangement = true
    inner.layoutMargins = UIEdgeInsets(
      top: TiebaDesignSystem.Space.s,
      left: 0,
      bottom: TiebaDesignSystem.Space.s,
      right: 0
    )
    inner.insetsLayoutMarginsFromSafeArea = false
    inner.translatesAutoresizingMaskIntoConstraints = false
    row.addSubview(inner)
    NSLayoutConstraint.activate([
      inner.leadingAnchor.constraint(equalTo: row.leadingAnchor),
      inner.trailingAnchor.constraint(equalTo: row.trailingAnchor),
      inner.topAnchor.constraint(equalTo: row.topAnchor),
      inner.bottomAnchor.constraint(equalTo: row.bottomAnchor),
    ])

    let header = UIStackView()
    header.axis = .horizontal
    header.alignment = .center
    header.spacing = TiebaDesignSystem.Space.s
    header.addArrangedSubview(makeForumBar(height: 36, width: 36, radius: 18))
    header.addArrangedSubview(makeForumBar(height: 13, width: 86))
    header.addArrangedSubview(makeForumBar(height: 11, width: 50))
    inner.addArrangedSubview(header)

    inner.addArrangedSubview(makeForumBar(height: 17))

    let abstractStack = UIStackView()
    abstractStack.axis = .vertical
    abstractStack.alignment = .leading
    abstractStack.spacing = 5
    let line1 = makeForumBar(height: 14)
    abstractStack.addArrangedSubview(line1)
    line1.widthAnchor.constraint(equalTo: abstractStack.widthAnchor).isActive = true
    let line2 = makeForumBar(height: 14)
    abstractStack.addArrangedSubview(line2)
    line2.widthAnchor.constraint(equalTo: abstractStack.widthAnchor, multiplier: 0.68)
      .isActive = true
    inner.addArrangedSubview(abstractStack)

    let actions = UIStackView()
    actions.axis = .horizontal
    actions.alignment = .center
    actions.spacing = TiebaDesignSystem.Space.l
    for _ in 0..<3 {
      let group = UIStackView()
      group.axis = .horizontal
      group.alignment = .center
      group.spacing = 6
      group.addArrangedSubview(makeForumBar(height: 18, width: 18))
      group.addArrangedSubview(makeForumBar(height: 11, width: 30))
      actions.addArrangedSubview(group)
    }
    actions.heightAnchor.constraint(equalToConstant: 44).isActive = true
    inner.addArrangedSubview(actions)

    let line = makeForumLine()
    line.translatesAutoresizingMaskIntoConstraints = false
    row.addSubview(line)
    NSLayoutConstraint.activate([
      line.leadingAnchor.constraint(equalTo: row.leadingAnchor),
      line.trailingAnchor.constraint(equalTo: row.trailingAnchor),
      line.bottomAnchor.constraint(equalTo: row.bottomAnchor),
    ])
    return row
  }

  private func buildForum(includeHero: Bool) {
    let root = UIStackView()
    root.axis = .vertical
    root.alignment = .fill
    root.spacing = 0
    root.isLayoutMarginsRelativeArrangement = true
    root.layoutMargins = UIEdgeInsets(
      top: includeHero ? TiebaDesignSystem.Space.m : 0,
      left: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.l,
      right: TiebaDesignSystem.Space.m
    )
    root.insetsLayoutMarginsFromSafeArea = false
    root.translatesAutoresizingMaskIntoConstraints = false
    addSubview(root)
    NSLayoutConstraint.activate([
      root.leadingAnchor.constraint(equalTo: leadingAnchor),
      root.trailingAnchor.constraint(equalTo: trailingAnchor),
      root.topAnchor.constraint(equalTo: topAnchor),
      root.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    if includeHero {
      let hero = makeForumHeroBlock()
      root.addArrangedSubview(hero)
      root.setCustomSpacing(TiebaDesignSystem.Space.s, after: hero)
      root.addArrangedSubview(makeForumPrimaryTabsBlock())
      root.addArrangedSubview(makeForumBoardsBarBlock())
    }
    root.addArrangedSubview(makeForumPinnedHeaderBlock())
    root.addArrangedSubview(makeForumRowPlaceholder())
    root.addArrangedSubview(makeForumRowPlaceholder())
    let feedCount = includeHero ? 3 : 4
    for _ in 0..<feedCount {
      root.addArrangedSubview(makeForumRowPlaceholder())
    }
  }
}

// MARK: - 骨架列表

/// 骨架列表（对齐旧实现骨架列表）：默认 8 格；
/// thread/post 行高自然撑出，card/row 缺省 232/88。
final class TiebaSkeletonList: UIView {
  /// 默认骨架单元数（全 App 统一口径；各页可显式传入更少/更多）。
  static let defaultCount = 8
  /// 形状（换值即重建，供搜索页按 tab 切换 thread/row）。
  var variant: TiebaSkeletonVariant = .thread { didSet { if variant != oldValue { rebuild() } } }
  /// 单元数量（默认 8）。
  var count: Int = TiebaSkeletonList.defaultCount { didSet { if count != oldValue { rebuild() } } }
  /// 单个单元高度（仅 row/card 需要；nil 用变体缺省行高）。
  var itemHeight: CGFloat? { didSet { if itemHeight != oldValue { rebuild() } } }

  /// 占位块颜色 = surfaceTertiary（systemGray5 浅 #E5E5EA / 深 #2C2C2E）。
  var placeholderColor: UIColor = .systemGray5 {
    didSet { if placeholderColor != oldValue { rebuild() } }
  }
  /// 卡片面色（thread/post 卡片容器，默认 theme.card）。
  var cardColor: UIColor = TiebaFeedRowPalette.default.card {
    didSet { if cardColor != oldValue { rebuild() } }
  }
  /// 卡片 hairline 描边（默认 theme.borderCard）。
  var borderColor: UIColor = TiebaFeedRowPalette.default.borderCard {
    didSet { if borderColor != oldValue { rebuild() } }
  }
  /// 应用内深浅（调用方语义输入）。**不再写 overrideUserInterfaceStyle**：骨架
  /// 全是动态色（占位/卡片面 + 描边走 registerForTraitChanges 重解析），trait
  /// 由窗口级 override 与宿主子页下发，变了自己就跟着变。属性保留是因为页面
  /// 仍按旧签名下发它（文件外的调用点，写入无副作用）。
  var isDark: Bool = false
  /// 宿主整块隐藏但不改本视图 isHidden 时的补充挂起（如 Web 覆盖层）。
  var isSuspended: Bool = false { didSet { updatePulse() } }
  /// 列表内边距（原各页 SkeletonList style 的 padding，如 16/8/24）。
  var contentInsets: UIEdgeInsets = .zero { didSet { applyInsets() } }
  /// 骨架之上的一整块前置视图（帖子页的「已知主贴区」占位；换值即重建）。
  /// 宿主只负责给视图，摆位顺序（前置块在最上）由骨架保证。
  var headerView: UIView? {
    didSet { if headerView !== oldValue { rebuild() } }
  }

  private let stack = UIStackView()
  /// 每格一个扫光开关（动画在渲染服务器侧，主线程零参与）。
  private var pulseHosts: [TiebaSkeletonCellView] = []
  private var isPulsing = false
  private var waitStarted: CFTimeInterval?
  private var pulseTask: Task<Void, Never>?

  deinit { pulseTask?.cancel() }

  init(
    variant: TiebaSkeletonVariant = .thread,
    count: Int = TiebaSkeletonList.defaultCount,
    itemHeight: CGFloat? = nil
  ) {
    self.variant = variant
    self.count = count
    self.itemHeight = itemHeight
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    // 顶对齐、自然高度：超出宿主的部分裁掉（不越过底栏/导航栏画出界）
    clipsToBounds = true
    isAccessibilityElement = true
    accessibilityLabel = "内容加载中"
    accessibilityTraits = .updatesFrequently
    stack.axis = .vertical
    stack.alignment = .fill
    stack.isLayoutMarginsRelativeArrangement = true
    // 顶部留白由 contentInsets 一处承担，不让栈再叠一份安全区边距：骨架挂在全屏
    // 列表顶部，栈的 margins 会被自动抬高一份 safeArea.top ⇒ 首个块（帖子页的已知
    // 主贴卡）比真实内容低约 59pt，首包落地时整块往上跳一次（用户 2026-09-18 报的
    // "卡片离顶栏一段空白、加载完突然位移"）。同 80a47e6 修的三处页头栈。
    stack.insetsLayoutMarginsFromSafeArea = false
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    // 只钉上/左右：高度由内容撑出（钉底会让 .fill 分布拉伸最后一个单元）
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
    ])
    let center = NotificationCenter.default
    for name in TiebaDecorationAnimationGate.visibilityNotifications {
      center.addObserver(self, selector: #selector(handleVisibilitySignal), name: name, object: nil)
    }
    rebuild()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isHidden: Bool {
    didSet {
      if isHidden && !oldValue { TiebaLoadTrace.current?.mark("skeletonRemoved") }
      updatePulse()
    }
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    updatePulse()
  }

  @objc private func handleVisibilitySignal(_ notification: Notification) {
    updatePulse()
  }

  // MARK: 组装

  private func applyInsets() {
    // 左右用居中列内缩：骨架挂在全屏列表顶部，而真实行在 700pt 居中列里；两者
    // 不一起收窄的话，帖子页的 Hero 目标卡（骨架 headerView）会按全宽配对，
    // 表现为"卡片先放大到全屏、数据落地再闪回列内"。
    let leading = TiebaLayout.columnInset(for: bounds.width, minimum: contentInsets.left)
    let trailing = TiebaLayout.columnInset(for: bounds.width, minimum: contentInsets.right)
    stack.directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: contentInsets.top,
      leading: leading,
      bottom: contentInsets.bottom,
      trailing: trailing
    )
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    // 宽度变化（旋转 / iPad 分屏）要重算列内缩。
    if bounds.width != lastLaidOutWidth {
      lastLaidOutWidth = bounds.width
      applyInsets()
    }
    updatePulse()
  }

  private var lastLaidOutWidth: CGFloat = 0

  private func rebuild() {
    stopPulse()
    for view in stack.arrangedSubviews {
      stack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
    pulseHosts.removeAll()
    // 前置块恒在最上：真正撑高的那一块由它自己定（内容自然高度）。
    if let headerView {
      stack.addArrangedSubview(headerView)
    }
    stack.spacing = variant.isNaturalHeight ? 0 : TiebaSkeletonMetrics.listGap
    let height = itemHeight ?? variant.defaultItemHeight
    // 吧页复合骨架（forum / forumBoard）整块只渲染 1 个 cell，忽略 count。
    let cellCount = variant.isCompositeForumVariant ? 1 : max(count, 0)
    for index in 0..<cellCount {
      let cell = TiebaSkeletonCellView(
        variant: variant,
        // 真实信息流图文混排：骨架按半数带图交替，首格即含图片占位
        withMedia: index % 2 == 0,
        position: index,
        placeholderColor: placeholderColor,
        cardColor: cardColor,
        borderColor: borderColor
      )
      if let height {
        cell.heightAnchor.constraint(equalToConstant: height).isActive = true
      }
      stack.addArrangedSubview(cell)
      pulseHosts.append(cell)
    }
    applyInsets()
    updatePulse()
  }

  // MARK: 扫光（可见才跑）

  private func updatePulse() {
    guard window != nil, !isHidden, !isSuspended else {
      pulseTask?.cancel()
      pulseTask = nil
      waitStarted = nil
      stopPulse()
      return
    }
    let now = CACurrentMediaTime()
    if waitStarted == nil, hasVisibleHierarchy {
      waitStarted = now
      // 每个列表共享一次唤醒和一次截止，布局、重建及闸门变化不续期。
      pulseTask = Task { @MainActor [weak self] in
        for offset in [TiebaSkeletonMetrics.shimmerDelay, TiebaSkeletonMetrics.shimmerLimit] {
          let remaining = max(0, now + offset - CACurrentMediaTime())
          try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
          guard !Task.isCancelled else { return }
          self?.updatePulse()
        }
      }
    }
    guard let waitStarted else { return }
    let deadline = waitStarted + TiebaSkeletonMetrics.shimmerLimit
    let shouldRun = now >= waitStarted + TiebaSkeletonMetrics.shimmerDelay && now < deadline
      && TiebaMotionWiring.allowsDecorativeMotion
      && UIApplication.shared.applicationState == .active
      && hasVisibleHierarchy
    guard shouldRun else {
      stopPulse()
      return
    }
    guard !isPulsing else { return }
    isPulsing = true
    for (index, cell) in pulseHosts.enumerated() {
      // 每格错开 0.12s：一道光波自上而下走过整个骨架列表，而不是所有格子同时闪。
      cell.setShimmering(
        true, delay: Double(index) * TiebaSkeletonMetrics.shimmerStagger, deadline: deadline
      )
    }
  }

  /// 停止：撤销动画。Reduce Motion / 不可见的静态占位值就是骨块底色本身。
  private func stopPulse() {
    guard isPulsing else { return }
    isPulsing = false
    for cell in pulseHosts {
      cell.setShimmering(false)
    }
  }

  /// 窗口 + 全祖先链都未 hidden 才算可见（宿主可能隐藏的是外层容器）。
  private var hasVisibleHierarchy: Bool {
    guard tiebaIsOnScreen, let window, !bounds.isEmpty,
          convert(bounds, to: window).intersects(window.bounds) else { return false }
    var node: UIView? = self
    while let current = node {
      if current.isHidden || current.alpha <= 0.01 { return false }
      node = current.superview
    }
    return true
  }
}
