// TiebaLite — 原生设置表单（TiebaFormListView）
//
// 纯 UIKit 视图，可被原生 UIViewController 直接使用。
//
// 设置页群（设置页、帖子更多页）原先的 SwiftUI 托管形态已整体换掉：
// 每个 Host 一次 UIHostingController + 一次跨桥下发，且 Form 在二级托管下
// 有过触摸断链/测量塌缩的前科（见 TiebaSegmentedControlView 头注释）。本视图
// 改用 UIKit 的 UITableView(.insetGrouped) 直接画同一份分组列表：分组圆角、
// 卡片底色、分隔线内缩、行高、表头/脚字体全部由 UIKit 给——SwiftUI 的 Form
// 在 iOS 16+ 本身就是同一套列表渲染，所以观感是「同一个系统表单」，只是不再
// 经过 SwiftUI 托管层。系统控件优先：UIListContentConfiguration（行内容/
// 度量/值对齐）、UISwitch（开关）、UICellAccessory.popUpMenu（选择器菜单）、
// UIAlertController（确认弹窗）、UIColorWell（取色）、UIListContentConfiguration
// .groupedHeader/.groupedFooter（表头脚）——唯一合成图形是行首色块图标（见
// TiebaFormRowCell.squareIconImage，用系统绘图 API 合成，不引图片资源）。
//
// 与原业务层的分工（原生化只换渲染层，行为不变）：
//   - 数据**声明式**：调用方算好的 sections/rows 一次性下发，视图不做业务判断
//     （偏好读写、触觉、Toast、跳转、Alert 全留在调用方）。
//   - 事件**受控**语义：开关/选择器不在视图内改模型，只上报用户意图；调用方写库
//     成功后用 setValue(id:value:) 就地回推（不整表 reload），失败就不回推、开关
//     停回原值。这与旧实现的受控开关一致：授权/写库失败时不会出现
//     开关已开、状态仍关的分裂。
//   - 颜色不抄色板：主色由调用方以 #RRGGBB 下发（tint），「默认」主题下发 nil =
//     控件保持系统默认色（开关绿、按钮/图标系统蓝）——与旧实现主题色的语义
//     逐字对应（含「Picker 选中值」也随 tint 染色）。
//   - 深浅不锁在本视图：宿主子页 / 窗口级 override（TiebaChrome.setChromeDarkMode）
//     已把应用主题下发给整棵树，表单与 cell 全用系统语义色，trait 一变自己跟
//     上——调用方仍会按旧签名下发 isDark，但写入不再需要（见属性注释）。
//
// 行种类与可见形态（与迁移前的旧表单组件一一对应）：
//   link    ListItem：色块图标 + 标题 + 副标题（**无 chevron** —— ListItem 的
//           iOS 实现是 plain Button + HStack，不画 disclosure）
//   toggle  Toggle：systemImage 图标 + 标题 +（子 Text = 副标题）+ UISwitch
//   picker  Picker(.menu)：标题 + 当前值 + UICellAccessory.popUpMenu（系统自带
//           上下箭头，点行内任意处弹 UIMenu，与 SwiftUI 菜单选择器同一系统交互）
//   button  Button：着色 SF 图标 + 着色标题（Form 内 Button 的默认形态）
//   confirm ConfirmationDialog：形态同 button，点按弹 UIAlertController.actionSheet
//           （title/message/确认/取消），确认后才回调
//   text    Text：整行文字（body/subheadline/footnote/caption/headline/title）
//   hero    居中图文块（关于页：应用图标 + 名称 + 版本）
//   color   ColorPicker：标题 + 右侧色环（系统 UIColorWell：自带色井外观、
//           点击弹系统取色器、.valueChanged 回调用户选色）
//
// 2026-09-13 第二批（非列表页原生化：account / block / edit-profile / oksign /
// (tabs)/profile）新增，仍然全是系统控件：
//   textField       TextField：UITextField（单行）/ UITextView（axis=vertical），
//                   placeholder / maxLength / 受控 value（编辑中只上报，落点由调用方
//                   下一次下发决定）。多行占位用 UILabel 叠层——UIKit 的
//                   UITextView 没有 placeholder 槽（系统也没给），这是唯一自绘处。
//   segmented       Picker(.segmented)：UISegmentedControl（等宽分档）
//   option          Picker(.inline) 的一档：标题 + 选中打勾（accessoryType=.checkmark）。
//                   同一 group 的多行共用 id（= group），选中/回调都按 group。
//   menu            行尾 ellipsis UIMenu（account 每行「移除账号」）：行本身可点
//                   （onRowPress），ellipsis 弹 UIMenu（onPick(id, menuItemId)）
//   avatar          头像行：复用 TiebaForumAvatarView（Nuke 圆头像 + 失败首字）+
//                    标题/副标题 + 可选尾部按钮（UIButton，含 busy 转圈）或尾部
//                    说明文字（黑名单/屏蔽吧）
//   prominentButton Form 内系统按钮：UIButton.Configuration
//                   .borderedProminent / .bordered / .glass / .plain（可 capsule /
//                   large），整行宽度（oksign 的「一键签到」）
//   progress        线性进度：UIProgressView（tint 随主色）
//   status          图标 + 数值簇（可带标题 / 尾部说明 / 尾部转圈）：
//                   oksign 的签到统计与逐吧进度行
//   spinner         居中 UIActivityIndicatorView（加载行）
//   datePicker      DatePicker(hourAndMinute)：UIDatePicker(.compact, .time)
//   empty           区块内空态：UIContentUnavailableView（系统空态排版）
//
// 新增事件：onTextChange { id, value }（textField 每次编辑；其余事件语义不变）。
// 颜色键（color / iconTint / trailingColor）除 #RRGGBB 外还接受系统语义 token：
// label / secondaryLabel / tertiaryLabel / systemRed / systemGreen / systemOrange /
// systemBlue / systemGray（旧实现主题色板里 textSecondary 等是 rgba，转不成 hex）。

