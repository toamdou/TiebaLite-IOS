// 从 TiebaFeedRowMotionViews.swift 拆出（按类型分文件，纯搬运、整类型逐字搬走）。

import UIKit
import Nuke
import NukeExtensions

// MARK: - 媒体单元（单图 / 图片带一格 / 视频 poster 共用）

// 访问级 private → internal（H10 拆分，Lead 裁决 B）：final 被留在 TiebaFeedRowView.swift 的主类 TiebaFeedRowView 引用，
// 拆分后跨文件 private 不可见；只放宽这一处，其余成员访问级不动。
final class TiebaFeedRowMediaItemView: UIView {
  // TiebaGIFImageView：GIF 档由 UI/Media/TiebaGIFPlayer 逐帧渲染，静态档当普通 UIImageView 用。
  // 行视图这里只创建、不播放：列表卡片显示的是服务端下发的**静态档**（GIF 三档口径见 TiebaNuke），
  // 真正播放在进帖/查看器里发生；所以这个 player 只有在别处调用 play 时才会启表。
  private let imageView = TiebaGIFImageView()
  /// 加载中占位：与骨架屏同一套浅灰底 + 纯合成扫光（受 Reduce Motion / 甩动闸门治理），
  /// 代替原先一整块平灰圆角块；图落地/失败即收掉，无布局变化。
  private let placeholderShimmer = TiebaShimmerMaskView(baseAlpha: 0.82, duration: 1.6)
  private var placeholderGeneration = 0

  private let longBadge = TiebaFeedRowBadgeView(text: "长图", systemImage: "arrow.down")
  private let gifBadge = TiebaFeedRowBadgeView(text: "GIF", systemImage: nil, backgroundless: true)

  private let moreOverlay = UIView()
  private let moreLabel = UILabel()
  /// 视频播放入口：单张 play.circle.fill（此前是手拼的 44pt 圆底 + 独立 play 图标，
  /// 图标字号与容器不齐）。
  private let playBadge = UIImageView()
  /// 播放徽章的深色底衬（style.txt：white 图标直接压亮图不可读，黑色 0.48 圆底）。
  private let playBackdrop = UIView()

  /// 行下发的主题色板（占位底色落在叶子 imageView 上，容器保持透明不触发离屏裁切）。
  var palette: TiebaFeedRowPalette = .default {
    didSet { imageView.backgroundColor = palette.placeholder }
  }
  /// 外观档/屏幕倍率变化登记：描边是 CGColor 快照，必须按新 trait 重解析。
  private var styleRegistration: UITraitChangeRegistration?

  /// 长按菜单上下文（行下发）：媒体序号、是否启用、动作回调。
  var mediaIndex = 0
  var contextMenuEnabled = false
  var onMenuAction: ((Int, String) -> Void)?
  /// 长按预览提交（点预览进大图）：媒体序号向行视图冒泡，由列表侧按格现算
  /// 几何并复用点图入口；本视图不构造任何几何、不开查看器。
  var onPreviewCommit: ((Int) -> Void)?
  /// 预览加载目标 = 压缩显示档（产品要求：长按菜单预览仍显示压缩图）；
  /// 保存/分享用原图不经这里——动作 payload 由行模型单独取 originURL。
  private var fullURL: URL?
  private var pixelWidth: Double = 0
  private var pixelHeight: Double = 0
  private var contextMenuInteraction: UIContextMenuInteraction?

