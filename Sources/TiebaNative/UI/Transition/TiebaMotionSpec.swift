// TiebaMotionSpec —— 全仓「手感参数」总表（弹簧 / 滑动 / 手势阈值）
//
// 📚 与 TiebaAnimationDuration 的分工（两份合起来才是完整的手感手册）：
//   · TiebaAnimationDuration（UI/Transition/TiebaAnimation.swift）管**时长档位**：
//     0.12 / 0.15 / 0.18 / 0.2 / 0.25 / 0.3 / 0.35 / 0.4 / 0.5；
//   · 本表管**物理量与阈值**：弹簧四参数、减速率、起手延时、转场判据 —— 这些数字动一点，手感就换一种，
//     而时长表只管"多久走完"。
//
// 每个成员写三段：**值 / 上游出处 file:line / 手感（改了会怎样）**，外加一行「调用方」。
// 本表是**唯一取值来源**：调用点不许再写裸数字（除 Vendor 注入的旋钮，见下）。
// 历史：第一版只做「命名 + 出处 + 教学」（数值逐字不变）。本轮按用户「动效参数按上游来」
// 的批示，把表里**上游更优**的条目改成了上游值，并逐个接到真实调用点。
//
// 📚 弹簧入门（读表前先看这一条）：CASpringAnimation 的四个参数里，真正决定手感的是**阻尼比**
//   ζ = damping / (2·√(stiffness·mass))，以及**固有频率** ω0 = √(stiffness/mass)（越大越快）。
//   ζ < 1 欠阻尼 → 越过终点再弹回来（"弹"）；ζ ≈ 1 临界 → 刚好不过冲；ζ > 1 过阻尼 → 稳但"重"。
//   mass 只按 √ 影响 ω0，却线性影响 ζ —— 所以"调大 mass"= 更慢 + 更不弹，是最钝的一把旋钮。
//
// 【按上游调参：哪些已落地、哪些本仓无场景】
//   已落地（每个都有生产消费者，见各成员注释末尾的「调用方」）：
//     · iOS 26 系统弹簧 1 / 555.027 / 47.118（UIKitUtils.m:70-72）—— 引擎的 .spring 曲线 + 查看器 chrome；
//     · 系统签名时长 0.3832（CAAnimationUtils.swift:120-121 等三处互证）—— .spring 请求的特判；
//     · 弹簧阻尼 88 通用回弹（CAAnimationUtils.swift:312, 338-340）—— 文本选择手柄；
//     · 弹簧阻尼 124 带初速的关闭（ResizableSheetComponent.swift:641 等）—— 查看器拖拽收尾；
//     · 交互式转场完成判据 速度 > 1000 或进度 > 0.2（NavigationContainer.swift:285）
//       与速度驱动收尾时长 clamp(0.05…0.2, |距离/速度|)（NavigationTransitionCoordinator.swift:333）
//       —— 查看器下拉关闭（Vendor/JXPhotoBrowser 的判据与收尾，值由本表注入）；
//     · 滚动方向翻转阈值 14.0（ListView.swift:1024）—— 帖子页浮条 / 吧页悬浮按钮的显隐；
//     · 左缘让位 8pt、方向锁定 2 / 4pt、拖动取消容差（ContextGesture / DirectionalPanGesture）。
//   本仓无场景（**不写成常量**，只在此记档，理由见报告 43 的「无场景清单」）：
//     · rubber-band 系数 0.4（ListViewAnimation.swift:232-235）—— 越界由系统 UIScrollView 承担；
//     · 越界回调 48.0（ListView.swift:903）—— 下拉刷新走系统 UIRefreshControl；
//     · 吸顶头连续因子 clamp(距离/头高)（ListView.swift:3996-4017）—— 页级 reload 架构下无吸顶头；
//     · 遮罩 (1−p)·0.15 / 阴影 (1−p)·0.9 / 后层 (p−1)·w·0.3（NavigationTransitionCoordinator.swift:161,175-176）
//       —— 本仓 push/pop 由系统 UINavigationController 承担（Hero 已整批删除），没有"自绘 + 进度映射"的转场宿主；
//     · sheet 展开分母 100pt（ResizableSheetComponent.swift:586-587）—— 系统 UISheetPresentationController；
//     · 弹簧阻尼 180 大面板 / 图集转场（GalleryControllerNode.swift:462）—— 图集转场在 Vendor 的
//       UIView.animate 动画体里，改 CASpringAnimation 要重写 vendor 动画体。
//   · 自研惯性：decelerationRate 0.998、初速 ×15、|v| < 0.1 停表（ListView.swift:941-967）。

