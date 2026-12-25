// TiebaPostRowView+Configure.swift — 帖子行视图的模型/状态/外观配置（TiebaPostRowView 拆分片）。
//
// 职责：apply(model:) 全量贴模型与计数、applyPalette/扁平表面等配色重刷、prepareForReuse 复用复位、
// playEntrance 入场、工具栏文案（updateToolbarPills/configurePill）与表情补载。成员逐字搬自
// TiebaPostRowView.swift（行为不变）；装配/布局见 +Layout，事件见 +Action，媒体角标见 +Chrome。
// 存储属性与 override 仍留在主文件类体；跨文件访问的 private 成员按需放宽为 internal。

import AVFoundation
import AVKit
import UIKit
import Nuke
import NukeExtensions

extension TiebaPostRowView {
  // MARK: 配置

  func apply(pageKey: String, index: Int) {
    guard let model = TiebaPostRowMetrics.shared.row(pageKey: pageKey, index: index) else {
      self.model = nil
      appliedModel = nil
      isHidden = true
      emojiCallbackGeneration += 1
      emojiUpgradeScheduled = false
      cancelImageWorkForOffscreen()
      imageLoadRowKey = ""
      return
    }
    isHidden = false
    apply(model: model)
  }

  func apply(model: TiebaPostRowModel) {
    // 同一个模型实例重复 apply（点赞/页脚变化引起的可见行重配）不必重贴：正文重新贴一次
    // 就是一次完整排版（TextNode 的 CoreText 排版），是这行最贵的一笔；主题色变
    // 走 applyPalette 另一条路。换行/换模型/reuse 都会让 token 失配。
    if appliedModel === model { return }
    let previousIsAgree = observedIsAgree
    let previousLikeText = observedLikeText
    appliedModel = model
    let oldRole = self.model?.plan.role
    let rowChanged = self.model?.pageKey != model.pageKey || self.model?.index != model.index
    if rowChanged {
      // 换行：作废旧表情到达回调的合并代次，避免上一行的延迟升级贴到新行。
      emojiCallbackGeneration += 1
      emojiUpgradeScheduled = false
    }
    let paletteChanged = self.palette != model.palette
    self.model = model
    if paletteChanged || oldRole != model.plan.role {
      self.palette = model.palette
      applyPalette(model.palette)
    }
    let plan = model.plan
    // 主贴卡（hero 角色）的柔和 elevation 需要越过行边界一点点；回复仍严格裁切，避免线程串层。
    clipsToBounds = plan.role != .hero

    cardView.frame = plan.cardFrame
    applyPostRowSurface()
    // E2 楼层发丝线：几何由 plan 给（reply 行才有），颜色走系统 separator 的极淡描边。
    hairlineView.isHidden = plan.hairlineFrame == nil
    if let hairlineFrame = plan.hairlineFrame {
      hairlineView.frame = hairlineFrame
      hairlineView.backgroundColor = .separator
    }
    // E6 父楼「展开全文」：5 行放不下时才出现，右侧对齐。
    // 没有接 onExpandContext 的宿主（例如帖子页/未接线的父楼）不显示按钮，避免出现点了没反应的死按钮。
    contextExpandButton.isHidden = plan.contextExpandFrame == nil || onExpandContext == nil
    if let expandFrame = plan.contextExpandFrame {
      contextExpandButton.frame = expandFrame
      contextExpandButton.setTitleColor(model.palette.primary, for: .normal)
      contextExpandButton.titleLabel?.font = TiebaPostRowLayout.actionFont
      contextExpandButton.accessibilityLabel = "展开全文"
      contextExpandButton.accessibilityHint = "展开被截断的父楼正文"
    }
    let isHotReply = plan.role == .reply && model.isLz == false && model.post.agreeNum >= 20
    avatarControl.frame = plan.avatarFrame
    titleLabel.isHidden = plan.titleFrame == nil
    if let titleFrame = plan.titleFrame {
      titleLabel.frame = titleFrame
      // 行高与 plan 测量同源；AX 下 titleFont.lineHeight 会随 Dynamic Type 增长，
      // 不能继续用固定的 28pt titleLineHeight 去压多行标题。
      titleLabel.attributedText = model.titleText.map { titleText in
        TiebaSimpleText.makeAttributed(
          text: titleText.string,
          font: TiebaPostRowLayout.titleFont,
          lineHeight: plan.titleLineHeight > 0
            ? plan.titleLineHeight
            : TiebaPostRowLayout.titleLineHeight,
          truncating: false
        )
      }
      titleLabel.textColor = model.palette.text
    } else {
      titleLabel.attributedText = nil
    }
    configureAvatar(model: model, frame: plan.avatarFrame)
    let voiceOver = UIAccessibility.isVoiceOverRunning
    avatarControl.isAccessibilityElement = voiceOver
    avatarControl.accessibilityLabel = voiceOver ? "查看\(model.nameText)的头像" : nil
    avatarControl.accessibilityTraits = .button
    nameLabel.frame = plan.nameFrame
    nameLabel.font = plan.role == .hero
      ? TiebaPostRowLayout.nameFontMain
      : TiebaPostRowLayout.nameFont
    metaLabel.font = TiebaPostRowLayout.metaFont
    blockedTipLabel.font = TiebaSimpleText.bodyFont(size: 12, weight: .regular)
    levelLabel.font = TiebaPostRowLayout.badgeFont
    lzLabel.font = TiebaPostRowLayout.lzFont
    floorLabel.font = TiebaPostRowLayout.lzFont
    hotLabel.font = TiebaPostRowLayout.lzFont
    // M-B ⑤：点赞计数等宽数字，数字变化（999→1.0万）不抖宽。
    likeLabel.font = TiebaFont.tabular(TiebaPostRowLayout.actionFont)
    nameLabel.numberOfLines = plan.nameMaxLines
    nameLabel.lineBreakMode = plan.nameMaxLines == 0
      ? .byWordWrapping
      : .byTruncatingTail
    nameLabel.text = model.nameText
    nameLabel.textColor = model.palette.text
    let authorName = model.post.authorName.tiebaWithoutReplacementCharacters
    if model.preferences.showBothUsername, !authorName.isEmpty, authorName != model.nameText {
      nameLabel.text = "\(model.nameText) @\(authorName)"
    }
    metaLabel.frame = plan.metaFrame
    var displayedMeta = model.metaText
    if plan.role == .reply, model.post.floor > 0 {
      // floor 已经是独立浅色胶囊；从轻量 meta 中去重，信息不变但层级更干净。
      let floorToken = "\(model.post.floor)楼"
      displayedMeta = displayedMeta
        .replacingOccurrences(of: " · \(floorToken)", with: "")
        .replacingOccurrences(of: "\(floorToken) · ", with: "")
      if displayedMeta == floorToken { displayedMeta = "" }
    }
    metaLabel.text = displayedMeta
    metaLabel.numberOfLines = plan.metaMaxLines
    metaLabel.lineBreakMode = plan.metaMaxLines == 0
      ? .byWordWrapping
      : .byTruncatingTail
    metaLabel.isHidden = plan.metaFrame.height <= 0
    metaLabel.textColor = TiebaAccessibleColors.metadata

    levelLabel.isHidden = plan.levelFrame == nil
    if let frame = plan.levelFrame {
      levelLabel.frame = frame
      // 文案由 plan 决定（头衔放不下时它已退成「Lv.N」）。
      levelLabel.text = plan.levelRenderText ?? model.levelText
      // 等级色恢复 Kotlin getIconColorByLevel + greifyColor(0.2) 的分档：
      // Lv1-3 青 / 4-9 蓝 / 10-15 橙 / 16-18 深橙 / 其余灰，字用等级色、底用 25% 同色。
      // 上一版统一成中性灰 chip 是把「颜色系统」误用到了语义色上：等级色不是主题色，
      // 它本身就是信息（一眼分辨老吧友/新号），不能跟着主题走。
      let levelTint = model.levelColor ?? model.palette.text
      levelLabel.textColor = levelTint
      levelLabel.backgroundColor = levelTint.withAlphaComponent(0.12)
      applyBadgeBorder(levelLabel, tint: levelTint)
    }
    lzLabel.isHidden = plan.lzFrame == nil
    if let frame = plan.lzFrame {
      lzLabel.frame = frame
      lzLabel.textColor = model.palette.primary
      lzLabel.backgroundColor = model.palette.primary.withAlphaComponent(0.12)
      applyBadgeBorder(lzLabel, tint: model.palette.primary)
    }
    floorLabel.isHidden = plan.floorFrame == nil
    if let frame = plan.floorFrame {
      floorLabel.frame = frame
      // E4：楼层号去灰底胶囊，改成纯文本「#3」+ 等宽数字 12pt；颜色 tertiaryLabel。
      floorLabel.text = "#\(model.post.floor)"
      floorLabel.textColor = .tertiaryLabel
      floorLabel.backgroundColor = .clear
      floorLabel.layer.borderWidth = 0
      floorLabel.layer.borderColor = nil
      floorLabel.font = TiebaPostRowLayout.floorFont
      floorLabel.accessibilityLabel = "第\(model.post.floor)楼"
    }
    hotLabel.isHidden = plan.hotFrame == nil
    if let frame = plan.hotFrame {
      hotLabel.frame = frame
      hotLabel.textColor = .secondaryLabel
      hotLabel.backgroundColor = .tertiarySystemFill
      applyBadgeBorder(hotLabel, tint: .secondaryLabel)
      hotLabel.accessibilityLabel = "高赞回复"
    }

    // 用户要求：主贴不显示 ⋯/赞/踩；回复只显示点赞（贴最右）。帧归零即视为隐藏。
    let showsLike = plan.likeFrame != .zero
    likeIcon.isHidden = !showsLike
    likeControl.isHidden = !showsLike
    likeIcon.frame = plan.likeIconFrame
    let likeSymbol = model.post.isAgree ? "heart.fill" : "heart"
    if lastLikeSymbolName != likeSymbol {
      lastLikeSymbolName = likeSymbol
      likeIcon.image = TiebaSymbols.image(likeSymbol, pointSize: 18, weight: .regular)
    }
    // 高赞回复用主色而非更淡的 tertiary 提示"这条值得先读"，只在未点赞时生效。
    let quietActionColor = isHotReply ? model.palette.primary : TiebaAccessibleColors.icon
    likeIcon.tintColor = model.post.isAgree ? model.palette.liked : quietActionColor
    likeControl.frame = plan.likeFrame
    likeLabel.isHidden = !showsLike || plan.likeCountFrame == nil
    if let frame = plan.likeCountFrame {
      likeLabel.frame = frame
      likeLabel.text = model.likeText
      // 小号操作文字始终走 ≥4.5:1 的 metadata；点赞状态由 heart.fill 与 accessibility 传达。
      likeLabel.textColor = TiebaAccessibleColors.metadata
    }
    if voiceOver {
      likeControl.isAccessibilityElement = true
      likeControl.accessibilityLabel = model.post.isAgree ? "取消点赞" : "点赞"
      likeControl.accessibilityHint = model.post.isAgree ? "双击取消点赞" : "双击点赞"
      likeControl.accessibilityValue = model.likeText.isEmpty ? nil : model.likeText
      likeControl.accessibilityTraits = model.post.isAgree ? [.button, .selected] : .button
    }
    let showsMenu = plan.menuFrame != .zero
    menuButton.isHidden = !showsMenu
    if showsMenu {
      menuButton.frame = plan.menuFrame
      if !hasConfiguredMenuIcon {
        hasConfiguredMenuIcon = true
        menuButton.setImage(TiebaSymbols.image("ellipsis", pointSize: 18, weight: .bold), for: .normal)
        menuButton.accessibilityHint = "复制、分享或复制链接"
      }
      menuButton.tintColor = TiebaAccessibleColors.icon
    }

    layoutInlineExtension(model: model, plan: plan, isHotReply: isHotReply, quietActionColor: quietActionColor)

    let likeStateChanged = previousIsAgree != nil && previousIsAgree != model.post.isAgree
    let likeCountChanged = previousIsAgree != nil && previousLikeText != model.likeText
    observedIsAgree = model.post.isAgree
    observedLikeText = model.likeText
    // M-B ①：列表滚动期装饰让位——点赞心/计数脉冲是「有戏」的反馈，但高速滚动时
    // 行在飞，动画只会被扫过去；闸门关时直接落终态（layer.transform 保持在 identity）。
    if window != nil, TiebaMotionWiring.allowsDecorativeMotion, likeStateChanged || likeCountChanged {
      TiebaInteractiveMotion.pulse(likeIcon, from: likeStateChanged ? 0.82 : 0.92)
      if likeCountChanged, likeLabel.isHidden == false {
        TiebaInteractiveMotion.pulse(likeLabel, from: 0.92)
      }
    }

    textNode.isHidden = plan.textFrame == nil
    if let frame = plan.textFrame {
      textNode.frame = frame
      let currentText = model.contentText
      assignedText = currentText
      textNode.lineSpacing = plan.contentLineSpacing
      textNode.maximumNumberOfLines = plan.contentMaxLines
      textNode.attributedText = currentText
      // 测量期已有一份完整 CoreText layout：宽度/文本一致就只贴结果，滚动中不再重排。
      // E7：文本是否仍是同一份先比**指针**（未升级的富文本与 plan 里存的是同一个对象），
      // 指针不同才退化成 isEqual 深比较 —— 长贴正文上每行跑一次全串比较是可测的主线程开销。
      if let layout = model.plan.contentLayout,
        abs(layout.constrainedSize.width - frame.width) < 0.5,
        let text = currentText
      {
        let cachedMatchesText = layout.attributedString === text
          || layout.attributedString?.isEqual(to: text) == true
        if cachedMatchesText {
          textNode.apply(cachedLayout: layout)
        } else {
          // 兜底：宽度变化或表情升级后文本变了，才重新排版。
          // 约束高度不参与行数判定：行数只看 maximumNumberOfLines（0 = 不限行），与 measureBody 同口径。
          _ = textNode.updateLayout(CGSize(width: frame.width, height: .greatestFiniteMagnitude))
        }
      } else {
        _ = textNode.updateLayout(CGSize(width: frame.width, height: .greatestFiniteMagnitude))
      }
      installTextAccessibility()
    } else {
      assignedText = nil
      textNode.attributedText = nil
      textAccessibilityOverlay.accessibilityElements = nil
    }
    layoutTextOverlays()

    blockedTipView.isHidden = plan.blockedTipFrame == nil
    if let frame = plan.blockedTipFrame {
      blockedTipView.frame = frame
      blockedTipIcon.frame = CGRect(x: 8, y: (frame.height - 12) / 2, width: 12, height: 12)
      blockedTipLabel.sizeToFit()
      blockedTipLabel.frame = CGRect(
        x: 24,
        y: (frame.height - blockedTipLabel.bounds.height) / 2,
        width: frame.width - 32,
        height: blockedTipLabel.bounds.height
      )
    }

    layoutImages(model: model, plan: plan)
    layoutMedia(model: model, plan: plan)
    videoPlaceholderView.isHidden = plan.videoPlaceholderFrame == nil
    if let frame = plan.videoPlaceholderFrame, let placeholder = model.videoPlaceholder {
      videoPlaceholderView.frame = frame
      videoPlaceholderView.configure(icon: placeholder.icon, text: placeholder.text, palette: model.palette)
    }
    layoutSubPosts(model: model, plan: plan)
    layoutPoll(model: model, plan: plan)
    layoutToolbar(model: model, plan: plan)
    loadEmoticonsIfNeeded(model: model)
  }

