// 消息中心（回复 / 提到 / 赞 / 私信）共用的视觉口径：
// 页面中性底 + 单层主表面 + 连续列表细发丝线 + 6/10/16 圆角阶梯；
// 品牌色只用于未读/点赞等关键状态、分段指示器与主操作，
// 所有颜色走动态语义色（亮暗 / 增强对比自动适配），字号走 TiebaSimpleText。
import UIKit

/// 消息域视觉 token。所有页面/行/气泡/骨架/分段都只从这里取色、取圆角、取字号，
/// 避免各文件再散落色值与圆角字面量。
nonisolated enum TiebaMessageStyle {

  // MARK: - 表面与线条

  /// 页面背景：中性分组底（居中内容列 16pt 边距 / 最宽 700pt）。
  /// 不退回扁平档的纯白页面底：消息域固定「分组底 + 单层连续主表面」以保持卡片层级。
  static var pageBackground: UIColor { TiebaChromeTheme.current.groupedBackground }

  /// 主内容表面（连续列表 / 私信气泡所在的那一层亮面）。
  /// 不跟 `TiebaListAppearance.isFlat` 退回页面底：消息页固定单层主表面，
  /// 避免用户切到扁平外观后连续列表失去层级。
  static var cardSurface: UIColor { TiebaChromeTheme.current.surface(.primary) }

  /// 卡内嵌套区域（引用原文 / 被赞内容 / 对方中性气泡）。
  static var nestedSurface: UIColor { TiebaChromeTheme.current.surface(.secondary) }

  /// 对方私信气泡：中性浅底，但在分组页面底上保持一层明确亮面。
  static var incomingBubbleSurface: UIColor { TiebaChromeTheme.current.surface(.primary) }

  /// 我的私信气泡：主表面混入低饱和品牌色（亮 12% / 暗 20%，增强对比略提高）。
  static var outgoingBubbleSurface: UIColor {
    let base = TiebaChromeTheme.current.surface(.primary)
    let tint = TiebaChromeTheme.current.tint
    return UIColor { traits in
      let amount: CGFloat
      if traits.accessibilityContrast == .high {
        amount = traits.userInterfaceStyle == .dark ? 0.28 : 0.20
      } else {
        amount = traits.userInterfaceStyle == .dark ? 0.20 : 0.12
      }
      return blend(base, tint, amount: amount, traits: traits)
    }
  }

  /// 分割发丝线：常规 10% / 12%，增强对比 14%（alpha 严格落在 0.08–0.14）。
  static var hairline: UIColor {
    UIColor { traits in
      let alpha: CGFloat
      if traits.accessibilityContrast == .high {
        alpha = 0.14
      } else {
        alpha = traits.userInterfaceStyle == .dark ? 0.12 : 0.10
      }
      return UIColor.label.resolvedColor(with: traits).withAlphaComponent(alpha)
    }
  }

  /// 行间发丝线高度（1 物理像素的一半口径，与全仓一致）。
  static let hairlineHeight: CGFloat = TiebaDesignSystem.Surface.hairline

  /// 未读行极浅品牌底（低饱和，不抢正文）。
  static var unreadRowTint: UIColor {
    let tint = TiebaChromeTheme.current.tint
    return UIColor { traits in
      let alpha: CGFloat
      if traits.accessibilityContrast == .high {
        alpha = 0.12
      } else {
        alpha = traits.userInterfaceStyle == .dark ? 0.11 : 0.065
      }
      return tint.resolvedColor(with: traits).withAlphaComponent(alpha)
    }
  }

  /// 头像占位底 / 首字色。
  static var avatarFallback: UIColor { TiebaChromeTheme.current.surface(.secondary) }
  static var avatarInitial: UIColor {
    TiebaChromeTheme.onTint(for: TiebaChromeTheme.current.surface(.secondary))
  }

  /// 骨架占位块：亮 10% / 暗 16%，增强对比 22%（不用与页面底色同值的次级面）。
  static var skeletonFill: UIColor {
    UIColor { traits in
      let alpha: CGFloat
      if traits.accessibilityContrast == .high {
        alpha = 0.22
      } else {
        alpha = traits.userInterfaceStyle == .dark ? 0.16 : 0.10
      }
      return UIColor.label.resolvedColor(with: traits).withAlphaComponent(alpha)
    }
  }

  /// 骨架扫光高光（亮色白带、暗色极淡白带）。
  static var shimmerHighlight: UIColor {
    UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor.white.withAlphaComponent(0.14)
        : UIColor.white.withAlphaComponent(0.55)
    }
  }

  // MARK: - 文字

  /// 主文字（未读标题 / 正文强调）。
  static var textPrimary: UIColor { .label }

  /// 强调后的次级正文（未读内容摘要）。
  static var textEmphasized: UIColor {
    UIColor { traits in
      let alpha: CGFloat = traits.accessibilityContrast == .high ? 0.96 : 0.86
      return UIColor.label.resolvedColor(with: traits).withAlphaComponent(alpha)
    }
  }

  /// 次级文字（操作动词 / 摘要 / 引用内容）。
  static var textSecondary: UIColor {
    UIColor { traits in
      let alpha: CGFloat = traits.accessibilityContrast == .high ? 0.90 : 0.70
      return UIColor.label.resolvedColor(with: traits).withAlphaComponent(alpha)
    }
  }

  /// 已读行标题：中性但略浅于未读标题。
  static var textReadPrimary: UIColor {
    UIColor { traits in
      let alpha: CGFloat
      if traits.accessibilityContrast == .high {
        alpha = 1
      } else {
        alpha = traits.userInterfaceStyle == .dark ? 0.80 : 0.76
      }
      return UIColor.label.resolvedColor(with: traits).withAlphaComponent(alpha)
    }
  }

  /// 元信息 / 时间 / 次级说明（默认 55%–60% label，增强对比 88%）。
  static var textTertiary: UIColor { TiebaAccessibleColors.metadata }

  /// 关键状态色（未读点 / 点赞图标 / 分段指示器 / 徽章文字）：在卡片表面上满足对比。
  static var accent: UIColor { TiebaChromeTheme.current.selectedForeground }

  /// 低饱和品牌底（未读数徽章底）。
  static var badgeBackground: UIColor { TiebaChromeTheme.current.selectedBackground }

  // MARK: - 字体（界面级倍率 × Dynamic Type）

  /// 方案指定消息正文/昵称 15pt（与旧消息行同值；DesignSystem 无 15 档，集中在此）。
  static let messageBodySize: CGFloat = 15

  static func nameFont(unread: Bool) -> UIFont {
    TiebaSimpleText.font(
      size: messageBodySize,
      weight: unread ? .semibold : .medium
    )
  }

  static var actionFont: UIFont {
    TiebaSimpleText.font(size: messageBodySize, weight: .regular)
  }

  static var bodyFont: UIFont {
    TiebaSimpleText.font(size: messageBodySize, weight: .regular)
  }

  static var quoteFont: UIFont {
    TiebaSimpleText.font(size: TiebaDesignSystem.Typography.footnote, weight: .regular)
  }

  /// 收到的赞底部 meta（12pt，等宽数字）。
  static var metaFont: UIFont {
    TiebaFont.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.meta, weight: .regular)
    )
  }

  /// 通知右上时间（13pt，等宽数字）。
  static var timeFont: UIFont {
    TiebaFont.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    )
  }

  static func tabTitleFont(selected: Bool) -> UIFont {
    TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body,
      weight: selected ? .semibold : .medium
    )
  }

  static var tabBadgeFont: UIFont {
    TiebaFont.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.caption, weight: .semibold)
    )
  }

  static var footerFont: UIFont {
    TiebaSimpleText.font(size: TiebaDesignSystem.Typography.footnote, weight: .regular)
  }

  static var footerButtonFont: UIFont {
    TiebaSimpleText.font(size: TiebaDesignSystem.Typography.footnote, weight: .semibold)
  }

  /// 私信气泡正文（16pt）。
  static var bubbleFont: UIFont {
    TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .regular)
  }

  // MARK: - 几何

  /// 主列表卡片 / 私信气泡外圆角（16）。
  static let cardRadius: CGFloat = TiebaDesignSystem.Radius.card
  /// 引用块 / 被赞内容块圆角（10）。
  static let quoteRadius: CGFloat = TiebaDesignSystem.Radius.media
  /// 小徽章 / 重试按钮圆角（6）。
  static let microRadius: CGFloat = TiebaDesignSystem.Radius.micro
  /// 头像直径（44–48 区间）。
  static let avatarSide: CGFloat = 48
  /// 行内边距 / 行间块距。
  static let cardPaddingH: CGFloat = TiebaDesignSystem.Space.m
  static let cardPaddingV: CGFloat = TiebaDesignSystem.Space.ms
  static let avatarGap: CGFloat = TiebaDesignSystem.Space.ms
  static let blockGap: CGFloat = TiebaDesignSystem.Space.s
  static let quotePaddingH: CGFloat = TiebaDesignSystem.Space.ms
  static let quotePaddingV: CGFloat = TiebaDesignSystem.Space.s

  // MARK: - 颜色混合（只用于动态色 provider，内部对 trait 解析）

  private static func blend(
    _ base: UIColor,
    _ overlay: UIColor,
    amount: CGFloat,
    traits: UITraitCollection
  ) -> UIColor {
    let b = base.resolvedColor(with: traits)
    let o = overlay.resolvedColor(with: traits)
    var br: CGFloat = 0
    var bg: CGFloat = 0
    var bb: CGFloat = 0
    var ba: CGFloat = 0
    var or: CGFloat = 0
    var og: CGFloat = 0
    var ob: CGFloat = 0
    var oa: CGFloat = 0
    let gotRGB =
      b.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
      && o.getRed(&or, green: &og, blue: &ob, alpha: &oa)
    if !gotRGB {
      if b.getWhite(&br, alpha: &ba), o.getWhite(&or, alpha: &oa) {
        bg = br
        bb = br
        og = or
        ob = or
      } else {
        return b
      }
    }
    let t = min(max(amount, 0), 1)
    return UIColor(
      red: br + (or - br) * t,
      green: bg + (og - bg) * t,
      blue: bb + (ob - bb) * t,
      alpha: 1
    )
  }
}