import UIKit

// MARK: - 颜色

/// 十六进制 → UIColor。本文件保持零旧框架依赖，可被原生 UIViewController 直接用。
enum TiebaFormColor {
  static func hex(_ raw: String?) -> UIColor? {
    guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), s.hasPrefix("#") else {
      return nil
    }
    s.removeFirst()
    if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
    guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
    return UIColor(
      red: CGFloat((v >> 16) & 0xFF) / 255,
      green: CGFloat((v >> 8) & 0xFF) / 255,
      blue: CGFloat(v & 0xFF) / 255,
      alpha: 1
    )
  }

  /// 颜色键解析：#RRGGBB/#RGB 或系统语义 token。
  ///
  /// 为什么需要 token：旧实现主题色板里次级/三级文字是 `rgba(...)`（如
  /// colors.textSecondary = 'rgba(60,60,67,0.6)'），解析成 hex 会丢掉 alpha 且
  /// 无法表达"跟随深浅色"；直接给系统语义色则与迁移前 SwiftUI 的
  /// `.foregroundStyle(.secondary)` / `.tint` 同源。未知 token 一律 nil（保持
  /// 系统默认色），不猜。
  static func resolve(_ raw: String?) -> UIColor? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      return nil
    }
    switch raw {
    case "label": return .label
    case "secondaryLabel": return .secondaryLabel
    case "tertiaryLabel": return .tertiaryLabel
    case "placeholderText": return .placeholderText
    case "systemRed": return .systemRed
    case "systemGreen": return .systemGreen
    case "systemOrange": return .systemOrange
    case "systemBlue": return .systemBlue
    case "systemGray": return .systemGray
    default: return hex(raw)
    }
  }
}

// MARK: - 行模型

/// 选择器的一档：value 落库、label 显示。
struct TiebaFormOption: Equatable {
  let value: String
  let label: String
}

/// 行尾 UIMenu 的一项（account 行的「移除账号」；原生画成 UIAction）。
struct TiebaFormMenuItem: Equatable {
  var id: String
  var title: String
  var icon: String?
  var destructive: Bool = false
}

/// status 行里的一簇「图标 + 数值」（oksign 的成功/失败计数、逐吧 +经验）。
struct TiebaFormStatusItem: Equatable {
  var icon: String
  var text: String
  var color: UIColor?
  /// medium/semibold/bold 覆盖（默认 regular）
  var weight: String = "regular"
}

/// 一个分组：title / footer / footerSpacer 与 rows 一起下发。
/// 以前是 [String: Any]，视图布局时还要回读 section["footer"] 取高度——同一份数据
/// 两个事实源；现在值类型一次到位，视图不再解析字典。
struct TiebaFormSection: Equatable {
  var title: String?
  var footer: String?
  /// 无 footer 文案时的空白让位高度（profile 页底栏让位）
  var footerSpacer: Double?
  var rows: [TiebaFormRow] = []
}

/// 一行。字段声明即构造入口（memberwise init）：默认值与旧实现解析时期逐字一致，
/// 调用方只写自己要覆盖的字段，键名写错是编译错误（以前拼字典只在运行时静默丢行）。
struct TiebaFormRow: Equatable {
  enum Kind: String {
    case link
    case toggle
    case picker
    case button
    case confirm
    case text
    case hero
    case color
    case textField
    case segmented
    case option
    case menu
    case avatar
    case prominentButton
    case progress
    case status
    case spinner
    case datePicker
    case empty
    /// 无级滑杆行（二级字号的正文级/界面级调节杆，见 TiebaFormSliderCell）。
    case slider
  }

  var id: String
  var kind: Kind
  var title: String = ""
  var subtitle: String?
  var icon: String?
  var iconTint: UIColor?
  /// 当前值。唯一可变字段：受控回推（setValue）就地在模型里改它，避免整表重解析。
  var value: String?
  var options: [TiebaFormOption] = []
  var destructive: Bool = false
  var disabled: Bool = false
  /// 文本/图标覆盖色（button/text 行；如「崩溃与卡顿日志」的橙、错误行的次级灰）
  var override: UIColor?
  /// SwiftUI textStyle 名：body / subheadline / footnote / caption / headline / title
  var textStyle: String = "body"
  /// hero 行的打包图（Bundle 相对路径，见 TiebaFormHeroCell）
  var imageName: String?
  var confirmTitle: String?
  var confirmMessage: String?
  var confirmLabel: String?
  /// 点行内任意处是否等价于拨开关。SwiftUI 的 `Toggle` 行是（true），
  /// 而 ListItem + trailing Switch（设置首页那几行）不是——那一行没有 onPress，
  /// 点行不该动开关。默认 true（Toggle 形态更常见）。
  var switchRowTap: Bool = true
  /// 只禁用开关、不灰整行文字（异步授权/写库挂起期间就是这状态：ListItem 的
  /// 标题/副标题保持正常色，只有 Switch 变灰不可点）。
  var switchDisabled: Bool = false

