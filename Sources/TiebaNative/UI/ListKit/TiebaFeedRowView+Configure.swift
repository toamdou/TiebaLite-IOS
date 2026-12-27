import UIKit
import Nuke
import NukeExtensions

private final class TiebaFeedManualImageLabel: UILabel {}

private extension TiebaFeedRowMediaItemView {
  func showManualImageEntry(_ text: String?) {
    let existing = subviews.first { $0 is TiebaFeedManualImageLabel } as? TiebaFeedManualImageLabel
    guard let text else {
      existing?.removeFromSuperview()
      return
    }
    let label = existing ?? TiebaFeedManualImageLabel(frame: bounds)
    label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    label.font = .preferredFont(forTextStyle: .footnote)
    label.adjustsFontSizeToFitWidth = true
    label.textAlignment = .center
    label.textColor = .label
    label.text = text
    label.isAccessibilityElement = false
    if existing == nil { addSubview(label) }
  }
}

extension TiebaFeedRowView {
  // MARK: - apply / 复位

  func applyIfConfigured() {
    guard !applying, !pageKey.isEmpty, rowIndex >= 0 else { return }
    loadModel(pageKey: pageKey, index: rowIndex)
  }

  func loadModel(pageKey: String, index: Int, preloadedModel: TiebaFeedRowModel? = nil) {
    // 先取旧身份再复位：同一行重配（点赞/展开/主题重刷）必须保留在途图片与
    // 图片带位置，只有换行才整体复位（resetContent 会清掉 configuredIdentity，
    // 放在复位后比较会恒不相等 → 图片每次计数变化都取消重发）。
    var sameRow = configuredIdentity != nil && configuredIdentity == identityKey
    guard let fetched = preloadedModel ?? TiebaRowMetrics.shared.feedRow(pageKey: pageKey, index: index) else {
      // 页还没测完（或宽度刚变被清掉）：保持空白；列表拿到高度后会重新 apply。
      resetContent()
      model = nil
      accessibilityLabel = nil
      setNeedsLayout()
      return
    }
    // 行宽变了（旋转/分屏）→ 图片下采样目标也变：按换行复位，重发图片。
    if sameRow, let old = model, old !== fetched,
      old.disableImages != fetched.disableImages || old.containerWidth != fetched.containerWidth
        || old.threadId != fetched.threadId
        || old.plan.mediaFrame?.size != fetched.plan.mediaFrame?.size
        || old.plan.mediaItemFrames != fetched.plan.mediaItemFrames
        || old.mediaIsGrid != fetched.mediaIsGrid || old.videoPosterURL != fetched.videoPosterURL
        || !old.media.elementsEqual(fetched.media, by: { $0.url == $1.url }) {
      sameRow = false
    }
    if sameRow {
      // 行字典逐字未变的行复用同一模型实例：没有任何内容需要重配（点赞/展开只
      // 影响被点的那一行，其余可见行不该跟着重贴文案）。
      guard model !== fetched else { return }
      resetBlockVisibility()
    } else {
      resetContent()
    }
    model = fetched
    applyFlatSurface()
    configure(with: fetched)
    setNeedsLayout()
  }

  /// 复用/换行复位：取消在途图片、清空全部文本与图片、横滑带归零。
  func resetContent() {
    guard !isContentResetClean else { return }
    isContentResetClean = true
    for item in actionItems where item.isTracking { item.cancelTracking(with: nil) }
    for item in actionItems { item.backgroundColor = .clear }
    cancelRequest(for: avatarView)
    cancelRequest(for: chipAvatarView)
    for item in stripItems {
      item.feedRetryButton?.removeFromSuperview()
      item.prepareForReuse()
    }
    singleMediaView.feedRetryButton?.removeFromSuperview()
    singleMediaView.prepareForReuse()
    avatarView.image = nil
    chipAvatarView.image = nil
    // 先清计数状态再归零偏移：setContentOffset 会同步回调 scrollViewDidScroll，
    // 带着旧帧列表会算出错误序号写进角标。已在零点时不调用，省去多余委托回调。
    stripActiveIndex = 0
    stripFrames = []
    stripTotalCount = 0
    if stripScrollView.contentOffset != .zero {
      stripScrollView.setContentOffset(.zero, animated: false)
    }
    resetBlockVisibility()
    configuredIdentity = nil
    loadedAvatarURL = nil
    loadedChipAvatarURL = nil
    accessibilityElements = nil
    // 旧行位图/文本画布一并清掉：滚动中复用若走后台烘焙，绝不能让上一行位图残留在新行上。
    textCanvas.clear()
  }

