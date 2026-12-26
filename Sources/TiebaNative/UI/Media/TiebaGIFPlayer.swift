// TiebaGIFPlayer —— 基于 Nuke 14 AnimatedImagePlayer 的 GIF 播放适配层。
//
// 自研 GIF 解码 / 帧共享池 / 帧缓存 / 显示链路已退出：帧解码、时窗外推、共享
// 帧池与低电量/后台降载由 NukeUI 的 AnimatedImagePlayer + AnimatedImageFramePool 承担。
// 这里只保留贴吧业务层：
//   · 视图宿主（TiebaGIFImageView）、离屏停播与释放；
//   · 全局暂停原因（模态覆盖 / 内存告警 / Reduce Motion，见 TiebaGIFPauseGate）；
//   · 与 Nuke 图片管线一致的 GIF 目标尺寸降采样与首帧静态底。
//
// 全局帧预算：显式固定为 32MB（与原自研共享帧池同级），避免 Nuke 默认 128MB 抬高峰值内存。

import Nuke
import NukeUI
import UIKit

@MainActor
final class TiebaGIFPlayer {
  weak var imageView: UIImageView?

  private var source: AnimatedImageSource?
  private var options = AnimatedImagePlayer.Options()
  private var player: AnimatedImagePlayer?
  private var loadTask: Task<Void, Never>?
  private var generation: UInt64 = 0
  private var isFinished = false
  private var isStoppedByOwner = false
  private var didConfigureFramePool = false

  /// GIF 字节魔数（"GIF8"，与 TiebaNuke.sniffGIFMagic 同一口径）。
  static let gifMagic: [UInt8] = [0x47, 0x49, 0x46, 0x38]
  /// 与旧共享帧池同量级的全局帧预算。
  private static let framePoolCostLimit = 32 * 1024 * 1024

  // MARK: - 存活登记

  struct WeakBox {
    weak var player: TiebaGIFPlayer?
  }

  /// 存活播放器（弱引用登记），用于全局暂停原因变化与离屏轮询。
  static var livePlayers: [WeakBox] = []

  static func pruneDeadLivePlayers() {
    livePlayers.removeAll { $0.player == nil }
  }

  init() {
    Self.pruneDeadLivePlayers()
    Self.livePlayers.append(WeakBox(player: self))
    configureFramePoolIfNeeded()
    Self.ensureVisibilityMonitor()
  }

  private func configureFramePoolIfNeeded() {
    guard !didConfigureFramePool else { return }
    didConfigureFramePool = true
    AnimatedImageFramePool.shared.costLimit = Self.framePoolCostLimit
  }

  isolated deinit {
    loadTask?.cancel()
    player?.onFrame = nil
    player?.pause()
  }

  // MARK: - 播放入口

  /// 开始播放（或换一张图重新开始）。
  ///
  /// - Parameters:
  ///   - frameBufferSize: 保留旧 API 调用口径；Nuke 共享帧池会按全局预算与视图尺寸自动收敛
  ///     每播放器的帧窗口，这里只用于估算单播放器上限。
  ///   - firstFrame: 调用方已经贴好的首帧（当前屏幕上已有静态底，不覆盖）。
  ///   - identity: 稳定身份（Nuke 帧池以 AnimatedImageSource 身份共享同帧表，保留参数兼容调用方）。
  /// - Returns: 数据是不是 GIF（字节魔数 "GIF8"）。false 时调用方需恢复旁路抑制开关。
  @discardableResult
  func play(
    data: Data,
    into imageView: UIImageView,
    targetSize: CGSize,
    contentMode: UIView.ContentMode,
    frameBufferSize: Int = 8,
    firstFrame: UIImage? = nil,
    identity: String? = nil
  ) -> Bool {
    self.recycle()
    guard data.starts(with: Self.gifMagic) else { return false }

    self.imageView = imageView
    if let firstFrame, imageView.image == nil {
      imageView.image = firstFrame
    }

    let generation = self.generation
    let modeRaw = contentMode.rawValue
    let bufferFrames = max(1, frameBufferSize)
    loadTask = Task.detached(priority: .userInitiated) { [weak self] in
      let source = AnimatedImageSource(data: data)
      guard let source else { return }
      let maxPixel = Self.maxPixelSize(
        sourceSize: source.size,
        targetSize: targetSize,
        contentModeRaw: modeRaw
      )
      await MainActor.run { [weak self] in
        guard let self, self.generation == generation else { return }
        self.install(source: source, maxPixelSize: maxPixel, frameBufferSize: bufferFrames)
      }
    }
    return true
  }

  /// 目标像素尺寸（只降不升）：保持旧自研 GIF 帧的 fit / fill 取整口径。
  nonisolated private static func maxPixelSize(
    sourceSize: CGSize,
    targetSize: CGSize,
    contentModeRaw: Int
  ) -> CGFloat? {
    guard targetSize.width > 1, targetSize.height > 1,
      sourceSize.width > 1, sourceSize.height > 1
    else { return nil }
    let aspectRatio = sourceSize.width / sourceSize.height
    let fitted: CGSize
    switch UIView.ContentMode(rawValue: contentModeRaw) ?? .scaleAspectFit {
    case .scaleToFill:
      fitted = targetSize
    case .scaleAspectFill:
      let aspectWidth = (aspectRatio * targetSize.height).rounded()
      let aspectHeight = (targetSize.width / aspectRatio).rounded()
      fitted = aspectWidth > targetSize.width
        ? CGSize(width: aspectWidth, height: targetSize.height)
        : CGSize(width: targetSize.width, height: aspectHeight)
    default:
      let aspectWidth = (aspectRatio * targetSize.height).rounded()
      let aspectHeight = (targetSize.width / aspectRatio).rounded()
      fitted = aspectWidth > targetSize.width
        ? CGSize(width: targetSize.width, height: aspectHeight)
        : CGSize(width: aspectWidth, height: targetSize.height)
    }
    guard fitted.width >= 1, fitted.height >= 1 else { return nil }
    return max(fitted.width, fitted.height)
  }

