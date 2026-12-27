// 从 TiebaPostRowInline.swift 拆出（按类型分文件，纯搬运、整类型逐字搬走）。

import AVFoundation
import UIKit

// MARK: - 语音下载辅助（离主线程、共享带 Referer 的会话、流式落临时文件）

private enum TiebaAudioDownloader {
  /// 单个语音文件上限：超过即拒绝下载，避免长按菜单被用来拉超大文件拖垮内存/磁盘。
  static let maxAudioBytes: Int64 = 50 * 1024 * 1024

  private final class SizeGuard: NSObject, URLSessionDownloadDelegate {
    let exceeded = TiebaMutex(false)
    private let collector = TiebaTransferCollector("audio")
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
      collector.urlSession(session, task: task, didFinishCollecting: metrics)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
      guard max(totalBytesWritten, totalBytesExpectedToWrite) > TiebaAudioDownloader.maxAudioBytes else { return }
      exceeded.withLock { $0 = true }
      downloadTask.cancel()
    }

    // 临时文件由 async download(for:delegate:) 返回给调用方。
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}
  }

  /// 全 App 共用一条下载会话（连接/TLS 复用），注入贴吧防盗链 Referer。
  /// URLSession 自身线程安全；用 nonisolated(unsafe) 表达「静态共享句柄无并发可变状态」。
  static let session: URLSession = {
    let configuration = URLSessionConfiguration.default
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.httpAdditionalHeaders = ["Referer": TiebaNuke.referer]
    configuration.timeoutIntervalForRequest = 30
    configuration.timeoutIntervalForResource = 120
    configuration.waitsForConnectivity = false
    return URLSession(configuration: configuration)
  }()

  static func isCancellation(_ error: Error) -> Bool {
    if error is CancellationError { return true }
    if let urlError = error as? URLError, urlError.code == .cancelled { return true }
    let nsError = error as NSError
    return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
  }

  /// 流式下载到 URLSession 临时文件（不在内存里攒整份音频）→ 校验状态码/大小 → 移到目标位置。
  static func download(from source: URL, to destination: URL) async throws -> URL {
    try Task.checkCancellation()
    var request = URLRequest(url: source)
    request.setValue(TiebaNuke.referer, forHTTPHeaderField: "Referer")
    request.timeoutInterval = 30
    let sizeGuard = SizeGuard()
    TiebaPerformanceMetrics.shared.increment("network.audio.started")
    let tempURL: URL
    let response: URLResponse
    do {
      (tempURL, response) = try await session.download(for: request, delegate: sizeGuard)
    } catch {
      try Task.checkCancellation()
      if sizeGuard.exceeded.withLock({ $0 }) { throw URLError(.dataLengthExceedsMaximum) }
      throw error
    }
    defer { try? FileManager.default.removeItem(at: tempURL) }
    try Task.checkCancellation()
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
      throw URLError(.badServerResponse)
    }
    guard !sizeGuard.exceeded.withLock({ $0 }), http.expectedContentLength <= maxAudioBytes,
          let size = try tempURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
          Int64(size) <= maxAudioBytes else {
      throw URLError(.dataLengthExceedsMaximum)
    }
    let fileManager = FileManager.default
    if fileManager.fileExists(atPath: destination.path) {
      try? fileManager.removeItem(at: destination)
    }
    try Task.checkCancellation()
    try fileManager.moveItem(at: tempURL, to: destination)
    return destination
  }
}

// MARK: - 语音条（AVPlayer + 静态波形 + 倍速 + 长按下载）

final class TiebaAudioPillView: UIView {
  /// iPad / 横屏内容列里的紧凑上限：复用浮动条最大宽度（语音条不拉满 700pt 列）。
  private static let maxBarWidth: CGFloat = TiebaLayout.floatingMaxWidth
  /// 波形区最大宽：15 根柱在宽屏上不被拉成粗条（高度 22pt 以内仍保持柱形层次）。
  private static let waveformMaxWidth: CGFloat = 220
  private let surface = UIView()
  private let actionButton = UIButton(type: .system)
  private let playIcon = UIImageView()
  private let waveform = TiebaAudioWaveformBarView()
  private let titleLabel = UILabel()
  private let timeLabel = UILabel()
  private let rateButton = TiebaAudioRateButton(type: .system)

