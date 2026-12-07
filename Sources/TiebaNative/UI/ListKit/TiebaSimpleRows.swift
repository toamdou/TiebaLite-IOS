// TiebaLite — 通用列表行（TiebaSimpleRows）
//
// 用途（2026-09-13，旧列表组件拆除第 3 批）：把"非信息流卡片"的旧行
// 搬到原生。这些界面（吧务团队 / 吧成员 / 粉丝关注 / 消息）原来用
// 旧列表组件 + 旧行组件渲染，行形状与信息流卡片无关，但结构高度同质：
// 头像 + 两行文本 + 尾随箭头 / 正文 + 时间 / 分组标题 / 说明卡。
//
// 设计：**变体驱动的单一测量 + 单一绘制**，不为每个界面各写一套行视图：
//   - 变体（variant）：user（头像行）/ message（消息行）/ section（分组标题行）/
//     summary（说明卡行）。上层只推"信息"（文本、颜色、尺寸键），不推行级样式；
//   - 几何默认值集中在各变体的 init 分支，注释逐项标出旧实现来源 + 字段。
//     上层只覆盖差异键（如吧务行的 avatarSize 46 / paddingV 11），未覆盖走默认；
//   - 测量在后台串行队列整页一趟（与 TiebaRowMetrics 同一架构、同一套
//     TextKit 调用），行视图绘制期零测量；测量结果按（pageKey, 0.5pt 量化宽）
//     键控整页缓存 + LRU（maxPages = 8）。
//
// 与 TiebaRowMetrics 的关系：那边是信息流卡片（TiebaFeedRowModel）专用的
// 700 行几何，行形状完全绑定旧卡片；本文件是它的**同类并列实现**，
// 共享 TiebaFeedRowPalette（主题色板）与 TiebaRowText 的 TextKit 测量，但
// attributed 串**不写前景色**——换主题时只重贴色，不重测（TiebaFeedRowModel
// 把 .label 色写进了串，靠 refreshDynamicLayerColors 补救）。
//
// ⚠️ 宽度不做全局闸门：同屏多个列表各自的宽度不同（消息列表 16pt 横内缩、
// 吧务 0），全局闸门会互相清页。这里页键 =（pageKey, 宽度），查询显式传宽度，
// 互不干扰（TiebaRowMetrics 同一纪律）。
//
// 复用纪律：cell 复用前调 prepareForReuse()（取消在途图片请求、清文本），
// 绘制内容完全由 (pageKey, index) 对应的模型决定。

import UIKit
import Nuke
import NukeExtensions

// MARK: - 色板（TiebaFeedRowPalette + 本批行需要的额外 token）

// MARK: - 文本工具（与 typographyStyles 的显式 lineHeight 对齐）

/// 字号 → UIFont.TextStyle 映射（旧实现文本 allowFontScaling 默认开，原生用
/// UIFontMetrics 复刻；映射按字号就近取档，与 TiebaFeedRowLayout.Fonts 同法）。

// MARK: - 变体与文本块

/// 行变体（上层的 rows[i].variant；未知值按 user 兜底）。
public nonisolated enum TiebaSimpleRowVariant: String, Sendable {
  /// 头像 + 标题（+ 等级徽章）+ 副标题 + 尾随箭头（粉丝关注 / 吧务成员）。
  case user
  /// 头像 + 昵称（+ 类型图标）+ 正文（≤2 行）+ 原贴标题 + 时间（消息列表）。
  case message
  /// 分组标题行：色条 + 标题 + 计数 chip（吧务角色分组 / 吧成员分组）。
  case section
  /// 说明卡行：图标方框 + 标题 + 副标题（吧务团队概览卡）。
  case summary
}

/// 一行文本块：测量结果 + 绘制输入（attributed 串在测量队列构建，绘制期只贴）。
nonisolated struct TiebaSimpleTextBlock {
  let attributed: NSAttributedString
  let font: UIFont
  let lineHeight: CGFloat
  let height: CGFloat
  let text: String
  /// 测量时用的行数上限。**绘制必须用同一个值**（N4：消息正文按 2 行测量、label 却是 numberOfLines=1 ⇒
  /// 第二行不画，UILabel 再把单行垂直居中在 2 行高的 frame 里，下方空出一整行）。
  let lines: Int
}