  // ── 第二批（textField / segmented / option / menu / avatar / prominentButton /
  //    progress / status / spinner / datePicker / empty）──
  /// textField：占位文案（多行时由占位 UILabel 承担）
  var placeholder: String?
  /// textField：最大字符数（0 = 不限；超长在编辑回调里截断）
  var maxLength: Int = 0
  /// textField：多行（SwiftUI axis=vertical）
  var multiline: Bool = false
  /// option / menu：当前是否选中（打勾）
  var selected: Bool = false
  /// menu：菜单项
  var menuItems: [TiebaFormMenuItem] = []
  /// segmented：分档标题（options 复用 value/label）
  /// avatar：头像图 URL（空 = 首字占位）
  var avatarURL: String?
  /// avatar：首字占位（无图/加载失败时）
  var initials: String?
  /// avatar：头像直径（默认 40）
  var avatarSize: Double = 40
  /// avatar：尾部形态："" / "button" / "text"
  var trailingStyle: String = ""
  /// avatar：尾部按钮标题或尾部说明文字
  var trailingTitle: String?
  /// avatar：尾部按钮图标（SF Symbol）
  var trailingIcon: String?
  /// avatar：尾部颜色（按钮着色 / 说明文字色；支持语义 token）
  var trailingColor: UIColor?
  /// avatar：尾部按钮 busy（转圈 + 禁用）
  var trailingBusy: Bool = false
  /// avatar：尾部按钮禁用
  var trailingDisabled: Bool = false
  /// prominentButton：borderedProminent / bordered / glass / plain
  var buttonStyle: String = "prominent"
  /// prominentButton：controlSize large
  var buttonLarge: Bool = false
  /// prominentButton：capsule 圆角
  var buttonCapsule: Bool = false
  /// progress：0...1
  var progress: Double = 0
  /// status：图标 + 数值簇
  var statusItems: [TiebaFormStatusItem] = []
  /// status：尾部说明文字（如「等待中」「+12 经验」）
  var trailingText: String?
  /// status：尾部文字色（支持语义 token）
  var trailingTextColor: UIColor?
  /// status：标题字重 regular / medium / semibold（默认 regular）
  var titleWeight: String = "regular"
  /// status：尾部转圈（「签到中」的行）
  var showsSpinner: Bool = false

  // ── slider（无级调节）──
  /// slider：可调下限 / 上限 / 量化步长（step = 0 = 不量化，取值连续）。
  var minValue: Double = 0
  var maxValue: Double = 1
  var step: Double = 0
  /// slider：实时示例文案（无级调节时用户要能看到字号在变）。
  var previewText: String?
  /// slider：默认档（「重置」按钮的目标值）。nil = 这一行没有默认档，不显示重置按钮。
  var defaultValue: Double?


  /// 行内文字字体（SwiftUI textStyle 名 → 系统动态字体，跟随 Dynamic Type）。
  var font: UIFont {
    switch textStyle {
    case "subheadline": return TiebaSimpleText.uiFont(style: .subheadline)
    case "footnote": return TiebaSimpleText.uiFont(style: .footnote)
    case "caption": return TiebaSimpleText.uiFont(style: .caption1)
    case "headline": return TiebaSimpleText.uiFont(style: .headline)
    case "title": return TiebaSimpleText.font(size: 28, weight: .bold)
    default: return TiebaSimpleText.uiFont(style: .body)
    }
  }

  /// 标题字重（status 行 / prominentButton 用）。
  var resolvedTitleWeight: UIFont.Weight {
    switch titleWeight {
    case "medium": return .medium
    case "semibold": return .semibold
    case "bold": return .bold
    default: return .regular
    }
  }
}

/// 字体叠加字重（Dynamic Type 档位 + trait 覆盖；text 行的 `font({weight:})` 对位）。
extension UIFont {
  static func tiebaFormFont(_ base: UIFont, weight: UIFont.Weight) -> UIFont {
    guard weight != .regular else { return base }
    let descriptor = base.fontDescriptor.addingAttributes([
      .traits: [UIFontDescriptor.TraitKey.weight: weight],
    ])
    return UIFont(descriptor: descriptor, size: 0)
  }
}

// MARK: - 原生表单视图

final class TiebaFormListView: UIView {
  // MARK: - 数据

  /// 整份替换 → 差异应用：结构（分组/行 id/kind）变化才整表重建；结构不变
  /// （仅行内容/值变化，例如状态刷新）就就地换 model 并 reconfigure 可见行。
  var sections: [TiebaFormSection] = [] {
    didSet {
      // setValue 同步源数据时静默（由 setValue 自己只重配目标行）。
      if isSyncingSectionValue { return }
      if Self.sameStructure(oldValue, sections) {
        applyContentOnlyChange()
      } else {
        rebuild()
      }
    }
  }

  /// 主题主色 #RRGGBB；nil = 「默认」主题（控件保持系统默认色）。
  var tintHex: String? {
    didSet {
      let next = tintHex.flatMap { TiebaFormColor.hex($0) }
      guard next != accent else { return }
      accent = next
      // 颜色只烙进可见行的配置里：局部 reconfigure 即可，不整表 reload。
      reconfigureVisibleRows()
    }
  }

  /// 应用内深浅（调用方语义输入）。**不再写 overrideUserInterfaceStyle**：深浅
  /// 由窗口级 override（TiebaChrome.setChromeDarkMode）+ 宿主子页的 trait 下发
  /// 到整棵树（含 presented 表单），表单全用系统语义色，trait 一变自己就跟上；
  /// 属性保留是因为页面仍按旧签名下发它；didSet 只重刷底色（主题切换时同深浅
  /// 也可能换主题底色，所以每次下发都刷新一次，开销只是一次颜色赋值）。
  var isDark: Bool = false {
    didSet { applyThemeAppearance() }
  }

  // MARK: - 回调（纯闭包：不依赖旧框架的事件分发器，原生 VC 也能直接接）

  /// 可点行（link/button）被按下
  var onRowPress: ((String) -> Void)?
  /// 开关被拨动（受控：视图不改模型，等调用方下发新值）
  var onToggle: ((String, Bool) -> Void)?
  /// 选择器选中新档
  var onPick: ((String, String) -> Void)?
  /// 确认弹窗点了确认
  var onConfirm: ((String) -> Void)?
  /// 取色器选了颜色（#RRGGBB 大写）；调用方写库后同样用 setValue 回推
  var onColorChange: ((String, String) -> Void)?
  /// 输入框每次编辑（textField 行；受控：视图不改真值，等调用方下发回来）
  var onTextChange: ((String, String) -> Void)?
  /// 无级滑杆被拖动（slider 行；每次 valueChanged 一次，调用方自行节流落库）
  var onSlide: ((String, Double) -> Void)?
  /// slider 行实时示例的字体提供者（页面注入，入参 = 行 id + 当前值）。
  /// 缺省 = 界面级：表单文本本来属于"界面"，不注入时跟界面字号走是对的。
  var slidePreviewFont: ((String, Double) -> UIFont)?

