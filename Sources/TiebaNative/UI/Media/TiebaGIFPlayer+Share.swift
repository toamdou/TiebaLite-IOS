// TiebaGIFPlayer 同图多实例的帧共享池（S3 千行拆分：从 TiebaGIFPlayer.swift 逐字搬出，纯搬运；
// 2026-12 增加全局内存/帧数预算与按帧 LRU 淘汰）。
// 职责：TiebaGIFFrameShare —— 同一张图（identity+目标尺寸+contentMode）多实例共用一份帧位图
//       与在途标记；位图何时真释放由共享池引用计数决定。独立顶层类型（非 extension）。

import Foundation
import UIKit

// MARK: - 同图多实例的帧共享（08-08）

/// 同一条 GIF 在多个播放器里出现时，**解码一次、位图共享**（08-08）。
///
/// 场景：同一个表情被转贴多次、查看器与底下列表行同时挂同一张动图、帖子里的图与
/// 楼层引用图相同。改动前每个播放器各有自己的 `NSCache` 与在途标记，同一帧会被
/// 解 N 次、内存里留 N 份同一位图 —— 而 GIF 帧位图正是峰值内存的大头（查看器单帧
/// 603KB）。
///
/// 设计要点：
/// - 键 = `调用方身份（URL）+ 目标像素尺寸 + contentMode`。三者任一不同就不能共享：
///   重采样后的位图尺寸/裁切方式都不一样，混用会画出错误的像素。
/// - **引用计数**：最后一个使用者 release 时才丢弃整份缓存。中途某个播放器 recycle
///   不影响别人（否则列表里划走一行，同屏另一行的同一张图会突然跳帧重解）。
/// - 在途标记也放在这里：两个播放器同时要第 3 帧时只排一次解码，另一个下一拍直接
///   命中缓存（代价是"最多晚一帧"，换来的是不重复烧 CPU）。标记值带 UUID token，
///   被取消/复用的旧任务只能清理自己那一份，不能误删新任务的在途状态。
/// - **全局预算**：只按条目数（旧版 6 条）淘汰字典项并不能释放任何内存 —— 活跃播放器
///   仍强持有被摘掉条目的 `Frames`，其 NSCache 继续无限攒位图。现在所有活跃条目都留在
///   受管表里，按「估算字节 ≤ 32MB 且 帧数 ≤ 48」做全局淘汰；淘汰只移除 NSCache 位图，
///   不动引用计数、不碰在途标记，被淘汰的播放器下一拍按需重解（与旧行为一致）。
@MainActor
final class TiebaGIFFrameShare {
    static let shared = TiebaGIFFrameShare()

    /// 27 帧×603KB ≈ 16MB；32MB 略高于旧版「6 条 × 8 帧窗 ≈ 29MB」的设计上限，
    /// 保证正常 1~3 个同屏 GIF 的 8 帧窗完整保留，同时封住大量活跃 GIF 的无限增长。
    private nonisolated static let maxTotalBytes = 32 * 1024 * 1024
    /// 与旧版 6 × 8 帧同量级的硬帧数上限（小图/纯色帧时也避免条目数失控）。
    private nonisolated static let maxTotalFrames = 48

    /// 一份共享帧池。引用计数归零即从表里摘除（位图随之释放）。
    final class Frames {
        let cache = NSCache<NSNumber, UIImage>()
        /// 在途解码的帧号 → 发起任务 token（跨实例去重；旧任务不能误删新标记）。
        var inFlight: [Int: UUID] = [:]
        /// 使用者数量（每个播放器 +1）。
        var refCount = 0
        /// 当前已写入缓存且仍记账的帧 → 估算字节数。
        fileprivate var trackedFrameCosts: [Int: Int] = [:]
        /// 帧最近一次被请求的顺序号（淘汰时按最久未用优先）。
        fileprivate var frameTouch: [Int: UInt64] = [:]
        /// 每个池的窗口大小（由 TiebaGIFFrameShare 统一按 LRU 执行，交给 NSCache
        /// 隐式淘汰会绕开记账导致 trackedFrameCosts 漂移）。
        fileprivate var windowLimit: Int

        fileprivate init(countLimit: Int) {
            self.windowLimit = max(1, countLimit)
            // 不启用 NSCache 隐式 count/cost 淘汰：预算与窗口淘汰都由全局受管表执行。
            self.cache.countLimit = 0
            self.cache.totalCostLimit = 0
        }
    }

    /// 条目最近使用顺序（尾部最新）。活跃条目数 = 同屏/在途播放器数，通常个位数。
    private var order: [String] = []
    private var entries: [String: Frames] = [:]
    private var totalTrackedBytes = 0
    private var totalTrackedFrames = 0
    private var frameTouchSeq: UInt64 = 0

    private init() {}

    /// 取一份共享帧池（没有就建）。调用方必须与 `release(_:)` 成对。
    func acquire(key: String, countLimit: Int) -> Frames {
        if let existing = entries[key] {
            existing.refCount += 1
            // 缓冲窗取两者较大值：同一张图在查看器（窗 8）与列表（窗 4）里都出现时，
            // 按小的那个设会让查看器频繁重解。
            existing.windowLimit = max(existing.windowLimit, countLimit)
            trimWindow(existing)
            touch(key)
            return existing
        }
        let made = Frames(countLimit: countLimit)
        made.refCount = 1
        entries[key] = made
        order.append(key)
        return made
    }

