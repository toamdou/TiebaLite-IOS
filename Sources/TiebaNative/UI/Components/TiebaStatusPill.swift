// TiebaStatusPill.swift —— 全局顶部状态胶囊（M-A 新增组件）
//
// 📚 用途：全 App 通用的"一句话反馈"（发送失败 / 签到成功 / 网络提示…）。挂在 keyWindow 顶部安全区下沿，
//   出现 → 说清楚 → 1.8s 后自己走开，不挡内容、不需要用户点。
//   入场手感：玻璃胶囊先"弹"出来（scale 0.82→1 + y −10→0 的 Fluid 弹簧），
//   图标用 SF Symbols 的 .drawOn 现画（iOS 26+）/ 错误态再加 .wiggle（iOS 18+），
//   随后文案**横向展开**（scaleX 0.72→1 + 淡入）——三段错开约 0.1s，看起来是"图标画完、字跟上"。
//   收起：0.2s 轻缩（0.94）+ 淡出，比入场快——出场不该再吸引注意力。
//
// 硬约束（M-A 铁律）：
//   · 只走合成层：transform / opacity / CAShapeLayer / SF Symbols 动效；
//     **不在动画块里改约束**（胶囊尺寸在动画开始前一次算好，动画只动 transform）、不逐帧 draw、不加 layer.mask。
//   · Reduce Motion：跳过图标动效与"横向展开"，只做 0.15s 纯淡入淡出（位置/缩放一次到位）。
//   · 不引用 UI/Nodes 里可能被删除的僵尸符号（tooltip/confetti 等）：玻璃用
//     TiebaGlassContainerView.makeEffect()，图标用 TiebaSymbols.image(...)，都是稳定入口。
//
// 用法：
//   TiebaStatusPill.shared.show(message: "网络开小差了", style: .error)
//   TiebaStatusPill.shared.show(message: "签到成功", style: .success)
//   TiebaStatusPill.shared.show(message: "已复制", style: .info, in: viewController.view) // 指定宿主（可选）
//   TiebaStatusPill.shared.dismiss()                         // 手动提前收起
// 注意：全局单例，同一时刻只显示一条；连续 show 会更新文案并重新计时 1.8s。
import UIKit
import Symbols // UIImageView.addSymbolEffect + .drawOn / .wiggle 的 effect 类型（系统 Symbols 框架，iOS 17+）

@MainActor
public final class TiebaStatusPill {
    // MARK: 样式

    /// 三种语义。颜色/图标由组件内部按语义取，调用方不用传图。
    public enum Style: Sendable, Equatable {
        case error
        case success
        case info

        /// SF Symbol 名（drawOn / wiggle 都按它取图）。
        var symbolName: String {
            switch self {
            case .error: return "exclamationmark.circle.fill"
            case .success: return "checkmark.circle.fill"
            case .info: return "info.circle.fill"
            }
        }
    }

    // MARK: 单例

    public static let shared = TiebaStatusPill()

    /// 自动收起时间：1.8s（≈ 一眼看清 + 一个词的阅读时间；再长挡内容，再短读不完）。
    public static let autoHideDelay: TimeInterval = 1.8

    /// 当前是否有胶囊在屏幕上。
    public var isVisible: Bool { pillView.superview != nil }

    private let pillView = TiebaStatusPillView()
    private var autoHideWorkItem: DispatchWorkItem?

    private init() {}

    // MARK: 公开入口

    /// 弹一条状态（默认挂到当前 keyWindow 的顶部安全区下沿）。
    public func show(message: String, style: Style) {
        show(message: message, style: style, in: nil)
    }

    /// 弹一条状态，指定宿主视图（例如详情页的 `presenter.view`；nil = 当前 keyWindow）。
    public func show(message: String, style: Style, in host: UIView?) {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let container = host ?? Self.hostWindow() else {
            // 没有可挂的窗口（启动早期/测试环境）：直接丢弃，不崩、不排队。
            return
        }

        autoHideWorkItem?.cancel()
        autoHideWorkItem = nil

        let isNewlyAdded = pillView.superview !== container
        if isNewlyAdded {
            pillView.removeFromSuperview()
            container.addSubview(pillView)
        }

        // 尺寸在动画之前一次算好（动画块里绝不改约束/不触发布局）。
        pillView.configure(message: text, style: style)
        let fitted = pillView.fittingSize(in: container.bounds.width)
        let topInset = max(0, container.safeAreaInsets.top)
        pillView.frame = CGRect(
            x: floor((container.bounds.width - fitted.width) / 2.0),
            y: topInset + 8.0,
            width: fitted.width,
            height: fitted.height
        )
        pillView.setNeedsLayout()
        pillView.layoutIfNeeded()

        if isNewlyAdded {
            pillView.playEntrance()
        } else {
            pillView.playContentUpdate()
        }
        scheduleAutoHide()
    }

