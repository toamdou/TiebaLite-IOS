// TiebaPostRowPlan 分片 · 帖内媒体块（S3 千行拆分：从 TiebaPostRowPlan.swift 逐字搬出，纯搬运）。
// 阶段 6/7/8/9：图片块（父楼缩略带/占位/单图/网格/横滑带）、视频、语音、帖内投票卡。
// 阶段体与原单片 init 逐字一致；跨阶段局部量用 LayoutContext（inout）承载。

import UIKit

extension TiebaPostRowPlan {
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
        let height = image.isTall
          ? TiebaPostRowLayout.longImageHeight
          : min(contentW / CGFloat(max(image.aspect, 0.01)), TiebaPostRowLayout.singleImageMaxHeight)
        let frame = CGRect(x: contentX, y: y, width: contentW, height: max(height, 1))
        imagesFrame = frame
        imageItemFrames = [CGRect(origin: .zero, size: frame.size)]
      } else if inputs.imagesGrid {
        // Issue #5 网格：2 张并排；3–4 张四宫格（2 列）；5–6 张六宫格（3 列）；
        // 超过 6 张只排 6 格，第 6 格右下角挂 +N（角标由行视图画，这里只给几何）。
        //   · 格子恒为正方形：九宫格类排布的阅读预期就是"等大方块"，按各图自身比例
        //     会排成锯齿状，行高也跟着不可预测（虚拟化最怕这个）。
        //   · 只排 6 格是刻意收窄：贴吧单贴上限 9 张，7–9 张时 3×3 每格只有 ~110pt，
        //     图小到看不出内容，还不如 6 格 + "+3" 直接进大图查看器。
        let cells = min(inputs.images.count, TiebaPostRowLayout.gridMaxCells)
        let columns = cells <= 2 ? cells : (cells <= 4 ? 2 : 3)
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

  /// 阶段 7/12：视频（逐字搬运原件 init 原 730-746 行）。
  mutating func layoutInlineVideo(_ inputs: TiebaPostRowPlanInputs, _ state: inout LayoutContext) {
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
    // ── 视频 ──
    if isContext == false, let video = inputs.video {
      flushGap()
      // 竖版视频按宽高比在宽列上能到上千 pt 高：上限同单图（520），横版 16:9 远在其下。
      let height = min(
        contentW / CGFloat(max(video.aspect, 0.01)),
        TiebaPostRowLayout.singleImageMaxHeight
      )
      videoFrame = CGRect(x: contentX, y: y, width: contentW, height: max(height, 1))
      y += max(height, 1)
      gap = blockGap
    } else if isContext == false, inputs.videoPlaceholder != nil {
      flushGap()
      videoPlaceholderFrame = CGRect(x: contentX, y: y, width: contentW, height: 40)
      y += 40
      gap = blockGap
    }
    state.y = y
    state.gap = gap
  }

  /// 阶段 8/12：语音（逐字搬运原件 init 原 748-754 行）。
  mutating func layoutInlineAudio(_ inputs: TiebaPostRowPlanInputs, _ state: inout LayoutContext) {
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
    // ── 语音 ──
    if isContext == false, inputs.audio != nil {
      flushGap()
      audioFrame = CGRect(x: contentX, y: y, width: contentW, height: TiebaPostRowLayout.audioHeight)
      y += TiebaPostRowLayout.audioHeight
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
      for _ in poll.options {
        pollOptionFrames.append(CGRect(
          x: pollX,
          y: cursorY,
          width: pollW,
          height: TiebaPostRowLayout.pollOptionHeight
        ))
        cursorY += TiebaPostRowLayout.pollOptionHeight + TiebaPostRowLayout.pollOptionSpacing
      }
      cursorY -= TiebaPostRowLayout.pollOptionSpacing
      let metaText = TiebaPostRowLayout.pollMetaText(poll)
      if metaText.isEmpty == false {
        let font = TiebaPostRowLayout.pollMetaFont
        let metaHeight = max(ceil(font.lineHeight), TiebaPostRowLayout.pollMetaLineHeight)
        pollMetaFrame = CGRect(x: pollX, y: cursorY + 8, width: pollW, height: metaHeight)
        cursorY += 8 + metaHeight
      }
      let pollHeight = max(cursorY + pollPadding - cardTop, TiebaPostRowLayout.pollOptionHeight)
      pollCardFrame = CGRect(x: contentX, y: cardTop, width: contentW, height: pollHeight)
      y = cardTop + pollHeight
      gap = 0
    }
    state.y = y
    state.gap = gap
  }
}