  /// 块级可见性复位（不动图片与横滑带的在途任务/滚动位置）：
  /// configure 只负责"显示"，消失的块必须由这里先清掉，同行重配才不会留残影。
  /// 卡内静态文字随画布一起清（画布缓存在 layoutSubviews 里按模型重建）。
  private func resetBlockVisibility() {
    runs = []
    cardView.isHidden = true
    bannerView.isHidden = true
    quoteCard.isHidden = true
    chipView.isHidden = true
    menuButton.isHidden = true
    singleMediaView.isHidden = true
    stripScrollView.isHidden = true
    stripCountLabel.isHidden = true
    for item in actionItems {
      item.isHidden = true
    }
  }

  // MARK: - 卡内静态文字（画布输入）

  /// 9 段静态文字：字体/颜色/行高全部在此解析成属性串，交给画布一次性绘制。
  /// 原来是 9 个 UILabel（各自 numberOfLines / textColor / attributedText），
  /// 现在只按 plan 的 frame 产出绘制项——**不建任何视图**。
  /// 行数限制由 frame 高度天然承担（见 TiebaFeedGraphics 的逐段绘制）。
  ///
  /// **静态纯函数**：只吃 (模型, 色板, 引用卡显隐)，不读任何视图状态 —— 预取路径
  /// （TiebaKindListView 的 prefetchItemsAt）没有行视图，却必须产出与画布**逐字段同键、
  /// 同 runs** 的 Job（键里不含 runs，所以 runs 也必须同源），这里是那份输入的唯一产地。
  ///
  /// - Parameter quoteVisible: 引用卡是否显示。原实现读 `quoteCard.isHidden`（视图态），
  ///   现在按纯模型派生（isQuoteVisible(model:)）—— 与 configureQuote 同一条判据。
  ///   派生不引入差异：configureCard 里 configureQuote 恒在本函数之前跑，
  ///   `!quoteCard.isHidden` ≡ `isQuoteVisible(model)`。
  nonisolated static func makeRuns(
    model: TiebaFeedRowModel,
    palette: TiebaFeedRowPalette,
    quoteVisible: Bool
  ) -> [TiebaFeedBitmapJob.Run] {
    let fonts = model.geometry.fonts
    let plan = model.plan
    var runs: [TiebaFeedBitmapJob.Run] = []
    // plan 的 frame 是**行坐标**（含 cardMarginH/cardMarginV 偏移，见 TiebaRowLayout 的
    // cardX = cardMarginH），而画布是 cardView 的子视图、坐标原点是卡片左上角。
    // 所以每一段都要过 cardRect 转换——子视图走 place() 是同一条转换。
    // 此前这里直接透传行坐标，整组文字右下各偏 (16, 4)：名字压在头像下沿、标题右端
    // 顶出画布被提前截断，而截断是绘制期才知道的，测量期判不出「显示更多」。
    // naturalHeight = **测量期已知的自然高**（阶段 0）：绘制期垂直居中不再需要先跑
    // 一遍有界量高（旧实现每段两趟 CoreText 排版）。单行段直接给行高；多行段
    //（title / abstract / quoteContent）用 plan 里带的未取整 usedRect 高（测量期与
    // frame 同源，见 TiebaRowMetrics.measure 的 exactHeight）。任一段为 nil 时画布
    // 仍回落旧行为（正确性不变，只是多一趟排版）。
    func add(_ attributed: NSAttributedString?, _ frame: CGRect?, naturalHeight: CGFloat? = nil) {
      guard let attributed, attributed.length > 0,
            let rect = Self.cardRect(frame, geometry: model.geometry) else { return }
      runs.append(.init(attributed: attributed, frame: rect, naturalHeight: naturalHeight))
    }
    // 昵称 / IP：纯文本按当前色板着色（换主题即变）。
    // ⚠️ 昵称必须与紧随其后的元信息（@昵称 + 时间）走**同一段落行高**（lineHeights.subhead）：
    // 改前这里是唯一的「无 paragraphStyle」段（自然高 = 字体行高 ≈17.9），而 frame 高 = 20、
    // 元信息段的自然高 = 20 —— 两个不同的居中基准 ⇒ 同一行里昵称比「回复于 xx 前」高约 1pt
    //（用户 2026-10-06 报「用户名与回复于 xx 前没有居中对齐在一条线上」，真机像素实测 1.0-1.2pt）。
    // 同段落后两者逐位同基线（同 frame 高 + 同自然高 ⇒ 同 inset）。
    add(
      TiebaFeedRowLayout.makeAttributed(
        text: model.displayName,
        font: fonts.displayName,
        color: palette.text,
        lineHeight: model.geometry.lineHeights.subhead
      ),
      plan.displayNameFrame,
      naturalHeight: model.geometry.lineHeights.subhead
    )
    // 元信息（@昵称 + 时间）是一个串：色按当前色板统一覆盖（模型侧只写语义色）。
    if let meta = model.metaAttributed {
      let colored = NSMutableAttributedString(attributedString: meta)
      colored.addAttribute(
        .foregroundColor,
        value: palette.textSecondary,
        range: NSRange(location: 0, length: colored.length)
      )
      // meta 是 makeAttributed 建的（min/maximumLineHeight = lineHeights.subhead）：
      // 单行自然高恒等于 frame 高 ⇒ inset 0（旧实现量出来也是 0，只是白排一趟）。
      add(colored, plan.metaFrame, naturalHeight: model.geometry.lineHeights.subhead)
    }
    // 正文：attributed 已在测量期构建（含行高）；精品徽章按当前色板重建
    //（测量期那份用占位色，尺寸与颜色无关）。IP 已并入元信息行，不再单独绘制。
    if let title = model.titleAttributed {
      add(
        Self.titleAttributed(title, model: model, palette: palette),
        plan.titleFrame,
        naturalHeight: plan.naturalTitleHeight
      )
    }
    add(model.abstractAttributed, plan.abstractFrame, naturalHeight: plan.naturalAbstractHeight)
    if model.isCollapsible {
      add(
        NSMutableAttributedString(
          string: model.showMoreText,
          attributes: [.font: fonts.showMore, .foregroundColor: palette.primary]
        ),
        plan.showMoreTextFrame,
        // frame 高 = lineHeights.subhead + 4（showMore.marginTop 之上的 2 + 2），
        // 自然高 = 一行 ⇒ 旧实现给的是 2pt 的居中偏移，这里逐字复刻。
        naturalHeight: model.geometry.lineHeights.subhead
      )
    }
    // 引用帖三段：仅当引用卡显示时画（卡片隐藏时其文字也不该出现）。
    if quoteVisible {
      add(
        model.quoteForumAttributed,
        plan.quoteForumFrame,
        naturalHeight: model.geometry.lineHeights.quoteForum
      )
      add(
        model.quoteTitleAttributed,
        plan.quoteTitleFrame,
        naturalHeight: model.geometry.lineHeights.quoteTitle
      )
      add(
        model.quoteContentAttributed,
        plan.quoteContentFrame,
        naturalHeight: plan.naturalQuoteContentHeight
      )
    }
    return runs
  }