    /// 手动收起（提前隐藏 / 页面退出时清理）。
    public func dismiss(animated: Bool = true) {
        autoHideWorkItem?.cancel()
        autoHideWorkItem = nil
        guard pillView.superview != nil else { return }
        if animated {
            pillView.playDismiss { [weak self] in
                self?.pillView.removeFromSuperview()
            }
        } else {
            pillView.removeFromSuperview()
        }
    }

    // MARK: 私有

    private func scheduleAutoHide() {
        autoHideWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.dismiss(animated: true)
        }
        autoHideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.autoHideDelay, execute: item)
    }

    /// 找当前 keyWindow（前台活跃场景优先）。不依赖已废弃的 `UIApplication.keyWindow`，多场景安全。
    private static func hostWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let activeWindow = scenes.first(where: { $0.activationState == .foregroundActive })?
            .windows.first(where: \.isKeyWindow) {
            return activeWindow
        }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow)
    }
}

// MARK: - 胶囊视图

/// 真正的胶囊视图：内部手摆 frame（不用约束 → 动画期间绝不可能因约束变化触发重排）。
private final class TiebaStatusPillView: UIView {
    /// 玻璃底：每次换 style 用对应语义色重建（UIVisualEffectView 的 tint 只在创建时生效）。
    private var glassBackground = TiebaGlassContainerView.makeEffect(clear: true)
    private let iconView = UIImageView()
    private let titleLabel = UILabel()

    private var style: TiebaStatusPill.Style = .info
    /// 每次 configure 自增：收起动画完成时若已换代，就不再把自己从父视图上撤掉（防"新消息被旧回调吃掉"）。
    private var generation: Int = 0
    private var hasStartedEntrance = false

    private let contentInset: CGFloat = 14.0
    private let iconSize: CGFloat = 18.0
    private let iconSpacing: CGFloat = 8.0
    private let minimumHeight: CGFloat = 36.0

    // MARK: 初始化

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        backgroundColor = .clear
        isUserInteractionEnabled = false
        clipsToBounds = false

        // 与 TiebaPhotoBrowserPillView 同口径的悬浮阴影：看起来像"贴了块玻璃在上面"。
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 10.0
        layer.shadowOffset = CGSize(width: 0, height: 4)

        configureGlassBackground()

        iconView.contentMode = .scaleAspectFit
        iconView.isUserInteractionEnabled = false
        addSubview(iconView)

