// 从 TiebaPostRowInline.swift 拆出（按类型分文件，纯搬运、整类型逐字搬走）。

import UIKit

/// 15 根柱（旧实现 AUDIO_WAVEFORM_BARS 同值），按进度着色。
/// 渲染算法移植自上游 submodules/AudioWaveformNode/Sources/AudioWaveformNode.swift:121-232。
///
/// [性能 2026-12-03] 不再每一格进度都 `setNeedsDisplay()` 重走 `draw(_:)`：语音播放时
/// AVPlayer 的时间观察者每 ~0.1-0.2s 就把 progress 写进来，旧实现每次都让 UIKit 在主线程
/// 重新光栅化整块 backing store。改法是「静态柱图 + 遮罩平移」：
///   · 两份柱图（全暗 / 全亮）只在尺寸、缩放、颜色变化时各烘一次（各 1 张 CGImage）；
///   · 进度只改 activeLayer 的 mask 宽度 —— 纯合成器改属性，没有 draw、没有 backing store；
///   · 语义与原 draw 一致：`ceil(15 * progress)` 根柱整根点亮（mask 宽度对齐到整根柱）。
final class TiebaAudioWaveformBarView: UIView {
  /// 兜底波形：没有样本、或样本是坏数据时画它，而不是留空。上游 :162-170 生成**随机**
  /// 假样本；本仓改用固定 15 根手工柱，保证同一个波形宽度下观感稳定（也正是原有外观）。
  static let fallbackHeights: [CGFloat] = [12, 18, 8, 22, 14, 20, 10, 24, 16, 6, 19, 13, 21, 9, 17]

  var activeColor: UIColor = .systemBlue {
    didSet { if activeColor != oldValue { invalidateBarImages() } }
  }
  var inactiveColor: UIColor = .secondaryLabel {
    didSet { if inactiveColor != oldValue { invalidateBarImages() } }
  }
  var progress: Double = 0 {
    didSet { if progress != oldValue { updateProgressMask() } }
  }

