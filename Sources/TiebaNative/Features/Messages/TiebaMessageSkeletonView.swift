// 消息域专用骨架：几何与最终行同构（48 头像 / 标题 / 时间 / 两行摘要 /
// 10 圆角引用块；收到的赞同形换 meta；私信为左右气泡）。
// 配色走 TiebaMessageStyle；扫光复用 TiebaSkeletonBoneView，仅在
// Reduce Motion 关闭、前台、非低电量且真正可见时运行。
import UIKit

@MainActor
final class TiebaMessageSkeletonView: UIView {
  enum Variant {
    case notification
    case agree
    case conversation
  }

  private let variant: Variant
  private let stack = UIStackView()
  private var bones: [TiebaSkeletonBoneView] = []
  private var hairlines: [UIView] = []
  private var surfaceView: UIView?
  private var isPulsing = false

  init(variant: Variant) {
    self.variant = variant
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear
    clipsToBounds = true
    isUserInteractionEnabled = false
    isAccessibilityElement = true
    accessibilityLabel = "内容加载中"
    accessibilityTraits = .updatesFrequently

    build()
    refreshColors()

    registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (view: TiebaMessageSkeletonView, _: UITraitCollection) in
      view.refreshColors()
    }
    let center = NotificationCenter.default
    for name in [
      UIApplication.didEnterBackgroundNotification,
      UIApplication.willEnterForegroundNotification,
      UIApplication.didBecomeActiveNotification,
      UIAccessibility.reduceMotionStatusDidChangeNotification,
      TiebaMotionWiring.decorationGateDidChange,
      .NSProcessInfoPowerStateDidChange,
    ] {
      center.addObserver(self, selector: #selector(handleVisibilitySignal), name: name, object: nil)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  isolated deinit {
    NotificationCenter.default.removeObserver(self)
  }

  override var isHidden: Bool {
    didSet {
      if isHidden != oldValue { updatePulse() }
    }
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    updatePulse()
  }

  func refreshColors() {
    for bone in bones {
      bone.backgroundColor = TiebaMessageStyle.skeletonFill
      bone.setShimmerHighlight(TiebaMessageStyle.shimmerHighlight)
      bone.refreshShimmerColors()
    }
    for line in hairlines {
      line.backgroundColor = TiebaMessageStyle.hairline
    }
    surfaceView?.backgroundColor = TiebaMessageStyle.cardSurface
  }

  // MARK: - 构建

  private func build() {
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 0
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    // 与真实列表同一列约束：最少 16pt 页边距、最宽 700pt 居中（iPhone 铺满减 32，iPad 居中 700）。
    let widthFill = stack.widthAnchor.constraint(
      equalTo: widthAnchor, constant: -TiebaDesignSystem.Space.m * 2)
    widthFill.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.s),
      stack.centerXAnchor.constraint(equalTo: centerXAnchor),
      stack.leadingAnchor.constraint(
        greaterThanOrEqualTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      stack.trailingAnchor.constraint(
        lessThanOrEqualTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      stack.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth),
      widthFill,
    ])

