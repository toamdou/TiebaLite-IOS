// TiebaGIFPlayer —— 基于 Nuke 14 AnimatedImagePlayer 的 GIF 播放适配层。
//
// 自研 GIF 解码 / 帧共享池 / 帧缓存 / 显示链路已退出：帧解码、时窗外推、共享
// 帧池与低电量/后台降载由 NukeUI 的 AnimatedImagePlayer + AnimatedImageFramePool 承担。
// 这里只保留贴吧业务层：
//   · 视图宿主（TiebaGIFImageView）、真实可见比例调度与事件驱动刷新；
//   · 全局暂停原因（模态覆盖 / 内存告警 / Reduce Motion / 后台 / 过热，见 TiebaGIFPauseGate）；
//   · 共享 AnimatedImageSource（TiebaAnimatedImageSourceStore）让 Nuke 帧池跨播放器复用；
//   · 与 Nuke 图片管线一致的 GIF 目标尺寸降采样与首帧静态底。
//
// 全局帧预算由设备档位和实时热状态决定。

import Nuke
import NukeUI
import UIKit

@MainActor
final class TiebaGIFPlayer {
  weak var imageView: UIImageView?

  private var firstFrameStart: TimeInterval?
  private var source: AnimatedImageSource?
  private var options = AnimatedImagePlayer.Options()
  private var player: AnimatedImagePlayer?
  private var loadTask: Task<Void, Never>?
  private var generation: UInt64 = 0
  private var isFinished = false
  private var isStoppedByOwner = false
  private var isActiveInVisibilityCenter = false
  /// 上一次可见性策略结算结果（滞回状态）：0/0.01/0.2/0.5 见 TiebaMediaVisibilityPolicy。
  private var visibilityAction: TiebaMediaVisibilityPolicy.Action = .release

  /// GIF 字节魔数（"GIF8"，与 TiebaNuke.sniffGIFMagic 同一口径）。
  static let gifMagic: [UInt8] = [0x47, 0x49, 0x46, 0x38]
  /// 与旧共享帧池同量级的全局帧预算。
  private static var framePoolCostLimit: Int { TiebaPerformanceCenter.currentSnapshot().budget.gifFrameBytes }

  /// 是否已持有动画源（只有持有源时才注册到可见性中心；无源实例零轮询/零登记）。
  var hasActiveSource: Bool { source != nil }

  // MARK: - 存活登记（仅持有动画源的播放器）

  struct WeakBox {
    weak var player: TiebaGIFPlayer?
  }

  /// 已持有动画源的播放器（弱引用登记），用于全局暂停原因变化与内存告警回收。
  static var livePlayers: [WeakBox] = []

  static func pruneDeadLivePlayers() {
    livePlayers.removeAll { $0.player == nil }
  }

  private static func registerLivePlayer(_ player: TiebaGIFPlayer) {
    pruneDeadLivePlayers()
    if !livePlayers.contains(where: { $0.player === player }) {
      livePlayers.append(WeakBox(player: player))
    }
  }

  private static func unregisterLivePlayer(_ player: TiebaGIFPlayer) {
    livePlayers.removeAll { $0.player == nil || $0.player === player }
  }

  static func updateFrameBudget() {
    AnimatedImageFramePool.shared.costLimit = Self.framePoolCostLimit
  }

  isolated deinit {
    loadTask?.cancel()
    player?.onFrame = nil
    player?.onFinish = nil
    player?.pause()
  }

  // MARK: - 播放入口

  /// 开始播放（或换一张图重新开始）。
  ///
  /// - Parameters:
  ///   - frameBufferSize: 保留旧 API 调用口径；Nuke 共享帧池会按全局预算与视图尺寸自动收敛
  ///     每播放器的帧窗口，这里只用于估算单播放器上限。
  ///   - firstFrame: 调用方已经贴好的首帧（当前屏幕上已有静态底，不覆盖）。
  ///   - identity: 稳定资源身份（与内容指纹一起作为共享 AnimatedImageSource 的键，
  ///     Nuke 帧池以 source 对象身份共享同帧表；缺省时按内容指纹共享）。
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

