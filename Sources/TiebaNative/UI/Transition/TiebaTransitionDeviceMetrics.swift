// 移植自上游 submodules/Display/Source/DeviceMetrics.swift（上游 418 行）
//
// 为什么在本目录：ContainerViewLayout 的入参里有 deviceMetrics（屏幕尺寸 / 安全区 / 键盘高度 / 是否分屏）。
//
// 【judo 收尾（2026-12）瘦身】上游整套机型表（30 个 case + 机型尺寸 / 屏幕圆角 / 安全区 /
//   键盘高度 / 预测输入高度 / 刘海判定）在本仓的**唯一**消费者是
//   Sources/TiebaNative/UI/TiebaNuke.swift:297
//       private static let isLowTierDevice = !TiebaDeviceMetrics.performance.isGraphicallyCapable
//   （图片解码分级：低端机降级）。全仓 grep（Sources + Tests）证明其余成员
//   （allCases / init / screenSize / statusBarHeight / safeInsets / keyboardHeight /
//   standardInputHeight / predictiveInputHeight / hasTopNotch / type / TiebaDeviceType）
//   0 运行时引用 → 整表删除，只保留 performance 链。删前证据见 superwork5/s6-progress.md。
//
// 判据三问（保留本条的唯一理由）：
//   ① 性能：一次 sysctl（hw.ncpu）+ 纯计算，**不读 UIScreen.main**（iOS 26 已弃用且 @MainActor），
//      后台测量线程也能问；
//   ② 简洁：一个 nonisolated 的整档判断，调用方不用自己拼 sysctl。
//   （上游 ③「系统给不出某机型的标准键盘高度 / 屏幕圆角」随机型表删除，已记录于此供上游对照。）
//
// 改动（逐条编号，均相对上游）：
//   1. 公开类型 DeviceMetrics → TiebaDeviceMetrics（公开类型统一 Tieba 前缀）。
//   2. Swift 6：Performance / TiebaDeviceMetrics 补 Sendable ——
//      public static let performance = Performance() 是全局状态，Swift 6 要求它的类型 Sendable。
//   3. sysctlbyname 显式 import Darwin。
//   4. judo 收尾：删除 30 项机型表及全部布局常量 API（全仓零引用，见上）；TiebaDeviceType 随表删除。

import Foundation

#if canImport(Darwin)
import Darwin
#endif

/// 设备档次事实。只回答 TiebaNuke 解码分级需要的「是否图形性能足够」。
public enum TiebaDeviceMetrics: Sendable {
    public struct Performance: Sendable {
        public let isGraphicallyCapable: Bool

        init() {
            var length: Int = 4
            var cpuCount: UInt32 = 0
            sysctlbyname("hw.ncpu", &cpuCount, &length, nil, 0)

            self.isGraphicallyCapable = cpuCount >= 4
        }
    }

    public static let performance = Performance()
}