  private func install(source: AnimatedImageSource, maxPixelSize: CGFloat?, frameBufferSize: Int) {
    self.source = source
    var options = AnimatedImagePlayer.Options()
    options.loopCount = .image
    options.maxPixelSize = maxPixelSize
    options.scale = 1
    options.isPowerThrottlingEnabled = true
    options.isSynchronizationEnabled = true
    let longestSide = max(source.size.width, source.size.height)
    if let maxPixelSize, longestSide > 0, source.bytesPerFrame > 0 {
      let ratio = min(1, maxPixelSize / longestSide)
      let perFrame = Double(source.bytesPerFrame) * Double(ratio * ratio)
      if perFrame.isFinite, perFrame > 0 {
        let limit = min(
          Double(Self.framePoolCostLimit),
          min(perFrame * Double(frameBufferSize), Double(Int32.max))
        )
        options.maxBufferSize = Int(limit)
      }
    }
    self.options = options
    isFinished = false
    isStoppedByOwner = false
    installPlayer(source: source, options: options)
    applyPauseState()
    Self.ensureVisibilityMonitor()
  }

  private func installPlayer(source: AnimatedImageSource, options: AnimatedImagePlayer.Options) {
    let player = AnimatedImagePlayer(animation: source, options: options)
    let generation = self.generation
    player.onFrame = { [weak self, weak imageView] image in
      guard let self, self.generation == generation, self.isStoppedByOwner == false,
        let imageView
      else { return }
      imageView.image = image
    }
    player.onFinish = { [weak self] in
      guard let self, self.generation == generation else { return }
      self.isFinished = true
    }
    self.player = player
  }

  // MARK: - 播放控制

  /// 停止播放但保留当前帧（对齐 Gifu 的 stopAnimatingGIF / 旧实现 stop()）。
  func stop() {
    isStoppedByOwner = true
    player?.pause()
  }

  /// 停止并释放播放器（Nuke 帧池会在无引用后回收帧与解码器）；不主动清 imageView.image，
  /// 调用方按原语义在复用/换图时清图。
  func recycle() {
    generation &+= 1
    loadTask?.cancel()
    loadTask = nil
    player?.onFrame = nil
    player?.onFinish = nil
    player?.pause()
    player = nil
    source = nil
    imageView = nil
    options = AnimatedImagePlayer.Options()
    isFinished = false
    isStoppedByOwner = false
  }

  /// 全局暂停原因变化（模态 / 内存告警 / Reduce Motion）。
  static func pauseReasonsDidChange() {
    pruneDeadLivePlayers()
    for box in livePlayers {
      box.player?.applyPauseState()
    }
  }

  private func applyPauseState() {
    guard !isStoppedByOwner, !isFinished, source != nil else {
      player?.pause()
      return
    }
    guard isOnScreen else {
      releasePlayerOffscreen()
      return
    }
    if TiebaGIFPauseGate.shared.isPaused {
      player?.pause()
    } else {
      if player == nil, let source {
        installPlayer(source: source, options: options)
      }
      player?.play()
    }
  }

  var isOnScreen: Bool {
    imageView?.tiebaIsVisibleInWindow == true
  }

  private func releasePlayerOffscreen() {
    guard player != nil else { return }
    player?.onFrame = nil
    player?.onFinish = nil
    player?.pause()
    player = nil
    AnimatedImageFramePool.shared.removeIdleAnimations()
  }

  private func refreshVisibility() {
    guard source != nil else { return }
    if isOnScreen {
      if TiebaGIFPauseGate.shared.isPaused || isStoppedByOwner || isFinished {
        player?.pause()
      } else {
        if player == nil {
          installPlayer(source: source!, options: options)
        }
        player?.play()
      }
    } else {
      releasePlayerOffscreen()
    }
  }

  // MARK: - 离屏 / 内存压力

  private static var visibilityMonitorTask: Task<Void, Never>?

  /// 共享 250ms 可见性轮询：只负责离屏停播/释放帧与回屏续播，不做逐帧解码。
  private static func ensureVisibilityMonitor() {
    pruneDeadLivePlayers()
    guard !livePlayers.isEmpty else { return }
    guard visibilityMonitorTask == nil else { return }
    visibilityMonitorTask = Task { @MainActor in
      while !Task.isCancelled {
        pruneDeadLivePlayers()
        guard !livePlayers.isEmpty else { break }
        for box in livePlayers {
          box.player?.refreshVisibility()
        }
        try? await Task.sleep(nanoseconds: 250_000_000)
      }
      visibilityMonitorTask = nil
      if !livePlayers.isEmpty, !Task.isCancelled {
        ensureVisibilityMonitor()
      }
    }
  }

  /// 内存告警：帧池统一收缩到最低窗口并丢掉空闲动画；离屏播放器直接释放播放器引用。
  static func purgeFrameCachesForMemoryWarning() {
    AnimatedImageFramePool.shared.reduceMemoryUsage()
    AnimatedImageFramePool.shared.removeIdleAnimations()
    pruneDeadLivePlayers()
    for box in livePlayers {
      guard let player = box.player else { continue }
      if player.isOnScreen {
        player.player?.pause()
      } else {
        player.releasePlayerOffscreen()
      }
    }
  }
}
