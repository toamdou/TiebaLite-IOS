import UIKit

extension TiebaFeedRowView {
  // MARK: - 布局（只摆 frame，不测量）

  /// 卡面外观（扁平/卡片 + 阴影/描边）的缓存指纹：只在输入真变时才重设 layer
  /// 与重建 UIBezierPath shadowPath（跨行复用同一尺寸时直接跳过，零重复路径分配）。
  private struct FeedSurfaceToken: Equatable {
    let flat: Bool
    let forumStyle: Bool
    let cardSize: CGSize
    let scale: CGFloat
    let isDark: Bool
    let cornerRadius: CGFloat
    let hairlineInset: CGFloat
    /// 扁平档行底 = 主题页面底（自定义主题/纯黑档），换主题即使仍是深色也必须重落卡面。
    let backgroundFingerprint: Int
  }

  private struct FeedSurfaceCacheEntry {
    weak var view: TiebaFeedRowView?
    let token: FeedSurfaceToken
  }

  @MainActor private static var feedSurfaceCache: [ObjectIdentifier: FeedSurfaceCacheEntry] = [:]

  /// 外观档/主题切换等直接改过 layer 颜色的路径调用：强制下一次 update 重新落卡面。
  func invalidateFeedSurfaceCache() {
    Self.feedSurfaceCache.removeValue(forKey: ObjectIdentifier(self))
  }

  /// 扁平档 = 页面底（默认 systemBackground / 自定义主题底）内容面 + 行底 1 物理像素 hairline；
  /// 卡片档 = 主卡片 elevated surface + 16 圆角 + 1 物理像素细边框，无阴影/无 hairline。
  /// 只在布局/主题切换时算一次，不进入滚动逐帧逻辑。
  func updateFeedSurfaceAppearance() {
    let forumStyle = model?.isForumStyle == true
    let flat = TiebaListAppearance.isFlat || forumStyle
    let scale = max(traitCollection.displayScale, 1)
    let radius = model?.geometry.cardRadius ?? TiebaFeedRowLayout.cardRadius
    let inset = (model?.geometry.cardMarginH ?? TiebaFeedRowLayout.cardMarginH)
      + (model?.geometry.cardPaddingX ?? TiebaFeedRowLayout.cardPaddingX)
    let token = FeedSurfaceToken(
      flat: flat,
      forumStyle: forumStyle,
      cardSize: cardView.bounds.size,
      scale: scale,
      isDark: traitCollection.userInterfaceStyle == .dark,
      cornerRadius: radius,
      hairlineInset: inset,
      backgroundFingerprint: flat
        ? TiebaFeedBitmapKey.opaqueBackgroundFingerprint(
            of: TiebaFeedRowView.surfaceBackground(forumStyle: forumStyle),
            in: traitCollection
          )
        : 0
    )
    let key = ObjectIdentifier(self)
    let needsCardSurface: Bool
    if let cached = Self.feedSurfaceCache[key], cached.view === self, cached.token == token {
      needsCardSurface = false
    } else {
      if Self.feedSurfaceCache.count >= 128 {
        Self.feedSurfaceCache = Self.feedSurfaceCache.filter { $0.value.view != nil }
      }
      Self.feedSurfaceCache[key] = FeedSurfaceCacheEntry(view: self, token: token)
      needsCardSurface = true
    }
    if needsCardSurface {
      cardView.layer.cornerRadius = radius
      if flat {
        cardView.backgroundColor = TiebaFeedRowView.surfaceBackground(forumStyle: forumStyle)
        cardView.layer.borderWidth = 0
        cardView.layer.borderColor = nil
        cardView.layer.shadowOpacity = 0
        cardView.layer.shadowPath = nil
      } else {
        // 2026-12 卡片档：elevated surface + 16 圆角 + 1px 细边框，无玻璃/黑投影叠加
        // （仅在布局期/外观档变化时更新一次，不逐帧重算）。
        TiebaDesignSystem.Surface.applyCard(to: cardView, traits: traitCollection)
      }
    }
    rowHairline.backgroundColor = forumStyle
      ? TiebaForumSurface.hairlineColor
      : palette.separator
    let hairlineVisible = flat && isCollapsing == false && model != nil
    rowHairline.isHidden = hairlineVisible == false
    guard hairlineVisible else { return }
    let thickness = 1 / scale
    rowHairline.frame = CGRect(
      x: inset,
      y: bounds.height - thickness,
      width: max(bounds.width - inset * 2, 0),
      height: thickness
    )
  }

