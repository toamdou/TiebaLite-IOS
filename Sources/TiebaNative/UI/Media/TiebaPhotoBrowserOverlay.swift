// 从 TiebaPhotoBrowser.swift 拆出（H10 千行文件拆分）：缩略图源视图 + 顶栏/页码覆盖层。
// 纯搬运：整类型逐字搬走。

import JXPhotoBrowser
import Nuke
import UIKit

/// 转场源视图的替身：只做 Zoom 转场的几何/图像载体（恒隐藏）。矩形来自
/// 原生列表被点图片视图的窗口 frame；真缩略图在 Modal 底下保持可见。
final class TiebaPhotoSourceThumbnailView: UIImageView {}

// MARK: - 顶栏 chrome overlay（关闭 + 页码/标题 + 保存/分享）

/// 顶部关闭、页码和标题，底部保存与分享。仅按钮接收触摸。
/// 动作（save/share）由 session 转给原生 ActionController 执行。
/// iOS 26 起由系统提供玻璃按钮和按压反馈。
final class TiebaPhotoBrowserChromeOverlay: UIView, JXPhotoBrowserOverlay {
  var onClose: (() -> Void)?
  var onToggleGIF: (() -> Void)?
  private let gifButton = UIButton(type: .custom)
  private let originalButton = UIButton(type: .custom)
  /// 顶栏动作：与长按菜单同一套枚举（单一事实来源）。
  var onAction: ((TiebaPhotoBrowserAction) -> Void)?

  private static let buttonSize: CGFloat = 44
  private static let horizontalPadding: CGFloat = 16
  private static let minimumTopPadding: CGFloat = 30

  private let topShade = CAGradientLayer()
  private let bottomShade = CAGradientLayer()
  /// 顶栏按钮的普通宿主容器（无材质，只负责几何锚点）。
  private let buttonHost = UIView()
  private let closeButton = UIButton(type: .custom)
  private let saveButton = UIButton(type: .custom)
  private let shareButton = UIButton(type: .custom)
  var shareAnchor: UIView { shareButton }
  private let counterLabel = UILabel()
  private let titleLabel = UILabel()
  /// 中间「页码 + 标题」列（持有它才能把这一行聚合成一个可访问单元，见 updateCounter）。
  private let centerStack = UIStackView()
  private let title: String?
  private var totalItems = 0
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

    for shade in [topShade, bottomShade] {
      shade.colors = [0.82, 0.58, 0.0].map { UIColor.black.withAlphaComponent(CGFloat($0)).cgColor }
      shade.locations = [0, 0.55, 1]
      layer.addSublayer(shade)
    }
    bottomShade.startPoint = CGPoint(x: 0.5, y: 1)
    bottomShade.endPoint = CGPoint(x: 0.5, y: 0)

    buttonHost.translatesAutoresizingMaskIntoConstraints = false
    addSubview(buttonHost)
    NSLayoutConstraint.activate([
      buttonHost.leadingAnchor.constraint(equalTo: leadingAnchor),
      buttonHost.trailingAnchor.constraint(equalTo: trailingAnchor),
      buttonHost.topAnchor.constraint(equalTo: topAnchor),
      buttonHost.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    configureButton(closeButton, symbol: "xmark", weight: .bold, label: "关闭图片查看器")
    closeButton.addTarget(self, action: #selector(handleClose), for: .touchUpInside)
    configureButton(saveButton, symbol: "square.and.arrow.down", weight: .medium, label: "保存到相册")
    saveButton.addTarget(self, action: #selector(handleSave), for: .touchUpInside)
    configureButton(shareButton, symbol: "square.and.arrow.up", weight: .medium, label: "分享图片")
    shareButton.addTarget(self, action: #selector(handleShare), for: .touchUpInside)
    configureButton(gifButton, symbol: "play.fill", weight: .medium, label: "播放动图")
    gifButton.isHidden = true
    gifButton.addAction(UIAction { [weak self] _ in self?.onToggleGIF?() }, for: .touchUpInside)
    configureButton(originalButton, symbol: nil, weight: .medium, label: "查看原图")
    originalButton.configuration?.title = "原图"
    originalButton.titleLabel?.adjustsFontSizeToFitWidth = true
    originalButton.titleLabel?.minimumScaleFactor = 0.6
    originalButton.isHidden = true
    originalButton.addAction(UIAction { [weak self] _ in self?.onAction?(.viewOriginal) }, for: .touchUpInside)

    counterLabel.textColor = TiebaMediaVisual.glyph
    // 页码 = 数字：等宽 tabular + Dynamic Type（与列表数字同一口径）。
    counterLabel.font = TiebaFont.tabular(TiebaSimpleText.font(size: 16, weight: .semibold))
    counterLabel.adjustsFontForContentSizeCategory = true
    counterLabel.textAlignment = .center

    titleLabel.text = title
    titleLabel.textColor = TiebaMediaVisual.secondaryGlyph
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .medium)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textAlignment = .center
    titleLabel.numberOfLines = 2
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
    let centerTrailing = centerStack.trailingAnchor.constraint(
      lessThanOrEqualTo: trailingAnchor, constant: -104)
    centerLeadingConstraint = centerLeading
    centerTrailingConstraint = centerTrailing
    NSLayoutConstraint.activate([
      centerStack.centerXAnchor.constraint(equalTo: centerXAnchor),
      centerStack.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
      centerLeading,
      centerTrailing,
    ])
  }

  private func configureButton(
    _ button: UIButton,
    symbol: String?,
    weight: UIImage.SymbolWeight,
    label: String
  ) {
    button.translatesAutoresizingMaskIntoConstraints = false
    button.tintColor = TiebaMediaVisual.glyph
    let image = symbol.flatMap {
      UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: weight))
    }
    var config: UIButton.Configuration
    if #available(iOS 26.0, *) {
      button.overrideUserInterfaceStyle = .dark
      config = .glass()
    } else {
      config = .filled()
      config.baseBackgroundColor = TiebaMediaVisual.controlSurface
    }
    config.cornerStyle = .capsule
    config.image = image
    config.baseForegroundColor = TiebaMediaVisual.glyph
    config.contentInsets = .zero
    button.configuration = config
    button.accessibilityLabel = label
    button.isPointerInteractionEnabled = true
    buttonHost.addSubview(button)
    NSLayoutConstraint.activate([
      button.widthAnchor.constraint(equalToConstant: Self.buttonSize),
      button.heightAnchor.constraint(equalToConstant: Self.buttonSize),
    ])
  }

