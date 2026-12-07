// TiebaGlassContainerView —— 多块自建玻璃的宿主容器：只有放进同一个 UIGlassContainerEffect
// 的 contentView，它们之间才有 iOS 26 的"液态融合"（靠近时互相牵引、边缘融合）。
//
// 移植自上游 submodules/GlassBackgroundComponent/Sources/GlassBackgroundComponent.swift
//   :841-974（GlassBackgroundContainerView）。上游把**几乎每一处玻璃**都套在这个容器里
//   （grep GlassBackgroundContainerView = 112 处，例如 GlassControlPanel.swift:124-129 把一排
//   玻璃控件组塞进 contentView、HeaderPanelContainerComponent.swift:104-114 把顶栏玻璃塞进去）。
//
// 逐条对应：
//   · ① 容器 = UIVisualEffectView(effect: UIGlassContainerEffect())，effect.spacing 默认 7.0
//     （上游 :857-861 同默认）。SDK 头 UIGlassEffect.h 原文："The spacing specifies the distance
//     between elements at which they begin to merge." ⇒ **spacing 是观感参数**：玻璃间实际距离
//     大于 spacing 时，稳态观感与"不套容器"完全一致（本仓玻璃件之间多为 8pt ⇒ 默认 7 不改变现状）；
//     只有它们靠近到 spacing 以内（动画中、布局挤压时）才开始融合。要强制融合就调大它 —— 那是一次
//     视觉决策，改一个数字即可。
//   · ② 子玻璃**只允许**加进 `contentView`，加错位置直接断言（上游 :888-894）。
//   · ③ hitTest 三段结构（上游 :896-946）：三重早退 → 逆序遍历 contentView.subviews 逐个 hitTest
//     （只接受 isUserInteractionEnabled 的结果）→ 兜底命中 contentView 自己则返回 nil。
//     语义：容器只负责"托住"内容，**它的空白区是穿透的**。这是自绘玻璃/遮罩容器最常见的 bug
//     来源（"面板关掉之后那块区域点不动了"/"工具条玻璃把下面的列表滑动吃掉了"）。
//   · ④ 明暗由 overrideUserInterfaceStyle 驱动（上游 :950），不写自建 isDark 分支。
//
// 本仓差异（三条，都是铁律所致，不是简化）：
//   1. 上游额外挂了 EffectSettingsContainerView（swizzle 私有 UISDFBackdropView 的
//      backdropLayer:didChangeLuma: 压玻璃亮度）——**不移植**：报告 37 A8 已把"碰系统件外观就付私有债"
//      升级为团队规则，替代品是 UIGlassEffect.tintColor + overrideUserInterfaceStyle（本仓已在用）。
//   2. 上游的 useCustomGlassImpl / legacyView 分支是"iOS 26 以下自绘玻璃"那条路；本仓部署底线
//      iOS 26 ⇒ 只留系统玻璃一条路（判据③：不留第二实现）。
//   3. 上游用 ContainedViewLayoutTransition 摆 frame；本仓这里是普通 UIView，直接设 frame/约束。
//
// 并发：UIView 子类天然 @MainActor。

import UIKit

final class TiebaGlassContainerView: UIView {
    /// 玻璃容器本体。它自己**没有**材质 —— 只提供玻璃分组上下文，所以没有子玻璃时它是全透明的。
    private let effectView: UIVisualEffectView

    /// 子玻璃与内容都加到这里（上游 :849-855 的同一约定）。
    var contentView: UIView {
        return self.effectView.contentView
    }

    init(spacing: CGFloat = 7.0) {
        // 降级：UIGlassContainerEffect（玻璃分组上下文）是 iOS 26 起。17/18 上没有
        // 分组概念，而本容器按设计本来就**自身无材质**（见类型注释：只提供分组上下文），
        // 故用 effect = nil 的 UIVisualEffectView 顶上——contentView 承载子视图、
        // hitTest 穿透、明暗 override 三条语义逐条不变。
        let effect: UIVisualEffect?
        if #available(iOS 26.0, *) {
            let glass = UIGlassContainerEffect()
            glass.spacing = spacing
            effect = glass
        } else {
            effect = nil
        }
        self.effectView = UIVisualEffectView(effect: effect)
        super.init(frame: .zero)
        self.backgroundColor = .clear
        self.addSubview(self.effectView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("TiebaGlassContainerView 只支持代码创建")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.effectView.frame = self.bounds
    }

    /// ② 只允许 contentView 承载子视图（effectView 自身由本类管理）。
    override func didAddSubview(_ subview: UIView) {
        super.didAddSubview(subview)
        assert(subview === self.effectView, "玻璃容器的内容要加进 contentView，不能直接 addSubview")
    }

    /// ④ 明暗只走系统 trait（上游 :950），不引入自建 isDark 分支。
    func update(isDark: Bool) {
        let style: UIUserInterfaceStyle = isDark ? .dark : .light
        if self.effectView.overrideUserInterfaceStyle != style {
            self.effectView.overrideUserInterfaceStyle = style
        }
    }

