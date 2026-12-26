// TiebaGIFPlayer —— 用系统框架（ImageIO + CADisplayLink）实现的 GIF 播放器，用来**取代 Gifu**。
//
// 📚 这份代码的 UIKit 学习价值（见 docs/uikit-migration/24-Gifu替换.md）：
//   1. 「谁来合成帧」这件事可以完全交给系统：ImageIO 的 CGImageSourceCreateImageAtIndex 返回的是
//      **已按 disposal 合成好的整帧**，所以播放器不需要懂 GIF 的帧处置语义（那是 GIF 规范里最容易写错的部分）。
//      自己实现合成 = 几百行 + 一堆边界（disposal 0/1/2/3、透明索引色、局部调色板）。
//   2. 「播放」= 一个累加器 + 一个共享 CADisplayLink：不要用「按总时长算第几帧」的写法（变长帧会漂移）。
//   3. 「内存」= 按需解码 + 有界 NSCache + recycle() 真释放：滚动列表里最大的坑不是解码慢，是帧缓冲攒着不放。
//
// 改动/取舍（相对 Gifu）：
//   · 只留本仓真正用到的能力，不做 GIFAnimatable 那套「视图协议 + delegate + display(layer:)」间接层：
//     本仓的用法只有两种 —— 列表行（可能永远只显示首帧）和查看器（当前页播放）。直接给 view 赋值更直白。
//   · **帧时延与缩放几何逐行对齐 Gifu**（帧时延规则、constrained/filling 的取整方式），
//     这样替换后同一张 GIF 的播放节奏与帧尺寸不变（有模拟器逐帧比对，见文档）。
//   · display link 复用本仓唯一的 TiebaSharedDisplayLinkDriver（Core/TiebaDisplayLinkAnimator.swift）：
//     一个 feed 里有几十个 GIF，各自 new 一个 CADisplayLink 就是几十个 vsync 回调；
//     共享驱动器还会统一处理前后台切换。
//
// Swift 6：播放器整类 @MainActor（UIView 与 CADisplayLink 都是主线程物）；**解析与逐帧解码
// 全部在 TiebaGIFDecoder（actor）里做**，主线程只剩"把解好的 UIImage 贴到 imageView 上"。
// 没有任何 @preconcurrency / nonisolated(unsafe) / @unchecked Sendable（CGImageSource 不是
// Sendable，所以它被关在 actor 里，靠隔离而不是靠人工断言保证线程安全）。
//
// 为什么解码必须离开主线程（实测数字见 docs/uikit-migration/42-*）：
//   · 本仓真实帖子（p/11060036651，25 张动图 / 51MB）里 83 帧 2.83MB 的 GIF：
//     解析帧表 24~30ms、单帧解码+重采样 3.9ms（列表格）/ 14ms（查看器格）；
//   · 原来的写法把这两笔都放在主线程上：一屏 25 张同屏稳态 = 每秒 1.08s 的主线程解码
//     （>100% 占用），起播那一下还要一次性阻塞 ~857ms —— 表现就是"一堆 GIF 卡住/播不动"。
//
// 2026-12-04 二次拆分（S3 千行拆分，1009 行 → 主文件 + 6 分片，逐字搬运，行为不变）：
//   · TiebaGIFPlayer+Decode.swift     TiebaGIFSource / TiebaGIFMetadata / TiebaGIFDecodeGate / TiebaGIFDecoder
//                                    （解析、帧表、后台闸门、逐帧解码；独立顶层类型，非 extension）
//   · TiebaGIFPlayer+Share.swift      TiebaGIFFrameShare（同图多实例帧共享池；独立顶层类型）
//   · TiebaGIFPlayer+Pause.swift      TiebaGIFPauseReason / TiebaGIFPauseGate（进程级暂停原因；独立顶层类型）
//   · TiebaGIFPlayer+Playback.swift   play / startLink / applyPauseState / stop / tick / presentFrame / 离屏清空
//   · TiebaGIFPlayer+Cache.swift      purgeFrameCache 之外：recycle / shareKey / releaseShare / requestFrame
//   · TiebaGIFPlayer+Host.swift       TiebaGIFImageView + UIView.tiebaIsVisibleInWindow（视图宿主）
// 主文件保留：TiebaGIFPlayer 全部存储属性（extension 不能声明存储属性）、存活登记、init、内存告警入口、
// purgeFrameCache、deinit。唯一改动：被分片方法跨文件访问的存储属性/方法 private→internal（仅放宽必需）。
import Foundation
import UIKit
import ImageIO
import CoreGraphics
// MARK: - 播放器

