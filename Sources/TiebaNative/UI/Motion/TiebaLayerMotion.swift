// TiebaLayerMotion —— 显式 CALayer 动画的两个小工具（internal，M-A）
//
// 📚 为什么需要：闭包式 UIView.animate 管不了"手写的 CALayer 动画"（数字滚轮、状态胶囊的
//   子 layer、形变动画），而这些地方恰恰最需要 120Hz 帧率对齐与统一的弹簧参数。
//   把两件事收在一处，组件里就只剩 from / to：
//     · spring(...)      —— 用 TiebaMotionSpec.SpringParameters 跑一颗真弹簧（duration = settlingDuration）；
//     · crossfade(...)   —— 0.15s 纯淡入淡出（Reduce Motion 的降级口径，也可以当普通淡入淡出用）。
//
// 铁律：只动合成层属性（transform / opacity / sublayerTransform），不做 draw、不改约束、不碰 mask。
// 模型值（model value）由调用方**先**提交成终值，动画只是"投影"：动画结束自动移除后不会闪回旧值。
import UIKit

@MainActor
enum TiebaLayerMotion {
    /// 弹簧显式动画。
    ///
    /// - Parameters:
    ///   - layer: 目标 layer（通常是 label.layer / view.layer）。
    ///   - keyPath: "transform" / "opacity" / "sublayerTransform" 等可动画属性。
    ///   - from: 起始值（建议传当前 presentation 值，动画被打断时从"眼睛看到的"接着走）。
    ///   - to: 终值（同时调用方应把模型值设成它）。
    ///   - parameters: 弹簧参数，唯一来源 TiebaMotionSpec（springParameters(for:) / liquidPress*）。
    ///   - key: 动画 key（同一个 key 会替换上一次动画，天然避免叠加）。
    ///   - frameRateHost: 用来读屏幕帧率的视图（上屏的视图才有真实刷新率；传 nil 则不写 CAFrameRateRange）。
    static func spring(
        _ layer: CALayer,
        keyPath: String,
        from: Any,
        to: Any,
        parameters: TiebaMotionSpec.SpringParameters,
        key: String,
        frameRateHost: UIView?
    ) {
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.mass = parameters.mass
        animation.stiffness = parameters.stiffness
        animation.damping = parameters.damping
        animation.initialVelocity = parameters.initialVelocity
        // duration 必须是这颗弹簧自己的 settlingDuration，否则曲线会被归一化（见 TiebaMotionSpec.Spring 注释）。
        animation.duration = parameters.settlingDuration
        animation.fillMode = .both
        animation.isRemovedOnCompletion = true
        animation.delegate = nil
        if let frameRateHost {
            // 120Hz 屏写满帧范围；60/90Hz 屏由 TiebaAnimationFrameRate 内部判定后不写（省电且不抖动）。
            _ = TiebaAnimationFrameRate.align(animation, to: frameRateHost)
        }
        layer.add(animation, forKey: key)
    }

    /// 0.15s 纯淡入淡出（默认动 opacity）。
    ///
    /// - Parameters:
    ///   - from / to: 起始与终值；调用方应同时把模型值设成 `to`（否则动画移除后会闪回）。
    ///   - duration: 默认 Reduce Motion 的降级时长 0.15s；普通交叉淡入也推荐用同一档。
    ///   - delegate: 需要"动画结束后提交状态"时传（例如数字滚轮换标签）。
    static func crossfade(
        _ layer: CALayer,
        keyPath: String = "opacity",
        from: Any,
        to: Any,
        duration: TimeInterval = TiebaReduceMotion.fadeDuration,
        key: String,
        delegate: CAAnimationDelegate? = nil
    ) {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animation.fillMode = .both
        animation.isRemovedOnCompletion = true
        animation.delegate = delegate
        layer.add(animation, forKey: key)
    }
}
