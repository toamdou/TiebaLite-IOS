// TiebaPostRowPlan 分片 · 帖内媒体块（S3 千行拆分：从 TiebaPostRowPlan.swift 逐字搬出，纯搬运）。
// 阶段 6/7/8/9：图片块（父楼缩略带/占位/单图/网格/横滑带）、视频、语音、帖内投票卡。
// 阶段体与原单片 init 逐字一致；跨阶段局部量用 LayoutContext（inout）承载。

import UIKit

extension TiebaPostRowPlan {
  mutating func layoutLeadingMedia(_ inputs: TiebaPostRowPlanInputs, _ state: inout LayoutContext) {
    let width = inputs.containerWidth
    switch inputs.blocks.first {
    case .image(0):
      guard inputs.canLoadImages, !inputs.imagesHidden, let first = inputs.images.first,
        !inputs.imagesGrid || inputs.images.count == 1 || orderedBody else { return }
      edgeToEdgeImage = true
      leadingMediaHeight = Self.inlineHeight(first, width: width, viewportHeight: inputs.viewportHeight)
      let frame = CGRect(x: 0, y: 0, width: width, height: leadingMediaHeight)
      imagesFrame = frame
      let count = orderedBody ? 1 : min(inputs.images.count, TiebaPostRowLayout.maxImages)
      pagedImages = count > 1
      imageItemFrames = (0..<count).map { frame.offsetBy(dx: CGFloat($0) * width, dy: 0) }
    case .video(let video):
      guard inputs.videoPlaceholder == nil else { return }
      leadingMediaHeight = min(max(width / CGFloat(max(video.aspect, 0.01)), 44), TiebaPostRowLayout.singleImageMaxHeight)
      videos.append((CGRect(x: 0, y: 0, width: width, height: leadingMediaHeight), video))
    default: return
    }
    state.y += leadingMediaHeight
  }

  static func inlineHeight(_ image: TiebaThreadImage, width: CGFloat, viewportHeight: CGFloat) -> CGFloat {
    let valid = image.width.isFinite && image.height.isFinite && image.width > 0 && image.height > 0
    return CGFloat(TiebaMediaDimensions.previewHeight(width: Double(width),
      aspect: valid ? image.aspect : 0, long: image.isLongPic || image.isTall, viewport: Double(viewportHeight)))
  }

  mutating func layoutOrderedBody(_ inputs: TiebaPostRowPlanInputs, _ state: inout LayoutContext) {
    // 过滤提示已在原位置进入文字块，正文不再整体测量。
    state.blockGap = TiebaPostRowLayout.mediaGap
    let x = state.contentX
    let width = state.contentW
    let collapsed = contentMaxLines > 0
    var remaining = contentMaxLines
    var previousImage = false
    var mediaCount = 0
    let full = inputs.immersiveMedia && state.role == .hero && inputs.canLoadImages && !inputs.imagesHidden
    if full { edgeToEdgeImage = true }
    let mediaX: CGFloat = full ? 0 : x
    let mediaWidth = full ? inputs.containerWidth : width
    var frames: [CGRect] = imageItemFrames
    for block in inputs.blocks.dropFirst(leadingMediaHeight > 0 ? 1 : 0) {
      if collapsed {
        switch block {
        case .image, .audio, .video:
          contextTextTruncated = remaining == 0 || mediaCount > 0
          mediaCount += 1
        default: break
        }
        if contextTextTruncated { break }
      }
      switch block {
      case .text(let raw):
        guard let source = inputs.contentText, NSMaxRange(raw) <= source.length else { continue }
        let part = source.attributedSubstring(from: raw)
        let trimmed = part.string.trimmingCharacters(in: .newlines)
        guard !trimmed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
        if collapsed && remaining == 0 { contextTextTruncated = true; break }
        let local = (part.string as NSString).range(of: trimmed, options: .literal)
        let text = part.attributedSubstring(from: local)
        guard let layout = TiebaPostRowText.measureBodyLayout(text, width: width, maxLines: remaining, lineSpacing: contentLineSpacing) else { continue }
        state.y += previousImage ? 14 : state.gap
        let frame = CGRect(x: x, y: state.y, width: width, height: layout.size.height)
        paragraphs.append(Paragraph(range: NSRange(location: raw.location + local.location, length: local.length), frame: frame, layout: layout, limit: remaining))
        state.y = frame.maxY
        state.gap = 8
        if collapsed {
          remaining = max(0, remaining - layout.lines.count)
          contextTextTruncated = layout.truncated
        }
      case .image(let index):
        // 图片池及查看器共用从零开始的原图序。折叠只截断后缀，不能跳号后再压紧。
        guard inputs.images.indices.contains(index), index == frames.count + imagePlaceholderFrames.count else {
          assertionFailure("正文图片索引与原文不一致")
          continue
        }
        state.y += previousImage ? 5 : state.gap
        let height: CGFloat = inputs.imagesHidden ? 44
          : (collapsed ? 80 : Self.inlineHeight(inputs.images[index], width: mediaWidth, viewportHeight: inputs.viewportHeight))
        let frame = CGRect(x: mediaX, y: state.y, width: mediaWidth, height: height)
        if inputs.imagesHidden { imagePlaceholderFrames.append(frame) }
        else { frames.append(frame) }
        state.y = frame.maxY
        state.gap = 14
        previousImage = true
        continue
      case .video(let video):
        state.y += state.gap
        let limit: CGFloat = collapsed ? 80 : TiebaPostRowLayout.singleImageMaxHeight
        let height: CGFloat = inputs.videoPlaceholder == nil
          ? min(max(width / CGFloat(max(video.aspect, 0.01)), 44), limit) : 44
        let frame = CGRect(x: x, y: state.y, width: width, height: height)
        if inputs.videoPlaceholder != nil { videoPlaceholderFrames.append(frame) }
        else { videos.append((frame, video)) }
        state.y = frame.maxY
        state.gap = 14
      case .audio(let src, let duration):
        state.y += state.gap
        let frame = CGRect(x: x, y: state.y, width: width, height: TiebaPostRowLayout.audioHeight)
        audios.append((frame, src, duration))
        state.y = frame.maxY
        state.gap = 14
      case .boundary: break
      }
      if contextTextTruncated { break }
      previousImage = false
    }
    if let first = frames.first, let last = frames.last {
      imagesFrame = first.union(last)
      imageItemFrames = frames.map { $0.offsetBy(dx: -mediaX, dy: -first.minY) }
      imagesGrid = true // 固定坐标，禁用横向滚动。
    }
    layoutContextExpand(inputs, &state)
  }