  /// 行内扩展动作宿主（投票/点踩）：帖子页 VC 实现；楼中楼/其他宿主为 nil。
  var inlineActionHost: TiebaPostRowInlineActionHost? {
    TiebaViewHosts.viewController(for: self) as? TiebaPostRowInlineActionHost
  }

  func applyPalette(_ palette: TiebaFeedRowPalette) {
    guard lastAppliedPalette != palette else { return }
    lastAppliedPalette = palette
    self.palette = palette
    titleLabel.textColor = palette.text
    // 正文颜色烘在 attributed 里（palette.text / 链接 palette.primary + 下划线），与 titleLabel 同法：
    // 换主题由 UITextView 时代的 textColor/linkTextAttributes 改为「随模型重建」，语义不变。
    avatarView?.backgroundColor = palette.avatarFallback
    blockedTipView.backgroundColor = .systemFill
    blockedTipLabel.textColor = TiebaAccessibleColors.metadata
    blockedTipIcon.tintColor = TiebaAccessibleColors.icon
    imageBadge.textColor = .white
    // 与 buildSubviews 里的规范值同源（黑 55%；改前这里是 45%，会把新规范覆盖回旧值）。
    imageBadge.backgroundColor = UIColor.black.withAlphaComponent(0.55)
    // 楼中楼预览是正文内的次级容器：只用低面积系统 fill 分层，
    // 不画深色描边、不叠阴影/材质。
    subPostsBox.backgroundColor = TiebaAccessibleColors.nestedSurface
    subPostsBox.layer.borderWidth = 0
    subPostsBox.layer.borderColor = UIColor.clear.cgColor
    floorLabel.textColor = .tertiaryLabel
    floorLabel.backgroundColor = .clear
    hotLabel.textColor = .secondaryLabel
    hotLabel.backgroundColor = .tertiarySystemFill
    applyPostRowSurface()
    applyFlatSurface()
    // 楼中楼正文颜色同样烘在 attributed 里（palette.text），与主贴正文一致。
    subPostsMoreLabel.textColor = palette.primary
    // hero masthead 不是卡：底色透明，只用 typography 分组。
    toolbarView.backgroundColor = .clear
    toolbarView.layer.borderWidth = 0
    toolbarView.layer.borderColor = UIColor.clear.cgColor
    toolbarReplyLabel.textColor = palette.text
    if toolbarPillsInstalled {
      seeLzButton.tintColor = palette.primary
      sortButton.tintColor = palette.primary
    }
    updateToolbarPills(observeState: false)
    videoView?.applyPalette(palette)
    audioView?.applyPalette(palette)
    // F-B/F-C：投票卡与踩按钮的颜色都在配置时现取 palette，主题切换后重贴一次。
    if let model {
      layoutInlineExtension(
        model: model,
        plan: model.plan,
        isHotReply: model.plan.role == .reply && model.isLz == false && model.post.agreeNum >= 20,
        quietActionColor: model.palette.primary
      )
      layoutPoll(model: model, plan: model.plan)
    }
  }

