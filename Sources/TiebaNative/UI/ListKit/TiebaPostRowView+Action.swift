// TiebaPostRowView+Action.swift — 帖子行视图的交互动作与菜单（TiebaPostRowView 拆分片）。
//
// 职责：点赞/点踩/投票/头像/楼中楼/菜单等事件出口、按压高亮反馈、正文链接点击与选择菜单、
// 手势与编辑菜单/长按图片菜单的 delegate 实现。成员逐字搬自 TiebaPostRowView.swift（行为不变）；
// 正文交互原 MARK 段连同注释整体搬运。装配见 +Layout，配置见 +Configure，媒体角标见 +Chrome。
// 存储属性与 override 仍留在主文件类体；跨文件访问的 private 成员按需放宽为 internal。

import AVFoundation
import AVKit
import UIKit
import Nuke
import NukeExtensions

extension TiebaPostRowView {
  @objc func submitPoll() {
    guard let model else { return }
    inlineActionHost?.postRow(self, didRequestPollVoteFor: model.post.id, optionIndex: nil)
  }

  @objc func handlePollOption(_ sender: TiebaPollOptionControl) {
    guard let model, let host = inlineActionHost else { return }
    host.postRow(self, didRequestPollVoteFor: model.post.id, optionIndex: sender.optionIndex)
  }

  /// 行内可点击件统一“按下 0.94、松手弹簧收口”。只挂 UIControl 触摸事件，
  /// 不参与滚动路径，也不在 apply/layout 里创建动画。
  func installPressFeedback() {
    attachPressFeedback(to: [likeControl, subPostsControl, menuButton])
  }

