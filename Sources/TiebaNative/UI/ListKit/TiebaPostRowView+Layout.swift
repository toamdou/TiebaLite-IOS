// TiebaPostRowView+Layout.swift — 帖子行视图的子视图装配与帧布局（TiebaPostRowView 拆分片）。
//
// 职责：buildSubviews 一次性装配、各 layout*(model:plan:) 按 plan 摆 frame（图片带/楼中楼/工具栏/
// 投票卡/正文覆盖层）、头像配置与图片几何查询（imageRect）。成员逐字搬自 TiebaPostRowView.swift
// （行为不变）；配置见 +Configure，事件见 +Action，GIF 角标/内联媒体/指针悬停见 +Chrome。
// 存储属性与 override 仍留在主文件类体；跨文件访问的 private 成员按需放宽为 internal。

import AVFoundation
import AVKit
import UIKit
import Nuke
import NukeExtensions

extension TiebaPostRowView {
  func refreshPoll(for postId: String) {
    guard let model, model.post.id == postId else { return }
    layoutPoll(model: model, plan: model.plan)
  }

  // MARK: 子视图装配

  /// F-B：投票卡的贴帧与状态。宿主不支持（楼中楼父卡）或帖内无投票时整卡隐藏。
  /// 只在已选集合变化时给整张卡一只合成层脉冲，不做逐帧/约束动画。
  func layoutPoll(model: TiebaPostRowModel, plan: TiebaPostRowPlan) {
    let polled = model.post.poll?.polledIndexes ?? []
    let previousPolled = observedPolledIndexes
    observedPolledIndexes = polled
    if window != nil, TiebaMotionWiring.allowsDecorativeMotion, let previousPolled,
      previousPolled != polled
    {
      TiebaInteractiveMotion.pulse(pollCardView, from: 0.985)
    }
    guard let cardFrame = plan.pollCardFrame,
      let poll = model.post.poll,
      poll.options.isEmpty == false,
      let host = inlineActionHost
    else {
      pollCardView.isHidden = true
      return
    }
    pollCardView.isHidden = false
    pollCardView.frame = cardFrame
    TiebaDesignSystem.Surface.applyInset(to: pollCardView)
    let palette = model.palette
    let offsetX = -cardFrame.minX
    let offsetY = -cardFrame.minY
    pollTitleLabel.isHidden = plan.pollTitleFrame == nil
    if let frame = plan.pollTitleFrame {
      pollTitleLabel.frame = frame.offsetBy(dx: offsetX, dy: offsetY)
      pollTitleLabel.attributedText = TiebaSimpleText.makeAttributed(
        text: poll.title,
        font: TiebaPostRowLayout.pollTitleFont,
        lineHeight: max(
          TiebaPostRowLayout.pollTitleLineHeight,
          ceil(TiebaPostRowLayout.pollTitleFont.lineHeight)
        ),
        truncating: false
      )
      pollTitleLabel.textColor = palette.text
    }
    let draft = host.pollSelection(for: model.post.id)
    let voted = poll.isPolled || !poll.polledIndexes.isEmpty
    let editable = !poll.isClosed && !voted && !draft.pending
    let choices = voted ? Set(poll.polledIndexes) : draft.choices
    if let frame = plan.pollSubmitFrame {
      pollSubmit.frame = frame.offsetBy(dx: offsetX, dy: offsetY)
      pollSubmit.titleLabel?.font = TiebaPostRowLayout.actionFont
      let title = voted ? "已投票" : (draft.pending ? "正在提交" : (poll.isClosed ? "已截止" : "提交投票"))
      pollSubmit.setTitle(title, for: .normal)
      pollSubmit.isEnabled = editable && !choices.isEmpty
    }
    ensurePollOptionViews(count: poll.options.count)
    for (index, option) in poll.options.enumerated() {
      let control = pollOptionViews[index]
      if plan.pollOptionFrames.indices.contains(index) {
        control.isHidden = false
        control.frame = plan.pollOptionFrames[index].offsetBy(dx: offsetX, dy: offsetY)
      } else {
        control.isHidden = true
      }
      control.configure(poll: poll, option: option, palette: palette,
                        chosen: choices.contains(option.index), interactive: editable && option.index > 0)
    }
    pollMetaLabel.isHidden = plan.pollMetaFrame == nil
    if let frame = plan.pollMetaFrame {
      pollMetaLabel.frame = frame.offsetBy(dx: offsetX, dy: offsetY)
      pollMetaLabel.font = TiebaPostRowLayout.pollMetaFont
      pollMetaLabel.text = TiebaPostRowLayout.pollMetaText(poll)
      pollMetaLabel.textColor = TiebaAccessibleColors.metadata
    }
  }

