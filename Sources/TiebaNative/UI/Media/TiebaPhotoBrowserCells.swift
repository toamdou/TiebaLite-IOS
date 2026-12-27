// 从 TiebaPhotoBrowser.swift 拆出（H10 千行文件拆分）：浏览器控制器 + 图片格 + 其扩展。
// 纯搬运：整类型逐字搬走。

import Accessibility
import JXPhotoBrowser
import Nuke
import UIKit

final class TiebaPhotoBrowserViewController: JXPhotoBrowserViewController {
  var onDismissed: (() -> Void)?
  var onWillDisappear: (() -> Void)?
  var onSafeAreaInsetsDidChange: ((UIEdgeInsets) -> Void)?
  /// 进场转场完成（进场黑底的撤除时机）。
  var onDidAppear: (() -> Void)?
  private var didReportDismiss = false
  private var dismissAfterPresentation = false

  /// 状态栏：旧查看器经 TiebaNative.setModalStatusBarHidden(true) 隐藏；
  /// 这里 VC 级直接接管（overFullScreen 需显式声明捕获状态栏外观）。
  override var prefersStatusBarHidden: Bool { true }
  override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }

  override func viewDidLoad() {
    super.viewDidLoad()
    modalPresentationCapturesStatusBarAppearance = true
    // 查看器、菜单和弹窗统一按深色显示。
    overrideUserInterfaceStyle = .dark
    // [按上游调参] 交互式下拉关闭的判据与收尾：Vendor 只留旋钮（它不能反向依赖本模块），
    // 值在这里从 TiebaMotionSpec 注入 —— 全仓手感参数只有一份出处。
    //   判据：速度 > 1000pt/s 或进度 > 0.2（上游 NavigationContainer.swift:285）；
    //   收尾：clamp(0.05…0.2, |距离/速度|)（上游 NavigationTransitionCoordinator.swift:333）；
    //   无速度时的归位弹簧用"关闭档" 5 / 900 / 124（上游 ResizableSheetComponent.swift:641）。
    dismissVelocityThreshold = TiebaMotionSpec.Transition.dismissVelocityThreshold
    dismissProgressThreshold = TiebaMotionSpec.Transition.dismissProgressThreshold
    dismissSettleDurationRange = TiebaMotionSpec.Transition.settleMinDuration ... TiebaMotionSpec.Transition.settleMaxDuration
    dismissSettleSpringDuration = TiebaAnimationDuration.springMass
    dismissSettleMass = TiebaMotionSpec.Spring.closeMass
    dismissSettleStiffness = TiebaMotionSpec.Spring.closeStiffness
    dismissSettleDamping = TiebaMotionSpec.Spring.closeDamping
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    onSafeAreaInsetsDidChange?(view.safeAreaInsets)
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    TiebaPerformanceCenter.shared.setScene(.photoViewer, owner: self, visible: true)
    onDidAppear?()
    if dismissAfterPresentation {
      dismissAfterPresentation = false
      DispatchQueue.main.async { [weak self] in self?.dismissSelf() }
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    TiebaPerformanceCenter.shared.setScene(.photoViewer, owner: self, visible: false)
    reportDismissIfNeeded()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    onWillDisappear?()
  }

  override func dismissSelf() {
    guard !isBeingDismissed, !didReportDismiss else { return }
    if isBeingPresented {
      dismissAfterPresentation = true
      return
    }
    guard presentedViewController == nil else {
      // JX 在超过关闭阈值后不自行回弹。弹窗抢占退出时通过公开开关复位拖动。
      if isDismissGestureEnabled {
        isDismissGestureEnabled = false
        isDismissGestureEnabled = true
      }
      return
    }
    if TiebaReduceMotion.isEnabled { transitionType = .none }
    super.dismissSelf()
  }

  override func dismiss(animated flag: Bool, completion: (() -> Void)?) {
    super.dismiss(animated: flag) { [weak self] in
      completion?()
      self?.reportDismissIfNeeded()
    }
  }

  private func reportDismissIfNeeded() {
    guard !didReportDismiss else { return }
    guard isBeingDismissed || presentingViewController == nil else { return }
    didReportDismiss = true
    onDismissed?()
  }
}

// MARK: - Cell（JXZoomImageCell 子类 + Nuke 两级加载 + 长按菜单）

final class TiebaPhotoBrowserImageCell: JXZoomImageCell {
  static let tiebaReuseIdentifier = "TiebaPhotoBrowserImageCell"
  /// 长图阅读模式的缩放上限（旧查看器为相对 fit 的 12 倍；4.3 迁移换算见 updateZoomLimitsForCurrentGeometry）。
  private static let longImageMaximumZoom: CGFloat = 12

  var onSingleTap: (() -> Void)?
  var onMenuAction: ((String) -> Void)?
  var onDismissInteractionChange: ((Bool) -> Void)?