  /// 阶段 6/12：图片块（父楼缩略带 / 占位 / 单图 / 网格 / 横滑带；逐字搬运原件 init 原 632-728 行）。
  mutating func layoutInlineImages(_ inputs: TiebaPostRowPlanInputs, _ state: inout LayoutContext) {
    let isContext = state.isContext
    let contentX = state.contentX
    let contentW = state.contentW
    let blockGap = state.blockGap
    var y = state.y
    var gap = state.gap
    func flushGap() {
      y += gap
      gap = 0
    }
    // ── 图片块（固定父楼只留一条紧凑上下文缩略带；hero / 回复沿用原媒体节奏）──
    // 开了多图网格时父楼也走网格：设置是全局口径，唯独父楼还是横排会很割裂。
    if isContext, inputs.images.isEmpty == false, inputs.imagesGrid == false {
      flushGap()
      let side: CGFloat = 64
      let spacing: CGFloat = TiebaDesignSystem.Space.s
      if inputs.imagesHidden {
        imagePlaceholderFrames = [
          CGRect(x: contentX, y: y, width: contentW, height: 40)
        ]
        imagesFrame = CGRect(x: contentX, y: y, width: contentW, height: 40)
        y += 40
      } else {
        var x: CGFloat = 0
        for image in inputs.images.prefix(4) {
          let itemWidth = min(max(side * CGFloat(image.aspect), 56), 96)
          imageItemFrames.append(CGRect(x: x, y: 0, width: itemWidth, height: side))
          x += itemWidth + spacing
        }
        imagesFrame = CGRect(
          x: contentX,
          y: y,
          width: min(max(x - spacing, 1), contentW),
          height: side
        )
        y += side
      }
      gap = blockGap
    } else if inputs.imagesHidden, inputs.images.isEmpty == false {
      flushGap()
      let count = min(inputs.images.count, TiebaPostRowLayout.maxImages)
      let rowHeight: CGFloat = 40
      let rowSpacing: CGFloat = TiebaDesignSystem.Space.s
      var y2 = y
      for _ in 0..<count {
        imagePlaceholderFrames.append(CGRect(x: contentX, y: y2, width: contentW, height: rowHeight))
        y2 += rowHeight + rowSpacing
      }
      imagesFrame = CGRect(x: contentX, y: y, width: contentW, height: max(y2 - rowSpacing - y, 0))
      y = y2 - rowSpacing
      gap = blockGap + rowSpacing
    } else if inputs.images.isEmpty == false {
      flushGap()
      if inputs.images.count == 1 {
        let image = inputs.images[0]
        // 只检查原始片段，过滤后的空串不能把带说明的图片提升为通边图。
        let wideHeight = inputs.containerWidth / CGFloat(image.aspect)
        edgeToEdgeImage = state.role == .hero && inputs.canLoadImages
          && inputs.post.poll == nil && !image.isLongPic
          && image.width.isFinite && image.height.isFinite && image.height > 0
          && TiebaMediaDimensions.covers(width: image.width, points: Double(inputs.containerWidth),
            scale: Double(1 / inputs.hairline), url: inputs.selectedImageURL)
          && (0.8...2.2).contains(image.aspect)
          && wideHeight <= inputs.viewportHeight * 0.56 && inputs.containerWidth <= 680
          && ![image.src, image.bigSrc, image.originSrc].contains { $0.lowercased().contains(".gif") }
          && inputs.post.content.allSatisfy { segment in
            switch segment {
            case .image: return true
            case .text(let text): return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            default: return false
            }
          }
        if inputs.immersiveMedia && state.role == .hero && inputs.canLoadImages {
          edgeToEdgeImage = true
        }
        let height = edgeToEdgeImage && inputs.immersiveMedia
          ? Self.inlineHeight(image, width: inputs.containerWidth, viewportHeight: inputs.viewportHeight)
          : edgeToEdgeImage ? wideHeight
          : Self.inlineHeight(image, width: contentW, viewportHeight: inputs.viewportHeight)
        let frame = CGRect(x: edgeToEdgeImage ? 0 : contentX, y: y,
                           width: edgeToEdgeImage ? inputs.containerWidth : contentW, height: max(height, 1))
        imagesFrame = frame
        imageItemFrames = [CGRect(origin: .zero, size: frame.size)]
      } else if state.role == .hero && inputs.immersiveMedia && inputs.canLoadImages && !inputs.imagesGrid {
        let width = inputs.containerWidth
        let height = Self.inlineHeight(inputs.images[0], width: width, viewportHeight: inputs.viewportHeight)
        pagedImages = true
        edgeToEdgeImage = true
        imagesFrame = CGRect(x: 0, y: y, width: width, height: height)
        imageItemFrames = inputs.images.prefix(TiebaPostRowLayout.maxImages).indices.map {
          CGRect(x: CGFloat($0) * width, y: 0, width: width, height: height)
        }
      } else if inputs.imagesGrid {
        // Issue #5 网格：2 张并排；3–4 张四宫格（2 列）；5–6 张六宫格（3 列）；
        // 超过 6 张只排 6 格，第 6 格右下角挂 +N（角标由行视图画，这里只给几何）。
        //   · 格子恒为正方形：九宫格类排布的阅读预期就是"等大方块"，按各图自身比例
        //     会排成锯齿状，行高也跟着不可预测（虚拟化最怕这个）。
        //   · 只排 6 格是刻意收窄：贴吧单贴上限 9 张，7–9 张时 3×3 每格只有 ~110pt，
        //     图小到看不出内容，还不如 6 格 + "+3" 直接进大图查看器。
        let cells = min(inputs.images.count, TiebaPostRowLayout.gridMaxCells)
        let columns = cells == 2 || cells == 4 ? 2 : 3
        let rows = (cells + columns - 1) / columns
        let spacing = TiebaPostRowLayout.gridSpacing
        let side = max(
          (contentW - CGFloat(columns - 1) * spacing) / CGFloat(max(columns, 1)),
          1
        )
        var frames: [CGRect] = []
        for index in 0..<cells {
          frames.append(CGRect(
            x: CGFloat(index % columns) * (side + spacing),
            y: CGFloat(index / columns) * (side + spacing),
            width: side,
            height: side
          ))
        }
        imagesFrame = CGRect(
          x: contentX,
          y: y,
          width: contentW,
          height: max(CGFloat(rows) * side + CGFloat(max(rows - 1, 0)) * spacing, 1)
        )
        imageItemFrames = frames
        imagesGrid = true
      } else {
        var x: CGFloat = 0
        var frames: [CGRect] = []
        for image in inputs.images.prefix(TiebaPostRowLayout.maxImages) {
          let itemWidth = min(max(TiebaPostRowLayout.stripHeight * CGFloat(image.aspect), 56), 300)
          frames.append(CGRect(x: x, y: 0, width: itemWidth, height: TiebaPostRowLayout.stripHeight))
          x += itemWidth + TiebaPostRowLayout.stripSpacing
        }
        imagesFrame = CGRect(x: contentX, y: y, width: contentW, height: TiebaPostRowLayout.stripHeight)
        imageItemFrames = frames
      }
      y += (imagesFrame?.height ?? 0)
      gap = blockGap
    }
    state.y = y
    state.gap = gap
  }

