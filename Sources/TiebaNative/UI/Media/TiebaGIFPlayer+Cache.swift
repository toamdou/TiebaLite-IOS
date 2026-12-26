// TiebaGIFPlayer 缓存与回收（S3 千行拆分：从 TiebaGIFPlayer.swift 逐字搬出，纯搬运）。
// 职责：真释放（recycle）、共享池键（shareKey）、归还共享池（releaseShare）、
//       单帧后台解码排队（requestFrame）与在途任务取消（cancelDecodeTasks）。
//       purgeFrameCache 因被主文件保留在类体里。
// 状态仍声明在主文件（extension 不能存属性）；跨文件访问的成员仅在主文件放宽为 internal。

import UIKit

extension TiebaGIFPlayer {
    /// 停止 + **真正释放全部帧缓存**。滚动复用、换图、页面销毁都必须走它。
    ///
    /// 为什么必须单独有这个 API（这是 Gifu 踩过的坑，本仓 TiebaFeedRowView 的注释里也记着）：
    /// Gifu 的 stopAnimatingGIF() 只是把 CADisplayLink 暂停，FrameStore 里的帧位图**一个都没放**。
    /// 结果是"滚动一遍 feed，沿途每个 GIF 的整窗帧缓冲都留在内存里"，几十张动图就是几百 MB。
    /// 这里把三样东西都清掉才算真释放：
    ///   ① 在途解码任务（取消 + 归还共享池 token）
    ///   ② NSCache（位图本体）③ CGImageSource（还握着压缩后的原始字节）
    ///   ④ display link（停表，不再持有 self）。
    func recycle() {
        self.stop()
        // 先取消在途任务并从共享池摘掉自己的 token，再归还引用计数：
        // 共享池里其它正在播同一张图的实例不受影响，过期任务也不会回来写缓存。
        self.cancelDecodeTasks()
        // 08-08：先归还共享池（只减引用计数，不清位图 —— 同屏另一个实例可能还在播）。
        self.releaseShare()
        self.privateFrames.removeAllObjects()
        self.cachedFrameCountStorage = 0
        self.decoder = nil
        self.imageView = nil
        self.framesTotal = 0
        self.delays = []
        self.loopCount = 0
        self.inFlightFrames.removeAll(keepingCapacity: true)
        // 在途解码回来时对不上代次 → 直接丢弃（它占的 NSCache 键也已经不算数了）。
        self.frameGeneration &+= 1
        self.didPurgeWhileOffscreen = false
        self.frameIndex = 0
        self.accumulatedTime = 0
        self.completedLoops = 0
        self.didFinishPlayback = false
        self.lowPowerFrameSkipEligible = false
        self.lowPowerTickParity = 0
        self.failedFrameDecodes = 0
    }

    /// 取消本实例全部在途解码任务，并精确归还它们注册在共享帧池里的在途标记。
    /// 任务体随后从 `decoder.frame(at:)` 返回时会发现代次/取消状态，不再写入缓存。
    func cancelDecodeTasks() {
        guard !decodeTasks.isEmpty else {
            self.inFlightFrames.removeAll(keepingCapacity: true)
            return
        }
        let pending = self.decodeTasks
        self.decodeTasks.removeAll(keepingCapacity: true)
        for (index, entry) in pending {
            entry.task.cancel()
            if let sharedFrames, sharedFrames.inFlight[index] == entry.token {
                sharedFrames.inFlight.removeValue(forKey: index)
            }
            self.inFlightFrames.remove(index)
        }
    }

    /// 共享池键（08-08）：身份 + 目标像素尺寸 + contentMode。取整到像素：
    /// 亚像素级的尺寸抖动不该把同一张图拆成两份缓存。
    static func shareKey(
        identity: String,
        targetSize: CGSize,
        contentMode: UIView.ContentMode
    ) -> String {
        let width = Int(targetSize.width.rounded())
        let height = Int(targetSize.height.rounded())
        return "\(identity)#\(width)x\(height)#\(contentMode.rawValue)"
    }