  // MARK: - Private

  private let tableView = UITableView(frame: .zero, style: .insetGrouped)
  private var model: [[TiebaFormRow]] = []
  /// 被隐藏的行 id（本页「界面字号跟随正文字号」= ON 时隐藏界面字号滑杆）。
  /// 隐藏是**数据源级**的删行：这样 tableView 的插入/删除动画才能给出"杆子
  /// 收回/展开"的高度动画，而不是瞬切（用户明确要求显隐要有动画）。
  private var hiddenRowIDs: Set<String> = []
  /// 拖动中被推迟的整表重排（见 reloadTableDeferringWhileTracking）。
  private var pendingReload = false
  /// setValue 同步 sections 时的重入闸门（值变化不该触发整表内容重配）。
  private var isSyncingSectionValue = false
  /// 主色（nil = 系统默认，见 tintHex）
  private var accent: UIColor?
  /// trait 登记令牌（registerForTraitChanges 的返回值需持有）。
  private var styleRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    // 行首色块图标把当时的动态色烘进位图并缓存：系统切深浅时 UITableView 只下发 trait、
    // 不重新 cellForRow，位图不重烘就会出现「标题/底色换了、色块停旧档」。
    // Dynamic Type 换档：行/表头表脚字体都按 TiebaSimpleText 现算，整表重排
    // （走 preservAnchor + 滑杆跟踪保护，不丢滚动位置也不打断拖动）。
    styleRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitPreferredContentSizeCategory.self,
    ]) { (view: TiebaFormListView, _) in
      view.invalidateIconCache()
      view.refreshTypography()
    }
    setUp()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func setUp() {
    tableView.translatesAutoresizingMaskIntoConstraints = false
    tableView.dataSource = self
    tableView.delegate = self
    tableView.rowHeight = UITableView.automaticDimension
    tableView.estimatedRowHeight = 44
    // 行自撑高（多行副标题 / hero 块）；表头/脚用系统 grouped 配置，字体与
    // 左右边距与系统表单一致。
    tableView.sectionHeaderHeight = UITableView.automaticDimension
    tableView.estimatedSectionHeaderHeight = 28
    tableView.sectionFooterHeight = UITableView.automaticDimension
    tableView.estimatedSectionFooterHeight = 28
    // 卡片底 = 主题分组底（默认 = systemGroupedBackground；自定义主题跟主题底），
    // 卡片 = 次级分组底。视图自身底色与表底一致：iPad 收窄到 700pt 居中后，
    // 两侧露出的仍是同一页面底色，看不出接缝。
    applyThemeAppearance()
    for id in TiebaFormCellRegistry.allReuseIDs {
      tableView.register(TiebaFormCellRegistry.cellClass(for: id), forCellReuseIdentifier: id)
    }
    tableView.register(TiebaFormHeroCell.self, forCellReuseIdentifier: TiebaFormHeroCell.reuseID)
    tableView.register(
      UITableViewHeaderFooterView.self,
      forHeaderFooterViewReuseIdentifier: Self.headerFooterReuseID
    )
    addSubview(tableView)
    // 安全区自适应（.automatic）：内容自动从导航栏下方开始、可滚到栏下，
    // 与迁移前 SwiftUI Form 挂在旧宿主里的行为一致。
    tableView.contentInsetAdjustmentBehavior = .automatic
    // 输入行（编辑资料/签到昵称等）编辑中拖动表单即收键盘，不挡下方内容。
    tableView.keyboardDismissMode = .onDrag
    // iPad 可读宽度：表单内容列最多 700pt 居中（两侧留白与页面同一底色）。
    // 宽度不足 700 时（iPhone / Split View）widthFill 保持铺满原行为。
    let widthFill = tableView.widthAnchor.constraint(equalTo: widthAnchor)
    widthFill.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
      tableView.centerXAnchor.constraint(equalTo: centerXAnchor),
      tableView.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth),
      tableView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
      tableView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
      tableView.topAnchor.constraint(equalTo: topAnchor),
      tableView.bottomAnchor.constraint(equalTo: bottomAnchor),
      widthFill,
    ])
  }

  /// 主题底色刷新（自定义主题底 / 默认分组底）。由 isDark 下发与
  /// FormPageController.screenThemeDidChange 调用。
  func applyThemeAppearance() {
    let background = TiebaChromeTheme.current.groupedBackground
    backgroundColor = background
    tableView.backgroundColor = background
  }

  /// 结构指纹比较：分组标题/脚注与每行 (id, kind) 完全一致才允许走就地更新；
  /// 任何增删行/换分组都返回 false 走整表 reload。
  private static func sameStructure(_ lhs: [TiebaFormSection], _ rhs: [TiebaFormSection]) -> Bool {
    guard lhs.count == rhs.count else { return false }
    for (a, b) in zip(lhs, rhs) {
      guard a.title == b.title, a.footer == b.footer, a.footerSpacer == b.footerSpacer,
        a.rows.count == b.rows.count else { return false }
      for (rowA, rowB) in zip(a.rows, b.rows) {
        guard rowA.id == rowB.id, rowA.kind == rowB.kind else { return false }
      }
    }
    return true
  }

  /// 分组结构未变：只替换行模型并重配可见 cell（不丢滚动位置、不重建行/打断输入）。
  private func applyContentOnlyChange() {
    model = sections.indices.map { visibleRows(inSection: $0) }
    reconfigureVisibleRows()
  }

  private func rebuild() {
    model = sections.indices.map { visibleRows(inSection: $0) }
    reloadTableDeferringWhileTracking()
  }

  /// 某分组当前应显示的行（整份 sections 减去被隐藏的 id）。
  private func visibleRows(inSection index: Int) -> [TiebaFormRow] {
    guard sections.indices.contains(index) else { return [] }
    return sections[index].rows.filter { !hiddenRowIDs.contains($0.id) }
  }

  /// 显隐某一行（带系统插入/删除动画）。本页用于「界面字号跟随正文字号」开关：
  /// ON ⇒ 界面字号滑杆收回去，OFF ⇒ 展开。行高与 alpha 由 UITableView 的
  /// insert/delete 动画一起做，不是瞬切（用户明确要求显隐要有动画）。
  /// ⚠️ 模型先改、再调 insert/delete（UITableView 读的是改后的行数）。
  func setHidden(id: String, hidden: Bool, animated: Bool = true) {
    guard sections.contains(where: { $0.rows.contains { $0.id == id } }) else { return }
    guard hiddenRowIDs.contains(id) != hidden else { return }
    if hidden { hiddenRowIDs.insert(id) } else { hiddenRowIDs.remove(id) }
    guard let section = sections.firstIndex(where: { $0.rows.contains { $0.id == id } }) else {
      rebuild()
      return
    }
    let old = model.indices.contains(section) ? model[section] : []
    let next = visibleRows(inSection: section)
    guard animated, abs(old.count - next.count) == 1 else {
      rebuild()
      return
    }
    model[section] = next
    if next.count > old.count {
      let row = next.firstIndex { $0.id == id } ?? 0
      tableView.insertRows(at: [IndexPath(row: row, section: section)], with: .fade)
    } else {
      let row = old.firstIndex { $0.id == id } ?? 0
      tableView.deleteRows(at: [IndexPath(row: row, section: section)], with: .fade)
    }
  }

  /// 字号变化后重排整表（行字体与行高都由 cell 现算）：整表 reloadData 是唯一
  /// 能让**离屏行**也换字体的做法（reconfigure 只覆盖可见行）。设置页行数很少，
  /// 一次 reload 的代价可忽略；调用方负责在拖动结束后再调（拖动中 reload 会把
  /// 正在被按住的滑杆一起重建，手感直接断）。
  func refreshTypography() {
    reloadTableDeferringWhileTracking()
  }

  /// reloadData 的**唯一出口**：有滑杆正被手指按着时推迟到松手之后。
  ///
  /// 为什么必须推迟：reloadData 会把可见 cell 收回复用池，而被按住的那一格里的
  /// UISlider **仍在跟踪**这次触摸；它一旦被复用给另一条滑杆行，后续每一格拖动
  /// 事件都会打到另一行的字号上 —— 用户实测「拖着一个，拖着拖着变成拖动另一个」。
  /// （拖动中 0.35s 没有新值就会触发一次字号重排，手指停一下必中。）
  private func reloadTableDeferringWhileTracking() {
    if isAnySliderTracking {
      pendingReload = true
      return
    }
    pendingReload = false
    reloadTablePreservingAnchor()
  }

  /// 整表 reload 前记住顶部可见行的锚点（行 + 行内偏移），reload 后恢复并夹到
  /// 合法滚动范围：字号/结构变化后重排时用户仍在原内容位置，不会跳回顶部。
  private struct ScrollAnchor {
    var indexPath: IndexPath?
    var offsetFromRowTop: CGFloat = 0
    var rawOffset: CGFloat = 0
  }

  private func captureScrollAnchor() -> ScrollAnchor {
    let offset = tableView.contentOffset.y
    guard let visible = tableView.indexPathsForVisibleRows?.sorted(),
      let first = visible.first,
      first.section < tableView.numberOfSections,
      first.row < tableView.numberOfRows(inSection: first.section)
    else {
      return ScrollAnchor(indexPath: nil, offsetFromRowTop: 0, rawOffset: offset)
    }
    let top = tableView.rectForRow(at: first).minY
    return ScrollAnchor(indexPath: first, offsetFromRowTop: offset - top, rawOffset: offset)
  }

  private func restoreScrollAnchor(_ anchor: ScrollAnchor) {
    let minY = -tableView.adjustedContentInset.top
    let maxY = max(
      minY,
      tableView.contentSize.height - tableView.bounds.height + tableView.adjustedContentInset.bottom
    )
    var target = anchor.rawOffset
    if let indexPath = anchor.indexPath,
      indexPath.section < tableView.numberOfSections,
      indexPath.row < tableView.numberOfRows(inSection: indexPath.section)
    {
      target = tableView.rectForRow(at: indexPath).minY + anchor.offsetFromRowTop
    }
    target = min(max(target, minY), maxY)
    guard abs(tableView.contentOffset.y - target) > 0.5 else { return }
    tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: target), animated: false)
  }

  private func reloadTablePreservingAnchor() {
    let anchor = captureScrollAnchor()
    tableView.reloadData()
    tableView.layoutIfNeeded()
    restoreScrollAnchor(anchor)
  }

  /// 是否有可见的滑杆行正在被拖动。
  private var isAnySliderTracking: Bool {
    guard let indexPaths = tableView.indexPathsForVisibleRows else { return false }
    for indexPath in indexPaths {
      let cell = tableView.cellForRow(at: indexPath) as? TiebaFormSliderCell
      if cell?.isTrackingSlider == true {
        return true
      }
    }
    return false
  }

  /// 滑杆松手：把之前推迟的重排补上（rebuild 与 refreshTypography 共用同一出口）。
  private func sliderTrackingChanged(_ tracking: Bool) {
    guard !tracking, pendingReload else { return }
    pendingReload = false
    reloadTablePreservingAnchor()
  }

  /// 受控回推：把某行 id 的 value 就地在模型里改掉，并只 reconfigure 这一行
  /// （不整表 reload）。找不到该 id 返回 false——结构性变化（增删行）仍要走
  /// sections 整份替换。
  @discardableResult
  func setValue(id: String, value: String) -> Bool {
    // 先改事实源 sections：隐藏行不在 model 里，只搜 model 会返回 false，
    // 等展开时 visibleRows 仍从 sections 取回旧值。
    guard let sourceSection = sections.firstIndex(where: { $0.rows.contains { $0.id == id } }),
      let sourceRow = sections[sourceSection].rows.firstIndex(where: { $0.id == id })
    else { return false }
    guard sections[sourceSection].rows[sourceRow].value != value else { return true }
    isSyncingSectionValue = true
    sections[sourceSection].rows[sourceRow].value = value
    isSyncingSectionValue = false
    for sectionIndex in model.indices {
      guard let rowIndex = model[sectionIndex].firstIndex(where: { $0.id == id }) else { continue }
      model[sectionIndex][rowIndex].value = value
      let indexPath = IndexPath(row: rowIndex, section: sectionIndex)
      if tableView.indexPathsForVisibleRows?.contains(indexPath) == true {
        tableView.reconfigureRows(at: [indexPath])
      }
      break
    }
    return true
  }

  /// 作废行首色块位图缓存并重配可见行（外观档变化时调用；缓存键含解析后的色值）。
  private func invalidateIconCache() {
    TiebaFormRowCell.iconCache.removeAll()
    reconfigureVisibleRows()
  }

  private func reconfigureVisibleRows() {
    guard let indexPaths = tableView.indexPathsForVisibleRows, !indexPaths.isEmpty else { return }
    tableView.reconfigureRows(at: indexPaths)
  }

  /// 行内控件的着色：有 tint 用主题主色，否则跟随系统 tint（= 系统蓝，
  /// 与迁移前未染色的 SwiftUI 控件同色）。
  var controlTint: UIColor { accent ?? .tintColor }

  /// 主色是否由调用方显式下发（非「默认」主题）。决定 picker 值/图标是否染色。
  var hasExplicitTint: Bool { accent != nil }

  // MARK: - 行动作

  private func row(at indexPath: IndexPath) -> TiebaFormRow? {
    guard indexPath.section < model.count, indexPath.row < model[indexPath.section].count else {
      return nil
    }
    return model[indexPath.section][indexPath.row]
  }

  private func handleRowPress(_ row: TiebaFormRow) {
    guard !row.disabled else { return }
    switch row.kind {
    case .confirm:
      presentConfirm(for: row)
    default:
      onRowPress?(row.id)
    }
  }

  private func presentConfirm(for row: TiebaFormRow) {
    // ConfirmationDialog 在 iPhone 上就是 UIAlertController.actionSheet
    // （标题/正文/破坏性确认/取消），文案由调用方给，确认后才回调。
    guard let presenter = TiebaTopViewController.find() else { return }
    TiebaSceneHaptics.fire("sheet-present")
    let sheet = UIAlertController(
      title: row.confirmTitle ?? row.title,
      message: row.confirmMessage,
      preferredStyle: .actionSheet
    )
    let confirmStyle: UIAlertAction.Style = row.destructive ? .destructive : .default
    sheet.addAction(UIAlertAction(title: row.confirmLabel ?? "确定", style: confirmStyle, handler: { [weak self] _ in
      if row.destructive { TiebaSceneHaptics.fire("destructive") }
      self?.onConfirm?(row.id)
    }))
    sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
    if let pop = sheet.popoverPresentationController {
      pop.sourceView = self
      pop.sourceRect = CGRect(x: bounds.midX, y: bounds.midY, width: 0, height: 0)
    }
    presenter.present(sheet, animated: true)
  }

  /// UIColor → "#RRGGBB"（大写；取色器给 sRGB 分量，越界钳制兜底）。
  static func hexString(from color: UIColor) -> String {
    var r: CGFloat = 0
    var g: CGFloat = 0
    var b: CGFloat = 0
    var a: CGFloat = 0
    guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return "#000000" }
    func part(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
    return String(format: "#%02X%02X%02X", part(r), part(g), part(b))
  }
}