  private var src = ""
  private var fallbackDuration = 0.0
  private var player: AVPlayer?
  // nonisolated(unsafe)：deinit 是 nonisolated，Swift 6 禁止它读非 Sendable 状态；两者只在主线程读写。
  private nonisolated(unsafe) var timeObserver: Any?
  private nonisolated(unsafe) var endObserver: NSObjectProtocol?
  private var rate = 1.0
  private(set) var isActive = false
  private var mediaKey = ""
  private var audioSessionId = UUID().uuidString
  private var playerGeneration: UInt64 = 0
  private var mediaToken: TiebaThreadMediaCoordinator.Token?
  /// 长按下载音频的在途任务（视图离屏/复用/释放时取消）。
  private var downloadTask: Task<Void, Never>?

  // 拖动定位（下滑精调）：移植自上游 AudioWaveformComponent.swift:262-301。
  /// 拖动起点（本视图坐标）、起点处进度、横向灵敏度倍率。
  private var scrubStart: CGPoint?
  private var scrubBaseProgress: Double = 0
  private var scrubMultiplier: Double = 1
  /// 拖动期间冻结 periodicTimeObserver 的进度回写（否则每 0.5s 把手指拖到的位置顶回去）。
  private var isScrubbing = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    clipsToBounds = false

    // 可见/可点的紧凑条：中性底 + 10pt 媒体圆角（外框透明，iPad 居中不拉满）。
    surface.backgroundColor = .clear
    surface.layer.cornerRadius = TiebaDesignSystem.Radius.media
    surface.layer.cornerCurve = .continuous
    surface.clipsToBounds = true
    surface.translatesAutoresizingMaskIntoConstraints = true
    addSubview(surface)

    // 播放/暂停与下载合并到一个铺满的 UIButton：点按走 touchUpInside，长按弹
    // UIMenu（系统菜单，不再自绘手势 + 确认弹窗）。
    actionButton.addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    actionButton.menu = UIMenu(children: [
      UIAction(
        title: "下载音频",
        image: UIImage(systemName: "square.and.arrow.down")
      ) { [weak self] _ in
        self?.download()
      },
    ])
    actionButton.accessibilityTraits = .button
    actionButton.accessibilityLabel = "语音消息"
    actionButton.accessibilityHint = "播放音频，长按可下载音频"
    actionButton.accessibilityCustomActions = [
      UIAccessibilityCustomAction(name: "后退 10 秒") { [weak self] _ in self?.skip(-10) ?? false },
      UIAccessibilityCustomAction(name: "前进 10 秒") { [weak self] _ in self?.skip(10) ?? false },
      UIAccessibilityCustomAction(name: "下载音频") { [weak self] _ in
        guard let self, self.downloadTask == nil, TiebaImageURL.normalized(self.src) != nil else { return false }
        self.download()
        return true
      }
    ]
    surface.addSubview(actionButton)

    playIcon.contentMode = .scaleAspectFit
    playIcon.isUserInteractionEnabled = false
    playIcon.isAccessibilityElement = false
    surface.addSubview(playIcon)

    titleLabel.text = "语音消息"
    titleLabel.font = TiebaMediaVisual.cappedUIFont(
      size: TiebaDesignSystem.Typography.body,
      weight: .medium,
      textStyle: .callout,
      maximumPointSize: 20
    )
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 1
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.isAccessibilityElement = false
    surface.addSubview(titleLabel)

    waveform.isAccessibilityElement = false
    surface.addSubview(waveform)

