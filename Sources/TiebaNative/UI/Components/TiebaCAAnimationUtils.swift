// TiebaCAAnimationUtils —— CAAnimation 工具（弹簧/缩放/位移动画）。
//
// 移植自上游 submodules/Display/Source/CAAnimationUtils.swift。
// 本仓改名：公开符号加本仓前缀，避免污染模块全局命名空间。
// 本仓改动：1) 移除上游对 ObjC 模块 UIKitRuntimeUtils 的依赖（本移植不引入该模块）；
//       2) 文件顶部内联上游 helper 的纯 Swift 等价实现（文件私有 + tieba 前缀）；
//       3) 2026-12 死代码清理：删除全仓 0 调用的公开入口（弹簧曲线两个常量、
//          CAAnimation.completion、animateKeyframes、springAnimation、
//          animateScaleX/Y、animateRotation、animateAnchorPoint、animateBounds、
//          animateWidth/Height、animateFrame、animateBoundsOrigin*Additive、
//          cancelAnimationsRecursive、UIView.tiebaSetHidden），以及只服务它们的
//          私有 helper（iOS 26 弹簧构造等）。存活调用点行为未改动。

import UIKit

// [移植] 上游 CAAnimationUtils.swift 依赖 ObjC 模块 UIKitRuntimeUtils。本移植不引入该
// 模块（上游 Display 模块只搬纯 UIKit/Swift 部分），因此把本文件用到的上游 helper
// 以文件私有的纯 Swift 等价实现内联在此。函数名统一加 tieba 前缀，避免与
// 其他目录可能提供的同名实现冲突。
// 保留映射：
//   * UIView.animationDurationFactor()   <- Display/Source/UIKitUtils.swift
//   * makeSpringBounceAnimation(_:_:_:)  <- UIKitUtils.m makeSpringBounceAnimationImpl
// （iOS 26 弹簧系与 makeSpringAnimation 只被已删的死分支使用，故一并移除。）
private func tiebaAnimationDurationFactor() -> Double {
    // [移植] 上游 UIKitRuntimeUtils/UIKitUtils.m：模拟器返回 UIAnimationDragCoefficient()
    // （私有符号，Swift 不可用），真机恒为 1.0。此处取真机语义。
    return 1.0
}

private func tiebaMakeSpringBounceAnimation(_ keyPath: String, _ initialVelocity: CGFloat, _ damping: CGFloat) -> CASpringAnimation {
    let springAnimation = CASpringAnimation(keyPath: keyPath)
    springAnimation.mass = 5.0
    springAnimation.stiffness = 900.0
    springAnimation.damping = damping
    // [移植] 上游先 dispatch_once 探测 CASpringAnimation 是否响应 setInitialVelocity:，
    // 现代 iOS 始终响应，这里直接使用。
    springAnimation.initialVelocity = initialVelocity
    springAnimation.duration = springAnimation.settlingDuration
    springAnimation.timingFunction = CAMediaTimingFunction(name: .linear)
    return springAnimation
}

@objc private class CALayerAnimationDelegate: NSObject, CAAnimationDelegate {
    private let keyPath: String?
    var completion: ((Bool) -> Void)?

    init(animation: CAAnimation, completion: ((Bool) -> Void)?) {
        if let animation = animation as? CABasicAnimation {
            self.keyPath = animation.keyPath
        } else {
            self.keyPath = nil
        }
        self.completion = completion

        super.init()
    }

    @objc func animationDidStop(_ anim: CAAnimation, finished flag: Bool) {
        if let anim = anim as? CABasicAnimation {
            if anim.keyPath != self.keyPath {
                return
            }
        }
        if let completion = self.completion {
            completion(flag)
            self.completion = nil
        }
    }
}

private func adjustFrameRate(animation: CAAnimation, layer: CALayer) {
    let maxFps = TiebaAnimationFrameRate.maximumFramesPerSecond(of: layer)
    guard maxFps > TiebaAnimationFrameRate.promotionThreshold else { return }
    // 统一走 TiebaAnimationFrameRate：从宿主视图所在屏幕取上限，并把
    // highFrameRateReason 与组内子动画一起写。纯 opacity 由该 API 自己拒绝。
    TiebaAnimationFrameRate.align(animation, maximumFramesPerSecond: maxFps)
}