// MARK: - 数据源 / 代理

extension TiebaFormListView: UITableViewDataSource, UITableViewDelegate {
  public func numberOfSections(in tableView: UITableView) -> Int {
    model.count
  }

  public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    section < model.count ? model[section].count : 0
  }

  public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    guard let row = row(at: indexPath) else { return UITableViewCell() }
    if row.kind == .hero {
      let cell = tableView.dequeueReusableCell(withIdentifier: TiebaFormHeroCell.reuseID, for: indexPath)
      (cell as? TiebaFormHeroCell)?.apply(row)
      return cell
    }
    let reuseID = TiebaFormCellRegistry.reuseID(for: row.kind)
    let cell = tableView.dequeueReusableCell(withIdentifier: reuseID, for: indexPath)
    // 上下文：主色 / 是否显式染色 / 受控与事件回调（cell 不认识业务，只上报意图）。
    let context = TiebaFormCellContext(
      tint: controlTint,
      explicitTint: hasExplicitTint,
      rowDisabled: row.disabled,
      onToggle: { [weak self] value in self?.onToggle?(row.id, value) },
      onPick: { [weak self] value in self?.onPick?(row.id, value) },
      onRowPress: { [weak self] in self?.onRowPress?(row.id) },
      onMenuPick: { [weak self] menuID in self?.onPick?(row.id, menuID) },
      onTextChange: { [weak self] text in self?.onTextChange?(row.id, text) },
      onColorChange: { [weak self] hex in self?.onColorChange?(row.id, hex) },
      onSlide: { [weak self] value in self?.onSlide?(row.id, value) },
      previewFont: { [weak self] value in
        self?.slidePreviewFont?(row.id, value)
          ?? TiebaSimpleText.scaledFont(
            size: CGFloat(value), weight: .regular, scale: TiebaTypography.uiScale())
      },
      rowWidth: max(
        0,
        min(
          tableView.bounds.width > 0 ? tableView.bounds.width : bounds.width,
          TiebaLayout.maxContentWidth
        ) - 32
      )
    )
    // 一次协议转换代替原来的 10 分支 switch：注册表保证 dequeue 出来的就是映射表里的类，
    // 而映射表里的类全部实现协议（见文件下方一致性扩展）。
    // 滑杆行：拖动起止回报给列表层（决定 reloadData 能不能现在做）。
    // 每次出队都重设：cell 是复用的，上一次的闭包可能指向别的行。
    (cell as? TiebaFormSliderCell)?.onTrackingChanged = { [weak self] tracking in
      self?.sliderTrackingChanged(tracking)
    }
    if let configuring = cell as? TiebaFormCellConfiguring {
      configuring.apply(row, context: context)
    } else {
      // 走到这里 = 新增行类型时漏了协议一致性（改动前这里是静默 break：cell 拿到却不配置，
      // 用户看到一行空白且没有任何线索）。DEBUG 下直接暴露，Release 下保持不崩。
      assertionFailure("cell \(type(of: cell)) 未实现 TiebaFormCellConfiguring")
    }
    return cell
  }

  public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    tableView.endEditing(true)
    guard let row = row(at: indexPath), !row.disabled else { return }
    switch row.kind {
    case .toggle:
      // SwiftUI 的 Toggle 行点行内任意处都可切换（不是只能点开关）；
      // ListItem + trailing Switch 的行不是（switchRowTap = false）。
      guard row.switchRowTap else { return }
      guard let cell = tableView.cellForRow(at: indexPath) as? TiebaFormRowCell else { return }
      // 触觉由 toggleChanged 统一发 "toggle"（避免叠加一次 press）。
      cell.flipToggle()
    case .link, .button, .confirm, .menu, .prominentButton:
      TiebaSceneHaptics.fire("press")
      handleRowPress(row)
    case .option:
      // Picker(.inline) 的一档：点行即选中（id 即 group，见头注释）。
      TiebaSceneHaptics.fire("press")
      onPick?(row.id, row.value ?? "")
    default:
      break
    }
  }

  /// 分组尾部的空白让位高度（profile 页底栏让位：FieldGroup.SectionFooter 里的
  /// 定高 View）。仅在**没有** footer 文案时生效；有文案时走系统 footer 排版。
  public func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
    guard section < sections.count else { return UITableView.automaticDimension }
    if sections[section].footer?.isEmpty == false { return UITableView.automaticDimension }
    if let spacer = sections[section].footerSpacer {
      return CGFloat(spacer)
    }
    return UITableView.automaticDimension
  }

  public func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    guard section < sections.count, let title = sections[section].title, !title.isEmpty else {
      return nil
    }
    let view = headerFooter(tableView: tableView)
    var config = UIListContentConfiguration.groupedHeader()
    config.text = title
    // 分组标题也属界面级（用户口径：界面字号管设置页与列表标题）。
    // 系统 groupedHeader 的默认字体只跟 Dynamic Type，不跟应用内界面字号。
    config.textProperties.font = TiebaSimpleText.uiFont(style: .footnote)
    view.contentConfiguration = config
    return view
  }

  public func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
    guard section < sections.count, let footer = sections[section].footer, !footer.isEmpty else {
      // 无 footer 文案但声明了 footerSpacer：给一个空 view，高度由
      // heightForFooterInSection 给（否则 UITableView 可能把这段空白吃掉）。
      if section < sections.count, sections[section].footerSpacer != nil {
        let view = headerFooter(tableView: tableView)
        view.contentConfiguration = nil
        return view
      }
      return nil
    }
    let view = headerFooter(tableView: tableView)
    var config = UIListContentConfiguration.groupedFooter()
    config.text = footer
    // 同上：脚注说明文字跟界面字号（系统默认只跟 Dynamic Type）。
    config.textProperties.font = TiebaSimpleText.uiFont(style: .footnote)
    view.contentConfiguration = config
    return view
  }

  /// 表头/脚复用 id（注册后 dequeue 才会真正复用，而不是每次新建）。
  private static let headerFooterReuseID = "TiebaFormHeaderFooter"

  /// 表头/脚视图（系统 grouped 配置的字体与左右边距；固定复用 id，省掉每次新建）。
  private func headerFooter(tableView: UITableView) -> UITableViewHeaderFooterView {
    tableView.dequeueReusableHeaderFooterView(withIdentifier: Self.headerFooterReuseID)
      ?? UITableViewHeaderFooterView(reuseIdentifier: Self.headerFooterReuseID)
  }
}