  /// 加载中指示：44pt 深色中性片 + 系统转圈（比裸白圈在亮图上更清晰，不铺满整页）。
  private let loadingChip = UIView()
  private let spinner = UIActivityIndicatorView(style: .medium)
  /// 终态失败态：轻量深色提示片（图标/文案/重试），不铺满整页、不遮顶栏主操作。
  private let failureView = UIStackView()
  private let failureIconView = UIImageView()
  private let failureLabel = UILabel()
  private let retryButton = UIButton(type: .system)
  private var thumbTask: Task<Void, Never>?
  private var fullTask: Task<Void, Never>?
  private var retryWorkItem: DispatchWorkItem?
  private var generation = 0
  private var retryCount = 0
  private var fullImageReady = false
  private var appliedURL: URL?
  private(set) var displayedIndex: Int?
  /// 最近一次 configure 的参数：失败态点「重试」时按同一尺寸重新加载。
  private var currentItem: TiebaPhotoItem?
  private var currentTargetPixelSize: CGSize = .zero
  private var currentContainerSize: CGSize = .zero
  /// 当前页是否有原图档（决定长按菜单是否展示「保存原图」）。
  private var hasOrigin = false
  /// 当前页是否可切看原图（服务端 showOriginalBtn 且有独立原图档，且不在展示原图）。
  private var hasViewOriginal = false
  private var wantsLongFit = false
  private var longFitApplied = false
  private var isApplyingLongFit = false
  private var dismissInteraction = false
  private var deferredImage: (() -> Void)?
  private var pendingPosition: CGFloat?
  private var verticalRange: CGFloat {
    let inset = scrollView.adjustedContentInset
    return max(0, scrollView.contentSize.height + inset.top + inset.bottom - scrollView.bounds.height)
  }

  var readingPosition: CGFloat? {
    guard wantsLongFit, longFitApplied, verticalRange > 0 else { return pendingPosition }
    let offset = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
    return min(1, max(0, offset / verticalRange))
  }
  /// 上次长图 fit 对应的容器尺寸（框架在尺寸变化时把缩放回位，长图要按新宽重做）
  private var longFitBoundsSize: CGSize = .zero

  override init(frame: CGRect) {
    super.init(frame: frame)
    commonSetup()
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    commonSetup()
  }

