// 状态指示器：**状态只描述「画什么」，Context 负责「演算」**。
//
// 移植自上游 submodules/SemanticStatusNode/（SemanticStatusNode.swift 548 行 + 四个 *Context 文件）。
// 搬的是那套范式，不是逐行代码：
//   状态 enum（值类型，等值可比）        —— 只描述「现在该显示什么」
//        ↓ 每次换状态时映射一次
//   Context（引用类型，**带时间轴**）     —— 负责演算：0→1 的勾选描边、进度插值、旋转推进、形变过渡；
//        ↓ drawingState() 产出不可变快照     draw 永远不碰它
//   Drawing（不可变值）                  —— 只会在 CGContext 上画；画的时候没有时间、没有状态
// 这样切分的好处：draw 是纯函数、可重入、可离屏；动画状态只活在主线程的 Context 里，
// 不会出现「画到一半状态变了」。
//
// 与本仓已有件的区别（UI/Nodes/TiebaActivityIndicator）：
//   · TiebaActivityIndicator 是**单一职责**的转圈视图（系统 UIActivityIndicatorView 的自绘版）：
//     没有状态机、没有过渡，只服务「加载中」一处；
//   · 本件是**多态状态指示器**：同一块地方在 进度/勾选/图标 之间切换，切换还带过渡。
//     两者不重复：前者把「转圈」做透，本件负责「同一位置的形态切换」。
//     （原 UI/Drawing/TiebaCheckNode 的「参数→位图」绘制已随该文件在 2026-12 死代码清理中删除，
//      它的接口形状仍是本件 Context 设计的老祖；将来若要复用可从 git 历史取回。）
//
// 相对上游的改动（逐条）：
//   1. ASDisplayNode + 异步图层 + Display/SwiftSignalKit/RLottieBinding/GZip 依赖全部去掉：
//      换成 UIView + 共享 display link + draw(_:)。上游把快照算在 drawParameters(forAsyncLayer:) 里、
//      在后台线程画；本移植在主线程算好快照再画（快照纪律不变，只是不再有后台绘制线程）。
//   2. PresentationTheme / 背景图 / cutout（挖洞）/ 前景覆盖层不搬——那是上游聊天列表项的外观体系，
//      本件只留「一个圆心 + 一个前景色」，底色直接用 UIView.backgroundColor。
//   3. secretTimeout（密聊自毁倒计时）不搬：那是上游密聊业务，贴吧没有对应场景；
//      download/play/pause 三个**业务图标 case** 也不搬（见下面 TiebaStatusIcon）：只留 SF Symbols 机制。
//   4. 播/暂停之间的**形变**改为过渡淡入淡出：上游在同一 Context 内插值 SVG 路径，
//      本移植的图标来自 SF Symbols，没有路径可插值。
//   5. 禁用 Swift 6 绕过：本件是 @MainActor 的 UIView 子类，Context 全部 @MainActor；
//      没有 nonisolated(unsafe) / @unchecked Sendable / assumeIsolated。
//   6. 进度环从「display link 每帧重算快照 + draw(_:) 自绘」改为 **CAShapeLayer 渲染**：
//      确定进度用 strokeEnd（0.2s linear CABasicAnimation，等价原时间轴插值），
//      不确定进度用 2 秒一循环的 strokeStart/strokeEnd 关键帧（相位与原来
//      `1 + timestamp mod 2` 的锯齿一致），自转用 transform.rotation.z（4 rad/s，原实现同速）。
//      勾选/图标仍是自绘快照；三态、0.18s 过渡、线宽/圆角/颜色都不变。
import UIKit

/// 状态：**只描述画什么**。等值可比，好让调用方幂等设置。
public enum TiebaStatusState: Equatable {
    /// 进度环外观（inset/lineWidth 按 50pt 基准等比缩放，见 Context 的 factor）。
    public struct ProgressAppearance: Equatable, Sendable {
        public var inset: CGFloat
        public var lineWidth: CGFloat
        public init(inset: CGFloat, lineWidth: CGFloat) {
            self.inset = inset
            self.lineWidth = lineWidth
        }
    }

    /// 勾选外观。
    public struct CheckAppearance: Equatable, Sendable {
        public var lineWidth: CGFloat
        public init(lineWidth: CGFloat) {
            self.lineWidth = lineWidth
        }
    }