public extension CALayer {
    func makeAnimation(from: Any?, to: Any, keyPath: String, timingFunction: String, duration: Double, delay: Double = 0.0, mediaTimingFunction: CAMediaTimingFunction? = nil, removeOnCompletion: Bool = true, additive: Bool = false, completion: ((Bool) -> Void)? = nil) -> CAAnimation {
        let k = Float(tiebaAnimationDurationFactor())
        var speed: Float = 1.0
        if k != 0 && k != 1 {
            speed = Float(1.0) / k
        }

        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        if let mediaTimingFunction = mediaTimingFunction {
            animation.timingFunction = mediaTimingFunction
        } else {
            switch timingFunction {
            case CAMediaTimingFunctionName.linear.rawValue, CAMediaTimingFunctionName.easeIn.rawValue, CAMediaTimingFunctionName.easeOut.rawValue, CAMediaTimingFunctionName.easeInEaseOut.rawValue, CAMediaTimingFunctionName.default.rawValue:
                animation.timingFunction = CAMediaTimingFunction(name: CAMediaTimingFunctionName(rawValue: timingFunction))
            default:
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            }
        }
        animation.isRemovedOnCompletion = removeOnCompletion
        animation.fillMode = .forwards
        animation.speed = speed
        animation.isAdditive = additive
        if let completion = completion {
            animation.delegate = CALayerAnimationDelegate(animation: animation, completion: completion)
        }

        if !delay.isZero {
            animation.beginTime = self.convertTime(CACurrentMediaTime(), from: nil) + delay * tiebaAnimationDurationFactor()
            animation.fillMode = .both
        }

        adjustFrameRate(animation: animation, layer: self)

        return animation
    }

    func animate(from: Any?, to: Any, keyPath: String, timingFunction: String, duration: Double, delay: Double = 0.0, mediaTimingFunction: CAMediaTimingFunction? = nil, removeOnCompletion: Bool = true, additive: Bool = false, completion: ((Bool) -> Void)? = nil, key: String? = nil) {
        let animation = self.makeAnimation(from: from, to: to, keyPath: keyPath, timingFunction: timingFunction, duration: duration, delay: delay, mediaTimingFunction: mediaTimingFunction, removeOnCompletion: removeOnCompletion, additive: additive, completion: completion)
        self.add(animation, forKey: key ?? (additive ? nil : keyPath))
    }

    func animateSpring(from: Any, to: Any, keyPath: String, duration: Double, delay: Double = 0.0, initialVelocity: CGFloat = 0.0, stiffness: CGFloat = 900.0, damping: CGFloat = 88.0, removeOnCompletion: Bool = true, additive: Bool = false, completion: ((Bool) -> Void)? = nil, key: String? = nil) {
        let animation = tiebaMakeSpringBounceAnimation(keyPath, initialVelocity, damping)
        animation.stiffness = stiffness
        animation.fromValue = from
        animation.toValue = to
        animation.isRemovedOnCompletion = removeOnCompletion
        animation.fillMode = .forwards
        if let completion = completion {
            animation.delegate = CALayerAnimationDelegate(animation: animation, completion: completion)
        }

        let k = Float(tiebaAnimationDurationFactor())
        var speed: Float = 1.0
        if k != 0 && k != 1 {
            speed = Float(1.0) / k
        }

        if !delay.isZero {
            animation.beginTime = self.convertTime(CACurrentMediaTime(), from: nil) + delay * tiebaAnimationDurationFactor()
            animation.fillMode = .both
        }

        animation.speed = speed * Float(animation.duration / duration)
        animation.isAdditive = additive

        adjustFrameRate(animation: animation, layer: self)

        self.add(animation, forKey: additive ? key : (key ?? keyPath))
    }

    func animateAlpha(from: CGFloat, to: CGFloat, duration: Double, delay: Double = 0.0, timingFunction: String = CAMediaTimingFunctionName.easeInEaseOut.rawValue, mediaTimingFunction: CAMediaTimingFunction? = nil, removeOnCompletion: Bool = true, completion: ((Bool) -> ())? = nil) {
        self.animate(from: NSNumber(value: Float(from)), to: NSNumber(value: Float(to)), keyPath: "opacity", timingFunction: timingFunction, duration: duration, delay: delay, mediaTimingFunction: mediaTimingFunction, removeOnCompletion: removeOnCompletion, completion: completion)
    }

    func animateScale(from: CGFloat, to: CGFloat, duration: Double, delay: Double = 0.0, timingFunction: String = CAMediaTimingFunctionName.easeInEaseOut.rawValue, mediaTimingFunction: CAMediaTimingFunction? = nil, removeOnCompletion: Bool = true, additive: Bool = false, completion: ((Bool) -> Void)? = nil) {
        self.animate(from: NSNumber(value: Float(from)), to: NSNumber(value: Float(to)), keyPath: "transform.scale", timingFunction: timingFunction, duration: duration, delay: delay, mediaTimingFunction: mediaTimingFunction, removeOnCompletion: removeOnCompletion, additive: additive, completion: completion)
    }

    func animatePosition(from: CGPoint, to: CGPoint, duration: Double, delay: Double = 0.0, timingFunction: String = CAMediaTimingFunctionName.easeInEaseOut.rawValue, mediaTimingFunction: CAMediaTimingFunction? = nil, removeOnCompletion: Bool = true, additive: Bool = false, force: Bool = false, completion: ((Bool) -> Void)? = nil) {
        if from == to && !force {
            if let completion = completion {
                completion(true)
            }
            return
        }
        self.animate(from: NSValue(cgPoint: from), to: NSValue(cgPoint: to), keyPath: "position", timingFunction: timingFunction, duration: duration, delay: delay, mediaTimingFunction: mediaTimingFunction, removeOnCompletion: removeOnCompletion, additive: additive, completion: completion)
    }
}
