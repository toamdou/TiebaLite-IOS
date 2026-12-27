// 推荐/关注信息流独立骨架：
// 与连续阅读面真实行同几何（左右 16pt、头像随场景、标题 16pt 高、摘要两行、
// 媒体块内部 10pt 圆角、操作栏小块、行底 1px 细线），加载→内容交接不跳空白帧；
// 支持 Dynamic Type / iPad 700pt 居中列 / Reduce Motion（静态不扫光）。
import UIKit

final class TiebaExploreFeedSkeletonView: UIView {
  private let scene: TiebaFeedScene
  private let stack = UIStackView()
  private var bones: [TiebaSkeletonBoneView] = []
  private var hairlines: [UIView] = []
  private var leadingConstraint: NSLayoutConstraint?
  private var trailingConstraint: NSLayoutConstraint?
  private var lastWidth: CGFloat = 0
  private var lastTopInset: CGFloat = 0
  private var lastBottomInset: CGFloat = 0

  private let highlightColor = UIColor { traits in
    traits.userInterfaceStyle == .dark
      ? UIColor.white.withAlphaComponent(0.14)
      : UIColor.white.withAlphaComponent(0.55)
  }

  init(frame: CGRect = .zero, scene: TiebaFeedScene = .recommendation) {
    self.scene = scene
    super.init(frame: frame)
    backgroundColor = .clear
    clipsToBounds = true
    isUserInteractionEnabled = false
    isAccessibilityElement = true
    accessibilityLabel = "内容加载中"
    accessibilityTraits = .updatesFrequently
    translatesAutoresizingMaskIntoConstraints = false
    build()
    registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (view: TiebaExploreFeedSkeletonView, _: UITraitCollection) in
      view.refreshColors()
    }
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleReduceMotionChange),
      name: UIAccessibility.reduceMotionStatusDidChangeNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleVisibilityChange),
      name: UIApplication.didBecomeActiveNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleVisibilityChange),
      name: UIApplication.didEnterBackgroundNotification,
      object: nil
    )
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  isolated deinit {
    NotificationCenter.default.removeObserver(self)
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    updateShimmer()
  }

  override var isHidden: Bool {
    didSet { updateShimmer() }
  }

  @objc private func handleReduceMotionChange() {
    updateShimmer()
  }

  @objc private func handleVisibilityChange() {
    updateShimmer()
  }

  /// 与列表静止位同口径：顶部让出安全区 + 固定分段栏，底部留白。
  func setInsets(top: CGFloat, bottom: CGFloat) {
    if abs(top - lastTopInset) > 0.5 {
      lastTopInset = top
      stack.directionalLayoutMargins.top = top
    }
    if abs(bottom - lastBottomInset) > 0.5 {
      lastBottomInset = bottom
      stack.directionalLayoutMargins.bottom = bottom
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    if abs(bounds.width - lastWidth) > 0.5 {
      lastWidth = bounds.width
      // 外层只负责把内容列收进 700pt 居中列；行内 16pt 边距由 stack margins 提供。
      let inset = TiebaLayout.columnInset(for: bounds.width, minimum: 0)
      leadingConstraint?.constant = inset
      trailingConstraint?.constant = -inset
    }
  }

  private func makeBone(radius: CGFloat) -> TiebaSkeletonBoneView {
    let bone = TiebaSkeletonBoneView(radius: radius)
    bone.backgroundColor = .systemGray5
    bone.setShimmerHighlight(highlightColor)
    bone.translatesAutoresizingMaskIntoConstraints = false
    bones.append(bone)
    return bone
  }

  private func build() {
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 0
    stack.isLayoutMarginsRelativeArrangement = true
    stack.insetsLayoutMarginsFromSafeArea = false
    stack.directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.s + 48,
      leading: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.l,
      trailing: TiebaDesignSystem.Space.m
    )
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)

    let leading = stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m)
    let trailing = stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m)
    leadingConstraint = leading
    trailingConstraint = trailing
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor),
      leading,
      trailing,
    ])

    for index in 0..<5 {
      let row = makeRow(hasMedia: index % 2 == 0, hasTwoLineAbstract: index % 2 == 0)
      stack.addArrangedSubview(row)
      if index < 4 {
        let hairline = UIView()
        hairline.backgroundColor = UIColor.separator.withAlphaComponent(0.10)
        hairline.translatesAutoresizingMaskIntoConstraints = false
        hairline.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Surface.hairline).isActive = true
        hairlines.append(hairline)
        stack.addArrangedSubview(hairline)
      }
    }
    refreshColors()
  }

  private func makeRow(hasMedia: Bool, hasTwoLineAbstract: Bool) -> UIView {
    let row = UIView()
    row.translatesAutoresizingMaskIntoConstraints = false
    let avatar = makeBone(radius: scene.avatarSize / 2)
    let stacked = scene == .following
    let name = makeBone(radius: TiebaDesignSystem.Radius.micro)
    let meta = makeBone(radius: TiebaDesignSystem.Radius.micro)
    let title = makeBone(radius: TiebaDesignSystem.Radius.micro)
    let line1 = makeBone(radius: TiebaDesignSystem.Radius.micro)
    let line2 = makeBone(radius: TiebaDesignSystem.Radius.micro)
    let action1 = makeBone(radius: TiebaDesignSystem.Radius.micro)
    let action2 = makeBone(radius: TiebaDesignSystem.Radius.micro)
    let action3 = makeBone(radius: TiebaDesignSystem.Radius.micro)

    row.addSubview(avatar)
    row.addSubview(name)
    row.addSubview(meta)
    row.addSubview(title)
    row.addSubview(line1)
    row.addSubview(line2)
    row.addSubview(action1)
    row.addSubview(action2)
    row.addSubview(action3)

    var constraints: [NSLayoutConstraint] = [
      avatar.leadingAnchor.constraint(equalTo: row.layoutMarginsGuide.leadingAnchor),
      // 与 forumStyle 真实行同口径：cardMarginV(8) + paddingTop(8) = 16。
      avatar.topAnchor.constraint(equalTo: row.topAnchor, constant: TiebaDesignSystem.Space.m),
      avatar.widthAnchor.constraint(equalToConstant: scene.avatarSize),
      avatar.heightAnchor.constraint(equalToConstant: scene.avatarSize),

      name.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: TiebaDesignSystem.Space.s),
      name.centerYAnchor.constraint(equalTo: avatar.centerYAnchor, constant: stacked ? -8 : 0),
      name.widthAnchor.constraint(equalToConstant: 96),
      name.heightAnchor.constraint(equalToConstant: 14),

      stacked ? meta.leadingAnchor.constraint(equalTo: name.leadingAnchor)
        : meta.trailingAnchor.constraint(equalTo: row.layoutMarginsGuide.trailingAnchor, constant: -30),
      stacked ? meta.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 6)
        : meta.centerYAnchor.constraint(equalTo: name.centerYAnchor),
      meta.widthAnchor.constraint(equalToConstant: 64),
      meta.heightAnchor.constraint(equalToConstant: 11),

      title.leadingAnchor.constraint(equalTo: row.layoutMarginsGuide.leadingAnchor),
      title.trailingAnchor.constraint(equalTo: row.layoutMarginsGuide.trailingAnchor, constant: -TiebaDesignSystem.Space.xl),
      title.topAnchor.constraint(equalTo: avatar.bottomAnchor, constant: TiebaDesignSystem.Space.ms),
      title.heightAnchor.constraint(equalToConstant: 16),

      line1.leadingAnchor.constraint(equalTo: title.leadingAnchor),
      line1.trailingAnchor.constraint(equalTo: row.layoutMarginsGuide.trailingAnchor),
      line1.topAnchor.constraint(equalTo: title.bottomAnchor, constant: TiebaDesignSystem.Space.s),
      line1.heightAnchor.constraint(equalToConstant: 12),

      line2.leadingAnchor.constraint(equalTo: title.leadingAnchor),
      line2.trailingAnchor.constraint(
        equalTo: row.layoutMarginsGuide.trailingAnchor, constant: hasTwoLineAbstract ? -48 : -110),
      line2.topAnchor.constraint(equalTo: line1.bottomAnchor, constant: 6),
      line2.heightAnchor.constraint(equalToConstant: 12),
    ]

    var bottomAnchorView: UIView = line2
    if hasMedia {
      let media = makeBone(radius: TiebaDesignSystem.Radius.media)
      media.translatesAutoresizingMaskIntoConstraints = false
      row.addSubview(media)
      constraints += [
        media.leadingAnchor.constraint(equalTo: title.leadingAnchor),
        media.trailingAnchor.constraint(equalTo: row.layoutMarginsGuide.trailingAnchor, constant: -48),
        media.topAnchor.constraint(equalTo: line2.bottomAnchor, constant: TiebaDesignSystem.Space.ms),
        media.heightAnchor.constraint(equalToConstant: 112),
      ]
      bottomAnchorView = media
    }

    let actionTop = bottomAnchorView.bottomAnchor
    constraints += [
      action1.leadingAnchor.constraint(equalTo: row.layoutMarginsGuide.leadingAnchor),
      action1.topAnchor.constraint(equalTo: actionTop, constant: TiebaDesignSystem.Space.ms),
      action1.widthAnchor.constraint(equalToConstant: 44),
      action1.heightAnchor.constraint(equalToConstant: 12),

      action2.centerXAnchor.constraint(equalTo: row.centerXAnchor),
      action2.centerYAnchor.constraint(equalTo: action1.centerYAnchor),
      action2.widthAnchor.constraint(equalToConstant: 44),
      action2.heightAnchor.constraint(equalToConstant: 12),

      action3.trailingAnchor.constraint(equalTo: row.layoutMarginsGuide.trailingAnchor),
      action3.centerYAnchor.constraint(equalTo: action1.centerYAnchor),
      action3.widthAnchor.constraint(equalToConstant: 44),
      action3.heightAnchor.constraint(equalToConstant: 12),

      action1.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
    ]
    NSLayoutConstraint.activate(constraints)
    return row
  }

  func refreshColors() {
    let flat = TiebaListAppearance.isFlat
    backgroundColor = TiebaExploreSurface.listBackground
    for row in stack.arrangedSubviews where !hairlines.contains(row) {
      let padding: CGFloat = flat ? 0 : TiebaFeedRowLayout.cardPaddingX
      row.insetsLayoutMarginsFromSafeArea = false
      row.directionalLayoutMargins = .init(top: 0, leading: padding, bottom: 0, trailing: padding)
      row.layer.cornerCurve = .continuous
      row.layer.cornerRadius = TiebaListAppearance.cardRadius
      row.backgroundColor = TiebaListAppearance.cardSurface
    }
    stack.spacing = flat ? 0 : 4
    for bone in bones {
      bone.backgroundColor = .systemGray5
      bone.setShimmerHighlight(highlightColor)
      bone.refreshShimmerColors()
    }
    for line in hairlines {
      line.backgroundColor = flat ? .separator : .clear
    }
  }

  private func updateShimmer() {
    let on = window != nil
      && !isHidden
      && !TiebaReduceMotion.isEnabled
      && !ProcessInfo.processInfo.isLowPowerModeEnabled
      && UIApplication.shared.applicationState == .active
    for (index, bone) in bones.enumerated() {
      bone.setShimmering(on, delay: Double(index % 8) * 0.03)
    }
  }
}
