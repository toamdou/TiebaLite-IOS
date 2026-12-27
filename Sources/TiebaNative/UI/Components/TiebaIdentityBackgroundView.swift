import CoreImage
import UIKit

/// 默认 B。启动参数 -TiebaIdentityMaterial C 切到静态副本，两个方案不叠加。
final class TiebaIdentityBackgroundView: UIView {
  private let imageView = UIImageView()
  private let material: UIVisualEffectView? = UserDefaults.standard.string(forKey: "TiebaIdentityMaterial") == "C"
    ? nil : UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
  private let fade = CAGradientLayer()
  private weak var avatar: TiebaForumAvatarView?
  private weak var source: UIImage?
  private var preferences: TiebaPreferenceObservation?
  private var render: Task<Void, Never>?
  private var revision = 0
  private var requested: Recipe?
  private var cache: [Recipe: UIImage] = [:]
  var surface = TiebaForumSurface.pageBackground { didSet { setNeedsLayout() } }
  var referenceHeight: CGFloat? { didSet { if oldValue != referenceHeight { setNeedsLayout() } } }

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    accessibilityElementsHidden = true
    clipsToBounds = true
    imageView.contentMode = .scaleAspectFill
    addSubview(imageView)
    if let material { addSubview(material) }
    fade.locations = [0, 0.35, 1]
    layer.addSublayer(fade)
    NotificationCenter.default.addObserver(self, selector: #selector(refresh),
      name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
    preferences = TiebaPreferenceChange.observe(keys: ["hideMedia", "imageLoadType"]) {
      [weak self] in self?.refresh()
    }
    registerForTraitChanges([UITraitAccessibilityContrast.self, UITraitUserInterfaceStyle.self]) {
      (view: TiebaIdentityBackgroundView, _: UITraitCollection) in view.refresh()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func bind(to avatar: TiebaForumAvatarView) {
    if self.avatar !== avatar { display(nil) }
    self.avatar = avatar
    avatar.onImageLoaded = { [weak self, weak avatar] image in
      guard let self, let avatar, self.avatar === avatar else { return }
      // nil 在头像控件替换旧位图之前发出，不能在这个回调里重读旧图。
      self.display(image)
    }
    refresh()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    refresh()
  }

  @objc private func refresh() { display(avatar?.displayedImage) }

  private func display(_ image: UIImage?) {
    let enabled = TiebaForumHeaderMetrics.allowsAvatar
      && !UIAccessibility.isReduceTransparencyEnabled && traitCollection.accessibilityContrast != .high
    let next = enabled ? image : nil
    if next == nil || source !== next {
      revision &+= 1
      render?.cancel()
      requested = nil
      cache.removeAll()
      imageView.image = nil
      source = next
    }
    // 暂离窗口保留同一身份的结果，返回标签时直接复用。离屏换源仍立即清空。
    isHidden = next == nil || window == nil
    if material != nil { imageView.image = next }
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard window != nil, let source, !bounds.isEmpty else { return }
    let dark = traitCollection.userInterfaceStyle == .dark
    let base = surface.resolvedColor(with: traitCollection).withAlphaComponent(1)
    backgroundColor = base
    imageView.frame = bounds
    material?.frame = bounds
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fade.frame = bounds
    let strength: CGFloat = material == nil ? (dark ? 0.78 : 0.68) : (dark ? 0.32 : 0.15)
    let wash = base.withAlphaComponent(strength).cgColor
    fade.colors = [wash, wash, base.cgColor]
    CATransaction.commit()
    guard material == nil, let cg = source.cgImage else { return }
    let ratio = bounds.width / max(referenceHeight ?? bounds.height, 1)
    let recipe = Recipe(revision: revision, aspect: max(1, Int((ratio * 32).rounded())), dark: dark)
    guard requested != recipe else { return }
    requested = recipe
    render?.cancel()
    if let cached = cache[recipe] {
      imageView.image = cached
      return
    }
    let orientation = source.imageOrientation
    render = Task { [weak self] in
      guard let output = await IdentityRenderer.shared.render(cg, orientation: orientation,
        aspect: recipe.aspect, dark: recipe.dark), !Task.isCancelled,
        let self, self.requested == recipe, self.source === self.avatar?.displayedImage else { return }
      let result = UIImage(cgImage: output)
      if self.cache.count >= 4 { self.cache.removeAll() }
      self.cache[recipe] = result
      self.imageView.image = result
    }
  }

  // 单视图内存缓存，换源即清。修改配方随进程重启自然失效。
  private struct Recipe: Hashable {
    let revision: Int
    let aspect: Int
    let dark: Bool
  }
}

private actor IdentityRenderer {
  static let shared = IdentityRenderer()
  private let context = CIContext(options: [.cacheIntermediates: false])

  func render(_ image: CGImage, orientation: UIImage.Orientation, aspect: Int, dark: Bool) -> CGImage? {
    guard !Task.isCancelled else { return nil }
    let orientations: [UIImage.Orientation: Int32] = [.up: 1, .upMirrored: 2, .down: 3,
      .downMirrored: 4, .leftMirrored: 5, .right: 6, .rightMirrored: 7, .left: 8]
    let input = CIImage(cgImage: image).oriented(forExifOrientation: orientations[orientation] ?? 1)
    let ratio = CGFloat(aspect) / 32
    let width = max(1, (256 * min(1, ratio)).rounded())
    let height = max(1, (256 / max(1, ratio)).rounded())
    let scale = max(width / input.extent.width, height / input.extent.height)
    let scaled = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    let crop = CGRect(x: floor(scaled.extent.midX - width / 2), y: floor(scaled.extent.midY - height / 2),
      width: width, height: height)
    let result = scaled.clampedToExtent().cropped(to: crop).clampedToExtent()
      .applyingGaussianBlur(sigma: min(width, height) * 0.10).cropped(to: crop)
      .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: dark ? 0.68 : 0.82])
    return context.createCGImage(result, from: crop)
  }
}
