// TiebaGIFPlayer 播放推进（S3 千行拆分：从 TiebaGIFPlayer.swift 逐字搬出，纯搬运）。
// 职责：起播/换图（play）、display link 回调（tick）、暂停原因结算、上屏（presentFrame）、
//       停止（stop）与离屏清空。全部主线程隔离；解码与重采样在 TiebaGIFDecoder（actor）。
// 状态仍声明在主文件（extension 不能存属性）；被跨文件访问的成员仅在主文件放宽为 internal。

import UIKit

/// 离屏暂停状态（extension 不能加存储属性，故按实例标识挂这张小表；只登记真正进入过离屏的播放器）。
/// 主线程隔离：所有读写都在 TiebaGIFPlayer（@MainActor）的方法里。
@MainActor
private final class TiebaGIFOffscreenState {
    weak var player: TiebaGIFPlayer?
    /// 距离下一次真做坐标求交的拍数（节流：可见期每 N 拍检查一次，不再每拍 convert）。
    var checkCountdown = 0
    /// 上一次检查的可见性；未命中检查的拍沿用（刷新率/滚动开销与旧版逐拍求交一致，但省掉坐标换算）。
    var lastVisible = false
    /// 连续离屏检查次数；达到阈值后就摘掉 display link 请求，改低频轮询。
    var offscreenChecks = 0
    var isSuspended = false

    init(player: TiebaGIFPlayer) {
        self.player = player
    }
}

extension TiebaGIFPlayer {
    /// 可见性检查节流：每 6 拍（60Hz 下约 10Hz）做一次坐标求交。
    private static let visibilityCheckStride = 6
    /// 连续 3 次检查都离屏（约 300ms）才摘表 —— 避免快速滚动一帧擦过就反复起停。
    private static let offscreenChecksBeforeSuspend = 3
    /// 摘表后的低频回屏轮询间隔（ns）。
    private static let offscreenPollIntervalNanos: UInt64 = 200_000_000

    /// 离屏状态表。键是 ObjectIdentifier；条目里带弱引用播放器，标识复用时会比对身份。
    private static var offscreenStates: [ObjectIdentifier: TiebaGIFOffscreenState] = [:]
    /// 所有离屏播放器共用一条 200ms 轮询（旧实现每个播放器各起一条自续期 Task）。
    private static var offscreenPollTask: Task<Void, Never>?
    /// 轮询代次：前后台切换 / 重新调度后旧 Task 的收尾不会清掉新 Task 的引用。
    private static var offscreenPollGeneration: UInt64 = 0
    private static var offscreenLifecycleObserversInstalled = false

    private static func offscreenState(for player: TiebaGIFPlayer) -> TiebaGIFOffscreenState {
        let key = ObjectIdentifier(player)
        if let existing = offscreenStates[key], existing.player === player {
            return existing
        }
        if offscreenStates.count >= 64 {
            offscreenStates = offscreenStates.filter { $0.value.player != nil }
        }
        if let stale = offscreenStates[key], stale.player !== player {
            stale.isSuspended = false
        }
        let state = TiebaGIFOffscreenState(player: player)
        offscreenStates[key] = state
        return state
    }

    private static func discardOffscreenState(_ state: TiebaGIFOffscreenState) {
        state.isSuspended = false
        state.offscreenChecks = 0
        state.checkCountdown = 0
        state.lastVisible = false
    }

    private static func removeOffscreenState(for player: TiebaGIFPlayer) {
        let key = ObjectIdentifier(player)
        guard let state = offscreenStates[key], state.player === player else { return }
        discardOffscreenState(state)
        offscreenStates.removeValue(forKey: key)
    }

    // MARK: 共享离屏轮询（前后台治理）