// MARK: - 行 cell

/// cell 的配置上下文：cell 只认这几个输入，业务（跳转/落库/触觉）全在调用方。
/// 事件闭包按"用户意图"上报，闭包内部已经把行 id 绑好（cell 不认识 id）。
struct TiebaFormCellContext {
  /// 主题主色（nil 主题时是系统 tint）
  let tint: UIColor
  /// 主色是否由调用方显式下发（「默认」主题下开关保持系统绿、Picker 值保持次级灰）
  let explicitTint: Bool
  /// 整行禁用（灰化）
  let rowDisabled: Bool
  let onToggle: (Bool) -> Void
  let onPick: (String) -> Void
  /// 行本体被按下（link/button/confirm/color/menu/prominentButton；
  /// avatar 行 = 尾部按钮按下）
  let onRowPress: () -> Void
  /// menu 行选中了某一项（参数 = menuItems[].id）
  let onMenuPick: (String) -> Void
  /// textField 每次编辑（参数 = 当前文本）
  let onTextChange: (String) -> Void
  /// color 行选了颜色（参数 = #RRGGBB 大写）
  let onColorChange: (String) -> Void
  /// slider 行被拖动（参数 = 当前值）。**每次变化都上报**：调用方负责节流落库，
  /// 而 cell 自己的实时示例不等落库（见 TiebaFormSliderCell）。
  let onSlide: (Double) -> Void
  /// slider 行的实时示例字体：入参 = 当前值，出参 = 示例字体。
  /// 由页面决定是正文级还是界面级（表单层不认识字号体系）。
  let previewFont: (Double) -> UIFont
  /// 行的最终宽度（insetGrouped 卡片宽 = 表宽 - 两侧 16pt 内缩）。
  /// dequeue 刚拿到 cell 时 bounds 还是占位的 320，行内需要按最终宽度做
  /// 换行/留白决策（picker 的值区）时以此为准。
  var rowWidth: CGFloat = 0
}