  /// 阶段 9/12：帖内投票卡（逐字搬运原件 init 原 756-806 行）。
  mutating func layoutPollCard(_ inputs: TiebaPostRowPlanInputs, _ state: inout LayoutContext) {
    let role = state.role
    let contentX = state.contentX
    let contentW = state.contentW
    var y = state.y
    var gap = state.gap
    func flushGap() {
      y += gap
      gap = 0
    }
    // ── 帖内投票卡（F-B）──
    // hero 主贴在正文之后（楼中楼预览框之后、卡底留白之前）整行插入。楼中楼预览框
    // 代表"别人的回复"，投票属于主贴内容，故在其上方、正文媒体之下。
    if role == .hero, let poll = inputs.post.poll, poll.options.isEmpty == false {
      flushGap()
      y += TiebaPostRowLayout.pollCardGap
      let pollPadding = TiebaPostRowLayout.pollCardPadding
      let pollX = contentX + pollPadding
      let pollW = max(contentW - pollPadding * 2, 0)
      let cardTop = y
      var cursorY = cardTop + pollPadding

      if poll.title.isEmpty == false {
        let font = TiebaPostRowLayout.pollTitleFont
        let lineHeight = max(TiebaPostRowLayout.pollTitleLineHeight, ceil(font.lineHeight))
        let attributed = TiebaSimpleText.makeAttributed(
          text: poll.title,
          font: font,
          lineHeight: lineHeight,
          truncating: false
        )
        let height = TiebaSimpleText.measureHeight(
          attributed,
          width: pollW,
          maxLines: TiebaPostRowLayout.pollTitleLineLimit
        )
        pollTitleFrame = CGRect(x: pollX, y: cursorY, width: pollW, height: height)
        cursorY += height + TiebaDesignSystem.Space.s
      }
      for option in poll.options {
        let detail = TiebaPostRowLayout.pollOptionDetailText(poll, option: option)
        let detailWidth = ceil(TiebaSimpleText.singleLineWidth(detail, font: TiebaPostRowLayout.pollOptionDetailFont))
        let labelWidth = max(1, pollW - 2 * TiebaPostRowLayout.pollOptionTextInset - 22
          - TiebaPostRowLayout.pollOptionDetailGap - detailWidth)
        let labelHeight = (option.text as NSString).boundingRect(
          with: CGSize(width: labelWidth, height: .greatestFiniteMagnitude),
          options: [.usesLineFragmentOrigin, .usesFontLeading],
          attributes: [.font: TiebaPostRowLayout.pollOptionFont], context: nil).height
        let height = max(TiebaPostRowLayout.pollOptionHeight, ceil(labelHeight) + 12)
        pollOptionFrames.append(CGRect(
          x: pollX,
          y: cursorY,
          width: pollW,
          height: height
        ))
        cursorY += height + TiebaPostRowLayout.pollOptionSpacing
      }
      cursorY -= TiebaPostRowLayout.pollOptionSpacing
      let metaText = TiebaPostRowLayout.pollMetaText(poll)
      if metaText.isEmpty == false {
        let font = TiebaPostRowLayout.pollMetaFont
        let metaHeight = max(TiebaPostRowLayout.pollMetaLineHeight, ceil((metaText as NSString).boundingRect(
          with: CGSize(width: max(1, pollW), height: .greatestFiniteMagnitude),
          options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil).height))
        pollMetaFrame = CGRect(x: pollX, y: cursorY + 8, width: pollW, height: metaHeight)
        cursorY += 8 + metaHeight
      }
      let submitHeight = max(44, ceil(TiebaPostRowLayout.actionFont.lineHeight) + 12)
      pollSubmitFrame = CGRect(x: pollX, y: cursorY + 8, width: pollW, height: submitHeight)
      cursorY += 8 + submitHeight
      let pollHeight = max(cursorY + pollPadding - cardTop, TiebaPostRowLayout.pollOptionHeight)
      pollCardFrame = CGRect(x: contentX, y: cardTop, width: contentW, height: pollHeight)
      y = cardTop + pollHeight
      gap = 0
    }
    state.y = y
    state.gap = gap
  }
}