    /// 前后台切换统一停/起共享轮询：后台不再每 200ms 唤醒主 actor；
    /// 回前台立即结算一轮可见性，避免等一个轮询周期才恢复。
    private static func installOffscreenLifecycleObserversIfNeeded() {
        guard !offscreenLifecycleObserversInstalled else { return }
        offscreenLifecycleObserversInstalled = true
        let center = NotificationCenter.default
        let _ = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: nil
        ) { _ in
            Task { @MainActor in
                TiebaGIFPlayer.suspendOffscreenPolling()
            }
        }
        let _ = center.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: nil
        ) { _ in
            Task { @MainActor in
                TiebaGIFPlayer.resumeOffscreenPolling()
            }
        }
    }

    private static func hasSuspendedOffscreenPlayers() -> Bool {
        offscreenStates.values.contains { $0.isSuspended && $0.player != nil }
    }

    private static func scheduleOffscreenPollIfNeeded() {
        installOffscreenLifecycleObserversIfNeeded()
        guard offscreenPollTask == nil else { return }
        guard UIApplication.shared.applicationState != .background else { return }
        guard hasSuspendedOffscreenPlayers() else { return }
        offscreenPollGeneration &+= 1
        let generation = offscreenPollGeneration
        offscreenPollTask = Task { @MainActor in
            while !Task.isCancelled {
                Self.pollSuspendedOffscreenPlayers()
                guard Self.hasSuspendedOffscreenPlayers(),
                      UIApplication.shared.applicationState != .background else { break }
                try? await Task.sleep(nanoseconds: Self.offscreenPollIntervalNanos)
            }
            guard Self.offscreenPollGeneration == generation else { return }
            Self.offscreenPollTask = nil
            if Self.hasSuspendedOffscreenPlayers(),
               UIApplication.shared.applicationState != .background {
                Self.scheduleOffscreenPollIfNeeded()
            }
        }
    }

    private static func suspendOffscreenPolling() {
        offscreenPollGeneration &+= 1
        offscreenPollTask?.cancel()
        offscreenPollTask = nil
    }

    private static func resumeOffscreenPolling() {
        guard hasSuspendedOffscreenPlayers() else { return }
        pollSuspendedOffscreenPlayers()
        scheduleOffscreenPollIfNeeded()
    }

    private static func pollSuspendedOffscreenPlayers() {
        guard UIApplication.shared.applicationState != .background else { return }
        let suspended = offscreenStates.values.filter { $0.isSuspended && $0.player != nil }
        for state in suspended {
            guard state.isSuspended, let player = state.player else { continue }
            if player.isOnScreen {
                player.resumeFromOffscreen(state)
            }
        }
    }

    /// deinit 专用：实例进入 deinit 时 weak 引用已置 nil，`state.player === player` 恒不成立；
    /// ObjectIdentifier 在实例存活期间唯一，按键直接摘除即可。
    static func removeOffscreenStateOnDeinit(for player: TiebaGIFPlayer) {
        let key = ObjectIdentifier(player)
        guard let state = offscreenStates.removeValue(forKey: key) else { return }
        discardOffscreenState(state)
    }

    // MARK: 生命周期

    /// 开始播放（或换一张图重新开始）。
    ///
    /// - parameter frameBufferSize: 缓冲窗 = 最多同时留几帧解码后的位图。
    ///   这是**峰值内存的唯一旋钮**：单帧 W×H×4 字节，30 帧 500×500 的 GIF 全留就是 30MB；
    ///   留 8 帧 → 上限 8MB 且滚动时不会随"经过的 GIF 数量"累积。
    ///   注意它只是上限：真实占用取决于"一帧的显示时间里能解几帧"。
    /// - returns: 数据是不是 GIF（字节魔数 "GIF8"）。false = 调用方要恢复"抑制 image 回调"
    ///   之类的旁路开关 —— 播放没起来却一直抑制着，会让后续正常的图片赋值不再触发布局，
    ///   是那种"很久以后才发现"的 bug。注意这里**不再**顺手做 CGImageSource 解析：
    ///   解析与逐帧解码都在 TiebaGIFDecoder（后台），解析失败就不起表（屏幕上仍是调用方
    ///   贴好的静态首帧，与"判否"的观感一致）。
    /// - parameter identity: 这张图的**稳定身份**（调用方用 URL 字符串）。给值时同图多实例
    ///   共享解码结果与在途标记（08-08）；nil 表示各播各的（私有缓存）。
    @discardableResult
    func play(
        data: Data,
        into imageView: UIImageView,
        targetSize: CGSize,
        contentMode: UIView.ContentMode,
        frameBufferSize: Int = 8,
        /// 调用方已经解码好的首帧（查看器的 `container.image`）。传它就**不必再解一遍第 0 帧**
        /// —— 大 GIF 的首帧解码+重采样实测 4~45ms（42-*），全是白做。
        firstFrame: UIImage? = nil,
        identity: String? = nil
    ) -> Bool {
        self.recycle()

        // 有效性判定只花一次 memcmp：GIF 的头 4 字节是 "GIF8"。
        // 为什么不在这里 CGImageSourceCreateWithData + GetCount 判（改动前的写法）：
        // 实测这两个调用要 5~7ms（83 帧 / 2.83MB 的真实 GIF 要扫完整张帧表），一屏 25 张
        // 就是一百多 ms 白卡在主线程上 —— 而这只是"值不值得起播"的判断。
        guard data.starts(with: TiebaGIFPlayer.gifMagic) else {
            return false
        }

        let decoder = TiebaGIFDecoder(data: data, targetSize: targetSize, contentMode: contentMode)
        self.decoder = decoder
        self.imageView = imageView
        self.targetSize = targetSize
        self.contentMode = contentMode
        // shouldResizeFrames 的语义（保留 Gifu 的名字）：目标尺寸有效才缩放。
        // 无效尺寸（还没布局）时直接给原帧 —— 否则会把帧缩成 0×0 给出一张空图。
        self.shouldResizeFrames = targetSize.width > 1 && targetSize.height > 1
        // 08-08：同图多实例共享帧池。键里必须带尺寸与 contentMode —— 重采样后的位图
        // 尺寸/裁切方式都不同，混用会画出错误的像素。私有路径下 countLimit 照旧由这里设。
        if let identity {
            let key = TiebaGIFPlayer.shareKey(
                identity: identity, targetSize: targetSize, contentMode: contentMode
            )
            self.shareKey = key
            self.sharedFrames = TiebaGIFFrameShare.shared.acquire(
                key: key, countLimit: max(1, frameBufferSize)
            )
        } else {
            self.privateFrames.countLimit = max(1, frameBufferSize)
        }
        // 其余播放态（frameIndex / accum / loops / framesTotal / delays / loopCount /
        // didPurgeWhileOffscreen / didFinishPlayback …）已由函数开头的 recycle() 统一复位，
        // 这里不再重复初始化第二遍（单一复位路径，避免两处漂移）。

        // 先同步上首帧：调用方传进来的 imageView 可能还是空白的，
        // 等第一个 display link 回调（最多 16ms）再出图会闪一下白。
        if let firstFrame {
            // [修复 R3-3] 调用方（查看器/列表）刚刚把解码好的首帧上屏了；这里直接把它当第 0 帧缓存起来，
            // 省掉一次完整解码。**不覆盖 imageView.image**（屏幕上已经是这一帧，覆盖只会造成同帧重绘）。
            if let sharedFrames, let shareKey {
                TiebaGIFFrameShare.shared.noteRequest(
                    key: shareKey, frames: sharedFrames, frameIndex: 0
                )
                TiebaGIFFrameShare.shared.store(
                    firstFrame, at: 0, key: shareKey, frames: sharedFrames
                )
            } else {
                self.privateFrames.setObject(firstFrame, forKey: NSNumber(value: 0))
            }
            self.cachedFrameCountStorage += 1
            if imageView.image == nil {
                imageView.image = firstFrame
            }
        }

        // 帧表在后台解析；解析完再决定起不起表（单帧 GIF 不起）。
        Task { [weak self] in
            guard let metadata = await decoder.metadata() else { return }
            // 换图 / recycle / 内存告警之后对不上身份 → 结果作废（不是"静默丢"，是明确的代次判定）。
            guard let self, self.decoder === decoder else { return }
            self.framesTotal = metadata.frameCount
            self.delays = metadata.delays
            self.loopCount = metadata.loopCount
            self.lowPowerFrameSkipEligible = Self.isFrameSkipWorthwhile(delays: metadata.delays)
            self.lowPowerTickParity = 0
            guard metadata.frameCount > 1 else {
                // 单帧 GIF：没有动画可播（屏幕上已是调用方贴好的那一帧），不要白开一条表。
                return
            }
            // 起播前先把当前帧与下一帧排进后台队列：第一拍就有帧可上，不用等一次解码。
            self.requestFrame(at: 0)
            self.requestFrame(at: 1)
            self.startLink()
        }
        return true
    }

    /// 共享 display link：回调参数是"这一拍的实际时长"（秒），正好喂给累加器。
    /// 用 60fps 请求：GIF 常见 15~24fps，低于 60 的刷新率会让短时延帧（20~33ms）被量化到 33ms 以上。
    func startLink() {
        guard self.link == nil else { return }
        // 全局硬暂停期间不起表：否则刚装上就被 tick 第一行摘掉，白转一拍（且每次都得重排解码）。
        guard !TiebaGIFPauseGate.shared.isPaused else { return }
        // 不在屏不起表：立刻转共享离屏轮询（旧路径先挂表转 ~300ms 才摘，且每张挂表
        // 都会让共享 driver 多一个 60Hz 活跃请求）。
        guard self.isOnScreen else {
            let state = Self.offscreenState(for: self)
            if !state.isSuspended {
                self.suspendForOffscreen(state)
            } else {
                Self.scheduleOffscreenPollIfNeeded()
            }
            return
        }
        self.link = TiebaSharedDisplayLinkDriver.shared.add(framesPerSecond: .fps(60)) { [weak self] duration in
            self?.tick(duration: Double(duration))
        }
    }

    /// 全局暂停原因变化（pause/resume 后由 TiebaGIFPauseGate 回调所有存活播放器）。
    ///
    /// 这是**恢复的唯一入口**：暂停时表已被摘掉，没有任何回调会再自己醒过来，
    /// 所以 resume 必须显式把表装回去。与离屏复位的分工：
    ///   · 硬暂停（非 .offscreen）→ 这里停表/起表；
    ///   · 离屏（.offscreen）→ 表始终不停，复位在 tick 里（`didPurgeWhileOffscreen = false`），
    ///     因为 tick 是唯一的回屏检测点。两套状态各管一段，互不覆盖。
    func applyPauseState() {
        if TiebaGIFPauseGate.shared.isPaused {
            self.stop()
            return
        }
        // 帧表没就位（解析中）/ 单帧 / 已播完：没有可恢复的东西（帧表就位时 play() 自己会起表）。
        guard !self.didFinishPlayback,
              self.framesTotal > 1,
              self.delays.count == self.framesTotal
        else {
            return
        }
        // startLink 会按当前可见性分流：离屏的走共享轮询，不会被全局恢复一起拉起来。
        // 旧实现在这里对所有存活播放器无条件 startLink，一次模态关闭/回前台就能把
        // 几十个已滚走的 GIF 全部装表空转。
        self.startLink()
    }

    /// 所有存活播放器重新结算「表该不该转」（由 TiebaGIFPauseGate 调用）。
    static func pauseReasonsDidChange() {
        pruneDeadLivePlayers()
        for box in self.livePlayers {
            box.player?.applyPauseState()
        }
    }

    /// 停止播放但**保留当前帧**（对齐 Gifu 的 stopAnimatingGIF）。
    /// 用途：cell 划出屏幕/查看器切到别的页时，图还在，只是不动了。
    func stop() {
        Self.removeOffscreenState(for: self)
        self.link?.invalidate()
        self.link = nil
    }
    // MARK: 推进

    /// 每 display link 一拍调一次：把这一拍的真实时长累加进累加器，凑够才翻帧。
    ///
    /// 为什么用累加器而不是「按已播时间除以总时长算第几帧」：
    /// GIF 每帧时延可以完全不同（常见 0.02 / 0.5 / 1.0 混排）。用总时长比例算索引，
    /// 会让长帧被"抢"给后面的短帧，表现是**节奏整体漂移、关键时刻跳帧**；
    /// 累加器是逐帧结算，误差不累积。
    func tick(duration: Double) {
        let offscreen = Self.offscreenState(for: self)
        // 已摘表（等待回屏轮询拉起）：防御性早退，理论上此时 link 已 nil 不会再有回调。
        if offscreen.isSuspended { return }

        // 可见性检查节流：坐标求交（convert(bounds, to: window)）不再每拍做一次，
        // 每 N 拍做一次，其余拍沿用上次结果。可见期动画照常每拍推进；
        // 离屏期不再每拍换算，连续离屏后直接摘掉 display link 请求（见 suspendForOffscreen）。
        if offscreen.checkCountdown <= 0 {
            offscreen.checkCountdown = Self.visibilityCheckStride - 1
            let visible = self.isOnScreen
            offscreen.lastVisible = visible
            if visible {
                offscreen.offscreenChecks = 0
            } else {
                offscreen.offscreenChecks += 1
                if offscreen.offscreenChecks >= Self.offscreenChecksBeforeSuspend {
                    self.suspendForOffscreen(offscreen)
                    return
                }
            }
        } else {
            offscreen.checkCountdown -= 1
        }

        // ① 离屏（滚出可视区 / 进了复用池 / 还没上屏的预取单元格）：停解帧并**真释放帧缓存**。
        //    离屏期间不推进时间线；回屏由摘表后的低频轮询负责重新起表（见 resumeFromOffscreen）。
        if !offscreen.lastVisible {
            self.purgeFramesWhileOffscreen()
            return
        }
        self.didPurgeWhileOffscreen = false

        guard self.frameCount > 1, self.delays.count == self.frameCount else {
            return
        }
        self.accumulatedTime += duration

        var didAdvance = false
        // while 而不是 if：一拍照不上两帧以上时（后台回来、卡顿），一次性把欠的帧补上，
        // 否则动画会"变慢"而不是"追上"。
        while self.accumulatedTime >= self.delays[self.frameIndex] {
            self.accumulatedTime -= self.delays[self.frameIndex]
            self.frameIndex += 1
            didAdvance = true
            if self.frameIndex >= self.frameCount {
                self.completedLoops += 1
                // loopCount == 0 是无限循环（GIF 约定）。有限次数播完就停住并保留最后一帧。
                if self.loopCount > 0 && self.completedLoops >= self.loopCount {
                    self.frameIndex = self.frameCount - 1
                    self.didFinishPlayback = true
                    self.stop()
                    break
                }
                self.frameIndex = 0
            }
        }

        guard didAdvance else {
            return
        }
        // ② 低电量降帧：只**少上屏一半**，不动时间线。
        //    `accumulatedTime` 上面已经照常累加、`frameIndex` 也照常推进，所以动画总时长不变；
        //    跳掉的只是「这一拍不贴图」，下一拍贴的是更新的一帧。等价 frameSkip = 2（≈30fps）。
        //    为什么不在累加器上跳：那样每两拍才加一次 duration，动画会整体放慢一半。
        if self.lowPowerFrameSkipEligible, !self.didFinishPlayback,
           ProcessInfo.processInfo.isLowPowerModeEnabled {
            self.lowPowerTickParity &+= 1
            if self.lowPowerTickParity % 2 == 1 {
                return
            }
        }
        self.presentFrame(at: self.frameIndex)
    }

    /// 平均帧间隔 ≥ 0.03s 才值得跳帧。纯静态判据，帧表就位时算一次。
    static func isFrameSkipWorthwhile(delays: [Double]) -> Bool {
        guard !delays.isEmpty else { return false }
        let average = delays.reduce(0, +) / Double(delays.count)
        return average >= 0.03
    }

    /// 上屏第 index 帧。主线程**只做两件事**：命中缓存就贴图；没命中就交给后台解，
    /// 并保持当前帧（不阻塞、不闪白）。帧晚到的代价是"掉一帧"，不是"卡住整条时间线"。
    func presentFrame(at index: Int) {
        if let cached = self.frames.object(forKey: NSNumber(value: index)) {
            self.imageView?.image = cached
        }
        // 预解窗口 = 当前帧 + 后两帧。不是越大越好：每多一帧就多一份后台排队
        //（25 张同屏时排队长度 = 张数 × 窗口），而 GIF 帧本来就按播放顺序到达。
        for offset in 0 ..< min(3, self.frameCount) {
            self.requestFrame(at: (index + offset) % self.frameCount)
        }
    }

    /// 连续离屏：先释放帧缓存，再从共享 driver 摘掉本播放器的 display link 请求，
    /// 改由低频（约 5Hz）主线程 Task 轮询 `isOnScreen`，回屏即重新起表。
    /// 为什么不只 `link.isPaused`：暂停项仍留在 driver 的 requests 数组里被每帧遍历；
    /// 摘表（invalidate + link = nil）后 driver 没有任何活跃项时会把 CADisplayLink 整个销毁。
    private func suspendForOffscreen(_ state: TiebaGIFOffscreenState) {
        self.purgeFramesWhileOffscreen()
        self.link?.invalidate()
        self.link = nil
        state.isSuspended = true
        state.offscreenChecks = 0
        state.checkCountdown = 0
        state.lastVisible = false
        Self.scheduleOffscreenPollIfNeeded()
    }

    /// 回屏恢复：重新装表（帧表/有限播完/全局硬暂停等既有门槛全部保留）。
    private func resumeFromOffscreen(_ state: TiebaGIFOffscreenState) {
        state.isSuspended = false
        state.offscreenChecks = 0
        state.checkCountdown = 0
        state.lastVisible = true
        guard !self.didFinishPlayback,
              self.framesTotal > 1,
              self.delays.count == self.framesTotal
        else {
            return
        }
        self.startLink()
    }

    /// 视图是否还在屏幕上（判定实现见 UIView.tiebaIsVisibleInWindow）。
    var isOnScreen: Bool {
        return self.imageView?.tiebaIsVisibleInWindow == true
    }

    /// 离屏清空（只做一次；回到屏幕由 tick 复位）。
    func purgeFramesWhileOffscreen() {
        guard !self.didPurgeWhileOffscreen else {
            return
        }
        self.didPurgeWhileOffscreen = true
        self.accumulatedTime = 0
        self.purgeFrameCache()
    }
}
