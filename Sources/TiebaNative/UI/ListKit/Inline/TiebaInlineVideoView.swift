// 从 TiebaPostRowInline.swift 拆出（按类型分文件，纯搬运、整类型逐字搬走）。

import AVFoundation
import AVKit
import UIKit

// MARK: - 视频块（poster → 点击后内嵌 AVPlayerViewController，系统控制条）

final class TiebaInlineVideoView: UIView {
  private let posterView = UIImageView()
  private let playIcon = UIImageView()
  /// 首帧未就绪时的缓冲反馈（上游 MediaPlayer 的 buffering 指示）。
  /// 只覆盖"海报还盖着播放器"这一段：首帧出来后由 AVKit 自己的控制条负责卡顿反馈。
  private let waitSpinner = UIActivityIndicatorView(style: .medium)
  private let badgeView = UIView()
  private let badgeLabel = UILabel()

  private var video: TiebaThreadVideo?
  private var player: AVPlayer?
  private var playerController: AVPlayerViewController?
  // nonisolated(unsafe)：deinit 是 nonisolated，Swift 6 禁止它读非 Sendable 状态；该值只在主线程读写。
  private nonisolated(unsafe) var endObserver: NSObjectProtocol?
  /// 首帧就绪观察（AVPlayerItem.status）：海报盖到首帧可显示为止。
  private var statusObservation: NSKeyValueObservation?
  private var autoplay = false
  private(set) var isPlaying = false
  private var userStarted = false
  private var isVisible = true
  private var mediaKey = ""
  private var mediaToken: TiebaThreadMediaCoordinator.Token?
  /// 自动播放的延迟建播放器任务（等惯性滚动停稳，见 scheduleAutoplayIfNeeded）。
  private var pendingAutoplayWork: DispatchWorkItem?
  /// 音频会话登记 id（按实例唯一，避免同 URL 多视图互相覆盖）。
  private let audioSessionId = "video:\(UUID().uuidString)"

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = true
    layer.cornerCurve = .continuous
    posterView.contentMode = .scaleAspectFill
    posterView.clipsToBounds = true
    addSubview(posterView)
    playIcon.image = UIImage(
      systemName: "play.circle.fill",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 44, weight: .regular)
    )
    playIcon.tintColor = UIColor.white.withAlphaComponent(0.9)
    addSubview(playIcon)
    waitSpinner.color = .white
    waitSpinner.hidesWhenStopped = true
    addSubview(waitSpinner)
    badgeView.backgroundColor = UIColor.black.withAlphaComponent(0.5)
    badgeView.layer.cornerRadius = 8
    badgeView.layer.cornerCurve = .continuous
    addSubview(badgeView)
    badgeLabel.text = "视频"
    badgeLabel.font = TiebaSimpleText.font(size: 10, weight: .medium)
    badgeLabel.textColor = .white
    badgeView.addSubview(badgeLabel)
    addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap)))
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
      name: UIApplication.willEnterForegroundNotification,
      object: nil
    )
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

  func configure(video: TiebaThreadVideo, preferences: TiebaPostPreferences) {
    let nextKey = "v:\(video.src)"
    // 点赞等原地重发布会用同一模型重配：同一条视频（无论是否正在播放）且自动播放
    // 偏好未变时保持现状，不重贴海报/重注册协调器/重排自动播放。
    if mediaKey == nextKey {
      let nextAutoplay = preferences.videoAutoplay
      self.video = video
      if isPlaying || autoplay == nextAutoplay {
        return
      }
      autoplay = nextAutoplay
      if !autoplay {
        cancelPendingAutoplay()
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
    tiebaPostLoadImage(
      TiebaPhotoItem.normalizedURL(video.poster),
      maxPixel: max(bounds.width, 320) * max(traitCollection.displayScale, 1),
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
    // 与信息流媒体格同一个圆角常量（style.txt 第 1 条：圆角统一到一套数字）。
    layer.cornerRadius = TiebaFeedRowLayout.cardMediaCornerRadius
    backgroundColor = palette.placeholder
  }

  private func scheduleAutoplayIfNeeded() {
    cancelPendingAutoplay()
    guard autoplay, !userStarted, player == nil,
          !TiebaReduceMotion.isEnabled,
          !ProcessInfo.processInfo.isLowPowerModeEnabled,
          TiebaNuke.allowsOpportunisticNetworkWork,
          UIApplication.shared.applicationState == .active,
          TiebaThreadMediaCoordinator.shared.isVisible(key: mediaKey) else { return }
    // 行还没上屏（预取期 bounds 为零/无 window）：等下一次 runloop 再看，别提前建播放器。
    guard bounds.width > 1, let window else {
      let work = DispatchWorkItem { [weak self] in
        self?.pendingAutoplayWork = nil
        self?.scheduleAutoplayIfNeeded()
      }
      pendingAutoplayWork = work
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
      return
    }
    // 惯性滚动中：每 0.2s 探一次「停稳」，停稳那一刻才真正建播放器。
    let center = convert(CGPoint(x: bounds.midX, y: bounds.midY), to: window)
    if TiebaDecelerationGuard.isDeceleratingScrollView(at: center, in: window) {
      let work = DispatchWorkItem { [weak self] in
        self?.pendingAutoplayWork = nil
        self?.scheduleAutoplayIfNeeded()
      }
      pendingAutoplayWork = work
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
      return
    }
    startPlayback()
  }

  private func cancelPendingAutoplay() {
    pendingAutoplayWork?.cancel()
    pendingAutoplayWork = nil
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
    posterView.image = nil
    userStarted = false
    isVisible = true
    isPlaying = false
    showCover()
    TiebaAudioSession.deactivateIfIdle()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    posterView.frame = bounds
    let side: CGFloat = 44
    playIcon.frame = CGRect(
      x: (bounds.width - side) / 2,
      y: (bounds.height - side) / 2,
      width: side,
      height: side
    )
    waitSpinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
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
      DispatchQueue.main.async { [weak self] in self?.finishPlayback() }
    }
  }

  @objc private func handleTap() {
    TiebaSceneHaptics.fire("press")
    userStarted = true
    startPlayback()
  }

  private func startPlayback() {
    guard !isPlaying, let video else { return }
    guard let url = TiebaImageURL.normalized(video.src) else { return }
    isPlaying = true
    isAccessibilityElement = false
    // 首帧策略（上游 MediaPlayer：缩略图一直盖到首帧就绪）：海报先**不**藏，改压到播放器视图之上，
    // 等 item readyToPlay 再淡出 —— 否则从点击到首帧之间是一块黑。
    posterView.alpha = 1
    posterView.isHidden = false
    playIcon.isHidden = true
    badgeView.isHidden = true
    // 缓冲反馈照上游的阈值走（ChunkMediaPlayerV2:709-722：缓冲超过 0.3s 才亮指示）：
    // 首帧快时不该闪一个转圈；到点仍未出画才显示（届时海报还盖着播放器）。
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
      guard let self, self.isPlaying, !self.posterView.isHidden else { return }
      self.waitSpinner.startAnimating()
    }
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
      Task { @MainActor in self?.handlePlaybackEnded() }
    }
    let controller = AVPlayerViewController()
    controller.player = player
    controller.showsPlaybackControls = true
    controller.view.backgroundColor = .black
    if let host = TiebaViewHosts.viewController(for: self) {
      host.addChild(controller)
      controller.view.frame = bounds
      controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      addSubview(controller.view)
      // 海报压到播放器之上：未出画时挡住播放器视图（AVKit 控制条在首帧后才需要可见）。
      bringSubviewToFront(posterView)
      bringSubviewToFront(waitSpinner)
      controller.didMove(toParent: host)
      playerController = controller
    }
    observeFirstFrame(item)
    activateMedia()
    if !player.isMuted {
      TiebaAudioSession.activate()
    }
    player.play()
  }

  // MARK: 首帧 / 封面

  /// 观察 AVPlayerItem.status：readyToPlay → 淡出海报露出首帧；failed → 退回封面态（可再点一次重试）。
  /// KVO 回调不在主线程语义里，统一 Task 回主 actor（同本文件既有的 endObserver 写法）。
  private func observeFirstFrame(_ item: AVPlayerItem) {
    statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
      let status = item.status
      Task { @MainActor in
        guard let self else { return }
        switch status {
        case .readyToPlay: self.revealFirstFrame()
        case .failed: self.handleLoadFailed()
        default: break
        }
      }
    }
  }

  private func revealFirstFrame() {
    guard isPlaying, !posterView.isHidden else { return }
    waitSpinner.stopAnimating()
    let finish = { [weak self] in
      guard let self, self.isPlaying else { return }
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

  /// 载入失败：回到封面 + 播放键（就地可操作：再点一次即重试），不弹通知。
  private func handleLoadFailed() {
    guard isPlaying else { return }
    isPlaying = false
    teardownPlayer()
    showCover()
    deactivateMedia()
    TiebaAudioSession.deactivateIfIdle()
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
    posterView.isHidden = false
    posterView.alpha = 1
    playIcon.isHidden = false
    badgeView.isHidden = false
    isAccessibilityElement = true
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
    waitSpinner.stopAnimating()
    statusObservation?.invalidate()
    statusObservation = nil
    if let endObserver {
      NotificationCenter.default.removeObserver(endObserver)
      self.endObserver = nil
    }
    player?.pause()
    playerController?.willMove(toParent: nil)
    playerController?.view.removeFromSuperview()
    playerController?.removeFromParent()
    playerController = nil
    player = nil
  }
}
