// TiebaPostRowPlan 分片 · 主贴卡内底部操作区（回复数 + 只看楼主 + 轻量排序菜单）。
// 位于主贴 16pt 主卡内部、标题/正文/媒体之后；回复/父楼不排工具栏。

import UIKit

extension TiebaPostRowPlan {
  /// 主贴卡内底部：细分隔线 + 「全部回复 · N」+ 只看楼主 / 排序两枚轻量胶囊。
  /// 几何全部在 contentX…contentW 内容列内，行高仍由 layoutCardFrame 收口。
  mutating func layoutToolbar(_ inputs: TiebaPostRowPlanInputs, _ state: inout LayoutContext) {
    guard state.role == .hero, let toolbar = inputs.toolbar else { return }
    let contentX = state.contentX
    let contentW = state.contentW
    let isAX = state.isAX
    let line = inputs.hairline
    // 内容块之后：若上一块已留 gap 则沿用，否则补 12pt；分隔线贴合内容列左右缘。
    let gapBefore = max(state.gap, TiebaDesignSystem.Space.ms)
    let dividerY = state.y + gapBefore
    hairlineFrame = CGRect(
      x: contentX,
      y: dividerY,
      width: contentW,
      height: line
    )
    let toolbarY = dividerY + line
    let availableWidth = max(contentW, 0)
    guard availableWidth > 0 else { return }

    let pillFont = TiebaPostRowLayout.pillFont
    let replyCountFont = TiebaPostRowLayout.replyCountFont
    let pillHitHeight = max(44, ceil(pillFont.lineHeight) + 12)
    let titleLineHeight = ceil(replyCountFont.lineHeight)
    let sortTitle = toolbar.sort.title
    let sortWidth =
      TiebaSimpleText.singleLineWidth(sortTitle, font: pillFont) + 28
      + TiebaPostRowLayout.pillChevronWidth
    let seeLzWidth = TiebaSimpleText.singleLineWidth("只看楼主", font: pillFont) + 28
    let pageLabel = toolbar.pageLabel ?? ""
    let titleText = pageLabel.isEmpty
      ? "全部回复 · \(toolbar.replyNum)"
      : "全部回复 · \(toolbar.replyNum) · \(pageLabel)"
    let titleWidth = TiebaSimpleText.singleLineWidth(titleText, font: replyCountFont)
    let titleLines = max(
      Int(ceil(titleWidth / max(availableWidth, 1))),
      1
    )
    let pillsWidth = seeLzWidth + 8 + sortWidth
    // 常规字号单行；只有 AX 或两枚胶囊 + 标题都放不下时才纵向排以免裁切。
    let verticalToolbar = isAX || pillsWidth + 24 > availableWidth
    if verticalToolbar {
      toolbarTextMaxLines = min(max(titleLines, 1), 2)
      var cursorY = toolbarY + 2
      let titleHeight = titleLineHeight * CGFloat(toolbarTextMaxLines)
      toolbarTextFrame = CGRect(
        x: contentX,
        y: cursorY,
        width: availableWidth,
        height: titleHeight
      )
      cursorY += titleHeight + 6
      let buttonWidth = min(max(max(seeLzWidth, sortWidth), 160), availableWidth)
      toolbarSeeLzFrame = CGRect(
        x: contentX,
        y: cursorY,
        width: buttonWidth,
        height: pillHitHeight
      )
      cursorY += pillHitHeight + 2
      toolbarSortFrame = CGRect(
        x: contentX,
        y: cursorY,
        width: buttonWidth,
        height: pillHitHeight
      )
      cursorY += pillHitHeight
      toolbarFrame = CGRect(
        x: contentX,
        y: toolbarY,
        width: availableWidth,
        height: max(cursorY - toolbarY + 2, pillHitHeight)
      )
      state.y = toolbarFrame?.maxY ?? state.y
      state.gap = 0
      return
    }
    toolbarTextMaxLines = 1
    let toolbarHeight = max(44, titleLineHeight + 20, pillHitHeight + 8)
    let pillY = toolbarY + (toolbarHeight - pillHitHeight) / 2
    var pillX = contentX + availableWidth
    toolbarSortFrame = CGRect(
      x: pillX - sortWidth,
      y: pillY,
      width: sortWidth,
      height: pillHitHeight
    )
    pillX -= sortWidth + 8
    toolbarSeeLzFrame = CGRect(
      x: pillX - seeLzWidth,
      y: pillY,
      width: seeLzWidth,
      height: pillHitHeight
    )
    toolbarTextFrame = CGRect(
      x: contentX,
      y: toolbarY,
      width: max(pillX - contentX - TiebaDesignSystem.Space.s, 0),
      height: toolbarHeight
    )
    toolbarFrame = CGRect(
      x: contentX,
      y: toolbarY,
      width: availableWidth,
      height: toolbarHeight
    )
    state.y = toolbarY + toolbarHeight
    state.gap = 0
  }
}