  /// 选项行按需增删：一屏只会有一两张投票卡，多出来的实例在下次进投票帖时复用。
  private func ensurePollOptionViews(count: Int) {
    while pollOptionViews.count < count {
      let control = TiebaPollOptionControl(frame: .zero)
      control.addTarget(self, action: #selector(handlePollOption(_:)), for: .touchUpInside)
      pollCardView.addSubview(control)
      pollOptionViews.append(control)
    }
    while pollOptionViews.count > count {
      pollOptionViews.removeLast().removeFromSuperview()
    }
  }

  /// 标题长按「复制标题」交互：仅在有标题的角色/行首次 apply 时安装一次。
  /// 标题是 UILabel（不是 TextNode），默认 isUserInteractionEnabled = false，
  /// 于是「长按标题复制」完全打不到。这里挂一套自己的编辑菜单交互：
  /// 长按出「复制标题」，与正文的选词菜单同观感、同触感。
  func installTitleInteractionIfNeeded() {
    guard titleMenuInteraction == nil else { return }
    titleLabel.isUserInteractionEnabled = true
    let titlePress = UILongPressGestureRecognizer(
      target: self,
      action: #selector(handleTitleLongPress(_:))
    )
    titlePress.minimumPressDuration = 0.35
    titleLabel.addGestureRecognizer(titlePress)
    let titleMenuInteraction = UIEditMenuInteraction(delegate: self)
    titleLabel.addInteraction(titleMenuInteraction)
    self.titleMenuInteraction = titleMenuInteraction
  }

  func makeSelection(for textNode: TiebaImmediateTextNode) -> TiebaTextSelectionNode {
    // 选择层：长按 0.3s 起选、拖手柄改选、抬手弹菜单。选区颜色用系统语义色（随深浅色自适应，
    // 不依赖应用强调色），与系统文本框的选区观感一致。
    let editMenuInteraction = UIEditMenuInteraction(delegate: self)
    let selectionNode = TiebaTextSelectionNode(
      theme: TiebaTextSelectionTheme(
        selection: UIColor.label.withAlphaComponent(0.2),
        knob: .label,
        isDark: traitCollection.userInterfaceStyle == .dark
      ),
      target: TiebaTextSelectionTarget(textNode: textNode),
      updateIsActive: { [weak self] isActive in
        // 起选时收起链接高亮：同一块区域不该同时出现两种高亮。
        if isActive { self?.clearLinkHighlight() }
      },
      rootView: { [weak self] in
        self.flatMap { TiebaViewHosts.viewController(for: $0)?.view }
      },
      presentMenu: { [weak self] anchor, rect, items in
        self?.selectionMenuInteraction = editMenuInteraction
        self?.presentSelectionMenu(on: anchor, rect: rect, items: items)
      },
      dismissMenu: {
        editMenuInteraction.dismissMenu()
      },
      performAction: { [weak self] string, action in
        self?.performSelectionAction(string: string, action: action)
      }
    )
    selectionNode.enableQuote = false
    selectionNode.enableTranslate = false
    selectionNode.canBeginSelection = { [weak self, weak selectionNode, weak textNode] point in
      // 链接上不起选择：否则按住链接会弹出选词菜单，看不见该链接的按压高亮。
      guard let self, let selectionNode, let textNode else { return false }
      return self.linkAttribute(at: textNode.convert(point, from: selectionNode), node: textNode) == nil
    }
    // 点链接：轻点直接打开；按住 ≥0.1s 出跨行高亮、抬手打开。tap 等 press 失败 ⇒ 两条路互斥，不会开两次。
    let linkPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLinkPress))
    linkPress.minimumPressDuration = 0.1
    linkPress.allowableMovement = 12
    linkPress.cancelsTouchesInView = false
    // 只按在**链接上**才允许开始（见文件末尾 UIGestureRecognizerDelegate 扩展）：它若在 0.1s
    // 无条件 began，UIKit 会取消同一视图上仍在等 0.3s 的选择手势 —— 那是「长按正文弹不出菜单」的第二个原因。
    linkPress.delegate = self
    if textNode === self.textNode { linkPressRecognizer = linkPress }
    let textTap = UITapGestureRecognizer(target: self, action: #selector(handleTextTap))
    textTap.require(toFail: linkPress)
    selectionNode.addGestureRecognizer(linkPress)
    selectionNode.addGestureRecognizer(textTap)
    // 编辑菜单（拷贝/全选/查询…）走系统的 UIEditMenuInteraction：装配期就挂到选择层上，
    // 长按选词时由 presentSelectionMenu 弹出（自绘选择没有系统文本框那套免费菜单，必须自己装这一件）。
    selectionNode.addInteraction(editMenuInteraction)
    addSubview(selectionNode)
    return selectionNode
  }

  func clearParagraphs(keeping count: Int = 0) {
    while paragraphViews.count > count {
      let views = paragraphViews.removeLast()
      views.selection.cancelSelection()
      views.selection.removeFromSuperview()
      views.node.removeFromSuperview()
      views.links.removeFromSuperview()
    }
  }

  func layoutParagraphs(_ model: TiebaPostRowModel) {
    guard let source = model.contentText else { clearParagraphs(); return }
    clearParagraphs(keeping: model.plan.paragraphs.count)
    for (index, paragraph) in model.plan.paragraphs.enumerated() {
      guard NSMaxRange(paragraph.range) <= source.length else { clearParagraphs(keeping: index); return }
      if index == paragraphViews.count {
        let node = TiebaImmediateTextNode()
        node.isUserInteractionEnabled = false
        node.layer.drawsAsynchronously = true
        node.truncationType = .end
        addSubview(node)
        let links = UIView()
        links.isUserInteractionEnabled = false
        addSubview(links)
        let selection = makeSelection(for: node)
        paragraphViews.append(ParagraphViews(node: node, selection: selection, links: links))
      }
      let views = paragraphViews[index]
      let node = views.node
      let text = source.attributedSubstring(from: paragraph.range)
      if node.frame == paragraph.frame, node.maximumNumberOfLines == paragraph.limit,
         node.lineSpacing == model.plan.contentLineSpacing, node.attributedText?.isEqual(to: text) == true { continue }
      views.selection.cancelSelection()
      views.links.frame = paragraph.frame
      views.selection.frame = paragraph.frame
      node.frame = paragraph.frame
      node.maximumNumberOfLines = paragraph.limit
      node.lineSpacing = model.plan.contentLineSpacing
      node.attributedText = text
      if paragraph.layout.attributedString?.isEqual(to: text) == true {
        node.apply(cachedLayout: paragraph.layout)
      } else {
        _ = node.updateLayout(CGSize(width: paragraph.frame.width, height: .greatestFiniteMagnitude))
      }
      installAccessibility(node: node, overlay: views.links)
    }
  }