    firstFrameStart = ProcessInfo.processInfo.systemUptime
    self.imageView = imageView
    if let firstFrame, imageView.image == nil {
      imageView.image = firstFrame
    }

    let generation = self.generation
    let modeRaw = contentMode.rawValue
    let bufferFrames = max(1, frameBufferSize)
    let resourceIdentity = identity
    loadTask = Task.detached(priority: .userInitiated) { [weak self] in
      // 哈希 + ImageIO 元数据解析都在 TiebaAnimatedImageSourceStore（非主 actor）完成；
      // 同身份同内容的并发播放器合并到同一个在途解析任务，并拿到同一个 source 实例。
      let source = await TiebaAnimatedImageSourceStore.shared.source(
        for: data,
        identity: resourceIdentity
      )
      guard !Task.isCancelled, let source else { return }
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
    Self.updateFrameBudget()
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
    // play 开始时已由 recycle 复位，保留异步解析期间收到的 stop。
    visibilityAction = .release
    Self.registerLivePlayer(self)
    isActiveInVisibilityCenter = true
    TiebaGIFVisibilityCenter.shared.activate(self)
    refreshVisibility()
  }

  private func installPlayer(source: AnimatedImageSource, options: AnimatedImagePlayer.Options) {
    let player = AnimatedImagePlayer(animation: source, options: options)
    let generation = self.generation
    player.onFrame = { [weak self, weak imageView, weak player] image in
      guard let self, self.generation == generation, self.isStoppedByOwner == false,
        let player, self.player === player, self.visibilityAction == .play,
        !self.playbackBlocked, let imageView, imageView.window != nil
      else { return }
      imageView.image = image
      if let start = self.firstFrameStart {
        self.firstFrameStart = nil
        TiebaPerformanceMetrics.shared.record("gif.firstFrame",
          duration: ProcessInfo.processInfo.systemUptime - start,
          dimensions: ["poolBytes": String(AnimatedImageFramePool.shared.totalCost)])
      }
    }
    player.onFinish = { [weak self, weak player] in
      guard let self, self.generation == generation, let player, self.player === player else { return }
      self.isFinished = true
      self.onViewerFinished?()
    }
    self.player = player
  }

  // MARK: - 播放控制

  private var viewerPlayback: Bool?
  private var manualPlayback = false
  var onViewerFinished: (() -> Void)?

  func setViewerPlayback(_ enabled: Bool, manual: Bool) {
    if enabled, manual, isFinished {
      releasePlayerOffscreen()
      isFinished = false
    }
    viewerPlayback = enabled
    manualPlayback = manual
    refreshVisibility()
  }

  private var playbackBlocked: Bool {
    guard let viewerPlayback else { return TiebaGIFPauseGate.shared.isPaused }
    return !viewerPlayback || TiebaGIFPauseGate.shared.pausesViewer(manualPlayback: manualPlayback)
  }

  /// 停止播放但保留当前帧（对齐 Gifu 的 stopAnimatingGIF / 旧实现 stop()）。
  func stop() {
    isStoppedByOwner = true
    player?.pause()
  }

  /// 停止并释放播放器（Nuke 帧池会在无引用后回收帧与解码器）；不主动清 imageView.image，
  /// 调用方按原语义在复用/换图时清图。
  func recycle() {
    viewerPlayback = nil
    manualPlayback = false
    if isActiveInVisibilityCenter {
      TiebaGIFVisibilityCenter.shared.deactivate(self)
      isActiveInVisibilityCenter = false
    }
    Self.unregisterLivePlayer(self)
    generation &+= 1
    loadTask?.cancel()
    loadTask = nil
    let hadPlayer = player != nil
    player?.onFrame = nil
    player?.onFinish = nil
    player?.pause()
    player = nil
    source = nil
    imageView = nil
    options = AnimatedImagePlayer.Options()
    isFinished = false
    isStoppedByOwner = false
    visibilityAction = .release
    // 共享 source 缓存会继续持有 AnimatedImageSource（帧池 store 的 source 是 weak），
    // 因此这里显式清掉已无播放器的空闲动画帧，避免 recycle 后帧缓存滞留到下一次压力回收。
    if hadPlayer {
      AnimatedImageFramePool.shared.removeIdleAnimations()
    }
  }