  /// 实例转发（**薄**，只为不动既有调用点语义）：引用卡显隐按纯模型派生，
  /// 与 configureQuote 同判据。见静态 makeRuns(model:palette:quoteVisible:)。
  private func makeRuns(model: TiebaFeedRowModel) -> [TiebaFeedRowTextCanvas.Run] {
    Self.makeRuns(model: model, palette: palette, quoteVisible: Self.isQuoteVisible(model: model))
  }

  // MARK: - 主题重刷

  /// 色板变化（TiebaListView 的 themeColors prop）：静态层直接改色，卡内
  /// 文本/图片用现有模型重配一次。同行重配不会重置图片带滚动位置，也不重启
  /// 在途图片任务（configureMedia 的 isSameRow 判据）；换主题是低频操作，
  /// 不做逐视图增量改色的复杂度。
  func applyPalette() {
    applyFlatSurface()
    let forumStyle = model?.isForumStyle == true
    cardView.backgroundColor =
      (TiebaListAppearance.isFlat || forumStyle)
      ? Self.surfaceBackground(forumStyle: forumStyle)
      : palette.card
    cardView.layer.borderColor = palette.borderCard.resolvedColor(with: traitCollection).cgColor
    avatarInitialLabel.backgroundColor = palette.avatarFallback
    bannerHairline.backgroundColor = palette.borderCard
    bannerIconView.tintColor = palette.primary
    bannerBadgeLabel.textColor = palette.primary
    bannerBadgeLabel.backgroundColor = palette.primary.withAlphaComponent(0.1)
    bannerTextLabel.textColor = palette.text
    quoteCard.backgroundColor = .tertiarySystemFill
    quoteCard.layer.borderWidth = 0
    quoteCard.layer.borderColor = UIColor.clear.cgColor
    chipView.backgroundColor = palette.chip
    chipLabel.textColor = palette.onChip
    chipInitialLabel.backgroundColor = palette.card
    chipInitialLabel.textColor = palette.onChip
    refreshMenuButtonTint()
    for item in stripItems {
      item.palette = palette
    }
    singleMediaView.palette = palette
    // 动态色转 CGColor 的两处（卡片/引用卡描边）立即按当前外观重解析一次。
    refreshDynamicLayerColors()
    updateFeedSurfaceAppearance()
    if let model {
      configure(with: model)
    }
    setNeedsLayout()
  }