  func buildSubviews() {
    addSubview(cardView)
    heroMetaControl.isHidden = true
    heroMetaControl.addTarget(self, action: #selector(handleHeroMeta), for: .touchUpInside)
    heroMetaControl.isAccessibilityElement = true
    heroMetaControl.accessibilityTraits = .button
    heroMetaControl.accessibilityHint = "查看作者"
    addSubview(heroMetaControl)
    // 标题交互（长按复制）按需安装：回复行没有标题，不在每条新 cell 预建手势+编辑菜单。
    titleLabel.numberOfLines = TiebaPostRowLayout.titleLineLimit
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.isHidden = true
    titleLabel.accessibilityTraits = .header
    addSubview(titleLabel)
    addSubview(avatarControl)
    avatarControl.addTarget(self, action: #selector(handleAvatar), for: .touchUpInside)
    nameLabel.numberOfLines = 1
    nameLabel.font = TiebaPostRowLayout.nameFont
    addSubview(nameLabel)
    metaLabel.numberOfLines = 2
    metaLabel.font = TiebaPostRowLayout.metaFont
    addSubview(metaLabel)
    for label in [levelLabel, lzLabel, floorLabel, hotLabel] {
      label.textAlignment = .center
      // E4：徽标从 4pt 生硬小方框改 micro 6pt 圆角（C 队 Radius.micro 落地前的本地口径）。
      label.layer.cornerRadius = TiebaPostRowLayout.badgeRadius
      label.layer.cornerCurve = .continuous
      label.clipsToBounds = true
      addSubview(label)
    }
    levelLabel.font = TiebaPostRowLayout.badgeFont
    lzLabel.font = TiebaPostRowLayout.lzFont
    lzLabel.text = "楼主"
    lzLabel.layer.cornerRadius = 4
    lzLabel.textColor = UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor(red: 0.67, green: 0.83, blue: 1, alpha: 1)
        : UIColor(red: 0.05, green: 0.3, blue: 0.64, alpha: 1)
    }
    lzLabel.backgroundColor = UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor(red: 0.08, green: 0.18, blue: 0.29, alpha: 1)
        : UIColor(red: 0.88, green: 0.93, blue: 1, alpha: 1)
    }
    // 楼层号已改成纯文本（等宽数字、无底色），圆角与底色都不再需要。
    floorLabel.font = TiebaPostRowLayout.floorFont
    floorLabel.layer.cornerRadius = 0
    floorLabel.isHidden = true
    hotLabel.font = TiebaPostRowLayout.lzFont
    hotLabel.text = "高赞"
    hotLabel.isHidden = true
    addSubview(likeIcon)
    likeIcon.isAccessibilityElement = false
    // M-B ⑤：点赞计数等宽数字，数字变化（999→1.0万）不抖宽。
    likeLabel.font = TiebaFont.tabular(TiebaPostRowLayout.actionFont)
    likeLabel.isAccessibilityElement = false
    addSubview(likeLabel)
    addSubview(likeControl)
    likeControl.addTarget(self, action: #selector(handleAgree), for: .touchUpInside)
    addSubview(menuButton)
    menuButton.addTarget(self, action: #selector(handleMenu), for: .touchUpInside)
    menuButton.accessibilityLabel = "更多操作"

    // 正文四层（自下而上）：TextNode 文本 → 链接按压高亮 → 无障碍元素层 → 选择层。
    // 选择/高亮/无障碍都读 textNode.cachedLayout 的矩形，因此不会与绘制差半像素。
    textNode.maximumNumberOfLines = 0
    textNode.truncationType = .end
    textNode.isUserInteractionEnabled = false
    addSubview(textNode)
    linkHighlightNode.isUserInteractionEnabled = false
    linkHighlightNode.isHidden = true
    addSubview(linkHighlightNode)
    textAccessibilityOverlay.isUserInteractionEnabled = false
    textAccessibilityOverlay.backgroundColor = .clear
    addSubview(textAccessibilityOverlay)

    textSelectionNode = makeSelection(for: textNode)

    blockedTipView.layer.cornerRadius = TiebaDesignSystem.Radius.media
    blockedTipView.layer.cornerCurve = .continuous
    blockedTipIcon.image = UIImage(
      systemName: "eye.slash",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .regular)
    )
    blockedTipView.addSubview(blockedTipIcon)
    blockedTipLabel.text = "内容已屏蔽"
    blockedTipLabel.font = TiebaSimpleText.bodyFont(
      size: TiebaDesignSystem.Typography.meta, weight: .regular
    )
    blockedTipView.addSubview(blockedTipLabel)
    addSubview(blockedTipView)



    imageScrollView.showsHorizontalScrollIndicator = false
    imageScrollView.backgroundColor = .clear
    imageScrollView.delegate = self
    imageScrollView.isHidden = true
    addSubview(imageScrollView)
    // 改前症状：「+N」角标是 15pt / 黑 45% / 圆角 8，与同图带的 GIF 角标及信息流规范
    //（11pt / 黑 55% / 圆角 10）两套风格，末图同时有 GIF 与 +N 时两个角标不同款。
    // 改后行为：与信息流规范同款（字号/底色/圆角三处对齐，位置由帧计划给、不动）。
    imageBadge.isAccessibilityElement = false
    imageBadge.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.caption, weight: .semibold
    )
    imageBadge.textAlignment = .center
    imageBadge.textColor = .white
    imageBadge.backgroundColor = UIColor.black.withAlphaComponent(0.55)
    imageBadge.layer.cornerRadius = TiebaDesignSystem.Radius.media
    imageBadge.layer.cornerCurve = .continuous
    imageBadge.clipsToBounds = true
    // GIF 角标样式（用户口径：无底纯白字 + 阴影，不要胶囊底）已收进 makeGifBadge()，见文件内。

    subPostsControl.addTarget(self, action: #selector(handleSubPosts), for: .touchUpInside)
    subPostsControl.isAccessibilityElement = true
    subPostsControl.accessibilityLabel = "查看楼中楼"
    subPostsControl.accessibilityHint = "打开这段对话"
    subPostsControl.accessibilityTraits = .button
    subPostsBox.isUserInteractionEnabled = false
    subPostsBox.isHidden = true
    subPostsBox.backgroundColor = .secondarySystemBackground
    subPostsBox.layer.cornerRadius = 10
    subPostsBox.layer.cornerCurve = .continuous
    addSubview(subPostsBox)
    // 行底/主卡内分隔发丝线：几何由 plan 给（reply 行底 / hero 工具栏上方）。
    hairlineView.isUserInteractionEnabled = false
    hairlineView.isHidden = true
    addSubview(hairlineView)
    // 父楼「展开全文」：贴右对齐的小按钮（只在父楼 5 行放不下时出现）。
    contextExpandButton.setTitle("展开全文", for: .normal)
    contextExpandButton.titleLabel?.font = TiebaPostRowLayout.actionFont
    contextExpandButton.contentHorizontalAlignment = .right
    contextExpandButton.isHidden = true
    contextExpandButton.addTarget(
      self,
      action: #selector(handleContextExpand),
      for: .touchUpInside
    )
    addSubview(contextExpandButton)
    addSubview(subPostsControl)
    for _ in 0..<TiebaPostRowLayout.previewLimit {
      let text = TiebaImmediateTextNode()
      // 楼中楼预览**两行截断**：maximumNumberOfLines + truncationType(.end) —— 与 plan 里的
      // measureBody(maxLines: 2) 同一口径（TextNode 自排自量，不再有第二套 TextKit 测量）。
      text.maximumNumberOfLines = 2
      text.truncationType = .end
      text.isUserInteractionEnabled = false
      addSubview(text)
      subPostTextNodes.append(text)
    }
    subPostsMoreLabel.font = TiebaPostRowLayout.moreFont
    subPostsMoreLabel.numberOfLines = 0
    subPostsMoreLabel.isAccessibilityElement = false
    subPostsMoreLabel.lineBreakMode = .byWordWrapping
    addSubview(subPostsMoreLabel)

    // F-B 投票卡容器：与楼中楼预览同档的次级嵌套面（secondary surface / 10 圆角，
    // 无描边/阴影，不形成卡中卡）。
    pollCardView.isHidden = true
    TiebaDesignSystem.Surface.applyInset(to: pollCardView)
    pollCardView.clipsToBounds = true
    addSubview(pollCardView)
    pollTitleLabel.numberOfLines = TiebaPostRowLayout.pollTitleLineLimit
    pollTitleLabel.lineBreakMode = .byTruncatingTail
    pollCardView.addSubview(pollTitleLabel)
    pollSubmit.addTarget(self, action: #selector(submitPoll), for: .touchUpInside)
    pollCardView.addSubview(pollSubmit)
    pollMetaLabel.numberOfLines = 0
    pollCardView.addSubview(pollMetaLabel)

    addSubview(toolbarView)
    toolbarView.isHidden = true
    // M-B ⑤：回复数（操作栏右侧计数）等宽数字，滚动/刷新时宽度不跳。
    toolbarReplyLabel.font = TiebaFont.tabular(TiebaPostRowLayout.replyCountFont)
    toolbarReplyLabel.accessibilityTraits = .header
    toolbarReplyLabel.numberOfLines = 0
    // 标签与药丸挂在**行视图**上：plan 的 toolbarTextFrame/toolbarSeeLzFrame/
    // toolbarSortFrame 都是行坐标，挂进 toolbarView 会再叠一次 toolbarFrame 的
    // 偏移（整条只剩空底，用户实证"只看楼主那一行显示不出来"）。
    addSubview(toolbarReplyLabel)
    installPressFeedback()
    installPointerInteractions()
  }

  /// E7：两只仅主贴用的玻璃胶囊延后到真正出现 toolbar 的行再装配（回复行完全不建）。
  func installToolbarPillsIfNeeded() {
    guard !toolbarPillsInstalled else { return }
    toolbarPillsInstalled = true
    seeLzButton.titleLabel?.font = TiebaPostRowLayout.pillFont
    seeLzButton.layer.cornerCurve = .continuous
    seeLzButton.addTarget(self, action: #selector(handleToggleSeeLz), for: .touchUpInside)
    sortButton.titleLabel?.font = TiebaPostRowLayout.pillFont
    sortButton.layer.cornerCurve = .continuous
    // 排序药丸 = 菜单按钮：点一下弹三档直接选，不再"点好几次"循环（菜单在
    // updateToolbarPills 里按当前档位重建）。
    sortButton.showsMenuAsPrimaryAction = true
    addSubview(seeLzButton)
    addSubview(sortButton)
    attachPressFeedback(to: [seeLzButton, sortButton])
    installHoverPointerInteractions(for: [seeLzButton, sortButton])
  }

  /// 头像尺寸随行角色变化（主贴 40 / 回复 36）：TiebaForumAvatarView 的边长在
  /// init 里定死，尺寸变了只能重建（同一个 cell 复用成另一种行时才会发生）。
  func configureAvatar(model: TiebaPostRowModel, frame: CGRect) {
    guard frame.width > 0.5, frame.height > 0.5 else {
      avatarView?.isHidden = true
      avatarControl.isHidden = true
      return
    }
    avatarView?.isHidden = false
    avatarControl.isHidden = false
    if avatarView?.bounds.width != frame.width {
      avatarView?.removeFromSuperview()
      let view = TiebaForumAvatarView(size: frame.width)
      insertSubview(view, belowSubview: avatarControl)
      avatarView = view
      // 指针悬停只对 iPad 有语义；iPhone 上不建交互对象（E7 门控）。
      avatarPointerInteraction = UIDevice.current.userInterfaceIdiom == .pad
        ? TiebaPointerInteraction(
          view: avatarControl,
          customInteractionView: view,
          style: .circle(nil)
        )
        : nil
    }
    avatarView?.backgroundColor = model.palette.avatarFallback
    avatarView?.frame = frame
    avatarView?.configure(url: model.avatarURL?.absoluteString ?? "", initial: model.nameText)
  }

  func layoutImages(model: TiebaPostRowModel, plan: TiebaPostRowPlan) {
    // 混排图直接挂在行内，避免跨段滚动容器截获选择手势或让旁白一次读完所有图。
    imageScrollView.isHidden = plan.imagesFrame == nil || model.imagesHidden || plan.orderedBody
    layoutImagePlaceholders(model: model, plan: plan)
    guard let frame = plan.imagesFrame, !model.imagesHidden else {
      imageBadge.isHidden = true
      // 复用自横排图集时，旧图仍可能挂在隐藏的滚动视图里。混排行会直接枚举图片池。
      for view in imageViews { view.isHidden = true }
      // 纯文字楼层每次 apply 都遍历复用池取消请求/回收 GIF 是纯浪费：仅在确有
      // 已加载/在途记录时才清理。
      if imageLoadRowKey.isEmpty == false || loadedImageIndexes.isEmpty == false
        || imageLoadWindow.isEmpty == false || gifProbeTasks.isEmpty == false
      {
        cancelImageWorkForOffscreen()
        imageLoadRowKey = ""
      }
      return
    }
    // 行身份（页键 + 下标 + 几何/档位）：同行重配（点赞/表情升级）保留窗口与已加载图，
    // 换行/复用才清空在途任务与角标。
    let rowKey = imageLoadRowKey(for: model, plan: plan, frame: frame)
    if imageLoadRowKey != rowKey {
      cancelImageWorkForOffscreen()
      failedImages.removeAll()
      for imageView in imageViews { imageView.image = nil }
      imageLoadRowKey = rowKey
      removeGifBadges()
    }
    let oldWidth = imageScrollView.bounds.width
    let previousPage = imageScrollView.isPagingEnabled && oldWidth > 0
      ? (imageScrollView.contentOffset.x / oldWidth).rounded() : 0
    imageScrollView.isPagingEnabled = plan.pagedImages
    imageScrollView.scrollsToTop = false
    imageScrollView.frame = frame
    // Issue #5：网格模式下这块不再是"横向带"，而是一张固定格子表——必须关掉自身滚动，
    // 否则在 cell 里上下拖图会先被这个内嵌滚动视图吃掉手势（外层列表不动，
    // 用户以为卡住了）。横排保持可滑。
    imageScrollView.isScrollEnabled = !plan.imagesGrid && model.images.count > 1
    // 网格是不可滚的固定格子表：内容偏移必须归零，否则从横排切过来会带着
    // 上一次的偏移，看着像整块被裁掉一截。
    // （归零挪到帧循环之后：contentOffset 赋值会同步回调 scrollViewDidScroll，
    // 提前触发会把新行的图按旧帧尺寸加载。）
    // 挂载上限：网格与固定父楼一样，以**计划里实际排出来的格数**为准
    //（网格自己把上限收到 6，见 TiebaPostRowPlan）。
    let mountedCap = (plan.role == .context || plan.imagesGrid)
      ? max(plan.imageItemFrames.count, 1)
      : TiebaPostRowLayout.maxImages
    let shownCount = min(model.images.count, mountedCap)
    // 复用池保留上限内实例：楼层复用到纯文字回复时只隐藏并取消任务，不再反复销毁/重建
    // TiebaGIFImageView + UITapGestureRecognizer + UIContextMenuInteraction。
    let poolCap = max(shownCount, TiebaPostRowLayout.maxImages)
    while imageViews.count > poolCap {
      let removedIndex = imageViews.count - 1
      let view = imageViews.removeLast()
      imageCaptions.removeLast().removeFromSuperview()
      cancelRequest(for: view)
      tiebaCancelGifLoad(view)
      cancelGIFProbe(for: view)
      view.prepareForGIFReuse()
      view.removeFromSuperview()
      loadedImageIndexes.remove(removedIndex)
      hideGifBadge(for: view)
    }
    while imageViews.count < shownCount {
      let view = TiebaGIFImageView()
      view.contentMode = .scaleAspectFit
      // 圆角由叶子视图层硬件裁切（displayProcessor 不再把圆角烘进位图）；
      // 图片格没有子视图，不会触发带子视图圆角容器的离屏合成。
      view.layer.cornerRadius = TiebaPostRowLayout.imageRadius
      view.layer.cornerCurve = .continuous
      view.layer.masksToBounds = true
      view.isUserInteractionEnabled = true
      view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleImageTap(_:))))
      view.addInteraction(UIContextMenuInteraction(delegate: self))
      imageScrollView.addSubview(view)
      let caption = UILabel()
      caption.font = .preferredFont(forTextStyle: .caption1)
      caption.textColor = .white
      caption.backgroundColor = UIColor.black.withAlphaComponent(0.72)
      caption.textAlignment = .center
      caption.isAccessibilityElement = false
      view.addSubview(caption)
      imageCaptions.append(caption)
      imageViews.append(view)
    }
    let single = model.images.count == 1
    for (index, view) in imageViews.enumerated() {
      guard index < shownCount else {
        view.isHidden = true
        // 在途请求一并取消（复用纪律，见 prepareForReuse）。
        cancelRequest(for: view)
        tiebaCancelGifLoad(view)
        cancelGIFProbe(for: view)
        // prepareForGIFReuse() = 停表 + 真释放帧缓存 + 清 image：比老的 stopAnimatingGIF()
        // 多做"释放"这一步，而这里的语义正需要释放（视图要隐藏并换图）。
        view.prepareForGIFReuse()
        hideGifBadge(for: view)
        loadedImageIndexes.remove(index)
        continue
      }
      view.isHidden = false
      view.frame = single
        ? CGRect(origin: .zero, size: frame.size)
        : (plan.imageItemFrames.indices.contains(index) ? plan.imageItemFrames[index] : .zero)
      let host: UIView = plan.orderedBody ? self : imageScrollView
      if view.superview !== host { host.addSubview(view) }
      if plan.orderedBody { view.frame = view.frame.offsetBy(dx: frame.minX, dy: frame.minY) }
      view.tag = index
      let image = model.images[index]
      view.contentMode = image.isLongPic || image.isTall ? .scaleAspectFill : .scaleAspectFit
      view.layer.cornerRadius = plan.edgeToEdgeImage ? 0 : TiebaPostRowLayout.imageRadius
      view.isAccessibilityElement = true
      view.accessibilityTraits = [.image, .button]
      updateImageCaption(index: index, model: model)
      view.backgroundColor = model.palette.placeholder
      if model.preferences.imageLoadType == "all_no" {
        // 不加载图片：停表 + 释放帧缓存 + 清图（老的 stopAnimatingGIF 只停表，帧还留着）。
        cancelRequest(for: view)
        tiebaCancelGifLoad(view)
        cancelGIFProbe(for: view)
        view.prepareForGIFReuse()
        hideGifBadge(for: view)
        loadedImageIndexes.remove(index)
      }
      view.alpha = model.preferences.isNight && model.preferences.imageDarkenWhenNight ? 0.6 : 1
    }
    if plan.imagesGrid || single, imageScrollView.contentOffset != .zero {
      imageScrollView.contentOffset = .zero
    }
    imageScrollView.contentSize = plan.imagesGrid
      ? CGSize(width: frame.width, height: frame.height)
      : CGSize(width: (plan.imageItemFrames.last?.maxX ?? frame.width), height: frame.height)
    if plan.pagedImages, !plan.imageItemFrames.isEmpty {
      let page = min(max(0, previousPage), CGFloat(plan.imageItemFrames.count - 1))
      if !imageScrollView.isDragging && !imageScrollView.isDecelerating {
        imageScrollView.contentOffset = CGPoint(x: page * frame.width, y: 0)
      }
      updateGalleryCounter()
    }
    // 超出挂载上限时的 +N 角标（末图右下角）；固定父楼只挂 4 格，计数也按 4 格算。
    if plan.pagedImages {
      imageBadge.isHidden = false
    } else if !plan.orderedBody, model.images.count > mountedCap, let lastFrame = plan.imageItemFrames.last {
      imageBadge.text = "+\(model.images.count - mountedCap)"
      imageBadge.isHidden = false
      if imageBadge.superview !== imageScrollView { imageScrollView.addSubview(imageBadge) }
      imageBadge.frame = CGRect(x: lastFrame.maxX - 40, y: lastFrame.maxY - 32, width: 32, height: 22)
      imageScrollView.bringSubviewToFront(imageBadge)
    } else {
      imageBadge.isHidden = true
    }
    if model.preferences.imageLoadType != "all_no" {
      extendImageLoadWindow(offsetX: imageScrollView.contentOffset.x)
    }
  }

