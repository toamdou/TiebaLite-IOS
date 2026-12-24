import UIKit

/// 主题与状态栏配置：跟随应用内主题，而非系统外观。
/// Sendable：字段全是值类型（UIColor 在 iOS 26 SDK 里本身就是 Sendable），
/// 所以这里不需要 @unchecked Sendable —— 真 Sendable 就够跨隔离域传主题。
///
/// ── 为什么"当前主题"挂在这里，而不是 TiebaNavigator 上 ──
///   主题是**下层**普遍要读的数据：UI 控件、设置表单、骨架屏、行模型构造期取色都读它。
///   原来的读法是 `TiebaChromeTheme.current`（82 处），于是每个读者都反向依赖
///   App 层的导航器——UI 模块因此不可能独立成库。依赖倒置的做法是把**值**降到 Core：
///   主题类型与"当前主题"快照都住在这里，导航器只保留一个**写**入点（applyTheme）。
///
/// ── 并发 ──
///   读者既在主 actor（VC 装视图），也在后台测量队列（骨架屏/行模型的底色）⇒ 用
///   TiebaMutex 快照而不是 actor 隔离：读是加锁取值，跨隔离域直接可读。
public struct TiebaChromeTheme: Sendable {
  /// 底栏选中态 / 强调色（与旧实现主色同值）
  public var tint: UIColor
  /// 导航栏返回箭头与按钮色（旧实现的标题栏着色：默认 text 色，可被"工具栏
  /// 使用主色调"改成 primary）
  public var navTint: UIColor
  public var background: UIColor
  public var dark: Bool
  /// 显式自定义页面底色（仅在主题色板为某一深浅档指定了非默认背景时非 nil）。
  /// 默认主题留 nil：列表页继续用系统语义底（扁平=systemBackground / 卡片=systemGroupedBackground），
  /// 自定义底（暗夜蓝 / 暗夜灰等）则让列表与窗口/导航壳同色，避免半截系统灰。
  public var lightPageBackgroundOverride: UIColor?
  public var darkPageBackgroundOverride: UIColor?