import Foundation
import UIKit

enum TiebaMotionSpec {
    /// 弹簧（上游 CASpringAnimation 同一套 mass / stiffness / damping / initialVelocity 语义）。
    ///
    /// 返回值直接用引擎的 `spring(mass:stiffness:damping:initialVelocity:)` 工厂：它会把 duration 设成
    /// **这颗弹簧自己的 settlingDuration**，于是引擎按 `settlingDuration/duration` 归一化后的速度系数恰好是 1
    /// —— 也就是"和裸 CASpringAnimation 逐帧一样"。随便传一个时长会让整段弹簧变快或变慢。
    @MainActor
    enum Spring {
        // MARK: iOS 26 系统弹簧（唯一一套"系统曲线"参数）

        /// 上游 iOS 26 起 `makeSpringAnimation` / `make26SpringAnimationImpl` 的固定三参数。
        ///
        /// 上游：`submodules/UIKitRuntimeUtils/Source/UIKitRuntimeUtils/UIKitUtils.m:70-72`
        /// （iOS 26 分支；iOS 26 之前是 :59-62 的 3 / 1000 / 500）。
        ///
        /// 手感：ζ = damping / (2·√(stiffness·mass)) = **1.000 恰好临界阻尼**，ω0 = 23.56。
        /// —— 起步很快、末尾收得干净，**完全不过冲**：这就是 iOS 26 系统那条"顺滑但不弹"的曲线。
        /// 与旧档 3/1000/500（ζ = 4.564，重过阻尼）相比：旧档是"稳稳落座"，这颗是"轻快落座"，
        /// 同一段位移下前 1/3 就走掉大部分行程。
        /// 改了会怎样：把 damping 调小立刻开始过冲（面板会和背后的遮罩错开一帧，像"没贴住"）；
        /// 把 stiffness 调小则整体变慢变"绵"。
        /// 调用方：UI/Components/TiebaCAAnimationUtils.swift 的 `tiebaMake26SpringAnimation`（CA 弹簧工厂）。
        /// （原引擎 .spring 曲线解析解 tiebaTransitionSupport.springValue 已随三件套删除，2026-12）
        /// nonisolated：消费者（引擎的曲线求解器、CALayer 动画工厂）都在 nonisolated 上下文里；
        /// 三个都是不可变 Sendable 值，跨 actor 只读安全，不需要任何绕过标注。
        nonisolated static let ios26Mass: CGFloat = 1.0
        nonisolated static let ios26Stiffness: CGFloat = 555.027
        nonisolated static let ios26Damping: CGFloat = 47.118

        /// 阻尼三档（上游把"弹不弹"收成三个数，mass / stiffness 在关闭与图集场景固定 5 / 900）：
        ///   · 88 —— **通用回弹**：`CAAnimationUtils.swift:312, 338-340` 的 `animateSpring` 默认值，ζ = 0.656；
        ///   · 124 —— **带初速的关闭**：`ResizableSheetComponent.swift:641`（sheet 拖拽关闭）、
        ///     `NavigationController.swift:1715`（最小化转场），ζ = 0.924；
        ///   · 180 —— **大面板 / 图集转场**：`GalleryControllerNode.swift:462`，ζ = 1.342（回弹消失，"被吸走"）。
        /// 为什么是三个数而不是连续可调：同一种"收势"全仓一个值，用户在不同面板上感到的**阻尼手感才一致**。
        /// 调用方（裸值通道）：UI/Text/TiebaTextSelectionNode.swift 的手柄弹出（88）。
        static let bounceDamping: CGFloat = 88.0
        static let closeDamping: CGFloat = 124.0
        /// 关闭档的 mass / stiffness（上游 :88-89 固定 5 / 900，只有 damping 分档）。
        static let closeMass: CGFloat = 5.0
        static let closeStiffness: CGFloat = 900.0