        titleLabel.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .systemFont(ofSize: 13.0, weight: .medium)
        )
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.textAlignment = .left
        titleLabel.isUserInteractionEnabled = false
        // 文案锚点提前到「左中」：横向展开（scaleX）时从图标右侧张开，而不是从中心缩。
        // 一次性设好，layoutSubviews 只改 bounds/position（动画期间改 anchorPoint 会打断进行中的 transform）。
        titleLabel.layer.anchorPoint = CGPoint(x: 0, y: 0.5)
        addSubview(titleLabel)
    }

    /// 按当前 style 重建玻璃底（旧的移除、新的插到最底层）。只在 show/configure 时发生，不在动画期间。
    private func configureGlassBackground() {
        let previous = glassBackground
        let tint = styleTintColor.withAlphaComponent(0.18)
        let next = TiebaGlassContainerView.makeEffect(tint: tint, clear: true)
        next.isUserInteractionEnabled = false
        next.clipsToBounds = true
        previous.removeFromSuperview()
        insertSubview(next, at: 0)
        glassBackground = next
        setNeedsLayout()
    }

    /// 语义色（放在主 actor 隔离的视图里，避免在嵌套 enum 里调 UIKit 颜色）。
    private var styleTintColor: UIColor {
        switch style {
        case .error: return .systemRed
        case .success: return .systemGreen
        case .info: return .systemBlue
        }
    }

    // MARK: 内容

    func configure(message: String, style: TiebaStatusPill.Style) {
        generation &+= 1
        hasStartedEntrance = false
        let styleChanged = self.style != style
        self.style = style
        titleLabel.text = message
        iconView.image = TiebaSymbols.image(style.symbolName, pointSize: 13.0, weight: .semibold)
        iconView.tintColor = styleTintColor
        if styleChanged {
            configureGlassBackground()
        }
    }

    /// 给定容器宽度，算出胶囊的目标尺寸（宽度不超过容器 − 32，高度按 Dynamic Type 撑）。
    func fittingSize(in containerWidth: CGFloat) -> CGSize {
        let maxWidth = max(minimumHeight, containerWidth - 32.0)
        let textMaxWidth = max(1, maxWidth - contentInset * 2.0 - iconSize - iconSpacing)
        let textSize = titleLabel.sizeThatFits(CGSize(width: textMaxWidth, height: .greatestFiniteMagnitude))
        let height = max(minimumHeight, ceil(textSize.height) + 12.0)
        let width = min(maxWidth, contentInset + iconSize + iconSpacing + ceil(textSize.width) + contentInset)
        return CGSize(width: max(width, height), height: height)
    }

    // MARK: 布局

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius = bounds.height / 2.0
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath

        glassBackground.frame = bounds
        glassBackground.layer.cornerRadius = radius
        glassBackground.layer.cornerCurve = .continuous

        let iconY = (bounds.height - iconSize) / 2.0
        iconView.frame = CGRect(x: contentInset, y: iconY, width: iconSize, height: iconSize)

        let labelX = iconView.frame.maxX + iconSpacing
        let labelWidth = max(0, bounds.width - labelX - contentInset)
        titleLabel.layer.bounds = CGRect(x: 0, y: 0, width: labelWidth, height: bounds.height)
        titleLabel.layer.position = CGPoint(x: labelX, y: bounds.height / 2.0)
    }

    // MARK: 动画

    /// 入场：玻璃胶囊 Fluid 弹簧弹出 → 0.1s 后图标 drawOn / wiggle → 文案横向展开。
    func playEntrance() {
        guard !hasStartedEntrance else { return }
        hasStartedEntrance = true
        // 起点（动画前一次性摆好，动画块里只改 transform / opacity）
        alpha = 0
        transform = CGAffineTransform(translationX: 0, y: -10).scaledBy(x: 0.82, y: 0.82)
        titleLabel.alpha = 0

        // Reduce Motion：TiebaMotionSpec 内部会把 motion 瞬间落位、fade 走 0.15s 交叉淡化。
        TiebaMotionSpec.animate(
            .fluid,
            motion: { [weak self] in
                self?.transform = .identity
            },
            fade: { [weak self] in
                self?.alpha = 1
            }
        )

        // 图标动效和文案展开比胶囊本体晚一档：0.1s ≈ 弹簧前半程，视觉上"袋子到了、东西才开始动"。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.revealContent()
        }
    }

    /// 已显示时更新文案：不重做开场，只把文案重新展开一次 + 重播图标动效。
    func playContentUpdate() {
        // 打断可能还在跑的收起动画：停掉 CA 动画后瞬间落位（不触发布局）。
        layer.removeAllAnimations()
        titleLabel.layer.removeAllAnimations()
        alpha = 1
        transform = .identity
        hasStartedEntrance = true
        revealContent()
    }

    /// 文案横向展开 + 图标 SF Symbols 动效。Reduce Motion 时全部瞬间落位。
    private func revealContent() {
        guard superview != nil else { return }
        let reduceMotion = TiebaReduceMotion.isEnabled
        if reduceMotion {
            titleLabel.alpha = 1
            titleLabel.transform = .identity
            return
        }
        titleLabel.alpha = 0
        titleLabel.transform = CGAffineTransform(scaleX: 0.72, y: 1.0)
        UIView.animate(
            withDuration: TiebaAnimationDuration.stateChange,
            delay: 0,
            options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
        ) {
            self.titleLabel.alpha = 1
            self.titleLabel.transform = .identity
        }
        applySymbolEffects()
    }

    /// SF Symbols 动效（系统用合成层渲染，不占主线程逐帧）：iOS 26 把图标"画"出来，错误态再抖两下。
    private func applySymbolEffects() {
        if #available(iOS 26.0, *) {
            iconView.addSymbolEffect(.drawOn, options: .nonRepeating, animated: true)
        }
        if style == .error {
            if #available(iOS 18.0, *) {
                iconView.addSymbolEffect(.wiggle, options: .repeat(.periodic(2)), animated: true)
            }
        }
    }

    /// 收起：0.2s 轻缩 + 淡出，结束后交给 completion（若期间没有新内容才真的移除）。
    func playDismiss(completion: @escaping () -> Void) {
        let startGeneration = generation
        // 清掉可能还在跑的 drawOn/wiggle，别让图标在淡出时继续动。
        iconView.removeAllSymbolEffects()
        TiebaMotionSpec.animate(
            .snappy,
            motion: { [weak self] in
                self?.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
            },
            fade: { [weak self] in
                self?.alpha = 0
            },
            completion: { [weak self] _ in
                guard let self else { return }
                // 期间来了新消息（generation 变了）：保留新胶囊，不做移除。
                guard self.generation == startGeneration else { return }
                self.transform = .identity
                self.alpha = 1
                self.titleLabel.alpha = 1
                completion()
            }
        )
    }
}