  /// 全局暂停原因变化（模态 / 内存告警 / Reduce Motion / 前后台 / 过热）。
  /// 通过可见性中心合并到主队列下一拍统一刷新（同一 runloop 内多次原因变化只刷新一次）。
  static func pauseReasonsDidChange() {
    pruneDeadLivePlayers()
    guard !livePlayers.isEmpty else { return }
    TiebaGIFVisibilityCenter.shared.refreshAll()
  }

  /// 事件驱动可见性结算（由 TiebaGIFVisibilityCenter 合并调度，或视图事件触发）。
  func refreshVisibility() {
    guard let source else { return }
    let fraction = imageView?.tiebaVisibleFractionInWindow ?? 0
    // 查看器缩放时整图可见比例可能很低，当前页由会话指定。
    let action = TiebaMediaVisibilityPolicy.action(
      for: viewerPlayback == true && fraction > 0 ? 1 : fraction,
      previous: visibilityAction
    )
    visibilityAction = action
    switch action {
    case .release, .staticOnly:
      // 0% 以及 <20%：停播并释放播放器/帧窗口，静态图仍留在 imageView 上（不清 image）。
      releasePlayerOffscreen()
    case .prepare:
      // 20%～50%：源已就绪，保持暂停；不新建 AnimatedImagePlayer（其初始化会请求首批帧解码）。
      player?.pause()
    case .play:
      guard !isStoppedByOwner, !isFinished else {
        player?.pause()
        return
      }
      guard !playbackBlocked,
        viewerPlayback != nil || !TiebaGIFVisibilityCenter.shared.isFastScrolling(imageView)
      else {
        player?.pause()
        return
      }
      if player == nil {
        installPlayer(source: source, options: options)
      }
      player?.play()
    }
  }

  /// 兼容旧调用名：暂停原因变化/安装完成后的统一结算入口。
  private func applyPauseState() {
    refreshVisibility()
  }

  var isOnScreen: Bool {
    (imageView?.tiebaVisibleFractionInWindow ?? 0) > 0
  }

  private func releasePlayerOffscreen() {
    guard player != nil else { return }
    player?.onFrame = nil
    player?.onFinish = nil
    player?.pause()
    player = nil
    AnimatedImageFramePool.shared.removeIdleAnimations()
  }

  // MARK: - 内存压力

