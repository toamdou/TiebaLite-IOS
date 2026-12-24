// TiebaGIFPlayer 进程级暂停原因（S3 千行拆分：从 TiebaGIFPlayer.swift 逐字搬出，纯搬运）。
// 职责：TiebaGIFPauseReason（模态盖住 / 内存压力 / 离屏）+ TiebaGIFPauseGate
//       （主线程隔离的原因集合；集合空了才真的恢复，并通知所有存活播放器重新结算）。
// 说明：两个独立顶层类型（非 extension）；notifyPlayers 用主文件的 livePlayers 登记表。

import Foundation
import UIKit

// MARK: - 全局暂停原因（进程级）

/// 播放暂停的**原因**。不是一个 Bool：查看器打开时 pause(.modalOverlay)、同一时刻内存告警又
/// pause(.memoryPressure)，之后查看器关闭 resume(.modalOverlay) —— 若只有一个 Bool，
/// 第二个原因还生效着就被提前恢复了（GIF 在内存告警里继续解码）。
/// 所以原因成对增删，只有集合空了才真的恢复。
enum TiebaGIFPauseReason: Hashable {
    /// 模态覆盖：图片查看器 / 弹出菜单 / 输入面板。
    /// 为什么必须有这一条：查看器是 present 出来的，底下的列表**仍在 window 内且没被隐藏**，
    /// `tiebaIsVisibleInWindow` 求交为真 —— 只靠离屏判定根本发现不了"被模态盖住"。
    case modalOverlay
    /// 内存告警（播放器自己订阅，见 TiebaGIFPauseGate.installMemoryWarningObserver）。
    case memoryPressure
    /// 离屏：等价于 `TiebaGIFPlayer.isOnScreen == false`，由播放器自己在 tick 里登记/解除，
    /// **只作"为什么没在播"的说明，不参与停表判定** —— 离屏时表必须继续转，否则再也没有
    /// 回屏的检测点（见 TiebaGIFPlayer.tick ①）。
    case offscreen
    /// 「减弱动态效果」：循环动图属于持续运动，打开时停在静态首帧（系统设置变化即时生效）。
    case reduceMotion
}

/// 进程级「暂停原因」集合（主线程隔离）。
///
/// 为什么做成全局而不是每个播放器一份：查看器开/关、内存告警是**进程级**事件，
/// 调用方（查看器、列表）不该知道此刻有多少个播放器活着；而播放器自己会按 livePlayers 登记
/// 被动响应。这样"模态盖住"这件事只需要一处 pause/resume，不会出现"某个入口忘了通知"。
@MainActor
final class TiebaGIFPauseGate {
    static let shared = TiebaGIFPauseGate()

    /// 当前生效的原因（`.offscreen` 也会被登记，便于统一查询"为什么没在播"）。
    private var reasons: Set<TiebaGIFPauseReason> = []
    /// 内存告警的自动恢复（见 pauseForMemoryPressure）。
    private var memoryPressureResumeTask: Task<Void, Never>?

    private init() {
        if TiebaReduceMotion.isEnabled {
            self.reasons.insert(.reduceMotion)
        }
        self.installMemoryWarningObserver()
        self.installReduceMotionObserver()
    }

    /// 是否处于**硬暂停**（需要停表）。
    ///
    /// `.offscreen` 不算：它是播放器从 `isOnScreen` 推出来的软暂停，一旦据此停表就再也没人
    /// 发现视图回到屏幕上了（cell 复用时 apply() 会早退，不会有人重新装表）。
    var isPaused: Bool {
        return self.reasons.contains { $0 != .offscreen }
    }

    /// 增一个原因（幂等：重复 pause 不会让计数变 2，也不会重复通知）。
    func pause(_ reason: TiebaGIFPauseReason) {
        guard self.reasons.insert(reason).inserted else { return }
        self.notifyPlayers()
    }

    /// 减一个原因（幂等：没加过就什么都不做）。
    func resume(_ reason: TiebaGIFPauseReason) {
        guard self.reasons.remove(reason) != nil else { return }
        self.notifyPlayers()
    }

    func contains(_ reason: TiebaGIFPauseReason) -> Bool {
        return self.reasons.contains(reason)
    }

    private func notifyPlayers() {
        // 复用 TiebaGIFPlayer.livePlayers 这份弱登记，不另开一张观察者表
        //（两份登记必然有一份忘了注销）。
        TiebaGIFPlayer.pauseReasonsDidChange()
    }

    // MARK: 内存告警

    /// 内存告警 → 先硬暂停一拍，再自动恢复。
    ///
    /// 为什么要自动恢复：内存告警是瞬时事件，若 pause 后没人 resume，全部 GIF 会永久停住。
    /// 停 1 秒的作用是让这一波告警里**不要立刻**再排新的解码（帧缓存已被
    /// purgeFrameCachesForMemoryWarning 清空，在屏的播放器下一拍就会重解）。
    ///
    /// 为什么用 `Task { @MainActor }` 接管回调：block 是 @Sendable 的 nonisolated 闭包，
    /// 直接改隔离状态过不了检查；TiebaGIFPauseGate 是 @MainActor（因此 Sendable），
    /// 捕获 self 不需要 nonisolated(unsafe)（与 TiebaDisplayLinkAnimator 里的写法一致）。
    private func installMemoryWarningObserver() {
        let _ = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil,
            using: { [weak self] _ in
                Task { @MainActor in
                    self?.pauseForMemoryPressure()
                }
            }
        )
    }

    /// 减弱动态效果开关变化：开 → 硬暂停所有动图；关 → 重新结算恢复。
    private func installReduceMotionObserver() {
        let _ = NotificationCenter.default.addObserver(
            forName: UIAccessibility.reduceMotionStatusDidChangeNotification,
            object: nil,
            queue: nil,
            using: { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    if TiebaReduceMotion.isEnabled {
                        self.pause(.reduceMotion)
                    } else {
                        self.resume(.reduceMotion)
                    }
                }
            }
        )
    }

    private func pauseForMemoryPressure() {
        self.pause(.memoryPressure)
        self.memoryPressureResumeTask?.cancel()
        self.memoryPressureResumeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.resume(.memoryPressure)
        }
    }
}
