//  吧相关的公共视图/格式化口径（头像、数字格式化）。\n//  从 Features/Forum/TiebaForumViews.swift 拆出：列表行与 UI/Components 也要用。

import UIKit
import Nuke
import NukeExtensions

final class TiebaForumAvatarView: UIView {
  // 按首字稳定选色，避免复用、重新启动或真实图片加载失败时变色。
  private static let initialTints: [UIColor] = [
    .systemIndigo, .systemTeal, .systemPurple, .systemBlue, .systemPink, .systemOrange,
  ]

  static func styleInitial(_ label: UILabel, text: String) {
    let index = Int(text.unicodeScalars.first?.value ?? 0) % initialTints.count
    let tint = initialTints[index]
    label.backgroundColor = UIColor { traits in
      tint.resolvedColor(with: traits).withAlphaComponent(traits.userInterfaceStyle == .dark ? 0.23 : 0.14)
    }
    label.textColor = .label
  }

  private let imageView = UIImageView()
  private let initialLabel = UILabel()
  /// 固定显示边长（init 约束死了宽高；下采样目标不依赖布局时机）。
  private let side: CGFloat
  var onImageLoaded: ((UIImage?) -> Void)?
  private var loadedURL = ""
  private var loadedInitial = ""

  /// 背景色转发给叶子首字底块（外部如 TiebaPostRowView 设置 avatarView.backgroundColor 仍完全生效），
  /// 容器本身保持透明且不开 clipsToBounds + cornerRadius，彻底消除全 App 头像的 GPU 离屏渲染。
  override var backgroundColor: UIColor? {
    get { initialLabel.backgroundColor }
    set { initialLabel.backgroundColor = newValue }
  }

  init(size: CGFloat) {
    side = size
    super.init(frame: .zero)
    super.backgroundColor = .clear
    clipsToBounds = false
    let radius = size / 2
    initialLabel.backgroundColor = .secondarySystemFill
    initialLabel.layer.cornerRadius = radius
    initialLabel.layer.masksToBounds = true
    // 首字随 Dynamic Type 放大，但上限夹到头像边长的 58%：再大就会在圆里裁字。
    let baseFont = UIFont.systemFont(ofSize: max(size * 0.4, 10), weight: .semibold)
    initialLabel.font = UIFontMetrics(forTextStyle: .headline)
      .scaledFont(for: baseFont, maximumPointSize: max(size * 0.58, 10))
    initialLabel.adjustsFontForContentSizeCategory = true
    initialLabel.adjustsFontSizeToFitWidth = true
    initialLabel.minimumScaleFactor = 0.6
    initialLabel.textColor = .secondaryLabel
    initialLabel.textAlignment = .center
    initialLabel.translatesAutoresizingMaskIntoConstraints = false
    imageView.contentMode = .scaleAspectFill
    imageView.layer.cornerRadius = radius
    imageView.layer.masksToBounds = true
    imageView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(initialLabel)
    addSubview(imageView)
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: size),
      heightAnchor.constraint(equalToConstant: size),
      initialLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
      initialLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
      initialLabel.topAnchor.constraint(equalTo: topAnchor),
      initialLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
      imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
      imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
      imageView.topAnchor.constraint(equalTo: topAnchor),
      imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(url: String, initial: String) {
    let prefix = String(initial.prefix(1))
    if loadedInitial != prefix {
      loadedInitial = prefix
      initialLabel.text = prefix
      Self.styleInitial(initialLabel, text: prefix)
    }
    if url == loadedURL, !url.isEmpty, imageView.image != nil {
      return
    }
    if loadedURL != url {
      cancelRequest(for: imageView)
      imageView.image = nil
      onImageLoaded?(nil)
    }
    loadedURL = url
    initialLabel.isHidden = false
    let target: URL?
    if url.hasPrefix("file://") || url.hasPrefix("ph://") {
      target = URL(string: url)
    } else {
      target = TiebaRowDict.sanitizedURL(url)
    }
    guard let target else {
      cancelRequest(for: imageView)
      imageView.image = nil
      return
    }
    loadImage(
      with: TiebaNuke.secureURL(target),
      options: TiebaNuke.options(maxPixel: side * max(traitCollection.displayScale, 1)),
      into: imageView
    ) { [weak self] result in
      guard let self, self.loadedURL == url, case .success = result else { return }
      self.initialLabel.isHidden = true
      self.onImageLoaded?(self.imageView.image)
    }
  }

  /// 取消在途头像请求并清图（行复用/离屏时调用，避免旧请求继续下载解码）。
  func cancelImageWork() {
    cancelRequest(for: imageView)
    imageView.image = nil
    onImageLoaded?(nil)
    loadedURL = ""
    initialLabel.isHidden = false
  }

  /// 当前已加载的头像位图（原生查看器转场权威源，避免整窗视图树扫描）。
  var displayedImage: UIImage? { imageView.image }
}

enum TiebaForumFormat {
  /// 与旧实现 formatCount 同规则（亿 / 万 / k，一位小数 half-up）。
  static func count(_ value: Double) -> String {
    guard value.isFinite else { return "" }
    if value >= 100_000_000 { return oneDecimal(value / 100_000_000) + "亿" }
    if value >= 10_000 { return oneDecimal(value / 10_000) + "万" }
    if value >= 1_000 { return oneDecimal(value / 1_000) + "k" }
    if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
    return String(value)
  }

  static func count(_ value: Int) -> String { count(Double(value)) }

  /// toFixed(1) 半进位：先量化到 0.1 再格式化，避免 %.1f 的银行家舍入。
  private static func oneDecimal(_ value: Double) -> String {
    let rounded = (value * 10 + 0.5).rounded(.down) / 10
    return String(format: "%.1f", rounded)
  }
}