    // 手势挂在可见条上（波形/标题区域都算进度带）；cancelsTouchesInView 保持默认 true，
    // 于是"横向拖动"一旦成立就会取消按钮的 touchUpInside，不会拖完又顺手切播放态。
    let scrub = UIPanGestureRecognizer(target: self, action: #selector(handleScrub(_:)))
    scrub.delegate = self
    surface.addGestureRecognizer(scrub)

    timeLabel.font = TiebaFont.tabular(
      TiebaMediaVisual.cappedUIFont(
        size: TiebaDesignSystem.Typography.meta,
        weight: .regular,
        textStyle: .caption1,
        maximumPointSize: 16
      )
    )
    timeLabel.adjustsFontForContentSizeCategory = true
    timeLabel.textColor = .secondaryLabel
    timeLabel.textAlignment = .right
    timeLabel.isAccessibilityElement = false
    surface.addSubview(timeLabel)

    rateButton.titleLabel?.font = TiebaFont.tabular(
      TiebaMediaVisual.cappedUIFont(
        size: TiebaDesignSystem.Typography.meta,
        weight: .semibold,
        textStyle: .caption1,
        maximumPointSize: 16
      )
    )
    rateButton.titleLabel?.adjustsFontForContentSizeCategory = true
    rateButton.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    rateButton.layer.cornerCurve = .continuous
    rateButton.clipsToBounds = true
    // 点按直接展开倍速菜单（1x / 1.5x），不再手写 1↔1.5 循环。
    rateButton.showsMenuAsPrimaryAction = true
    surface.addSubview(rateButton)
    updateRate()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  isolated deinit {
    downloadTask?.cancel()
    if let mediaToken {
      TiebaThreadMediaCoordinator.shared.unregister(token: mediaToken)
    }
    if !mediaKey.isEmpty {
      TiebaAudioSession.unregister(id: audioSessionId)
    }
    player?.pause()
    if let timeObserver { player?.removeTimeObserver(timeObserver) }
    if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    // 视图销毁时若正在播，注销句柄后必须归还音频会话（否则音乐仍被抢占）。
    TiebaAudioSession.deactivateIfIdle()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil {
      cancelDownload()
      pause()
    }
  }

  /// 宽屏（iPad）上条本体居中且不拉满：空白侧翼不接收触摸，让给行/列表处理。
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return false }
    return surface.frame.contains(point)
  }

  func configure(src: String, duration: Double, palette: TiebaFeedRowPalette) {
    // 同一条语音（播放中或未播放）原地重配：只更新配色/时长，不注销重注册协调器与
    // AudioSession（点赞/投票等局部更新不再抖动会话）。
    if self.src == src, mediaKey == "a:\(src)" {
      fallbackDuration = duration
      applyPalette(palette)
      return
    }
    if self.src != src {
      cancelDownload()
      isScrubbing = false
      scrubStart = nil
      rate = 1
      updateRate()
      if isActive || player != nil {
        pause()
        teardown()
      }
    }
    // 重新配置先注销旧实例句柄/音频会话，避免同 key 重复注册或旧 key 残留。
    if let mediaToken {
      TiebaThreadMediaCoordinator.shared.unregister(token: mediaToken)
      self.mediaToken = nil
    }
    if !mediaKey.isEmpty {
      TiebaAudioSession.unregister(id: audioSessionId)
    }
    audioSessionId = UUID().uuidString
    self.src = src
    updateRate()
    fallbackDuration = duration
    mediaKey = "a:\(src)"
    applyPalette(palette)
    update(time: 0, duration: duration)
    mediaToken = TiebaThreadMediaCoordinator.shared.register(
      key: mediaKey,
      owner: self,
      pause: { [weak self] in self?.pause() },
      isPlaying: { [weak self] in self?.isActive ?? false },
      modalResume: { [weak self] in self?.resumeFromModalIfNeeded() }
    )
    TiebaAudioSession.register(
      id: audioSessionId,
      isPlaying: { [weak self] in self?.isActive ?? false },
      pause: { [weak self] in self?.pause() },
      resume: { [weak self] in self?.resumeFromModalIfNeeded() }
    )
    setNeedsLayout()
  }

  func applyPalette(_ palette: TiebaFeedRowPalette) {
    // 中性底 + 亮一层表面；品牌色只给播放键与已推进波形（关键状态）。
    surface.backgroundColor = palette.chip
    playIcon.tintColor = palette.primary
    titleLabel.textColor = palette.text
    waveform.activeColor = palette.primary
    waveform.inactiveColor = palette.textSecondary
    timeLabel.textColor = palette.textSecondary
    rateButton.setTitleColor(palette.textSecondary, for: .normal)
    rateButton.backgroundColor = .systemFill
    updatePlayIcon(playing: isActive)
  }

  func prepareForReuse() {
    cancelDownload()
    if let mediaToken {
      TiebaThreadMediaCoordinator.shared.unregister(token: mediaToken)
      self.mediaToken = nil
    } else if !mediaKey.isEmpty {
      TiebaThreadMediaCoordinator.shared.unregister(key: mediaKey)
    }
    TiebaAudioSession.unregister(id: audioSessionId)
    teardown()
    src = ""
    mediaKey = ""
    isActive = false
    rate = 1
    scrubStart = nil
    scrubMultiplier = 1
    isScrubbing = false
    updateRate()
    TiebaAudioSession.deactivateIfIdle()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let height = bounds.height
    let surfaceWidth = min(bounds.width, Self.maxBarWidth)
    surface.frame = CGRect(
      x: (bounds.width - surfaceWidth) / 2,
      y: 0,
      width: surfaceWidth,
      height: height
    )
    actionButton.frame = surface.bounds
    let width = surface.bounds.width
    let horizontalInset = TiebaDesignSystem.Space.ms
    let iconSide: CGFloat = 28
    let contentLeft = horizontalInset + iconSide + TiebaDesignSystem.Space.s
    let contentRight = width - horizontalInset
    playIcon.frame = CGRect(
      x: horizontalInset,
      y: (height - iconSide) / 2,
      width: iconSide,
      height: iconSide
    )

    // 右侧倍速槽（仅激活态出现）：预留 44pt 整列，视觉仍是 34×22 小标签，
    // 命中扩到 44×44 且不与标题/波形互抢触摸。
    let rateColumnW: CGFloat = isActive ? TiebaMediaVisual.minimumHitTarget : 0
    let rateColumnX = contentRight - rateColumnW
    let contentMaxX = isActive ? rateColumnX - TiebaDesignSystem.Space.s : contentRight
    let rateW: CGFloat = 34
    let rateH: CGFloat = 22
    rateButton.frame = CGRect(
      x: rateColumnX + (rateColumnW - rateW) / 2,
      y: (height - rateH) / 2,
      width: rateW,
      height: rateH
    )
    rateButton.isHidden = !isActive

    let titleLineHeight = ceil(titleLabel.font.lineHeight)
    let timeSize = timeLabel.sizeThatFits(
      CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    )
    let timeLineHeight = ceil(timeLabel.font.lineHeight)
    let topH = max(titleLineHeight, timeLineHeight)
    let bottomH: CGFloat = 22
    let rowGap: CGFloat = 2
    let total = topH + rowGap + bottomH
    let topY = max((height - total) / 2, 2)
    let availableW = max(contentMaxX - contentLeft, 0)
    let timeW = min(ceil(timeSize.width), availableW)
    let timeX = contentMaxX - timeW
    timeLabel.frame = CGRect(
      x: timeX,
      y: topY + (topH - timeLineHeight) / 2,
      width: timeW,
      height: timeLineHeight
    )
    let titleRight = timeX - TiebaDesignSystem.Space.s
    titleLabel.frame = CGRect(
      x: contentLeft,
      y: topY,
      width: max(titleRight - contentLeft, 0),
      height: topH
    )
    let bottomY = topY + topH + rowGap
    waveform.frame = CGRect(
      x: contentLeft,
      y: bottomY,
      width: min(availableW, Self.waveformMaxWidth),
      height: bottomH
    )
    waveform.isHidden = waveform.frame.width < 24
  }

  @objc private func handleTap() {
    guard isActive || TiebaImageURL.normalized(src) != nil else { return }
    TiebaSceneHaptics.fire("toggle")
    if isActive {
      pause()
    } else {
      play()
    }
  }

  // MARK: - 拖动定位（下滑精调）

  /// 横向拖 = 定位到某一秒；**手指往下偏一点，横向灵敏度就成倍降低**（1 → 0.5 → 0.25 → 0.01），
  /// 于是"粗调到位 → 下滑 → 微调"能在 4 分钟音频上对准秒。倍率一变就把当前 x 设为新起点，
  /// 从这一刻起按新倍率累积（移植自上游 AudioWaveformComponent.swift:274-291）。
  @objc private func handleScrub(_ recognizer: UIPanGestureRecognizer) {
    let location = recognizer.location(in: self)
    switch recognizer.state {
    case .began:
      scrubStart = location
      scrubBaseProgress = waveform.progress
      scrubMultiplier = 1
      isScrubbing = true
    case .changed:
      guard let start = scrubStart else { return }
      var multiplier: Double = 1
      var skipUpdate = false
      if location.y > start.y {
        let verticalDelta = abs(location.y - start.y)
        if verticalDelta > 150 {
          multiplier = 0.01
        } else if verticalDelta > 100 {
          multiplier = 0.25
        } else if verticalDelta > 50 {
          multiplier = 0.5
        }
        if multiplier != scrubMultiplier {
          skipUpdate = true
          scrubMultiplier = multiplier
          scrubBaseProgress = waveform.progress
          scrubStart = CGPoint(x: location.x, y: start.y)
          // 换挡给一次触觉：手指不看也知道"现在进入精调了"。
          TiebaSceneHaptics.fire("toggle")
        }
      }
      if !skipUpdate {
        applyScrub(deltaX: location.x - start.x, multiplier: multiplier)
      }
    case .ended, .cancelled, .failed:
      guard let start = scrubStart else { return }
      scrubStart = nil
      if recognizer.state == .ended {
        applyScrub(deltaX: location.x - start.x, multiplier: scrubMultiplier)
        commitScrub()
      } else {
        // 被系统打断（来电/转场等）：进度显示退回播放器真实位置，别把预览留在半路。
        resyncProgress()
      }
      isScrubbing = false
      scrubMultiplier = 1
    default:
      break
    }
  }

  /// 把累计的「横向位移 ÷ 波形宽 × 倍率」写进进度（上游 :295-301 的同式）。
  private func applyScrub(deltaX: CGFloat, multiplier: Double) {
    let width = max(waveform.bounds.width, 1)
    let fraction = min(max(scrubBaseProgress + Double(deltaX / width * CGFloat(multiplier)), 0), 1)
    let total = player?.currentItem?.duration.isNumeric == true
      ? (player?.currentItem?.duration.seconds ?? fallbackDuration)
      : fallbackDuration
    guard total > 0 else { return }
    update(time: fraction * total, duration: total)
  }

  /// 拖动被打断时把进度显示退回播放器真实位置。
  private func resyncProgress() {
    guard let player, let item = player.currentItem else { return }
    let total = item.duration.isNumeric ? item.duration.seconds : fallbackDuration
    guard total > 0 else { return }
    update(time: player.currentTime().seconds, duration: total)
  }

  /// 抬手落点：没播过也能定位（先建播放器再 seek）。
  private func commitScrub() {
    guard let url = TiebaImageURL.normalized(src) else { return }
    ensurePlayer(url: url)
    guard let player else { return }
    let total = player.currentItem?.duration.isNumeric == true
      ? (player.currentItem?.duration.seconds ?? fallbackDuration)
      : fallbackDuration
    guard total > 0 else { return }
    player.seek(to: CMTime(seconds: waveform.progress * total, preferredTimescale: 600))
  }

  private func skip(_ seconds: Double) -> Bool {
    guard !isScrubbing, let url = TiebaImageURL.normalized(src) else { return false }
    let actual = player?.currentItem?.duration.seconds ?? 0
    let total = actual.isFinite && actual > 0 ? actual : fallbackDuration
    guard total.isFinite, total > 0 else { return false }
    let current = player?.currentTime().seconds ?? 0
    guard current.isFinite else { return false }
    let target = min(total, max(0, current + seconds))
    guard target != current else { return false }
    ensurePlayer(url: url)
    player?.seek(to: CMTime(seconds: target, preferredTimescale: 600))
    update(time: target, duration: total)
    UIAccessibility.post(notification: .announcement, argument: actionButton.accessibilityValue)
    return true
  }

  /// 倍速落点（1x / 1.5x）+ 菜单勾选态刷新。
  private func updateRate() {
    let owner = audioSessionId
    rateButton.setTitle(rate == 1 ? "1x" : "1.5x", for: .normal)
    rateButton.accessibilityLabel = "播放速度"
    rateButton.accessibilityValue = rate == 1 ? "1x" : "1.5x"
    rateButton.accessibilityHint = "双击切换播放速度"
    rateButton.menu = UIMenu(
      title: "播放速度",
      options: .singleSelection,
      children: [
        UIAction(title: "1x", state: rate == 1 ? .on : .off) { [weak self] _ in
          guard let self, self.audioSessionId == owner, self.isActive else { return }
          self.setRate(1)
        },
        UIAction(title: "1.5x", state: rate == 1.5 ? .on : .off) { [weak self] _ in
          guard let self, self.audioSessionId == owner, self.isActive else { return }
          self.setRate(1.5)
        },
      ]
    )
  }

  private func setRate(_ value: Double) {
    guard rate != value else { return }
    TiebaSceneHaptics.fire("toggle")
    rate = value
    updateRate()
    if isActive { player?.rate = Float(rate) }
    setNeedsLayout()
  }

  /// 建播放器与两个观察者：首次播放、或首次拖动定位（没播过也能拖到某一秒）都会走这里。
  private func ensurePlayer(url: URL) {
    guard player == nil else { return }
    let player = AVPlayer(url: url)
    self.player = player
    playerGeneration &+= 1
    let generation = playerGeneration
    timeObserver = player.addPeriodicTimeObserver(
      forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
      queue: .main
    ) { [weak self] time in
      Task { @MainActor in
        guard let self, self.playerGeneration == generation,
              let item = self.player?.currentItem, !self.isScrubbing else { return }
        let total = item.duration.isNumeric ? item.duration.seconds : self.fallbackDuration
        self.update(time: time.seconds, duration: total)
      }
    }
    endObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: player.currentItem,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        guard let self, self.playerGeneration == generation else { return }
        self.handleEnded()
      }
    }
  }

  private func play() {
    guard let url = TiebaImageURL.normalized(src) else { return }
    ensurePlayer(url: url)
    TiebaAudioSession.activate()
    player?.playImmediately(atRate: Float(rate))
    isActive = true
    updatePlayIcon(playing: true)
    if let mediaToken {
      TiebaThreadMediaCoordinator.shared.activate(token: mediaToken)
    } else {
      TiebaThreadMediaCoordinator.shared.activate(key: mediaKey)
    }
    setNeedsLayout()
  }

  /// 图片查看器等模态关闭后恢复：仅模态打开时正在播的实例会走到这里。
  private func resumeFromModalIfNeeded() {
    guard !isActive, !src.isEmpty, window != nil,
          UIApplication.shared.applicationState == .active,
          TiebaThreadMediaCoordinator.shared.isVisible(key: mediaKey) else { return }
    play()
  }

  /// 行重配后不再显示语音时调用（隐藏不等于暂停）。
  func stopPlayback() {
    cancelDownload()
    pause()
  }

  private func pause() {
    player?.pause()
    isActive = false
    updatePlayIcon(playing: false)
    if let mediaToken {
      TiebaThreadMediaCoordinator.shared.deactivate(token: mediaToken)
    } else {
      TiebaThreadMediaCoordinator.shared.deactivate(key: mediaKey)
    }
    TiebaAudioSession.deactivateIfIdle()
    setNeedsLayout()
  }

  private func handleEnded() {
    player?.seek(to: .zero)
    pause()
    update(time: 0, duration: fallbackDuration)
  }

  private func teardown() {
    playerGeneration &+= 1
    if let timeObserver {
      player?.removeTimeObserver(timeObserver)
      self.timeObserver = nil
    }
    if let endObserver {
      NotificationCenter.default.removeObserver(endObserver)
      self.endObserver = nil
    }
    player?.pause()
    player = nil
  }

  private func updatePlayIcon(playing: Bool) {
    // 播放/暂停 glyph 统一走媒体 Token（扁圆品牌态 + 白/品牌可读）。
    playIcon.image = TiebaMediaVisual.symbolImage(
      TiebaMediaVisual.playbackSymbol(playing: playing, compactCircle: true),
      pointSize: TiebaMediaVisual.audioPlayGlyphPointSize,
      weight: .regular
    )
    // 无障碍落在真正可点的 actionButton 上（标题/时间/波形不再重复朗读）。
    actionButton.accessibilityLabel = "语音消息"
    actionButton.accessibilityHint = playing ? "暂停音频，长按可下载音频" : "播放音频，长按可下载音频"
    updateAccessibilityValue()
  }

  private func updateAccessibilityValue() {
    let timeText = timeLabel.text ?? ""
    guard !timeText.isEmpty else {
      actionButton.accessibilityValue = isActive ? "正在播放" : "已暂停"
      return
    }
    actionButton.accessibilityValue = isActive ? "\(timeText)，正在播放" : timeText
  }

  private func update(time: Double, duration: Double) {
    let total = duration > 0 ? duration : fallbackDuration
    let clampedTime = time.isFinite ? time : 0
    waveform.progress = total > 0 && total.isFinite
      ? min(max(clampedTime / total, 0), 1)
      : 0
    timeLabel.text = "\(TiebaAudioPillView.format(clampedTime)) / \(TiebaAudioPillView.format(total))"
    updateAccessibilityValue()
    setNeedsLayout()
  }

  private func cancelDownload() {
    downloadTask?.cancel()
    downloadTask = nil
  }

  private func download() {
    guard downloadTask == nil, let rawURL = TiebaImageURL.normalized(src) else { return }
    TiebaPhotoLibrary.sweepStaleTemporaryFilesIfNeeded()
    let source = TiebaNuke.secureURL(rawURL)
    let destination = FileManager.default.temporaryDirectory
      .appendingPathComponent("tieba-audio-\(UUID().uuidString).mp3")
    downloadTask = Task { [weak self] in
      do {
        try Task.checkCancellation()
        let fileURL = try await TiebaAudioDownloader.download(from: source, to: destination)
        guard let self, !Task.isCancelled else {
          try? FileManager.default.removeItem(at: fileURL)
          return
        }
        guard let presenter = TiebaViewHosts.viewController(for: self) else {
          try? FileManager.default.removeItem(at: fileURL)
          self.downloadTask = nil
          return
        }
        self.downloadTask = nil
        let presented = TiebaShareSheet.present(
          fileURL: fileURL,
          dialogTitle: "保存音频",
          from: presenter,
          sourceRect: self.surface.convert(self.surface.bounds, to: presenter.view)
        ) {
          // 分享面板关闭（成功/取消/失败）即清理临时文件。
          try? FileManager.default.removeItem(at: fileURL)
        }
        if !presented {
          try? FileManager.default.removeItem(at: fileURL)
        }
      } catch {
        try? FileManager.default.removeItem(at: destination)
        guard let self else { return }
        if !Task.isCancelled { self.downloadTask = nil }
        guard !Task.isCancelled, !TiebaAudioDownloader.isCancellation(error) else { return }
        TiebaSceneHaptics.fire("action-fail")
      }
    }
  }

  static func format(_ seconds: Double) -> String {
    guard seconds.isFinite else { return "00:00" }
    // 有限但超大的时长同样会在 Int(_:) 上溢出陷阱；钳到 Int32 上限内再转。
    let clamped = min(max(seconds.rounded(.down), 0), Double(Int32.max))
    let total = Int(clamped)
    return String(format: "%02d:%02d", total / 60, total % 60)
  }
}