    /// 归还共享帧池（08-08）。**不清缓存**：同屏可能还有别的实例在用同一份位图，
    /// 位图什么时候真释放由共享池的引用计数决定。
    func releaseShare() {
        guard let shareKey else { return }
        if let sharedFrames {
            TiebaGIFFrameShare.shared.release(key: shareKey, frames: sharedFrames)
        }
        self.shareKey = nil
        self.sharedFrames = nil
    }

    /// 排一次后台解码（同一帧不重复排队；已缓存的直接跳过）。
    func requestFrame(at index: Int) {
        guard let decoder, index >= 0, index < self.frameCount else {
            return
        }
        let sharedFrames = self.sharedFrames
        if let sharedFrames, let shareKey {
            // 请求过（命中或重新排队）都算一次使用：共享池按此记录条目/帧 LRU，
            // 预算淘汰时优先丢弃远离当前播放窗口的旧帧（离屏/过期窗口先出）。
            TiebaGIFFrameShare.shared.noteRequest(
                key: shareKey, frames: sharedFrames, frameIndex: index
            )
        }
        let key = NSNumber(value: index)
        guard self.frames.object(forKey: key) == nil else {
            return
        }
        // 本实例已为该帧挂起任务（防御；任务退出/取消都会清 decodeTasks）。
        guard self.decodeTasks[index] == nil else { return }
        // 在途去重（08-08）：共享池下标记是跨实例的 —— 同一张图的两个实例同时要第 3 帧，
        // 只排一次解码；另一个下一拍从共享缓存命中（最多晚一帧，不重复烧 CPU）。
        // token 确保被取消的旧任务只清理自己的标记，不误删新任务。
        let token = UUID()
        if let sharedFrames {
            guard sharedFrames.inFlight[index] == nil else { return }
            sharedFrames.inFlight[index] = token
        } else {
            guard self.inFlightFrames.insert(index).inserted else { return }
        }
        let generation = self.frameGeneration
        let task = Task { [weak self, sharedFrames] in
            let image = await decoder.frame(at: index)
            // 在途标记必须在**所有**出口清掉，且要在代次判定之前：漏清会让那一帧
            // 永远排不进来（下一拍 insert 失败 → 再也不会请求解码 → 画面卡住）。
            if let sharedFrames, sharedFrames.inFlight[index] == token {
                sharedFrames.inFlight.removeValue(forKey: index)
            }
            guard let self else { return }
            if self.frameGeneration == generation {
                // 只有仍是本次 token 对应任务时才清私有在途标记；被取消后同帧已
                // 重新排队的 token 不同，旧任务不能误删新任务的标记。
                if self.decodeTasks[index]?.token == token {
                    self.decodeTasks.removeValue(forKey: index)
                    self.inFlightFrames.remove(index)
                }
            }
            // 期间 recycle()/离屏清空/内存告警清空/任务取消 → 结果作废。
            guard self.frameGeneration == generation, !Task.isCancelled else {
                return
            }
            guard self.decoder === decoder else {
                return
            }
            guard let image else {
                // 解码失败熔断（08-17）：坏帧（截断文件、尺寸退化、解码器拒绝）如果只是
                // "return 掉"，下一拍 presentFrame 会立刻把同一帧再排一次 —— 一秒钟 60 次
                // 后台解码全部失败，CPU 白烧，画面还停在上一帧（用户看到的是"卡住的动图"）。
                // 连续失败到阈值就停表 + 释放帧缓存，把它当成静态图。
                self.failedFrameDecodes += 1
                if self.failedFrameDecodes >= Self.failedDecodeFuse {
                    self.didFinishPlayback = true
                    self.stop()
                    self.purgeFrameCache()
                }
                return
            }
            self.failedFrameDecodes = 0
            if let sharedFrames, let shareKey = self.shareKey {
                TiebaGIFFrameShare.shared.store(
                    image, at: index, key: shareKey, frames: sharedFrames
                )
            } else {
                self.privateFrames.setObject(image, forKey: key)
            }
            self.cachedFrameCountStorage += 1
            // 解好的正好是该显示的那一帧（期间可能已翻页）→ 立刻上屏，不必等下一拍。
            if self.frameIndex == index, self.isOnScreen {
                self.imageView?.image = image
            }
        }
        self.decodeTasks[index] = DecodeTaskEntry(task: task, token: token)
    }
}