/// 表单行 cell 的统一契约。存在的理由是**消除第四份分发事实**：
/// cellForRowAt 原先用 10 分支 switch 逐个做条件转换再调同一个 apply（default 静默 break），
/// 与注册表里的 kind→类、类→复用 id 两张 switch 表互为副本——新增一种行类型要同步改 6 处，
/// 漏一处就是"cell 拿到却不配置"的静默空白。
/// 现在 cellForRowAt 只做一次协议转换；复用 id 由**类自己**给出。
/// @MainActor：UIKit 类的静态成员是主 actor 隔离的，协议跟着隔离。
@MainActor
protocol TiebaFormCellConfiguring: AnyObject {
  static var reuseID: String { get }
  func apply(_ row: TiebaFormRow, context: TiebaFormCellContext)
}

/// 行种类 → cell 类。**唯一**一张映射表：注册（allReuseIDs）、按复用 id 取类
/// （cellClass(for:)）、按种类取复用 id（reuseID(for:)）全部由它派生。
/// 加一种行类型只需要动三处：Kind 加 case、这张表加一行、新 cell 实现协议。
@MainActor
enum TiebaFormCellRegistry {
  /// 未显式映射的种类走通用行 cell（与改动前 default 分支的目标一致）。
  static let fallbackCellType: TiebaFormCellConfiguring.Type = TiebaFormRowCell.self