  public override func layoutSubviews() {
    super.layoutSubviews()
    // 折叠动画在途：**不重排**。高度在收，内容是按完整高度摆好的那一份，
    // 由 clipsToBounds 裁掉下半部分（重排的话就成了"内容跟着缩"，不是折叠）。
    guard !isCollapsing else { return }
    guard let model else {
      // 模型被清掉（换行 / 页还没测完）：画布必须一起清空，否则会留着上一行的文字。
      textCanvas.clear()
      accessibilityElements = nil
      return
    }
    // 同一个模型 + 同一尺寸 ⇒ 帧计划没变，四十来个 frame 不必再摆一遍（配置、图片
    // 到达、系统多次布局都会把 layoutSubviews 叫醒）；换行/换宽度/换模型都会换 token。
    let token = PlacedToken(
      model: ObjectIdentifier(model),
      size: bounds.size,
      scale: max(traitCollection.displayScale, 1)
    )
    if placedToken == token { return }
    placedToken = token
    // 帧计划在测量期已算好（模型不可变），布局期只摆 frame。
    let plan = model.plan
    // 先落卡片 frame 再更新卡面：保证表面/边框按当前尺寸落定（无阴影路径分配）。
    if !model.isTopBanner {
      cardView.frame = plan.cardFrame
    }
    updateFeedSurfaceAppearance()
    updateAccessibilityElements()

    if model.isTopBanner {
      bannerView.frame = plan.cardFrame
      bannerHairline.frame = CGRect(
        x: 0,
        y: 0,
        width: plan.cardFrame.width,
        height: 1 / max(traitCollection.displayScale, 1)
      )
      placeBanner(bannerIconView, plan.bannerIconFrame, in: plan.cardFrame)
      placeBanner(bannerBadgeLabel, plan.bannerBadgeFrame, in: plan.cardFrame)
      placeBanner(bannerTextLabel, plan.bannerTextFrame, in: plan.cardFrame)
      // 置顶横幅不用卡片画布（cardView 整体隐藏）：清掉，免得复用上来时残留上一行的位图。
      textCanvas.clear()
      return
    }

    // P0-2（perf.txt 第 30 行）：画布**只覆盖文字区**（头像右侧的昵称/元信息/标题/摘要/
    // 引用帖三段），不再铺满整卡。旧实现 `cardView.bounds` 把最高 420pt 的媒体区与底部
    // 操作栏也包进同一张透明位图：390pt 宽 @3x 单卡 8.42MB，直接超过 Store 的 8MB 单条
    // 上限 → 每次滑过都白白光栅化 8–12MB 透明像素再被拒收（0 命中）。
    //
    // 画布坐标 = 卡片坐标（画布是 cardView 子视图）；紧凑帧由 runs 的**并集包围盒**得出
    // （有引用卡/多段正文时就是它们的外接矩形），上下边界随实际 run 走，不写死任何测量
    // 常量。存入缓存的键只含尺寸，原点由同一个 runs 决定 → 同模型必然同帧，无需进键。
    let cardBounds = CGRect(origin: .zero, size: plan.cardFrame.size)
    let quoteVisible = Self.isQuoteVisible(model: model)
    let geometry = model.geometry
    let canvasFrame = Self.textCanvasFrame(
      for: model,
      quoteVisible: quoteVisible,
      in: cardBounds
    )
    textCanvas.frame = canvasFrame
    place(avatarContainer, plan.avatarFrame, geometry: geometry)
    let avatarRadius = avatarContainer.bounds.width / 2
    if avatarView.layer.cornerRadius != avatarRadius {
      avatarView.layer.cornerRadius = avatarRadius
      avatarInitialLabel.layer.cornerRadius = avatarRadius
    }
    avatarInitialLabel.frame = avatarContainer.bounds
    avatarView.frame = avatarContainer.bounds
    place(menuButton, plan.menuButtonFrame, geometry: geometry)

    if let mediaFrame = Self.cardRect(plan.mediaFrame, geometry: geometry) {
      singleMediaView.frame = mediaFrame
      stripScrollView.frame = mediaFrame
      stripScrollView.contentSize = CGSize(width: plan.mediaContentWidth, height: mediaFrame.height)
      // 网格是不可滚的固定格子表：内容偏移必须归零，否则从横滑带切过来时会带着
      // 上一次的偏移，看着像整块被裁掉一截。
      if model.mediaIsGrid, stripScrollView.contentOffset != .zero {
        stripScrollView.contentOffset = .zero
      }
      if !stripScrollView.isHidden {
        stripCountLabel.frame = CGRect(
          x: mediaFrame.maxX - 8 - stripCountLabel.bounds.width,
          y: mediaFrame.maxY - 8 - stripCountLabel.bounds.height,
          width: stripCountLabel.bounds.width,
          height: stripCountLabel.bounds.height
        )
      }
    }
    for (index, item) in stripItems.enumerated() {
      if index < plan.mediaItemFrames.count {
        item.frame = plan.mediaItemFrames[index]
      } else {
        item.frame = .zero
      }
    }
    stripFrames = plan.mediaItemFrames

    place(quoteCard, plan.quoteFrame, geometry: geometry)
    place(chipView, plan.chipFrame, geometry: geometry)
    // ⚠️ 吧头像/首字/吧名都是 chipView 的子视图，而 plan 里这三个矩形与 chipFrame
    // 同在**卡片坐标系**：直接 place 会把整组内容右移一个 chipFrame.minX，chipView
    // 又 clipsToBounds，于是吧名被整段裁掉（用户报的"左下角吧名吧头像显示不出来"，
    // 只剩一个白首字）。与下面操作栏 item.layout 同款：减父视图原点换算成局部坐标。
    if let chipFrame = plan.chipFrame, let avatar = plan.chipAvatarFrame,
      let text = plan.chipTextFrame
    {
      chipAvatarView.frame = avatar.offsetBy(dx: -chipFrame.minX, dy: -chipFrame.minY)
      // 首字与头像同为 chipView 的直接子视图：必须取头像的 frame 而非 bounds，
      // 否则首字圆片落在 chipView 原点（贴药丸左上角、缺 padding），头像没加载时错位明显。
      chipInitialLabel.frame = chipAvatarView.frame
      chipLabel.frame = text.offsetBy(dx: -chipFrame.minX, dy: -chipFrame.minY)
    } else {
      chipAvatarView.frame = .zero
      chipInitialLabel.frame = .zero
      chipLabel.frame = .zero
    }
    let chipAvatarRadius = chipAvatarView.bounds.width / 2
    if chipAvatarView.layer.cornerRadius != chipAvatarRadius {
      chipAvatarView.layer.cornerRadius = chipAvatarRadius
      chipInitialLabel.layer.cornerRadius = chipAvatarRadius
    }
    // 药丸端头半径 = 实际高的一半（帧高固定 ~28pt，写死会随字号档漂移）。
    let chipRadius = chipView.bounds.height / 2
    if chipView.layer.cornerRadius != chipRadius {
      chipView.layer.cornerRadius = chipRadius
    }

    for (index, item) in actionItems.enumerated() {
      guard index < plan.actionButtonFrames.count,
            index < plan.actionIconFrames.count,
            index < plan.actionLabelFrames.count else {
        break
      }
      let button = plan.actionButtonFrames[index]
      item.frame = Self.cardRect(button, geometry: geometry) ?? .zero
      let icon = plan.actionIconFrames[index]
      let label = plan.actionLabelFrames[index]
      item.layout(
        iconFrame: icon.offsetBy(dx: -button.minX, dy: -button.minY),
        labelFrame: label.offsetBy(dx: -button.minX, dy: -button.minY)
      )
    }

    // 静态文字走零分配快路径：无转发引用卡时启用不透明 RGBX 位图消除整块 GPU Alpha 混合；
    // 优先查 TiebaFeedBitmapStore，命中即 0ms 贴图、完全跳过 makeRuns。
    let canvasOpaqueBg: UIColor? = quoteVisible
      ? nil
      : ((model.isForumStyle || TiebaListAppearance.isFlat)
        ? TiebaFeedRowView.surfaceBackground(forumStyle: model.isForumStyle)
        : palette.card)
    let paletteSnapshot = palette
    textCanvas.updateLazy(model: model, palette: palette, opaqueBackground: canvasOpaqueBg) {
      let rawRuns = TiebaFeedRowView.makeRuns(
        model: model,
        palette: paletteSnapshot,
        quoteVisible: quoteVisible
      )
      guard !rawRuns.isEmpty else { return [] }
      return rawRuns.map { run in
        TiebaFeedBitmapJob.Run(
          attributed: run.attributed,
          frame: run.frame.offsetBy(dx: -canvasFrame.minX, dy: -canvasFrame.minY),
          naturalHeight: run.naturalHeight
        )
      }
    }
  }