    case none
    case check(appearance: CheckAppearance?)
    /// value = nil 表示「不确定进度」（自己转圈）；cancelEnabled 时中间叠一个 ×。
    case progress(value: CGFloat?, cancelEnabled: Bool, appearance: ProgressAppearance?, animateRotation: Bool)
    case icon(TiebaStatusIcon)
}

/// 图标状态。上游的 download/play/pause 是自写 SVG 路径，这里用系统符号或外部图片。
public enum TiebaStatusIcon: Equatable {
    case none
    /// SF Symbols 名（例如 arrow.down.circle / play.fill / pause.fill）。
    /// 上游把 download/play/pause 写成三个独立 case 并配自绘 SVG，那是它播放器/下载的业务图标；
    /// 本仓只留「给个符号名」这一个机制，业务语义归调用方（要播就传 play.fill）。
    case systemImage(String)
    case image(UIImage)
}

/// 快照：Context 算完的、**不可变**的「这一帧画什么」。draw 只认它。
protocol TiebaStatusDrawing {
    func draw(in context: CGContext, size: CGSize, foregroundColor: UIColor)

    /// 该快照是否「由 CALayer 呈现、不该再走 draw(_:)」。
    ///
    /// 原行为对照：改前所有快照都在 draw(_:) 里画（进度环每帧自绘）；
    /// 改成图层后进度环由 CAShapeLayer 渲染，节点 draw 跳过它，避免同一帧画两遍。
    var isLayerBacked: Bool { get }
}

extension TiebaStatusDrawing {
    var isLayerBacked: Bool { false }
}

/// 演算器：把「状态 + 时间」算成快照。实现在 TiebaStatusNodeContexts.swift。
@MainActor
protocol TiebaStatusContext: AnyObject {
    /// 是否需要继续按帧重算（0→1 描边时为 true）。
    var isAnimating: Bool { get }
    /// transitionFraction：本状态淡入的进度（0…1），过渡期由节点传入。
    func drawingState(transitionFraction: CGFloat) -> TiebaStatusDrawing
}

/// 多态状态指示器。UIView 本身已受 MainActor 隔离，这里不再叠一层标注。
///
/// 用法：
///   let node = TiebaStatusNode(foregroundColor: .white)
///   node.setState(.progress(value: 0.4, cancelEnabled: true, appearance: nil, animateRotation: false))
/// 尺寸由调用方给（默认 24×24 只是 intrinsicContentSize），绘制按 size.width 等比缩放。
public final class TiebaStatusNode: UIView {
    /// 当前状态。幂等：设成同一个状态不会重启动画。
    public private(set) var state: TiebaStatusState = .none

    /// 前景色（环/勾/图标都吃它）。背景色走 UIView.backgroundColor。
    public var foregroundColor: UIColor = .white {
        didSet {
            guard foregroundColor != oldValue else { return }
            refreshSnapshot()
            setNeedsDisplay()
            // 环/× 的 CGColor 不跟随动态色：换色后重解析一次（原实现是每帧 draw 时取 cgColor）。
            syncProgressLayers()
        }
    }

    public override var intrinsicContentSize: CGSize { CGSize(width: 24, height: 24) }

    /// 演算器（带时间轴）。
    private var stateContext: TiebaStatusContext
    /// 换状态时的过渡：旧 Context 在 duration 内淡出。
    private var transition: Transition?
    /// 当前帧的快照与上一状态的快照（**draw 只读这两个不可变值**）。
    private var snapshot: TiebaStatusDrawing
    private var previousSnapshot: TiebaStatusDrawing?
    private var pendingCompletion: (() -> Void)?

    /// 共享显示链路的句柄（03-13 全仓清扫：不再自建 CADisplayLink）。
    private var displayLink: TiebaSharedDisplayLinkDriver.Link?
    /// 宿主显式挂起（查看器底部胶囊淡出隐藏后）：停 display link 并摘掉环上的无限 CA 动画，
    /// 避免祖先 isHidden 的视图仍在渲染服务器上空转。
    private var isVisibilitySuspended = false

    /// 当前是否允许动画（挂窗 + 未隐藏 + 未被宿主挂起 + 前台）。
    private var allowsAnimations: Bool {
        !isVisibilitySuspended && window != nil && !isHidden
            && UIApplication.shared.applicationState == .active
    }

    public override var isHidden: Bool {
        didSet {
            guard isHidden != oldValue else { return }
            updateAnimations()
        }
    }

