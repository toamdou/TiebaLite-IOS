// TiebaFeedRowLayout 纯几何辅助（S3 千行拆分：从 TiebaFeedRowLayout.swift 逐字搬出，纯搬运）。
// 职责：一行绘制的几何量（Geometry）+ 文本列宽换算 + 首行基线偏移 + 单图/图片带/九宫格度量。
// 全部为纯函数（无状态、无缓存），测量与绘制共用同一套口径。

import UIKit
import CoreText

extension TiebaFeedRowLayout {
  /// 一行绘制所需的全部几何。测量与绘制各自调用一次，结果必须完全一致
  ///（同一容器宽度 + 同一 fontScale → 纯函数）。
  struct Geometry {
    let containerWidth: CGFloat
    let cardWidth: CGFloat
    /// 卡片内容区宽（cardWidth - 左右 padding）。
    let contentWidth: CGFloat
    /// 文本列宽 W_c（= 内容区宽 - 头像缩进）：标题/摘要/引用/单图/图片带宽的单一来源。
    let textColumnWidth: CGFloat
    /// 图片带视口宽（= 卡片盒宽，贴卡片左右边）。
    let stripViewportWidth: CGFloat
    /// 图片带内容左内边距（首图对齐文本列）。
    let stripLeadInset: CGFloat
    let fontScale: CGFloat
    let fonts: Fonts
    let lineHeights: LineHeights
    /// 是否吧页连续流样式（默认 false；下列几何字段默认值与原全局常量逐值一致）。
    let forumStyle: Bool
    let cardMarginH: CGFloat
    let cardMarginV: CGFloat
    let cardPaddingX: CGFloat
    let cardPaddingTop: CGFloat
    let cardPaddingBottom: CGFloat
    let cardRadius: CGFloat
    let drawsRowHairline: Bool
    let paragraphGap: CGFloat
    let showMoreGap: CGFloat
    let contentColumnGap: CGFloat
    let flushContentTopGap: CGFloat
    let actionRowMinHeight: CGFloat
    let actionIconSize: CGFloat
    let actionRowTopGap: CGFloat
    let actionGroupGap: CGFloat
  }

  /// 文本可用宽度（唯一的宽度换算入口）。
  static func textColumnWidth(containerWidth: CGFloat) -> CGFloat {
    max(max(containerWidth - cardMarginH * 2, 0) - cardPaddingX * 2 - contentIndent, 0)
  }

  /// 固定行高 + 顶部对齐绘制时，单行文本的**基线**相对框顶的偏移。
  ///
  /// `NSAttributedString.draw(with: .usesLineFragmentOrigin)` 在段落 min/max 行高固定时
  /// 把行盒底边贴住 descender：基线 = 行高 + descender（UIFont.descender 为负）。
  /// 旧公式按「字形盒在行盒内垂直居中」估算，与 TextKit 实际落笔位置差约 2pt，
  /// 导致据此下移元信息后「回复于 xx 前」整体沉到名字下方。
  static func drawnBaselineOffsetFromTop(font: UIFont, lineHeight: CGFloat) -> CGFloat {
    lineHeight + font.descender
  }

  /// 单行属性串字形墨迹盒相对基线的垂直中心（在基线上方为 +）。
  /// 用于把不同字号的昵称与元信息按**视觉中心**对齐，而不是按字号不同的基线对齐。
  static func glyphCenterAboveBaseline(_ attributed: NSAttributedString) -> CGFloat {
    guard attributed.length > 0 else { return 0 }
    let line = CTLineCreateWithAttributedString(attributed as CFAttributedString)
    return CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds]).midY
  }

  /// 单图高度：round(clamp(W_c × h/w, 1, mediaHeightMax))（旧实现 heightOf）。
  /// 对非有限/非正/异常宽高比做防御性钳制，保证永远返回有限值且正常图片结果不变。
  static func singleMediaHeight(for media: TiebaFeedRowMedia, columnWidth: CGFloat) -> CGFloat {
    let width: CGFloat
    if columnWidth.isFinite, columnWidth > 0 {
      width = min(max(columnWidth, 1), 100_000)
    } else {
      width = 300
    }
    let ratio: CGFloat
    if media.width.isFinite, media.height.isFinite, media.width > 0, media.height > 0 {
      let raw = CGFloat(media.height / media.width)
      ratio = raw.isFinite && raw > 0 ? min(max(raw, 0.01), 100) : 1
    } else {
      ratio = 1
    }
    let rawHeight = width * ratio
    let height = rawHeight.isFinite ? rawHeight : mediaFallbackHeight
    return min(max(height, 1), mediaHeightMax).rounded()
  }

  /// 多图带行高：round(clamp(min(W_c / rᵢ), 160, 300))（MultiImageStrip）。
  /// 媒体宽高比异常（NaN/∞/<=0）回落到 1，最终高度恒有限。
  static func stripHeight(for media: [TiebaFeedRowMedia], columnWidth: CGFloat) -> CGFloat {
    let width: CGFloat
    if columnWidth.isFinite, columnWidth > 0 {
      width = min(max(columnWidth, 1), 100_000)
    } else {
      width = 300
    }
    let natural: [CGFloat] = media.map { item in
      let ratio = item.aspectRatio
      guard ratio.isFinite, ratio > 0 else { return mediaFallbackHeight }
      let height = width / max(ratio, 0.01)
      return height.isFinite ? height : mediaFallbackHeight
    }
    let base = natural.min() ?? mediaFallbackHeight
    let safeBase = base.isFinite ? base : mediaFallbackHeight
    return min(max(safeBase, stripHeightMin), stripHeightMax).rounded()
  }

  /// Issue #5 网格几何（动态页/吧页/帖子页同一套口径，见 TiebaPostRowPlan 的网格分支）：
  /// 2 张并排 / 3–4 张四宫格 / 5 张以上六宫格，最多排 6 格，第 6 格挂 +N。
  /// 格子恒为正方形：九宫格类排布的阅读预期是等大方块，按各图自身比例会排成锯齿。
  ///
  /// 高度与每格 frame 必须由**同一个函数**算出来（测量在后台、布局在主线程），
  /// 各算各的就会出现「行高比内容矮 1pt」这类只在特定宽度复现的裂缝。
  static func gridMetrics(
    forCount count: Int,
    columnWidth: CGFloat
  ) -> (columns: Int, rows: Int, side: CGFloat, height: CGFloat) {
    let cells = min(max(count, 1), TiebaPostRowLayout.gridMaxCells)
    let columns = cells <= 2 ? cells : (cells <= 4 ? 2 : 3)
    let rows = (cells + columns - 1) / columns
    let spacing = TiebaPostRowLayout.gridSpacing
    let width = columnWidth > 0 ? columnWidth : 300
    let side = max((width - CGFloat(columns - 1) * spacing) / CGFloat(columns), 1)
    let height = max(CGFloat(rows) * side + CGFloat(max(rows - 1, 0)) * spacing, 1)
    return (columns, rows, side, height)
  }
}