        /// **系统签名时长 0.3832s** —— iOS 26 系统级转场（键盘收起 / 系统 sheet）的时长。
        ///
        /// 上游三处互证：`Display/Source/CAAnimationUtils.swift:120-121`（特判这个数就改用 iOS 26 弹簧）、
        /// `Display/Source/WindowContent.swift:1381-1388`、`UIKitRuntimeUtils/.../UIViewController+Navigation.m:254`
        /// （导航栏插件也认这个数）。
        ///
        /// 手感：凡是"要和系统动画同拍"的地方，用别的时长都会有一帧的错位感 —— 系统那条曲线已经在跑了，
        /// 我们只是搭上同一班车。0.3832 就是这班车的发车时刻。
        /// 调用方：UI/Components/TiebaCAAnimationUtils.swift:189（duration 落在这个数上 → 换 iOS 26 弹簧）。
        nonisolated static let signatureDuration: TimeInterval = 0.3832
    }

    /// 滑动 / 滚动。
    enum Scroll {
        /// 系统惯性减速率：`UIScrollView.DecelerationRate.normal` == **0.998**（每毫秒把速度乘 0.998）。
        ///
        /// 上游：`submodules/Display/Source/ListView.swift:941` 把这个数显式写出来做自研惯性
        /// （`v·15·0.998^(1000t)`，|v| < 0.1 停表，:948/:967）。这里的 0.998 就是系统默认档，不是自造值。
        ///
        /// 手感：0.998 → 松手后滑行"长而稳"；0.99（≈系统 .fast）会明显发黏、大约只滑一半距离。
        /// 本仓：行内横滑带（TiebaFeedRowView:329）用系统默认；页级列表交给 UICollectionView 的系统惯性。
        @MainActor
        static let systemDecelerationRate: UIScrollView.DecelerationRate = .normal

        /// 滚动方向翻转阈值：累积同向 ΔY **超过 14.0pt** 才认作"用户换方向了"。
        ///
        /// 上游：`submodules/Display/Source/ListView.swift:1023-1029`（`generalAccumulatedDeltaY`：
        /// 逐帧累加带符号的 ΔY，越过 ±14.0 才翻转方向判定，然后**清零**重新累）。
        ///
        /// 手感：小 → 手指抖一下就翻（栏/浮条乱闪）；大 → 迟钝。
        /// 14pt 是"人确实回了一下手"的最小位移 —— 它比单帧位移大得多，所以**天然滤掉抖动**，
        /// 这正是它必须"累加"而不是"看瞬时速度"的原因。
        /// 调用方：UI/Gestures/TiebaScrollDirectionGate.swift（帖子页浮条 / 吧页悬浮按钮的显隐）。
        static let directionFlipThreshold: CGFloat = 14.0
    }

    /// 手势阈值（长度单位 pt，时长单位 s）。
    enum Gesture {
        /// 长按起手延时：**0.12s**。
        ///
        /// 上游：`submodules/Display/Source/ContextGesture.swift:77` 的 `beginDelay`。
        ///
        /// 手感：比系统长按（0.5s）短得多 —— 因为菜单**不是到点就弹**：0.12s 之后还要再走
        /// `longPressActivation`(0.2s) 把进度推到 1，合计约 0.32s。既让"轻点"来得及取消，又不至于像系统菜单那样"要等"。
        /// 改了会怎样：调大 → 更像系统长按、更"钝"；调到 0.2 以上，连续进度的"长出来"就来不及看清。
        static let longPressBeginDelay: TimeInterval = 0.12

        /// 长按激活 / 取消的补间时长：**0.2s**。
        ///
        /// 上游：`ContextGesture.swift:143`（进度 0→1 的 `DisplayLinkAnimator(duration: 0.2)`）
        /// 与 `ContextControllerSourceNode` 抬手时"0.2s easeOut 补回恒等" —— **同值、两个角色**。
        ///
        /// 手感：进度在 0.2s 内连续推到 1，所以预览是"长出来"而不是"跳出来"；抬手也是 0.2s 缩回去。
        /// 改了会怎样：调大 → 更"绵"但菜单响应显得慢；调小 → 变成布尔跳变，失去连续进度的意义。
        static let longPressActivation: TimeInterval = 0.2