  func updateImageCaption(index: Int, model: TiebaPostRowModel) {
    guard imageViews.indices.contains(index), model.images.indices.contains(index) else { return }
    let image = model.images[index]
    let long = image.isTall || image.isLongPic
    let failed = failedImages.contains(index)
    let view = imageViews[index]
    let caption = imageCaptions[index]
    caption.text = failed ? "点按重试" : (long ? "查看长图" : "查看图片")
    caption.isHidden = !failed && !long && model.preferences.imageLoadType != "all_no"
    caption.sizeToFit()
    let size = CGSize(width: min(view.bounds.width, caption.bounds.width + 16), height: min(view.bounds.height, caption.bounds.height + 8))
    caption.frame = CGRect(x: (view.bounds.width - size.width) / 2, y: max(0, view.bounds.height - size.height - 6), width: size.width, height: size.height)
    view.accessibilityLabel = "第 \(index + 1) 张，共 \(model.images.count) 张" + (long ? "，长图" : "")
    view.accessibilityHint = failed ? "加载失败，点按重试" : "点按查看"
    view.accessibilityCustomActions = [UIAccessibilityCustomAction(name: failed ? "重试加载图片" : "查看图片") {
      [weak self, weak view, key = imageLoadRowKey] _ in
      guard let self, let view, self.imageLoadRowKey == key, view.tag == index else { return false }
      return self.activateImage(view)
    }]
  }