  func attachPressFeedback(to controls: [UIControl]) {
    for control in controls {
      control.addTarget(self, action: #selector(handlePressDown(_:)), for: [.touchDown, .touchDragEnter])
      control.addTarget(
        self,
        action: #selector(handlePressUp(_:)),
        for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
      )
    }
  }

  // MARK: 交互

  func pressFeedbackView(for control: UIControl) -> UIView {
    // 透明 UIControl 本体不可见：反馈落在真正可见的图标/预览上。
    if control === subPostsControl { return subPostsBox }
    if control === likeControl { return likeIcon }
    return control
  }

  @objc private func handlePressDown(_ control: UIControl) {
    // M-B ③：按压反馈统一走 TiebaLiquidAnimation（临界阻尼 0.97）；高速滚动期
    // isPressFeedbackAnimated=false ⇒ 直接落终态，不做弹簧（跟手区已经在飞了）。
    // animated 参数在 RM 下也会被 press 内部再挡一层（双保险）。
    TiebaLiquidAnimation.press(
      pressFeedbackView(for: control),
      isPressed: true,
      animated: TiebaMotionWiring.isPressFeedbackAnimated
    )
  }

  @objc private func handlePressUp(_ control: UIControl) {
    TiebaLiquidAnimation.press(
      pressFeedbackView(for: control),
      isPressed: false,
      animated: TiebaMotionWiring.isPressFeedbackAnimated
    )
  }

  @objc func handleAvatar() {
    TiebaSceneHaptics.fire("press")
    onEvent?(.avatar)
  }

  /// 主贴元信息行点按：保留作者点击能力（与头像点击同走 .avatar 事件）。
  @objc func handleHeroMeta() {
    TiebaSceneHaptics.fire("press")
    onEvent?(.avatar)
  }

  @objc func handleAgree() {
    onEvent?(.agree)
  }

  @objc func handleSubPosts() {
    TiebaSceneHaptics.fire("press")
    onEvent?(.subPosts)
  }

  /// 父楼「展开全文」：不改行内文本，交给 Subposts 页用 expandedContext() 重建父楼。
  @objc func handleContextExpand() {
    TiebaSceneHaptics.fire("press")
    onExpandContext?()
  }

  @objc func handleToggleSeeLz() {
    onEvent?(.toggleSeeLz)
  }

  @objc func handleImageTap(_ gesture: UITapGestureRecognizer) {
    guard let view = gesture.view as? UIImageView else { return }
    _ = activateImage(view)
  }

  func activateImage(_ view: UIImageView) -> Bool {
    guard !view.isHidden, let model, model.plan.imagesFrame != nil,
          !model.imagesHidden, model.images.indices.contains(view.tag),
          imageViews.indices.contains(view.tag), imageViews[view.tag] === view else { return false }
    TiebaSceneHaptics.fire("press")
    let index = view.tag
    if failedImages.remove(index) != nil {
      loadedImageIndexes.remove(index)
      imageLoadWindow = 0..<0
      updateImageCaption(index: index, model: model)
      extendImageLoadWindow(offsetX: imageScrollView.contentOffset.x)
      return true
    }
    emitImageOpen(index: index, rect: view.convert(view.bounds, to: nil))
    return true
  }

  /// 图片打开出口（点图与长按预览提交共用）：rect = 该图当前窗口矩形，宿主收到
  /// 后自己开查看器（本行不开）。长按提交在提交当刻取几何、收起动画完成后再发。
  private func emitImageOpen(index: Int, rect: CGRect) {
    onEvent?(.image(index: index, rect: rect))
  }

  /// 主帖、父楼与回复共用空白处菜单，避开正文选择、标题与媒体手势。
  func installRowBlankLongPress() {
    guard rowBlankPressRecognizer == nil else { return }
    let interaction = UIEditMenuInteraction(delegate: self)
    addInteraction(interaction)
    rowBlankMenuInteraction = interaction
    let press = UILongPressGestureRecognizer(
      target: self,
      action: #selector(handleRowBlankLongPress(_:))
    )
    press.minimumPressDuration = 0.45
    press.cancelsTouchesInView = false
    press.delegate = self
    addGestureRecognizer(press)
    rowBlankPressRecognizer = press
  }

  /// 只接收正文、媒体和控件之外的长按。
  func allowsRowBlankLongPress(at point: CGPoint) -> Bool {
    guard model != nil else { return false }
    guard let hit = hitTest(point, with: nil) else { return false }
    var node: UIView? = hit
    while let current = node, current !== self {
      if current === titleLabel || current is UIControl || current is UIImageView || current is UITextView
        || current is TiebaInlineVideoView || current is TiebaAudioPillView {
        return false
      }
      if current is TiebaImmediateTextNode { return false }
      // 正文选择节点对自身 bounds 内全部点返回 self（它自己管 0.3s 选词长按），
      // 若不排除，回复正文会被判成"空白"从而和选词手势抢同一个菜单。
      if current is TiebaTextSelectionNode { return false }
      node = current.superview
    }
    return true
  }

  @objc func handleRowBlankLongPress(_ recognizer: UILongPressGestureRecognizer) {
    guard recognizer.state == .began else { return }
    let point = recognizer.location(in: self)
    guard allowsRowBlankLongPress(at: point) else { return }
    // 与图片长按同一口径：列表惯性滚动期间不触发（避免滑动末端"手一停就弹菜单"）。
    guard TiebaDecelerationGuard.shouldAllowLongPress(at: point, in: self) else { return }
    TiebaSceneHaptics.fire("long-press")
    rowBlankMenu = UIMenu(children: [
      UIAction(title: "复制内容", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
        self?.onEvent?(.copyContent)
      },
      UIAction(title: "复制链接", image: UIImage(systemName: "link")) { [weak self] _ in
        self?.onEvent?(.copyLink)
      },
    ])
    rowBlankMenuInteraction?.presentEditMenu(
      with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point)
    )
  }

  @objc func handleTitleLongPress(_ recognizer: UILongPressGestureRecognizer) {
    guard recognizer.state == .began else { return }
    let text = titleLabel.attributedText?.string ?? titleLabel.text ?? ""
    guard text.isEmpty == false else { return }
    TiebaSceneHaptics.fire("long-press")
    titleMenu = UIMenu(children: [
      UIAction(title: "复制标题", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
        self?.onEvent?(.copyTitle)
      },
      UIAction(title: "复制正文", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
        self?.onEvent?(.copyContent)
      },
      // 底栏改为阅读工具栏后（不再放复制按钮），复制链接保留在标题长按菜单。
      UIAction(title: "复制链接", image: UIImage(systemName: "link")) { [weak self] _ in
        self?.onEvent?(.copyLink)
      },
    ])
    titleMenuInteraction?.presentEditMenu(
      with: UIEditMenuConfiguration(
        identifier: nil,
        sourcePoint: recognizer.location(in: titleLabel)
      )
    )
  }