    /// ③ 只让内容子视图参与命中，自己绝不吃点击（上游 :896-946）。
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if self.alpha.isZero {
            return nil
        }
        if self.isHidden {
            return nil
        }
        if !self.isUserInteractionEnabled {
            return nil
        }
        for view in self.contentView.subviews.reversed() {
            if let result = view.hitTest(self.convert(point, to: view), with: event), result.isUserInteractionEnabled {
                return result
            }
        }
        guard let result = self.contentView.hitTest(point, with: event) else {
            return nil
        }
        // 命中的是 contentView 自己 = 落在内容之间的空白：穿透。
        if result === self.contentView {
            return nil
        }
        return result
    }
}

// MARK: - 玻璃装配

/// 全仓**唯一**的玻璃装配入口（iOS 26 系统语义材质 UIGlassEffect）。
/// 收敛前 7 处各写一遍「effect + tint + UIVisualEffectView」的装配，材质规则散在各页；
/// 现在统一从这里出，观感规则（.regular + 可选 tint）只此一份。
extension TiebaGlassContainerView {
  /// 装配一块系统玻璃。
  /// - Parameters:
  ///   - tint: 染色（`.regular` 材质上的淡染）。
  ///   - clear: true = `.clear` 材质（白底玻璃/浮层按钮），false = `.regular`。
  ///   - interactive: **只有"可点击的玻璃面"才传 true**（分段控件背景、药丸按钮的玻璃面、
  ///     导航浮层等）：iOS 26 会给它挂系统级的触摸光学响应（与手指位置相关）。
  ///     列表行、纯背景背板、遮罩、toast 一律保持 false —— 它们本身不接收触摸，
  ///     开 interactive 只会平白多一层系统手势/渲染开销。iOS 17–25 无此 API，
  ///     形变仍由 `TiebaGlassTouchEffect` 负责（系统玻璃不存在，不冲突）。
  static func makeEffect(
    tint: UIColor? = nil,
    clear: Bool = false,
    interactive: Bool = false
  ) -> UIVisualEffectView {
    // 降级：UIGlassEffect 是 iOS 26 起。17/18 上用经典超薄材质模糊顶上（最接近的
    // 旧观感，同 TiebaUpdateDialogViewController/TiebaSignService 的 17 配方）；
    // 旧系统的 effect 没有 tintColor 入口，tint 改落在 contentView 底色上——
    // 调用点拿到的仍是"带色的一层材质"，子视图挂载点（contentView）也不变。
    // 降低透明度开启时不再走玻璃：系统会替我们降级，但叠了 tint 的玻璃降级后
    // 仍可能半透（文字对比度不够）。直接给一层实心底色才是 W3C/Apple HIG 的正确回退。
    if UIAccessibility.isReduceTransparencyEnabled {
      let view = UIVisualEffectView(effect: nil)
      view.contentView.backgroundColor = tint ?? .secondarySystemBackground
      return view
    }
    if #available(iOS 26.0, *) {
      // 原生液态玻璃：材质(.regular/.clear) + tintColor 染色就够了。
      // 旧实现另叠 0.5pt 白描边 + 乳白 tint 两层「手绘高光」——和系统玻璃自带的
      // 边缘折射/内阴影三重叠加，观感变成「磨砂塑料卡片」，正是报告里被点名的
      // "双层叠加"。现在只保留系统这一层；阴影由调用方按需 applySoftShadow 给一层。
      let effect = UIGlassEffect(style: clear ? .clear : .regular)
      if let tint { effect.tintColor = tint }
      // 系统交互反馈：只有可点击的玻璃面才打开（见 interactive 参数文档）。
      // 打开后系统会随触摸做与手指位置相关的光学响应，不再需要
      // TiebaGlassTouchEffect 那套 20pt 橡胶拉伸模拟（iOS 26+ 已整体下线）。
      effect.isInteractive = interactive
      return UIVisualEffectView(effect: effect)
    }
    let view = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
    if let tint { view.contentView.backgroundColor = tint }
    return view
  }
}

// MARK: - 白底玻璃（iOS 26/27 按钮观感）

/// iOS 26/27 的控件观感：**白底玻璃 + 适当阴影**。旧版的 `UIColor.secondarySystemFill`
/// 实心胶囊在新系统里显得"平、脏"，苹果自家按钮（相册工具条、地图悬浮件）都是浅色玻璃
/// 叠在内容之上，靠阴影和边缘高光分层。这里把这条观感收敛成两个工具函数，
/// 全仓需要"浮起来的按钮/胶囊/背板"都走这里，不要再各写一遍 material + shadow。
extension TiebaGlassContainerView {
  /// 白底玻璃面（圆角 + 连续曲率 + 裁剪）。放进带阴影的宿主视图里使用。
  ///
  /// 不再自带「乳白 tint」：`UIColor.white.withAlphaComponent(0.72)` 这种硬编码白会把
  /// UIGlassEffect 自身的折射/反射洗掉（玻璃叠白漆 = 磨砂塑料板）。系统 `.regular`
  /// 材质本身就有浅色底，需要染色时由调用方显式传 tint。
  static func makeLightGlassSurface(
    cornerRadius: CGFloat,
    tint: UIColor? = nil
  ) -> UIVisualEffectView {
    let view = makeEffect(tint: tint, clear: true)
    view.isUserInteractionEnabled = false
    view.layer.cornerRadius = cornerRadius
    view.layer.cornerCurve = .continuous
    view.layer.masksToBounds = true
    return view
  }