  override init(frame: CGRect) {
    super.init(frame: frame)
    // 消除离屏渲染：容器带有多个角标/遮罩子视图，绝不在容器层开 cornerRadius + masksToBounds
    // （Core Animation 会对带子视图的圆角裁切容器强制走 GPU 离屏渲染，多图卡片每帧叠加 6–9 次）。
    // 圆角与裁切只落在无子视图的叶子 imageView（及仅末格可见的 moreOverlay）上，走单趟硬件着色器零离屏。
    clipsToBounds = false
    layer.masksToBounds = false
    layer.cornerRadius = 0
    backgroundColor = .clear
    imageView.contentMode = .scaleAspectFill
    imageView.backgroundColor = palette.placeholder
    imageView.layer.cornerCurve = .continuous
    imageView.layer.masksToBounds = true
    imageView.isOpaque = true
    applyImageBorder()
    addSubview(imageView)
    styleRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitDisplayScale.self,
    ]) { (view: TiebaFeedRowMediaItemView, _: UITraitCollection) in
      view.applyImageBorder()
    }
    placeholderShimmer.isUserInteractionEnabled = false
    placeholderShimmer.isHidden = true
    placeholderShimmer.isSuspended = true
    placeholderShimmer.layer.cornerCurve = .continuous
    placeholderShimmer.layer.masksToBounds = true
    placeholderShimmer.contentView.backgroundColor = UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor.white.withAlphaComponent(0.10)
        : UIColor.black.withAlphaComponent(0.07)
    }
    addSubview(placeholderShimmer)
    addSubview(longBadge)
    addSubview(gifBadge)

    moreOverlay.backgroundColor = UIColor.black.withAlphaComponent(0.5)
    moreOverlay.isHidden = true
    moreOverlay.layer.masksToBounds = true
    moreLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.heading, weight: .bold
    )
    moreLabel.textColor = .white
    moreLabel.textAlignment = .center
    moreOverlay.addSubview(moreLabel)
    addSubview(moreOverlay)

    playBackdrop.backgroundColor = UIColor.black.withAlphaComponent(0.48)
    playBackdrop.isHidden = true
    addSubview(playBackdrop)

    playBadge.image = UIImage(
      systemName: "play.circle.fill",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 40, weight: .regular)
    )
    playBadge.tintColor = .white
    playBadge.contentMode = .scaleAspectFit
    playBadge.isHidden = true
    addSubview(playBadge)

    // 长按菜单交互只在 init 挂一次：复用/换内容不再 remove/add（反复挂摘会重建
    // 手势识别器链）。开关只看 contextMenuEnabled，delegate 首行 guard 会短路。
    let interaction = UIContextMenuInteraction(delegate: self)
    addInteraction(interaction)
    contextMenuInteraction = interaction
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  private func applyImageBorder() {
    let scale = max(traitCollection.displayScale, 1)
    imageView.layer.borderWidth = 1 / scale
    imageView.layer.borderColor = (
      traitCollection.userInterfaceStyle == .dark
        ? UIColor.white.withAlphaComponent(0.08)
        : UIColor.black.withAlphaComponent(0.06)
    ).cgColor
  }

  func prepareForReuse() {
    configuredInputs = nil
    gifProbeGeneration += 1
    cancelProbe()
    placeholderGeneration += 1
    setPlaceholderLoading(false)
    cancelRequest(for: imageView)
    // 复用必须走 prepareForGIFReuse()：它 = recycle()（停表 + **真释放帧缓存** + 释放 CGImageSource）。
    // 老的 Gifu 只提供 stopAnimatingGIF()，那只暂停 animator、帧缓冲一个都不放，
    // 滚动一遍 feed 就把沿途所有 GIF 的整窗帧缓冲攒在内存里 —— 这正是换掉它的原因之一。
    imageView.prepareForGIFReuse()
    imageView.image = nil
    longBadge.isHidden = true
    gifBadge.isHidden = true
    moreOverlay.isHidden = true
    playBadge.isHidden = true
    playBackdrop.isHidden = true
    moreLabel.text = nil
    contextMenuEnabled = false
    syncContextMenuInteraction()
    fullURL = nil
    gifProbeCandidates = []
    pixelWidth = 0
    pixelHeight = 0
  }

  /// 转场源图 = 自身 imageView 里那张已加载的图（无图返回 nil）。
  var transitionSourceImage: UIImage? { imageView.image }

  /// 长按菜单交互已在 init 挂好（复用期不再 remove/add）：这里只留空实现，
  /// 禁用态由 delegate 首行 guard 短路，零手势开销的目标不变。
  private func syncContextMenuInteraction() {}

  /// 上次 configure 的完整输入：同页重配（点赞/展开/主题刷）逐字段相同则只更新回调早退，
  /// 不重置占位 shimmer、不取消并重启 GIF HEAD 探测任务（一屏只重贴文案却白跑一批 Task/HEAD）。
  private struct ConfiguredInputs: Equatable {
    let displayURL: URL?
    let animatedURL: URL?
    let originURL: URL?
    let isLong: Bool
    let width: Double
    let height: Double
    let isVideoPoster: Bool
    let remainingCount: Int
    let cornerRadius: CGFloat
    let contentMode: Int
    let imageContextMenu: Bool
    let contextMenuIndex: Int
  }
  private var configuredInputs: ConfiguredInputs?

  func configure(
    media: TiebaFeedRowMedia?,
    isVideoPoster: Bool,
    remainingCount: Int,
    cornerRadius: CGFloat,
    contentMode: UIView.ContentMode,
    imageContextMenu: Bool,
    contextMenuIndex: Int,
    onMenuAction: ((Int, String) -> Void)?,
    onPreviewCommit: ((Int) -> Void)?
  ) {
    let inputs = ConfiguredInputs(
      displayURL: media?.url,
      animatedURL: media?.animatedURL,
      originURL: media?.originURL,
      isLong: media?.isLong == true,
      width: media?.width ?? 0,
      height: media?.height ?? 0,
      isVideoPoster: isVideoPoster,
      remainingCount: remainingCount,
      cornerRadius: cornerRadius,
      contentMode: contentMode.rawValue,
      imageContextMenu: imageContextMenu,
      contextMenuIndex: contextMenuIndex
    )
    if inputs == configuredInputs {
      mediaIndex = contextMenuIndex
      self.onMenuAction = onMenuAction
      self.onPreviewCommit = onPreviewCommit
      return
    }
    configuredInputs = inputs
    if imageView.layer.cornerRadius != cornerRadius {
      imageView.layer.cornerRadius = cornerRadius
    }
    if moreOverlay.layer.cornerRadius != cornerRadius {
      moreOverlay.layer.cornerRadius = cornerRadius
      moreOverlay.layer.cornerCurve = .continuous
    }
    imageView.contentMode = contentMode
    imageView.backgroundColor = palette.placeholder

    mediaIndex = contextMenuIndex
    self.onMenuAction = onMenuAction
    self.onPreviewCommit = onPreviewCommit
    // 视频 poster 不进图片菜单（旧媒体页同样只在图片上挂 contextMenu）。
    contextMenuEnabled = imageContextMenu && !isVideoPoster && media != nil
    fullURL = media?.url ?? media?.originURL
    pixelWidth = media?.width ?? 0
    pixelHeight = media?.height ?? 0
    syncContextMenuInteraction()
    placeholderGeneration += 1
    setPlaceholderLoading(false)

    longBadge.isHidden = media?.isLong != true
    gifBadge.isHidden = true
    if !longBadge.isHidden { longBadge.sizeToFit() }
    // 换内容先作废旧探测（即使新内容不需要探测，也不能让迟到 HEAD 回贴角标）。
    gifProbeGeneration += 1
    cancelProbe()
    // GIF 角标：HEAD 探测零流量判定；探测目标是动图档（src_pic），命中即亮标。
    // 卡片只标不播——播放入口在进帖行与大图查看器（见 TiebaNuke「GIF 三档」注）。
    if !isVideoPoster {
      // 候选归一：有独立动图档只探它；没有才回落原图档（两者对 GIF 同字节，25/25）。
      // 不再同时挂两档：静图会被探两次 HEAD（动图档判否 → 原图档再判否）。
      if let animated = media?.animatedURL {
        gifProbeCandidates = [animated]
      } else if let origin = media?.originURL {
        gifProbeCandidates = [origin]
      } else if let display = media?.url {
        // 既没有动图档也没有原图档时（部分历史/搜索卡只下发显示档），仍探测显示档：
        // 否则候选恒空，GIF 角标永远不亮。
        gifProbeCandidates = [display]
      } else {
        gifProbeCandidates = []
      }
      probeGIFBadge()
    } else {
      gifProbeCandidates = []
    }

    if remainingCount > 0 {
      moreOverlay.isHidden = false
      moreLabel.text = "+\(remainingCount)"
    } else {
      moreOverlay.isHidden = true
      moreLabel.text = nil
    }

    playBadge.isHidden = !isVideoPoster
    playBackdrop.isHidden = !isVideoPoster
  }

  /// GIF 探测代次：复用换内容后旧探测结果不再回贴角标。
  private var gifProbeGeneration = 0
  /// 在途 GIF 探测任务：复用/换内容时取消，避免迟到 HEAD 回贴旧卡。
  private var gifProbeTask: Task<Void, Never>?
  /// 本卡的 GIF 判定候选链（动图档 src_pic → 原图档 origin_pic）。
  /// [修复 2026-10-06] 原来只探动图档：服务端没下发 src_pic 的卡片（历史/搜索/部分信息流）
  /// 候选为空 → 一次都不探测 → 角标永远不亮。原图档在 GIF 时与动图档同字节（线上 25/25）。
  private var gifProbeCandidates: [URL?] = []

  private func cancelProbe() {
    NotificationCenter.default.removeObserver(self, name: .tiebaScrollDidSettle, object: nil)
    gifProbeTask?.cancel()
    gifProbeTask = nil
  }

  @objc private func probeAfterScroll(_ note: Notification) {
    guard let list = note.object as? UICollectionView, isDescendant(of: list) else { return }
    cancelProbe()
    TiebaPerformanceMetrics.shared.increment("probe.settled")
    probeGIFBadge(waitForDwell: false)
  }

  private func probeGIFBadge(waitForDwell: Bool = true) {
    let candidates = gifProbeCandidates
    guard candidates.contains(where: { $0 != nil }) else { return }
    gifProbeGeneration += 1
    let generation = gifProbeGeneration
    gifProbeTask?.cancel()
    let task = Task { [weak self] in
      defer {
        if let self, self.gifProbeGeneration == generation {
          self.gifProbeTask = nil
        }
      }
      // dwell ~300ms：高速划过的卡片在复用时 generation 已变，直接跳过零开销；
      // 滚动中等待所属列表停稳，复用时取消监听。
      if waitForDwell { try? await Task.sleep(for: .milliseconds(300)) }
      guard !Task.isCancelled else { return }
      if waitForDwell { TiebaPerformanceMetrics.shared.increment("probe.dwellWake") }
      if let self, let viewport = self.movingList {
        NotificationCenter.default.addObserver(self, selector: #selector(probeAfterScroll(_:)),
          name: .tiebaScrollDidSettle, object: viewport)
        return
      }
      guard let self, !Task.isCancelled, self.gifProbeGeneration == generation,
            self.window != nil, self.tiebaIsVisibleInWindow else { return }
      guard await TiebaNuke.firstGIFURLForList(among: candidates) != nil else { return }
      guard !Task.isCancelled, self.gifProbeGeneration == generation,
            self.gifProbeCandidates == candidates,
            self.window != nil, self.tiebaIsVisibleInWindow else { return }
      self.gifBadge.isHidden = false
      self.gifBadge.sizeToFit()
      self.setNeedsLayout()
    }
    gifProbeTask = task
  }

  private var movingList: UICollectionView? {
    var node = superview
    while let view = node {
      if let list = view as? UICollectionView, list.isDragging || list.isDecelerating { return list }
      node = view.superview
    }
    return nil
  }

  func load(url: URL?, maxPixel: CGFloat) {
    guard let url else {
      setPlaceholderLoading(false)
      imageView.image = nil
      return
    }
    let generation = beginPlaceholderLoading()
    tiebaLoadRowImage(url: url, maxPixel: maxPixel, into: imageView, isFeedMedia: true) { [weak self] loaded in
      self?.finishPlaceholderLoading(generation: generation, loaded: loaded)
    }
  }

  /// 显示档取图：位图按视图尺寸裁切（cover），圆角交给叶子 layer 硬件裁切
  ///（参数传 0：不再每帧把圆角烘进离屏合成，见 style/perf 的圆角处理器条目）。
  func loadDisplay(url: URL?, targetSize: CGSize, cornerRadius: CGFloat, scale: CGFloat) {
    if imageView.layer.cornerRadius != cornerRadius {
      imageView.layer.cornerRadius = cornerRadius
    }
    guard let url, targetSize.width > 1, targetSize.height > 1 else {
      setPlaceholderLoading(false)
      imageView.image = nil
      return
    }
    let generation = beginPlaceholderLoading()
    tiebaPostLoadDisplayImage(
      url,
      targetSize: targetSize,
      cornerRadius: 0,
      scale: scale,
      into: imageView
    ) { [weak self] loaded in
      self?.finishPlaceholderLoading(generation: generation, loaded: loaded)
    }
  }

  private func beginPlaceholderLoading() -> Int {
    placeholderGeneration += 1
    if imageView.image == nil {
      setPlaceholderLoading(true)
    } else {
      setPlaceholderLoading(false)
    }
    return placeholderGeneration
  }

  private func finishPlaceholderLoading(generation: Int, loaded: Bool) {
    guard generation == placeholderGeneration else { return }
    setPlaceholderLoading(false)
    if !loaded {
      // 失败态保持中性占位底（不继续扫光），与加载中区分，也不留旧图。
      imageView.image = nil
      imageView.backgroundColor = palette.placeholder
    }
  }

  private func setPlaceholderLoading(_ loading: Bool) {
    placeholderShimmer.isSuspended = !loading
    placeholderShimmer.isHidden = !loading
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    imageView.frame = bounds
    placeholderShimmer.frame = bounds
    placeholderShimmer.layer.cornerRadius = imageView.layer.cornerRadius
    moreOverlay.frame = bounds
    moreLabel.frame = moreOverlay.bounds
    // 播放入口：44pt 黑色底衬垫在白色 play 图标下面（亮图上纯白图标不可读）。
    playBackdrop.frame = CGRect(
      x: bounds.midX - 22,
      y: bounds.midY - 22,
      width: 44,
      height: 44
    )
    // 圆形播放底衬：角半径随固定 44pt 尺寸取半（几何圆，不写死特殊圆角数字）。
    playBackdrop.layer.cornerRadius = playBackdrop.bounds.height / 2
    playBadge.frame = CGRect(
      x: bounds.midX - 20,
      y: bounds.midY - 20,
      width: 40,
      height: 40
    )
    // 长图/GIF 角标：右下角，两个同时存在时水平排开（旧实现固定同位会重叠）。
    var right = bounds.maxX - 8
    if !gifBadge.isHidden {
      gifBadge.frame = CGRect(
        x: right - gifBadge.bounds.width,
        y: bounds.maxY - 8 - gifBadge.bounds.height,
        width: gifBadge.bounds.width,
        height: gifBadge.bounds.height
      )
      right -= gifBadge.bounds.width + 4
    }
    if !longBadge.isHidden {
      longBadge.frame = CGRect(
        x: right - longBadge.bounds.width,
        y: bounds.maxY - 8 - longBadge.bounds.height,
        width: longBadge.bounds.width,
        height: longBadge.bounds.height
      )
    }
  }
}