  /// 暗柱（底层）与亮柱（被遮罩裁出左边 progress 部分）两个内容层。
  private let inactiveLayer = CALayer()
  private let activeLayer = CALayer()
  /// 亮柱的遮罩：宽度 = 点亮的柱数与间距（只改这个层的 frame，不重绘）。
  private let activeMask = CALayer()
  /// 已烘柱图的输入（尺寸/缩放/颜色）：变了才重画，否则 progress 变化零绘制。
  private var bakedSize: CGSize = .zero
  private var bakedScale: CGFloat = 0
  private var bakedActive: UIColor?
  private var bakedInactive: UIColor?
  private var bakedInactiveImage: CGImage?
  private var bakedActiveImage: CGImage?
  /// trait 登记令牌（registerForTraitChanges 的返回值需持有）。
  private var traitRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = false
    backgroundColor = .clear
    // 保持不吃触摸：拖动定位的手势挂在**整个语音条**上（见 TiebaAudioPillView），
    // 波形这一段一旦 interactive，铺满的 actionButton 就收不到点击/长按了。
    isUserInteractionEnabled = false
    for barLayer in [inactiveLayer, activeLayer] {
      barLayer.contentsGravity = .resize
      barLayer.masksToBounds = true
      layer.addSublayer(barLayer)
    }
    activeMask.backgroundColor = UIColor.white.cgColor
    activeLayer.mask = activeMask
    // 动态色（.systemBlue/.secondaryLabel）在 trait 变后要按新解析值重烘；尺寸没变也要重来。
    // iOS 17+ 用 registerForTraitChanges 取代已废弃的 traitCollectionDidChange。
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
      UITraitDisplayScale.self,
    ]) { (view: TiebaAudioWaveformBarView, _: UITraitCollection) in
      view.invalidateBakedImagesForTraitChange()
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func layoutSubviews() {
    super.layoutSubviews()
    rebuildBarImagesIfNeeded()
    updateProgressMask()
  }

  /// trait 变化：把"已烘颜色/位图"输入全部清空，下一趟布局按新 trait 重烘。
  private func invalidateBakedImagesForTraitChange() {
    bakedActiveImage = nil
    bakedInactiveImage = nil
    bakedActive = nil
    bakedInactive = nil
    bakedSize = .zero
    setNeedsLayout()
  }

  // MARK: - 烘柱图（只在尺寸/缩放/颜色变化时）

  private func invalidateBarImages() {
    bakedActiveImage = nil
    bakedInactiveImage = nil
    bakedActive = nil
    bakedInactive = nil
    bakedSize = .zero
    bakeBarImages()
  }

  private func rebuildBarImagesIfNeeded() {
    let scale = max(window?.screen.scale ?? traitCollection.displayScale, 1)
    let resolvedActive = activeColor.resolvedColor(with: traitCollection)
    let resolvedInactive = inactiveColor.resolvedColor(with: traitCollection)
    guard bakedSize != bounds.size || bakedScale != scale
      || bakedActiveImage == nil || bakedInactiveImage == nil
      || bakedActive != resolvedActive || bakedInactive != resolvedInactive else { return }
    bakedSize = bounds.size
    bakedScale = scale
    bakedActive = resolvedActive
    bakedInactive = resolvedInactive
    bakeBarImages()
  }

  private func bakeBarImages() {
    let size = bounds.size
    guard size.width > 0, size.height > 0 else { return }
    let scale = max(window?.screen.scale ?? traitCollection.displayScale, 1)
    let format = UIGraphicsImageRendererFormat()
    format.scale = scale
    format.opaque = false
    let inactive = makeBarImage(color: bakedInactive ?? inactiveColor.resolvedColor(with: traitCollection), size: size, format: format)
    let active = makeBarImage(color: bakedActive ?? activeColor.resolvedColor(with: traitCollection), size: size, format: format)
    bakedInactiveImage = inactive
    bakedActiveImage = active
    inactiveLayer.contents = inactive
    activeLayer.contents = active
    inactiveLayer.contentsScale = scale
    activeLayer.contentsScale = scale
    inactiveLayer.frame = bounds
    activeLayer.frame = bounds
    bakedScale = scale
    bakedSize = size
  }

  /// 用旧 `draw(_:)` 的同一套几何画一遍柱（颜色单色），结果作为 CGImage 内容。
  private func makeBarImage(color: UIColor, size: CGSize, format: UIGraphicsImageRendererFormat) -> CGImage? {
    let heights = Self.fallbackHeights
    let count = heights.count
    let gap: CGFloat = 2
    let barWidth = max((size.width - gap * CGFloat(count - 1)) / CGFloat(count), 1)
    let radius = barWidth / 2
    // 柱高按容器高度等比收拢（旧实现固定 24 基准，52pt 紧凑条里会上下裁切）。
    // 容器 >= 24 时比例 = 1，绘制结果与历史逐像素一致。
    let referenceHeight = max(heights.max() ?? 1, 1)
    let heightScale = min(1, size.height / referenceHeight)
    let renderer = UIGraphicsImageRenderer(size: size, format: format)
    let image = renderer.image { _ in
      color.setFill()
      for (index, height) in heights.enumerated() {
        let x = CGFloat(index) * (barWidth + gap)
        let scaledHeight = min(height * heightScale, size.height)
        let barHeight = max(scaledHeight, barWidth)
        let y = (size.height - barHeight) / 2
        // 圆头柱 = 一个矩形 + 上下各一个圆（移植自上游 :211-225）：比
        // UIBezierPath(roundedRect:) 便宜得多，像素结果一样（圆角半径 = 半宽）。
        UIBezierPath(rect: CGRect(x: x, y: y + radius, width: barWidth, height: barHeight - barWidth)).fill()
        for centerY in [y + radius, y + barHeight - radius] {
          UIBezierPath(ovalIn: CGRect(x: x, y: centerY - radius, width: barWidth, height: barWidth)).fill()
        }
      }
    }
    return image.cgImage
  }

  /// 进度 → 遮罩宽度。与旧 draw 的 `ceil(count * progress)` 同语义：整根柱亮/灭，
  /// 遮罩右缘落在两根柱之间的空隙里，不会出现半根柱。
  private func updateProgressMask() {
    let clamped = min(max(progress, 0), 1)
    let count = Self.fallbackHeights.count
    let shown = Int((Double(count) * clamped).rounded(.up))
    guard bounds.width > 0, bounds.height > 0 else { return }
    let gap: CGFloat = 2
    let barWidth = max((bounds.width - gap * CGFloat(count - 1)) / CGFloat(count), 1)
    let litWidth: CGFloat
    if shown <= 0 {
      litWidth = 0
    } else if shown >= count {
      litWidth = bounds.width
    } else {
      // 前 shown 根柱 + (shown-1) 个间隙；右缘停在 gap 中间。
      litWidth = CGFloat(shown) * barWidth + CGFloat(shown - 1) * gap + gap * 0.5
    }
    let maskFrame = CGRect(x: 0, y: 0, width: litWidth, height: bounds.height)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    activeMask.frame = maskFrame
    CATransaction.commit()
  }
}
