// TiebaGIFPlayer 解析与解码层（S3 千行拆分：从 TiebaGIFPlayer.swift 逐字搬出，纯搬运）。
// 职责：GIF 字节解析（TiebaGIFSource）、帧表（TiebaGIFMetadata）、后台解码闸门
//       （TiebaGIFDecodeGate）、逐帧解码重采样（TiebaGIFDecoder）。
// 说明：本文件是四个独立顶层类型（不是 extension）——它们与播放器按成员边界分开；
//       CGImageSource 关在 actor 里，靠隔离而非人工断言保证线程安全。

import Foundation
import UIKit
import ImageIO
import CoreGraphics

// MARK: - 数据源（纯解析，可单独验证）

/// GIF 的解析结果 + 按需解码。与 UI 无关，方便在自检/测试里直接比对帧序列。
struct TiebaGIFSource {
    /// 帧时延（秒）。已按下面的规则夹取，直接可用于播放。
    let delays: [Double]
    /// GIF 的循环次数：0 表示无限循环（kCGImagePropertyGIFLoopCount 的约定）。
    let loopCount: Int
    private let source: CGImageSource

    var frameCount: Int {
        return self.delays.count
    }

    /// 一帧都没有 / 不是 GIF → nil。
    init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else {
            return nil
        }
        self.source = source

        var delays: [Double] = []
        delays.reserveCapacity(count)
        for index in 0 ..< count {
            delays.append(TiebaGIFSource.frameDelay(source: source, index: index))
        }
        self.delays = delays

        // 循环次数只在容器级属性里有（不在每帧属性里），所以要读第 0 帧的 GIF 字典顶层。
        self.loopCount = TiebaGIFSource.loopCount(source: source)
    }

    /// 解一帧（**系统已按 disposal 合成好**，见文件头第 1 条）。
    func frame(at index: Int) -> CGImage? {
        guard index >= 0, index < self.frameCount else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(self.source, index, nil)
    }

    /// 解码 + 按目标尺寸缩放（shouldResizeFrames 的语义）。
    /// 几何规则与 Gifu 的 CGSize.constrained(by:) / filling(_:) 逐行一致（见文件头取舍第 2 条）：
    /// 先按 round(aspectRatio * target.height) 试算宽度，超了就反过来按高度算 ——
    /// 这个"先宽后高/先高后宽"的顺序与直接算 min/max 缩放比在取整后可能差 1pt，
    /// 差 1pt 就会让同一张 GIF 在替换前后帧尺寸不同，所以照抄而非"优化"。
    func resizedFrame(at index: Int, targetSize: CGSize, contentMode: UIView.ContentMode) -> UIImage? {
        guard let cgImage = self.frame(at: index) else {
            return nil
        }
        let sourceSize = CGSize(width: cgImage.width, height: cgImage.height)
        let aspectRatio: CGFloat = sourceSize.height == 0 ? 1 : sourceSize.width / sourceSize.height

        let fittedSize: CGSize
        switch contentMode {
            case .scaleToFill:
                fittedSize = targetSize
            case .scaleAspectFill:
                let aspectWidth = round(aspectRatio * targetSize.height)
                let aspectHeight = round(targetSize.width / aspectRatio)
                fittedSize = aspectWidth > targetSize.width
                    ? CGSize(width: aspectWidth, height: targetSize.height)
                    : CGSize(width: targetSize.width, height: aspectHeight)
            default:
                // .scaleAspectFit / .center / .redraw … 统一按"装进目标框"处理。
                let aspectWidth = round(aspectRatio * targetSize.height)
                let aspectHeight = round(targetSize.width / aspectRatio)
                fittedSize = aspectWidth > targetSize.width
                    ? CGSize(width: targetSize.width, height: aspectHeight)
                    : CGSize(width: aspectWidth, height: targetSize.height)
        }

        if fittedSize.width < 1 || fittedSize.height < 1 {
            return UIImage(cgImage: cgImage)
        }
        // scale = 1：帧位图的像素尺寸就是我们想要的显示像素，交给 imageView 的 contentMode 去贴合。
        // 用 scale = 屏幕 scale 会让位图再放大 3 倍（内存 ×9），而 GIF 帧本来就不需要那么精细。
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: fittedSize, format: format)
        let image = renderer.image { _ in
            UIImage(cgImage: cgImage).draw(in: CGRect(origin: .zero, size: fittedSize))
        }
        return image
    }

    // MARK: 时延与循环（规则对齐 Gifu，理由写在各自注释里）

    /// 单帧时延。优先级：UnclampedDelayTime → DelayTime → 15fps 默认值；最后按浏览器规则夹取。
    private static func frameDelay(source: CGImageSource, index: Int) -> Double {
        var delay: Double?
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
           let gif = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
            // 为什么优先 Unclamped：DelayTime 被系统按"最小 100ms 的显示下限"夹过，
            // 而 GIF 里的真实节奏在 Unclamped 里；用 DelayTime 会把 33ms 的帧播成 100ms（整段变慢）。
            if let unclamped = gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double, unclamped >= 0 {
                delay = unclamped
            } else if let clamped = gif[kCGImagePropertyGIFDelayTime] as? Double, clamped >= 0 {
                delay = clamped
            }
        }
        guard let delay, delay > 0 else {
            // 没有时延信息：按 15fps 估（Gifu 的 defaultFrameRate；也是 GIF 最常见的区间中值）。
            return 1.0 / 15.0
        }
        // 浏览器规则（也是 Gifu 的 capDuration）：**小于 20ms 的时延按 100ms 播**。
        // 不这样做会怎样：一大批 GIF 的时延字段是 0 或 0.01s，播放器会以 display link 的频率
        // 全速翻帧 —— CPU 与内存带宽全烧在动画上，而且肉眼只看到一片闪烁。
        // 这条规则来自"浏览器要保住 100ms 的最小可感知帧"的历史约定，不是拍脑袋。
        return delay < 0.02 - Double.ulpOfOne ? 0.1 : delay
    }

    /// 循环次数：0 = 无限。
    private static func loopCount(source: CGImageSource) -> Int {
        if let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any],
           let gif = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any],
           let loop = gif[kCGImagePropertyGIFLoopCount] as? Int {
            return loop
        }
        // 缺省当无限循环：绝大多数 GIF 都不写这个键，而"只播一遍然后停住"在列表里观感是"坏了"。
        return 0
    }
}