        /// 屏幕**左缘让位**宽度：落点在 x < 8.0 的长按一律失败，把这一段留给系统返回手势。
        ///
        /// 上游：`submodules/Display/Source/ContextGesture.swift:131`。
        ///
        /// 手感：小 → 左边缘长按会同时触发"返回上一页"和上下文菜单（两个动作抢一次触摸）；
        /// 大 → 左边缘一条长按不出菜单。8pt 与系统返回手势自己的起手区等宽。
        /// 调用方：原 UI/Context/TiebaContextGesture.swift:197（该文件已随 UI/Context 死代码清理删除，
        /// 本常量目前 0 调用点，保留待钩子；见 junk1 清理报告「下一批」）。
        static let leftEdgeReserved: CGFloat = 8.0

        /// **方向锁定**（手势先验证方向再上报）：主轴 2pt 起步、交叉轴 4pt 否决。
        ///
        /// 上游：`DirectionalPanGesture/DirectionalPanGestureRecognizer.swift:55-69`（横向分支）：
        ///   · 交叉轴 `|y| > 4.0 且 |y| > 2|x|` → **失败**（这是竖向滚，别抢）；
        ///   · 主轴 `|x| > 2.0 且 2|y| < |x|` → **成立**（这是横向拖，接管）。
        /// 两个条件都要求"主轴至少是交叉轴的 2 倍" —— 45° 附近上下不确定时宁可失败。
        /// 手感：这正是"横滑带不误触竖滚"的关键；只看速度比大小（改前的写法）在斜向拖时会两边抢。
        /// 调用方：UI/ListKit/Inline/TiebaAudioPillView.swift:398-406（语音条的横向拖动定位）。
        static let directionLockAxisThreshold: CGFloat = 2.0
        static let directionLockCrossThreshold: CGFloat = 4.0
    }

    /// 交互式转场的**松手判据与收尾**（手指拖到哪、松手后走不走完）。
    enum Transition {
        /// 松手速度门槛：**> 1000 pt/s** 就算"甩出去"，直接走完。
        ///
        /// 上游：`Display/Source/Navigation/NavigationContainer.swift:285`（`velocity > 1000 || progress > 0.2`）；
        /// 模态同参 `Navigation/NavigationModalContainer.swift:185`。
        ///
        /// 手感：调小 → 轻轻一推就走完（回不去了）；调大 → 得用力甩。
        /// 调用方：Vendor/JXPhotoBrowser 下拉关闭（经 UI/Media/TiebaPhotoBrowserCells.swift 注入）。
        static let dismissVelocityThreshold: CGFloat = 1000.0

        /// 进度门槛：**> 0.2** 也算走完（哪怕几乎没速度）。
        ///
        /// 上游：同上 `NavigationContainer.swift:285`。这个门槛很**激进** —— 只拖 1/5 也会走完，
        /// 代价是更容易误返回；上游的取舍是"用户一旦开始拖，多半就是想走"。
        /// 手感：调小 → 拖一点点就回不去；调大 → 要拖过半才认。
        static let dismissProgressThreshold: CGFloat = 0.2

        /// 速度驱动的收尾时长：`clamp(0.05 … 0.2, |距离 / 速度|)` + easeInOut。
        ///
        /// 上游：`Display/Source/NavigationTransitionCoordinator.swift:333`
        /// （`abs(distance/velocity)` 夹在 0.05…0.2；:328-331 无速度时才退回 `0.5 + .spring`）。
        ///
        /// 手感：**手速决定动画时长** —— 甩得越快，补完得越快；固定时长是"程序化"的手感，
        /// 这个才是"接手你的动量"。这也是全表里手感最高级的一处差距。
        /// 调用方：同 dismissVelocityThreshold。
        static let settleMinDuration: TimeInterval = 0.05
        static let settleMaxDuration: TimeInterval = 0.2
    }
}

