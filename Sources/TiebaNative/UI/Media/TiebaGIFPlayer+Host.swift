// TiebaGIFPlayer 视图宿主（S3 千行拆分：从 TiebaGIFPlayer.swift 逐字搬出，纯搬运）。
// 职责：TiebaGIFImageView（自带播放器的 UIImageView，让"播放器↔视图"由类型保证）+
//       UIView.tiebaIsVisibleInWindow（离屏判定，播放器与图片请求优先级共用）。
// 说明：独立顶层类型/扩展，非 TiebaGIFPlayer 的 extension。

import UIKit

// MARK: - 视图宿主（Gifu 的 GIFImageView 替代品）

/// 一个自带播放器的 UIImageView。存在的意义只有一个：**让"哪个播放器对应哪个视图"这件事
/// 由类型保证**，调用方不必自己维护一对并行数组/字典（列表行里那种"视图与播放器错位"的 bug 极难查）。
final class TiebaGIFImageView: UIImageView {
    let gifPlayer = TiebaGIFPlayer()

    /// 复用/换图时调它：停表 + 释放帧缓存 + 清空当前图（对齐 Gifu 的 prepareForReuse 用法）。
    func prepareForGIFReuse() {
        self.gifPlayer.recycle()
        self.image = nil
    }
}

extension UIView {
    /// 视图是否还在屏幕上（与宿主窗口求交）。
    ///
    /// 为什么不用 `window != nil`：滚出可视区的 cell 仍在窗口里（只是 frame 在可视区外），
    /// 而预取趟里建出来、还没上屏的 cell 也照样在窗口里 —— 只有求交能同时覆盖这两种。
    /// 尺寸还没布局（≤1pt）时按"在屏"处理：那种时刻的播放/取图请求本就不该被离屏逻辑吃掉。
    ///
    /// 两个消费方：TiebaGIFPlayer（离屏停解帧 + 放帧缓存）与 tiebaGIFRequestPriority
    ///（离屏的动图档请求降一档优先级，见 TiebaPostRowInline）。
    var tiebaIsVisibleInWindow: Bool {
        guard !self.isHidden else { return false }
        // 未挂窗的预取/离屏视图直接判不可见；「尺寸还没布局」的宽容只给已挂窗视图，
        // 否则零尺寸且不在任何窗口里的视图会被误判可见（GIF 轮询/请求优先级虚高）。
        guard let window = self.window else { return false }
        guard self.bounds.width > 1, self.bounds.height > 1 else { return true }
        return self.convert(self.bounds, to: window).intersects(window.bounds)
    }
}