// MARK: - 后台解码器

/// 帧表解析结果（全 Sendable：播放器只读，不在后台留任何引用）。
struct TiebaGIFMetadata: Sendable {
    /// 帧时延（秒），已按浏览器规则夹取（见 TiebaGIFSource.frameDelay）。
    let delays: [Double]
    /// 0 = 无限循环（GIF 约定）。
    let loopCount: Int

    var frameCount: Int {
        return self.delays.count
    }
}

/// 解码闸门：同时最多 `limit` 路后台解码（**全局单例**）。
///
/// 为什么必须有闸门（本机实测，8 核 M1 / 3 张真实 GIF 轮转成 25 个播放器、8s 实时模拟）：
///   路数 1 → 准时率 72.6%（tick 落后合计 704s）
///   路数 2 → 70.7%（539s）· 3 → 80.2%（118s）· 4 → 85.1%（21s）· 6/不限 → 85.9%（14ms，已到该模拟的
///   上界）。**解码是纯 CPU 活，并发低于必要值时会互相排队把动画拖慢。**
/// 为什么不用 TiebaFeedScrollGate.shared.limit（滚动中 1）：那条口径是给**整行位图烘制**
/// 定的（一次几十毫秒，且滚动期该给它让路）；GIF 单帧只有 ~4ms，一屏 25 张的稳态需求
/// ≈ 25 × 11fps × 4ms ≈ 1.1s CPU/s —— 压到 1 路时准时率就从 85% 掉到 73%。滚动期真正
/// 该让路的是烘制，不是 GIF 帧。
///
/// ⚠️ 闸门是**额度**不是排队上限：拿不到额度就在 FIFO 链上等，解完一帧立刻把额度交给
/// 链首 —— 不存在"排在后面的永远轮不上"（那需要额度被长期占住，而这里每帧都还）。
actor TiebaGIFDecodeGate {
    static let shared = TiebaGIFDecodeGate()

    /// 额度 = min(4, max(2, 核数 - 2))：6 核 iPhone → 4，4 核老机 → 2。
    /// 上限取 4 是因为上面那组实测在 4~6 路之间已经到顶，再多只是抢内存带宽。
    private static let limit = min(4, max(2, ProcessInfo.processInfo.activeProcessorCount - 2))

    private struct Waiter {
        let id: UInt64
        let continuation: CheckedContinuation<Bool, Never>
    }

    private var active = 0
    private var waiters: [Waiter] = []
    private var nextWaiterID: UInt64 = 0

    /// 取一个额度（满了就在链尾排队）。返回 false = 等待期间任务被取消/离屏清空，
    /// 未占用额度；调用方直接退出，不再解码。
    ///
    /// 取消的等待者会被立刻移出 FIFO 并在 `acquire` 处恢复 false —— 快滚经过的大量
    /// GIF 离屏后，其过期任务不会继续霸占队列，当前可见的帧优先拿到额度。
    func acquire() async -> Bool {
        if Task.isCancelled {
            return false
        }
        if self.active < Self.limit {
            self.active += 1
            return true
        }
        nextWaiterID &+= 1
        let id = nextWaiterID
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                // acquire 是 actor 隔离方法，continuation 注册与本函数同步段之间不会
                // 插入 actor 重入；取消回调即使先触发，其 Task 也要等这里挂起后才会入 actor。
                self.waiters.append(Waiter(id: id, continuation: continuation))
            }
        } onCancel: { [weak self] in
            guard let self else { return }
            Task { await self.cancelWaiter(id) }
        }
    }

    /// 取消仍在排队的等待者：从队列摘除并立刻以 false 唤醒（不占额度）。
    private func cancelWaiter(_ id: UInt64) {
        guard let index = self.waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = self.waiters.remove(at: index)
        waiter.continuation.resume(returning: false)
    }

    /// 还一个额度：有等待者就**直接转让**（不减 active，避免"还了又被新来者抢走"）。
    func release() {
        if self.waiters.isEmpty {
            self.active = max(0, self.active - 1)
        } else {
            self.waiters.removeFirst().continuation.resume(returning: true)
        }
    }
}