  private func imageLoadRowKey(
    for model: TiebaPostRowModel,
    plan: TiebaPostRowPlan,
    frame: CGRect
  ) -> String {
    let count = plan.imageItemFrames.count
    let framesKey = plan.imageItemFrames.prefix(count).map {
      "\(Int($0.width.rounded()))x\(Int($0.height.rounded()))"
    }.joined(separator: ",")
    var hasher = Hasher()
    hasher.combine(model.post.id)
    hasher.combine(plan.orderedBody)
    for image in model.images {
      hasher.combine(image.src)
      hasher.combine(image.originSrc)
      hasher.combine(image.bigSrc)
    }
    let sources = hasher.finalize()
    return "\(sources)#\(model.pageKey)#\(model.index)#\(plan.role == .context ? 1 : 0)#\(plan.imagesGrid ? 1 : 0)#\(model.preferences.imageLoadType)#\(Int(frame.width.rounded()))x\(Int(frame.height.rounded()))#\(framesKey)"
  }

  /// 图片带懒加载：只给「可见 + 2 格」发显示请求与 GIF 探测（幂等，已发过的下标跳过）。
  /// 横滑由 scrollViewDidScroll 续窗；滑出窗口的格取消请求/探测并释放帧缓存，滑回再补。
  /// 网格/单图整块都在视口内，窗口即全部格。
  func extendImageLoadWindow(offsetX: CGFloat) {
    guard window != nil else { return }
    guard let model, let frame = model.plan.imagesFrame, !model.imagesHidden,
          model.preferences.imageLoadType != "all_no" else { return }
    let plan = model.plan
    let mountedCap = (plan.role == .context || plan.imagesGrid)
      ? max(plan.imageItemFrames.count, 1)
      : TiebaPostRowLayout.maxImages
    let shownCount = min(model.images.count, mountedCap)
    guard shownCount > 0 else { return }
    let single = model.images.count == 1
    let frames = plan.imageItemFrames
    let loadWindow: Range<Int>
    if plan.imagesGrid || single || frames.count <= 1 {
      loadWindow = 0..<shownCount
    } else {
      let count = min(shownCount, frames.count)
      let viewportMinX = offsetX
      let viewportMaxX = offsetX + max(frame.width, 1)
      var first = count
      var last = -1
      for index in 0..<count {
        let itemFrame = frames[index]
        if itemFrame.maxX > viewportMinX, itemFrame.minX < viewportMaxX {
          first = min(first, index)
          last = max(last, index)
        }
      }
      if last < first {
        // 偏移越界（极少见）：取离视口中心最近的一格，保证画面不全空。
        let center = offsetX + max(frame.width, 1) / 2
        var nearest = 0
        var best = CGFloat.greatestFiniteMagnitude
        for index in 0..<count {
          let distance = abs(frames[index].midX - center)
          if distance < best {
            best = distance
            nearest = index
          }
        }
        first = nearest
        last = nearest
      }
      let margin = 2
      let lower = max(first - margin, 0)
      let upper = min(last + margin + 1, shownCount)
      loadWindow = lower..<max(upper, lower)
    }
    guard loadWindow != imageLoadWindow || loadedImageIndexes.isEmpty else { return }
    imageLoadWindow = loadWindow
    let stale = loadedImageIndexes.filter { !loadWindow.contains($0) }
    for index in stale {
      loadedImageIndexes.remove(index)
      guard imageViews.indices.contains(index) else { continue }
      let view = imageViews[index]
      cancelRequest(for: view)
      tiebaCancelGifLoad(view)
      cancelGIFProbe(for: view)
      view.prepareForGIFReuse()
      view.backgroundColor = model.palette.placeholder
      hideGifBadge(for: view)
    }
    let scale = max(traitCollection.displayScale, 1)
    for index in loadWindow where !loadedImageIndexes.contains(index) {
      guard imageViews.indices.contains(index), model.images.indices.contains(index) else { continue }
      let view = imageViews[index]
      let image = model.images[index]
      loadedImageIndexes.insert(index)
      // 只暂停：新显示档还没到，先让上一帧留在屏幕上，避免中间空一帧闪一下。
      view.gifPlayer.stop()
      // GIF/静态图统一由叶子层圆角裁切（GIF 播放期也不改裁切口径）。
      view.clipsToBounds = true
      // 显示档 = 服务端 cdn_src（对 GIF 即 g=0 静态压缩档，真首帧几十 KB）；
      // 探测到 GIF 再拉 big_cdn_src 动图档起播（见 TiebaNuke「GIF 三档」注）。
      tiebaPostLoadDisplayImage(
        model.preferences.displayURL(for: image),
        targetSize: view.bounds.size,
        cornerRadius: plan.edgeToEdgeImage ? 0 : TiebaPostRowLayout.imageRadius,
        scale: scale,
        into: view,
        transition: true
      ) { [weak self, weak view, key = imageLoadRowKey] success in
        guard let self, let view, let current = self.model, key == self.imageLoadRowKey,
              self.loadedImageIndexes.contains(index), self.imageViews.indices.contains(index),
              self.imageViews[index] === view else { return }
        if success { self.failedImages.remove(index) }
        else { self.failedImages.insert(index) }
        self.updateImageCaption(index: index, model: current)
      }
      probeAndPlayGIF(
        candidates: TiebaPostRowText.gifProbeCandidates(image),
        naturalPixelSize: CGSize(width: image.width, height: image.height),
        view: view,
        model: model
      )
    }
  }

