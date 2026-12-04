// TiebaLiquidAnimation —— 「玻璃被捏」的按压缩放（M-A）
//
// 📚 分工：UI/Gestures/TiebaGlassTouchEffect 做的是**触摸形变 + 高光跟随**（重，给玻璃卡片）；
//   本文件是它的"轻量版"：只动 `layer.transform`，任何 UIView（按钮 / 头像 / 标签 / 胶囊）都能用，
//   按下去缩一点、松手弹回来。参数唯一真源在 TiebaMotionSpec：
//     · 按下 liftOn  —— mass 1.36 / stiffness 568 / damping 39.7（ζ≈0.71：按得动、回弹轻）；
//     · 松手 liftOff —— mass 2.0 / stiffness 460 / damping 21.8（ζ≈0.36，ω0 更大：弹回来更有"手筋感"）。
//   两颗都是**真弹簧**（CASpringAnimation，duration = 自己的 settlingDuration），不是固定时长缓动。
//
// 硬约束（M-A 铁律）：只走合成层（transform），不碰约束、不逐帧 draw、不加 mask。
// 注意：本动画占用 `layer.transform`。同一个 view 上不要再叠加别的 transform 动画；
//   要叠加位移/旋转请用父容器或 UIView.transform 的另一条路径（两者不共享属性）。
import UIKit

@MainActor
public enum TiebaLiquidAnimation {
    /// 按下时缩到 0.97：3% 是"刚好能感觉到材质被压了一下"的幅度；
    /// 再大就变成按钮在"跳"，再小（0.985）在 3x 屏上几乎看不出来。
    public static let pressedScale: CGFloat = 0.97

    /// 按下 / 松手反馈。
    ///
    /// 用法（按钮的 touchDown / touchUpInside 里各一句）：
    ///   TiebaLiquidAnimation.press(button, isPressed: true)
    ///   TiebaLiquidAnimation.press(button, isPressed: false)
    ///
    /// - Parameters:
    ///   - view: 目标视图（内部只改它的 `layer.transform`）。
    ///   - isPressed: true = 按下（缩到 scale），false = 松开（回到 1.0）。
    ///   - animated: 传 false 直接落终值（截图/测试用）。
    ///   - scale: 按下时的缩放，默认 pressedScale。
    ///
    /// Reduce Motion：不做任何弹簧，直接设终值（状态照常切换，只是没有"动"的过程）。
    public static func press(
        _ view: UIView,
        isPressed: Bool,
        animated: Bool = true,
        scale: CGFloat = pressedScale
    ) {
        let animationKey = "tieba.liquid.press"
        // 先撤掉上一次动画：连点/来回滑时不会叠出两个弹簧打架的 mid 值。
        view.layer.removeAnimation(forKey: animationKey)

        let targetScale = isPressed ? max(0.5, scale) : 1.0
        let targetTransform = CATransform3DMakeScale(targetScale, targetScale, 1)

        guard animated, !TiebaReduceMotion.isEnabled, view.bounds.width > 0, view.bounds.height > 0 else {
            view.layer.transform = targetTransform
            return
        }

        // 起点用 presentation 值：上一次弹簧还没走完就再按，会从"眼睛看到的位置"接着走，不会跳一下。
        let currentTransform = view.layer.presentation()?.transform ?? view.layer.transform
        let parameters = isPressed ? TiebaMotionSpec.liquidPressLiftOn : TiebaMotionSpec.liquidPressLiftOff
        TiebaLayerMotion.spring(
            view.layer,
            keyPath: "transform",
            from: NSValue(caTransform3D: currentTransform),
            to: NSValue(caTransform3D: targetTransform),
            parameters: parameters,
            key: animationKey,
            frameRateHost: view
        )
        // 模型值先落到终值：弹簧动画只是"投影"，结束自动移除后不会闪回。
        view.layer.transform = targetTransform
    }
}