  static let mapping: [TiebaFormRow.Kind: TiebaFormCellConfiguring.Type] = [
    .textField: TiebaFormInputCell.self,
    .segmented: TiebaFormSegmentedCell.self,
    .avatar: TiebaFormAvatarCell.self,
    .prominentButton: TiebaFormActionCell.self,
    .progress: TiebaFormProgressCell.self,
    .status: TiebaFormStatusCell.self,
    .spinner: TiebaFormSpinnerCell.self,
    .datePicker: TiebaFormDateCell.self,
    .empty: TiebaFormEmptyCell.self,
    .slider: TiebaFormSliderCell.self,
  ]

  static func cellType(for kind: TiebaFormRow.Kind) -> TiebaFormCellConfiguring.Type {
    mapping[kind] ?? fallbackCellType
  }

  /// 行种类 → 复用 id（由 cell 类派生，不再手抄）。
  static func reuseID(for kind: TiebaFormRow.Kind) -> String {
    cellType(for: kind).reuseID
  }

  /// 注册用清单：映射表里的全部 + 兜底（兜底那类也要注册，否则 dequeue 会拿到未注册 id）。
  static var allReuseIDs: [String] {
    var ids = mapping.values.map { $0.reuseID }
    ids.append(fallbackCellType.reuseID)
    // 去重后排序：注册顺序无意义，排序只为输出稳定（便于对拍）。
    return Array(Set(ids)).sorted()
  }

  static func cellClass(for reuseID: String) -> TiebaFormCellConfiguring.Type {
    mapping.values.first { $0.reuseID == reuseID } ?? fallbackCellType
  }
}

// 十种 cell 的协议一致性（apply 签名本来就一致，这里只是把"事实"声明出来）。
extension TiebaFormRowCell: TiebaFormCellConfiguring {}
extension TiebaFormInputCell: TiebaFormCellConfiguring {}
extension TiebaFormSegmentedCell: TiebaFormCellConfiguring {}
extension TiebaFormAvatarCell: TiebaFormCellConfiguring {}
extension TiebaFormActionCell: TiebaFormCellConfiguring {}
extension TiebaFormProgressCell: TiebaFormCellConfiguring {}
extension TiebaFormStatusCell: TiebaFormCellConfiguring {}
extension TiebaFormSpinnerCell: TiebaFormCellConfiguring {}
extension TiebaFormDateCell: TiebaFormCellConfiguring {}
extension TiebaFormEmptyCell: TiebaFormCellConfiguring {}

/// 系统表单行的共用底座：卡片底色 + 内容视图透明 + 行高下限 44
/// （Dynamic Type 放大时内容更高、自然被撑开——行高仍由内容/系统给）。
class TiebaFormBaseCell: UITableViewCell {
  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .secondarySystemGroupedBackground
    contentView.backgroundColor = .clear
    let minHeight = contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
    minHeight.priority = .required
    minHeight.isActive = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// 系统表单行内容的左右内边距 —— 取自系统内容配置自己的度量，不猜数字
  /// （Form 行的内容起点与系统设置页一致）。
  static var rowMargins: NSDirectionalEdgeInsets {
    UIListContentConfiguration.cell().directionalLayoutMargins
  }
}


/// 单行 cell。内容交给系统的 **UIListContentConfiguration**（行高、内边距、字体、
/// 值对齐、分隔线规则全部由 UIKit 给——与系统设置页/表单同源），本类只做三件事：
///   1. 把行模型翻译成配置（.cell / .subtitleCell / .valueCell 三选一）；
///   2. 附件：UISwitch、UICellAccessory.popUpMenu（选择器）、UIColorWell（取色）——
///      都是系统控件；
///   3. 序列：系统菜单（选择器）与受控开关的回弹。
/// 行图标（RowIcon 形态）是唯一的合成图形：UIListContentConfiguration 的 image
/// 槽不支持"底色 + 符号"的富图标，而旧实现的 RowIcon 就是色块+白符号的合成视图，
/// 所以用系统绘图 API（UIGraphicsImageRenderer + UIImage(systemName:)）合成一张
/// 30x30 的图交给 image 槽，按 (symbol, 色) 缓存。不引入任何图片资源。
