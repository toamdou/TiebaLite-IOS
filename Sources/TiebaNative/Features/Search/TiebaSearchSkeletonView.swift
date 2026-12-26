// 搜索页独立骨架：按当前分类（帖子 / 贴吧 / 用户）使用与真实结果行一致的几何：
// 帖子 = 连续阅读面（无卡面，16pt 边距，行底 1px 细线，媒体 10pt 圆角）；
// 贴吧 / 用户 = 44pt 圆头像 + 标题 17 + 元信息 13 + 细线连续行。
// 加载→结果交接稳定，不出现空白帧/跳动；支持 Dynamic Type / iPad 700 列 / Reduce Motion 静态。
import UIKit

final class TiebaSearchSkeletonView: UIView {
  enum Variant {
    case thread
    case forum
    case user
  }

  private let stack = UIStackView()
  private var bones: [TiebaSkeletonBoneView] = []
  private var hairlines: [UIView] = []
  private var leadingConstraint: NSLayoutConstraint?
  private var trailingConstraint: NSLayoutConstraint?
  private var lastWidth: CGFloat = 0
  private var currentVariant: Variant = .thread

  private let highlightColor = UIColor { traits in
    traits.userInterfaceStyle == .dark
      ? UIColor.white.withAlphaComponent(0.14)
      : UIColor.white.withAlphaComponent(0.55)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    clipsToBounds = true
    isUserInteractionEnabled = false
    isAccessibilityElement = true
    accessibilityLabel = "内容加载中"
    accessibilityTraits = .updatesFrequently
    translatesAutoresizingMaskIntoConstraints = false
    buildContainer()
    rebuild()
    registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (view: TiebaSearchSkeletonView, _: UITraitCollection) in
      view.refreshColors()
    }
    let center = NotificationCenter.default
    center.addObserver(
      self,
      selector: #selector(handleEnvironmentChange),
      name: UIAccessibility.reduceMotionStatusDidChangeNotification,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(handleEnvironmentChange),
      name: UIApplication.didBecomeActiveNotification,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(handleEnvironmentChange),
      name: UIApplication.didEnterBackgroundNotification,
      object: nil
    )
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  isolated deinit {
    NotificationCenter.default.removeObserver(self)
  }

  func configure(_ variant: Variant) {
    guard variant != currentVariant || bones.isEmpty else { return }
    currentVariant = variant
    rebuild()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    updateShimmer()
  }

  override var isHidden: Bool {
    didSet { updateShimmer() }
  }

  @objc private func handleEnvironmentChange() {
    updateShimmer()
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

  private func buildContainer() {
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 0
    stack.isLayoutMarginsRelativeArrangement = true
    stack.insetsLayoutMarginsFromSafeArea = false
    stack.directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.s,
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
  }

  private func clear() {
    for view in stack.arrangedSubviews {
      stack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
    bones.removeAll()
    hairlines.removeAll()
  }

  private func rebuild() {
    clear()
    switch currentVariant {
    case .thread:
      for index in 0..<5 {
        let row = makeThreadRow(hasMedia: index % 2 == 0, hasTwoLines: index % 3 != 2)
        stack.addArrangedSubview(row)
        if index < 4 { stack.addArrangedSubview(makeHairline()) }
      }
    case .forum, .user:
      for index in 0..<6 {
        let row = makeSimpleRow()
        stack.addArrangedSubview(row)
        if index < 5 { stack.addArrangedSubview(makeHairline()) }
      }
    }
    refreshColors()
    updateShimmer()
  }

  private func makeHairline() -> UIView {
    let line = UIView()
    line.backgroundColor = UIColor.separator.withAlphaComponent(0.10)
    line.translatesAutoresizingMaskIntoConstraints = false
    line.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Surface.hairline).isActive = true
    hairlines.append(line)
    return line
  }

  private func makeBone(radius: CGFloat) -> TiebaSkeletonBoneView {
    let bone = TiebaSkeletonBoneView(radius: radius)
    bone.backgroundColor = .systemGray5
    bone.setShimmerHighlight(highlightColor)
    bone.translatesAutoresizingMaskIntoConstraints = false
    bones.append(bone)
    return bone
  }

  private func makeThreadRow(hasMedia: Bool, hasTwoLines: Bool) -> UIView {
    let row = UIView()
    row.translatesAutoresizingMaskIntoConstraints = false
    let avatar = makeBone(radius: 18)
    let name = makeBone(radius: TiebaDesignSystem.Radius.micro)
    let meta = makeBone(radius: TiebaDesignSystem.Radius.micro)
    let title = makeBone(radius: TiebaDesignSystem.Radius.micro)
    let line1 = makeBone(radius: TiebaDesignSystem.Radius.micro)
    let line2 = makeBone(radius: TiebaDesignSystem.Radius.micro)
    let action1 = makeBone(radius: TiebaDesignSystem.Radius.micro)
    let action2 = makeBone(radius: TiebaDesignSystem.Radius.micro)
    let action3 = makeBone(radius: TiebaDesignSystem.Radius.micro)

    for view in [avatar, name, meta, title, line1, line2, action1, action2, action3] {
      row.addSubview(view)
    }

    var constraints: [NSLayoutConstraint] = [
      avatar.leadingAnchor.constraint(equalTo: row.leadingAnchor),
      // 与 forumStyle 真实行同口径：cardMarginV(8) + paddingTop(8) = 16。
      avatar.topAnchor.constraint(equalTo: row.topAnchor, constant: TiebaDesignSystem.Space.m),
      avatar.widthAnchor.constraint(equalToConstant: 36),
      avatar.heightAnchor.constraint(equalToConstant: 36),

      name.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: TiebaDesignSystem.Space.s),
      name.centerYAnchor.constraint(equalTo: avatar.centerYAnchor, constant: -5),
      name.widthAnchor.constraint(equalToConstant: 96),
      name.heightAnchor.constraint(equalToConstant: 14),

      meta.leadingAnchor.constraint(equalTo: name.leadingAnchor),
      meta.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 6),
      meta.widthAnchor.constraint(equalToConstant: 64),
      meta.heightAnchor.constraint(equalToConstant: 11),

      title.leadingAnchor.constraint(equalTo: row.leadingAnchor),
      title.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -TiebaDesignSystem.Space.xl),
      title.topAnchor.constraint(equalTo: avatar.bottomAnchor, constant: TiebaDesignSystem.Space.ms),
      title.heightAnchor.constraint(equalToConstant: 16),