    /// 归还一份。计数归零才真正丢弃（位图一起释放）。
    /// 必须比对条目对象身份：条目被 LRU 淘汰后同 key 又被新播放器重建，
    /// 只按 key 归还会扣掉新条目的引用计数（甚至把别人在用的条目删掉）。
    func release(key: String, frames: Frames) {
        guard let entry = entries[key], entry === frames else { return }
        entry.refCount -= 1
        guard entry.refCount <= 0 else { return }
        entries.removeValue(forKey: key)
        order.removeAll { $0 == key }
        subtractTracked(entry)
        entry.trackedFrameCosts.removeAll(keepingCapacity: false)
        entry.frameTouch.removeAll(keepingCapacity: false)
        entry.cache.removeAllObjects()
        entry.inFlight.removeAll()
    }

    /// 请求/命中某帧时记录最近使用：既更新条目 LRU，也更新池内帧 LRU，保证预算淘汰
    /// 优先丢弃远离当前播放窗口的旧帧（离屏/过期的旧窗口先出）。纯记账，不分配图像。
    func noteRequest(key: String, frames: Frames, frameIndex: Int) {
        guard let entry = entries[key], entry === frames else { return }
        touch(key)
        frameTouchSeq &+= 1
        entry.frameTouch[frameIndex] = frameTouchSeq
    }

    /// 写入一帧位图并结算全局预算。位图写入统一从这里走，避免绕开 byte 记账。
    func store(_ image: UIImage, at index: Int, key: String, frames: Frames) {
        guard let entry = entries[key], entry === frames else { return }
        let cost = Self.estimatedCost(of: image)
        let previous = entry.trackedFrameCosts[index]
        if previous == nil {
            totalTrackedFrames += 1
        }
        totalTrackedBytes += cost - (previous ?? 0)
        entry.trackedFrameCosts[index] = cost
        frameTouchSeq &+= 1
        entry.frameTouch[index] = frameTouchSeq
        entry.cache.setObject(image, forKey: NSNumber(value: index), cost: cost)
        touch(key)

        // 池内窗口先按 LRU 淘汰最久未请求的帧，记账始终由本表精确维护。
        trimWindow(entry)
        enforceGlobalBudget(avoiding: entry, avoidingFrame: index)
    }

    private func trimWindow(_ entry: Frames) {
        while entry.trackedFrameCosts.count > entry.windowLimit,
              let victim = Self.leastRecentlyUsedFrame(in: entry, avoiding: nil)
        {
            removeTrackedFrame(victim, from: entry)
        }
    }

    /// 内存告警：清掉所有共享位图，但**保留条目与引用计数** ——
    /// 在屏的播放器下一拍会重新解码（观感是"跳一帧"），条目没了反而会丢在途标记。
    func purgeAllCaches() {
        for entry in entries.values {
            entry.cache.removeAllObjects()
            entry.inFlight.removeAll()
            entry.trackedFrameCosts.removeAll(keepingCapacity: false)
            entry.frameTouch.removeAll(keepingCapacity: false)
        }
        totalTrackedBytes = 0
        totalTrackedFrames = 0
    }

    // MARK: - 预算与淘汰

    private func enforceGlobalBudget(avoiding: Frames?, avoidingFrame: Int?) {
        while totalTrackedBytes > Self.maxTotalBytes || totalTrackedFrames > Self.maxTotalFrames {
            // 先挑最久未用的池（跳过刚写入的那个，避免刚解出的帧立刻被换出）。
            let victimKey = order.first(where: { key in
                guard let entry = entries[key], !entry.trackedFrameCosts.isEmpty else { return false }
                return entry !== avoiding
            }) ?? order.first(where: { entries[$0]?.trackedFrameCosts.isEmpty == false })
            guard let victimKey, let victim = entries[victimKey], !victim.trackedFrameCosts.isEmpty else {
                break
            }
            let preferredAvoid: Int? = victim === avoiding ? avoidingFrame : nil
            guard let frame = Self.leastRecentlyUsedFrame(in: victim, avoiding: preferredAvoid) else {
                break
            }
            removeTrackedFrame(frame, from: victim)
        }
    }

    private static func leastRecentlyUsedFrame(in entry: Frames, avoiding: Int?) -> Int? {
        let candidates = entry.trackedFrameCosts.keys.filter { $0 != avoiding }
        let pool = candidates.isEmpty ? Array(entry.trackedFrameCosts.keys) : candidates
        return pool.min { lhs, rhs in
            let left = entry.frameTouch[lhs] ?? 0
            let right = entry.frameTouch[rhs] ?? 0
            if left != right { return left < right }
            return lhs < rhs
        }
    }

    private func removeTrackedFrame(_ index: Int, from entry: Frames) {
        let removedCost = entry.trackedFrameCosts.removeValue(forKey: index) ?? 0
        totalTrackedBytes = max(0, totalTrackedBytes - removedCost)
        totalTrackedFrames = max(0, totalTrackedFrames - 1)
        entry.cache.removeObject(forKey: NSNumber(value: index))
    }

    private func subtractTracked(_ entry: Frames) {
        let bytes = entry.trackedFrameCosts.values.reduce(0, +)
        totalTrackedBytes = max(0, totalTrackedBytes - bytes)
        totalTrackedFrames = max(0, totalTrackedFrames - entry.trackedFrameCosts.count)
    }

    private static func estimatedCost(of image: UIImage) -> Int {
        if let cgImage = image.cgImage {
            return max(cgImage.bytesPerRow * max(cgImage.height, 0), 1)
        }
        let scale = Double(image.scale)
        let width = Double(image.size.width) * scale
        let height = Double(image.size.height) * scale
        let product = width * height * 4
        guard product.isFinite, product > 0 else { return 1 }
        return max(Int(min(product, Double(Int.max))), 1)
    }

    private func touch(_ key: String) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}
