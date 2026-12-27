import CoreImage
import UIKit

/// 默认系统材质。调试参数 A / B / C 分别强制纯色、系统材质、静态柔焦。
final class TiebaIdentityBackgroundView: UIView {
  // A 仅显示页面底色，B 为默认系统材质，C 使用本地静态渲染。
  private let plain = UserDefaults.standard.string(forKey: "TiebaIdentityMaterial") == "A"
  private let imageView = UIImageView()
  private var material: UIVisualEffectView?
  private var usesStatic: Bool {
    switch UserDefaults.standard.string(forKey: "TiebaIdentityMaterial") {
    case "B": return false
    case "C": return true
    default: return TiebaPreferenceSnapshot.bool("staticIdentityBlur", default: false)
    }
  }
  private let fade = CAGradientLayer()
  private var lastBase: UIColor?
  private var lastStrength: CGFloat?
  private weak var avatar: TiebaForumAvatarView?
  private weak var source: UIImage?
  private var preferences: TiebaPreferenceObservation?
  private var render: Task<Void, Never>?
  private var revision = 0
  private var requested: Recipe?
  private var displayed: Recipe?
  private var failed: Recipe?
  private var retries = 0
  private var recent: [Recipe] = []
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
    fade.locations = [0, 0.35, 1]
    layer.addSublayer(fade)
    NotificationCenter.default.addObserver(self, selector: #selector(refresh),
      name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(refresh),
      name: UIApplication.didBecomeActiveNotification, object: nil)
    preferences = TiebaPreferenceChange.observe(keys: ["hideMedia", "imageLoadType", "staticIdentityBlur"]) {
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

  @objc private func refresh() {
    let live = !plain && !usesStatic
    if window != nil {
      TiebaPerformanceMetrics.shared.increment("background.variant." + (plain ? "A" : live ? "B" : "C"))
    }
    if live != (material != nil) {
      display(nil)
      material?.removeFromSuperview()
      material = nil
      if live {
        let effect = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        material = effect
        addSubview(effect)
        layer.addSublayer(fade)
      }
    }
    if window == nil {
      render?.cancel()
      requested = nil
    } else if failed != nil && retries < 2 {
      failed = nil
      retries += 1
    }
    display(avatar?.displayedImage)
  }

  private func display(_ image: UIImage?) {
    let enabled = !plain && TiebaForumHeaderMetrics.allowsAvatar
      && !UIAccessibility.isReduceTransparencyEnabled && traitCollection.accessibilityContrast != .high
    let next = enabled ? image : nil
    if next == nil || source !== next {
      revision &+= 1
      render?.cancel()
      requested = nil
      displayed = nil
      failed = nil
      retries = 0
      recent.removeAll()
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
    if lastBase != base || lastStrength != strength {
      lastBase = base
      lastStrength = strength
      let wash = base.withAlphaComponent(strength).cgColor
      fade.colors = [wash, wash, base.cgColor]
    }
    CATransaction.commit()
    guard material == nil, let cg = source.cgImage else { return }
    let ratio = bounds.width / max(referenceHeight ?? bounds.height, 1)
    let recipe = Recipe(revision: revision, aspect: max(1, Int((ratio * 32).rounded())), dark: dark)
    guard requested != recipe else { return }
    render?.cancel()
    requested = nil
    guard displayed != recipe else { return }
    displayed = nil
    imageView.image = nil
    guard failed != recipe else { return }
    if failed != nil { failed = nil; retries = 0 }
    if let cached = cache[recipe] {
      recent.removeAll { $0 == recipe }
      recent.append(recipe)
      displayed = recipe
      imageView.image = cached
      return
    }
    requested = recipe
    let orientation = source.imageOrientation
    render = Task { [weak self] in
      let output = await IdentityRenderer.shared.render(cg, orientation: orientation,
        aspect: recipe.aspect, dark: recipe.dark)
      guard !Task.isCancelled, let self, self.requested == recipe else { return }
      self.requested = nil
      guard self.window != nil, let source = self.source, source === self.avatar?.displayedImage else { return }
      guard let output else { self.failed = recipe; return }
      self.displayed = recipe
      self.retries = 0
      let result = UIImage(cgImage: output)
      if self.recent.count >= 4 { self.cache.removeValue(forKey: self.recent.removeFirst()) }
      self.recent.append(recipe)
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