  // MARK: - 配置

  private func configure(with model: TiebaFeedRowModel) {
    isContentResetClean = false
    if model.isTopBanner {
      configureBanner(with: model)
    } else {
      configureCard(with: model)
    }
    // 卡片长按菜单开关随模型走（换行/换页/同页重配都在这里收敛）。
    syncCardMenuInteraction()
    configuredIdentity = identityKey
    // VoiceOver 关闭时跳过每行无障碍大串拼接（避免滚动复用期间在主线程反复分配数组与长串）。
    accessibilityLabel = UIAccessibility.isVoiceOverRunning ? makeAccessibilityLabel(for: model) : nil
    updateAccessibilityElements()
  }

  /// (pageKey, index) 字符串键：区分"换行"与"同行重配（点赞/展开/主题重刷）"。
  var identityKey: String? {
    guard !pageKey.isEmpty, rowIndex >= 0 else { return nil }
    return "\(pageKey)#\(rowIndex)"
  }

  /// 同一行重配：在途图片与图片带滚动位置都保留，只重贴文案与计数。
  private var isSameRowReconfigure: Bool {
    configuredIdentity != nil && configuredIdentity == identityKey
  }

  /// 菜单钮着色：配置结构体未变时不重写 UIButton.Configuration（避免每次配置都触发按钮重排）。
  private func refreshMenuButtonTint() {
    let tint = palette.textTertiary
    if menuButton.configuration?.baseForegroundColor != tint {
      menuButton.configure(tint: tint)
    }
  }