    /// 宿主隐藏后挂起 / 显示前恢复（幂等）。恢复时按当前状态重新同步图层与动画。
    func setVisibilitySuspended(_ suspended: Bool) {
        guard isVisibilitySuspended != suspended else { return }
        isVisibilitySuspended = suspended
        if suspended {
            stopDisplayLink()
            ringLayer.removeAllAnimations()
            outgoingRingLayer.removeAllAnimations()
        } else {
            updateAnimations()
        }
    }

    /// 外观档变化登记（registerForTraitChanges 的返回值需持有）。
    private var styleRegistration: UITraitChangeRegistration?

    // MARK: 进度环图层（CAShapeLayer）

    /// 当前进度环。
    private let ringLayer = CAShapeLayer()
    /// 当前进度环中间的取消 ×。
    private let cancelLayer = CAShapeLayer()
    /// 过渡中「旧进度环」：只负责 0.18s 淡出（原实现是每帧重画 previousSnapshot）。
    private let outgoingRingLayer = CAShapeLayer()
    private let outgoingCancelLayer = CAShapeLayer()

    /// 上一次写入环图层的是不是「同一个 Context 的进度值」，用来判断要不要补 0.2s 插值动画。
    private var ringTrackedContext: ObjectIdentifier?
    private var ringTrackedValue: CGFloat?

    private struct Transition {
        let start: CFTimeInterval
        let duration: CFTimeInterval
        let previous: TiebaStatusContext
        /// 过渡开始时旧进度环的冻结快照（旧状态不是进度时为 nil）：
        /// 原实现每帧重算它并自绘，图层化后由 outgoing 两个图层呈现。
        let previousProgress: TiebaStatusProgressDrawing?
    }

    /// 过渡时长与上游一致（0.18s）。
    private static let transitionDuration: CFTimeInterval = 0.18
    /// 进度值插值时长：与原 `TiebaStatusProgressTransition` 的 0.2s 一致。
    private static let progressValueDuration: CFTimeInterval = 0.2
    private static let spinAnimationKey = "tieba.status.ring.spin"
    private static let valueAnimationKey = "tieba.status.ring.value"
    private static let indeterminateKey = "tieba.status.ring.indeterminate"