  @objc func handleMenu() {
    TiebaSceneHaptics.fire("sheet-present")
    let actions: [TiebaActionSheetViewController.Action] = [
      TiebaActionSheetViewController.Action(title: "本地回复草稿", iconName: "square.and.pencil") { [weak self] in
        self?.onEvent?(.replyDraft)
      },
      TiebaActionSheetViewController.Action(
        title: "复制内容",
        iconName: "doc.on.doc"
      ) { [weak self] in
        self?.onEvent?(.copyContent)
      },
      TiebaActionSheetViewController.Action(
        title: "分享",
        iconName: "square.and.arrow.up"
      ) { [weak self] in
        self?.onEvent?(.share)
      },
      TiebaActionSheetViewController.Action(
        title: "复制链接",
        iconName: "link"
      ) { [weak self] in
        self?.onEvent?(.copyLink)
      },
    ]
    guard let presenter = TiebaViewHosts.viewController(for: self) else { return }
    TiebaActionSheetViewController.present(
      title: "更多操作",
      actions: actions,
      cancelTitle: "取消",
      from: presenter
    )
  }

  // MARK: 工具

  static func toolbarReplyText(count: String, pageLabel: String?, palette: TiebaFeedRowPalette) -> NSAttributedString {
    let result = NSMutableAttributedString(
      string: "回复",
      attributes: [
        .font: TiebaPostRowLayout.replyCountFont,
        .foregroundColor: palette.text,
      ]
    )
    result.append(NSAttributedString(
      string: " \(count)",
      attributes: [
        .font: TiebaPostRowLayout.replyCountFont,
        .foregroundColor: TiebaAccessibleColors.metadata,
      ]
    ))
    if let pageLabel, pageLabel.isEmpty == false {
      result.append(NSAttributedString(
        string: " · \(pageLabel)",
        attributes: [
          .font: TiebaPostRowLayout.metaFont,
          .foregroundColor: TiebaAccessibleColors.metadata,
        ]
      ))
    }
    return result
  }
}

// MARK: - 正文交互（链接点击 + 按压高亮 + 伪装链接确认）
//
// 显示 = TextNode（自绘）；交互全在本文件：命中用 layout.attributesAtPoint、高亮矩形用 layout.rangeRects，
// 与绘制读同一份 cachedLayout（不再有「系统排版 + 自绘矩形」的亚像素差）。打开仍走 onEvent（.user / .link），
// 伪装链接确认仍走 TiebaTextLinkSafety —— 与旧 UITextView 路径同一套判据。

extension TiebaPostRowView {
  private func bodyNode(for recognizer: UIGestureRecognizer) -> TiebaImmediateTextNode {
    paragraphViews.first { $0.selection === recognizer.view }?.node ?? textNode
  }

  /// 轻点：命中链接就打开；点在普通文字上什么也不做（选择层自己收选择）。
  @objc func handleTextTap(_ recognizer: UITapGestureRecognizer) {
    let node = bodyNode(for: recognizer)
    let point = recognizer.location(in: node)
    guard let link = linkAttribute(at: point, node: node) else { return }
    openLink(url: link.url, displayText: link.displayText)
  }

  /// 按住链接：出跨行高亮（拖动时跟着换成手指下的那条），抬手才打开；取消/移开立即收高亮。
  @objc func handleLinkPress(_ recognizer: UILongPressGestureRecognizer) {
    let node = bodyNode(for: recognizer)
    let point = recognizer.location(in: node)
    switch recognizer.state {
    case .began, .changed:
      guard let link = linkAttribute(at: point, node: node) else {
        clearLinkHighlight()
        return
      }
      pressedLink = (url: link.url, displayText: link.displayText)
      showLinkHighlight(range: link.range, node: node)
    case .ended:
      let link = linkAttribute(at: point, node: node)
      let pressed = pressedLink
      clearLinkHighlight()
      // 只有「按下时那条」和「抬手时那条」是同一条才打开：滑到别的链接上不该误开。
      if let link, let pressed, link.url == pressed.url {
        openLink(url: link.url, displayText: link.displayText)
      }
    default:
      clearLinkHighlight()
    }
  }