  private func configureCard(with model: TiebaFeedRowModel) {
    cardView.isHidden = false
    menuButton.isHidden = model.menuOptions.isEmpty
    bannerView.isHidden = true
    refreshMenuButtonTint()

    // 头像：首字色块在下、图片在上（图片命中即盖住首字，无需回调切显隐）。
    avatarInitialLabel.text = String(model.avatarInitial.prefix(2)).uppercased()
    if model.isForumIdentity {
      TiebaForumAvatarView.styleInitial(avatarInitialLabel, text: model.displayName)
    } else {
      avatarInitialLabel.backgroundColor = palette.avatarFallback
      avatarInitialLabel.textColor = TiebaChromeTheme.onTint(for: palette.avatarFallback)
    }
    let avatarRadius = model.geometry.scene.avatarSize / 2
    if avatarView.layer.cornerRadius != avatarRadius {
      avatarView.layer.cornerRadius = avatarRadius
      avatarInitialLabel.layer.cornerRadius = avatarRadius
    }
    avatarView.isHidden = false
    if !model.disableImages && (!isSameRowReconfigure || loadedAvatarURL != model.avatarURL) {
      loadedAvatarURL = model.avatarURL
      tiebaLoadRowImage(
        url: model.avatarURL,
        maxPixel: model.geometry.scene.avatarSize * max(traitCollection.displayScale, 1),
        into: avatarView
      )
    }

    // 引用卡显隐必须先定：它决定引用帖三段文字进不进画布（见 makeRuns）。
    configureQuote(with: model)
    // 静态文字 runs 延后到 layoutSubviews 且仅在位图缓存未命中时才惰性构造，
    // 缓存命中路径（滚动主流）彻底跳过每行 5–9 次 NSAttributedString 堆分配。
    runs = []

    configureMedia(with: model)
    configureChip(with: model)
    configureActions(with: model)
  }

  private func configureBanner(with model: TiebaFeedRowModel) {
    bannerView.isHidden = false
    cardView.isHidden = true
    bannerBadgeLabel.isHidden = false
    // 铭牌文案是常量，但 resetContent 会清空全部文本，这里必须补回。
    bannerBadgeLabel.text = "置顶"
    // 微徽章统一口径：4pt 圆角实底（位图徽章在标题里用同一组常量）。
    bannerBadgeLabel.font = model.geometry.fonts.badge
    bannerBadgeLabel.layer.cornerRadius = TiebaFeedRowLayout.microBadgeCornerRadius
    bannerBadgeLabel.layer.cornerCurve = .continuous
    bannerTextLabel.isHidden = false
    if let attributed = model.bannerAttributed {
      bannerTextLabel.attributedText = attributed
    }
    bannerTextLabel.numberOfLines = 0
  }

