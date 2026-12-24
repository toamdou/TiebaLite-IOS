// TiebaUIKitUtils —— UIKit 工具集（保留仍在使用的几何工具）。
//
// 移植自上游 submodules/Display/Source/UIKitUtils.swift。
// 2026-12 死代码清理：零调用方的颜色代数 / 视图与图层快照 / 调试 dump /
// 像素对齐 / CGRect 四角 / CGPoint.offsetBy 等扩展已删除，只保留：
//   · CGSize.fitted(_:)            —— UI/Media/TiebaShareSheet.swift
//   · tiebaViewIsAlreadyAtFrame    —— TiebaKindListView / TiebaKindListParts / TiebaAnimatedCountLabel

import UIKit

public extension CGSize {
    nonisolated func fitted(_ size: CGSize) -> CGSize {
        var fittedSize = self
        if fittedSize.width > size.width {
            fittedSize = CGSize(width: size.width, height: floor((fittedSize.height * size.width / max(fittedSize.width, 1.0))))
        }
        if fittedSize.height > size.height {
            fittedSize = CGSize(width: floor((fittedSize.width * size.height / max(fittedSize.height, 1.0))), height: size.height)
        }
        return fittedSize
    }
}

// [迁移] 原 UI/Transition/TiebaContainedViewLayoutTransition.swift 的视图侧「是否已在目标 frame」判据。
// 三件套（TiebaContainedViewLayoutTransition 等）已删除，但该自由函数仍被
// TiebaKindListView / TiebaKindListParts / TiebaAnimatedCountLabel 复用，故按原样迁到这里，语义不变。
/// 「这个视图是否已经在目标 frame 上」——比 `view.frame.equalTo(frame)` 稳的一版。
///
/// `view.frame` 的 setter 在 identity transform 下只写两个存储量：`center` 与
/// `bounds.size`。所以「有没有变」应当直接比这两个值 —— 比 `view.frame != target`
/// 少一次 `center ± size/2` 的浮点往返，也就不会因为半像素抖动而每帧重设一次 frame。
///
/// 重设 frame 的代价不只是赋值本身：它会触发 `setNeedsLayout`，在 `layoutSubviews`
/// 里做这件事就是**布局循环**（本次扫描在 3 个 cell 与 1 个列表宿主上发现同一写法）。
@MainActor
func tiebaViewIsAlreadyAtFrame(_ view: UIView, _ frame: CGRect) -> Bool {
    guard CATransform3DIsIdentity(view.layer.transform) else {
        return view.frame.equalTo(frame)
    }
    guard view.bounds.origin == .zero else {
        return view.frame.equalTo(frame)
    }
    let anchor = view.layer.anchorPoint
    let expectedCenter = CGPoint(
        x: frame.origin.x + anchor.x * frame.size.width,
        y: frame.origin.y + anchor.y * frame.size.height
    )
    return view.center == expectedCenter && view.bounds.size == frame.size
}