  /// 命中测试：该点上的 .link 属性 → (真实地址, 屏上显示文字, 属性区间)。三样同出一份 layout，
  /// 显示文字就是用户看到的那段 —— 伪装地址检查靠它。
  func linkAttribute(at point: CGPoint, node: TiebaImmediateTextNode) -> (url: String, displayText: String, range: NSRange)? {
    guard
      let layout = node.cachedLayout,
      let string = layout.attributedString,
      let (index, attributes) = layout.attributesAtPoint(point, orNearest: false),
      let value = attributes[.link]
    else { return nil }
    let url = (value as? URL)?.absoluteString ?? (value as? String) ?? ""
    guard !url.isEmpty else { return nil }
    var linkRange: NSRange?
    string.enumerateAttribute(.link, in: NSRange(location: 0, length: string.length), options: []) { value, range, stop in
      guard value != nil, NSLocationInRange(index, range) else { return }
      linkRange = range
      stop.pointee = true
    }
    guard let linkRange else { return nil }
    return (url, (string.string as NSString).substring(with: linkRange), linkRange)
  }

  /// 打开：tieba-native://user → 用户页；tieba-native://link → 外链（先做伪装地址确认）；其余原样外开。
  private func openLink(url: String, displayText: String) {
    guard let parsed = URL(string: url) else { return }
    let components = URLComponents(url: parsed, resolvingAgainstBaseURL: false)
    let query = { (name: String) -> String in
      components?.queryItems?.first(where: { $0.name == name })?.value ?? ""
    }
    switch components?.host {
    case "user":
      let uid = query("uid")
      guard !uid.isEmpty else { return }
      onEvent?(.user(uid))
    case "link":
      let raw = query("url")
      guard !raw.isEmpty else { return }
      // [接线 URL 安全] 显示文字与真实地址不一致就先确认（典型：真实地址里塞 U+202E 双向覆盖，
      // 屏幕上显示成另一个后缀）。一致的链接直接放行，行为与旧路径相同。
      let fullText = model?.contentText?.string ?? ""
      if let concealed = TiebaTextLinkSafety.concealedAddress(url: raw, displayText: displayText, fullText: fullText) {
        TiebaTextLinkSafety.confirm(
          address: concealed,
          presenter: TiebaViewHosts.viewController(for: self)
        ) { [weak self] in
          self?.onEvent?(.link(raw))
        }
      } else {
        onEvent?(.link(raw))
      }
    default:
      onEvent?(.link(url))
    }
  }

  /// 链接按压高亮：矩形取自 layout.rangeRects(in:) —— 跨行链接会给多段矩形，高亮带因此连续。
  private func showLinkHighlight(range: NSRange, node: TiebaImmediateTextNode) {
    linkHighlightNode.frame = node.frame
    bringSubviewToFront(linkHighlightNode)
    guard let rects = node.cachedLayout?.rangeRects(in: range)?.rects, !rects.isEmpty else { return }
    linkHighlightNode.updateRects(rects, color: palette.primary.withAlphaComponent(0.12))
    linkHighlightNode.isHidden = false
  }

  func clearLinkHighlight() {
    pressedLink = nil
    linkHighlightNode.isHidden = true
  }

  /// 选择菜单：交给系统的 UIEditMenuInteraction 呈现（与系统文本框同一套观感），菜单项由选择层给。
  func presentSelectionMenu(on anchor: UIView, rect: CGRect, items: [TiebaTextSelectionMenuItem]) {
    var actions = items.map { item in
      UIAction(title: item.title) { _ in item.action() }
    }
    if let model, model.plan.orderedBody || !model.images.isEmpty || model.plan.contextTextTruncated {
      actions.append(UIAction(title: "复制完整正文") { [weak self] _ in self?.onEvent?(.copyContent) })
    }
    selectionMenu = UIMenu(children: actions)
    // anchor 就是交互挂在的选择层；交互在装配期已 add（见 buildSubviews），这里只负责弹。
    // 矩形 rect 也在选择层坐标里（的选择高亮矩形），present 时才 add 有注册时序风险。
    selectionMenuInteraction?.presentEditMenu(
      with: UIEditMenuConfiguration(identifier: nil, sourcePoint: CGPoint(x: rect.midX, y: rect.midY))
    )
  }