  /// P0-2：把「卡片坐标的 runs」裁成「紧包文字区的画布帧 + 画布局部 runs」。
  ///
  /// - 画布帧 = 所有 run 绘制矩形的并集包围盒，外扩 1pt 吃掉字形抗锯齿的毛边，
  ///   再与卡片矩形求交（引用卡/正文不会越出卡片；万一测量漂移也不让它画到卡外）。
  /// - 无文字（纯图卡 / 置顶横幅以外的空卡）→ `.zero`，画布清空即可。
  /// - runs 为空或整体退化时返回 `.zero`，调用方的 `applyBitmap` 会走 setContents(nil)。
  ///
  /// 注意：这里**只做几何**，不碰 isOpaque（画布恒 false，圆的卡面/引用卡底在它下面）。
  /// 纯几何计算文字画布包围盒（与 makeRuns 的各段矩形逐像素同源，零属性串分配）。
  nonisolated static func textCanvasFrame(
    for model: TiebaFeedRowModel,
    quoteVisible: Bool,
    in cardBounds: CGRect
  ) -> CGRect {
    guard cardBounds.width > 1, cardBounds.height > 1 else { return .zero }
    let plan = model.plan
    var union: CGRect?
    func include(_ frame: CGRect?, when present: Bool) {
      guard present, let rect = Self.cardRect(frame, geometry: model.geometry) else { return }
      union = union.map { $0.union(rect) } ?? rect
    }
    include(plan.displayNameFrame, when: !model.displayName.isEmpty)
    include(plan.metaFrame, when: (model.metaAttributed?.length ?? 0) > 0)
    include(plan.titleFrame, when: (model.titleAttributed?.length ?? 0) > 0)
    include(plan.abstractFrame, when: (model.abstractAttributed?.length ?? 0) > 0)
    include(plan.showMoreTextFrame, when: model.isCollapsible)
    if quoteVisible {
      include(plan.quoteForumFrame, when: (model.quoteForumAttributed?.length ?? 0) > 0)
      include(plan.quoteTitleFrame, when: (model.quoteTitleAttributed?.length ?? 0) > 0)
      include(plan.quoteContentFrame, when: (model.quoteContentAttributed?.length ?? 0) > 0)
    }
    guard var frame = union else { return .zero }
    frame = frame.insetBy(dx: -1, dy: -1).intersection(cardBounds)
    guard !frame.isNull, frame.width > 1, frame.height > 1 else { return .zero }
    return frame.integral.intersection(cardBounds)
  }