  /// 帖子内部固定扁平：主贴、父楼摘要、楼层回复共用同一条纯内容表面。
  /// 首次配置和换主题都走这里，避免两份 role switch 漂移。
  /// [Alpha 混合] 楼主行（固定扁平）按当前外观档设楼层底色与不透明声明。
  /// 卡面 cardView 恒为 clear（applyPostRowSurface），因此只声明行自身不透明，
  /// 不碰 cardView.isOpaque（透明底 + opaque 是无效声明）。
  func applyFlatSurface() {
    let flat = TiebaListAppearance.isFlat
    isOpaque = flat
    backgroundColor = flat ? TiebaListAppearance.pageBackground : .clear
  }

  /// 外观档（卡片 ↔ 扁平）切换后由列表容器对在屏行调用（行实例重配复用，
  /// isOpaque / 行底色不会自动回退）。
  func refreshFlatSurface() {
    applyFlatSurface()
  }

  /// VoiceOver 开关后按新开关状态补建/清空正文链接树（此前由每行自己的
  /// 通知触发，现由列表容器统一分发）。
  func refreshForVoiceOverStatusChange() {
    voiceOverStatusDidChange()
  }

  private func applyPostRowSurface() {
    cardView.backgroundColor = .clear
    cardView.layer.cornerRadius = 0
    cardView.layer.borderWidth = 0
    cardView.layer.borderColor = UIColor.clear.cgColor
    cardView.layer.shadowOpacity = 0
    cardView.layer.shadowPath = nil
  }