@MainActor
final class TiebaGIFPlayer {
    /// 帧缓存。用 NSCache 而不是字典：内存压力下系统会自己丢对象（我们不用手写 LRU），
    /// 且它是线程安全的（后台解好的帧仍由主 actor 存进来，缓存本身不参与隔离假设）。
    /// countLimit 就是"缓冲窗" —— 见 play(...) 的参数说明。
    ///
    /// 08-08：给了 `identity` 时用共享池（同图多实例共用一份位图与在途标记），
    /// 没给就是这里这份私有缓存。对播放逻辑两者完全等价 —— `frames` 这个计算属性
    /// 让所有读写点不用关心到底用的是哪一份。
    let privateFrames = NSCache<NSNumber, UIImage>()
    var sharedFrames: TiebaGIFFrameShare.Frames?
    var shareKey: String?

    var frames: NSCache<NSNumber, UIImage> {
        return self.sharedFrames?.cache ?? self.privateFrames
    }

    /// 后台解码器（解析 + 逐帧解码都在它那里）。
    var decoder: TiebaGIFDecoder?
    var link: (any TiebaSharedDisplayLinkDriverLink)?
    weak var imageView: UIImageView?

    var targetSize: CGSize = .zero
    var contentMode: UIView.ContentMode = .scaleAspectFit
    var shouldResizeFrames = false

    /// 后台解析回来的帧表。三者同源：一起就位、一起清空（tick 用 delays.count 判就位）。
    var framesTotal = 0
    var delays: [Double] = []
    var loopCount = 0

    var frameIndex = 0
    /// 时间累加器：跨 display link 帧累加，凑够当前帧的时延才翻页（理由见 tick(duration:)）。
    var accumulatedTime: Double = 0
    var completedLoops = 0

    // MARK: 低电量降帧（08-07）

    /// 这份 GIF 的帧间隔是否「值得跳帧」。平均间隔 < 0.03s（> 33fps）的 GIF 本身帧率就高，
    /// 跳一半会明显卡顿，所以不跳 —— 知识库里也标注了这一点（30fps 对 0.02s 短帧偏慢）。
    /// 帧表解析回来时结算一次，之后每拍只读这个布尔。
    var lowPowerFrameSkipEligible = false
    /// 跳帧的奇偶计数。只决定「这一拍要不要上屏」，**不参与**累加器 —— 时间线不变。
    var lowPowerTickParity = 0
    /// 连续解码失败次数（08-17 熔断）。任何一次成功解码即清零。
    var failedFrameDecodes = 0
    /// 连续失败到这个数就判定"这张图解不出来"，停表并释放帧缓存。
    static let failedDecodeFuse = 3
    /// 有限次数已经播完（tick 里因 loopCount 达标停表）。停表后**任何 resume 都不能把它重新拉起**，
    /// 否则"播完停住"的 GIF 会因为一次查看器开关又从头动起来。
    var didFinishPlayback = false

    /// 在途解码的帧号（私有缓存路径；同一帧不排两次队）。
    var inFlightFrames: Set<Int> = []
    /// 本实例发起的在途解码任务（帧号 → 任务 + 共享池在途 token）。
    /// recycle / 离屏清空 / 换图时统一取消，避免过期的排队任务继续占用解码闸门。
    struct DecodeTaskEntry {
        let task: Task<Void, Never>
        let token: UUID
    }
    var decodeTasks: [Int: DecodeTaskEntry] = [:]
    /// 帧缓存代次：recycle() / 离屏清空 / 内存告警清空都 +1，在途解码回来对不上就丢弃。
    var frameGeneration = 0
    /// 离屏清空只做一次（回到屏幕上再置回 false）。
    var didPurgeWhileOffscreen = false

    /// GIF 字节魔数（"GIF8"，与 TiebaNuke.sniffGIFMagic 同一口径）。
    static let gifMagic: [UInt8] = [0x47, 0x49, 0x46, 0x38]

    var isPlaying: Bool {
        guard let link else { return false }
        return !link.isPaused
    }

