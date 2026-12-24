// TiebaGIFPlayer 缓存与回收（S3 千行拆分：从 TiebaGIFPlayer.swift 逐字搬出，纯搬运）。
// 职责：真释放（recycle）、共享池键（shareKey）、归还共享池（releaseShare）、
//       单帧后台解码排队（requestFrame）。purgeFrameCache 因被主文件保留在类体里。
// 状态仍声明在主文件（extension 不能存属性）；跨文件访问的成员仅在主文件放宽为 internal。

import UIKit

extension TiebaGIFPlayer {
    /// 停止 + **真正释放全部帧缓存**。滚动复用、换图、页面销毁都必须走它。
    ///
    /// 为什么必须单独有这个 API（这是 Gifu 踩过的坑，本仓 TiebaFeedRowView 的注释里也记着）：
    /// Gifu 的 stopAnimatingGIF() 只是把 CADisplayLink 暂停，FrameStore 里的帧位图**一个都没放**。
    /// 结果是"滚动一遍 feed，沿途每个 GIF 的整窗帧缓冲都留在内存里"，几十张动图就是几百 MB。
    /// 这里把三样东西都清掉才算真释放：
    ///   ① NSCache（位图本体）② CGImageSource（还握着压缩后的原始字节）③ display link（停表，不再持有 self）。
    func recycle() {
        self.stop()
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
        let key = NSNumber(value: index)
        guard self.frames.object(forKey: key) == nil else {
            return
        }
        // 在途去重（08-08）：共享池下标记是跨实例的 —— 同一张图的两个实例同时要第 3 帧，
        // 只排一次解码；另一个下一拍从共享缓存命中（最多晚一帧，不重复烧 CPU）。
        let sharedFrames = self.sharedFrames
        if let sharedFrames {
            guard sharedFrames.inFlight.insert(index).inserted else { return }
        } else {
            guard self.inFlightFrames.insert(index).inserted else { return }
        }
        let generation = self.frameGeneration
        Task { [weak self, sharedFrames] in
            let image = await decoder.frame(at: index)
            // 在途标记必须在**所有**出口清掉，且要在代次判定之前：漏清会让那一帧
            // 永远排不进来（下一拍 insert 失败 → 再也不会请求解码 → 画面卡住）。
            if let sharedFrames {
                sharedFrames.inFlight.remove(index)
            }
            guard let self, self.frameGeneration == generation else {
                // 期间 recycle()/离屏清空/内存告警清空过 → 结果作废。
                return
            }
            self.inFlightFrames.remove(index)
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
            self.frames.setObject(image, forKey: key)
            self.cachedFrameCountStorage += 1
            // 解好的正好是该显示的那一帧（期间可能已翻页）→ 立刻上屏，不必等下一拍。
            if self.frameIndex == index, self.isOnScreen {
                self.imageView?.image = image
            }
        }
    }

}
