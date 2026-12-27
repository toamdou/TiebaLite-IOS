// 从 TiebaPostRowInline.swift 拆出（按类型分文件，纯搬运、整类型逐字搬走）。

import AVFoundation
import AVKit
import NukeExtensions
import UIKit

extension Notification.Name {
  /// 列表滚动/惯性减速停稳事件（替代 0.1s/0.2s 轮询，驱动视频自动播放）。
  static let tiebaScrollDidSettle = Notification.Name("TiebaScrollDidSettle")
}

// MARK: - 视频块（poster → 点击后内嵌 AVPlayerViewController，系统控制条）

final class TiebaInlineVideoView: UIView, UIGestureRecognizerDelegate {
  private let posterView = UIImageView()
  /// 封面播放钮：统一 56pt 中性实色面 + 24pt 白 glyph（单一 Token，视觉中心）。
  private let playButtonBackground = UIView()
  private let playIcon = UIImageView()
  /// 首帧未就绪时的缓冲反馈（上游 MediaPlayer 的 buffering 指示）。
  /// 只覆盖"海报还盖着播放器"这一段：首帧出来后由 AVKit 自己的控制条负责卡顿反馈。
  /// 轻量深色小片垫底，亮色海报上仍可读（不整页遮罩）。
  private let loadingChip = UIView()
  private let waitSpinner = UIActivityIndicatorView(style: .medium)
  /// 终态加载失败：视频中央轻量提示片 + 重试（不整屏遮罩，封面/上下内容仍在）。
  private let failureChip = UIView()
  private let failureLabel = UILabel()
  private let retryButton = UIButton(type: .system)
  private let progressView = TiebaInlineVideoProgressView()
  private let badgeView = UIView()
  private let badgeLabel = UILabel()

  private var video: TiebaThreadVideo?
  private var player: AVPlayer?
  private var playerController: AVPlayerViewController?
  // nonisolated(unsafe)：deinit 是 nonisolated，Swift 6 禁止它读非 Sendable 状态；该值只在主线程读写。
  private nonisolated(unsafe) var endObserver: NSObjectProtocol?
  /// 首帧就绪观察：AVPlayerItem.status 只负责失败，首帧显示以 AVPlayerViewController.isReadyForDisplay 为准。
  private var statusObservation: NSKeyValueObservation?
  private var readyObservation: NSKeyValueObservation?
  /// 首帧延迟提示（>300ms 才亮转圈）与当前播放代次：旧任务/旧 KVO 回调不得落到新视频上。
  private var loadingHintWork: DispatchWorkItem?
  private var playbackGeneration: UInt64 = 0
  /// 播放进度观察（细进度条）：teardown 时先摘观察者再释放 player。
  private var progressObserver: Any?
  private var autoplay = false
  private(set) var isPlaying = false
  private var userStarted = false
  private var isVisible = true
  private var mediaKey = ""
  private var mediaToken: TiebaThreadMediaCoordinator.Token?
  /// 事件驱动自动播放等待态（布局就绪 / 滚动停稳），不再使用定时轮询。
  private var waitingForLayout = false
  private var waitingForScrollSettle = false
  /// 音频会话登记 id（按实例唯一，避免同 URL 多视图互相覆盖）。
  private let audioSessionId = "video:\(UUID().uuidString)"

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = true
    layer.cornerCurve = .continuous
    posterView.contentMode = .scaleAspectFill
    posterView.clipsToBounds = true
    addSubview(posterView)

    playButtonBackground.backgroundColor = TiebaMediaVisual.controlSurface
    playButtonBackground.layer.cornerRadius = TiebaMediaVisual.mediaSurfaceRadius
    playButtonBackground.layer.cornerCurve = .continuous
    playButtonBackground.clipsToBounds = true
    playButtonBackground.isUserInteractionEnabled = false
    addSubview(playButtonBackground)
    playIcon.image = TiebaMediaVisual.symbolImage(
      TiebaMediaVisual.playbackSymbol(playing: false),
      pointSize: TiebaMediaVisual.videoPlayGlyphPointSize,
      weight: .semibold
    )
    playIcon.tintColor = TiebaMediaVisual.glyph
    playIcon.contentMode = .scaleAspectFit
    playIcon.isUserInteractionEnabled = false
    playIcon.isAccessibilityElement = false
    playButtonBackground.addSubview(playIcon)

