// 文件：TiebaCountRollLabel.swift（M-A 新增组件；MOTION.md 里约定的文件名是
//   TiebaAnimatedCountLabel.swift，落地时按"文件名 = 类型名"的仓库惯例改成了类型名）
//
// ⚠️ 类名说明（务必先看）：UI/Nodes/TiebaAnimatedCountLabel.swift 里已经有一个**同名**的
//   `TiebaAnimatedCountLabel`（移植上游 AnimatedCountLabelView 的分段快照式滚轮，唯一调用方是
//   TiebaUserProfileHeaderView）。Swift 同模块内不允许重名（duplicate symbol），而迁移旧类
//   不属于 M-A 的写域，所以新组件类名是 **TiebaCountRollLabel**（文件名随类型名）。
//   接线（M-B）时用 TiebaCountRollLabel；等旧类被删除、唯一调用点迁到本组件后，可再考虑合并。
//
// 📚 这个组件解决的问题：粉丝数 / 点赞数 / 回帖数这类"数字一直在变"的标签，直接改 text 是硬切，
//   眼睛很难分辨"变了"还是"没变"，也看不出变多还是变少。
//   做法：**数字滚轮** —— 旧值整体上移一个行高并淡出，新值从下方一个行高滚入并淡入（真弹簧），
//   一上一下形成"轮子滚了一格"的错觉。190ms 左右结束，跟上一次滚动基本能无缝衔接。
//
// 硬约束（M-A 铁律）：
//   · 只动合成层属性（transform / opacity），动画块里**不碰约束、不改 frame**；
//   · 两个 UILabel 始终是同一个 bounds，靠 clipToBounds + transform 制造"向上滚出/向下滚入"；
//   · 等宽数字（TiebaFont.monospacedDigit）⇒ 位数不变时宽度零抖动；位数变化时容器宽度取两者较大，
//     避免"12 → 123"那一刻卡片被挤一下。
//   · Reduce Motion：不做滚轮，0.15s 纯交叉淡入淡出。
//   · 高速滚动（TiebaDecorationAnimationGate）：滚轮让位，直接提交终值（用户在飞列表，看不出来）。
//
// 用法：
//   let label = TiebaCountRollLabel()               // 默认 15pt semibold 等宽数字
//   label.setCount(1_234, animated: true)           // 滚轮
//   label.setCount(1_235, animated: false)          // 直接赋值（初始化时用）
//   label.format = { "\($0)" }                      // 自定义格式化（例：加千分位/加"万"）
//   label.textColor = .secondaryLabel
//   约束：给足高度（≥ font.lineHeight）与宽度（文字宽度），组件不自己撑宽。
import UIKit

@MainActor
public final class TiebaCountRollLabel: UIView {
    /// 数字 → 展示文案。默认十进制原文。会在主线程调用，可安全读业务状态。
    public typealias Formatter = (Int) -> String

    /// 默认字体：等宽数字（Semibold 15pt，跟随动态字体）。等宽是"不抖动"的前提，别换成系统默认字体。
    public static let defaultFont: UIFont = TiebaFont.monospacedDigit(size: 15.0, weight: .semibold, textStyle: .body)

    /// 数字格式化。默认直接转字符串；需要千分位/单位换算时替换。
    public var format: Formatter = { "\($0)" }

    /// 当前**数据**值（setCount 后立即更新，不等动画）。
    public private(set) var count: Int = 0
    /// 当前**可见**文案（动画结束后才更新；正在滚动时仍是旧值）。
    public private(set) var displayedText: String = ""

    public var textColor: UIColor = .label {
        didSet {
            frontLabel.textColor = textColor
            backLabel.textColor = textColor
        }
    }