  /// ROUND2 U2：徽标统一「圆角 + 1px 同色描边」令牌（TiebaPostRowLayout.badgeBorder*）。
  /// 圆角在 buildSubviews 里一次设定（badgeRadius），这里只补描边；填充色仍由各分支给。
  /// 只用一条线（不再叠外框），从根上避免「方框套方框」。主题切换时行会重配，
  /// 但 layer 颜色是 CGColor 快照，所以描边色按当前 trait 显式解析一次。
  private func applyBadgeBorder(_ label: UILabel, tint: UIColor) {
    let scale = max(traitCollection.displayScale, 1)
    label.layer.borderWidth = TiebaPostRowLayout.badgeBorderWidth(scale)
    label.layer.borderColor = TiebaPostRowLayout.badgeBorderColor(tint)
      .resolvedColor(with: traitCollection)
      .cgColor
  }

  func prepareForReuse() {
    // 复用行可能还挂着上一行的长按编辑菜单：不清掉的话菜单会指向复用后的楼层
    //（复制到别人的内容），先撤菜单再清状态。
    rowBlankMenu = nil
    rowBlankMenuInteraction?.dismissMenu()
    // 复用楼层可能跨越了外观档切换：先按当前档刷不透明声明。
    applyFlatSurface()
    // 复用复位契约（TiebaEntrance 文件头）：只清自持状态、不清 layer 上的在途入场动画，
    // 首屏入场未播完就滚动时，from 值（opacity 0 / y+12）会压住复用后的新楼层。
    TiebaEntrance.cancel(on: self)
    model = nil
    appliedModel = nil
    observedIsAgree = nil
    observedLikeText = ""
    observedIsDisagree = nil
    observedDisagreeText = ""
    observedPolledIndexes = nil
    pollCardView.isHidden = true
    for control in pollOptionViews {
      control.isHidden = true
    }
    observedToolbarSeeLz = nil
    observedToolbarSort = nil
    var pressControls: [UIControl] = [menuButton, likeControl, disagreeControl, subPostsControl]
    if toolbarPillsInstalled { pressControls += [seeLzButton, sortButton] }
    for control in pressControls {
      TiebaInteractiveMotion.reset(control)
    }
    TiebaInteractiveMotion.reset(subPostsBox)
    TiebaInteractiveMotion.reset(likeIcon)
    TiebaInteractiveMotion.reset(likeLabel)
    // M-B ③：复用行可能停在 TiebaLiquidAnimation 的按压缩态（触点被回收不一定收到
    // touchCancel），这里清掉 liquid 弹簧并把 layer.transform 回正，否则新行首帧是 0.97。
    for control in pressControls {
      TiebaMotionWiring.resetPressFeedback(pressFeedbackView(for: control))
    }
    TiebaMotionWiring.resetPressFeedback(subPostsBox)
    floorLabel.isHidden = true
    hotLabel.isHidden = true
    cardView.layer.shadowOpacity = 0
    cardView.layer.shadowPath = nil
    imageScrollView.contentOffset = .zero
    assignedText = nil
    emojiCallbackGeneration += 1
    emojiUpgradeScheduled = false
    gifProbeGenerations.removeAll(keepingCapacity: true)
    cancelImageWorkForOffscreen()
    imageLoadRowKey = ""
    titleLabel.attributedText = nil
    textNode.maximumNumberOfLines = 0
    textNode.layer.drawsAsynchronously = true
    textNode.attributedText = nil
    textSelectionNode?.cancelSelection()
    clearLinkHighlight()
    for view in imageViews {
      // 在途请求必须取消（与 TiebaFeedRowView.resetContent / TiebaSimpleRows 同纪律，
      // 文件头写明）：否则旧 displayProcessor 请求照常解码并写缓存，位图贴在复用后的
      // 隐藏视图上。GIF 侧必须走 prepareForGIFReuse()：它 = recycle()，
      // 停表 + **真释放帧缓存** + 释放 CGImageSource（老的 Gifu 只暂停 animator，
      // 帧缓冲一个都不放，滚动一遍就把沿途所有 GIF 的整窗帧攒在内存里）。
      cancelRequest(for: view)
      // GIF 的 Nuke ImageTask 是手挂的，不在 NukeExtensions 的视图关联里，得单独取消（P2-5）。
      tiebaCancelGifLoad(view)
      view.prepareForGIFReuse()
      view.image = nil
      view.alpha = 1
      view.clipsToBounds = false
    }
    for view in imagePlaceholderViews { view.isHidden = true }
    for node in subPostTextNodes { node.attributedText = nil }
    videoView?.prepareForReuse()
    audioView?.prepareForReuse()
    videoView?.removeFromSuperview()
    audioView?.removeFromSuperview()
    videoView = nil
    audioView = nil
    imageBadge.isHidden = true
    // E7：清空 GIF 角标字典（旧版只 isHidden，复用 N 张图后字典里堆满已换行的角标 label）。
    removeGifBadges()
  }