  nonisolated static func makeTextCanvasInput(
    runs: [TiebaFeedBitmapJob.Run],
    in cardBounds: CGRect
  ) -> (frame: CGRect, runs: [TiebaFeedBitmapJob.Run]) {
    guard !runs.isEmpty, cardBounds.width > 1, cardBounds.height > 1 else {
      return (.zero, [])
    }
    var union: CGRect?
    for run in runs {
      union = union.map { $0.union(run.frame) } ?? run.frame
    }
    guard var frame = union else { return (.zero, []) }
    frame = frame.insetBy(dx: -1, dy: -1).intersection(cardBounds)
    guard !frame.isNull, frame.width > 1, frame.height > 1 else {
      return (.zero, [])
    }
    // 统一取整到整点：画布帧是像素渲染的输入，非整点会让 @2x 下多出一列半像素，
    // 平白长宽各多 1px（缓存键也会因亚像素噪声不稳定）。
    frame = frame.integral.intersection(cardBounds)
    let shifted = runs.map { run in
      TiebaFeedBitmapJob.Run(
        attributed: run.attributed,
        frame: run.frame.offsetBy(dx: -frame.minX, dy: -frame.minY),
        naturalHeight: run.naturalHeight
      )
    }
    return (frame, shifted)
  }

  /// P0-2 的预取侧入口：构造与画布**逐字段同键、同 runs、同尺寸**的 Job。
  ///
  /// ⚠️ 跨域契约：`TiebaKindListView.prewarmFeedBitmaps` 以前用 `plan.cardFrame.size`
  /// 与卡片坐标的 runs 建 Job —— 画布裁到文字区后，那样建的键与画布键尺寸不同，
  /// 预热会永远不命中（还要白烘一整卡）。列表侧必须改走本函数（或等价的
  /// `makeTextCanvasInput` + 本函数的键字段），否则 P0-2 的命中率收益归零。
  /// 传 epoch: 0（纯预取）；可见画布走画布自己的 update。
  /// 零属性串分配的缓存键构造：供预热路径在调用 `makeRuns` 之前先查 `isCachedOrPending`，
  /// 已命中或已在途的行直接 O(1) 跳过，主线程零分配。
  nonisolated static func makeTextBitmapKey(
    model: TiebaFeedRowModel,
    palette: TiebaFeedRowPalette,
    traits: UITraitCollection
  ) -> TiebaFeedBitmapKey? {
    let cardBounds = CGRect(origin: .zero, size: model.plan.cardFrame.size)
    let quoteVisible = isQuoteVisible(model: model)
    let frame = textCanvasFrame(
      for: model,
      quoteVisible: quoteVisible,
      in: cardBounds
    )
    guard frame.width > 1, frame.height > 1 else { return nil }
    let scale = max(traits.displayScale, 1)
    let opaqueBg: UIColor? = quoteVisible
      ? nil
      : ((model.isForumStyle || TiebaListAppearance.isFlat)
        ? TiebaFeedRowView.surfaceBackground(forumStyle: model.isForumStyle)
        : palette.card)
    return TiebaFeedBitmapKey(
      model: ObjectIdentifier(model),
      size: frame.size,
      scale: scale,
      styleRaw: traits.userInterfaceStyle.rawValue,
      paletteFingerprint: palette.bitmapFingerprint(in: traits),
      backgroundFingerprint: TiebaFeedBitmapKey.opaqueBackgroundFingerprint(of: opaqueBg, in: traits)
    )
  }