    var frameCount: Int {
        return self.framesTotal
    }

    // MARK: 存活登记（内存告警统一清帧缓存）

    struct WeakBox {
        weak var player: TiebaGIFPlayer?
    }

    /// 存活播放器（弱引用登记）。为什么要这份登记：帧缓存是每个播放器自己的 NSCache，
    /// 而内存告警处理（TiebaAppBootstrap.installMemoryWarningObserver）原来只清 Nuke 与
    /// 文字画布 —— 一屏十几张动图时，帧位图（查看器单帧 603KB × 8 帧窗）正是那一刻最大
    /// 的一块可回收内存。登记与注销同寿命于视图（一图一个播放器），无高频写入。
    static var livePlayers: [WeakBox] = []

    /// 清掉已释放播放器的弱盒：livePlayers 只在 init/pause 结算/内存告警时遍历，
    /// 老代码只在 init 清，长会话里反复进出帖子页会积一堆 nil 盒。
    static func pruneDeadLivePlayers() {
        livePlayers.removeAll { $0.player == nil }
    }

    init() {
        Self.pruneDeadLivePlayers()
        Self.livePlayers.append(WeakBox(player: self))
    }

    /// 内存告警：所有存活播放器释放帧缓存（不动帧表与 CGImageSource）。
    ///
    /// 不整份 recycle()：在屏在播的播放器清完帧缓存后，下一拍会按需在**后台**重解
    /// （观感是"跳了一帧"，不是"停了"）。**离屏**的播放器（视图已不在宿主窗口里）
    /// 则整份 recycle：一帖 25 张动图的压缩字节合计 51MB（实测），比帧位图更值钱；
    /// 它们回到屏幕时会走正常加载路径重建（reuse → apply → 探测结果命中会话缓存 →
    /// Nuke 缓存命中 → play）。
    static func purgeFrameCachesForMemoryWarning() {
        // 08-08：共享池先整份清掉。它可能被多个实例引用，只清单个播放器的私有缓存
        // 根本碰不到那批位图（在屏实例的 `frames` 指向的是共享池）。
        TiebaGIFFrameShare.shared.purgeAllCaches()
        pruneDeadLivePlayers()
        for box in livePlayers {
            guard let player = box.player else { continue }
            if player.imageView?.window == nil {
                player.recycle()
            } else {
                player.purgeFrameCache()
            }
        }
    }

    /// 释放帧缓存（不动 CGImageSource / 帧表 / display link）：离屏与内存告警共用。
    ///
    /// 共享池（08-08）下**只清自己的在途标记**，不清位图：同一张图可能还有别的实例
    /// 正在屏上播（列表里划走一行，不该让另一行的同一张图跳帧重解）。位图的内存由
    /// 共享池自己的引用计数与内存告警负责。私有缓存照旧整份清掉。
    func purgeFrameCache() {
        // 先取消本实例发出的在途解码任务；共享池里其它实例的任务与位图保持不动，
        // 本实例的在途 token 由 cancelDecodeTasks() 按 token 精确归还。
        cancelDecodeTasks()
        if sharedFrames == nil {
            self.privateFrames.removeAllObjects()
        }
        self.cachedFrameCountStorage = 0
        self.frameGeneration &+= 1
    }

    /// 我们自己数的"已放入缓存的帧数"（自检/测试用：recycle() 之后必须是 0）。
    /// 为什么不用 NSCache.count：NSCache 没有这个 API（它会在内存压力下自行逐出对象，
    /// 因此"当前到底有几帧"对调用方本来就是不可知的）。这里要的是一个**可断言的上界**：
    /// 放过几帧就加几，recycle() 归零 —— 用来证明"真释放"而不是"以为释放了"。
    var cachedFrameCountStorage = 0
    isolated deinit {
        // [移植] Swift 6：link 是 MainActor 隔离的非 Sendable 句柄，nonisolated deinit 读不到，
        // 用 isolated deinit（SE-0371，本仓工具链支持）让 deinit 跑在主 actor 上。
        self.link?.invalidate()
        Self.removeOffscreenStateOnDeinit(for: self)
        self.cancelDecodeTasks()
        // 08-08：播放器没了但没走 recycle()（视图被直接丢弃）时，共享池的引用计数也必须还回去，
        // 否则那份帧位图永远留在池里。
        self.releaseShare()
    }
}