// MARK: - 行变体载荷（H12）

/// 四个变体各自的字段：互斥由类型保证（一个模型只可能持有一个 case）。
/// 字段与类型从原平铺并集原样搬来；取值表达式一字未改。
struct TiebaSimpleRowUserPayload {
  let marginV: CGFloat
  let paddingH: CGFloat
  let paddingV: CGFloat
  let cornerRadius: CGFloat
  let borderWidth: CGFloat
  let backgroundColor: UIColor?
  let borderColor: UIColor?
  let avatarSize: CGFloat
  let avatarURL: URL?
  let avatarInitial: String
  let showsChevron: Bool
  let chevronSize: CGFloat
  let chevronColor: UIColor?
  let subtitleBlock: TiebaSimpleTextBlock?
  let subtitleMarginTop: CGFloat
  let badgeText: String?
  let badgeBlock: TiebaSimpleTextBlock?
  let badgeTextColor: UIColor?
  let badgeBackgroundColor: UIColor?
  let badgePaddingH: CGFloat
  let badgePaddingV: CGFloat
  let badgeRadius: CGFloat
  let badgeSpacing: CGFloat
  let typeIconSize: CGFloat
  let bodyGap: CGFloat
  let headerGap: CGFloat
}

struct TiebaSimpleRowMessagePayload {
  let marginV: CGFloat
  let paddingH: CGFloat
  let paddingV: CGFloat
  let cornerRadius: CGFloat
  let borderWidth: CGFloat
  let backgroundColor: UIColor?
  let borderColor: UIColor?
  let avatarSize: CGFloat
  let avatarURL: URL?
  let avatarInitial: String
  let isUnread: Bool
  let unreadDotColor: UIColor?
  let typeIconName: String?
  let typeIconSize: CGFloat
  let typeIconColor: UIColor?
  let bodyGap: CGFloat
  let headerGap: CGFloat
  let contentBlock: TiebaSimpleTextBlock?
  let threadBlock: TiebaSimpleTextBlock?
  let timeBlock: TiebaSimpleTextBlock?
}

struct TiebaSimpleRowSectionPayload {
  let topSpacing: CGFloat
  let sectionDotColor: UIColor?
  let sectionDotSpacing: CGFloat
  let countChipText: String?
  let countChipBlock: TiebaSimpleTextBlock?
  let countChipBackgroundColor: UIColor?
  let countChipTextColor: UIColor?
  let countChipPaddingH: CGFloat
  let countChipPaddingV: CGFloat
  let countChipRadius: CGFloat
}

struct TiebaSimpleRowSummaryPayload {
  let paddingH: CGFloat
  let paddingV: CGFloat
  let cornerRadius: CGFloat
  let backgroundColor: UIColor?
  let iconName: String?
  let iconSize: CGFloat
  let iconColor: UIColor?
  let iconBoxSize: CGFloat
  let iconBoxRadius: CGFloat
  let iconBoxColor: UIColor?
  let subtitleBlock: TiebaSimpleTextBlock?
  let subtitleMarginTop: CGFloat
}

enum TiebaSimpleRowPayload {
  case user(TiebaSimpleRowUserPayload)
  case message(TiebaSimpleRowMessagePayload)
  case section(TiebaSimpleRowSectionPayload)
  case summary(TiebaSimpleRowSummaryPayload)
}

extension TiebaSimpleRowPayload {
  var userValue: TiebaSimpleRowUserPayload? { if case .user(let payload) = self { return payload }; return nil }
  var messageValue: TiebaSimpleRowMessagePayload? { if case .message(let payload) = self { return payload }; return nil }
  var sectionValue: TiebaSimpleRowSectionPayload? { if case .section(let payload) = self { return payload }; return nil }
  var summaryValue: TiebaSimpleRowSummaryPayload? { if case .summary(let payload) = self { return payload }; return nil }
}

// MARK: - 行模型