  nonisolated static func makeTextBitmapJob(
    model: TiebaFeedRowModel,
    palette: TiebaFeedRowPalette,
    traits: UITraitCollection,
    epoch: UInt64
  ) -> TiebaFeedBitmapJob? {
    let rawRuns = makeRuns(
      model: model,
      palette: palette,
      quoteVisible: isQuoteVisible(model: model)
    )
    let canvas = makeTextCanvasInput(
      runs: rawRuns,
      in: CGRect(origin: .zero, size: model.plan.cardFrame.size)
    )
    guard canvas.frame.width > 1, canvas.frame.height > 1, !canvas.runs.isEmpty else {
      return nil
    }
    let scale = max(traits.displayScale, 1)
    let quoteVisible = isQuoteVisible(model: model)
    let opaqueBg: UIColor? = quoteVisible
      ? nil
      : ((model.isForumStyle || TiebaListAppearance.isFlat)
        ? TiebaFeedRowView.surfaceBackground(forumStyle: model.isForumStyle)
        : palette.card)
    let key = TiebaFeedBitmapKey(
      model: ObjectIdentifier(model),
      size: canvas.frame.size,
      scale: scale,
      styleRaw: traits.userInterfaceStyle.rawValue,
      paletteFingerprint: palette.bitmapFingerprint(in: traits),
      backgroundFingerprint: TiebaFeedBitmapKey.opaqueBackgroundFingerprint(of: opaqueBg, in: traits)
    )
    return TiebaFeedBitmapJob(
      key: key,
      runs: canvas.runs,
      size: canvas.frame.size,
      scale: scale,
      opaque: opaqueBg != nil,
      backgroundColor: opaqueBg,
      epoch: epoch
    )
  }