    loadingChip.backgroundColor = TiebaMediaVisual.stateChipSurface
    loadingChip.layer.cornerRadius = TiebaMediaVisual.mediaSurfaceRadius
    loadingChip.layer.cornerCurve = .continuous
    loadingChip.clipsToBounds = true
    loadingChip.isUserInteractionEnabled = false
    loadingChip.isHidden = true
    addSubview(loadingChip)
    waitSpinner.color = TiebaMediaVisual.glyph
    waitSpinner.hidesWhenStopped = true
    loadingChip.addSubview(waitSpinner)

    badgeView.backgroundColor = TiebaMediaVisual.stateChipSurface
    badgeView.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    badgeView.layer.cornerCurve = .continuous
    addSubview(badgeView)
    badgeLabel.text = "视频"
    badgeLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.caption, weight: .semibold
    )
    badgeLabel.textColor = TiebaMediaVisual.glyph
    badgeView.addSubview(badgeLabel)

    // 失败态：轻量深色提示片 + 重试（44pt 命中）；失败片不抢整块画面。
    failureLabel.text = "视频加载失败"
    failureLabel.textColor = TiebaMediaVisual.glyph
    failureLabel.font = TiebaMediaVisual.cappedUIFont(
      size: TiebaDesignSystem.Typography.footnote,
      weight: .medium,
      textStyle: .footnote,
      maximumPointSize: 18
    )
    failureLabel.adjustsFontForContentSizeCategory = true
    failureLabel.numberOfLines = 0
    failureLabel.lineBreakMode = .byWordWrapping
    failureLabel.isAccessibilityElement = true
    failureLabel.accessibilityTraits = .staticText
    var retryConfig = UIButton.Configuration.filled()
    retryConfig.title = "重试"
    retryConfig.baseForegroundColor = TiebaMediaVisual.glyph
    retryConfig.baseBackgroundColor = TiebaMediaVisual.controlSurface
    retryConfig.cornerStyle = .fixed
    retryConfig.background.cornerRadius = TiebaMediaVisual.controlRadius
    retryConfig.titleLineBreakMode = .byWordWrapping
    retryConfig.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.s,
      leading: TiebaDesignSystem.Space.ms,
      bottom: TiebaDesignSystem.Space.s,
      trailing: TiebaDesignSystem.Space.ms
    )
    let retryFont = TiebaMediaVisual.cappedUIFont(
      size: TiebaDesignSystem.Typography.action,
      weight: .semibold,
      textStyle: .footnote,
      maximumPointSize: 18
    )
    retryConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
      incoming in
      var outgoing = incoming
      outgoing.font = retryFont
      return outgoing
    }
    retryButton.configuration = retryConfig
    retryButton.accessibilityLabel = "重试播放视频"
    retryButton.accessibilityHint = "重新加载并播放视频"
    retryButton.addTarget(self, action: #selector(handleRetry), for: .touchUpInside)
    failureChip.backgroundColor = TiebaMediaVisual.overlaySurfaceStrong
    failureChip.layer.cornerRadius = TiebaMediaVisual.mediaSurfaceRadius
    failureChip.layer.cornerCurve = .continuous
    failureChip.clipsToBounds = true
    failureChip.isHidden = true
    failureChip.isAccessibilityElement = false
    addSubview(failureChip)
    failureChip.addSubview(failureLabel)
    failureChip.addSubview(retryButton)

    addSubview(progressView)
    progressView.isHidden = true

    let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
    tap.delegate = self
    addGestureRecognizer(tap)
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityLabel = "视频"
    accessibilityHint = "双击播放"
    TiebaAudioSession.register(
      id: audioSessionId,
      isPlaying: { [weak self] in
        guard let self else { return false }
        return self.isPlaying && self.player?.isMuted == false
      },
      pause: { [weak self] in self?.pause() },
      resume: { [weak self] in self?.resumeIfNeeded() }
    )
    let center = NotificationCenter.default
    center.addObserver(
      self,
      selector: #selector(handleAppDidEnterBackground),
      name: UIApplication.didEnterBackgroundNotification,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(handleAppWillEnterForeground),
      name: UIApplication.didBecomeActiveNotification,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(handleScrollDidSettle(_:)),
      name: .tiebaScrollDidSettle,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(handleThermalStateChange),
      name: TiebaPerformanceCenter.stateDidChange,
      object: nil
    )
    center.addObserver(self, selector: #selector(handleThermalStateChange),
      name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    center.addObserver(self, selector: #selector(handleThermalStateChange),
      name: UIAccessibility.videoAutoplayStatusDidChangeNotification, object: nil)
    center.addObserver(self, selector: #selector(handleThermalStateChange),
      name: .NSProcessInfoPowerStateDidChange, object: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  isolated deinit {
    cancelPendingAutoplay()
    if let mediaToken {
      TiebaThreadMediaCoordinator.shared.unregister(token: mediaToken)
    }
    teardownPlayer()
    TiebaAudioSession.unregister(id: audioSessionId)
    TiebaAudioSession.deactivateIfIdle()
  }

  override func accessibilityActivate() -> Bool {
    guard !isPlaying else { return false }
    handleTap()
    return true
  }

  /// 失败片的重试按钮自己处理触摸，父级「点视频重试」手势不再重复响应（避免双触觉/双触发）。
  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldReceive touch: UITouch
  ) -> Bool {
    guard let touched = touch.view else { return true }
    return touched !== retryButton && !touched.isDescendant(of: retryButton)
  }

  func configure(video: TiebaThreadVideo, preferences: TiebaPostPreferences) {
    let nextKey = "v:\(video.src)"
    // 点赞等原地重发布会用同一模型重配：同一条视频（无论是否正在播放）且自动播放
    // 偏好未变时保持现状，不重贴海报/重注册协调器/重排自动播放。
    if mediaKey == nextKey {
      let nextAutoplay = preferences.videoAutoplay
      self.video = video
      if autoplay == nextAutoplay {
        return
      }
      autoplay = nextAutoplay
      if !autoplay {
        cancelPendingAutoplay()
        if !userStarted { pause() }
      } else {
        scheduleAutoplayIfNeeded()
      }
      return
    }
    // 换成另一条视频：旧播放器/观察者/句柄全部收掉（原实现只换 key，旧播放器还在）。
    cancelPendingAutoplay()
    if let mediaToken {
      TiebaThreadMediaCoordinator.shared.unregister(token: mediaToken)
      self.mediaToken = nil
    }
    teardownPlayer()
    isPlaying = false
    userStarted = false
    TiebaAudioSession.deactivateIfIdle()
    self.video = video
    self.autoplay = preferences.videoAutoplay
    mediaKey = nextKey
    showCover()
    let edge = max(bounds.width, 320) * max(traitCollection.displayScale, 1)
    loadImage(
      with: TiebaPhotoItem.normalizedURL(video.poster).map {
        TiebaNuke.listRequest(url: $0, maxPixel: edge, mode: .fill)
      },
      options: TiebaNuke.options(processor: nil),
      into: posterView
    )
    mediaToken = TiebaThreadMediaCoordinator.shared.register(
      key: mediaKey,
      owner: self,
      pause: { [weak self] in self?.pause() },
      resume: { [weak self] in self?.resumeIfNeeded() },
      isPlaying: { [weak self] in self?.isPlaying ?? false },
      modalResume: { [weak self] in self?.resumeFromModalIfNeeded() }
    )
    setNeedsLayout()
    // 预取/复用的行可能已在屏外（可视集已上报）：屏外不起播，否则播放器常驻。
    // 自动播放还要等「滑动停稳」再建 AVPlayerViewController（见 scheduleAutoplayIfNeeded）。
    scheduleAutoplayIfNeeded()
  }

  func applyPalette(_ palette: TiebaFeedRowPalette) {
    // 媒体内容统一 10pt 圆角（Radius.media，与信息流媒体格同值）。
    layer.cornerRadius = TiebaMediaVisual.mediaSurfaceRadius
    backgroundColor = palette.placeholder
  }

  private func scheduleAutoplayIfNeeded() {
    cancelPendingAutoplay()
    guard autoplay, UIAccessibility.isVideoAutoplayEnabled, !userStarted, player == nil,
          !TiebaReduceMotion.isEnabled,
          !ProcessInfo.processInfo.isLowPowerModeEnabled,
          TiebaNuke.allowsOpportunisticNetworkWork,
          TiebaPerformanceCenter.currentSnapshot().actions.videoAutoplay < .restricted,
          UIApplication.shared.applicationState == .active,
          TiebaThreadMediaCoordinator.shared.isVisible(key: mediaKey) else { return }
    // 行还没上屏（预取期 bounds 为零/无 window）：等 layoutSubviews / didMoveToWindow 事件。
    guard bounds.width > 1, bounds.height > 1, let window else {
      waitingForLayout = true
      return
    }
    // 惯性滚动中：等 scrollViewDidEndDecelerating / didEndDragging 的停稳事件。
    let center = convert(CGPoint(x: bounds.midX, y: bounds.midY), to: window)
    if TiebaDecelerationGuard.isDeceleratingScrollView(at: center, in: window)
      || TiebaMediaVisibilityPolicy.action(for: tiebaVisibleFractionInWindow, previous: .prepare) != .play {
      waitingForScrollSettle = true
      return
    }
    startPlayback()
  }

  private func cancelPendingAutoplay() {
    waitingForLayout = false
    waitingForScrollSettle = false
  }

  @objc private func handleScrollDidSettle(_ notification: Notification) {
    if let viewport = notification.object as? UIScrollView, !isDescendant(of: viewport) { return }
    if isPlaying, !userStarted,
      TiebaMediaVisibilityPolicy.action(for: tiebaVisibleFractionInWindow, previous: .play) != .play {
      pause()
      waitingForScrollSettle = true
      return
    }
    guard waitingForScrollSettle else { return }
    waitingForScrollSettle = false
    scheduleAutoplayIfNeeded()
  }

  @objc private func handleThermalStateChange() {
    if TiebaPerformanceCenter.currentSnapshot().actions.videoAutoplay >= .restricted
      || !UIAccessibility.isVideoAutoplayEnabled || ProcessInfo.processInfo.isLowPowerModeEnabled || TiebaReduceMotion.isEnabled {
      cancelPendingAutoplay()
      if isPlaying, !userStarted { pause() }
    } else {
      resumeIfNeeded()
    }
  }

  func prepareForReuse() {
    cancelPendingAutoplay()
    if let mediaToken {
      TiebaThreadMediaCoordinator.shared.unregister(token: mediaToken)
      self.mediaToken = nil
    } else if !mediaKey.isEmpty {
      TiebaThreadMediaCoordinator.shared.unregister(key: mediaKey)
    }
    teardownPlayer()
    mediaKey = ""
    video = nil
    cancelRequest(for: posterView)
    posterView.image = nil
    userStarted = false
    isVisible = true
    isPlaying = false
    showCover()
    TiebaAudioSession.deactivateIfIdle()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    if waitingForLayout, bounds.width > 1, bounds.height > 1, window != nil {
      waitingForLayout = false
      scheduleAutoplayIfNeeded()
    }
    posterView.frame = bounds
    let playSide = TiebaMediaVisual.videoPlayButtonSide
    playButtonBackground.frame = CGRect(
      x: (bounds.width - playSide) / 2,
      y: (bounds.height - playSide) / 2,
      width: playSide,
      height: playSide
    )
    playIcon.frame = playButtonBackground.bounds
    // 首帧前缓冲指示 / 失败提示：固定居中于视频中央（与播放钮同视觉中心）。
    let loadingSide = TiebaMediaVisual.minimumHitTarget
    loadingChip.frame = CGRect(
      x: (bounds.width - loadingSide) / 2,
      y: (bounds.height - loadingSide) / 2,
      width: loadingSide,
      height: loadingSide
    )
    waitSpinner.frame = loadingChip.bounds
    layoutFailureChip()
    // 底部细进度条：2pt 贴底、随圆角裁切，不抢画面。
    progressView.frame = CGRect(
      x: 0,
      y: max(bounds.height - TiebaDesignSystem.Space.xxs, 0),
      width: bounds.width,
      height: TiebaDesignSystem.Space.xxs
    )
    // 角标随 Dynamic Type 的字号行高撑开：固定 42×18 在 AX 档会把「视频」上下裁掉。
    let badgeTextSize = badgeLabel.sizeThatFits(
      CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    )
    let badgeW = max(42, ceil(badgeTextSize.width) + 16)
    let badgeH = max(18, ceil(badgeTextSize.height) + 4)
    badgeView.frame = CGRect(x: 8, y: bounds.height - badgeH - 8, width: badgeW, height: badgeH)
    badgeLabel.frame = badgeView.bounds.insetBy(dx: 8, dy: 2)
    // 只在播放器视图仍挂在本行时才跟行大小：AVKit 进全屏会把播放器内容挪进新的全屏 VC
    //（AVPlayerViewController.h:403：its content will be presented in a new full screen
    // view controller and perhaps in a new window），由它自己管 frame。
    // 这里若无条件写 frame，转场期间会把全屏播放器压回行内尺寸 —— 表现就是「点全屏按钮没反应」。
    if let controllerView = playerController?.view, controllerView.superview === self {
      controllerView.frame = bounds
    }
  }

  /// AVKit 进出全屏时会把播放器视图在「本行 ↔ 全屏容器」之间搬：搬回来那一下不会再触发布局，
  /// 必须在这里把 frame 收回行内（否则行内会留一个全屏尺寸的播放器视图），
  /// 顺带补做「在全屏里播完」的收尾（见 handlePlaybackEnded）。
  override func didAddSubview(_ subview: UIView) {
    super.didAddSubview(subview)
    guard subview === playerController?.view else { return }
    subview.frame = bounds
    if !isPlaying, player != nil {
      let generation = playbackGeneration
      DispatchQueue.main.async { [weak self] in
        guard let self, self.playbackGeneration == generation else { return }
        self.finishPlayback()
      }
    }
  }

  @objc private func handleTap() {
    TiebaSceneHaptics.fire("press")
    userStarted = true
    startPlayback()
  }

  @objc private func handleRetry() {
    TiebaSceneHaptics.fire("press")
    userStarted = true
    startPlayback()
  }

  /// 失败片按内容自撑、居中；AX 大字号时换行增长，不截断文案，按钮保持 ≥44pt 命中。
  private func layoutFailureChip() {
    let maxWidth = max(bounds.width - TiebaDesignSystem.Space.m * 2, 44)
    let retryFit = retryButton.sizeThatFits(
      CGSize(width: maxWidth, height: CGFloat.greatestFiniteMagnitude)
    )
    let retryW = min(max(ceil(retryFit.width), TiebaMediaVisual.minimumHitTarget), maxWidth)
    let retryH = max(ceil(retryFit.height), TiebaMediaVisual.minimumHitTarget)
    let leading: CGFloat = TiebaDesignSystem.Space.ms
    let trailing: CGFloat = TiebaDesignSystem.Space.s
    let spacing: CGFloat = TiebaDesignSystem.Space.s
    let labelMaxW = max(maxWidth - leading - trailing - spacing - retryW, 0)
    let labelFit = failureLabel.sizeThatFits(
      CGSize(width: max(labelMaxW, 1), height: CGFloat.greatestFiniteMagnitude)
    )
    let labelW = labelMaxW > 0 ? min(ceil(labelFit.width), labelMaxW) : 0
    let labelH = labelW > 0 ? ceil(labelFit.height) : 0
    let labelGap = labelW > 0 ? spacing : 0
    let chipW = min(maxWidth, leading + labelW + labelGap + retryW + trailing)
    let contentH = max(labelH, retryH)
    let chipH = contentH + TiebaDesignSystem.Space.s * 2
    let chipFrame = CGRect(
      x: (bounds.width - chipW) / 2,
      y: (bounds.height - chipH) / 2,
      width: chipW,
      height: chipH
    )
    failureChip.frame = chipFrame.integral
    failureLabel.frame = CGRect(
      x: leading,
      y: (chipH - labelH) / 2,
      width: labelW,
      height: labelH
    )
    retryButton.frame = CGRect(
      x: chipW - trailing - retryW,
      y: (chipH - retryH) / 2,
      width: retryW,
      height: retryH
    )
  }

  private func startPlayback() {
    guard !isPlaying, let video, window != nil, let host = TiebaViewHosts.viewController(for: self) else { return }
    guard let url = TiebaImageURL.normalized(video.src) else { return }
    isPlaying = true
    isAccessibilityElement = false
    playbackGeneration &+= 1
    let generation = playbackGeneration
    // 首帧策略（上游 MediaPlayer：缩略图一直盖到首帧就绪）：海报先**不**藏，改压到播放器视图之上，
    // 等 AVPlayerViewController.isReadyForDisplay 为真再淡出 —— 否则从点击到首帧之间是一块黑。
    posterView.alpha = 1
    posterView.isHidden = false
    setPlayButtonVisible(false)
    badgeView.isHidden = true
    failureChip.isHidden = true
    loadingChip.isHidden = true
    progressView.reset()
    progressView.isHidden = false
    // 缓冲反馈照上游的阈值走（ChunkMediaPlayerV2:709-722：缓冲超过 0.3s 才亮指示）：
    // 首帧快时不该闪一个转圈；到点仍未出画才显示（届时海报还盖着播放器）。
    loadingHintWork?.cancel()
    let hint = DispatchWorkItem { [weak self] in
      guard let self, self.isPlaying, self.playbackGeneration == generation,
        self.posterView.isHidden == false,
        self.playerController?.isReadyForDisplay != true
      else { return }
      self.loadingChip.isHidden = false
      self.waitSpinner.startAnimating()
    }
    loadingHintWork = hint
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: hint)
    let item = AVPlayerItem(url: url)
    item.preferredForwardBufferDuration = 5
    let player = AVPlayer(playerItem: item)
    // 自动播放静音开播（不打断用户音乐）；用户点按主动播放时带声音并激活音频会话。
    player.isMuted = !userStarted
    player.actionAtItemEnd = .pause
    self.player = player
    endObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: item,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        guard let self, self.playbackGeneration == generation else { return }
        self.handlePlaybackEnded()
      }
    }
    let controller = AVPlayerViewController()
    controller.player = player
    controller.showsPlaybackControls = true
    controller.view.backgroundColor = .black
    do {
      host.addChild(controller)
      controller.view.frame = bounds
      controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      addSubview(controller.view)
      // 海报压到播放器之上：未出画时挡住播放器视图（AVKit 控制条在首帧后才需要可见）。
      bringSubviewToFront(posterView)
      bringSubviewToFront(loadingChip)
      bringSubviewToFront(failureChip)
      bringSubviewToFront(progressView)
      controller.didMove(toParent: host)
      playerController = controller
    }
    observeFailure(item, generation: generation)
    observeFirstFrameDisplay(controller, generation: generation)
    observeProgress(player)
    activateMedia()
    if !player.isMuted {
      TiebaAudioSession.activate()
    }
    player.play()
  }

  /// 周期采样当前时间 → 底部 2pt 细进度条（真实播放进度，不挡控件）。
  private func observeProgress(_ player: AVPlayer) {
    if let progressObserver {
      self.player?.removeTimeObserver(progressObserver)
      self.progressObserver = nil
    }
    let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
    let generation = playbackGeneration
    progressObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) {
      [weak self] time in
      Task { @MainActor in
        guard let self, self.playbackGeneration == generation else { return }
        self.updateProgress(time: time)
      }
    }
  }

  private func updateProgress(time: CMTime) {
    guard isPlaying, let item = player?.currentItem else { return }
    let total = item.duration.isNumeric ? item.duration.seconds : 0
    guard total > 0, total.isFinite else {
      progressView.setProgress(0)
      return
    }
    let seconds = time.seconds.isFinite ? time.seconds : 0
    progressView.setProgress(min(max(seconds / total, 0), 1))
  }

  // MARK: 首帧 / 封面

  /// 观察 AVPlayerItem.status：只处理失败（退回封面态、可再点一次重试）。
  /// 首帧是否可见由 `AVPlayerViewController.isReadyForDisplay` 单独观察，避免
  /// readyToPlay 后首个视频帧尚未出画就撤封面造成短暂黑屏/闪烁。
  private func observeFailure(_ item: AVPlayerItem, generation: UInt64) {
    statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
      let status = item.status
      Task { @MainActor in
        guard let self, self.playbackGeneration == generation else { return }
        if status == .failed { self.handleLoadFailed() }
      }
    }
  }

  /// 首帧真正可显示时才淡出海报；KVO 回调统一回主 actor 并校验播放代次。
  private func observeFirstFrameDisplay(_ controller: AVPlayerViewController, generation: UInt64) {
    readyObservation = controller.observe(\.isReadyForDisplay, options: [.new]) { [weak self] observed, _ in
      Task { @MainActor in
        guard let self, self.playbackGeneration == generation,
          self.playerController === observed,
          observed.isReadyForDisplay
        else { return }
        self.revealFirstFrame(generation: generation)
      }
    }
  }

  private func revealFirstFrame(generation: UInt64) {
    guard isPlaying, playbackGeneration == generation, !posterView.isHidden else { return }
    loadingHintWork?.cancel()
    loadingHintWork = nil
    waitSpinner.stopAnimating()
    loadingChip.isHidden = true
    let finish = { [weak self] in
      guard let self, self.isPlaying, self.playbackGeneration == generation else { return }
      self.posterView.isHidden = true
      self.posterView.alpha = 1
    }
    guard !TiebaReduceMotion.isEnabled else {
      posterView.alpha = 0
      finish()
      return
    }
    // 纯淡入不接 CA 帧率提升（见 TiebaAnimationFrameRate 的省电判据），
    // 时长仍统一从 TiebaAnimationDuration 取。
    TiebaAnimation.animate(
      duration: TiebaAnimationDuration.fastFade,
      options: [.beginFromCurrentState, .allowUserInteraction]
    ) {
      self.posterView.alpha = 0
    } completion: { _ in
      finish()
    }
  }

  /// 载入失败：保留封面，在视频中央给出轻量失败提示 + 重试（不整屏遮罩、不弹通知）。
  private func handleLoadFailed() {
    guard isPlaying else { return }
    isPlaying = false
    teardownPlayer()
    deactivateMedia()
    TiebaAudioSession.deactivateIfIdle()
    showFailure()
  }

  private func showFailure() {
    waitSpinner.stopAnimating()
    loadingChip.isHidden = true
    posterView.isHidden = false
    posterView.alpha = 1
    setPlayButtonVisible(false)
    badgeView.isHidden = true
    progressView.reset()
    progressView.isHidden = true
    failureChip.isHidden = false
    setNeedsLayout()
    bringSubviewToFront(failureChip)
    // 失败时把焦点交给重试按钮/说明（父视图不再是单个 button 元素，子按钮可达）。
    isAccessibilityElement = false
    accessibilityElementsHidden = false
    UIAccessibility.post(notification: .layoutChanged, argument: failureLabel)
  }

  /// 行重配后不再显示视频时调用（隐藏不等于暂停）。
  func stopPlayback() {
    cancelPendingAutoplay()
    pause()
  }

  private func pause() {
    guard isPlaying else { return }
    player?.pause()
    isPlaying = false
    teardownPlayer()
    showCover()
    deactivateMedia()
    TiebaAudioSession.deactivateIfIdle()
  }

  /// 离屏/暂停/播完/失败统一回到封面态（海报 + 播放键 + 角标），避免销毁播放器后留下空白。
  private func showCover() {
    waitSpinner.stopAnimating()
    loadingChip.isHidden = true
    failureChip.isHidden = true
    progressView.reset()
    progressView.isHidden = true
    posterView.isHidden = false
    posterView.alpha = 1
    setPlayButtonVisible(true)
    badgeView.isHidden = false
    isAccessibilityElement = true
  }

  private func setPlayButtonVisible(_ visible: Bool) {
    playButtonBackground.isHidden = !visible
    playIcon.isHidden = !visible
  }

  @objc private func handleAppDidEnterBackground() {
    cancelPendingAutoplay()
    pause()
  }

  @objc private func handleAppWillEnterForeground() {
    resumeIfNeeded()
  }

  private func resumeIfNeeded() {
    guard autoplay, !userStarted, player == nil else { return }
    // 进可视集时同样等停稳（与 configure 同一条路径）。
    scheduleAutoplayIfNeeded()
  }

  /// 图片查看器等模态关闭后恢复：仅模态打开时正在播的实例会走到这里。
  private func resumeFromModalIfNeeded() {
    guard userStarted else { resumeIfNeeded(); return }
    guard !isPlaying, video != nil, window != nil,
          UIApplication.shared.applicationState == .active,
          TiebaThreadMediaCoordinator.shared.isVisible(key: mediaKey) else { return }
    startPlayback()
  }

  /// 脱离窗口（转场过渡/页面出栈）时取消自续期的停稳探测；重新入窗再按需恢复。
  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil {
      cancelPendingAutoplay()
      if !userStarted { pause() }
    } else {
      resumeIfNeeded()
    }
  }

  private func handlePlaybackEnded() {
    isPlaying = false
    // 在全屏里播完：先别 teardown —— 那会把播放器视图从全屏 window 里抽走，用户看到全屏突然空掉。
    // 留着播放器让 AVKit 显示「重播」，等视图被放回行内时再由 didAddSubview 收尾。
    if let controllerView = playerController?.view, controllerView.superview !== self {
      deactivateMedia()
      TiebaAudioSession.deactivateIfIdle()
      return
    }
    finishPlayback()
  }

  /// 播放结束的收尾（行内）：海报 + 播放键复位、播放器释放。
  private func finishPlayback() {
    teardownPlayer()
    showCover()
    deactivateMedia()
    TiebaAudioSession.deactivateIfIdle()
  }

  private func activateMedia() {
    if let mediaToken {
      TiebaThreadMediaCoordinator.shared.activate(token: mediaToken)
    } else {
      TiebaThreadMediaCoordinator.shared.activate(key: mediaKey)
    }
  }

  private func deactivateMedia() {
    if let mediaToken {
      TiebaThreadMediaCoordinator.shared.deactivate(token: mediaToken)
    } else {
      TiebaThreadMediaCoordinator.shared.deactivate(key: mediaKey)
    }
  }

  private func teardownPlayer() {
    playbackGeneration &+= 1
    loadingHintWork?.cancel()
    loadingHintWork = nil
    waitSpinner.stopAnimating()
    loadingChip.isHidden = true
    if let progressObserver {
      player?.removeTimeObserver(progressObserver)
      self.progressObserver = nil
    }
    progressView.reset()
    progressView.isHidden = true
    statusObservation?.invalidate()
    statusObservation = nil
    readyObservation?.invalidate()
    readyObservation = nil
    if let endObserver {
      NotificationCenter.default.removeObserver(endObserver)
      self.endObserver = nil
    }
    player?.pause()
    player?.replaceCurrentItem(with: nil)
    playerController?.player = nil
    playerController?.willMove(toParent: nil)
    playerController?.view.removeFromSuperview()
    playerController?.removeFromParent()
    playerController = nil
    player = nil
  }
}


// MARK: - 视频细进度条（2pt 中性白，无渐变/阴影）

private final class TiebaInlineVideoProgressView: UIView {
  private let fillView = UIView()
  private var progress: CGFloat = 0

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    backgroundColor = TiebaMediaVisual.progressTrack
    clipsToBounds = true
    fillView.backgroundColor = TiebaMediaVisual.progressFill
    fillView.isUserInteractionEnabled = false
    addSubview(fillView)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func setProgress(_ value: Double) {
    let clamped = CGFloat(min(max(value.isFinite ? value : 0, 0), 1))
    guard abs(clamped - progress) > 0.0005 else { return }
    progress = clamped
    layoutFill()
  }

  func reset() {
    progress = 0
    layoutFill()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    layoutFill()
  }

  private func layoutFill() {
    let width = max(min(progress, 1), 0) * bounds.width
    fillView.frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
  }
}