@MainActor
enum TiebaMessageSurface {
  static var pageBackground: UIColor { TiebaMessageStyle.pageBackground }

  /// 影响消息行/状态块字体的偏好键（正文/界面/跟随/旧倍率）。
  static let typographyKeys = [
    TiebaTypography.bodySizeKey,
    TiebaTypography.uiSizeKey,
    TiebaTypography.followsBodyKey,
    TiebaTypography.legacyScaleKey,
  ]

  /// 原子交接 incoming/outgoing 的显隐：先让 incoming 可见并强制布局一趟，再在同一个
  /// 关闭隐式动画的事务里隐藏 outgoing；同一帧提交最终态，无空白帧/跳动。incoming 已经
  /// 可见且 outgoing 全隐藏时直接返回，避免常规重推多跑一趟强制布局。
  static func handOff(incoming: UIView, hiding outgoing: [UIView], in host: UIView) {
    let needsWork =
      incoming.isHidden
      || outgoing.contains { $0 !== incoming && !$0.isHidden }
      || incoming.alpha < 0.999
    guard needsWork else { return }
    UIView.performWithoutAnimation {
      incoming.isHidden = false
      incoming.alpha = 1
      host.layoutIfNeeded()
      for view in outgoing where view !== incoming {
        view.isHidden = true
      }
    }
  }