  /// 离屏/换行/复用：取消所有在途显示请求、GIF 探测与 GIF 播放，释放帧缓存并清窗口记账。
  func cancelImageWorkForOffscreen() {
    for task in gifProbeTasks.values {
      task.cancel()
    }
    gifProbeTasks.removeAll(keepingCapacity: true)
    gifProbeGenerations.removeAll(keepingCapacity: true)
    for view in imageViews {
      cancelRequest(for: view)
      tiebaCancelGifLoad(view)
      view.prepareForGIFReuse()
    }
    loadedImageIndexes.removeAll(keepingCapacity: true)
    imageLoadWindow = 0..<0
    hideGifBadges()
  }

  private func layoutImagePlaceholders(model: TiebaPostRowModel, plan: TiebaPostRowPlan) {
    if plan.imagePlaceholderFrames.isEmpty, imagePlaceholderViews.isEmpty { return }
    while imagePlaceholderViews.count < plan.imagePlaceholderFrames.count {
      let view = TiebaPostPlaceholderView()
      addSubview(view)
      imagePlaceholderViews.append(view)
    }
    for (index, view) in imagePlaceholderViews.enumerated() {
      guard index < plan.imagePlaceholderFrames.count else {
        view.isHidden = true
        continue
      }
      view.isHidden = false
      view.frame = plan.imagePlaceholderFrames[index]
      let grouped = !plan.orderedBody && plan.imagePlaceholderFrames.count == 1 && model.images.count > 1
      let position = grouped ? "共 \(model.images.count) 张" : "第 \(index + 1) 张，共 \(model.images.count) 张"
      view.configure(icon: "photo", text: grouped ? "[图片 × \(model.images.count)]" : "[图片\(index + 1)]", palette: model.palette)
      view.isAccessibilityElement = true
      view.accessibilityLabel = "图片已隐藏，\(position)"
    }
  }