  /// 菜单动作：拷贝走 TiebaClipboard、分享走 TiebaShareSheet、查询走系统词典 —— 全是系统件。
  func performSelectionAction(string: NSAttributedString, action: TiebaTextSelectionAction) {
    switch action {
    case .copy:
      TiebaClipboard.setString(TiebaPostRowText.readableText(string))
    case .share:
      guard let presenter = TiebaViewHosts.viewController(for: self) else { return }
      TiebaShareSheet.present(text: TiebaPostRowText.readableText(string), from: presenter)
    case .lookup:
      guard let presenter = TiebaViewHosts.viewController(for: self), !string.string.isEmpty else { return }
      presenter.present(UIReferenceLibraryViewController(term: string.string), animated: true)
    case .translate, .quote:
      // 这两项在选择层里没开（buildSubviews 的 enableTranslate / enableQuote = false），不会到达。
      break
    }
  }

  /// 覆盖层与正文同框；换模型/换宽后旧选择矩形已过期 → 一并收掉选择与高亮。
  func layoutTextOverlays() {
    // 改前症状：三个覆盖层用的是 textNode.**bounds**（原点 0,0）而不是它在行里的 frame ⇒
    // 选择层/链接高亮层/无障碍层全部贴在行左上角：正文上长按打不到选择层（弹不出编辑菜单）、
    // 链接点不到、高亮画在错位置。
    // 改后行为：与正文**同框**（覆盖层局部坐标 = 正文局部坐标，选择矩形正是按它算的）。
    linkHighlightNode.frame = textNode.frame
    textAccessibilityOverlay.frame = textNode.frame
    textSelectionNode?.isHidden = textNode.isHidden
    textAccessibilityOverlay.isHidden = textNode.isHidden
    textSelectionNode?.frame = textNode.frame
    textSelectionNode?.cancelSelection()
    clearLinkHighlight()
  }

  /// 链接的无障碍元素：VoiceOver 逐个聚焦、读出屏上文字、双击走同一条打开路径（含伪装地址确认）。
  /// 含链接的段落按文字和链接顺序拆分，避免全文读完再重复读一次链接。
  func installTextAccessibility() {
    if !textNode.isHidden { installAccessibility(node: textNode, overlay: textAccessibilityOverlay) }
    for views in paragraphViews { installAccessibility(node: views.node, overlay: views.links) }
  }

  static func spokenText(_ layout: TiebaTextNodeLayout) -> String {
    guard let source = layout.attributedString else { return "" }
    guard layout.truncated else { return TiebaPostRowText.readableText(source) }
    let end = layout.lines.compactMap(\.range).last.map { NSMaxRange($0) } ?? 0
    return TiebaPostRowText.readableText(source.attributedSubstring(
      from: NSRange(location: 0, length: min(end, source.length))))
  }

  func installAccessibility(node: TiebaImmediateTextNode, overlay: UIView) {
    overlay.accessibilityElements = nil
    guard let layout = node.cachedLayout, let source = layout.attributedString else {
      node.isAccessibilityElement = false
      node.accessibilityLabel = nil
      return
    }
    node.isAccessibilityElement = true
    node.accessibilityLabel = Self.spokenText(layout)
    node.accessibilityTraits = .staticText
    // 仅在辅助阅读启用时计算链接范围。
    guard TiebaKindListContentView.needsReadingElements else { return }
    let end = layout.truncated ? layout.lines.compactMap(\.range).last.map { NSMaxRange($0) } ?? 0 : source.length
    let visible = NSRange(location: 0, length: min(end, source.length))
    var elements: [UIAccessibilityElement] = []
    var hasLink = false
    source.enumerateAttribute(.link, in: visible, options: []) { [weak self] value, range, _ in
      if value == nil && range == visible { return }
      // CoreText 的行范围可能不含换行符。只用可见字符求框，保留段内换行。
      let part = source.attributedSubstring(from: range)
      let label = TiebaPostRowText.readableText(part).trimmingCharacters(in: .whitespacesAndNewlines)
      guard !label.isEmpty else { return }
      let trimmed = part.string.trimmingCharacters(in: .whitespacesAndNewlines)
      let local = (part.string as NSString).range(of: trimmed, options: .literal)
      let bounds = NSRange(location: range.location + local.location, length: local.length)
      let rects = layout.rangeRects(in: bounds)?.rects ?? []
      let element = TiebaTextAccessibilityElement(accessibilityContainer: overlay)
      element.accessibilityFrameInContainerSpace = rects.isEmpty ? overlay.bounds : rects.reduce(CGRect.null) { $0.union($1) }
      element.accessibilityLabel = label
      element.accessibilityTraits = .staticText
      if let url = (value as? URL)?.absoluteString ?? (value as? String) {
        hasLink = true
        element.accessibilityTraits = .link
        element.activate = { [weak self, weak node] in
          guard let self, let node, node.superview === self, !node.isHidden,
                node.cachedLayout?.attributedString === source else { return false }
          self.openLink(url: url, displayText: label)
          return true
        }
      }
      elements.append(element)
    }
    if hasLink {
      node.isAccessibilityElement = false
      overlay.accessibilityElements = elements
    }
  }

