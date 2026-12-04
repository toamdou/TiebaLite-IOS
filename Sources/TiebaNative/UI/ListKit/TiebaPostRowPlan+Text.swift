// TiebaPostRowPlan 分片 · 正文与楼中楼预览（S3 千行拆分：从 TiebaPostRowPlan.swift 逐字搬出，纯搬运）。
// 阶段 4：块间距 + 屏蔽提示 + 正文；阶段 5：父楼「展开全文」；阶段 10：楼中楼预览。
// 阶段体与原单片 init 逐字一致；跨阶段局部量用 LayoutContext（inout）承载。

import UIKit

extension TiebaPostRowPlan {
  /// 阶段 4/12：块间距 + 屏蔽提示 + 正文（逐字搬运原件 init 原 569-607 行）。
  mutating func layoutText(_ inputs: TiebaPostRowPlanInputs, _ state: inout LayoutContext) {
    let role = state.role
    let contentX = state.contentX
    let contentW = state.contentW
    var y = state.y
    // 块间距挂在"下一个块的块首"，不再挂在块尾：末尾没有块时那 12pt 会变成正文
    // 最后一行到卡底的多余空白（用户 2026-09-15 报"回复离卡底空白太多"）。
    // 回复（conversation 子楼）收窄块间距：用户反馈「回复最后一行到楼中楼预览框之间的距离偏大」。
    // hero 仍 16、父楼 12，回复 8；预览框自身再补 6（见 layoutSubPosts），合计 14pt。
    let blockGap: CGFloat
    if role == .hero {
      blockGap = TiebaPostRowLayout.mediaGap + 4
    } else if role == .reply {
      blockGap = 8
    } else {
      blockGap = TiebaPostRowLayout.mediaGap
    }
    var gap: CGFloat = 0
    func flushGap() {
      y += gap
      gap = 0
    }

    // ── 正文 / 屏蔽提示 ──
    if inputs.showsBlockedTip {
      flushGap()
      let tipFont = TiebaSimpleText.bodyFont(size: 12, weight: .regular)
      let tipHeight = max(24, ceil(tipFont.lineHeight) + 8)
      let tipWidth = min(
        max(TiebaSimpleText.singleLineWidth("内容已屏蔽", font: tipFont) + 34, 92),
        contentW
      )
      blockedTipFrame = CGRect(x: contentX, y: y, width: tipWidth, height: tipHeight)
      y += tipHeight
      gap = 8
    }
    if let text = inputs.contentText, text.length > 0 {
      flushGap()
      // 正文由 TextNode 绘制：测量期保存完整 layout，展示期只贴结果。
      let layout = TiebaPostRowText.measureBodyLayout(
        text,
        width: contentW,
        maxLines: contentMaxLines,
        lineSpacing: contentLineSpacing
      )
      contentLayout = layout
      let height = layout?.size.height ?? 0
      textFrame = CGRect(x: contentX, y: y, width: contentW, height: height)
      y += height
      gap = blockGap
    }
    state.y = y
    state.gap = gap
    state.blockGap = blockGap
  }

  /// 阶段 5/12：父楼「展开全文」（逐字搬运原件 init 原 609-630 行）。
  mutating func layoutContextExpand(_ inputs: TiebaPostRowPlanInputs, _ state: inout LayoutContext) {
    let isContext = state.isContext
    let contentX = state.contentX
    let contentW = state.contentW
    let blockGap = state.blockGap
    var y = state.y
    var gap = state.gap
    // ── 父楼「展开全文」 ──
    // 父楼从"永远 2 行"改成默认 5 行 + 原地展开：5 行仍然放不下时才出现这行按钮，
    // 点一下整段父楼按不限行重排（Subposts 页重建模型，不 push 新页面）。
    if isContext, inputs.contextExpanded == false,
       let layout = contentLayout, layout.truncated {
      gap = 0
      contextTextTruncated = true
      let expandFont = TiebaPostRowLayout.actionFont
      let expandWidth = min(
        TiebaSimpleText.singleLineWidth("展开全文", font: expandFont) + 24,
        contentW
      )
      let expandHeight = max(28, ceil(expandFont.lineHeight) + 12)
      contextExpandFrame = CGRect(
        x: contentX + contentW - expandWidth,
        y: y + 4,
        width: expandWidth,
        height: expandHeight
      )
      y += 4 + expandHeight
      gap = blockGap
    }
    state.y = y
    state.gap = gap
  }