  private func commonSetup() {
    if #available(iOS 18.0, *) {
      NotificationCenter.default.addObserver(
        self, selector: #selector(motionChanged),
        name: AccessibilitySettings.animatedImagesEnabledDidChangeNotification, object: nil)
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(motionChanged),
      name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    backgroundColor = .clear
    contentView.backgroundColor = .clear

    // 加载指示：单层深色小片（44×44，Radius.media=10）+ 白色系统转圈。
    loadingChip.backgroundColor = TiebaMediaVisual.stateChipSurface
    loadingChip.layer.cornerRadius = TiebaMediaVisual.mediaSurfaceRadius
    loadingChip.layer.cornerCurve = .continuous
    loadingChip.clipsToBounds = true
    loadingChip.isUserInteractionEnabled = false
    loadingChip.isHidden = true
    loadingChip.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(loadingChip)
    spinner.color = .white
    spinner.hidesWhenStopped = true
    spinner.translatesAutoresizingMaskIntoConstraints = false
    loadingChip.addSubview(spinner)
    NSLayoutConstraint.activate([
      loadingChip.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
      loadingChip.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      loadingChip.widthAnchor.constraint(equalToConstant: TiebaMediaVisual.minimumHitTarget),
      loadingChip.heightAnchor.constraint(equalToConstant: TiebaMediaVisual.minimumHitTarget),
      spinner.centerXAnchor.constraint(equalTo: loadingChip.centerXAnchor),
      spinner.centerYAnchor.constraint(equalTo: loadingChip.centerYAnchor),
    ])

    // 终态失败：不再只弹一条转瞬即逝的 toast，页内给出可点重试的轻量失败片
    // （单层深色中性面 + 图标/文案/重试；不整屏遮罩，顶栏关闭/保存/分享仍可点）。
    failureIconView.image = TiebaMediaVisual.symbolImage(
      "exclamationmark.triangle.fill", pointSize: 18, weight: .semibold
    )
    failureIconView.tintColor = TiebaMediaVisual.secondaryGlyph
    failureIconView.contentMode = .scaleAspectFit
    failureIconView.isAccessibilityElement = false
    failureLabel.text = "图片加载失败"
    failureLabel.textColor = TiebaMediaVisual.glyph
    failureLabel.font = TiebaMediaVisual.cappedUIFont(
      size: TiebaDesignSystem.Typography.body,
      weight: .medium,
      textStyle: .callout,
      maximumPointSize: 22
    )
    failureLabel.adjustsFontForContentSizeCategory = true
    failureLabel.numberOfLines = 0
    failureLabel.textAlignment = .center
    failureLabel.accessibilityTraits = .staticText
    var retryConfig = UIButton.Configuration.filled()
    retryConfig.title = "重试"
    retryConfig.image = TiebaMediaVisual.symbolImage(
      "arrow.clockwise", pointSize: 14, weight: .semibold
    )
    retryConfig.imagePadding = TiebaDesignSystem.Space.xs
    retryConfig.baseForegroundColor = TiebaMediaVisual.glyph
    retryConfig.baseBackgroundColor = TiebaMediaVisual.controlSurface
    retryConfig.cornerStyle = .fixed
    retryConfig.background.cornerRadius = TiebaMediaVisual.controlRadius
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
    retryButton.accessibilityLabel = "重新加载图片"
    retryButton.accessibilityHint = "重新加载当前图片"
    retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
    failureView.axis = .vertical
    failureView.alignment = .center
    failureView.spacing = TiebaDesignSystem.Space.ms
    failureView.isLayoutMarginsRelativeArrangement = true
    failureView.directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.m,
      leading: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.m,
      trailing: TiebaDesignSystem.Space.m
    )
    failureView.backgroundColor = TiebaMediaVisual.overlaySurfaceStrong
    failureView.layer.cornerRadius = TiebaMediaVisual.mediaSurfaceRadius
    failureView.layer.cornerCurve = .continuous
    failureView.clipsToBounds = true
    failureView.isHidden = true
    failureView.translatesAutoresizingMaskIntoConstraints = false
    failureView.addArrangedSubview(failureIconView)
    failureView.addArrangedSubview(failureLabel)
    failureView.addArrangedSubview(retryButton)
    contentView.addSubview(failureView)
    NSLayoutConstraint.activate([
      failureView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
      failureView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      failureView.leadingAnchor.constraint(
        greaterThanOrEqualTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.l),
      failureView.trailingAnchor.constraint(
        lessThanOrEqualTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.l),
      failureView.widthAnchor.constraint(lessThanOrEqualToConstant: 280),
      retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: TiebaMediaVisual.minimumHitTarget),
      retryButton.widthAnchor.constraint(greaterThanOrEqualToConstant: TiebaMediaVisual.minimumHitTarget),
    ])
    // 长按菜单挂整个 Cell（页面铺满，任意位置长按都出菜单；与旧查看器
    // TiebaPhotoContextMenu(previewEnabled:false) 的交互范围一致）。
    addInteraction(UIContextMenuInteraction(delegate: self))

    // 单击：框架那只 singleTapGesture 是裸 UITapGestureRecognizer（按住多久都算 tap，
    // 长按菜单弹出后抬手会再触发一次 → chrome 闪一下）。这里禁用框架那只，改用
    // TiebaQuickTapGestureRecognizer（≤0.15s、位移 ≤10pt、不吞触摸；双击仍归框架
    // doubleTapGesture 管缩放，require(toFail:) 让本件先等双击窗口过去）。
    // 单击语义不变：onTap → onSingleTap?()（切 chrome 显隐，不是关闭）。
    singleTapGesture.isEnabled = false
    // 只在 UIKit 结算双击失败依赖后触发。onTap 会在 touchesEnded 内提前执行。
    let singleTap = TiebaQuickTapGestureRecognizer(target: self, action: #selector(quickTapRecognized))
    singleTap.require(toFail: doubleTapGesture)
    scrollView.addGestureRecognizer(singleTap)
  }

  @objc private func quickTapRecognized() {
    guard acceptsImageGesture else { return }
    onSingleTap?()
  }

  private var acceptsImageGesture: Bool {
    !dismissInteraction && !isInSizeTransition && !scrollView.isZooming
      && !scrollView.isZoomBouncing && !scrollView.isDragging && !scrollView.isDecelerating
      && appliedURL != nil && window != nil
  }

  override func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
    guard acceptsImageGesture, imageView.image != nil, gesture.state == .ended else { return }
    super.handleDoubleTap(gesture)
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    // 图片浏览器 cell 的 imageView 是框架的 JXObservedImageView（非 TiebaGIFImageView），
    // 进出窗口/翻页后由这里补一次合并可见性刷新；无活跃 GIF 源时零开销。
    if gifPlayer.hasActiveSource {
      TiebaGIFVisibilityCenter.shared.noteViewportChanged()
    }
  }

  override func prepareForReuse() {
    pendingPosition = nil
    dismissInteraction = false
    isInSizeTransition = false
    super.prepareForReuse()
    cancelLoading()
    generation += 1
    appliedURL = nil
    retryCount = 0
    fullImageReady = false
    hasOrigin = false
    hasViewOriginal = false
    wantsLongFit = false
    longFitApplied = false
    stopLoadingIndicator()
    hideFailure()
  }

  // MARK: 配置 / 加载

  func configure(
    item: TiebaPhotoItem,
    index: Int,
    totalCount: Int = 1,
    targetPixelSize: CGSize,
    containerSize: CGSize,
    readingPosition: CGFloat? = nil,
    seedImage: UIImage? = nil
  ) {
    updateAccessibility(index: index, totalCount: totalCount, item: item)
    guard appliedURL != item.url || displayedIndex != index else { return }
    deferredImage = nil
    displayedIndex = index
    appliedURL = item.url
    pendingPosition = readingPosition
    currentItem = item
    currentTargetPixelSize = targetPixelSize
    currentContainerSize = containerSize
    hideFailure()
    hasOrigin = item.originUrl != nil
    hasViewOriginal = item.canViewOriginal && item.originUrl != nil
    generation += 1
    let generation = self.generation
    retryCount = 0
    fullImageReady = false
    longFitApplied = false
    retryWorkItem?.cancel()
    retryWorkItem = nil
    thumbTask?.cancel()
    fullTask?.cancel()
    stopGIFPlayback()
    // 首帧来源（12-03 与转场源对齐）：优先 Nuke 内存缓存里的**展示档**——它既是
    // 转场终点，也是 installSourceThumbnail 喂给转场的那张位图（同一 request、同一
    // 实例），二次点开/预取命中时整条链路一帧都不换图，自然不会闪出裁切缩略图。
    // 缓存未命中才用转场起手的 seedImage（列表位图，displayProcessor 已保证是完整构图）。
    let displayRequest = TiebaPhotoBrowserImageLoader.request(
      item,
      pixelSize: targetPixelSize,
      containerSize: containerSize
    )
    let cachedDisplay = TiebaNuke.pipeline.cache[displayRequest]
    // seedImage = 转场起手那张位图（缩放动画结束时屏幕上就是它）。先垫上，
    // 落地那一帧与动画最后一帧逐像素一致：不会出现"落进黑底、过一会才冒出来"。
    imageView.image = cachedDisplay?.image ?? seedImage
    // 大图还没到，但接口给了真实宽高：先把几何摆成"它最终会占的矩形"，
    // 进入转场才能拿到正确终点（否则只能按缩略图长宽比猜，落地再跳一下）。
    contentSizeHint = item.width > 0 && item.height > 0
      ? CGSize(width: item.width, height: item.height)
      : nil
    wantsLongFit = item.isLongImage(in: containerSize)
    if wantsLongFit { imageView.accessibilityLabel = (imageView.accessibilityLabel ?? "图片") + "，长图" }
    adjustImageViewFrame()
    scrollView.setZoomScale(scrollView.minimumZoomScale, animated: false)
    stopLoadingIndicator()

    // 展示档已在内存缓存里（二次进入 / 预取命中）：它就是转场终点，落地时已经是
    // 最终那张位图 —— 放大动画结束时不会再"缩略图突然换成大图"。缓存未命中才走
    // 下面的两级加载（先缩略图后大图）。
    if let cachedDisplay {
      apply(container: cachedDisplay, isThumb: false, isGif: false, generation: generation)
    }

    if cachedDisplay != nil {
      // 命中展示档：缩略图这一级直接跳过（apply(isThumb:) 也会被 fullImageReady 挡住，
      // 跑了只是白下载一次缩略图）。
    } else {
      // 有 thumbUrl 时旧实现只加载缩略图、不转 spinner：缩略图慢/失败期间整屏纯黑，
      // 看起来像"约 1s 后图片才突然出现"。只有已有垫图（转场 seedImage）才不转圈。
      if imageView.image == nil { startLoadingIndicator() }
      if imageView.image == nil,
         let thumbRequest = TiebaPhotoBrowserImageLoader.thumbRequest(item.thumbUrl, pixelSize: targetPixelSize) {
        thumbTask = Task { [weak self] in
          guard let container = try? await TiebaPhotoBrowserImageLoader.load(thumbRequest, isGif: false) else {
            return
          }
          DispatchQueue.main.async {
            self?.apply(container: container, isThumb: true, isGif: false, generation: generation)
          }
        }
      }
    }
    loadFull(
      item: item,
      targetPixelSize: targetPixelSize,
      containerSize: containerSize,
      generation: generation
    )
  }

  /// 读屏：整格是一张图（标签含页序），长按菜单改为自定义动作，VoiceOver 可达。
  private func updateAccessibility(index: Int, totalCount: Int, item: TiebaPhotoItem) {
    imageView.isAccessibilityElement = true
    imageView.accessibilityTraits = .image
    imageView.accessibilityLabel = totalCount > 1
      ? "第 \(index + 1) 张图片，共 \(totalCount) 张"
      : "图片"
    let showsOrigin = item.originUrl != nil
    let showsViewOriginal = item.canViewOriginal && item.originUrl != nil
    imageView.accessibilityCustomActions = TiebaPhotoBrowserSession.menuActions
      .filter { spec in
        switch spec.action {
        case .saveOriginal: return showsOrigin
        case .viewOriginal: return showsViewOriginal
        case .save, .share: return true
        }
      }
      .map { spec in
        UIAccessibilityCustomAction(name: spec.title) { [weak self] _ in
          guard let self else { return false }
          self.onMenuAction?(spec.action.rawValue)
          return true
        }
      }
  }

  func cancelLoading() {
    deferredImage = nil
    displayedIndex = nil
    imageView.layer.removeAnimation(forKey: "contents")
    // 离屏/复用必须让代次失效并撤掉待触发的重试：否则失败页 0.4s/1.2s 后还会在后台重发请求。
    generation += 1
    retryWorkItem?.cancel()
    retryWorkItem = nil
    thumbTask?.cancel()
    fullTask?.cancel()
    thumbTask = nil
    fullTask = nil
    // 允许离屏后再次进入同一页时重新走 configure（否则 guard appliedURL 会直接返回）。
    appliedURL = nil
    hideFailure()
    stopLoadingIndicator()
    stopGIFPlayback()
  }

  private func startLoadingIndicator() {
    loadingChip.isHidden = false
    imageView.accessibilityValue = "正在加载"
    if !spinner.isAnimating { spinner.startAnimating() }
  }

  private func stopLoadingIndicator() {
    if spinner.isAnimating { spinner.stopAnimating() }
    loadingChip.isHidden = true
    imageView.accessibilityValue = nil
  }

  private func hideFailure() {
    failureView.isHidden = true
  }

  private func showFailure() {
    stopLoadingIndicator()
    failureView.isHidden = false
    contentView.bringSubviewToFront(failureView)
    // 终态把读屏焦点带到失败说明（其下紧跟可点的「重试」），不留在空图上。
    if tiebaIsVisibleInWindow {
      UIAccessibility.post(notification: .layoutChanged, argument: failureLabel)
    }
  }

  @objc private func retryTapped() {
    guard let item = currentItem else { return }
    TiebaSceneHaptics.fire("press")
    hideFailure()
    retryWorkItem?.cancel()
    retryWorkItem = nil
    thumbTask?.cancel()
    fullTask?.cancel()
    retryCount = 0
    fullImageReady = false
    generation += 1
    let generation = self.generation
    startLoadingIndicator()
    loadFull(
      item: item,
      targetPixelSize: currentTargetPixelSize,
      containerSize: currentContainerSize,
      generation: generation
    )
  }

  private func loadFull(
    item: TiebaPhotoItem,
    targetPixelSize: CGSize,
    containerSize: CGSize,
    generation: Int
  ) {
    let onPreview = makePreviewHandler(generation: generation)
    fullTask = Task { [weak self] in
      do {
        let displayURL = TiebaNuke.secureURL(item.url)
        let candidates = TiebaPhotoBrowserImageLoader.gifProbeCandidates(item)
        let displayRequest = TiebaPhotoBrowserImageLoader.request(
          item,
          pixelSize: targetPixelSize,
          containerSize: containerSize
        )
        let displayIsCandidate = candidates.contains { candidate in
          guard let url = candidate.map(TiebaNuke.secureURL) else { return false }
          return url == displayURL
        }
        let cachedDecision = await TiebaPhotoBrowserImageLoader.cachedGIFDecisionAsync(candidates)
        let gifURL: URL?
        if cachedDecision.done {
          // 缓存原始字节已经能回答 GIF 判定：不发 HEAD。
          gifURL = cachedDecision.gifURL
        } else if !displayIsCandidate {
          // 有独立动图档：显示档（静态首帧）与动图 HEAD 并行；命中动图时显示档正好当垫图。
          let displayTask = Task {
            try await TiebaPhotoBrowserImageLoader.load(
              displayRequest,
              isGif: false,
              onPreview: onPreview
            )
          }
          let probed = await withTaskCancellationHandler {
            await TiebaNuke.firstGIFURL(among: candidates)
          } onCancel: {
            displayTask.cancel()
          }
          if Task.isCancelled {
            displayTask.cancel()
            return
          }
          if let probed {
            let base = await withTaskCancellationHandler {
              try? await displayTask.value
            } onCancel: {
              displayTask.cancel()
            }
            if let base {
              DispatchQueue.main.async {
                self?.apply(container: base, isThumb: true, isGif: false, generation: generation)
              }
            }
            try Task.checkCancellation()
            let gifContainer = try await TiebaPhotoBrowserImageLoader.load(
              ImageRequest(url: probed),
              isGif: true
            )
            DispatchQueue.main.async {
              self?.apply(
                container: gifContainer,
                isThumb: false,
                isGif: true,
                generation: generation,
                gifIdentity: probed.absoluteString
              )
            }
            return
          }
          let container = try await withTaskCancellationHandler {
            try await displayTask.value
          } onCancel: {
            displayTask.cancel()
          }
          DispatchQueue.main.async {
            self?.apply(container: container, isThumb: false, isGif: false, generation: generation)
          }
          return
        } else {
          // 显示档本身就是候选（无独立动图档）：必须先探测，确认不是动图再下显示档。
          gifURL = await TiebaNuke.firstGIFURL(among: candidates)
        }
        if let gifURL {
          if gifURL != displayURL,
             await TiebaPhotoBrowserImageLoader.cachedGIFStateAsync(for: displayURL) != true {
            // 动图档不是屏幕上那张：先把显示档当垫图上屏（与旧行为一致，不白屏）。
            let baseRequest = TiebaPhotoBrowserImageLoader.request(
              item,
              pixelSize: targetPixelSize,
              containerSize: containerSize
            )
            if let baseContainer = try? await TiebaPhotoBrowserImageLoader.load(baseRequest, isGif: false) {
              DispatchQueue.main.async {
                self?.apply(container: baseContainer, isThumb: true, isGif: false, generation: generation)
              }
            }
          }
          try Task.checkCancellation()
          // 播放档必须**无处理器**下载：处理器只换首帧位图（多帧仍在原始字节里，见 load 的约束）。
          let gifContainer = try await TiebaPhotoBrowserImageLoader.load(
            ImageRequest(url: gifURL),
            isGif: true
          )
          DispatchQueue.main.async {
            self?.apply(
              container: gifContainer,
              isThumb: false,
              isGif: true,
              generation: generation,
              gifIdentity: gifURL.absoluteString
            )
          }
          return
        }
        // 展示请求走唯一工厂（与预取同一个）：处理器按 item 比例 + 展示框算 —— 普通图 fit、
        // 长图 fill（见 N1 修复注释），两边同参数 ⇒ 内存缓存同键，预取才真的省下一次解码。
        let container = try await TiebaPhotoBrowserImageLoader.load(
          displayRequest,
          isGif: false,
          onPreview: onPreview
        )
        DispatchQueue.main.async {
          self?.apply(container: container, isThumb: false, isGif: false, generation: generation)
        }
      } catch {
        let cancelled = TiebaPhotoBrowserImageLoader.isCancellation(error) || Task.isCancelled
        let transient = TiebaPhotoBrowserImageLoader.isTransientFailure(error)
        DispatchQueue.main.async {
          self?.handleFullImageFailure(
            item: item,
            targetPixelSize: targetPixelSize,
            containerSize: containerSize,
            generation: generation,
            cancelled: cancelled,
            transient: transient
          )
        }
      }
    }
  }

  private func makePreviewHandler(generation: Int) -> @Sendable (ImageContainer) -> Void {
    { [weak self] container in
      DispatchQueue.main.async {
        self?.applyPreview(container: container, generation: generation)
      }
    }
  }

  /// 渐进预览只更新画面，不标记 fullImageReady（终图仍由 apply 落位/播 GIF）。
  private func applyPreview(container: ImageContainer, generation: Int) {
    guard generation == self.generation, !fullImageReady, !dismissInteraction,
          !scrollView.isZooming, !scrollView.isDragging else { return }
    if TiebaNuke.isGIFContainer(container) { return }
    imageView.image = container.image
  }

  /// 瞬态网络错误退避重试（0.4s / 1.2s + 抖动），永久错误（404/解码失败/无效数据）
  /// 立即失败；取消类错误静默退出。
  private func handleFullImageFailure(
    item: TiebaPhotoItem,
    targetPixelSize: CGSize,
    containerSize: CGSize,
    generation: Int,
    cancelled: Bool,
    transient: Bool
  ) {
    guard generation == self.generation else { return }
    if cancelled { return }
    guard transient else {
      retryWorkItem?.cancel()
      retryWorkItem = nil
      showFailure()
      return
    }
    retryCount += 1
    guard retryCount <= 2 else {
      retryWorkItem?.cancel()
      retryWorkItem = nil
      showFailure()
      return
    }
    let baseDelay: TimeInterval = retryCount == 1 ? 0.4 : 1.2
    let delay = baseDelay * Double.random(in: 0.85...1.15)
    retryWorkItem?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, generation == self.generation else { return }
      self.retryWorkItem = nil
      guard self.window != nil else {
        // 离屏时不发请求；清掉 appliedURL，下次回到屏幕走 willDisplay 的 configure 重载。
        self.appliedURL = nil
        return
      }
      self.loadFull(
        item: item,
        targetPixelSize: targetPixelSize,
        containerSize: containerSize,
        generation: generation
      )
    }
    retryWorkItem = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }

  // MARK: GIF 播放（原生 ImageIO 播放器；图片浏览器已不认识 GIF，播放职责在宿主这里）

  /// 逐帧播放器。每个查看页一个实例：换页/取消时 recycle() **真释放**帧缓存。
  private let gifPlayer = TiebaGIFPlayer()
  var onGIFChanged: (() -> Void)?
  private(set) var gifPlaying: Bool?
  private var manualGIF = false

  func setGIFActive(_ active: Bool) {
    guard let gifPlaying else { return }
    gifPlayer.setViewerPlayback(active && gifPlaying, manual: manualGIF)
  }

  func toggleGIF() {
    guard let playing = gifPlaying else { return }
    manualGIF = !playing
    gifPlaying = !playing
    onGIFChanged?()
  }

  @objc private func motionChanged() {
    guard gifPlaying != nil, !TiebaGIFPauseGate.allowsAutoplay else { return }
    manualGIF = false
    gifPlaying = false
    onGIFChanged?()
  }

  /// 播放当前页的 GIF。帧尺寸**只降不升**（资源纪律）：目标 = min(展示像素, 源像素)。
  /// 源像素就是显示分辨率上限，重采样到更大只是白占内存；大图 GIF 随之按屏幕尺寸降采样。
  /// 缓冲窗 8 → 峰值内存 = 单帧 × 8。播放期间打开 suppressImageChangeForAnimation，
  /// 挡住每帧 image 赋值触发的布局重算。
  ///
  /// [修复 2026-10-06] 目标尺寸的单位是**像素**，不是点：TiebaGIFSource.resizedFrame 用
  /// format.scale = 1 出图（帧位图的像素数 = targetSize，见 TiebaGIFPlayer 里那条同名注释）。
  /// 这里原来传的是视图**点数**、再被 cg.width / scale 砍一刀 ⇒ 帧位图只有屏幕像素密度的
  /// 1/3（实测：240×240 的动图被解成 80×80，再铺满 1179px 宽的屏幕 = 14.7 倍放大），
  /// 而同位置的静态首帧是原生的 240×240（Nuke 不套处理器、不放大 = 4.9 倍放大）——
  /// 用户报的「点进去大图模式很糊」就是这 3 倍线性差（Gifu 时代查看器 shouldResizeFrames
  /// = false 走原生帧，换自研播放器时按点渲染才引入）。静态图解码档一字未动。
  /// 改后：目标 = 展示像素（视图点数 × 屏幕 scale），上界仍是源像素（只降不升）。
  private func startGIFPlayback(data: Data, identity: String?) {
    gifPlayer.onViewerFinished = { [weak self] in
      self?.gifPlaying = false
      self?.onGIFChanged?()
    }
    let view = self.imageView
    let scale = self.traitCollection.displayScale > 0 ? self.traitCollection.displayScale : 3
    var target = CGSize(width: view.bounds.width * scale, height: view.bounds.height * scale)
    if let cg = view.image?.cgImage, cg.width > 1, cg.height > 1 {
      target.width = min(target.width, CGFloat(cg.width))
      target.height = min(target.height, CGFloat(cg.height))
    }
    // 只有真的播起来了才抑制回调：数据不是 GIF 时保持正常布局链路。
    self.suppressImageChangeForAnimation = self.gifPlayer.play(
      data: data,
      into: view,
      targetSize: target,
      contentMode: .scaleAspectFit,
      frameBufferSize: 8,
      // [修复 R3-3] 这一帧刚由 Nuke 解好并上屏（见 apply 里 imageView.image = container.image），
      // 传给播放器当第 0 帧：省掉对同一张 GIF 的第二次首帧解码（大图首帧可达数百毫秒）。
      firstFrame: view.image,
      identity: identity
    )
    if suppressImageChangeForAnimation {
      if gifPlaying == nil { gifPlaying = TiebaGIFPauseGate.allowsAutoplay }
      setGIFActive(false)
      onGIFChanged?()
    }
  }

  /// 停止播放并真释放帧缓存、恢复布局钩子（换页/取消/复用共用）。
  private func stopGIFPlayback() {
    gifPlaying = nil
    manualGIF = false
    self.suppressImageChangeForAnimation = false
    self.gifPlayer.recycle()
  }

  /// - parameter gifIdentity: 动图档的稳定身份（08-08 的共享池键）。同一条 GIF 在
  ///   查看器与列表行里同时出现时共用一份解码帧；缩略图路径传 nil（不播）。
  private func apply(
    container: ImageContainer,
    isThumb: Bool,
    isGif: Bool,
    generation: Int,
    gifIdentity: String? = nil
  ) {
    guard generation == self.generation else { return }
    // 大图已到后缩略图任务迟到：不覆盖（保持清晰）。
    if isThumb && fullImageReady { return }
    // 拖动和回弹期间锁定当前构图，终图优先于迟到的缩略图。
    if dismissInteraction {
      if !isThumb || deferredImage == nil {
        deferredImage = { [weak self] in
          self?.apply(container: container, isThumb: isThumb, isGif: isGif,
                      generation: generation, gifIdentity: gifIdentity)
        }
      }
      return
    }
    if !isThumb, !fullImageReady {
      pendingPosition = readingPosition ?? pendingPosition
      let size = container.image.size
      if size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 {
        wantsLongFit = size.height / size.width > 1.3 * bounds.height / bounds.width
      }
    }
    // 首帧静态底走正常赋值（触发一次 JX 布局，长图 fit 依赖首帧尺寸）；
    // 随后的动画帧由 TiebaGIFPlayer 逐帧写入 imageView，播放期间由
    // suppressImageChangeForAnimation 挡住每帧一次的布局重算。
    //
    // 垫图 → 大图这一下是**换一张位图**（分辨率、有时连比例都不同）。硬赋值就是
    // 用户看到的"缩略图放大后突然变成完整大图"：转场刚落地还在看图，半帧之内
    // 整张内容被替换。改成 0.22s 交叉淡入，替换发生在两帧之间而不是一帧之内。
    // 不套动画的四种情形：垫图本身 / 之前是空的（没什么可淡）/ 同一实例 /
    // Reduce Motion / 动图（紧接着就由播放器逐帧写图，淡入没有意义且会和帧写抢图）。
    let isAnimated = isGif || TiebaNuke.isGIFContainer(container)
    // 缩略图可能已经裁过，交叉淡化会在长图或全景上同时露出两套构图。
    imageView.image = container.image
    if isThumb { return }
    let wasFullImageReady = fullImageReady
    fullImageReady = true
    // 长图首帧可能是列表裁切的 seed/缩略图：若它在真图到达前就套过 fit-width，
    // 这里必须允许按真图比例重算一次（否则 guard !longFitApplied 会永久跳过）。
    // 只在缩略图 → 真图这一次切换时重置；同一张真图的重复 apply 不能把用户缩放/位置打回原形。
    if !wasFullImageReady {
      longFitApplied = false
    }
    stopLoadingIndicator()
    hideFailure()
    // [修复] 不再只看 isGif 标志：字节嗅探才是权威判定（服务端对 GIF 无元数据标记）。
    if isAnimated, let data = container.data {
      // identity 尽量用动图档 URL；命中展示档缓存等缺省路径回退当前页 URL，保证稳定资源身份。
      let resolvedIdentity = gifIdentity ?? currentItem?.url.absoluteString
      startGIFPlayback(data: data, identity: resolvedIdentity)
    }
    // 大图落位后再套长图阅读模式（需要真实像素比例算 fit-width）。
    setNeedsLayout()
    applyLongImageFitIfNeeded()
  }

  // MARK: 长图阅读模式

  /// 4.3 缩放基准改为：1 倍 = 等比例铺满（aspectFill），minimumZoomScale = 完整适配（aspectFit）。
  /// 本仓旧查看器的缩放域 1~5、双击 3x 都是相对「完整适配」而言的；按 4.3 迁移指南换算成
  /// `k * minimumZoomScale`。长图的基础铺满本身就是 fit-width：旧 `maximumZoomScale`/
  /// 双击倍率同样按旧 fit 基准换算，并保证初始 fit-width(=1) 一定可达。
  private func updateZoomLimitsForCurrentGeometry() {
    let minimum = scrollView.minimumZoomScale > 0 ? scrollView.minimumZoomScale : 1
    doubleTapZoomScale = 3.0 * minimum
    if wantsLongFit {
      let legacyMaximum = min(max(5.0, 1.0 / minimum), Self.longImageMaximumZoom) * minimum
      scrollView.maximumZoomScale = max(1.0, legacyMaximum)
    } else {
      scrollView.maximumZoomScale = 5.0 * minimum
    }
    if scrollView.zoomScale > scrollView.maximumZoomScale {
      scrollView.setZoomScale(scrollView.maximumZoomScale, animated: false)
    }
  }

  override func adjustImageViewFrame() {
    super.adjustImageViewFrame()
    updateZoomLimitsForCurrentGeometry()
  }

  /// 长图 = 进入即 fit-width（旧 LongImageView：宽=屏宽、单指上下读完）。
  /// 4.3 的铺满基准对长图而言恰好就是 fit-width（zoomScale == 1），完整适配为 minimumZoomScale；
  /// 大图落位后把缩放定位到 1、偏移贴顶。长图页关闭声明见 allowsDismissWhileZoomed。
  private func applyLongImageFitIfNeeded() {
    guard wantsLongFit, !longFitApplied, !isApplyingLongFit, !isInSizeTransition, !dismissInteraction,
          let image = imageView.image, image.size.width > 1, image.size.height > 1,
          bounds.width > 1, bounds.height > 1 else { return }
    longFitApplied = true
    isApplyingLongFit = true
    defer { isApplyingLongFit = false }

    updateZoomLimitsForCurrentGeometry()
    scrollView.setZoomScale(1, animated: false)
    scrollView.contentOffset = CGPoint(
      x: -scrollView.adjustedContentInset.left,
      y: -scrollView.adjustedContentInset.top + (pendingPosition ?? 0) * verticalRange
    )
    if fullImageReady { pendingPosition = nil }
  }

  /// 4.3.1 的尺寸过渡会先把缩放重置回 minimumZoomScale；过渡期间不抢跑 applyLongImageFit，
  /// 等 finishSizeTransition 完成后再按新容器尺寸重做 fit-width。
  private var isInSizeTransition = false

  override func prepareForSizeTransition() {
    pendingPosition = readingPosition
    isInSizeTransition = true
    super.prepareForSizeTransition()
  }

  override func finishSizeTransition() {
    super.finishSizeTransition()
    isInSizeTransition = false
    if let size = imageView.image?.size, size.width > 0, bounds.width > 0, bounds.height > 0 {
      wantsLongFit = size.height / size.width > 1.3 * bounds.height / bounds.width
    }
    longFitBoundsSize = bounds.size
    longFitApplied = false
    applyLongImageFitIfNeeded()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    // 旋转/分屏/翻页布局变化后重新结算 GIF 真实可见比例（事件驱动、下一拍合并一次）。
    if gifPlayer.hasActiveSource {
      TiebaGIFVisibilityCenter.shared.noteViewportChanged()
    }
    guard !isInSizeTransition else { return }
    // 旋转 / 分屏改宽后容器尺寸变了：框架把缩放回位到 minimum，长图要按新宽重做 fit-width，
    // 否则会退回完整适配（1024pt 宽的页面上长图缩成一条）。
    if bounds.size != longFitBoundsSize {
      longFitBoundsSize = bounds.size
      longFitApplied = false
    }
    if wantsLongFit && !longFitApplied {
      applyLongImageFitIfNeeded()
    }
  }

  // MARK: 手势回调（覆写框架行为，保持旧查看器交互）

  /// 单击 = 显隐 chrome（旧查看器 toggleUI）；框架默认是关闭浏览器，
  /// 这里按"保持现有交互"覆写。如需回到框架默认（iOS Photos 单击关闭），
  /// 删掉本覆写即可。
  override func handleSingleTap(_ gesture: UITapGestureRecognizer) {
    if gesture.state == .ended { quickTapRecognized() }
  }

  /// 长图阅读模式（fit-width）允许"缩放态 + 贴顶下拉"退出：那一页整图就是"读"，贴顶下拉除了退出
  /// 没有别的含义。框架守卫默认对缩放态一律拒绝（JXPhotoBrowserViewController 的 isZoomed 分支），
  /// 于是长图只能点关闭按钮退出（文件头缺口 4）。普通图恒 false（继承默认）：缩放态拖拽应当平移已放大的图。
  /// 取的是**配置意图** wantsLongFit（configure 时按长宽比算出的），不是"是否已应用 fit"，首帧守卫即正确。
  /// ⚠️ 必须在 Cell 上覆写：框架读的是 photoCell（JXZoomImageCell），不是 VC。
  override var allowsDismissWhileZoomed: Bool { wantsLongFit && scrollView.zoomScale <= 1.001 }

  override func photoBrowserDismissInteractionDidChange(isInteracting: Bool) {
    dismissInteraction = isInteracting
    super.photoBrowserDismissInteractionDidChange(isInteracting: isInteracting)
    if !isInteracting {
      let pending = deferredImage
      deferredImage = nil
      pending?()
      applyLongImageFitIfNeeded()
    }
    onDismissInteractionChange?(isInteracting)
  }
}