  // 媒体和文字通过不同的视图池装配，旁白顺序按行内实际位置合并。
  func updateReadingOrder() {
    guard TiebaKindListContentView.needsReadingElements, let model else {
      accessibilityElements = nil
      return
    }
    avatarControl.isAccessibilityElement = true
    avatarControl.accessibilityLabel = "查看\(model.nameText)的主页"
    likeControl.isAccessibilityElement = true
    likeControl.accessibilityLabel = model.post.isAgree ? "取消点赞" : "点赞"
    likeControl.accessibilityValue = String(max(0, model.post.agreeNum))
    likeControl.accessibilityTraits = model.post.isAgree ? [.button, .selected] : .button
    avatarControl.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "复制正文") { [weak self] _ in
      guard let self, self.model != nil else { return false }
      self.onEvent?(.copyContent)
      return true
    }, UIAccessibilityCustomAction(name: "本地回复草稿") { [weak self] _ in
      guard let self, self.model != nil else { return false }
      self.onEvent?(.replyDraft)
      return true
    }]
    var order: [UIView] = [titleLabel, avatarControl, levelLabel, lzLabel, floorLabel,
                           hotLabel, metaLabel, likeControl, menuButton]
    if avatarControl.isHidden { order.insert(nameLabel, at: 1) }
    var body: [UIView] = [textNode.isAccessibilityElement ? textNode : textAccessibilityOverlay, blockedTipView]
    for part in paragraphViews { body.append(part.node.isAccessibilityElement ? part.node : part.links) }
    body.append(contentsOf: imagePlaceholderViews)
    body.append(contentsOf: videoPlaceholderViews)
    body.append(contentsOf: videoViews)
    body.append(contentsOf: audioViews)
    if model.plan.orderedBody { body.append(contentsOf: imageViews) }
    else { body.append(imageScrollView) }
    if model.plan.leadingMediaHeight > 0 {
      let leading = body.filter { !$0.isHidden && !$0.frame.isEmpty && $0.frame.minY == 0 }
      order.insert(contentsOf: leading, at: 0)
      body.removeAll { $0.frame.minY == 0 }
    }
    order += body.sorted {
      if $0.frame.minY == $1.frame.minY { return $0.frame.minX < $1.frame.minX }
      return $0.frame.minY < $1.frame.minY
    }
    order += [contextExpandButton, pollCardView, subPostsControl, toolbarReplyLabel]
    if toolbarPillsInstalled { order += [seeLzButton, sortButton] }
    accessibilityElements = order.filter { !$0.isHidden && !$0.frame.isEmpty }
  }

  @objc func voiceOverStatusDidChange() {
    installTextAccessibility()
    updateReadingOrder()
  }
}

