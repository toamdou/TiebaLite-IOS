// 发现页内容表面 + 刷新回顶校验。
// 只放纯值/纯 UI 工具，不碰数据层；新文件仍在 Features/Explore 范围内。
import UIKit

enum TiebaExploreSurface {
  /// 动态卡片 / 热榜卡片 / 首页吧卡片统一使用的圆角与呼吸间距语义。
  /// 圆角跟随设计令牌（文档 16pt），避免各处再写死 20。
  static var cardRadius: CGFloat { TiebaDesignSystem.Radius.card }
  /// 卡片垂直间距统一 12pt（与 TiebaListAppearance 卡片档行距同源）。
  static var cardGap: CGFloat { TiebaListAppearance.cardMarginV }
  static let pageTopInset: CGFloat = TiebaDesignSystem.Space.s
  static let pageBottomExtra: CGFloat = TiebaDesignSystem.Space.l

  // 可读语义色统一收口到 Home/TiebaHomeAccessibleColor.swift（唯一真源）。
  // 这里保留原有 API 作为别名转发，Explore 各页调用方无需改动，亮/暗/增强对比
  // 结果与 Home 完全一致。
  static let readablePrimary = TiebaHomeAccessibleColor.primaryText
  static let readableSecondary = TiebaHomeAccessibleColor.secondaryText
  static let readableTertiary = TiebaHomeAccessibleColor.tertiaryIcon
  static let readableWarning = TiebaHomeAccessibleColor.warning
  static let readableLiked = TiebaHomeAccessibleColor.liked
  /// 全队唯一强调色（#1A62D6）别名，真实定义在 TiebaHomeAccessibleColor.brand。
  static let brandFill = TiebaHomeAccessibleColor.brand
  /// 品牌前景（链接/强调文字）别名，真实定义在 TiebaHomeAccessibleColor.brandForeground。
  static let brandForeground = TiebaHomeAccessibleColor.brandForeground

  /// 页面/卡片以系统背景为主；整块内容面不再叠 secondary/tonal 灰。
  /// 灰只留在 0.5px 分界、小 chip、头像/图片占位这些低面积元素上。
  ///
  /// 色阶收敛（D2-5）：旧实现把吧名 chip 做成 10% 品牌蓝底 + 灰色字，
  /// 淡蓝底配灰字发脏、且和全屏唯一强调色抢注意力。现在 chip 走中性
  /// `.secondarySystemFill` + 近黑字（≥4.5:1），强调色只留给可点控件/链接。
  static func palette() -> TiebaFeedRowPalette {
    var palette = TiebaFeedRowPalette.default
    palette.card = TiebaAccessibleColors.elevatedSurface
    palette.borderCard = UIColor.separator.withAlphaComponent(0.28)
    palette.placeholder = .tertiarySystemFill
    palette.chip = .secondarySystemFill
    palette.onChip = readablePrimary
    palette.avatarFallback = .secondarySystemFill
    // 正文/标题保持中性墨黑；强调色只出现在链接与可点控件（tintColor）。
    // 强调色跟导航壳主题（与其它列表 TiebaChromePalette.listPalette 同一口径）。
    palette.primary = TiebaChromeTheme.current.tint
    palette.text = readablePrimary
    palette.textSecondary = readableSecondary
    palette.textTertiary = readableTertiary
    palette.liked = readableLiked
    palette.warning = readableWarning
    return palette
  }
}

/// 刷新落位目标：滚动视图自身坐标系里的 top，已把 contentInset/adjustedContentInset
/// 算进去。宿主 container 位于分段 chrome 下方，因此这里不再额外加 chrome 高度。
@MainActor
enum TiebaExploreRefreshAnchor {
  static func targetY(for scrollView: UIScrollView) -> CGFloat {
    -scrollView.adjustedContentInset.top
  }

  static func lock(_ scrollView: UIScrollView) {
    let target = targetY(for: scrollView)
    if abs(scrollView.contentOffset.y - target) > 0.25 {
      scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: target), animated: false)
    }
  }

  #if DEBUG
  /// Debug 只在刷新锚点收尾时调用；Release 编译为空，不会刷日志。
  static func logIfClipped(context: String, scrollView: UIScrollView) {
    let target = targetY(for: scrollView)
    let overshoot = scrollView.contentOffset.y - target
    if overshoot > 0.5 {
      print(
        "[TiebaExploreRefreshAnchor] \(context) clipped by \(String(format: "%.2f", overshoot))pt "
          + "offset=\(scrollView.contentOffset.y) target=\(target) "
          + "adjustedTop=\(scrollView.adjustedContentInset.top)"
      )
    }
  }
  #endif
}