/// 单行的完整绘制输入（init 后无可写入口，跨线程只读）。
/// 字段是四个变体的并集：每个变体只读自己那几个（其余为 nil/默认值）。
public nonisolated final class TiebaSimpleRowModel: @unchecked Sendable {
  public let pageKey: String
  public let index: Int
  public let variant: TiebaSimpleRowVariant
  public let containerWidth: CGFloat
  public let measuredHeight: CGFloat
  /// accessibilityLabel（整行朗读；上层下发，缺省用标题/正文兜底）。
  public let accessibilityLabel: String

  // ── 绘制期派生（纯算术）──
  /// 卡片盒（相对行视图坐标）：上下 marginV 各一次 + bottomMargin 一次。
  var cardFrame: CGRect {
    let width = max(containerWidth - marginH * 2, 0)
    let height = max(measuredHeight - marginV * 2 - bottomMargin, 0)
    return CGRect(x: marginH, y: marginV, width: width, height: height)
  }

  /// 卡片内容区（去掉 padding 与描边）。
  var contentFrame: CGRect {
    cardFrame.insetBy(dx: paddingH + borderWidth, dy: paddingV + borderWidth)
  }

  /// 文本列宽（user：头像右侧到箭头左侧；message：头像右侧到卡片右内缘）。
  var titleColumnWidth: CGFloat {
    let content = contentFrame
    switch variant {
    case .user:
      let right = showsChevron ? content.maxX - chevronSize - gap : content.maxX
      return max(right - (content.minX + avatarSize + gap), 0)
    case .message:
      return max(content.maxX - (content.minX + avatarSize + gap), 0)
    default:
      return max(content.width, 0)
    }
  }

  /// 变体载荷（H12）：字段按变体收进各自 case，互斥由类型保证。
  /// 下面每个旧字段保留一行只读转发，取值与原「平铺并集 + 未参与变体清零」逐字等价，
  /// 因此消费点无需改动即可编译且显示不变。
  let payload: TiebaSimpleRowPayload

  let marginH: CGFloat
  let bottomMargin: CGFloat
  let gap: CGFloat
  let titleBlock: TiebaSimpleTextBlock?
  let chevronWeight: UIFont.Weight
  let sectionDotSize: CGSize

  var marginV: CGFloat { payload.userValue?.marginV ?? payload.messageValue?.marginV ?? 0 }
  var paddingH: CGFloat { payload.userValue?.paddingH ?? payload.messageValue?.paddingH ?? payload.summaryValue?.paddingH ?? 0 }
  var paddingV: CGFloat { payload.userValue?.paddingV ?? payload.messageValue?.paddingV ?? payload.summaryValue?.paddingV ?? 0 }
  var cornerRadius: CGFloat { payload.userValue?.cornerRadius ?? payload.messageValue?.cornerRadius ?? payload.summaryValue?.cornerRadius ?? 0 }
  var borderWidth: CGFloat { payload.userValue?.borderWidth ?? payload.messageValue?.borderWidth ?? 0 }
  var backgroundColor: UIColor? { payload.userValue?.backgroundColor ?? payload.messageValue?.backgroundColor ?? payload.summaryValue?.backgroundColor ?? nil }
  var borderColor: UIColor? { payload.userValue?.borderColor ?? payload.messageValue?.borderColor ?? nil }
  var avatarURL: URL? { payload.userValue?.avatarURL ?? payload.messageValue?.avatarURL ?? nil }
  var avatarInitial: String { payload.userValue?.avatarInitial ?? payload.messageValue?.avatarInitial ?? "" }
  var avatarSize: CGFloat { payload.userValue?.avatarSize ?? payload.messageValue?.avatarSize ?? 0 }
  var badgeText: String? { payload.userValue?.badgeText ?? nil }
  var badgeBlock: TiebaSimpleTextBlock? { payload.userValue?.badgeBlock ?? nil }
  var badgeTextColor: UIColor? { payload.userValue?.badgeTextColor ?? nil }
  var badgeBackgroundColor: UIColor? { payload.userValue?.badgeBackgroundColor ?? nil }
  var badgePaddingH: CGFloat { payload.userValue?.badgePaddingH ?? 0 }
  var badgePaddingV: CGFloat { payload.userValue?.badgePaddingV ?? 0 }
  var badgeRadius: CGFloat { payload.userValue?.badgeRadius ?? 0 }
  var badgeSpacing: CGFloat { payload.userValue?.badgeSpacing ?? 0 }
  var subtitleBlock: TiebaSimpleTextBlock? { payload.userValue?.subtitleBlock ?? payload.summaryValue?.subtitleBlock ?? nil }
  var subtitleMarginTop: CGFloat { payload.userValue?.subtitleMarginTop ?? payload.summaryValue?.subtitleMarginTop ?? 0 }
  var showsChevron: Bool { payload.userValue?.showsChevron ?? false }
  var chevronSize: CGFloat { payload.userValue?.chevronSize ?? 0 }
  var chevronColor: UIColor? { payload.userValue?.chevronColor ?? nil }
  var isUnread: Bool { payload.messageValue?.isUnread ?? false }
  var unreadDotColor: UIColor? { payload.messageValue?.unreadDotColor ?? nil }
  var typeIconName: String? { payload.messageValue?.typeIconName ?? nil }
  var typeIconSize: CGFloat { payload.userValue?.typeIconSize ?? payload.messageValue?.typeIconSize ?? 0 }
  var typeIconColor: UIColor? { payload.messageValue?.typeIconColor ?? nil }
  var bodyGap: CGFloat { payload.userValue?.bodyGap ?? payload.messageValue?.bodyGap ?? 0 }
  var headerGap: CGFloat { payload.userValue?.headerGap ?? payload.messageValue?.headerGap ?? 0 }
  var contentBlock: TiebaSimpleTextBlock? { payload.messageValue?.contentBlock ?? nil }
  var threadBlock: TiebaSimpleTextBlock? { payload.messageValue?.threadBlock ?? nil }
  var timeBlock: TiebaSimpleTextBlock? { payload.messageValue?.timeBlock ?? nil }
  var sectionDotColor: UIColor? { payload.sectionValue?.sectionDotColor ?? nil }
  var sectionDotSpacing: CGFloat { payload.sectionValue?.sectionDotSpacing ?? 0 }
  var countChipText: String? { payload.sectionValue?.countChipText ?? nil }
  var countChipBlock: TiebaSimpleTextBlock? { payload.sectionValue?.countChipBlock ?? nil }
  var countChipBackgroundColor: UIColor? { payload.sectionValue?.countChipBackgroundColor ?? nil }
  var countChipTextColor: UIColor? { payload.sectionValue?.countChipTextColor ?? nil }
  var countChipPaddingH: CGFloat { payload.sectionValue?.countChipPaddingH ?? 0 }
  var countChipPaddingV: CGFloat { payload.sectionValue?.countChipPaddingV ?? 0 }
  var countChipRadius: CGFloat { payload.sectionValue?.countChipRadius ?? 0 }
  var topSpacing: CGFloat { payload.sectionValue?.topSpacing ?? 0 }
  var iconName: String? { payload.summaryValue?.iconName ?? nil }
  var iconSize: CGFloat { payload.summaryValue?.iconSize ?? 0 }
  var iconColor: UIColor? { payload.summaryValue?.iconColor ?? nil }
  var iconBoxSize: CGFloat { payload.summaryValue?.iconBoxSize ?? 0 }
  var iconBoxRadius: CGFloat { payload.summaryValue?.iconBoxRadius ?? 0 }
  var iconBoxColor: UIColor? { payload.summaryValue?.iconBoxColor ?? nil }

  init(
    pageKey: String,
    index: Int,
    variant: TiebaSimpleRowVariant,
    containerWidth: CGFloat,
    measuredHeight: CGFloat,
    accessibilityLabel: String,
    marginH: CGFloat,
    bottomMargin: CGFloat,
    gap: CGFloat,
    titleBlock: TiebaSimpleTextBlock?,
    chevronWeight: UIFont.Weight,
    sectionDotSize: CGSize,
    payload: TiebaSimpleRowPayload
  ) {
    self.pageKey = pageKey
    self.index = index
    self.variant = variant
    self.containerWidth = containerWidth
    self.measuredHeight = measuredHeight
    self.accessibilityLabel = accessibilityLabel
    self.marginH = marginH
    self.bottomMargin = bottomMargin
    self.gap = gap
    self.titleBlock = titleBlock
    self.chevronWeight = chevronWeight
    self.sectionDotSize = sectionDotSize
    self.payload = payload
  }
}
