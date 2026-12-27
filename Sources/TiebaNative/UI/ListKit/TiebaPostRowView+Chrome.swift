// TiebaPostRowView+Chrome.swift — 帖子行视图的 GIF 角标、内联媒体与指针悬停（拆分片）。
//
// 职责：GIF 探测/角标显隐（probeAndPlayGIF 及 make/hide/remove/revealGifBadge）、内联视频与 GIF 的
// 媒体区布局（layoutMedia）、iPad 指针悬停交互装配。成员逐字搬自 TiebaPostRowView.swift（行为不变）；
// 装配见 +Layout，配置见 +Configure，事件见 +Action。

import AVFoundation
import AVKit
import UIKit
import Nuke
import NukeExtensions

extension TiebaPostRowView {
  /// E7 指针门前置：UIPointerInteraction 只对 iPad 有语义；iPhone 上不建交互对象，
  /// 免得每行（含六七个控件）都挂一份永不生效的 delegate。
  func installPointerInteractions() {
    guard UIDevice.current.userInterfaceIdiom == .pad else { return }
    pointerInteractions.append(TiebaPointerInteraction(
      view: likeControl,
      customInteractionView: likeIcon,
      style: .circle(nil)
    ))
    pointerInteractions.append(TiebaPointerInteraction(
      view: subPostsControl,
      customInteractionView: subPostsBox,
      style: .default
    ))
    installHoverPointerInteractions(for: [menuButton])
  }

  func installHoverPointerInteractions(for controls: [UIView]) {
    guard UIDevice.current.userInterfaceIdiom == .pad else { return }
    for control in controls {
      pointerInteractions.append(TiebaPointerInteraction(view: control, style: .default))
    }
  }