  private func configureMedia(with model: TiebaFeedRowModel) {
    // 无媒体（或设置里隐藏了媒体）：清掉上一行的图片配对，否则复用后残留旧 id。
    guard model.showsMedia else {
      return
    }
    let scale = max(traitCollection.displayScale, 1)
    let isSameRow = isSameRowReconfigure
    let mediaMenuHandler: (Int, String) -> Void = { [weak self] index, action in
      self?.onMediaMenuAction?(index, action)
    }
    let mediaOpenHandler: (Int) -> Void = { [weak self] index in
      self?.onMediaOpen?(index)
    }

    if model.mediaIsStrip || model.mediaIsGrid {
      // 网格与横滑带共用同一组 item 视图（几何都由 plan.mediaItemFrames 给），
      // 区别只有三处：挂几格、要不要滚、"1/N" 角标还是 "+N"。
      let shown = model.mediaIsGrid
        ? min(model.media.count, TiebaPostRowLayout.gridMaxCells)
        : min(model.media.count, TiebaFeedRowLayout.maxImagesPerRow)
      ensureStripItems(count: shown)
      stripTotalCount = model.media.count
      if !isSameRow {
        stripActiveIndex = 0
      }
      stripScrollView.isHidden = false
      stripScrollView.isScrollEnabled = model.mediaIsGrid == false
      if model.mediaIsGrid {
        // 网格是固定格子表：没有"第几张"的概念，只留末格的 +N。
        stripCountLabel.isHidden = true
      } else {
        stripCountLabel.text = "\(min(stripActiveIndex + 1, model.media.count))/\(model.media.count)"
        stripCountLabel.isHidden = false
        let countSize = stripCountLabel.sizeThatFits(
          CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        )
        stripCountLabel.bounds = CGRect(
          x: 0,
          y: 0,
          width: countSize.width + 14,
          height: max(countSize.height, 16)
        )
      }
      // 网格与横滑带统一 10pt 圆角（卡片档按同心圆 = 外圆角 − 卡内边距）。
      // 之前横滑带写死 0、网格用帖子页的 Radius.small，两套数字。
      let cellRadius = TiebaFeedRowLayout.cardMediaCornerRadius
      for (index, item) in stripItems.enumerated() {
        guard index < shown else {
          item.isHidden = true
          continue
        }
        let media = model.media[index]
        item.isHidden = false
        item.palette = palette
        item.configure(
          // 不向图片控件传递 URL，避免它在配置时启动 GIF HEAD 探测。
          media: model.disableImages ? nil : media,
          isVideoPoster: false,
          remainingCount: index == shown - 1 ? model.media.count - shown : 0,
          cornerRadius: cellRadius,
          contentMode: media.isLong ? .scaleAspectFill : .scaleAspectFit,
          imageContextMenu: model.showsImageContextMenu,
          contextMenuIndex: index,
          onMenuAction: mediaMenuHandler,
          onPreviewCommit: mediaOpenHandler
        )
        let overflow = index == shown - 1 && model.media.count > shown
        item.showManualImageEntry(model.disableImages && !overflow ? "查看图片" : nil)
      }
      // 图片请求整段一次做完（只解可见 + 2 格，其余随横滑补，见 extendStripLoadWindow）。
      if !isSameRow {
        stripLoadedIndexes.removeAll(keepingCapacity: true)
        extendStripLoadWindow(offsetX: stripScrollView.contentOffset.x)
      }
    } else {
      let media = model.media.first
      let url = media?.url ?? model.videoPosterURL
      singleMediaView.isHidden = false
      singleMediaView.palette = palette
      singleMediaView.configure(
        media: model.disableImages ? nil : media,
        isVideoPoster: model.showsVideoPoster,
        remainingCount: 0,
        cornerRadius: TiebaFeedRowLayout.cardMediaCornerRadius,
        contentMode: media?.isLong == true ? .scaleAspectFill : .scaleAspectFit,
        imageContextMenu: model.showsImageContextMenu,
        contextMenuIndex: 0,
        onMenuAction: mediaMenuHandler,
        onPreviewCommit: mediaOpenHandler
      )
      singleMediaView.showManualImageEntry(model.disableImages && !model.showsVideoPoster
        ? (media?.isLong == true ? "点按查看长图" : "点按查看图片") : nil)
      if !model.disableImages && !isSameRow {
        singleMediaView.load(url: url, maxPixel: model.mediaMaxPixel(scale: scale))
      }
    }
  }

  /// 引用卡是否显示：**纯模型派生**，判据的唯一定义处。configureQuote 用它决定卡片底
  /// 的显隐，静态 makeRuns 用它决定三段引用文字进不进画布，预取路径同样调它 ——
  /// 预取时没有行视图、读不到 quoteCard.isHidden，三处必须是同一条判据。
  nonisolated static func isQuoteVisible(model: TiebaFeedRowModel) -> Bool {
    model.quoteForumText != nil || model.quoteTitleText != nil || model.quoteContentText != nil
  }

  /// 引用帖：只决定卡片底的显隐。三段文字由 makeRuns 按同一判据产出（见该处）。
  private func configureQuote(with model: TiebaFeedRowModel) {
    guard Self.isQuoteVisible(model: model) else { return }
    quoteCard.isHidden = false
  }

  private func configureChip(with model: TiebaFeedRowModel) {
    guard model.showsForumChip else { return }
    chipView.isHidden = false
    chipLabel.text = model.forumName.hasSuffix("吧") ? model.forumName : "\(model.forumName)吧"
    chipLabel.font = model.geometry.fonts.chipText
    chipLabel.textColor = palette.onChip
    chipLabel.isHidden = false
    chipInitialLabel.text = String(model.forumChipInitial.prefix(2)).uppercased()
    chipInitialLabel.textColor = palette.onChip
    chipInitialLabel.backgroundColor = palette.card
    if !model.disableImages && (!isSameRowReconfigure || loadedChipAvatarURL != model.forumAvatarURL) {
      loadedChipAvatarURL = model.forumAvatarURL
      tiebaLoadRowImage(
        url: model.forumAvatarURL,
        maxPixel: TiebaFeedRowLayout.chipAvatarSize * max(traitCollection.displayScale, 1),
        into: chipAvatarView
      )
    }
  }

