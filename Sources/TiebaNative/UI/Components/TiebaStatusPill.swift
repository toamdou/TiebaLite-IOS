// 只展示状态，不触发业务触觉。需要重试的操作由原页面保留入口。
import UIKit

@MainActor
public final class TiebaStatusPill {
    // MARK: 样式

    /// 三种语义。颜色/图标由组件内部按语义取，调用方不用传图。
    public enum Style: Sendable, Equatable {
        case error
        case success
        case info

        /// SF Symbol 名。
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

    private var generation = 0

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

        generation &+= 1
        let token = generation
        if pillView.superview !== container {
            pillView.removeFromSuperview()
            container.addSubview(pillView)
        }
        pillView.layer.removeAnimation(forKey: "opacity")
        UIView.performWithoutAnimation {
            pillView.alpha = 1
            pillView.configure(message: text, style: style)
            pillView.fitToHost()
        }
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token else { return }
            self.dismiss()
        }
        autoHideWorkItem = item
        let needsReadingTime = UIAccessibility.isVoiceOverRunning
            || pillView.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let minimum = needsReadingTime ? 5.0 : (style == .error ? 3.5 : Self.autoHideDelay)
        let delay = max(minimum, min(12, Double(text.count) * 0.25))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    public func dismiss(animated: Bool = true) {
        autoHideWorkItem?.cancel()
        autoHideWorkItem = nil
        generation &+= 1
        let token = generation
        guard pillView.superview != nil else { return }
        guard animated, TiebaMotionWiring.allowsDecorativeMotion else {
            pillView.removeFromSuperview()
            return
        }
        TiebaReduceMotion.crossfade(animations: { [weak self] in
            self?.pillView.alpha = 0
        }, completion: { [weak self] _ in
            guard let self, self.generation == token else { return }
            self.pillView.removeFromSuperview()
        })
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
    /// 提示胶囊底板（常驻复用，换语义只改色；经典中性表面 + 6pt 圆角，无玻璃/阴影）。
    private let backgroundView = UIView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()

    private var style: TiebaStatusPill.Style = .info
    /// 触感表面装配缓存键：layout 频繁触发时只在尺寸/圆角/主题/缩放/降透明真变时重算。
    private struct SurfaceKey: Equatable {
        let size: CGSize
        let cornerRadius: CGFloat
        let userInterfaceStyle: UIUserInterfaceStyle
        let displayScale: CGFloat
        let reduceTransparency: Bool
    }
    private var lastSurfaceKey: SurfaceKey?

    private let contentInset: CGFloat = 14.0
    private let iconSize: CGFloat = 18.0
    private let iconSpacing: CGFloat = 8.0
    private let minimumHeight: CGFloat = 36.0
    private var styleRegistration: UITraitChangeRegistration?

    // MARK: 初始化

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func setUp() {
        backgroundColor = .clear
        isUserInteractionEnabled = false
        clipsToBounds = false
        // 整条胶囊作为 VoiceOver 一个可访问单元：文案 = 消息内容。
        isAccessibilityElement = true
        accessibilityTraits = .staticText

        backgroundView.isUserInteractionEnabled = false
        backgroundView.layer.cornerCurve = .continuous
        insertSubview(backgroundView, at: 0)
        configureBackground()

        iconView.contentMode = .scaleAspectFit
        iconView.isUserInteractionEnabled = false
        iconView.isAccessibilityElement = false
        addSubview(iconView)

        titleLabel.font = TiebaSimpleText.font(
            size: TiebaDesignSystem.Typography.footnote, weight: .medium
        )
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        // 大字号/长错误文案换行完整展示（高度由 fittingSize 按换行结果计算）。
        titleLabel.numberOfLines = 0
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.textAlignment = .left
        titleLabel.isUserInteractionEnabled = false
        titleLabel.isAccessibilityElement = false
        addSubview(titleLabel)

        // 明暗/缩放/降透明变化时重算表面（缓存键命中则跳过）。
        styleRegistration = registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitDisplayScale.self,
            UITraitAccessibilityContrast.self,
            UITraitPreferredContentSizeCategory.self,
        ]) { (view: TiebaStatusPillView, _: UITraitCollection) in
            view.configureBackground(force: true)
            view.fitToHost()
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleReduceTransparencyChange),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
            object: nil
        )
    }

    @objc private func handleReduceTransparencyChange() {
        configureBackground(force: true)
    }

    /// 更新提示胶囊表面（elevated 语义底 + 1px 细边框 + 6pt 连续圆角，无玻璃/阴影）。
    /// 缓存上次 bounds/trait：相同输入直接跳过（layoutSubviews 每趟都会调）。
    private func configureBackground(force: Bool = false) {
        let radius = TiebaDesignSystem.Radius.micro
        let key = SurfaceKey(
            size: bounds.size,
            cornerRadius: radius,
            userInterfaceStyle: traitCollection.userInterfaceStyle,
            displayScale: traitCollection.displayScale,
            reduceTransparency: UIAccessibility.isReduceTransparencyEnabled
        )
        guard force || key != lastSurfaceKey else { return }
        lastSurfaceKey = key
        let traits = traitCollection
        backgroundView.backgroundColor = TiebaDesignSystem.Surface.color(.primary)
        backgroundView.layer.cornerRadius = radius
        backgroundView.layer.cornerCurve = .continuous
        backgroundView.layer.borderWidth = TiebaDesignSystem.Surface.borderWidth(
            displayScale: traits.displayScale
        )
        backgroundView.layer.borderColor = (traits.accessibilityContrast == .high
            ? UIColor.label : TiebaDesignSystem.Surface.borderColor())
            .resolvedColor(with: traits)
            .cgColor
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
        self.style = style
        titleLabel.text = message
        accessibilityLabel = message
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: message)
        }
        iconView.image = TiebaSymbols.image(style.symbolName, pointSize: 13.0, weight: .semibold)
        iconView.tintColor = styleTintColor
    }

    func fitToHost() {
        guard let host = superview else { return }
        let safe = host.bounds.inset(by: host.safeAreaInsets)
        let size = fittingSize(in: safe.width)
        frame = CGRect(x: floor(safe.midX - size.width / 2), y: safe.minY + 8,
                       width: size.width, height: size.height)
        setNeedsLayout()
        layoutIfNeeded()
    }

    /// 给定容器宽度，算出胶囊的目标尺寸（宽度不超过容器 − 32，高度按 Dynamic Type 撑）。
    func fittingSize(in containerWidth: CGFloat) -> CGSize {
        let maxWidth = max(minimumHeight, containerWidth - 32.0)
        let textMaxWidth = max(1, maxWidth - contentInset * 2.0 - iconSize - iconSpacing)
        let textSize = titleLabel.sizeThatFits(CGSize(width: textMaxWidth, height: .greatestFiniteMagnitude))
        let height = max(minimumHeight, ceil(textSize.height) + 12.0)
        let width = min(maxWidth, contentInset + iconSize + iconSpacing + ceil(textSize.width) + contentInset)
        return CGSize(width: width, height: height)
    }

    // MARK: 布局

    override func layoutSubviews() {
        super.layoutSubviews()
        backgroundView.frame = bounds
        configureBackground()

        let iconY = (bounds.height - iconSize) / 2.0
        iconView.frame = CGRect(x: contentInset, y: iconY, width: iconSize, height: iconSize)

        let labelX = iconView.frame.maxX + iconSpacing
        let labelWidth = max(0, bounds.width - labelX - contentInset)
        titleLabel.frame = CGRect(x: labelX, y: 0, width: labelWidth, height: bounds.height)
    }
}