  /// - parameter candidates: GIF 判定候选链（动图档优先，见 TiebaPostRowText.gifProbeCandidates）。
  ///   探测命中的那个 URL 就是**播放源**——判定与播放必须同源：改动前固定拿 animatedURL
  ///   播放，而 animatedURL 在服务端没给动图档时会回落到显示档（对六成动图是静态 JPEG），
  ///   于是"角标亮了却不动"。现在候选链里谁被判定为动图，就播谁。
  func probeAndPlayGIF(
    candidates: [URL?],
    naturalPixelSize: CGSize,
    view: TiebaGIFImageView,
    model: TiebaPostRowModel
  ) {
    let probeKey = ObjectIdentifier(view)
    guard candidates.contains(where: { $0 != nil }) else {
      cancelGIFProbe(for: view)
      hideGifBadge(for: view)
      return
    }
    let generation = (gifProbeGenerations[probeKey] ?? 0) + 1
    gifProbeGenerations[probeKey] = generation
    gifProbeTasks[probeKey]?.cancel()
    let modelPageKey = model.pageKey
    let modelIndex = model.index
    let task = Task { [weak self, weak view] in
      defer {
        if let self, self.gifProbeGenerations[probeKey] == generation {
          self.gifProbeTasks[probeKey] = nil
        }
      }
      // E8 + 防探测风暴：先 dwell ~300ms；快速滚过的行/被复用的格在延时后直接丢，
      // 只有停稳且真正在屏的图才发 HEAD（并发上限与网络闸门由 TiebaNuke 列表探测兜底）。
      try? await Task.sleep(for: .milliseconds(300))
      guard !Task.isCancelled else { return }
      // 滚动期间持续让位（取消即退出）：长甩动不再被 3 次上限截断后仍把 HEAD
      // 排进连接池；停稳后 200ms 内继续，离屏/复用会 cancel 任务。
      while !Task.isCancelled {
        guard let self else { return }
        if !TiebaFeedScrollGate.shared.isScrolling(in: self) { break }
        try? await Task.sleep(for: .milliseconds(200))
      }
      guard !Task.isCancelled else { return }
      guard let self, let view,
            self.gifProbeGenerations[probeKey] == generation,
            self.model?.pageKey == modelPageKey,
            self.model?.index == modelIndex else { return }
      guard view.window != nil, view.tiebaIsVisibleInWindow, self.tiebaIsVisibleInWindow else { return }
      guard let playURL = await TiebaNuke.firstGIFURLForList(among: candidates) else { return }
      // 身份判定用视图**强持有**的 model（按页键+下标比，不用 appliedModel weak）：
      // 页缓存淘汰/整页重发会让 weak 引用变 nil，于是"nil !== model"被误判成
      // "这行已经换内容"，探测结果被丢弃 → 角标不亮、动画不起播，且没有任何日志。
      guard !Task.isCancelled, self.gifProbeGenerations[probeKey] == generation,
            self.model?.pageKey == modelPageKey,
            self.model?.index == modelIndex else { return }
      guard view.window != nil, view.tiebaIsVisibleInWindow else { return }
      self.revealGifBadge(for: view)
      guard self.model?.preferences.imageLoadType != "all_no" else { return }
      // 目标尺寸单位是像素（TiebaGIFPlayer.resizedFrame 以 scale = 1 出图）：
      // 展示像素 = 视图点数 × 屏幕 scale，上界仍为源像素（只降不升）。
      let screenScale = view.traitCollection.displayScale > 0 ? view.traitCollection.displayScale : 3
      var target = CGSize(
        width: view.bounds.width * screenScale,
        height: view.bounds.height * screenScale
      )
      if naturalPixelSize.width > 1, naturalPixelSize.height > 1 {
        target.width = min(target.width, naturalPixelSize.width)
        target.height = min(target.height, naturalPixelSize.height)
      }
      tiebaLoadGifImage(
        playURL,
        targetSize: target,
        contentMode: .scaleAspectFit,
        frameBufferSize: 8,
        into: view,
        isStale: { [weak self, weak view] in
          guard let self else { return true }
          if self.model?.pageKey != modelPageKey || self.model?.index != modelIndex { return true }
          if self.gifProbeGenerations[probeKey] != generation { return true }
          if let view, view.window == nil || !view.tiebaIsVisibleInWindow { return true }
          return false
        }
      )
    }
    gifProbeTasks[probeKey] = task
  }

  /// 取消某格的在途 GIF 探测并作废旧代次（离屏/滑出窗口/复用）。
  func cancelGIFProbe(for view: TiebaGIFImageView) {
    let probeKey = ObjectIdentifier(view)
    gifProbeTasks[probeKey]?.cancel()
    gifProbeTasks.removeValue(forKey: probeKey)
    gifProbeGenerations[probeKey] = (gifProbeGenerations[probeKey] ?? 0) + 1
  }

  /// 隐藏某张图自己的 GIF 角标（滑出窗口/取消加载时）。
  func hideGifBadge(for view: TiebaGIFImageView) {
    gifBadges[ObjectIdentifier(view)]?.isHidden = true
  }

  /// GIF 角标：白字 + 细黑描边，不再使用行内 shadow（本任务只允许 hero/context/chrome 有 elevation）。
  private func makeGifBadge() -> UILabel {
    let badge = UILabel()
    badge.attributedText = NSAttributedString(
      string: "GIF",
      attributes: [
        .font: TiebaSimpleText.font(
          size: TiebaDesignSystem.Typography.caption, weight: .semibold
        ),
        .foregroundColor: UIColor.white,
        .strokeColor: UIColor.black.withAlphaComponent(0.55),
        .strokeWidth: -2,
      ]
    )
    badge.textAlignment = .center
    badge.isHidden = true
    return badge
  }

  func hideGifBadges() {
    for badge in self.gifBadges.values {
      badge.isHidden = true
    }
  }