  /// 预取侧惰性版：主线程只算零属性串的缓存键 / Job 骨架，富文本 runs 的构造留给
  /// 后台烘焙线程（`TiebaFeedGraphics.render` 在 trait 注入上下文内执行 runsProvider）。
  /// 与 `makeTextBitmapJob` 同键同 runs，命中 / 像素逐字段一致。
  nonisolated static func makeDeferredTextBitmapJob(
    model: TiebaFeedRowModel,
    palette: TiebaFeedRowPalette,
    traits: UITraitCollection,
    key: TiebaFeedBitmapKey,
    epoch: UInt64
  ) -> TiebaFeedBitmapJob? {
    guard key.width > 1, key.height > 1 else { return nil }
    let cardBounds = CGRect(origin: .zero, size: model.plan.cardFrame.size)
    guard cardBounds.width > 1, cardBounds.height > 1 else { return nil }
    let quoteVisible = isQuoteVisible(model: model)
    let opaqueBg: UIColor? = quoteVisible
      ? nil
      : ((model.isForumStyle || TiebaListAppearance.isFlat)
        ? TiebaFeedRowView.surfaceBackground(forumStyle: model.isForumStyle)
        : palette.card)
    let scale = max(traits.displayScale, 1)
    let provider: @Sendable () -> [TiebaFeedBitmapJob.Run] = {
      let rawRuns = makeRuns(model: model, palette: palette, quoteVisible: quoteVisible)
      guard !rawRuns.isEmpty else { return [] }
      return makeTextCanvasInput(runs: rawRuns, in: cardBounds).runs
    }
    return TiebaFeedBitmapJob(
      key: key,
      runs: [],
      size: key.size,
      scale: scale,
      opaque: opaqueBg != nil,
      backgroundColor: opaqueBg,
      epoch: epoch,
      runsProvider: provider
    )
  }

  /// 行坐标 → 卡片坐标。static：静态 makeRuns 也要做这条换算（预取路径没有视图实例），
  /// 换算只有这一处定义，免得两处各写一遍偏移量。
  nonisolated static func cardRect(_ rect: CGRect?) -> CGRect? {
    guard let rect else { return nil }
    return rect.offsetBy(
      dx: -TiebaFeedRowLayout.cardMarginH,
      dy: -TiebaFeedRowLayout.cardMarginV
    )
  }