// MARK: - M-A 微动效：四档弹簧 + Reduce Motion 统一入口（2026-12；既有成员一行未改）
//
// 📚 这一段是「微动效唯一真源」：微动效（点按反馈、数字滚动、状态胶囊、装饰性入场）只从这里取弹簧、
//   只从这里判断 Reduce Motion —— 页面里不许再出现「裸 UIView.animate 时长 + 自己判
//   UIAccessibility.isReduceMotionEnabled」的组合（每个页面写一遍必然写歪）。
//
// 四档弹簧（`springDuration/bounce` 是 SwiftUI `Spring(duration:bounce:)` 口径；
//   `1/555.027/47.118` 这类是 CASpringAnimation 物理口径，两者可互转，见 SpringParameters）：
//   · `.snappy`  —— 0.20s / bounce 0.0：点按反馈、数字跳动、小面板入场（"快到看不见时长"）；
//   · `.fluid`   —— iOS 26 系统弹簧 1 / 555.027 / 47.118（ζ=1 临界）：页面级入场、顶部状态胶囊；
//   · `.playful` —— 0.34s / bounce 0.24：收藏成功、空态插画这类"值得高兴一下"的强调；
//   · Press 档   —— liftOn 1.36 / 568 / 39.7、liftOff 2.0 / 460 / 21.8：玻璃"被捏"的形变
//     （动的是 sublayerTransform，入口 TiebaLiquidAnimation，故不放进 SpringTier）。
//
// 一行调用（Reduce Motion **自动**兜底：位移/缩放立即落定，只剩 0.15s 纯淡入淡出）：
//   TiebaMotionSpec.snappy { card.transform = .identity; card.alpha = 1 }
//   TiebaMotionSpec.fluid  { pill.transform = .identity; pill.alpha = 1 }
//   TiebaMotionSpec.playful(motion: { checkmark.transform = .identity },
//                           fade:   { checkmark.alpha = 1 })   // 精确版：RM 下 scale 不播、只淡入
// CALayer 场景（数字滚轮、手写 layer 动画）用 `springParameters(for:)` + `TiebaLayerMotion`（UI/Motion）。
extension TiebaMotionSpec {
    /// 四档弹簧里的前三档（Press 档是形变，见下方 liquidPress*）。
    enum SpringTier: Sendable {
        case snappy
        case fluid
        case playful
    }

    /// 弹簧物理参数（CASpringAnimation 语义）+ 由它派生的手感指标。
    ///
    /// 为什么还要一个 struct：`.snappy` / `.playful` 的对外口径是 (duration, bounce)，
    /// 而 CALayer 显式动画只吃 mass/stiffness/damping。同一份手感必须有**唯一**物理表示，
    /// 否则数字滚轮、状态胶囊各自抄一套数字，调档时就会漂移。
    struct SpringParameters: Sendable, Equatable {
        let mass: CGFloat
        let stiffness: CGFloat
        let damping: CGFloat
        let initialVelocity: CGFloat

        init(mass: CGFloat, stiffness: CGFloat, damping: CGFloat, initialVelocity: CGFloat = 0) {
            self.mass = mass
            self.stiffness = stiffness
            self.damping = damping
            self.initialVelocity = initialVelocity
        }

        /// 把 SwiftUI 口径的 (perceptualDuration, bounce) 反解成物理三参数：
        /// ω0 = 2π / duration；ζ = 1 - bounce；mass 归一到 1 → stiffness = ω0²，damping = 2ζω0。
        /// 手感对照：bounce 0 = 临界阻尼（完全不过冲）；0.24 = 落定前明显弹一下。
        static func from(duration: TimeInterval, bounce: CGFloat) -> SpringParameters {
            let clampedDuration = max(0.05, CGFloat(duration))
            let omega0 = 2 * CGFloat.pi / clampedDuration
            let dampingRatio = min(1, max(0, 1 - bounce))
            return SpringParameters(
                mass: 1,
                stiffness: omega0 * omega0,
                damping: 2 * dampingRatio * omega0,
                initialVelocity: 0
            )
        }

        /// 阻尼比 ζ：<1 会过冲（弹），=1 临界（刚好不过冲），>1 过阻尼（重而稳）。
        var dampingRatio: CGFloat { damping / (2 * (stiffness * mass).squareRoot()) }

        /// 固有频率 ω0（rad/s）：越大越快。
        var naturalFrequency: CGFloat { (stiffness / mass).squareRoot() }