      line1.leadingAnchor.constraint(equalTo: title.leadingAnchor),
      line1.trailingAnchor.constraint(equalTo: row.trailingAnchor),
      line1.topAnchor.constraint(equalTo: title.bottomAnchor, constant: TiebaDesignSystem.Space.s),
      line1.heightAnchor.constraint(equalToConstant: 12),
    ]

    var bottomAnchorView: UIView = line1
    if hasTwoLines {
      constraints += [
        line2.leadingAnchor.constraint(equalTo: title.leadingAnchor),
        line2.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -72),
        line2.topAnchor.constraint(equalTo: line1.bottomAnchor, constant: 6),
        line2.heightAnchor.constraint(equalToConstant: 12),
      ]
      bottomAnchorView = line2
    } else {
      line2.isHidden = true
    }

    if hasMedia {
      let media = makeBone(radius: TiebaDesignSystem.Radius.media)
      row.addSubview(media)
      constraints += [
        media.leadingAnchor.constraint(equalTo: title.leadingAnchor),
        media.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -48),
        media.topAnchor.constraint(equalTo: bottomAnchorView.bottomAnchor, constant: TiebaDesignSystem.Space.ms),
        media.heightAnchor.constraint(equalToConstant: 104),
      ]
      bottomAnchorView = media
    }

    let actionTop = bottomAnchorView.bottomAnchor
    constraints += [
      action1.leadingAnchor.constraint(equalTo: row.leadingAnchor),
      action1.topAnchor.constraint(equalTo: actionTop, constant: TiebaDesignSystem.Space.ms),
      action1.widthAnchor.constraint(equalToConstant: 44),
      action1.heightAnchor.constraint(equalToConstant: 12),

      action2.centerXAnchor.constraint(equalTo: row.centerXAnchor),
      action2.centerYAnchor.constraint(equalTo: action1.centerYAnchor),
      action2.widthAnchor.constraint(equalToConstant: 44),
      action2.heightAnchor.constraint(equalToConstant: 12),

      action3.trailingAnchor.constraint(equalTo: row.trailingAnchor),
      action3.centerYAnchor.constraint(equalTo: action1.centerYAnchor),
      action3.widthAnchor.constraint(equalToConstant: 44),
      action3.heightAnchor.constraint(equalToConstant: 12),

      action1.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
    ]
    NSLayoutConstraint.activate(constraints)
    return row
  }

  private func makeSimpleRow() -> UIView {
    let row = UIView()
    row.translatesAutoresizingMaskIntoConstraints = false
    let avatar = makeBone(radius: 22)
    let title = makeBone(radius: TiebaDesignSystem.Radius.micro)
    let subtitle = makeBone(radius: TiebaDesignSystem.Radius.micro)
    row.addSubview(avatar)
    row.addSubview(title)
    row.addSubview(subtitle)
    NSLayoutConstraint.activate([
      avatar.leadingAnchor.constraint(equalTo: row.leadingAnchor),
      avatar.centerYAnchor.constraint(equalTo: row.centerYAnchor),
      avatar.widthAnchor.constraint(equalToConstant: 44),
      avatar.heightAnchor.constraint(equalToConstant: 44),

      title.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
      title.topAnchor.constraint(equalTo: row.topAnchor, constant: 13),
      title.widthAnchor.constraint(equalToConstant: 120),
      title.heightAnchor.constraint(equalToConstant: 16),

      subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
      subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
      subtitle.widthAnchor.constraint(equalToConstant: 188),
      subtitle.heightAnchor.constraint(equalToConstant: 12),

      // paddingV(12)×2 + avatar 44 = 68，与真实简单行同高。
      row.heightAnchor.constraint(equalToConstant: 68),
    ])
    return row
  }

  private func refreshColors() {
    for bone in bones {
      bone.backgroundColor = .systemGray5
      bone.setShimmerHighlight(highlightColor)
      bone.refreshShimmerColors()
    }
    for line in hairlines {
      line.backgroundColor = UIColor.separator.withAlphaComponent(0.10)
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