  /// 首屏入场统一收敛到 TiebaEntrance（唯一实现：opacity 0→1 + translateY 8→0、
  /// 190ms、stagger 22ms、Reduce Motion 直接静态显示）；滚动甩动期装饰动效让位。
  func playEntrance(index: Int) {
    TiebaEntrance.cancel(on: self)
    layer.opacity = 1
    layer.transform = CATransform3DIdentity
    guard TiebaMotionWiring.allowsDecorativeMotion else { return }
    TiebaEntrance.play(on: self, index: index)
  }

  /// 只重贴工具栏（翻页页码变化）：正文/图片/行高都没变，走这条就不用重排一次
  /// CoreText、也不用重新测量（TiebaThreadViewController.rebuild 调用）。
  func refreshToolbar() {
    guard let model else { return }
    layoutToolbar(model: model, plan: model.plan)
  }

  func updateToolbarPills(
    animateSelection: Bool = false,
    observeState: Bool = true
  ) {
    guard let toolbar = model?.toolbar else { return }
    installToolbarPillsIfNeeded()
    let previousSeeLz = observeState ? observedToolbarSeeLz : nil
    let previousSort = observeState ? observedToolbarSort : nil
    if observeState {
      observedToolbarSeeLz = toolbar.seeLz
      observedToolbarSort = toolbar.sort
    }
    configurePill(seeLzButton, title: "只看楼主", selected: toolbar.seeLz, palette: palette)
    // 排序药丸：离开默认档（热门）才加亮，箭头表明点开是三档菜单。
    let selected = toolbar.sort != .hot
    let color = (selected ? palette.primary : TiebaAccessibleColors.metadata)
      .resolvedColor(with: traitCollection)
    if cachedSortChevronImage == nil || cachedSortChevronTint?.isEqual(color) != true {
      cachedSortChevronTint = color
      cachedSortChevronImage = UIImage(
        systemName: "chevron.down",
        withConfiguration: TiebaPostRowLayout.pillChevronConfig
      )?.withTintColor(color, renderingMode: .alwaysOriginal)
    }
    sortButton.setImage(cachedSortChevronImage, for: .normal)
    sortButton.semanticContentAttribute = .forceRightToLeft
    configurePill(sortButton, title: toolbar.sort.title, selected: selected, palette: palette)
    if let cachedMenu = cachedSortMenus[toolbar.sort] {
      sortButton.menu = cachedMenu
    } else {
      let menu = UIMenu(children: TiebaThreadSort.allCases.map { option in
        UIAction(title: option.title, state: option == toolbar.sort ? .on : .off) { [weak self] _ in
          self?.onEvent?(.selectSort(option))
        }
      })
      cachedSortMenus[toolbar.sort] = menu
      sortButton.menu = menu
    }
    seeLzButton.accessibilityLabel = "只看楼主"
    seeLzButton.accessibilityValue = toolbar.seeLz ? "已开启" : "已关闭"
    seeLzButton.accessibilityTraits = toolbar.seeLz ? [.button, .selected] : .button
    sortButton.accessibilityLabel = "回复排序"
    sortButton.accessibilityValue = toolbar.sort.title
    sortButton.accessibilityHint = "打开热门、正序、倒序菜单"
    guard animateSelection, window != nil, TiebaMotionWiring.allowsDecorativeMotion else {
      return
    }
    if let previousSeeLz, previousSeeLz != toolbar.seeLz {
      TiebaInteractiveMotion.pulse(seeLzButton, from: 0.94)
    }
    if let previousSort, previousSort != toolbar.sort {
      TiebaInteractiveMotion.pulse(sortButton, from: 0.94)
    }
  }

