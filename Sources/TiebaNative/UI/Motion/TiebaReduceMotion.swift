// TiebaReduceMotion —— Reduce Motion 的统一兜底（M-A）
//
// 📚 为什么要有这个文件：iOS 设置里的「减弱动态效果」不是"某个页面的开关"，是全 App 的无障碍契约。
//   如果每个页面各自写 `if UIAccessibility.isReduceMotionEnabled { ... }`，必然三种结果：
//   有人漏写、有人写成别的时长、有人只关了部分动效。所以收成**一个**请求口径：
//
//   · 要弹簧/缩放/位移/旋转 → 调 TiebaMotionSpec.snappy / fluid / playful（内部自动兜底）；
//   · 要纯淡入淡出（本来就没有位移的浮层、提示） → 调本文件的 crossfade；
//   · 装饰性动效（.drawOn/.wiggle/粒子/流光/呼吸） → 先问 allowsDecorations，不允许就**整段不播**；
//   · 循环动画 / 自动播放的装饰 → 同上，RM 下一律不播（前庭敏感用户最怕的就是"一直在动"）。
//
// 降级口径（用户设置 → 动效）：
//   · 位移、缩放、弹簧、过冲 → 全部收敛为 0.15s 的 alpha 交叉淡入（easeInEaseOut，与 TiebaAnimationDuration.fastFade 同档）；
//   · 符号动效（SF Symbols .drawOn / .wiggle）→ 不播；
//   · 装饰动画（confetti / shimmer / 呼吸）→ 不播；
//   · 状态切换本身照常发生 —— RM 去掉的是"动"，不是"状态"。
//
// 铁律：新代码**不许**再直接读 UIAccessibility.isReduceMotionEnabled（唯一例外是调试/测试断言）。
import UIKit

@MainActor
enum TiebaReduceMotion {
    /// 当前是否开启「减弱动态效果」。
    ///
    /// 读的是 UIAccessibility（随设置实时变化，不需要缓存/监听）：每次调用开销是读一个进程内状态位，可忽略。
    /// nonisolated：动画入口（TiebaEntrance.play / TiebaSystemUI 等）与
    /// nonisolated 调用方都要走同一口径，不再直接读 UIAccessibility。UIAccessibility 状态位本身是
    /// @MainActor：所有调用方都在主线程，用 assumeIsolated 显式声明该前提
    /// （若真被后台线程误用应当 crash，而不是静默读到错值）。
    nonisolated static var isEnabled: Bool {
        MainActor.assumeIsolated {
            UIAccessibility.isReduceMotionEnabled || UIAccessibility.prefersCrossFadeTransitions
        }
    }

    /// 降级淡入淡出时长：0.15s（= TiebaAnimationDuration.fastFade 那一档）。
    /// 为什么不是 0？0 会让内容"瞬移出现"，人眼仍然会感知到闪烁；0.15s 是"看得见过渡、但没有任何运动"的甜点。
    static let fadeDuration: TimeInterval = 0.15

    /// 装饰性动效是否允许播放（RM 开启时 false）。
    /// 与 TiebaDecorationAnimationGate（滚动性能闸门）是**两件事**：那个管"滚动太快"，这个管"用户不要动"。
    nonisolated static var allowsDecorations: Bool {
        !isEnabled && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    /// 纯淡入淡出：把任意闭包（应当只改 alpha / 颜色这类无位移属性）用 0.15s easeInOut 播完。
    /// RM 关闭时同样是 0.15s —— 需要"没有位移的过渡"时本来就应该用它，而不是硬凑一个弹簧。
    static func crossfade(animations: @escaping () -> Void, completion: ((Bool) -> Void)? = nil) {
        UIView.animate(
            withDuration: fadeDuration,
            delay: 0,
            options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut],
            animations: animations,
            completion: completion
        )
    }
}