extension TiebaPostRowView: UIGestureRecognizerDelegate {
  /// 链接按压「只按在链接上」才成立：不在链接上直接判失败。
  /// 改前症状：`UILongPressGestureRecognizer(minimumPressDuration: 0.1)` 在任何位置都会 began，
  /// UIKit 的默认裁决随即取消同一视图上仍是 .possible 的选择手势（touchesCancelled）⇒
  /// 长按正文永远走不到 0.3s 的选词，编辑菜单弹不出来。
  /// 改后行为：非链接处该识别器失败，选择手势照常计时；链接处仍按原语义出高亮 + 抬手打开。
  // `UIView` 自己就声明了 `gestureRecognizerShouldBegin`（UIKit 给的默认实现），
  // 子类扩展里再声明同名方法必须写 `override`，否则 Swift 6 直接报错。
  override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
    // 回复行「长按空白处」：只在空白区成立，落点判定见 allowsRowBlankLongPress。
    if recognizer === rowBlankPressRecognizer {
      return allowsRowBlankLongPress(at: recognizer.location(in: self))
    }
    let node = bodyNode(for: recognizer)
    guard recognizer === linkPressRecognizer || node !== textNode else { return true }
    return linkAttribute(at: recognizer.location(in: node), node: node) != nil
  }
}

extension TiebaPostRowView: @MainActor UIEditMenuInteractionDelegate {
  func editMenuInteraction(
    _ interaction: UIEditMenuInteraction,
    menuFor configuration: UIEditMenuConfiguration,
    suggestedActions: [UIMenuElement]
  ) -> UIMenu? {
    // 标题的交互与正文选择层共用本代理，靠 interaction 区分菜单来源。
    if interaction === titleMenuInteraction { return titleMenu }
    if interaction === rowBlankMenuInteraction { return rowBlankMenu }
    return selectionMenu ?? UIMenu(children: suggestedActions)
  }

  func editMenuInteraction(
    _ interaction: UIEditMenuInteraction,
    willDismissMenuFor configuration: UIEditMenuConfiguration,
    animator: any UIEditMenuInteractionAnimating
  ) {
    // 菜单收掉就把缓存的那份 UIMenu 放掉：它捕获的是行事件，留着等于替旧行续命。
    if interaction === titleMenuInteraction { titleMenu = nil }
    if interaction === rowBlankMenuInteraction { rowBlankMenu = nil }
    if interaction === selectionMenuInteraction { selectionMenu = nil }
  }
}

//
// 正文与楼中楼现在都由 TextNode 渲染（textNode / subPostTextNodes），系统 UITextView / UILabel 退场。
// 四层的接法见 buildSubviews：文本 → 链接按压高亮（TiebaLinkHighlightingNode）→ 无障碍元素层
//（TiebaTextAccessibility）→ 选择层（TiebaTextSelectionNode：长按选词 / 拖手柄 / 编辑菜单）。
// 三者都读 textNode.cachedLayout，几何与绘制同源。
// MARK: - 图片长按菜单（保存照片 / 分享照片，原 PostImageContextMenu）