  /// 状态切换入场（180–240ms 淡入 + 轻位移；Reduce Motion 直接终态）。
  /// 必须配合 `handOff` 使用：交接本身仍是无动画原子提交，保证首帧内容已布局，
  /// 这里只在交接之后给 incoming 补一段整块入场，绝不逐行入场。
  static func presentStateEntrance(_ view: UIView, animated: Bool) {
    guard animated, !TiebaReduceMotion.isEnabled, !view.isHidden else {
      view.transform = .identity
      view.alpha = 1
      return
    }
    view.transform = CGAffineTransform(translationX: 0, y: 6)
    view.alpha = 0
    TiebaAnimation.animate(
      curve: .easeOut,
      duration: TiebaAnimationDuration.tapFeedback,
      options: [.beginFromCurrentState, .allowUserInteraction]
    ) {
      view.transform = .identity
      view.alpha = 1
    }
  }

  /// 状态/骨架容器按内容列居中（iPad 宽屏与列表 700pt 内容列同宽，避免骨架横幅跳变）。
  static func pinStateColumn(_ stateView: UIView, in view: UIView) {
    let widthFill = stateView.widthAnchor.constraint(equalTo: view.widthAnchor)
    widthFill.priority = UILayoutPriority(999)
    let widthCapped = stateView.widthAnchor.constraint(
      equalToConstant: TiebaLayout.maxContentWidth
    )
    widthCapped.priority = UILayoutPriority(998)
    NSLayoutConstraint.activate([
      stateView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      stateView.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth),
      widthFill,
      widthCapped,
    ])
  }
}
