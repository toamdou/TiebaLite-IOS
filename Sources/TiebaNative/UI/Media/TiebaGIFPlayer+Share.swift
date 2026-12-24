// TiebaGIFPlayer 同图多实例的帧共享池（S3 千行拆分：从 TiebaGIFPlayer.swift 逐字搬出，纯搬运）。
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
///   命中缓存（代价是"最多晚一帧"，换来的是不重复烧 CPU）。
/// - 条目上限 6：共享池是"顺带省下来的内存"，不是缓存层。超过就丢最久未用的那份，
///   被丢的播放器下次取帧会重新解码，行为与改动前一致。
@MainActor
final class TiebaGIFFrameShare {
    static let shared = TiebaGIFFrameShare()

    /// 一份共享帧池。引用计数归零即从表里摘除（位图随之释放）。
    final class Frames {
        let cache = NSCache<NSNumber, UIImage>()
        /// 在途解码的帧号（跨实例去重）。
        var inFlight: Set<Int> = []
        /// 使用者数量（每个播放器 +1）。
        var refCount = 0

        fileprivate init(countLimit: Int) {
            self.cache.countLimit = max(1, countLimit)
        }
    }

    /// 最近使用顺序（尾部最新）。条目很少（≤ 6），数组足够，不必上 LRU 链表。
    private var order: [String] = []
    private var entries: [String: Frames] = [:]
    private let maxEntries = 6

    private init() {}

    /// 取一份共享帧池（没有就建）。调用方必须与 `release(_:)` 成对。
    func acquire(key: String, countLimit: Int) -> Frames {
        if let existing = entries[key] {
            existing.refCount += 1
            // 缓冲窗取两者较大值：同一张图在查看器（窗 8）与列表（窗 4）里都出现时，
            // 按小的那个设会让查看器频繁重解。
            existing.cache.countLimit = max(existing.cache.countLimit, countLimit)
            touch(key)
            return existing
        }
        let made = Frames(countLimit: countLimit)
        made.refCount = 1
        entries[key] = made
        order.append(key)
        trimIfNeeded()
        return made
    }

    /// 归还一份。计数归零才真正丢弃（位图一起释放）。
    /// 必须比对条目对象身份：条目可能被 LRU 淘汰后同 key 又被新播放器重建，
    /// 只按 key 归还会扣掉新条目的引用计数（甚至把别人在用的条目删掉）。
    func release(key: String, frames: Frames) {
        guard let entry = entries[key], entry === frames else { return }
        entry.refCount -= 1
        guard entry.refCount <= 0 else { return }
        entries.removeValue(forKey: key)
        order.removeAll { $0 == key }
    }

    /// 内存告警：清掉所有共享位图，但**保留条目与引用计数** ——
    /// 在屏的播放器下一拍会重新解码（观感是"跳一帧"），条目没了反而会丢在途标记。
    func purgeAllCaches() {
        for entry in entries.values {
            entry.cache.removeAllObjects()
            entry.inFlight.removeAll()
        }
    }

    private func touch(_ key: String) {
        order.removeAll { $0 == key }
        order.append(key)
    }

    private func trimIfNeeded() {
        while order.count > maxEntries, let oldest = order.first {
            order.removeFirst()
            entries.removeValue(forKey: oldest)
        }
    }
}
