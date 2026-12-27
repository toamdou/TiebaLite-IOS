// TiebaPostRowPlan 分片 · 主贴卡内底部操作区（回复数 + 只看楼主 + 轻量排序菜单）。
// 主帖和讨论区之间留 10pt 分组底。

import UIKit

extension TiebaPostRowPlan {
  /// 讨论标题与只看楼主、排序菜单。
  /// 几何全部在 contentX…contentW 内容列内，行高仍由 layoutCardFrame 收口。
  mutating func layoutToolbar(_ inputs: TiebaPostRowPlanInputs, _ state: inout LayoutContext) {
    guard state.role == .hero, let toolbar = inputs.toolbar else { return }
    let contentX = state.contentX
    let contentW = state.contentW
    let isAX = state.isAX
    let line: CGFloat = 10
    let gapBefore = max(state.gap, TiebaDesignSystem.Space.ms)
    let dividerY = state.y + gapBefore
    hairlineFrame = CGRect(
      x: 0,
      y: dividerY,
      width: inputs.containerWidth,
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
    let title = NSMutableAttributedString(
      string: "回复 \(TiebaForumFormat.count(toolbar.replyNum))", attributes: [.font: replyCountFont]
    )
    // 翻页只刷新文案。按总页数的位数预留当前页宽度，跨十位时无需重测主帖。
    if let page = toolbar.pageLabel, let slash = page.firstIndex(of: "/") {
      let suffix = page[slash...]
      let digits = suffix.filter { $0.isNumber }.count
      let reserved = String(repeating: "8", count: digits)
      title.append(NSAttributedString(
        string: " · \(reserved)\(suffix)", attributes: [.font: TiebaPostRowLayout.metaFont]
      ))
    }
    let titleWidth = ceil(title.size().width)
    let pillsWidth = seeLzWidth + 8 + sortWidth
    // 常规字号单行；只有 AX 或两枚胶囊 + 标题都放不下时才纵向排以免裁切。
    let verticalToolbar = isAX || pillsWidth + titleWidth + 8 > availableWidth
    if verticalToolbar {
      toolbarTextMaxLines = 0
      var cursorY = toolbarY + 2
      let titleHeight = max(titleLineHeight, TiebaSimpleText.measureHeight(
        title, width: availableWidth, maxLines: 0
      ))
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
      width: max(pillX - seeLzWidth - contentX - TiebaDesignSystem.Space.s, 0),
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