/// 后台帧解码器：**解析（帧表/时延）与逐帧解码重采样都在这里**，主 actor 只负责上屏。
///
/// 为什么是 actor，而不是把 CGImageSource 塞进一个 @unchecked Sendable 盒子：
/// 实测 `CGImageSource` 在本 SDK 里**不是 Sendable**（跨隔离域传递会被编译器拒绝），
/// 而 actor 的隔离状态任何时刻都不跨域；返回的 UIImage 是 Sendable（SDK 已声明），
/// 跨回主 actor 合法。于是本文件继续保持"零 @preconcurrency / 零 nonisolated(unsafe) /
/// 零 @unchecked Sendable"。
///
/// 为什么一个播放器一个 actor，而不是全局一个：全局 actor = 全局串行，一屏十几张动图会
/// 排成一条队（那正是"排在后面的永远轮不上"的病根）；每个播放器一个 actor，解码并发由
/// 协作线程池兜底（≤ 核数），既不 N 张图各开一条线程，也不会互相饿死。每个播放器同时
/// 最多排 3 帧、单帧实测 4~14ms（见 42-*），一屏 25 张的稳态占用远低于池子容量。
///
/// 为什么不能"每帧新建一个 CGImageSource 再解"（那样就不需要 actor 了）：GIF 的第 N 帧
/// 要么复用同一个 source（ImageIO 内部按帧序推进，热帧 0.07ms），要么从 0 解到 N
/// （实测 19~28ms）—— 帧号越大越贵，播放器每帧都付不起。
actor TiebaGIFDecoder {
    private let data: Data
    private let targetSize: CGSize
    private let contentMode: UIView.ContentMode
    /// 懒建：CGImageSource 在这一层（后台）创建，此后只在 actor 上访问。
    private var source: TiebaGIFSource?

    init(data: Data, targetSize: CGSize, contentMode: UIView.ContentMode) {
        self.data = data
        self.targetSize = targetSize
        self.contentMode = contentMode
    }

    /// 帧表解析（原先是 play() 里同步跑在主线程上的那 24~30ms）。
    func metadata() -> TiebaGIFMetadata? {
        guard let source = self.sourceInstance() else { return nil }
        return TiebaGIFMetadata(delays: source.delays, loopCount: source.loopCount)
    }

    /// 解第 index 帧：目标尺寸有效时顺带重采样（几何规则与改动前逐行一致，见 resizedFrame）。
    /// 解码段（同步、CPU 密集）用全局闸门圈起来，避免 N 张同屏时互相抢内存带宽。
    /// （`async` 是必须的：actor 内部的函数要 await 闸门就得显式声明 async。）
    func frame(at index: Int) async -> UIImage? {
        // 取消检查点 ①：排队前已取消（播放器 recycle/离屏清空/换图）→ 连解析都跳过。
        guard !Task.isCancelled else { return nil }
        guard let source = self.sourceInstance() else { return nil }
        // 取消检查点 ②：等待额度期间被取消 → 不占额度直接退出。
        let acquired = await TiebaGIFDecodeGate.shared.acquire()
        guard acquired else { return nil }
        // 取消检查点 ③：刚拿到额度时已被取消 → 立刻归还，不解码。
        guard !Task.isCancelled else {
            await TiebaGIFDecodeGate.shared.release()
            return nil
        }
        let image = self.decodeImage(at: index, from: source)
        await TiebaGIFDecodeGate.shared.release()
        return Task.isCancelled ? nil : image
    }

    /// 同步解码（actor 隔离：CGImageSource 只在这里被碰）。
    private func decodeImage(at index: Int, from source: TiebaGIFSource) -> UIImage? {
        if self.targetSize.width > 1, self.targetSize.height > 1 {
            return source.resizedFrame(at: index, targetSize: self.targetSize, contentMode: self.contentMode)
        }
        guard let cgImage = source.frame(at: index) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    private func sourceInstance() -> TiebaGIFSource? {
        if let source {
            return source
        }
        let made = TiebaGIFSource(data: self.data)
        self.source = made
        return made
    }
}