  func layoutSubPosts(model: TiebaPostRowModel, plan: TiebaPostRowPlan) {
    subPostsControl.isHidden = plan.subPostsFrame == nil
    guard let frame = plan.subPostsFrame else {
      subPostsControl.frame = .zero
      subPostsControl.accessibilityValue = nil
      subPostsBox.isHidden = true
      for node in subPostTextNodes { node.isHidden = true }
      subPostsMoreLabel.isHidden = true
      return
    }
    subPostsBox.isHidden = false
    subPostsBox.frame = plan.subPostsBoxFrame ?? .zero
    subPostsControl.frame = frame
    subPostsControl.accessibilityLabel = plan.subPostsMoreText
    let previewText = plan.subPostLayouts.compactMap { layout in
      layout.map { Self.spokenText($0) }
    }.joined(separator: "；")
    subPostsControl.accessibilityValue = previewText.isEmpty ? nil : previewText
    subPostsControl.accessibilityHint = "打开这段对话"
    for (index, text) in subPostTextNodes.enumerated() {
      let hasPost = plan.subPostTextFrames.indices.contains(index)
      text.isHidden = !hasPost
      if hasPost {
        let frame = plan.subPostTextFrames[index]
        text.frame = frame
        text.lineSpacing = plan.subPostLineSpacing
        let attributed = model.subPostTexts.indices.contains(index)
          ? model.subPostTexts[index]
          : nil
        let currentAttributed = text.attributedText
        let sameAttributed = currentAttributed === attributed
          || (currentAttributed == nil && attributed == nil)
          || (currentAttributed != nil && attributed != nil && currentAttributed!.isEqual(to: attributed!))
        if !sameAttributed {
          text.attributedText = attributed
        }
        // E1/P0-4：测量期已把每条的 TextNode layout 排好放进 plan；表情升级后视图
        // 重排的 layout 也回存模型 —— 宽度/文本一致就直接贴结果，否则才同步重排兜底。
        if let attributed,
          let layout = model.layoutForSubPost(text: attributed, width: frame.width, index: index)
        {
          text.apply(cachedLayout: layout)
        } else {
          // 两行截断：行数只看 maximumNumberOfLines = 2（与测量同口径）。
          _ = text.updateLayout(CGSize(width: frame.width, height: .greatestFiniteMagnitude))
          if attributed != nil {
            model.storeUpgradedSubPostLayout(text.cachedLayout, at: index)
          }
        }
      }
    }
    subPostsMoreLabel.font = TiebaPostRowLayout.moreFont
    subPostsMoreLabel.isHidden = plan.subPostsMoreFrame == nil
    if let moreFrame = plan.subPostsMoreFrame {
      subPostsMoreLabel.frame = moreFrame
      subPostsMoreLabel.text = plan.subPostsMoreText
    }
  }

