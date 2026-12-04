// TiebaPostRowPlan 分片 · 工具栏与行高（S3 千行拆分：从 TiebaPostRowPlan.swift 逐字搬出，纯搬运）。
// 阶段 12：hero → 回复之间的 toolbar 帧（verticalToolbar 两种排法）+ rowHeight。
// 阶段体与原单片 init 逐字一致；跨阶段局部量用 LayoutContext（inout）承载。

import UIKit

extension TiebaPostRowPlan {
  /// 阶段 12/12：hero → 回复工具栏 + rowHeight（逐字搬运原件 init 原 923-1028 行 + 行尾注释）。
  mutating func layoutToolbar(_ inputs: TiebaPostRowPlanInputs, _ state: inout LayoutContext) {
    let role = state.role
    let isAX = state.isAX
    let isReply = state.isReply
    let isContext = state.isContext
    let isCardAppearance = state.isCardAppearance
    let cardW = state.cardW
    let heroInset = state.heroInset
    let heroPadding = state.heroPadding
    let contentX = state.contentX
    // ── hero → 回复之间的 section divider + masthead ──
    var bottom = cardFrame.maxY
    if role == .hero, inputs.toolbar != nil {
      // 不用横线分隔主贴和回复工具栏：留白 + 字重层级已经足够。
      let toolbarY = cardFrame.maxY + 18
      let pillFont = TiebaPostRowLayout.pillFont
      let replyCountFont = TiebaPostRowLayout.replyCountFont
      let pillHitHeight = max(44, ceil(pillFont.lineHeight) + 12)
      let titleLineHeight = ceil(replyCountFont.lineHeight)
      let availableWidth = max(cardW - heroPadding * 2, 0)
      let sortTitle = inputs.toolbar?.sort.title ?? ""
      let sortWidth =
        TiebaSimpleText.singleLineWidth(sortTitle, font: pillFont) + 28
        + TiebaPostRowLayout.pillChevronWidth
      let seeLzWidth = TiebaSimpleText.singleLineWidth("只看楼主", font: pillFont) + 28
      let pageLabel = inputs.toolbar?.pageLabel ?? ""
      let titleText = pageLabel.isEmpty
        ? "全部回复 · \(inputs.toolbar?.replyNum ?? 0)"
        : "全部回复 · \(inputs.toolbar?.replyNum ?? 0) · \(pageLabel)"
      let titleWidth = TiebaSimpleText.singleLineWidth(titleText, font: replyCountFont)
      let titleLines = max(
        Int(ceil(titleWidth / max(availableWidth, 1))),
        1
      )
      let titleHeight = titleLineHeight * CGFloat(titleLines)
      let pillsWidth = seeLzWidth + 8 + sortWidth
      // 常规字号一律单行：标题放不下时截断，绝不把两枚胶囊竖着堆成两行占掉半屏
      // （用户反馈「只看楼主/热门本来在右边很小，怎么变成左对齐单行占面积」）。
      // 只有 AX 超大字号、或连两枚胶囊本身都放不下时才纵向堆叠。
      let verticalToolbar = isAX || pillsWidth + 24 > availableWidth
      if verticalToolbar {
        toolbarTextMaxLines = min(titleLines, 2)
        var cursorY = toolbarY
        toolbarTextFrame = CGRect(
          x: contentX,
          y: cursorY,
          width: availableWidth,
          height: titleHeight
        )
        cursorY += titleHeight + 8
        let buttonWidth = min(max(max(seeLzWidth, sortWidth), 160), availableWidth)
        toolbarSeeLzFrame = CGRect(
          x: contentX,
          y: cursorY,
          width: buttonWidth,
          height: pillHitHeight
        )
        cursorY += pillHitHeight + 8
        toolbarSortFrame = CGRect(
          x: contentX,
          y: cursorY,
          width: buttonWidth,
          height: pillHitHeight
        )
        cursorY += pillHitHeight
        toolbarFrame = CGRect(
          x: heroInset,
          y: toolbarY,
          width: cardW,
          height: max(cursorY - toolbarY + 4, pillHitHeight)
        )
      } else {
        toolbarTextMaxLines = 1
        let toolbarHeight = max(
          TiebaPostRowLayout.toolbarHeight,
          titleLineHeight + 20,
          pillHitHeight + 10
        )
        let pillY = toolbarY + (toolbarHeight - pillHitHeight) / 2
        var pillX = heroInset + cardW - heroPadding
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
          width: max(pillX - contentX - 10, 0),
          height: toolbarHeight
        )
        toolbarFrame = CGRect(
          x: heroInset,
          y: toolbarY,
          width: cardW,
          height: toolbarHeight
        )
      }
      bottom = toolbarFrame?.maxY ?? 0
      bottom += 4
    }
    rowHeight = if isReply {
      cardFrame.maxY + (isCardAppearance ? TiebaPostRowLayout.cardMarginV : 0)
    } else if isContext {
      cardFrame.maxY
    } else {
      bottom
    }
    // 回复/楼中楼不画 conversation rail、section rule 或行底发丝线。
    // 层级由头像列、楼主/楼层、正文和楼中楼预览框承担，不制造任何跨行连线。
  }
}