    public init(foregroundColor: UIColor = .white) {
        self.foregroundColor = foregroundColor
        let context = TiebaStatusState.none.makeContext(current: nil)
        self.stateContext = context
        self.snapshot = context.drawingState(transitionFraction: 1)
        super.init(frame: .zero)
        self.backgroundColor = .clear
        self.isOpaque = false
        self.contentMode = .redraw   // 勾/图标仍按需重绘；进度环由 CAShapeLayer 自己动

        configureProgressLayers()
        // 动态色转 CGColor 后不随外观走：首帧解析 + trait 真变时重解析（同仓 Skeleton/FeedRow 写法）。
        styleRegistration = registerForTraitChanges([UITraitUserInterfaceStyle.self]) {
            (node: TiebaStatusNode, _: UITraitCollection) in
            node.syncProgressLayers()
        }
        // Reduce Motion 开关变化时立刻重新评估：停掉自转/描边/过渡，并补发 pendingCompletion。
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleReduceMotionChange),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification,
            object: nil
        )
        // 前后台/激活切换：后台停掉 display link 与无限 CA 动画，回前台按可见性恢复。
        for name in [
            UIApplication.didEnterBackgroundNotification,
            UIApplication.didBecomeActiveNotification,
            UIApplication.willEnterForegroundNotification,
        ] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleReduceMotionChange),
                name: name,
                object: nil
            )
        }
    }

    isolated deinit {
        stopDisplayLink()
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleReduceMotionChange() {
        updateAnimations()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("TiebaStatusNode 只支持代码创建")
    }

    /// 换状态。animated 时旧状态淡出、新状态淡入；同一状态重复设置是空操作。
    /// Reduce Motion：跳过过渡与描边/自转，立即落终态，并照常回调 completion。
    public func setState(_ newState: TiebaStatusState, animated: Bool = true, completion: (() -> Void)? = nil) {
        guard newState != state else {
            completion?()
            return
        }
        let previousState = state
        let previous = stateContext
        // 过渡开始前先冻结旧进度环：优先从当前 state 派生（进度快路径只更新
        // state/图层，Context 的私有值可能还是旧的），再回落旧 Context 快照。
        var previousProgress: TiebaStatusProgressDrawing?
        if case let .progress(value, cancelEnabled, appearance, animateRotation) = previousState {
            previousProgress = TiebaStatusProgressDrawing(
                transitionFraction: 1,
                value: value,
                displayCancel: cancelEnabled,
                appearance: appearance,
                animateRotation: animateRotation,
                timestamp: CACurrentMediaTime())
        } else if let previousProgressContext = previous as? TiebaStatusProgressContext {
            previousProgress = previousProgressContext.drawingState(transitionFraction: 1)
                as? TiebaStatusProgressDrawing
        }
        state = newState
        stateContext = newState.makeContext(current: previous)
        let reduceMotion = TiebaReduceMotion.isEnabled
        if animated && !reduceMotion && previous !== stateContext {
            transition = Transition(
                start: CACurrentMediaTime(),
                duration: Self.transitionDuration,
                previous: previous,
                previousProgress: previousProgress)
            pendingCompletion = completion
        } else {
            // 立即落位路径（含 Reduce Motion）：旧过渡的 pendingCompletion 与新
            // completion 都要触发，不能留一个永不回调的闭包。
            let supersededCompletion = pendingCompletion
            transition = nil
            previousSnapshot = nil
            pendingCompletion = nil
            supersededCompletion?()
            completion?()
        }
        updateAnimations()
    }

    /// 进度热路径（供进度回调高频调用）：同一形态的进度态只更新 state 与环图层，
    /// 不重建 Context、不创建节点过渡、不重算快照/draw。其余情况回落 setState。
    /// 通用 API 仍以 setState 为准。
    public func updateProgress(
        _ value: CGFloat?,
        cancelEnabled: Bool = false,
        appearance: TiebaStatusState.ProgressAppearance? = nil,
        animateRotation: Bool = true
    ) {
        let newState = TiebaStatusState.progress(
            value: value,
            cancelEnabled: cancelEnabled,
            appearance: appearance,
            animateRotation: animateRotation)
        guard case let .progress(_, oldCancel, oldAppearance, oldRotation) = state,
              oldCancel == cancelEnabled,
              oldAppearance == appearance,
              oldRotation == animateRotation,
              stateContext is TiebaStatusProgressContext,
              transition == nil
        else {
            setState(newState, animated: false)
            return
        }
        guard newState != state else { return }
        state = newState
        // 还没布局 / 离屏：只更新 state，等 layoutSubviews / didMoveToWindow 的完整 sync 落图层。
        guard bounds.width > 0, bounds.height > 0, window != nil else { return }
        applyProgressValueFast(
            value: value,
            animateRotation: animateRotation)
    }

    // MARK: - 演算驱动

    /// 只在"过渡中 或 Context 说要动"时开 display link，其余立刻停（上游的 ConstantDisplayLinkAnimator 同义）。
    ///
    /// 为什么要停：CADisplayLink 不停就是每秒 60 次回调 + 每秒 60 次 setNeedsDisplay，
    /// 一个静止的勾选图标不该让 CPU/GPU 一直转。上游的 Context.isAnimating 恒为 true（它另有节奏控制），
    /// 本移植让 Context 如实回答，这里就能真的停下来。
    ///
    /// 原行为对照：改前进度环的不确定/推进都靠这条链路按帧重算快照；改成 CAShapeLayer 后
    /// 进度环的动画跑在渲染服务器上，只有「0.18s 过渡淡入淡出」与「勾选 0→1 描边」还需要按帧。
    private func updateAnimations() {
        let reduceMotion = TiebaReduceMotion.isEnabled
        let layerBackedProgress = stateContext is TiebaStatusProgressContext
        let animating = allowsAnimations
            && !reduceMotion
            && (transition != nil || (!layerBackedProgress && stateContext.isAnimating))
        if animating {
            startDisplayLink()
        } else {
            stopDisplayLink()
        }
        refreshSnapshot()
        syncProgressLayers()
        setNeedsDisplay()
    }

    /// 算这一帧的快照。**只有这里碰时间与 Context**，draw 只消费结果。
    ///
    /// 为什么要把"算"和"画"分开：UIKit 的 draw(_:) 可能在任意时机被调用（setNeedsDisplay 合并、
    /// 离屏渲染、快照），如果 draw 里现算进度，同一帧里"状态"可能已经被 setState 换掉一半——
    /// 轻则闪一帧旧值，重则读到正在被改的 Context 造成撕裂。上游在 ASDisplayNode 里把这段放在
    /// drawParameters(forAsyncLayer:)（主线程）而 draw 在后台线程，本移植没有后台绘制线程，
    /// 但纪律一样：**draw 里只有不可变值**。
    private func refreshSnapshot() {
        if TiebaReduceMotion.isEnabled {
            // RM：不播过渡/描边/缩放，直接给终态快照；在途过渡立即收尾并回调。
            let resolvedSnapshot: TiebaStatusDrawing
            if case let .check(appearance) = state {
                // 不跑 0→1 描边时间轴：直接画完整勾。
                resolvedSnapshot = TiebaStatusCheckDrawing(
                    transitionFraction: 1,
                    value: 1,
                    appearance: appearance)
            } else {
                resolvedSnapshot = stateContext.drawingState(transitionFraction: 1)
            }
            previousSnapshot = nil
            snapshot = resolvedSnapshot
            if transition != nil {
                transition = nil
                let completion = pendingCompletion
                pendingCompletion = nil
                completion?()
            }
            return
        }
        let timestamp = CACurrentMediaTime()
        var fraction: CGFloat = 1
        if let transition = transition {
            var t = CGFloat((timestamp - transition.start) / transition.duration)
            t = min(1, max(0, t))
            fraction = t
            if t >= 1 {
                self.transition = nil
                previousSnapshot = nil
                // 过渡结束再回调：调用方拿到的时机与"画完"一致
                let completion = pendingCompletion
                pendingCompletion = nil
                completion?()
            } else {
                previousSnapshot = transition.previous.drawingState(transitionFraction: 1 - t)
            }
        } else {
            previousSnapshot = nil
        }
        snapshot = stateContext.drawingState(transitionFraction: fraction)
    }

    fileprivate func displayTick() {
        updateAnimations()
    }

    private func startDisplayLink() {
        if let displayLink = displayLink {
            displayLink.isPaused = false
            return
        }
        // 03-13：并入全仓唯一的共享显示链路。
        //
        // 过去这里自建 `CADisplayLink(target: linkProxy, …)`，于是「进度环在转 + 任何一个
        // 弹簧/位移动画」= 两条 CADisplayLink 同时回调，各自驱动一次 CA 事务；
        // 更要紧的是自建链**拿不到统一治理**——低电量降帧（08-07）、前后台暂停、
        // 120Hz 上限都只落在共享驱动上，自建的那条永远按屏幕满帧跑。
        //
        // 帧语义不变：`.max` 表示「每拍都回调」，与原来满帧等价；
        // 每拍仍然只做 updateAnimations()（快照按绝对时间算，见 refreshSnapshot）。
        displayLink = TiebaSharedDisplayLinkDriver.shared.add(framesPerSecond: .max) { [weak self] _ in
            self?.displayTick()
        }
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        // 离屏不烧 CPU；回到屏幕再按需要恢复。
        // 不做这件事的后果：一个已经滚出屏幕的进度环会一直在跑 display link，
        // 而它每一帧都在触发 setNeedsDisplay —— 滚动列表时这是实打实的掉帧来源。
        //
        // 原行为对照：图层化后离屏还要把环上的 CA 动画摘掉，否则滚出屏幕的转圈仍在
        // 渲染服务器上跑（这是本次改造新增的「离屏停帧」覆盖点，语义与原来的停 display link 一致）。
        if window == nil {
            stopDisplayLink()
            for ring in [outgoingRingLayer, ringLayer] {
                ring.removeAllAnimations()
            }
        } else {
            updateAnimations()
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        // 尺寸变化要重算环半径/线宽（原实现靠 draw(_:) 每次现算，图层化后要显式同步）。
        syncProgressLayers()
    }

    // MARK: - 进度环图层同步

    /// 把「当前模型 + 过渡中旧模型」写进两对 CAShapeLayer。
    ///
    /// 时间轴语义与原 draw(_:) 一致：当前环按 transitionFraction 淡入，旧环按 1 - transitionFraction
    /// 淡出；过渡期每帧由 display link 调用（透明度按帧写，与原自绘的 alpha 曲线逐点一致）。
    private func syncProgressLayers() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let currentModel = currentRingModel
        let outgoingModel = transition?.previousProgress?.ringModel
        guard currentModel != nil || outgoingModel != nil else {
            hideProgressLayers()
            return
        }
        let geometry = TiebaStatusRingGeometry(
            size: bounds.size,
            appearance: (currentModel ?? outgoingModel)?.appearance)
        let strokeColor = foregroundColor.resolvedColor(with: traitCollection).cgColor
        var frontAlpha: CGFloat = 1
        var backAlpha: CGFloat = 0
        if let transition {
            var t = CGFloat((CACurrentMediaTime() - transition.start) / transition.duration)
            t = min(1, max(0, t))
            frontAlpha = t
            backAlpha = 1 - t
        }

        CATransaction.begin()
        // 透明度/几何按帧直接写，不要再让 CA 叠一层 0.25s 隐式动画（原实现也没有）。
        CATransaction.setDisableActions(true)
        if let model = currentModel {
            apply(
                model: model,
                toRing: ringLayer,
                cross: cancelLayer,
                geometry: geometry,
                color: strokeColor,
                alpha: frontAlpha,
                isOutgoing: false)
        } else {
            hideRing(ringLayer, cross: cancelLayer)
        }
        if let model = outgoingModel, backAlpha > 0 {
            apply(
                model: model,
                toRing: outgoingRingLayer,
                cross: outgoingCancelLayer,
                geometry: geometry,
                color: strokeColor,
                alpha: backAlpha,
                isOutgoing: true)
        } else {
            hideRing(outgoingRingLayer, cross: outgoingCancelLayer)
        }
        CATransaction.commit()

        // 记录「环上现在显示的是哪个 Context 的哪个值」：下一次同步才知道要不要补 0.2s 插值。
        if let model = currentModel {
            ringTrackedContext = ObjectIdentifier(stateContext as AnyObject)
            ringTrackedValue = model.value
        }
    }

    /// 当前进度环模型：优先从 state 派生（进度快路径只更新 state/图层，Context 值可能滞后），
    /// 非进度状态才回落 Context。
    private var currentRingModel: TiebaStatusRingModel? {
        if case let .progress(value, cancelEnabled, appearance, animateRotation) = state {
            return TiebaStatusRingModel(
                value: value,
                displayCancel: cancelEnabled,
                appearance: appearance,
                animateRotation: animateRotation)
        }
        return (stateContext as? TiebaStatusProgressContext)?.ringModel
    }

    /// 进度值热路径：只改当前环的 stroke / 自转动画，不重建路径、几何与颜色。
    private func applyProgressValueFast(value: CGFloat?, animateRotation: Bool) {
        guard !ringLayer.isHidden, ringLayer.path != nil else {
            syncProgressLayers()
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let value = value {
            clearIndeterminate(on: ringLayer)
            let stroke = TiebaStatusProgressDrawing.ringStroke(
                value: value,
                animateRotation: animateRotation)
            let animate = !TiebaReduceMotion.isEnabled && shouldAnimateRingValue(to: value)
            applyStroke(
                to: ringLayer,
                start: stroke.strokeStart,
                end: stroke.strokeEnd,
                animate: animate)
        } else {
            applyIndeterminate(on: ringLayer, clockwise: animateRotation)
        }
        updateSpin(on: ringLayer, animate: animateRotation)
        ringTrackedContext = ObjectIdentifier(stateContext as AnyObject)
        ringTrackedValue = value
        CATransaction.commit()
    }

    /// 把一份模型写进「环 + ×」图层对。
    private func apply(
        model: TiebaStatusRingModel,
        toRing ring: CAShapeLayer,
        cross: CAShapeLayer,
        geometry: TiebaStatusRingGeometry,
        color: CGColor,
        alpha: CGFloat,
        isOutgoing: Bool
    ) {
        ring.isHidden = false
        ring.frame = bounds
        ring.path = geometry.ringPath(clockwise: model.animateRotation)
        ring.lineWidth = geometry.lineWidth
        ring.strokeColor = color
        // 原实现是 foregroundColor.alpha * transitionFraction；图层这边种在 opacity 上，合成结果等价。
        ring.opacity = Float(min(1, max(0, alpha)))

        if let value = model.value {
            clearIndeterminate(on: ring)
            let stroke = TiebaStatusProgressDrawing.ringStroke(value: value, animateRotation: model.animateRotation)
            // 同 Context 的值推进补 0.2s 线性动画（原 TiebaStatusProgressTransition 同时长、同线性）；
            // 换 Context（含淡入旧环）直接落值；Reduce Motion 直接落值。
            let animate = !isOutgoing && !TiebaReduceMotion.isEnabled && shouldAnimateRingValue(to: value)
            applyStroke(to: ring, start: stroke.strokeStart, end: stroke.strokeEnd, animate: animate)
        } else {
            applyIndeterminate(on: ring, clockwise: model.animateRotation)
        }
        if !isOutgoing {
            // 原实现把「自转」画在确定/不确定两条分支之前，对画布整体旋转；图层化即整层 transform。
            updateSpin(on: ring, animate: model.animateRotation)
        }
        applyCross(model: model, cross: cross, geometry: geometry, color: color, alpha: alpha)
    }

    /// 当前环是否该从「旧值」滑到新值：只有同一个 Context 上、原先已是确定值、且值真变了才算。
    private func shouldAnimateRingValue(to newValue: CGFloat) -> Bool {
        guard ringTrackedContext == ObjectIdentifier(stateContext),
            let oldValue = ringTrackedValue
        else { return false }
        return oldValue != newValue
    }

    private func applyStroke(to layer: CAShapeLayer, start: CGFloat, end: CGFloat, animate: Bool) {
        // 动画被打断时从「屏幕上正在显示的值」续上（对应原 updateValue 里把插值起点挪到当前算出的值）。
        let fromStart = layer.presentation()?.strokeStart ?? layer.strokeStart
        let fromEnd = layer.presentation()?.strokeEnd ?? layer.strokeEnd
        // 目标值没变且上一段 0.2s 插值还在跑时，这次同步多半只是尺寸/trait 重算——不能把动画摘掉。
        let hadValueAnimation = layer.animation(forKey: Self.valueAnimationKey) != nil
        let unchanged = layer.strokeStart == start && layer.strokeEnd == end
        layer.strokeStart = start
        layer.strokeEnd = end
        guard animate, !TiebaReduceMotion.isEnabled, allowsAnimations else {
            if !allowsAnimations || TiebaReduceMotion.isEnabled || !(hadValueAnimation && unchanged) {
                layer.removeAnimation(forKey: Self.valueAnimationKey)
            }
            return
        }
        let group = CAAnimationGroup()
        group.duration = Self.progressValueDuration
        group.timingFunction = CAMediaTimingFunction(name: .linear)
        let startAnimation = CABasicAnimation(keyPath: "strokeStart")
        startAnimation.fromValue = fromStart
        startAnimation.toValue = start
        let endAnimation = CABasicAnimation(keyPath: "strokeEnd")
        endAnimation.fromValue = fromEnd
        endAnimation.toValue = end
        group.animations = [startAnimation, endAnimation]
        layer.add(group, forKey: Self.valueAnimationKey)
    }

    /// 不确定进度：1 秒一循环的相位动画（替代原来每帧按 `timestamp mod 2` 重算的自绘）。
    ///
    /// 原行为对照：原实现 rawProgress = 1 + (timestamp mod 2)，经「超过 100% 折返 + 交换起止角」后，
    /// 实际可见弧是「从 0 时刻的整圈开始，起点沿顺时针匀速扫、终点固定在 12 点钟、长度 1→0」，
    /// 每 1 秒在整圈处跳回——两个 1 秒相位完全相同。这里用 strokeStart 0→1 的 1 秒线性循环
    /// （strokeEnd 恒 1）逐点复刻同一视觉；逆时针路径（animateRotation=false，本仓暂无调用方）
    /// 用同一视觉镜像成 strokeEnd 1→0。
    private func applyIndeterminate(on layer: CAShapeLayer, clockwise: Bool) {
        layer.strokeStart = 0
        layer.strokeEnd = 1
        guard !TiebaReduceMotion.isEnabled, allowsAnimations else {
            layer.removeAnimation(forKey: Self.indeterminateKey)
            layer.removeAnimation(forKey: Self.valueAnimationKey)
            return
        }
        guard layer.animation(forKey: Self.indeterminateKey) == nil else { return }
        layer.removeAnimation(forKey: Self.valueAnimationKey)
        let phase = CABasicAnimation(keyPath: clockwise ? "strokeStart" : "strokeEnd")
        phase.fromValue = clockwise ? 0 : 1
        phase.toValue = clockwise ? 1 : 0
        phase.duration = 1
        phase.repeatCount = .infinity
        phase.timingFunction = CAMediaTimingFunction(name: .linear)
        layer.add(phase, forKey: Self.indeterminateKey)
    }

    private func clearIndeterminate(on layer: CAShapeLayer) {
        guard layer.animation(forKey: Self.indeterminateKey) != nil else { return }
        layer.removeAnimation(forKey: Self.indeterminateKey)
    }

    /// 确定进度的自转：原实现 angle = (timestamp mod 2π) * 4（4 rad/s，视觉上连续），
    /// 图层化用 2π / 4 rad/s = π/2 秒一圈的无限旋转等价。
    private func updateSpin(on layer: CAShapeLayer, animate: Bool) {
        guard animate, !TiebaReduceMotion.isEnabled, allowsAnimations else {
            layer.removeAnimation(forKey: Self.spinAnimationKey)
            return
        }
        guard layer.animation(forKey: Self.spinAnimationKey) == nil else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = 2 * CGFloat.pi
        spin.duration = Double.pi / 2
        spin.repeatCount = .infinity
        spin.timingFunction = CAMediaTimingFunction(name: .linear)
        layer.add(spin, forKey: Self.spinAnimationKey)
    }

    /// 取消 ×：原实现按 transitionFraction 缩放 + 淡出（下称 alpha），几何与 draw 里的 crossPath 同源。
    private func applyCross(
        model: TiebaStatusRingModel,
        cross: CAShapeLayer,
        geometry: TiebaStatusRingGeometry,
        color: CGColor,
        alpha: CGFloat
    ) {
        guard model.displayCancel else {
            cross.isHidden = true
            cross.removeAllAnimations()
            return
        }
        cross.isHidden = false
        cross.frame = bounds
        cross.path = geometry.crossPath()
        cross.lineWidth = geometry.crossLineWidth
        cross.lineCap = .round
        cross.lineJoin = .round
        cross.strokeColor = color
        cross.opacity = Float(min(1, max(0, alpha)))
        let scale = max(0.01, alpha)
        cross.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
    }

    private func hideRing(_ ring: CAShapeLayer, cross: CAShapeLayer) {
        if !ring.isHidden {
            ring.isHidden = true
            ring.removeAllAnimations()
        }
        cross.isHidden = true
        cross.removeAllAnimations()
    }

    private func hideProgressLayers() {
        hideRing(ringLayer, cross: cancelLayer)
        hideRing(outgoingRingLayer, cross: outgoingCancelLayer)
        ringTrackedContext = nil
        ringTrackedValue = nil
    }

    private func configureProgressLayers() {
        for ring in [outgoingRingLayer, ringLayer] {
            ring.fillColor = nil
            ring.lineCap = .round
            ring.lineJoin = .round
            ring.strokeStart = 0
            ring.strokeEnd = 0
            ring.isHidden = true
        }
        for cross in [outgoingCancelLayer, cancelLayer] {
            cross.fillColor = nil
            cross.lineCap = .round
            cross.lineJoin = .round
            cross.isHidden = true
        }
        // 原 draw 顺序是「先旧后新」：旧状态在下、新状态叠在上面，子层顺序照抄。
        layer.addSublayer(outgoingRingLayer)
        layer.addSublayer(outgoingCancelLayer)
        layer.addSublayer(ringLayer)
        layer.addSublayer(cancelLayer)
    }

    // MARK: - 绘制（纯消费快照）

    public override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), bounds.width > 0, bounds.height > 0 else { return }
        if let background = backgroundColor, background.cgColor.alpha > 0 {
            context.setFillColor(background.cgColor)
            context.fillEllipse(in: bounds)
        }
        // 先旧后新：与上游一致（旧状态淡出、新状态叠在上面的位置）。
        // 原行为对照：改前两条快照都在这里自绘；进度环改成图层后由 isLayerBacked 标记跳过，
        // 勾选/图标仍走这里，图层的 z 顺序与「先旧后新」一致。
        if let previousSnapshot = previousSnapshot, !previousSnapshot.isLayerBacked {
            previousSnapshot.draw(in: context, size: bounds.size, foregroundColor: foregroundColor)
        }
        if !snapshot.isLayerBacked {
            snapshot.draw(in: context, size: bounds.size, foregroundColor: foregroundColor)
        }
    }
}
