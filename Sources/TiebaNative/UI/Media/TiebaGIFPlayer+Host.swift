// TiebaGIFPlayer 视图宿主（S3 千行拆分：从 TiebaGIFPlayer.swift 逐字搬出，纯搬运）。
// 职责：TiebaGIFImageView（自带播放器的 UIImageView，让"播放器↔视图"由类型保证）+
//       UIView.tiebaIsVisibleInWindow / tiebaVisibleFractionInWindow（真实可见比例，
//       播放器可见性调度与图片请求优先级共用）。
// 说明：独立顶层类型/扩展，非 TiebaGIFPlayer 的 extension。

import UIKit

// MARK: - 视图宿主（Gifu 的 GIFImageView 替代品）

/// 一个自带播放器的 UIImageView。存在的意义只有一个：**让"哪个播放器对应哪个视图"这件事
/// 由类型保证**，调用方不必自己维护一对并行数组/字典（列表行里那种"视图与播放器错位"的 bug 极难查）。
///
/// 只有持有动画源时才在窗口/布局变化时向 TiebaGIFVisibilityCenter 发合并刷新；静态图片
/// 实例不产生任何轮询或登记。
final class TiebaGIFImageView: UIImageView {
    let gifPlayer = TiebaGIFPlayer()

    /// 复用/换图时调它：停表 + 释放帧缓存 + 清空当前图（对齐 Gifu 的 prepareForReuse 用法）。
    func prepareForGIFReuse() {
        self.gifPlayer.recycle()
        self.image = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        notifyVisibilityIfNeeded()
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        notifyVisibilityIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        notifyVisibilityIfNeeded()
    }

    override var bounds: CGRect {
        didSet {
            if bounds != oldValue {
                notifyVisibilityIfNeeded()
            }
        }
    }

    private func notifyVisibilityIfNeeded() {
        guard gifPlayer.hasActiveSource else { return }
        TiebaGIFVisibilityCenter.shared.noteViewportChanged()
    }
}

extension UIView {
    /// 视图是否还在屏幕上（与宿主窗口/裁剪区域求交，按真实可见比例 > 0 判定）。
    ///
    /// 为什么不用 `window != nil`：滚出可视区的 cell 仍在窗口里（只是 frame 在可视区外），
    /// 而预取趟里建出来、还没上屏的 cell 也照样在窗口里 —— 只有求交能同时覆盖这两种。
    /// 尺寸还没布局（≤1pt）时按"在屏"处理：那种时刻的播放/取图请求本就不该被离屏逻辑吃掉。
    ///
    /// 两个消费方：TiebaGIFPlayer（可见性调度）与 tiebaGIFRequestPriority
    ///（离屏的动图档请求降一档优先级，见 TiebaPostRowInline）。
    var tiebaIsVisibleInWindow: Bool {
        return self.tiebaVisibleFractionInWindow > 0
    }

    /// 媒体视图被所有祖先/窗口裁剪后的真实可见比例（0...1）。
    ///
    /// 审计 §5.3：除当前视图隐藏/未挂窗外，还要考虑祖先隐藏、alpha 为 0、滚动容器（横向图片带/
    /// 缩放容器/列表）与 Tab/覆盖层/窗口 bounds 的裁剪，以及只剩几像素的细条。
    /// 未完成布局（自身 bounds ≤ 1pt）但已挂窗且祖先链可见时返回 1（保留原请求优先级/起播宽容）。
    var tiebaVisibleFractionInWindow: CGFloat {
        guard !self.isHidden, self.alpha > 0.01 else { return 0 }
        guard let window = self.window else { return 0 }
        if window.isHidden || window.alpha <= 0.01 { return 0 }

        let ownBounds = self.bounds
        // 尺寸还没布局：沿用旧语义按“完全可见”处理，避免预取/首帧请求被误降级。
        guard ownBounds.width > 1, ownBounds.height > 1 else {
            return self.tiebaAncestorVisibilityChainAllowsDisplay(window: window) ? 1 : 0
        }

        // 以窗口坐标系里视图的“实际显示矩形”面积为分母（含缩放/变换），避免图片浏览器
        // 缩放态用未变换 bounds 面积导致可见比例失真。
        let displayedRect = self.convert(ownBounds, to: window)
        guard !displayedRect.isNull, !displayedRect.isEmpty else { return 0 }
        let totalArea = displayedRect.width * displayedRect.height
        guard totalArea > 0, totalArea.isFinite else { return 0 }

        // 从窗口 bounds 开始，逐层与所有祖先的 bounds 求交（隐藏/alpha 为 0 直接不可见）。
        var visibleRect = displayedRect.intersection(window.bounds)
        guard !visibleRect.isNull, !visibleRect.isEmpty else { return 0 }

        var ancestor: UIView? = self.superview
        while let view = ancestor {
            if view.isHidden || view.alpha <= 0.01 { return 0 }
            // 所有祖先都参与裁剪：scrollView/横向图片带/缩放容器/Tab/覆盖页/窗口 bounds
            // 在窗口坐标系里与当前可见矩形求交。典型媒体视图都被约束在祖先 bounds 内，
            // 这样能覆盖“只剩几像素可见/被完全盖住”的场景。
            let ancestorBoundsInWindow = view.convert(view.bounds, to: window)
            if ancestorBoundsInWindow.isNull || ancestorBoundsInWindow.isEmpty {
                return 0
            }
            visibleRect = visibleRect.intersection(ancestorBoundsInWindow)
            guard !visibleRect.isNull, !visibleRect.isEmpty else { return 0 }
            ancestor = view.superview
        }

        let fraction = (visibleRect.width * visibleRect.height) / totalArea
        guard fraction.isFinite else { return 0 }
        return min(max(fraction, 0), 1)
    }

    /// 未布局视图的祖先链可见性检查：自身及所有祖先未隐藏、alpha > 0，且窗口未隐藏。
    private func tiebaAncestorVisibilityChainAllowsDisplay(window: UIWindow) -> Bool {
        if window.isHidden || window.alpha <= 0.01 { return false }
        var node: UIView? = self
        while let view = node {
            if view.isHidden || view.alpha <= 0.01 { return false }
            node = view.superview
        }
        return true
    }
}