// MARK: - 图片长按菜单（对齐 PostImageContextMenu：X 同款系统上下文菜单）

/// 长按媒体格 → 系统上下文菜单（深色压暗 + 大图预览 + 菜单在预览下方）。
/// 菜单项与旧实现的 POST_IMAGE_ACTIONS 逐字对齐（保存照片 / 分享照片）；动作
/// 不在此执行——回传上层复用图片长按链路的 savePhoto/sharePhoto
/// （水印偏好在动作触发时现读，原生读不到旧实现的水印偏好存储）。
extension TiebaFeedRowMediaItemView: UIContextMenuInteractionDelegate {
  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configurationForMenuAtLocation location: CGPoint
  ) -> UIContextMenuConfiguration? {
    // [采用] 惯性滚动中长按一律不成立 —— 与 TiebaPostRowView 同一守卫（审计 15 号指出此处漏加）。
    // 本视图是 feed 行**唯一的长按入口**，菜单动作带 mediaIndex（见下方），
    // 列表在减速中复用 cell 后会把它落到错的图上，比落错楼层更隐蔽。
    if let host = interaction.view,
       !TiebaDecelerationGuard.shouldAllowLongPress(at: location, in: host) {
      return nil
    }
    guard contextMenuEnabled, imageView.image != nil || fullURL != nil, bounds.width > 0 else {
      return nil
    }
    // 预览首帧 = 屏上已解好的缩略图本身（零下载），原图后台加载淡入（预览控制器内完成）。
    // [性能] 不再 `UIGraphicsImageRenderer(...).image { drawHierarchy(...) }`：那是弹出菜单前
    // 在主线程做一次整格离屏合成，而 imageView.image 与截图像素同源（view 是等比铺满的叶子
    // imageView），直接借用省掉这次渲染；无图时回落 nil，由预览控制器自行按 URL 下载。
    let snapshot = imageView.image
    let previewProvider: UIContextMenuContentPreviewProvider = { [weak self] in
      guard let self else { return nil }
      return TiebaPhotoPreviewViewController(
        initialImage: snapshot,
        fullUrl: self.fullURL?.absoluteString,
        pixelWidth: self.pixelWidth,
        pixelHeight: self.pixelHeight
      )
    }
    let actionProvider: UIContextMenuActionProvider = { [weak self] _ in
      guard let self else { return nil }
      let save = UIAction(
        title: "保存照片",
        image: UIImage(systemName: "square.and.arrow.down")
      ) { [weak self] _ in
        guard let self else { return }
        self.onMenuAction?(self.mediaIndex, "save-image")
      }
      let share = UIAction(
        title: "分享照片",
        image: UIImage(systemName: "square.and.arrow.up")
      ) { [weak self] _ in
        guard let self else { return }
        self.onMenuAction?(self.mediaIndex, "share-image")
      }
      return UIMenu(children: [save, share])
    }
    return UIContextMenuConfiguration(
      identifier: nil,
      previewProvider: previewProvider,
      actionProvider: actionProvider
    )
  }

  /// 升起动画以缩略图格为锚点；格已离开窗口（复用/滚出）时返回 nil——
  /// 飞回目标已死，沿用 TiebaPhotoContextMenuView 的既有防御（真机实证留白）。
  /// ⚠️ 方法名一个字都不能简写/错位：写成 `previewForHighlighting` 这类"几乎
  /// 匹配"的名字编译器只给 warning、系统永远不会调到，锚点会静默失效。
  /// 两个协议名都给：旧名自 iOS 16 起标废弃，但 UIKitCore 里新旧选择器都还在被
  /// 引用（真机上只实现其中一个都可能不被调），两个入口落到同一份实现。
  private func tiebaHighlightPreview() -> UITargetedPreview? {
    guard tiebaIsOnScreen else { return nil }
    return UITargetedPreview(view: self)
  }

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configuration: UIContextMenuConfiguration,
    highlightPreviewForItemWithIdentifier identifier: any NSCopying
  ) -> UITargetedPreview? {
    tiebaHighlightPreview()
  }

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configuration: UIContextMenuConfiguration,
    dismissalPreviewForItemWithIdentifier identifier: any NSCopying
  ) -> UITargetedPreview? {
    nil
  }

  /// （旧协议名，见上：与 identifier 形态同一份实现。）
  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
  ) -> UITargetedPreview? {
    tiebaHighlightPreview()
  }

  /// 收起动画不飞回（同 TiebaPhotoContextMenuView：iOS 26+ 飞回路径留白风险）。
  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration
  ) -> UITargetedPreview? {
    nil
  }

  /// 菜单升起瞬间的「弹出大图」触觉（旧实现 playImageLiftHaptic）。
  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    willDisplayMenuFor configuration: UIContextMenuConfiguration,
    animator: UIContextMenuInteractionAnimating?
  ) {
    TiebaSceneHaptics.playImageLift()
  }

  /// 点长按预览 = 提交：收起动画走完再冒泡「打开查看器」（菜单还在时 present
  /// 会与收起动画时序打架）。保存/分享菜单项仍走 onMenuAction，互不影响。
  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
    animator: any UIContextMenuInteractionCommitAnimating
  ) {
    let index = mediaIndex
    animator.addCompletion { [weak self] in
      self?.onPreviewCommit?(index)
    }
  }
}