  /// 阶段 10/12：楼中楼预览（逐字搬运原件 init 原 808-883 行）。
  mutating func layoutSubPosts(_ inputs: TiebaPostRowPlanInputs, _ state: inout LayoutContext) {
    let isContext = state.isContext
    let isReply = state.isReply
    let role = state.role
    let contentX = state.contentX
    let contentW = state.contentW
    let cardW = state.cardW
    let heroInset = state.heroInset
    var y = state.y
    var gap = state.gap
    func flushGap() {
      y += gap
      gap = 0
    }
    // ── 楼中楼预览 ──
    let subPosts = inputs.post.subPosts
    if isContext == false, !subPosts.isEmpty || inputs.post.subPostNum > 0 {
      flushGap()
      // 回复行的预览框贴得更紧（见 layoutText 里的 blockGap 说明），父楼保持 10pt。
      // 回复正文末行 → 楼中楼预览框：blockGap(8) 之外不再加钩子（用户：间距偏大）。
      y += isReply ? 0 : TiebaPostRowLayout.subPostTop
      // 预览整段收进一个浅底圆角框：框自己就是"这段是别人的回复"的分区。
      // E3：框与内容列同宽（x = contentX / width = contentW），不再左右各外扩 10pt
      // 怼到距屏幕边缘只剩 6pt；内部文字左右各缩进 boxPadding（10pt），框圆角走 media 档 10pt。
      let boxPadding = TiebaPostRowLayout.subPostBoxPadding
      let textX = contentX + boxPadding
      let textW = max(contentW - boxPadding * 2, 0)
      let boxTop = y
      var subY = boxTop + boxPadding
      for (idx, _) in subPosts.enumerated() {
        if idx > 0 {
          // 条间留白 8pt（旧版 2×gap=16 过松，E3 收紧；框内不再画分隔线）。
          subY += TiebaPostRowLayout.subPostDividerGap
        }
        // 名字与正文在**同一条富文本**里（名字 + 冒号 + 正文，见 TiebaPostRowText.subPostLine）：
        // 一个文本框吃满整行宽，不再有"名字框 + 正文框"两套排版，首行基线不可能错开。
        let nameLine = TiebaPostRowLayout.subPostLineHeight(inputs.fontScale)
        let attributed = inputs.subPostTexts.indices.contains(idx) ? inputs.subPostTexts[idx] : nil
        // E1/P0-4：测量期把 TextNode layout 一并存进 plan，主线程只贴布局结果、不再同步重排。
        let layout = attributed.flatMap {
          TiebaPostRowText.measureBodyLayout(
            $0,
            width: textW,
            maxLines: 2,
            lineSpacing: subPostLineSpacing
          )
        }
        let height = layout?.size.height ?? 0
        subPostLayouts.append(layout)
        subPostTextFrames.append(CGRect(x: textX, y: subY, width: textW, height: height))
        subY += max(height, nameLine)
      }
      let moreText: String?
      if inputs.post.subPostNum > subPosts.count {
        moreText = "查看全部 \(inputs.post.subPostNum) 条回复"
      } else if subPosts.isEmpty {
        moreText = "查看 \(inputs.post.subPostNum) 条回复"
      } else {
        moreText = nil
      }
      if let moreText {
        subY += 8
        let moreFont = TiebaPostRowLayout.moreFont
        let moreWidth = min(TiebaSimpleText.singleLineWidth(moreText, font: moreFont), textW)
        subPostsMoreFrame = CGRect(
          x: textX,
          y: subY,
          width: moreWidth,
          height: ceil(moreFont.lineHeight)
        )
        subY += subPostsMoreFrame?.height ?? 0
      }
      let boxHeight = max(subY + boxPadding - boxTop, 0)
      subPostsBoxFrame = CGRect(
        x: contentX,
        y: boxTop,
        width: contentW,
        height: boxHeight
      )
      // 回复的楼中楼预览跟随 conversation body 列；hero 仍可吃满整张主贴卡。
      if isReply {
        subPostsFrame = subPostsBoxFrame
      } else {
        subPostsFrame = CGRect(
          x: role == .hero ? heroInset : TiebaPostRowLayout.cardMarginH,
          y: boxTop,
          width: cardW,
          height: boxHeight
        )
      }
      y = boxTop + boxHeight
    }
    state.y = y
    state.gap = gap
  }
}