  /// 几何感知版：吧页连续流与默认行的外边距不同（8pt 上下），必须按行模型取同一份几何。
  nonisolated static func cardRect(
    _ rect: CGRect?,
    geometry: TiebaFeedRowLayout.Geometry
  ) -> CGRect? {
    guard let rect else { return nil }
    return rect.offsetBy(dx: -geometry.cardMarginH, dy: -geometry.cardMarginV)
  }

  /// 首图已解好的位图（无媒体/未加载 → nil）。列表侧写快照时取走，供详情页占位卡
  /// 立刻顶上，避免"缩略图明明已显示、进帖却先是一片灰"。
  var loadedThumbnailImage: UIImage? {
    if !singleMediaView.isHidden, let image = singleMediaView.loadedImage { return image }
    return stripItems.first { !$0.isHidden }?.loadedImage
  }

  // MARK: - 媒体命中查询（列表侧点击分发用；本视图仍不装任何手势）

  /// 点位命中查询：行坐标（行视图坐标系）点 → 媒体下标 + 该图当前可见矩形（行坐标）。
  ///
  /// 图片带的"按下的是第几张"只能由内部 scroll offset 派生：帧计划
  /// （`mediaItemFrames`）是滚动内容坐标，视口 `contentOffset` 变了它不变。
  /// 这里把每格的 frame 先减去 `contentOffset.x` 换算进行坐标（mediaFrame 就是
  /// 视口），再取**真的包含该点**的那一格。
  ///
  /// ⚠️ 命中必须落在图上（可见矩形内）：图片带的视口是**整张卡的宽度**（首图左边
  /// 的 leadInset 与末图之后的余量都在视口里），取"离点最近的一格"会让点这些空白区
  /// 也进大图浏览（用户 2026-09-15 报"点第一张图左边的空白区直接进大图"）。空白区
  /// 不命中 → 落回整卡点击（进帖），与旧实现每张图各自可点的行为一致。
  ///
  /// - Returns: `(index, rect)`；`index` 是 `model.media` 的下标（查看器
  ///   initialIndex 直接用），`rect` 是**与该图滚动视口相交后的可见部分**
  ///   （行坐标；部分滑出屏的格不会给 Zoom 转场一个屏外矩形）。
  ///   nil = 模型缺失 / 无真实图片（视频 poster 行也走这里 → nil，列表侧
  ///   不得把 poster 当图片查看器输入）/ 点不在媒体区或不在任何一张图上。
  /// - Note: 纯只读几何查询，不触发交互、不发事件，不破坏 (pageKey, index)
  ///   单入参契约（无新增入参）。
  public func mediaHit(atRowPoint point: CGPoint) -> (index: Int, rect: CGRect)? {
    guard let model, !model.isTopBanner, model.showsMedia, !model.media.isEmpty else { return nil }
    // ⚠️ 帧计划本身就是行坐标（cardRect 只给 cardView 的子视图用）：入点是行坐标、
    // 返回矩形也按行坐标给；套 cardRect 会让命中区与转场矩形整体偏一个卡片原点。
    guard let mediaFrame = model.plan.mediaFrame,
          mediaFrame.width > 1, mediaFrame.height > 1,
          mediaFrame.contains(point) else { return nil }
    guard model.mediaIsStrip || model.mediaIsGrid else { return (0, mediaFrame) }

    for candidate in stripVisibleFrames(mediaFrame: mediaFrame) where candidate.rect.contains(point) {
      return (candidate.index, candidate.rect)
    }
    return nil
  }