  /// 深色 tint 上放白字、浅色 tint 上放深色字（固定近黑，不能直接用 `.label`：
  /// `.label` 在深色 trait 下是白色，放到浅色 tint（如 #64A5FF）上同样没对比度）。
  private static let darkOnTint = UIColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1)

  public init(
    tint: UIColor,
    navTint: UIColor,
    background: UIColor,
    dark: Bool,
    lightPageBackgroundOverride: UIColor? = nil,
    darkPageBackgroundOverride: UIColor? = nil
  ) {
    self.tint = tint
    self.navTint = navTint
    self.background = background
    self.dark = dark
    self.lightPageBackgroundOverride = lightPageBackgroundOverride
    self.darkPageBackgroundOverride = darkPageBackgroundOverride
  }

  public static let `default` = TiebaChromeTheme(
    tint: UIColor(red: 0x0A / 255, green: 0x6C / 255, blue: 1, alpha: 1),
    navTint: .label,
    background: .systemBackground,
    dark: false
  )

  /// 进程内唯一的"当前主题"。**写入点只有 TiebaNavigator.applyTheme(_:)** ——
  /// 单一数据源：改前是导航器持有一份 + 82 个读者绕道去问它。
  private static let box = TiebaMutex<TiebaChromeTheme>(.default)

  public static var current: TiebaChromeTheme {
    get { box.withLock { $0 } }
    set { box.withLock { $0 = newValue } }
  }

  // MARK: - 对比度安全的前景色

  /// 是否对任一深浅档指定了自定义页面底色。
  public var hasCustomBackground: Bool {
    lightPageBackgroundOverride != nil || darkPageBackgroundOverride != nil
  }

  /// 与 `onTint` 配套：tint 作为填充色时，其上的文字/图标应使用的对比色。
  /// 由 tint 的相对亮度决定：深色 tint → 白字，浅色 tint → 近黑字。
  public var onTint: UIColor { Self.onTint(for: tint) }

  /// 列表/页面底色（按当前 trait 解析）：自定义主题底优先，否则系统语义底。
  public var pageBackground: UIColor {
    guard lightPageBackgroundOverride != nil || darkPageBackgroundOverride != nil else {
      return .systemBackground
    }
    let light = lightPageBackgroundOverride ?? UIColor.systemBackground
    let dark = darkPageBackgroundOverride ?? UIColor.systemBackground
    return UIColor { $0.userInterfaceStyle == .dark ? dark : light }
  }

  /// 分组列表页底色（按当前 trait 解析）：自定义主题底优先，否则 systemGroupedBackground。
  public var groupedBackground: UIColor {
    guard lightPageBackgroundOverride != nil || darkPageBackgroundOverride != nil else {
      return .systemGroupedBackground
    }
    let light = lightPageBackgroundOverride ?? UIColor.systemGroupedBackground
    let dark = darkPageBackgroundOverride ?? UIColor.systemGroupedBackground
    return UIColor { $0.userInterfaceStyle == .dark ? dark : light }
  }

  /// 给定 tint 的对比安全前景。阈值按"白 vs 近黑谁对比度更高"求：
  /// 近黑 `#121214` 亮度≈0.0061，与白对比度相等点 L≈0.193。
  /// 例：#0066D6（L≈0.144）→ 白字 5.42:1；#64A5FF（L≈0.368）→ 近黑 7.46:1；
  /// #FFB3B7（L≈0.569）→ 近黑 11.0:1。
  ///
  /// 返回**动态色**并按随后渲染的 trait（而非调用瞬间的 `UITraitCollection.current`）
  /// 解析：tint 是动态色时（默认主题亮/暗两端不同），在手动深色窗口或视图 trait
  /// 尚未成为 current 的构造期取值，静态结果会在深色界面沿用亮色分支（白字压浅蓝）。
  public static func onTint(for tint: UIColor) -> UIColor {
    UIColor { traits in
      onTint(forResolved: tint, traits: traits)
    }
  }

  private static func onTint(forResolved tint: UIColor, traits: UITraitCollection) -> UIColor {
    let luminance = relativeLuminance(of: tint, in: traits)
    let whiteContrast = 1.05 / (luminance + 0.05)
    let darkContrast = (luminance + 0.05) / (relativeLuminance(of: darkOnTint, in: traits) + 0.05)
    return whiteContrast >= darkContrast ? .white : darkOnTint
  }

  /// 把 tint 当作文字/链接色用在指定底色上时的对比安全版本：
  /// 原生 tint 已 ≥ 4.5:1 则原样返回；否则向黑（浅底）或白（深底）混色直到达标。
  /// 返回按当前 trait 解析后的静态色（避免跨 trait 时换色后失效）。
  public func tintForeground(on background: UIColor = .systemBackground) -> UIColor {
    Self.accessibleForeground(from: tint, on: background)
  }

  /// `tintForeground(on:)` 的同义别名（按审计建议命名）。
  public func accessibleTint(on background: UIColor = .systemBackground) -> UIColor {
    Self.accessibleForeground(from: tint, on: background)
  }

  // MARK: - 对比度计算（WCAG 2.x）

  /// sRGB 相对亮度（按当前 trait 解析动态色）。
  public static func relativeLuminance(of color: UIColor) -> CGFloat {
    relativeLuminance(of: color, in: .current)
  }

  /// sRGB 相对亮度（按指定 trait 解析动态色，供动态色 provider 内部使用）。
  private static func relativeLuminance(of color: UIColor, in traits: UITraitCollection) -> CGFloat {
    let resolved = color.resolvedColor(with: traits)
    var r: CGFloat = 0
    var g: CGFloat = 0
    var b: CGFloat = 0
    var a: CGFloat = 0
    if !resolved.getRed(&r, green: &g, blue: &b, alpha: &a) {
      var white: CGFloat = 0
      if resolved.getWhite(&white, alpha: &a) {
        r = white
        g = white
        b = white
      }
    }
    func linear(_ channel: CGFloat) -> CGFloat {
      let c = min(max(channel, 0), 1)
      return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
  }

  /// 两色对比度（1…21）。动态色按当前 trait 解析。
  public static func contrastRatio(_ first: UIColor, _ second: UIColor) -> CGFloat {
    let l1 = relativeLuminance(of: first)
    let l2 = relativeLuminance(of: second)
    return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
  }

  /// 将前景色调到在背景上 ≥ 4.5:1（小字 AA）。
  public static func accessibleForeground(from color: UIColor, on background: UIColor) -> UIColor {
    let bgLuminance = relativeLuminance(of: background)
    if contrastRatio(color, background) >= 4.5 { return color }
    let resolved = color.resolvedColor(with: .current)
    var r: CGFloat = 0
    var g: CGFloat = 0
    var b: CGFloat = 0
    var a: CGFloat = 1
    if !resolved.getRed(&r, green: &g, blue: &b, alpha: &a) {
      var white: CGFloat = 0
      if resolved.getWhite(&white, alpha: &a) {
        r = white
        g = white
        b = white
      }
    }
    // 浅底往黑压、深底往白提。
    let target: (r: CGFloat, g: CGFloat, b: CGFloat) = bgLuminance > 0.5 ? (0, 0, 0) : (1, 1, 1)
    let resolvedBackground = background.resolvedColor(with: .current)
    for step in 1...20 {
      let t = CGFloat(step) / 20
      let candidate = UIColor(
        red: r + (target.r - r) * t,
        green: g + (target.g - g) * t,
        blue: b + (target.b - b) * t,
        alpha: a
      )
      if contrastRatio(candidate, resolvedBackground) >= 4.5 { return candidate }
    }
    return bgLuminance > 0.5 ? .black : .white
  }
}