        /// 这颗弹簧自己走完（到肉眼静止）需要的时长 —— CA 的 duration 必须用它：
        /// 随便填一个时长会让整段弹簧变快/变慢（归一化速度系数 ≠ 1，见 Spring 注释）。
        var settlingDuration: TimeInterval {
            let animation = CASpringAnimation(keyPath: "transform")
            animation.mass = mass
            animation.stiffness = stiffness
            animation.damping = damping
            animation.initialVelocity = initialVelocity
            return animation.settlingDuration
        }

        /// 同一颗弹簧的 UIKit 版参数（UIViewPropertyAnimator 用）。
        /// `@MainActor`：UISpringTimingParameters 是 UIKit 类型（主 actor 隔离）。
        @MainActor
        var timingParameters: UISpringTimingParameters {
            UISpringTimingParameters(
                mass: mass,
                stiffness: stiffness,
                damping: damping,
                initialVelocity: CGVector(dx: 0, dy: initialVelocity)
            )
        }
    }

    // MARK: 参数表（唯一取值来源）

    /// Snappy：`springDuration 0.20 / bounce 0` —— 对照 SwiftUI `.snappy`（response 0.2、dampingFraction 1）。
    /// 手感："按下去就到"；0.2 是"看得见但几乎感觉不到时长"的那一档，比微反馈档 0.12 略从容。
    /// 调用方：UI/Components/TiebaAnimatedCountLabel.swift（数字滚轮）、UI/Components/TiebaStatusPill.swift（收起）。
    static let snappyDuration: TimeInterval = 0.18
    static let snappyBounce: CGFloat = 0.0

    /// Playful：`0.32 / bounce 0.18` —— 克制微弹（ζ ≈ 0.82），保留庆祝情绪但绝不轻浮晃动。
    static let playfulDuration: TimeInterval = 0.32
    static let playfulBounce: CGFloat = 0.18

    /// Fluid：iOS 26 系统弹簧（上游 UIKitUtils.m:70-72），**直接复用既有 Spring.ios26* 常量**，不复制数字。
    /// 手感：ζ = 1.000 临界、ω0 = 23.56；起步快、收尾干净、完全不过冲 —— "系统在跑"的那条曲线。
    /// 调用方：页面级入场、顶部状态胶囊（TiebaStatusPill）。
    static let fluidSpring = SpringParameters(
        mass: Spring.ios26Mass,
        stiffness: Spring.ios26Stiffness,
        damping: Spring.ios26Damping,
        initialVelocity: 0
    )

    /// Snappy / Playful 的物理表示（CA 场景用）：与 (duration, bounce) 是同一颗弹簧的两种写法。
    static let snappySpring = SpringParameters.from(duration: snappyDuration, bounce: snappyBounce)
    static let playfulSpring = SpringParameters.from(duration: playfulDuration, bounce: playfulBounce)

    /// LiquidPress 按下（liftOn）/ 回弹（liftOff）—— 玻璃"被捏"的形变参数。
    /// 上游：UI/Gestures/TiebaGlassTouchEffect.Parameters.liftOn / liftOff（1.36/568/39.7、2.0/460/21.8）。
    /// 手感：按下 ζ ≈ 0.71（按得动、回弹轻）；回弹 ζ ≈ 0.36 且 ω0 更大 —— 松手那一下"弹回来"更明显。
    /// 注意：这一档动的是 sublayerTransform（形变），不是 view.transform —— 入口在 TiebaLiquidAnimation。
    /// iOS 27 旗舰级按压手感：按下 ζ≈0.84（干脆利落），松手 ζ≈0.79（~0.28s 干净收势，彻底消除旧版 ζ=0.36 长达 0.95s 的橡皮筋余震）。
    static let liquidPressLiftOn = SpringParameters(mass: 1.0, stiffness: 620.0, damping: 42.0)
    static let liquidPressLiftOff = SpringParameters(mass: 1.0, stiffness: 520.0, damping: 36.0)

    /// 某一档的物理表示（文档 / 测试 / CA 场景的统一入口）。
    static func springParameters(for tier: SpringTier) -> SpringParameters {
        switch tier {
        case .snappy: return snappySpring
        case .fluid: return fluidSpring
        case .playful: return playfulSpring
        }
    }

    // MARK: 统一入口（内建 Reduce Motion 兜底）

    /// `.snappy` 一行封装（混合位移与透明度的场景；RM 下整段收敛成 0.15s 淡入淡出）。
    @MainActor
    static func snappy(_ animations: @escaping () -> Void, completion: ((Bool) -> Void)? = nil) {
        animate(.snappy, animations: animations, completion: completion)
    }