  /// E7：复用复位时清空角标字典（隐藏 ≠ 释放；字典按 ObjectIdentifier 存，视图换行后
  /// 旧 key 永远命中不到，label 会一直挂在旧图上累积）。
  func removeGifBadges() {
    for badge in self.gifBadges.values {
      badge.removeFromSuperview()
    }
    self.gifBadges.removeAll(keepingCapacity: true)
  }

  /// GIF 角标挂到**该图自己**的右下角（[修复④a]：一图一标，挂在图上而不是行容器的坐标系里 ——
  /// 这样复用/换行/多图都不会互相覆盖，也不需要再 bringSubviewToFront）。
  ///
  /// [E5 避让] 末图同时超限时右下角还压着「+N」角标（imageBadge 挂在 imageScrollView，
  /// 与本角标坐标系不同），两者默认都钉右下 ⇒ 直接叠成一团。命中相交时把 GIF 角标
  /// 挪到该图左上角：两个角标各占一角，信息都还在。
  private func revealGifBadge(for view: TiebaGIFImageView) {
    guard view.bounds.width > 1 else { return }
    let key = ObjectIdentifier(view)
    let badge: UILabel
    if let existing = self.gifBadges[key] {
      badge = existing
    } else {
      badge = self.makeGifBadge()
      self.gifBadges[key] = badge
      view.addSubview(badge)
    }
    badge.sizeToFit()
    var origin = CGPoint(
      x: view.bounds.width - 8 - badge.bounds.width,
      y: view.bounds.height - 8 - badge.bounds.height
    )
    if !imageBadge.isHidden, let plusSuperview = imageBadge.superview {
      let badgeRect = CGRect(origin: origin, size: badge.bounds.size)
      let badgeRectInRow = view.convert(badgeRect, to: self)
      let plusRectInRow = plusSuperview.convert(imageBadge.frame, to: self)
      if plusRectInRow.intersects(badgeRectInRow) {
        origin = CGPoint(x: 8, y: 8)
      }
    }
    badge.frame = CGRect(origin: origin, size: badge.bounds.size)
    badge.isHidden = false
  }

  func trimMedia(to plan: TiebaPostRowPlan) {
    while videoViews.count > plan.videos.count {
      let view = videoViews.removeLast()
      view.prepareForReuse()
      view.removeFromSuperview()
    }
    while audioViews.count > plan.audios.count {
      let view = audioViews.removeLast()
      view.prepareForReuse()
      view.removeFromSuperview()
    }
    while videoPlaceholderViews.count > plan.videoPlaceholderFrames.count {
      videoPlaceholderViews.removeLast().removeFromSuperview()
    }
  }

  func layoutMedia(model: TiebaPostRowModel, plan: TiebaPostRowPlan) {
    trimMedia(to: plan)
    for (index, block) in plan.videos.enumerated() {
      if index == videoViews.count {
        let view = TiebaInlineVideoView()
        videoViews.append(view)
        addSubview(view)
      }
      let view = videoViews[index]
      view.frame = block.frame
      view.configure(video: block.video, preferences: model.preferences)
      view.applyPalette(model.palette)
    }
    for (index, block) in plan.audios.enumerated() {
      if index == audioViews.count {
        let view = TiebaAudioPillView()
        audioViews.append(view)
        addSubview(view)
      }
      let view = audioViews[index]
      view.frame = block.frame
      view.configure(src: block.src, duration: block.duration, palette: model.palette)
    }
    guard let placeholder = model.videoPlaceholder else { return }
    for (index, frame) in plan.videoPlaceholderFrames.enumerated() {
      if index == videoPlaceholderViews.count {
        let view = TiebaPostPlaceholderView()
        videoPlaceholderViews.append(view)
        addSubview(view)
      }
      let view = videoPlaceholderViews[index]
      view.frame = frame
      view.configure(icon: placeholder.icon, text: placeholder.text, palette: model.palette)
      view.isAccessibilityElement = true
      view.accessibilityLabel = placeholder.text
    }
  }
}