  private func configureActions(with model: TiebaFeedRowModel) {
    guard model.showsActions else { return }
    let fonts = model.geometry.fonts.actionText
    for (index, item) in actionItems.enumerated() {
      item.isHidden = false
      let icon: String
      let text: String
      switch index {
      case 0:
        icon = "bubble.left"
        text = model.replyText
      case 1:
        icon = "square.and.arrow.up"
        text = model.shareText
      default:
        icon = model.isLiked ? "heart.fill" : "heart"
        text = model.likeText
      }
      let tint = index == 2 && model.isLiked
        ? palette.liked
        : palette.textSecondary
      item.configure(
        systemImage: icon,
        text: text,
        tint: tint,
        font: fonts,
        iconSize: model.geometry.actionIconSize
      )
    }
  }

  /// 标题串：精品徽章按当前色板重建（位图内绘 4pt 微圆角实底，style.txt 第 8 条）。
  /// static：makeRuns 抽成静态纯函数后这里不能再读实例的 palette（预取路径没有实例）。
  nonisolated private static func titleAttributed(
    _ attributed: NSAttributedString,
    model: TiebaFeedRowModel,
    palette: TiebaFeedRowPalette
  ) -> NSAttributedString {
    let isPinned = model.isForumPinned
    let badgeText = model.titleBadgeText
    let hasGoodBadge = badgeText?.isEmpty == false
    guard isPinned || hasGoodBadge else {
      return attributed
    }
    let fonts = model.geometry.fonts
    let lineHeights = model.geometry.lineHeights
    let composed = NSMutableAttributedString()
    if isPinned {
      composed.append(TiebaFeedRowLayout.microBadge(
        text: "置顶",
        color: palette.primary,
        font: fonts.title,
        lineHeight: lineHeights.title
      ))
      composed.append(TiebaFeedRowLayout.makeAttributed(
        text: " ",
        font: fonts.title,
        color: .label,
        lineHeight: lineHeights.title
      ))
    }
    if let badgeText, !badgeText.isEmpty {
      composed.append(TiebaFeedRowLayout.microBadge(
        text: badgeText,
        color: palette.warning,
        font: fonts.title,
        lineHeight: lineHeights.title
      ))
      composed.append(TiebaFeedRowLayout.makeAttributed(
        text: " ",
        font: fonts.title,
        color: .label,
        lineHeight: lineHeights.title
      ))
    }
    composed.append(TiebaFeedRowLayout.makeAttributed(
      text: model.titleText,
      font: attributed.attribute(.font, at: attributed.length - 1, effectiveRange: nil) as? UIFont ?? fonts.title,
      color: .label,
      lineHeight: lineHeights.title
    ))
    // 搜索关键词高亮必须在徽章重建之后补：本函数重建了整条标题串，会覆盖
    // 模型侧预先套好的高亮；query 为空时 highlighted 原样返回（无行为变化）。
    if !model.highlightQuery.isEmpty {
      return TiebaFeedRowLayout.highlighted(composed, query: model.highlightQuery) ?? composed
    }
    return composed
  }

  private func ensureStripItems(count: Int) {
    while stripItems.count < count {
      let item = TiebaFeedRowMediaItemView()
      stripItems.append(item)
      stripScrollView.addSubview(item)
    }
  }