    switch variant {
    case .notification:
      buildCardSkeleton(agree: false)
    case .agree:
      buildCardSkeleton(agree: true)
    case .conversation:
      buildConversationSkeleton()
    }
  }

  private func buildCardSkeleton(agree: Bool) {
    let surface = UIView()
    surface.translatesAutoresizingMaskIntoConstraints = false
    surface.backgroundColor = TiebaMessageStyle.cardSurface
    surface.layer.cornerRadius = TiebaMessageStyle.cardRadius
    surface.layer.cornerCurve = .continuous
    surface.clipsToBounds = true
    surfaceView = surface

    let rows = UIStackView()
    rows.axis = .vertical
    rows.alignment = .fill
    rows.spacing = 0
    rows.translatesAutoresizingMaskIntoConstraints = false
    surface.addSubview(rows)
    NSLayoutConstraint.activate([
      rows.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
      rows.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
      rows.topAnchor.constraint(equalTo: surface.topAnchor),
      rows.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
    ])

    for index in 0..<4 {
      let row = agree ? makeAgreeRow() : makeNotificationRow()
      rows.addArrangedSubview(row)
      if index < 3 {
        addHairline(from: row)
      }
    }
    stack.addArrangedSubview(surface)
  }

  private func makeNotificationRow() -> UIView {
    let row = UIView()
    row.translatesAutoresizingMaskIntoConstraints = false
    let avatar = makeBone(radius: TiebaMessageStyle.avatarSide / 2)
    let column = UIView()
    column.translatesAutoresizingMaskIntoConstraints = false
    let name = makeBone(radius: TiebaMessageStyle.microRadius)
    let time = makeBone(radius: TiebaMessageStyle.microRadius)
    let line1 = makeBone(radius: TiebaMessageStyle.microRadius)
    let line2 = makeBone(radius: TiebaMessageStyle.microRadius)
    let quote = makeBone(radius: TiebaMessageStyle.quoteRadius)

    for view in [avatar, column] {
      row.addSubview(view)
    }
    for view in [name, time, line1, line2, quote] {
      column.addSubview(view)
    }

    NSLayoutConstraint.activate([
      avatar.leadingAnchor.constraint(
        equalTo: row.leadingAnchor, constant: TiebaMessageStyle.cardPaddingH),
      avatar.topAnchor.constraint(
        equalTo: row.topAnchor, constant: TiebaMessageStyle.cardPaddingV),
      avatar.widthAnchor.constraint(equalToConstant: TiebaMessageStyle.avatarSide),
      avatar.heightAnchor.constraint(equalToConstant: TiebaMessageStyle.avatarSide),

      column.leadingAnchor.constraint(
        equalTo: avatar.trailingAnchor, constant: TiebaMessageStyle.avatarGap),
      column.trailingAnchor.constraint(
        equalTo: row.trailingAnchor, constant: -TiebaMessageStyle.cardPaddingH),
      column.topAnchor.constraint(
        equalTo: row.topAnchor, constant: TiebaMessageStyle.cardPaddingV),
      column.bottomAnchor.constraint(
        equalTo: row.bottomAnchor, constant: -TiebaMessageStyle.cardPaddingV),
      row.bottomAnchor.constraint(greaterThanOrEqualTo: avatar.bottomAnchor, constant: 12),

      name.leadingAnchor.constraint(equalTo: column.leadingAnchor),
      name.topAnchor.constraint(equalTo: column.topAnchor),
      name.heightAnchor.constraint(equalToConstant: 14),
      name.widthAnchor.constraint(equalTo: column.widthAnchor, multiplier: 0.44),

      time.trailingAnchor.constraint(equalTo: column.trailingAnchor),
      time.centerYAnchor.constraint(equalTo: name.centerYAnchor),
      time.widthAnchor.constraint(equalToConstant: 36),
      time.heightAnchor.constraint(equalToConstant: 10),

      line1.leadingAnchor.constraint(equalTo: column.leadingAnchor),
      line1.trailingAnchor.constraint(equalTo: column.trailingAnchor),
      line1.topAnchor.constraint(equalTo: name.bottomAnchor, constant: TiebaDesignSystem.Space.s),
      line1.heightAnchor.constraint(equalToConstant: 12),

      line2.leadingAnchor.constraint(equalTo: column.leadingAnchor),
      line2.topAnchor.constraint(equalTo: line1.bottomAnchor, constant: 6),
      line2.heightAnchor.constraint(equalToConstant: 12),
      line2.widthAnchor.constraint(equalTo: column.widthAnchor, multiplier: 0.74),

      quote.leadingAnchor.constraint(equalTo: column.leadingAnchor),
      quote.trailingAnchor.constraint(equalTo: column.trailingAnchor),
      quote.topAnchor.constraint(equalTo: line2.bottomAnchor, constant: TiebaDesignSystem.Space.s),
      quote.heightAnchor.constraint(equalToConstant: 44),
      quote.bottomAnchor.constraint(equalTo: column.bottomAnchor),
    ])
    return row
  }

  private func makeAgreeRow() -> UIView {
    let row = UIView()
    row.translatesAutoresizingMaskIntoConstraints = false
    let avatar = makeBone(radius: TiebaMessageStyle.avatarSide / 2)
    let column = UIView()
    column.translatesAutoresizingMaskIntoConstraints = false
    let name = makeBone(radius: TiebaMessageStyle.microRadius)
    let quote = makeBone(radius: TiebaMessageStyle.quoteRadius)
    let meta = makeBone(radius: TiebaMessageStyle.microRadius)

    for view in [avatar, column] {
      row.addSubview(view)
    }
    for view in [name, quote, meta] {
      column.addSubview(view)
    }

    NSLayoutConstraint.activate([
      avatar.leadingAnchor.constraint(
        equalTo: row.leadingAnchor, constant: TiebaMessageStyle.cardPaddingH),
      avatar.topAnchor.constraint(
        equalTo: row.topAnchor, constant: TiebaMessageStyle.cardPaddingV),
      avatar.widthAnchor.constraint(equalToConstant: TiebaMessageStyle.avatarSide),
      avatar.heightAnchor.constraint(equalToConstant: TiebaMessageStyle.avatarSide),

      column.leadingAnchor.constraint(
        equalTo: avatar.trailingAnchor, constant: TiebaMessageStyle.avatarGap),
      column.trailingAnchor.constraint(
        equalTo: row.trailingAnchor, constant: -TiebaMessageStyle.cardPaddingH),
      column.topAnchor.constraint(
        equalTo: row.topAnchor, constant: TiebaMessageStyle.cardPaddingV),
      column.bottomAnchor.constraint(
        equalTo: row.bottomAnchor, constant: -TiebaMessageStyle.cardPaddingV),
      row.bottomAnchor.constraint(greaterThanOrEqualTo: avatar.bottomAnchor, constant: 12),

      name.leadingAnchor.constraint(equalTo: column.leadingAnchor),
      name.topAnchor.constraint(equalTo: column.topAnchor),
      name.heightAnchor.constraint(equalToConstant: 14),
      name.widthAnchor.constraint(equalTo: column.widthAnchor, multiplier: 0.50),

      quote.leadingAnchor.constraint(equalTo: column.leadingAnchor),
      quote.trailingAnchor.constraint(equalTo: column.trailingAnchor),
      quote.topAnchor.constraint(equalTo: name.bottomAnchor, constant: TiebaDesignSystem.Space.s),
      quote.heightAnchor.constraint(equalToConstant: 44),

      meta.leadingAnchor.constraint(equalTo: column.leadingAnchor),
      meta.topAnchor.constraint(equalTo: quote.bottomAnchor, constant: TiebaDesignSystem.Space.s),
      meta.heightAnchor.constraint(equalToConstant: 10),
      meta.widthAnchor.constraint(equalTo: column.widthAnchor, multiplier: 0.60),
      meta.bottomAnchor.constraint(equalTo: column.bottomAnchor),
    ])
    return row
  }

  private func addHairline(from row: UIView) {
    let line = UIView()
    line.translatesAutoresizingMaskIntoConstraints = false
    line.backgroundColor = TiebaMessageStyle.hairline
    row.addSubview(line)
    hairlines.append(line)
    NSLayoutConstraint.activate([
      line.leadingAnchor.constraint(
        equalTo: row.leadingAnchor, constant: TiebaMessageStyle.cardPaddingH),
      line.trailingAnchor.constraint(
        equalTo: row.trailingAnchor, constant: -TiebaMessageStyle.cardPaddingH),
      line.bottomAnchor.constraint(equalTo: row.bottomAnchor),
      line.heightAnchor.constraint(equalToConstant: TiebaMessageStyle.hairlineHeight),
    ])
  }

  private func buildConversationSkeleton() {
    let specs: [(isOwn: Bool, widthRatio: CGFloat, height: CGFloat)] = [
      (false, 0.60, 44),
      (true, 0.72, 60),
      (false, 0.54, 44),
      (true, 0.64, 48),
    ]
    for spec in specs {
      let row = UIView()
      row.translatesAutoresizingMaskIntoConstraints = false
      let bubble = makeBone(radius: TiebaMessageStyle.cardRadius)
      let meta = makeBone(radius: TiebaMessageStyle.microRadius)
      row.addSubview(bubble)
      row.addSubview(meta)

      var constraints: [NSLayoutConstraint] = [
        bubble.topAnchor.constraint(equalTo: row.topAnchor, constant: TiebaDesignSystem.Space.s),
        bubble.widthAnchor.constraint(equalTo: row.widthAnchor, multiplier: spec.widthRatio),
        bubble.heightAnchor.constraint(equalToConstant: spec.height),
        meta.topAnchor.constraint(
          equalTo: bubble.bottomAnchor, constant: TiebaDesignSystem.Space.xs),
        meta.heightAnchor.constraint(equalToConstant: 8),
        meta.widthAnchor.constraint(equalToConstant: 40),
        meta.bottomAnchor.constraint(
          equalTo: row.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      ]
      if spec.isOwn {
        constraints += [
          bubble.trailingAnchor.constraint(equalTo: row.trailingAnchor),
          meta.trailingAnchor.constraint(equalTo: bubble.trailingAnchor),
        ]
      } else {
        constraints += [
          bubble.leadingAnchor.constraint(equalTo: row.leadingAnchor),
          meta.leadingAnchor.constraint(equalTo: bubble.leadingAnchor),
        ]
      }
      NSLayoutConstraint.activate(constraints)
      stack.addArrangedSubview(row)
    }
  }

  private func makeBone(radius: CGFloat) -> TiebaSkeletonBoneView {
    let bone = TiebaSkeletonBoneView(radius: radius)
    bone.translatesAutoresizingMaskIntoConstraints = false
    bone.backgroundColor = TiebaMessageStyle.skeletonFill
    bone.setShimmerHighlight(TiebaMessageStyle.shimmerHighlight)
    bones.append(bone)
    return bone
  }

  // MARK: - 扫光开关

  private func updatePulse() {
    let shouldRun =
      TiebaMotionWiring.allowsDecorativeMotion
      && !ProcessInfo.processInfo.isLowPowerModeEnabled
      && UIApplication.shared.applicationState == .active
      && hasVisibleHierarchy
    guard shouldRun else {
      stopPulse()
      return
    }
    guard !isPulsing else { return }
    isPulsing = true
    for (index, bone) in bones.enumerated() {
      bone.setShimmering(true, delay: Double(index % 8) * 0.06)
    }
  }

  private func stopPulse() {
    isPulsing = false
    for bone in bones {
      bone.setShimmering(false)
    }
  }

  private var hasVisibleHierarchy: Bool {
    guard tiebaIsOnScreen else { return false }
    var node: UIView? = self
    while let current = node {
      if current.isHidden { return false }
      node = current.superview
    }
    return true
  }

  @objc private func handleVisibilitySignal(_ notification: Notification) {
    updatePulse()
  }
}