  /// iOS 27 白底立体层级：以高质感不透明白底 + 0.5pt 极细高光边 + shadowPath 烘焙阴影替代高耗电实时模糊。
  enum TactileElevation {
    /// 列表卡片（柔和抬升，保持高信息密度不喧宾夺主）
    case card
    /// 顶部/底部悬浮胶囊栏（清晰层次阴影，零 120Hz Metal 背景重采样）
    case floatingBar
    /// 选中态滑块/药丸（紧致接触阴影）
    case pill
  }

  static func tactileSurfaceColor(
    for elevation: TactileElevation,
    traits: UITraitCollection
  ) -> UIColor {
    let isDark = traits.userInterfaceStyle == .dark
    let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
    switch elevation {
    case .card:
      return isDark ? UIColor(white: 0.11, alpha: 1) : .white
    case .floatingBar:
      // iOS 27 瓷白微玻璃悬浮感：浅色 92% 透光瓷白 / 深色 90% 抬升炭黑，既有玻璃通透呼吸感又避免 120Hz 实时模糊耗电。
      let alpha: CGFloat = reduceTransparency ? 1.0 : (isDark ? 0.90 : 0.92)
      return isDark
        ? UIColor(red: 0.115, green: 0.118, blue: 0.135, alpha: alpha)
        : UIColor(white: 1.0, alpha: alpha)
    case .pill:
      return isDark ? UIColor(red: 0.20, green: 0.205, blue: 0.235, alpha: 1) : .white
    }
  }

  /// 静态顶部渐隐面纱：在无实时模糊前提下让滚动内容柔和溶入悬浮分段/板块栏下方（纯单层 CAGradientLayer，零 GPU 模糊成本）。
  static func configureTopFadeGradient(
    _ layer: CAGradientLayer,
    traits: UITraitCollection
  ) {
    let base = TiebaListAppearance.pageBackground.resolvedColor(with: traits)
    layer.colors = [
      base.withAlphaComponent(0.96).cgColor,
      base.withAlphaComponent(0.82).cgColor,
      base.withAlphaComponent(0.0).cgColor,
    ]
    layer.locations = [0.0, 0.58, 1.0]
    layer.startPoint = CGPoint(x: 0.5, y: 0.0)
    layer.endPoint = CGPoint(x: 0.5, y: 1.0)
  }

  /// 一键装配 iOS 27 瓷白微玻璃+立体阴影表面（仅在 bounds 有效时烘焙 shadowPath，零离屏阴影光栅化）。
  static func applyTactileSurface(
    to view: UIView,
    cornerRadius: CGFloat,
    elevation: TactileElevation,
    traits: UITraitCollection
  ) {
    let isDark = traits.userInterfaceStyle == .dark
    let scale = max(traits.displayScale, 1)
    view.backgroundColor = tactileSurfaceColor(for: elevation, traits: traits)
    view.layer.cornerRadius = cornerRadius
    view.layer.cornerCurve = .continuous
    view.layer.borderWidth = 1 / scale
    view.layer.borderColor = (
      isDark
        ? UIColor.white.withAlphaComponent(elevation == .pill ? 0.16 : 0.12)
        : UIColor.black.withAlphaComponent(elevation == .card ? 0.05 : 0.065)
    ).cgColor

    let opacity: Float
    let radius: CGFloat
    let offsetY: CGFloat
    switch elevation {
    case .card:
      opacity = isDark ? 0.28 : 0.055
      radius = isDark ? 12 : 10
      offsetY = isDark ? 4 : 3
    case .floatingBar:
      opacity = isDark ? 0.38 : 0.11
      radius = isDark ? 20 : 16
      offsetY = isDark ? 7 : 5
    case .pill:
      opacity = isDark ? 0.24 : 0.09
      radius = isDark ? 8 : 6
      offsetY = 2
    }
    applySoftShadow(
      to: view,
      cornerRadius: cornerRadius,
      opacity: opacity,
      radius: radius,
      offsetY: offsetY
    )
  }

  /// 浮层柔和阴影：不裁剪宿主（裁剪会把阴影切掉），只在尺寸变化时更新 path。
  static func applySoftShadow(
    to view: UIView,
    cornerRadius: CGFloat,
    opacity: Float = 0.10,
    radius: CGFloat = 12,
    offsetY: CGFloat = 4
  ) {
    view.layer.masksToBounds = false
    view.layer.shadowColor = UIColor.black.cgColor
    view.layer.shadowOpacity = opacity
    view.layer.shadowRadius = radius
    view.layer.shadowOffset = CGSize(width: 0, height: offsetY)
    guard view.bounds.width > 1, view.bounds.height > 1 else {
      view.layer.shadowPath = nil
      return
    }
    view.layer.shadowPath = UIBezierPath(
      roundedRect: view.bounds,
      cornerRadius: cornerRadius
    ).cgPath
  }
}