    public var font: UIFont = TiebaCountRollLabel.defaultFont {
        didSet {
            frontLabel.font = font
            backLabel.font = font
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }

    // MARK: 子视图

    /// 正面层：静止时显示当前值；滚动时是"旧值"。
    private let frontLabel = UILabel()
    /// 背面层：静止时隐藏；滚动时是"新值"。
    private let backLabel = UILabel()

    private var rollDelegate: TiebaCountRollDelegate?
    private var isAnimating = false
    private var pendingText: String?

    private static let frontKey = "tieba.countRoll.front"
    private static let backKey = "tieba.countRoll.back"

    // MARK: 初始化

    public init(font: UIFont = TiebaCountRollLabel.defaultFont, textColor: UIColor = .label) {
        self.font = font
        self.textColor = textColor
        super.init(frame: .zero)
        setUp()
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        clipsToBounds = true
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        // 无障碍：读屏只读"数字"，不读两个 layer 的重叠内容。
        accessibilityLabel = displayedText.isEmpty ? nil : displayedText

        for label in [frontLabel, backLabel] {
            label.textAlignment = .center
            label.numberOfLines = 1
            label.lineBreakMode = .byClipping
            label.font = font
            label.textColor = textColor
            label.backgroundColor = .clear
            label.isAccessibilityElement = false
            label.isUserInteractionEnabled = false
            // 透明度交给 layer.opacity 动，不用 UIView.alpha（避免和 layer 动画抢同一个值）。
            label.alpha = 1
        }
        frontLabel.text = displayedText
        frontLabel.layer.opacity = 1
        backLabel.text = nil
        backLabel.layer.opacity = 0
        addSubview(frontLabel)
        addSubview(backLabel)
        // 不设语义内容尺寸，由约束/调用方决定宽高（组件只提供 intrinsicContentSize 供 Auto Layout 用）。
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    // MARK: 布局

    public override func layoutSubviews() {
        super.layoutSubviews()
        // 两层永远同样大小、同一位置：位移完全靠 layer.transform 完成，
        // 所以滚动过程中即使布局重算也不会把动画"拉回"到中间帧。
        frontLabel.frame = bounds
        backLabel.frame = bounds
    }

    public override var intrinsicContentSize: CGSize {
        // 滚动期间同时量新旧文案，取较大宽度：位数从 3 位变成 4 位时容器提前变宽，不会"跳一下"。
        let texts = [frontLabel, backLabel].compactMap(\.text).filter { !$0.isEmpty }
        guard !texts.isEmpty else {
            return CGSize(width: UIView.noIntrinsicMetric, height: ceil(font.lineHeight))
        }
        var width: CGFloat = 0
        var height: CGFloat = 0
        for text in texts {
            let measured = (text as NSString).size(withAttributes: [.font: font])
            width = max(width, ceil(measured.width))
            height = max(height, ceil(measured.height))
        }
        return CGSize(width: width, height: max(height, ceil(font.lineHeight)))
    }

    // MARK: 公开入口

    /// 设置数字（常用入口）。
    /// - Parameters:
    ///   - count: 新的数值。
    ///   - animated: 是否走滚轮动画（默认 true）。
    public func setCount(_ count: Int, animated: Bool = true) {
        self.count = count
        setText(format(count), animated: animated)
    }

    /// 直接设置文案（比如 "12.3万" 这种已经格式化好的）。
    public func setText(_ text: String, animated: Bool = true) {
        // 数据没变：连"看不见的动画"都没必要跑。
        guard text != displayedText else { return }
        guard animated,
              !TiebaReduceMotion.isEnabled,
              TiebaDecorationAnimationGate.shouldPlayDecorative,
              window != nil,
              bounds.width > 0, bounds.height > 0 else {
            commit(text)
            return
        }
        if isAnimating {
            // 连续快速变化（比如每秒十几次）：只记最后一个，等这一次滚完再滚。
            pendingText = text
            return
        }
        performRoll(to: text)
    }

    /// 立刻落到终值、取消进行中的滚动（页面复用 / 准备离屏时调用）。
    public func cancelRoll() {
        guard isAnimating else { return }
        let text = pendingText ?? displayedText
        pendingText = nil
        rollDelegate = nil
        isAnimating = false
        commit(text)
    }

    // MARK: 动画

    private func performRoll(to text: String) {
        isAnimating = true
        pendingText = nil
        // 本轮要展示的两张"牌"：正面 = 旧值，背面 = 新值。
        frontLabel.text = displayedText
        backLabel.text = text
        backLabel.layer.opacity = 0
        frontLabel.layer.opacity = 1
        // 宽度可能因位数变化而变，先让约束按"较大者"定一次尺寸。
        invalidateIntrinsicContentSize()
        layoutIfNeeded()

        // 兜底：布局被外部拆掉（宽度 0）时直接提交，别硬跑动画。
        guard bounds.height > 0, bounds.width > 0 else {
            commit(text)
            return
        }

        let height = bounds.height
        let spring = TiebaMotionSpec.snappySpring

        // 旧值：0 → -行高（向上滚出），同时淡出。
        let frontFrom = frontLabel.layer.presentation()?.transform ?? frontLabel.layer.transform
        let frontTo = CATransform3DMakeTranslation(0, -height, 0)
        TiebaLayerMotion.spring(
            frontLabel.layer,
            keyPath: "transform",
            from: NSValue(caTransform3D: frontFrom),
            to: NSValue(caTransform3D: frontTo),
            parameters: spring,
            key: Self.frontKey,
            frameRateHost: self
        )
        frontLabel.layer.transform = frontTo
        TiebaLayerMotion.crossfade(
            frontLabel.layer,
            keyPath: "opacity",
            from: NSNumber(value: frontLabel.layer.presentation()?.opacity ?? 1),
            to: NSNumber(value: 0),
            duration: spring.settlingDuration,
            key: Self.frontKey + ".fade"
        )
        frontLabel.layer.opacity = 0

        // 新值：+行高 → 0（从下方滚入），同时淡入。完成回调用它（组里只需要一个）。
        let backFrom = CATransform3DMakeTranslation(0, height, 0)
        backLabel.layer.transform = backFrom
        TiebaLayerMotion.spring(
            backLabel.layer,
            keyPath: "transform",
            from: NSValue(caTransform3D: backFrom),
            to: NSValue(caTransform3D: CATransform3DIdentity),
            parameters: spring,
            key: Self.backKey,
            frameRateHost: self
        )
        backLabel.layer.transform = CATransform3DIdentity

        let delegate = TiebaCountRollDelegate { [weak self] in
            self?.finishRoll(fallbackText: text)
        }
        rollDelegate = delegate
        TiebaLayerMotion.crossfade(
            backLabel.layer,
            keyPath: "opacity",
            from: NSNumber(value: 0),
            to: NSNumber(value: 1),
            duration: spring.settlingDuration,
            key: Self.backKey + ".fade",
            delegate: delegate
        )
        backLabel.layer.opacity = 1
    }

    private func finishRoll(fallbackText: String) {
        guard isAnimating else { return }
        // 先收下"动画期间又变了一次"的最新值，再落定本轮。
        let queued = pendingText
        commit(fallbackText)
        // 排队中的值：再滚一格（滚轮连续转两格的手感，比直接跳过去自然）。
        if let queued, queued != fallbackText, !TiebaReduceMotion.isEnabled {
            performRoll(to: queued)
        }
    }

    /// 一帧内把组件摆回"静止"形态：正面层显示最新文案，背面层复位。
    /// 同时清掉动画簿记（任何中断路径都走这里，保证 isAnimating 不会卡住）。
    private func commit(_ text: String) {
        isAnimating = false
        rollDelegate = nil
        pendingText = nil
        displayedText = text
        frontLabel.text = text
        backLabel.text = nil

        frontLabel.layer.removeAnimation(forKey: Self.frontKey)
        frontLabel.layer.removeAnimation(forKey: Self.frontKey + ".fade")
        backLabel.layer.removeAnimation(forKey: Self.backKey)
        backLabel.layer.removeAnimation(forKey: Self.backKey + ".fade")
        frontLabel.layer.transform = CATransform3DIdentity
        backLabel.layer.transform = CATransform3DIdentity
        frontLabel.layer.opacity = 1
        backLabel.layer.opacity = 0

        accessibilityLabel = text.isEmpty ? nil : text
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }
}

// MARK: - CAAnimationDelegate 适配

/// CAAnimationDelegate 是 nonisolated 的，回调发生在 CA 的提交线程；
/// 这里用 assumeIsolated 跳回主 actor（CA 的 completion 实际在主线程投递，模式与仓库既有写法一致）。
private final class TiebaCountRollDelegate: NSObject, CAAnimationDelegate, @unchecked Sendable {
    private let onStop: @MainActor () -> Void

    init(onStop: @escaping @MainActor () -> Void) {
        self.onStop = onStop
        super.init()
    }

    nonisolated func animationDidStop(_ anim: CAAnimation, finished flag: Bool) {
        // finished == false 也要提交：动画被打断时文案一样要落到新值，否则会出现"数字卡住"。
        MainActor.assumeIsolated {
            onStop()
        }
    }
}