  private func makeAccessibilityLabel(for model: TiebaFeedRowModel) -> String {
    if model.isTopBanner {
      return model.bannerText.isEmpty ? "置顶" : "置顶，\(model.bannerText)"
    }
    var parts: [String] = [model.displayName]
    if model.isForumPinned { parts.insert("置顶", at: 0) }
    if let time = model.timeText { parts.append(time) }
    if !model.titleText.isEmpty { parts.append(model.titleText) }
    if !model.abstractText.isEmpty { parts.append(model.abstractText) }
    if model.isLiked { parts.append("已点赞") }
    return parts.joined(separator: "，")
  }

  // MARK: - 外观切换（layer 的 CGColor 不会自动跟随动态色）

  /// 外观档变化时重解析 CGColor（由 styleRegistration 触发；换色板时也直接调）。
  func refreshDynamicLayerColors() {
    // ⚠️ 不再调用全局 TiebaFeedRowTextCanvas.invalidateCache()：
    // TiebaFeedBitmapKey 已经同时包含 styleRaw 与 paletteFingerprint（13 色分量 + isNight），
    // 不同外观/色板天然隔离绝不碰撞；此前每个新创建 cell 调 applyPalette 都会清空全 App 位图缓存，
    // 直接把动态页与吧页滚动期的预烘命中率打穿为 0%，是 120Hz 滑动卡顿的头号元凶。
    placedToken = nil
    setNeedsLayout()
    invalidateFeedSurfaceCache()
    cardView.layer.borderColor = UIColor.clear.cgColor
    quoteCard.backgroundColor = .tertiarySystemFill
    quoteCard.layer.borderWidth = 0
    quoteCard.layer.borderColor = UIColor.clear.cgColor
    bannerHairline.backgroundColor = palette.borderCard
  }

  // MARK: - 图片带计数角标（仅展示，不触发任何动作）

  public func scrollViewDidScroll(_ scrollView: UIScrollView) {
    guard scrollView === stripScrollView, !stripFrames.isEmpty else { return }
    // 横滑把新格带进视口 → 补发它们的图片（幂等：已发过的不再发）。
    extendStripLoadWindow(offsetX: scrollView.contentOffset.x)
    updateAccessibilityElements()
    let center = scrollView.contentOffset.x + scrollView.bounds.width / 2
    var index = 0
    for (i, frame) in stripFrames.enumerated() {
      if frame.midX <= center {
        index = i
      } else {
        break
      }
    }
    guard index != stripActiveIndex else { return }
    stripActiveIndex = index
    stripCountLabel.text = "\(index + 1)/\(stripTotalCount)"
  }

  /// 图片带懒加载：只给"可见 + 2 格"发图片请求（幂等，已发过的下标跳过）。
  ///
  /// 为什么：一行最多 9 张，以前挂上就全解——其中六七张用户根本没横滑到，解码、
  /// 内存缓存、纹理全白做，还把内存图片缓存挤掉（往回滚要重解）。窗口往后多留
  /// 2 格是横滑余量：正常速度横滑时下一格已经在位，不会看到占位块。没进窗口的
  /// 格保持占位底色（与"图还没到"同观感）。
  ///
  /// 按格子的长边下采样，保持原始构图。
  private func extendStripLoadWindow(offsetX: CGFloat) {
    guard let model, !model.disableImages,
      let mediaFrame = model.plan.mediaFrame, mediaFrame.width > 0 else { return }
    let frames = model.plan.mediaItemFrames
    guard !frames.isEmpty else { return }
    var first = frames.count
    var last = -1
    let visibleMaxX = offsetX + mediaFrame.width
    for (index, frame) in frames.enumerated() where frame.maxX > offsetX && frame.minX < visibleMaxX {
      first = min(first, index)
      last = max(last, index)
    }
    guard last >= first else { return }
    let margin = 2
    let scale = max(traitCollection.displayScale, 1)
    for index in max(first - margin, 0)...min(last + margin, frames.count - 1) {
      guard stripLoadedIndexes.insert(index).inserted,
            stripItems.indices.contains(index),
            model.media.indices.contains(index)
      else { continue }
      let media = model.media[index]
      stripItems[index].load(url: media.url, maxPixel: model.mediaMaxPixel(at: index, scale: scale))
    }
  }
}