extension TiebaPostRowView: UIContextMenuInteractionDelegate {
  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configurationForMenuAtLocation location: CGPoint
  ) -> UIContextMenuConfiguration? {
    // [移植 P0] 惯性滚动中长按一律不成立。
    // 本仓列表是页级 reload + 翻页模型：减速中手指压在 A 行，但 cell 可能已被
    // 复用/换页成 B 行 → 菜单会落到错的楼层。移植自上游
    // ContextUI/Sources/PeekControllerGestureRecognizer.swift:14-25，
    // 见 TiebaDecelerationGuard.swift。
    if let host = interaction.view,
       !TiebaDecelerationGuard.shouldAllowLongPress(at: location, in: host) {
      return nil
    }
    guard let model, !model.imagesHidden, let view = interaction.view as? UIImageView,
          !view.isHidden, model.images.indices.contains(view.tag),
          imageViews.indices.contains(view.tag), imageViews[view.tag] === view else { return nil }
    let image = model.images[view.tag]
    // 保存/分享仍用原图档（originSrc）；预览只显示压缩档（src），产品要求。
    let raw = image.originSrc.isEmpty ? image.src : image.originSrc
    let previewUrl = image.src.isEmpty ? image.originSrc : image.src
    guard !raw.isEmpty, !previewUrl.isEmpty else { return nil }
    // 首帧 = 被长按那格屏上已解好的位图；无图/空 bounds 就传 nil，由预览控制器
    // 自行按压缩档下载（别拿占位底色当首帧造图）。
    // [性能] 不再 `UIGraphicsImageRenderer(...).image { drawHierarchy(...) }`：长按弹菜单前
    // 在主线程整格离屏截图是卡顿来源，而 imageView.image 就是同一张像素（无图即 nil）。
    let snapshot = view.image
    let previewProvider: UIContextMenuContentPreviewProvider = {
      TiebaPhotoPreviewViewController(
        initialImage: snapshot,
        fullUrl: previewUrl,
        pixelWidth: image.width,
        pixelHeight: image.height
      )
    }
    let identity = "\(imageLoadRowKey)#\(view.tag)" as NSString
    return UIContextMenuConfiguration(identifier: identity, previewProvider: previewProvider) { [weak self] _ in
      let save = UIAction(
        title: "保存照片",
        image: UIImage(systemName: "square.and.arrow.down")
      ) { _ in
        TiebaFeedImageActions.save(
          url: raw,
          forumName: model.forumName,
          presenter: self.flatMap { TiebaViewHosts.viewController(for: $0) }
        )
      }
      let share = UIAction(
        title: "分享照片",
        image: UIImage(systemName: "square.and.arrow.up")
      ) { _ in
        guard let self, let presenter = TiebaViewHosts.viewController(for: self) else { return }
        TiebaFeedImageActions.share(
          url: raw,
          forumName: model.forumName,
          presenter: presenter,
          // sourceRect 相对 presenter.view（TiebaShareSheet 的 popover 契约）；
          // 旧写法把图片 bounds 当行坐标转换，多图格锚点会落到行左上角。
          sourceRect: view.convert(view.bounds, to: presenter.view)
        )
      }
      let copy = UIAction(title: "复制完整正文", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
        guard let self, self.model === model else { return }
        self.onEvent?(.copyContent)
      }
      return UIMenu(children: [save, share, copy])
    }
  }

  /// 升起动画锚点 = 被长按的图片格（本行 delegate 是整行，不能用 self，否则提起
  /// 整卡）。方法名一个字都不能简写/错位：简写版编译只警告、系统永远不会调用。
  /// 两个协议名都给（旧名 iOS 16 起标废弃，但 UIKitCore 里新旧选择器都还在被
  /// 引用，真机上只实现一个可能不被调），两个入口落到同一份实现。
  private func tiebaHighlightPreview(_ interaction: UIContextMenuInteraction) -> UITargetedPreview? {
    guard let view = interaction.view as? UIImageView, view.tiebaIsOnScreen else { return nil }
    return UITargetedPreview(view: view)
  }

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configuration: UIContextMenuConfiguration,
    highlightPreviewForItemWithIdentifier identifier: any NSCopying
  ) -> UITargetedPreview? {
    tiebaHighlightPreview(interaction)
  }

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configuration: UIContextMenuConfiguration,
    dismissalPreviewForItemWithIdentifier identifier: any NSCopying
  ) -> UITargetedPreview? {
    nil
  }

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
  ) -> UITargetedPreview? {
    tiebaHighlightPreview(interaction)
  }

  /// 收起动画不飞回（与信息流一致）。
  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration
  ) -> UITargetedPreview? {
    nil
  }

  /// 菜单升起瞬间的「弹出大图」触觉（旧实现 playImageLiftHaptic，与信息流一致）。
  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    willDisplayMenuFor configuration: UIContextMenuConfiguration,
    animator: UIContextMenuInteractionAnimating?
  ) {
    TiebaSceneHaptics.playImageLift()
  }

  /// 点长按预览 = 提交：收起动画走完再发图片打开事件（与点图共用 emitImageOpen；
  /// 菜单还在时开查看器会与收起动画时序打架）。几何在提交当刻取，与点图同式。
  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
    animator: any UIContextMenuInteractionCommitAnimating
  ) {
    guard let view = interaction.view as? UIImageView, !view.isHidden,
          let identity = configuration.identifier as? NSString,
          identity.isEqual(to: "\(imageLoadRowKey)#\(view.tag)") else { return }
    let index = view.tag
    let rect = view.convert(view.bounds, to: nil)
    animator.addCompletion { [weak self, weak view] in
      guard let self, let view, view.window != nil, !view.isHidden, view.tag == index,
            identity.isEqual(to: "\(self.imageLoadRowKey)#\(index)") else { return }
      self.emitImageOpen(index: index, rect: rect)
    }
  }
}