  // MARK: JXPhotoBrowserOverlay

  func setup(with browser: JXPhotoBrowserViewController) {
    translatesAutoresizingMaskIntoConstraints = false
    let container = browser.view!
    let top = topAnchor.constraint(equalTo: container.topAnchor)
    let leading = leadingAnchor.constraint(equalTo: container.leadingAnchor)
    let trailing = trailingAnchor.constraint(equalTo: container.trailingAnchor)
    NSLayoutConstraint.activate([top, leading, trailing, bottomAnchor.constraint(equalTo: container.bottomAnchor)])

    // 取消退出或从全屏分享返回时只重建与外部容器的约束。
    if topPaddingConstraint != nil {
      updateMetrics()
      return
    }

    let closeLeading = closeButton.leadingAnchor.constraint(
      equalTo: buttonHost.leadingAnchor,
      constant: Self.horizontalPadding
    )
    closeLeadingConstraint = closeLeading
    closeLeading.isActive = true
    topPaddingConstraint = closeButton.topAnchor.constraint(equalTo: buttonHost.topAnchor, constant: Self.minimumTopPadding)
    topPaddingConstraint?.isActive = true
    let saveTrailing = saveButton.trailingAnchor.constraint(
      equalTo: buttonHost.trailingAnchor,
      constant: -Self.horizontalPadding
    )
    saveTrailingConstraint = saveTrailing
    saveTrailing.isActive = true
    originalButton.trailingAnchor.constraint(equalTo: saveButton.trailingAnchor).isActive = true
    originalButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor).isActive = true
    saveButton.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -8).isActive = true
    shareButton.leadingAnchor.constraint(equalTo: closeButton.leadingAnchor).isActive = true
    shareButton.bottomAnchor.constraint(equalTo: saveButton.bottomAnchor).isActive = true
    gifButton.centerXAnchor.constraint(equalTo: buttonHost.centerXAnchor).isActive = true
    gifButton.centerYAnchor.constraint(equalTo: saveButton.centerYAnchor).isActive = true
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
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    topShade.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(centerStack.frame.maxY, closeButton.frame.maxY) + 44)
    let bottomHeight = safeAreaInsets.bottom + 124
    bottomShade.frame = CGRect(x: 0, y: bounds.height - bottomHeight, width: bounds.width, height: bottomHeight)
    CATransaction.commit()
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let hit = super.hitTest(point, with: event)
    return hit === self || hit === buttonHost ? nil : hit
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
    closeLeadingConstraint?.constant = insets.left + Self.horizontalPadding
    saveTrailingConstraint?.constant = -(insets.right + Self.horizontalPadding)
    centerLeadingConstraint?.constant = insets.left + 64
    centerTrailingConstraint?.constant = -(insets.right + 64)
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

  func setOriginalAvailable(_ available: Bool) {
    originalButton.isHidden = !available
  }

  func setGIFPlaying(_ playing: Bool?) {
    gifButton.isHidden = playing == nil
    guard let playing else { return }
    gifButton.configuration?.image = UIImage(systemName: playing ? "pause.fill" : "play.fill")
    gifButton.accessibilityLabel = playing ? "暂停动图" : "播放动图"
  }

  // 玻璃及其祖先保持不透明。显隐、命中与辅助焦点同步切换。
  func setVisible(_ visible: Bool) {
    isHidden = !visible
    accessibilityElementsHidden = !visible
  }

  @objc private func handleClose() {
    onClose?()
  }

  @objc private func handleSave() {
    onAction?(.save)
  }

  @objc private func handleShare() {
    onAction?(.share)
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
