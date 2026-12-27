// TiebaDecorationAnimationGate —— 高速滚动时的「装饰动画闸门」（M-A）
//
// 📚 为什么需要它：列表进入惯性甩动后，每个 cell 的装饰动画（数字滚动、呼吸高光、流光、符号动效）
//   都在同一个 120Hz 帧预算里抢主线程的**提交**时间。掉帧最先出现在"滚动"这种用户最敏感的动作上，
//   而这时候装饰动画恰恰是最不值得看的东西 —— 所以：**滚动快 → 装饰让位**。
//
// 口径（沿用 TiebaKindListView 既有判据，避免全仓两套"甩动"定义）：
//   · 判定用瞬时速度：|v| ≥ 2500 pt/s 且仍在拖动/减速 → 甩动中（isFlinging = true）；
//   · 速度是 delegate 每次回调算的**瞬时**差商，再用 EMA(0.7 旧 + 0.3 新) 抹平抖动；
//   · 减速到阈值以下 / 手指停稳 → 恢复（滚得慢时装饰动画不抢帧，没有必要也一并关掉）；
//   · delegate 没接（或页面提前消失）时靠"0.3s 没再采样就自愈"兜底，不会永远卡在甩动态。
//
// 与 Reduce Motion 的分工：本闸门只管"滚动性能"，RM 归 TiebaReduceMotion。
// 两者都要判时用 shouldPlayDecorative（= isEnabled && RM.allowsDecorations），别自己拼。
//
// 接线（跨域需求，见报告）：主列表的 UIScrollViewDelegate 里调一次
//   TiebaDecorationAnimationGate.update(with: scrollView)
// 或者已有速度值的地方调 update(isDragging:isDecelerating:velocityY:)。
import UIKit

@MainActor
enum TiebaDecorationAnimationGate {
    /// 甩动判定阈值：**2500 pt/s**（与 TiebaKindListView.flingVelocityThreshold 同值）。
    /// 手感/性能权衡：调低 → 稍快一点的滚动就关装饰（更稳但"装饰消失得早"）；
    /// 调高 → 只有猛甩才关（装饰更活跃，但 120Hz 下可能和滚动抢帧）。
    static let flingVelocityThreshold: CGFloat = 2500.0

    /// 是否处于"甩动中"（高速滚动）。只读：由 update / setFlinging 驱动。
    static var isFlinging: Bool {
        refreshStaleState()
        return storedIsFlinging
    }

    /// 装饰动画是否允许播放（= 不在甩动中）。调用点最常见的判据。
    static var isEnabled: Bool { !isFlinging }

    /// 装饰性动效的**合成**判据：既要滚动不忙，也要用户没开 Reduce Motion。
    static var shouldPlayDecorative: Bool { isEnabled && TiebaReduceMotion.allowsDecorations }

    static let visibilityNotifications: [Notification.Name] = [
        UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
        UIApplication.didBecomeActiveNotification, UIAccessibility.reduceMotionStatusDidChangeNotification,
        UIAccessibility.prefersCrossFadeTransitionsStatusDidChange, .NSProcessInfoPowerStateDidChange,
        TiebaMotionWiring.decorationGateDidChange,
    ]

    // MARK: 驱动

    /// 从 scrollView 采样速度并更新闸门（推荐在主列表的 scrollViewDidScroll 里调）。
    ///
    /// 为什么自己采样而不读 panGestureRecognizer.velocity：减速阶段（手指已离开）没有 pan 速度，
    /// 而"甩出去之后的减速段"恰恰是最吃帧的一段。差商 + EMA 在拖动/减速两段都成立。
    static func update(with scrollView: UIScrollView) {
        let now = CACurrentMediaTime()
        let offsetY = scrollView.contentOffset.y
        let identifier = ObjectIdentifier(scrollView)
        if lastScrollViewIdentifier != identifier {
            lastScrollViewIdentifier = identifier
            lastSampleTime = 0
            smoothedVelocityY = 0
        }
        if lastSampleTime > 0 {
            let deltaTime = now - lastSampleTime
            // dt 太小 → 除出噪声；dt 太大 → 中间隔了一次布局/断帧，旧速度不可信，直接跳过这段。
            if deltaTime > 0.0005 && deltaTime < 0.2 {
                let instantVelocity = (offsetY - lastSampleOffsetY) / CGFloat(deltaTime)
                smoothedVelocityY += (instantVelocity - smoothedVelocityY) * 0.3
            }
        }
        lastSampleTime = now
        lastSampleOffsetY = offsetY

        let isMoving = scrollView.isDragging || scrollView.isDecelerating || scrollView.isTracking
        if isMoving {
            setFlingingLocked(abs(smoothedVelocityY) >= flingVelocityThreshold)
        } else {
            smoothedVelocityY = 0
            setFlingingLocked(false)
        }
    }

    /// 上游已经有速度值时的口子（例如 TiebaKindListView 的 smoothedScrollVelocityY）。
    static func update(isDragging: Bool, isDecelerating: Bool, velocityY: CGFloat) {
        guard isDragging || isDecelerating else {
            setFlingingLocked(false)
            return
        }
        setFlingingLocked(abs(velocityY) >= flingVelocityThreshold)
    }

    /// 手动置位（给已有 isFlinging 逻辑的列表复用，避免两处各维护一套）。
    static func setFlinging(_ flinging: Bool) {
        setFlingingLocked(flinging)
    }

    /// 页面消失 / 换列表时复位（防止闸门停在"关"的状态把别的页面装饰也关了）。
    static func reset() {
        storedIsFlinging = false
        smoothedVelocityY = 0
        lastSampleTime = 0
        lastSampleOffsetY = 0
        lastScrollViewIdentifier = nil
    }

    // MARK: 内部状态

    private static var storedIsFlinging = false
    /// 最近一次"判定为甩动"的时间：delegate 断流 0.3s 后自动恢复。
    private static var lastFlingSampleTime: CFTimeInterval = 0
    private static var lastSampleTime: CFTimeInterval = 0
    private static var lastSampleOffsetY: CGFloat = 0
    private static var smoothedVelocityY: CGFloat = 0
    private static var lastScrollViewIdentifier: ObjectIdentifier?

    private static func setFlingingLocked(_ flinging: Bool) {
        storedIsFlinging = flinging
        if flinging {
            lastFlingSampleTime = CACurrentMediaTime()
        }
    }

    /// 兜底：判定为甩动后 0.3s 没有再确认 → 认为滚动已经停了（delegate 断流/页面被盖住）。
    private static func refreshStaleState() {
        guard storedIsFlinging else { return }
        if CACurrentMediaTime() - lastFlingSampleTime > 0.3 {
            storedIsFlinging = false
            smoothedVelocityY = 0
        }
    }
}