  /// 内存告警：帧池统一收缩到最低窗口并丢掉空闲动画；共享动画源缓存清空；
  /// 离屏播放器直接释放播放器引用。
  static func purgeFrameCachesForMemoryWarning() {
    AnimatedImageFramePool.shared.reduceMemoryUsage()
    AnimatedImageFramePool.shared.removeIdleAnimations()
    TiebaAnimatedImageSourceStore.clearSharedCache()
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

// MARK: - 事件驱动可见性中心（替代原 250ms 全局轮询）

/// 只登记「当前持有动画源」的播放器；没有任何活跃源时完全空转（无定时器、无主队列任务）。
/// 所有刷新请求合并为主队列下一拍的一次刷新（同一 runloop 内多次事件只结算一次）。
@MainActor
final class TiebaGIFVisibilityCenter {
  static let shared = TiebaGIFVisibilityCenter()

  private struct WeakBox {
    weak var player: TiebaGIFPlayer?
  }

  private var activePlayers: [WeakBox] = []
  private var refreshScheduled = false
  private let fastViewports = NSHashTable<UIScrollView>.weakObjects()
  private let dirtyViewports = NSHashTable<UIScrollView>.weakObjects()
  private var needsFullRefresh = false

  func isFastScrolling(_ view: UIView?) -> Bool {
    guard let view else { return false }
    return fastViewports.allObjects.contains { view.isDescendant(of: $0) }
  }

  private init() {
    installObservers()
  }

  func activate(_ player: TiebaGIFPlayer) {
    pruneActivePlayers()
    guard !activePlayers.contains(where: { $0.player === player }) else { return }
    activePlayers.append(WeakBox(player: player))
  }

  func deactivate(_ player: TiebaGIFPlayer) {
    activePlayers.removeAll { $0.player == nil || $0.player === player }
  }

  /// 显式全量刷新（暂停闸门变化 / 前后台 / 内存告警 / 热状态 / 调用方事件）。
  func refreshAll() {
    scheduleRefreshIfNeeded()
  }

  /// 视口/布局变化（列表 willDisplay/didEndDisplaying、scrollViewDidScroll、图片横滑等）。
  func noteViewportChanged() {
    scheduleRefreshIfNeeded()
  }

  func noteScrollActivity(in viewport: UIScrollView, isFast: Bool) {
    if isFast { fastViewports.add(viewport) } else { fastViewports.remove(viewport) }
    guard !activePlayers.isEmpty else { return }
    dirtyViewports.add(viewport)
    scheduleRefreshIfNeeded(full: false)
  }

  // 兼容没有传入列表实例的滚动入口，只使用各自祖先的速度。
  func updateMovingViewports() {
    guard !activePlayers.isEmpty else { return }
    var visited = Set<ObjectIdentifier>()
    for box in activePlayers {
      var node = box.player?.imageView?.superview
      while let view = node {
        node = view.superview
        guard let scroll = view as? UIScrollView, visited.insert(ObjectIdentifier(scroll)).inserted,
              scroll.isDragging || scroll.isDecelerating || fastViewports.contains(scroll) else { continue }
        let velocity = scroll.panGestureRecognizer.velocity(in: scroll)
        let fast = scroll.isDragging ? max(abs(velocity.x), abs(velocity.y)) >= TiebaDecorationAnimationGate.flingVelocityThreshold
          : scroll.isDecelerating && fastViewports.contains(scroll)
        noteScrollActivity(in: scroll, isFast: fast)
      }
    }
  }

  private func scheduleRefreshIfNeeded(full: Bool = true) {
    pruneActivePlayers()
    guard !activePlayers.isEmpty else { return }
    needsFullRefresh = needsFullRefresh || full
    guard !refreshScheduled else { return }
    refreshScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.refreshScheduled = false
      self.performRefresh()
    }
  }

  private func performRefresh() {
    let full = needsFullRefresh
    let viewports = dirtyViewports.allObjects
    needsFullRefresh = false
    dirtyViewports.removeAllObjects()
    pruneActivePlayers()
    guard !activePlayers.isEmpty else { return }
    for box in activePlayers {
      guard let player = box.player, full || viewports.contains(where: {
        player.imageView?.isDescendant(of: $0) == true
      }) else { continue }
      player.refreshVisibility()
    }
    pruneActivePlayers()
  }

  private func pruneActivePlayers() {
    activePlayers.removeAll { box in
      guard let player = box.player, player.hasActiveSource else { return true }
      return false
    }
  }

  private func installObservers() {
    let center = NotificationCenter.default
    center.addObserver(forName: .tiebaScrollDidSettle, object: nil, queue: .main) { [weak self] note in
      guard let viewport = note.object as? UIScrollView else { return }
      MainActor.assumeIsolated { self?.noteScrollActivity(in: viewport, isFast: false) }
    }
    let names: [Notification.Name] = [
      UIApplication.didBecomeActiveNotification,
      UIApplication.didEnterBackgroundNotification,
      UIApplication.willEnterForegroundNotification,
      UIApplication.didReceiveMemoryWarningNotification,
      ProcessInfo.thermalStateDidChangeNotification,
      Notification.Name.NSProcessInfoPowerStateDidChange,
      UIAccessibility.reduceMotionStatusDidChangeNotification,
    ]
    for name in names {
      let _ = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor in
          self?.refreshAll()
        }
      }
    }
  }
}