  /// 查看器退出重算用：行坐标下第 index 张图的**当前可见矩形**（与 mediaHit 同一份
  /// 带内换算）。nil = 越界 / 滑出视口，调用方据此走框架 Fade。
  public func mediaVisibleRect(atMediaIndex index: Int) -> CGRect? {
    guard let model, !model.isTopBanner, model.showsMedia,
          model.media.indices.contains(index) else { return nil }
    guard let mediaFrame = model.plan.mediaFrame,
          mediaFrame.width > 1, mediaFrame.height > 1 else { return nil }
    // 单图：整格即目标（与 mediaHit 的 (0, mediaFrame) 同源）。
    guard model.mediaIsStrip || model.mediaIsGrid else { return index == 0 ? mediaFrame : nil }
    return stripVisibleFrames(mediaFrame: mediaFrame).first { $0.index == index }?.rect
  }

  /// 图片带逐格换算：内容坐标 → 行坐标（偏移 -contentOffset.x，视口 = mediaFrame）
  /// 再求交。mediaHit 与 mediaVisibleRect 共用，禁止另写一套换算。
  private func stripVisibleFrames(mediaFrame: CGRect) -> [(index: Int, rect: CGRect)] {
    guard let model else { return [] }
    let offsetX = stripScrollView.contentOffset.x
    var result: [(index: Int, rect: CGRect)] = []
    for (index, frame) in model.plan.mediaItemFrames.enumerated() {
      let rowFrame = frame.offsetBy(dx: mediaFrame.minX - offsetX, dy: mediaFrame.minY)
      let visible = rowFrame.intersection(mediaFrame)
      // 可见宽 < 2pt 视为滑出：按它做转场会得到屏外/退化矩形。
      guard !visible.isNull, visible.width >= 2, visible.height >= 2 else { continue }
      result.append((index, visible))
    }
    return result
  }

  /// 转场源图：行内第 index 张图已加载的那张压缩图（imageView 铺满该格，
  /// 所以 mediaHit/mediaVisibleRect 给的矩形就是它的窗口矩形）。交给查看器当
  /// 权威源，省掉"窗口扫描找 imageView、找不到就按矩形截屏"那条会截到整张卡片的兜底。
  /// ⚠️ 单图行必须也走这里：它的图在 singleMediaView（不是横滑带），漏掉就会落回
  /// 窗口扫描——图被屏幕边缘裁掉时矩形被揭示移位改过，扫描会扫到卡片里的吧头像。
  public func mediaImage(at index: Int) -> UIImage? {
    guard let model, !model.isTopBanner, model.showsMedia,
          model.media.indices.contains(index) else { return nil }
    guard model.mediaIsStrip || model.mediaIsGrid else {
      return index == 0 ? singleMediaView.transitionSourceImage : nil
    }
    guard stripItems.indices.contains(index) else { return nil }
    return stripItems[index].transitionSourceImage
  }

  /// 行坐标点是否落在行内自管交互控件（右上角菜单钮）上：cell 的整卡点击
  /// 手势先问这里，命中则不放行——否则点菜单会同时进帖（菜单面板与帖子页
  /// 双跳）。操作栏三键不在此列：它们的按压反馈（UIControl 跟踪）不吞 touch，
  /// 动作语义仍走整卡点击的 region=action。
  public func ownsInteraction(atRowPoint point: CGPoint) -> Bool {
    guard !menuButton.isHidden else { return false }
    // 与按钮 point(inside:) 同一 hitFrame：命中区（44pt）让位的范围必须覆盖
    // 按钮真实可点范围，否则外扩圈内的点击会同时弹菜单又进帖。
    return menuButton.hitFrame.contains(menuButton.convert(point, from: self))
  }

  private func place(
    _ view: UIView,
    _ rect: CGRect?,
    geometry: TiebaFeedRowLayout.Geometry
  ) {
    view.frame = Self.cardRect(rect, geometry: geometry) ?? .zero
  }

  private func placeBanner(_ view: UIView, _ rect: CGRect?, in bannerFrame: CGRect) {
    guard let rect else {
      view.frame = .zero
      return
    }
    view.frame = rect.offsetBy(dx: -bannerFrame.minX, dy: -bannerFrame.minY)
  }
}