  private func configurePill(_ button: UIButton, title: String, selected: Bool, palette: TiebaFeedRowPalette) {
    button.setTitle(title, for: .normal)
    let titleColor = selected ? palette.primary : TiebaAccessibleColors.metadata
    button.setTitleColor(titleColor, for: .normal)
    button.setTitleColor(titleColor, for: .highlighted)
    button.layer.borderWidth = 0
    button.layer.borderColor = UIColor.clear.cgColor
    // 白底玻璃：选中态用主色极淡 tint，未选中保持玻璃本色（不再填灰）。
    let background = selected
      ? palette.primary.withAlphaComponent(0.18)
      : UIColor.clear
    if let pill = button as? TiebaPostPillButton {
      button.backgroundColor = .clear
      pill.setPill(background: background)
    } else {
      button.backgroundColor = background
    }
  }

  private func loadEmoticonsIfNeeded(model: TiebaPostRowModel) {
    let missing = model.missingEmoticons
    guard !missing.isEmpty else { return }
    let key = model.pageKey
    let index = model.index
    let callbackGeneration = emojiCallbackGeneration
    TiebaEmoticonCache.shared.load(missing) { [weak self] in
      guard let self, self.model?.pageKey == key, self.model?.index == index,
            self.emojiCallbackGeneration == callbackGeneration else { return }
      // 一行有 N 个表情就回调 N 次：同一 runloop 内只排一次升级/重排（合并成一次），
      // 避免每到一个表情就重贴正文 + 重排 TextNode（列表里最贵的一笔）。
      guard !self.emojiUpgradeScheduled else { return }
      self.emojiUpgradeScheduled = true
      // 短去抖（30ms）：同一行多张表情陆续到达时合并成一次升级/重排，而不是每个回调一次。
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
        guard let self, self.emojiCallbackGeneration == callbackGeneration,
              let current = self.model, current.pageKey == key, current.index == index else { return }
        self.emojiUpgradeScheduled = false
        self.upgradeEmojiTexts(for: current)
      }
    }
  }

  /// 表情图到达后的合并升级：正文按 assignedText 身份挡重复；楼中楼按节点当前
  /// attributed 身份/相等性挡重复，未变的子楼不重贴也不重排。
  private func upgradeEmojiTexts(for current: TiebaPostRowModel) {
    let texts = current.upgradeTexts()
    if self.assignedText !== texts.text {
      self.assignedText = texts.text
      self.textNode.attributedText = texts.text
      // 表情是附件（尺寸由 run delegate 定），换图不改行高，但必须重排一次才会重画。
      if self.textNode.bounds.width > 0 {
        _ = self.textNode.updateLayout(CGSize(width: self.textNode.bounds.width, height: .greatestFiniteMagnitude))
      }
      self.installTextAccessibility()
    }
    for (idx, node) in subPostTextNodes.enumerated() where !node.isHidden {
      let next = texts.subs.indices.contains(idx) ? texts.subs[idx] : nil
      let currentText = node.attributedText
      if currentText === next || (currentText == nil && next == nil) { continue }
      if let currentText, let next, currentText.isEqual(to: next) { continue }
      node.attributedText = next
      if node.bounds.width > 0 {
        _ = node.updateLayout(CGSize(width: node.bounds.width, height: .greatestFiniteMagnitude))
      }
    }
  }
}