  func layoutToolbar(model: TiebaPostRowModel, plan: TiebaPostRowPlan) {
    guard let frame = plan.toolbarFrame, let toolbar = model.toolbar else {
      // 三件内容已不在 toolbarView 里（见 buildSubviews），必须逐个收起：否则
      // 回收成回复行后，它们会留在上一次主贴行时的位置上。
      toolbarView.isHidden = true
      toolbarReplyLabel.isHidden = true
      if toolbarPillsInstalled {
        seeLzButton.isHidden = true
        sortButton.isHidden = true
      }
      return
    }
    toolbarView.isHidden = false
    toolbarReplyLabel.isHidden = false
    installToolbarPillsIfNeeded()
    seeLzButton.isHidden = false
    sortButton.isHidden = false
    // M-B ⑤：回复数（操作栏右侧计数）等宽数字，滚动/刷新时宽度不跳。
    toolbarReplyLabel.font = TiebaFont.tabular(TiebaPostRowLayout.replyCountFont)
    seeLzButton.titleLabel?.font = TiebaPostRowLayout.pillFont
    sortButton.titleLabel?.font = TiebaPostRowLayout.pillFont
    toolbarView.frame = frame
    // hero 底部改为“conversation masthead”：无纸卡、无第二套玻璃，只保留
    // 大号回复计数 + 两枚轻量筛选胶囊；行底的克制 hairline 已完成分组。
    toolbarView.backgroundColor = .clear
    toolbarView.layer.cornerRadius = 0
    toolbarView.layer.cornerCurve = .continuous
    toolbarView.layer.borderWidth = 0
    toolbarView.layer.borderColor = UIColor.clear.cgColor
    toolbarReplyLabel.numberOfLines = plan.toolbarTextMaxLines
    if let textFrame = plan.toolbarTextFrame {
      toolbarReplyLabel.frame = textFrame
      let reply = TiebaForumFormat.count(toolbar.replyNum)
      toolbarReplyLabel.attributedText = TiebaPostRowView.toolbarReplyText(
        count: reply,
        pageLabel: toolbar.pageLabel,
        palette: model.palette
      )
      toolbarReplyLabel.accessibilityLabel = "全部回复，共\(toolbar.replyNum)条"
    }
    if let lzFrame = plan.toolbarSeeLzFrame { seeLzButton.frame = lzFrame }
    if let sortFrame = plan.toolbarSortFrame { sortButton.frame = sortFrame }
    updateToolbarPills(animateSelection: true)
  }

  // MARK: 图片几何查询（查看器退出重算；本视图仍不装任何额外手势）

  /// 行坐标下第 index 张图的当前可见矩形：frame 在 imageScrollView 内容坐标，
  /// convert 自动吃掉 contentOffset，再与滚动视口求交。nil = 越界/未挂载/
  /// 图片区隐藏/完全滑出视口，调用方据此走框架 Fade。
  func imageRect(at index: Int) -> CGRect? {
    guard let model, !model.imagesHidden, model.plan.orderedBody || !imageScrollView.isHidden,
          model.images.indices.contains(index),
          imageViews.indices.contains(index) else { return nil }
    let imageView = imageViews[index]
    guard imageView.tag == index, !imageView.isHidden,
          imageView.bounds.width > 1, imageView.bounds.height > 1 else { return nil }
    let rowRect = imageView.convert(imageView.bounds, to: self)
    if model.plan.orderedBody { return rowRect }
    let viewport = imageScrollView.convert(imageScrollView.bounds, to: self)
    let visible = rowRect.intersection(viewport)
    guard !visible.isNull, visible.width >= 2, visible.height >= 2 else { return nil }
    return visible
  }

  /// 转场源图：第 index 张图当前已加载的位图（查看器转场权威源，免全窗扫描）。
  func image(at index: Int) -> UIImage? {
    guard let model, !model.imagesHidden, model.plan.orderedBody || !imageScrollView.isHidden,
          model.images.indices.contains(index),
          imageViews.indices.contains(index) else { return nil }
    let imageView = imageViews[index]
    guard imageView.tag == index, !imageView.isHidden else { return nil }
    return imageView.image
  }
}

extension TiebaPostRowView: UIScrollViewDelegate {
  private func updateGalleryCounter() {
    guard let model, model.plan.pagedImages, let frame = model.plan.imagesFrame,
      frame.width > 0, !model.plan.imageItemFrames.isEmpty else { return }
    let last = model.plan.imageItemFrames.count
    let page = min(last, max(1, Int((imageScrollView.contentOffset.x / frame.width).rounded()) + 1))
    let text = page == last && model.images.count > last
      ? "+\(model.images.count - last)" : "\(page) / \(model.images.count)"
    if imageBadge.text == text, imageBadge.superview === self,
      imageBadge.frame.maxX == frame.maxX - 12, imageBadge.frame.maxY == frame.maxY - 12 { return }
    imageBadge.text = text
    if imageBadge.superview !== self { addSubview(imageBadge) }
    let width = max(54, imageBadge.intrinsicContentSize.width + 16)
    imageBadge.frame = CGRect(x: frame.maxX - width - 12, y: frame.maxY - 36, width: width, height: 24)
    bringSubviewToFront(imageBadge)
  }

  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    guard scrollView === imageScrollView else { return }
    if scrollView.isPagingEnabled { updateGalleryCounter() }
    // 横滑把新格带进视口 → 续懒加载窗口（幂等，已发过的不再发）。
    extendImageLoadWindow(offsetX: scrollView.contentOffset.x)
  }
}