    /// `.fluid` 一行封装（iOS 26 系统曲线，物理弹簧 = same as 系统动画）。
    @MainActor
    static func fluid(_ animations: @escaping () -> Void, completion: ((Bool) -> Void)? = nil) {
        animate(.fluid, animations: animations, completion: completion)
    }

    /// `.playful` 一行封装（有情绪的强调，只在"成功/惊喜"时刻用）。
    @MainActor
    static func playful(_ animations: @escaping () -> Void, completion: ((Bool) -> Void)? = nil) {
        animate(.playful, animations: animations, completion: completion)
    }

    /// 统一入口（闭包混着位移与透明度）：正常模式按档位跑弹簧；
    /// Reduce Motion 下**整段**压缩成 0.15s easeInOut —— 没有弹簧、没有过冲，也没有长距离运动。
    /// 需要"RM 下位移完全不播、只淡入"时改用 `animate(_:motion:fade:completion:)`（新组件优先用它）。
    @MainActor
    static func animate(_ tier: SpringTier, animations: @escaping () -> Void, completion: ((Bool) -> Void)? = nil) {
        guard !TiebaReduceMotion.isEnabled else {
            TiebaReduceMotion.crossfade(animations: animations, completion: completion)
            return
        }
        run(tier, animations, completion)
    }

    /// 精确版：把一次动效拆成「位移/缩放」与「透明度」两组闭包。
    /// Reduce Motion 下 motion 立即提交（零运动）、只有 fade 走 0.15s；正常模式两组同拍走弹簧。
    /// 这是"RM 下一点位移都不出现、但仍然优雅淡入"的唯一干净写法，新组件优先用它。
    @MainActor
    static func animate(
        _ tier: SpringTier,
        motion: @escaping () -> Void,
        fade: @escaping () -> Void,
        completion: ((Bool) -> Void)? = nil
    ) {
        guard !TiebaReduceMotion.isEnabled else {
            UIView.performWithoutAnimation { motion() }
            TiebaReduceMotion.crossfade(animations: fade, completion: completion)
            return
        }
        run(tier, {
            motion()
            fade()
        }, completion)
    }

    /// 真正跑弹簧（调用方已排除 Reduce Motion）。
    @MainActor
    private static func run(_ tier: SpringTier, _ animations: @escaping () -> Void, _ completion: ((Bool) -> Void)?) {
        switch tier {
        case .snappy:
            runClosureSpring(duration: snappyDuration, bounce: snappyBounce, animations, completion)
        case .playful:
            runClosureSpring(duration: playfulDuration, bounce: playfulBounce, animations, completion)
        case .fluid:
            // 物理弹簧：duration 必须等于这颗弹簧自己的 settlingDuration，否则曲线会被归一化变快/变慢。
            let animator = UIViewPropertyAnimator(
                duration: fluidSpring.settlingDuration,
                timingParameters: fluidSpring.timingParameters
            )
            animator.addAnimations(animations)
            let token = ObjectIdentifier(animator)
            runningFluidAnimators[token] = animator
            animator.addCompletion { _ in
                MainActor.assumeIsolated {
                    _ = runningFluidAnimators.removeValue(forKey: token)
                }
                completion?(true)
            }
            animator.startAnimation()
        }
    }

    /// UIKit 闭包弹簧：bounce 换算成 `usingSpringWithDamping`（bounce 0 → 1.0 临界阻尼）。
    @MainActor
    private static func runClosureSpring(
        duration: TimeInterval,
        bounce: CGFloat,
        _ animations: @escaping () -> Void,
        _ completion: ((Bool) -> Void)?
    ) {
        UIView.animate(
            withDuration: duration,
            delay: 0,
            usingSpringWithDamping: min(1, max(0.05, 1 - bounce)),
            initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction],
            animations: animations,
            completion: completion
        )
    }

    /// 正在跑的 fluid animator（UIViewPropertyAnimator 需要强引用，避免 fire-and-forget 被提前释放）。
    @MainActor
    private static var runningFluidAnimators: [ObjectIdentifier: UIViewPropertyAnimator] = [:]
}