// MARK: - 长按菜单（UIContextMenuInteraction + UIMenu，同 TiebaPhotoContextMenuView）

extension TiebaPhotoBrowserImageCell: UIContextMenuInteractionDelegate {
  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configurationForMenuAtLocation location: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard acceptsImageGesture, imageView.image != nil, !failureView.frame.contains(location) || failureView.isHidden else { return nil }
    let token = generation
    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
      // 原图档缺失时不展示「保存原图」；「查看原图」还要服务端 showOriginalBtn
      // 且该页当前没在展示原图（已在展示时切档会把该项摘掉，对齐旧实现）。
      let showsOrigin = self?.hasOrigin ?? false
      let showsViewOriginal = self?.hasViewOriginal ?? false
      let children = TiebaPhotoBrowserSession.menuActions
        .filter { spec in
          switch spec.action {
          case .saveOriginal: return showsOrigin
          case .viewOriginal: return showsViewOriginal
          case .save, .share: return true
          }
        }
        .map { spec in
          UIAction(title: spec.title, image: UIImage(systemName: spec.icon)) { [weak self] _ in
            guard self?.generation == token else { return }
            self?.onMenuAction?(spec.action.rawValue)
          }
        }
      return UIMenu(children: children)
    }
  }

  /// 无预览：页面本身已是大图（同 TiebaPhotoContextMenuView previewEnabled=false
  /// 的分支）；返回 nil 让系统把菜单直接弹在长按位置。
  /// ⚠️ iOS 16 起旧名 previewForHighlightingMenuWithConfiguration 已废弃并
  /// 换成 configuration:highlightPreview… 形态（UIContextMenuInteraction.h:123/
  /// 132/167/179）：只实现旧名会静默不生效（连带 TiebaPhotoContextMenuView.swift
  /// :112-118 的同名旧实现同样没被系统调用，属既有隐患）。
  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configuration: UIContextMenuConfiguration,
    highlightPreviewForItemWithIdentifier identifier: any NSCopying
  ) -> UITargetedPreview? {
    nil
  }

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configuration: UIContextMenuConfiguration,
    dismissalPreviewForItemWithIdentifier identifier: any NSCopying
  ) -> UITargetedPreview? {
    nil
  }
}