/// 倍速小标签：视觉保持紧凑 34×22，命中区外扩到 44×44（不侵入被让出的右侧列）。
private final class TiebaAudioRateButton: UIButton {
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return false }
    let dx = max((TiebaMediaVisual.minimumHitTarget - bounds.width) / 2, 0)
    let dy = max((TiebaMediaVisual.minimumHitTarget - bounds.height) / 2, 0)
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }
}

// MARK: - 拖动定位的准入（下滑精调）

extension TiebaAudioPillView: UIGestureRecognizerDelegate {
  /// 只认横向拖动：竖向留给列表滚动（否则在列表里从语音条起手就滚不动列表）。
  /// override：UIView 自己就有这个方法（给挂在它身上的手势用），不是纯协议实现。
  ///
  /// [按上游改判据] 改前判**速度比大小** `|vx| > |vy|`（1:1）—— 斜着拖（比如 50°）也满足，
  /// 于是"想滚列表却在语音条上起手"会被语音条抢走。
  /// 改后照抄上游 DirectionalPanGestureRecognizer.swift:55-69 的**方向锁定**判据：
  ///   · 交叉轴 `|y| > 4.0 且 |y| > 2|x|` → 失败（这是竖向滚，别抢）；
  ///   · 主轴 `|x| > 2.0 且 2|y| < |x|` → 成立（这是横向拖，接管）。
  /// 关键差别是**比例从 1:1 收紧到 2:1**：45° 附近上下不确定时宁可失败。
  /// 手感变化：语音条的拖动定位**更"专一"** —— 只有横向意图明显时才吃手势，
  /// 斜向拖动回到列表滚动。（UIKit 的 pan 起判本身带 ~10pt 死区，所以这两个 2/4pt
  /// 下界在 shouldBegin 里恒满足，真正生效的是那条 2:1 比例 —— 行为与上游同向。）
  override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
    let translation = pan.translation(in: self)
    let absX = abs(translation.x)
    let absY = abs(translation.y)
    let axis = TiebaMotionSpec.Gesture.directionLockAxisThreshold
    let cross = TiebaMotionSpec.Gesture.directionLockCrossThreshold
    if absY > cross, absY > absX * 2.0 { return false }
    return absX > axis && absY * 2.0 < absX
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
  ) -> Bool {
    return true
  }
}
