// 移植自上游 submodules/Display/Source/Font.swift（上游 352 行）
//
// 【权衡（判据三问）】① 性能：字体解析要过 UIFontDescriptor（几十微秒级），本件按
//   「size_weight_traits」缓存实例，重复取用零解析成本 —— 本仓行字体一天要取上万次；
//   ② 简洁：把散落的 UIFont.systemFont / descriptor 拼装收成一处；③ 能力：系统给的是
//   描述符拼装原语，不给"字重 × 特性"的组合入口与缓存。⇒ 保留（不按"系统更优"删）。
//
// 改动（逐条编号，均相对上游）：
//   1. 公开类型 Font → TiebaFont，改用 enum 命名空间（本仓 TiebaSimpleText / TiebaDrawingMetrics 同款）。
//   2. 缓存从 pthread_rwlock_t 换成 TiebaMutex<[String: UIFont]>（TiebaMutex shim：iOS 18 的 Synchronization.Mutex 在 iOS 17 不可用，见 Core/TiebaMutex.swift）：上游那个
//      private final class Cache 在 Swift 6 下是"非 Sendable 类型的 static let"，直接搬会报并发错误；
//      本仓统一写法就是 TiebaMutex<State>，这样也不必用 nonisolated(unsafe) / @unchecked Sendable 绕。
//   3. Traits / Weight 补 Sendable（字体参数要跨隔离域传给后台测量线程）。
//   4. FeatureKey 的旧名（iOS 15 废弃，且新旧名字语义相反）换成 .type / .selector。
//   5. 2026-12 死代码清理：删除零调用方的字重便捷函数、Design / Width / italic、
//      NSAttributedString 便捷 init 与 scaled(size:...)；只保留 with / tabular /
//      monospacedDigit / clearCache。
//   6. 全部 API nonisolated：字体解析 + 锁缓存，后台测量路径也要能调。

import Foundation
import UIKit

public enum TiebaFont {
    public struct Traits: OptionSet, Sendable {
        public var rawValue: Int32
        
        public init(rawValue: Int32) {
            self.rawValue = rawValue
        }
        
        public init() {
            self.rawValue = 0
        }
        
        public static let monospacedNumbers = Traits(rawValue: 1 << 1)
    }
    
    public enum Weight: Sendable {
        case regular
        case medium
        case semibold
        
        var weight: UIFont.Weight {
            switch self {
                case .medium:
                    return .medium
                case .semibold:
                    return .semibold
                default:
                    return .regular
            }
        }
        
        var key: String {
            switch self {
            case .regular:
                return "regular"
            case .medium:
                return "medium"
            case .semibold:
                return "semibold"
            }
        }
    }
    
    /// 描述符缓存（上游用 pthread_rwlock_t + 字典）。
    /// 这里换成本仓统一写法 TiebaMutex<[String: UIFont]>（TiebaMutex shim：iOS 18 的 Synchronization.Mutex 在 iOS 17 不可用，见 Core/TiebaMutex.swift）：
    /// UIFont 不可变、线程安全，锁只保护字典；后台测量线程会并发问字体（本仓测量在后台跑）。
    private static let cache = TiebaMutex<[String: UIFont]>([:])

    /// 上游 Font.with(size:design:weight:width:traits:)（只保留 iOS 13+ 路径）。
    ///
    /// 字重 × 特性组合：缓存键把字重 + traits + 字号全拼进去 —— 任一维不同就是另一种字体，键少了会串味。
    public static func with(size: CGFloat, weight: Weight = .regular, traits: Traits = []) -> UIFont {
        let key = "\(size)_\(weight.key)_\(traits.rawValue)"

        if let cachedFont = self.cache.withLock({ $0[key] }) {
            return cachedFont
        }

        let descriptor = UIFont.systemFont(ofSize: size).fontDescriptor

        var updatedDescriptor: UIFontDescriptor? = descriptor
        if traits.contains(.monospacedNumbers) {
            // 等宽数字必须走 featureSettings：kNumberSpacingType + kMonospacedNumbersSelector
            //（见文件头改动 4：键名用 iOS 15 起的 .type / .selector，旧名语义相反且已废弃）。
            updatedDescriptor = updatedDescriptor?.addingAttributes([
                UIFontDescriptor.AttributeName.featureSettings: [
                    [UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
                     UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector]
                ]
            ])
        }
        if weight != .regular {
            updatedDescriptor = updatedDescriptor?.addingAttributes([
                UIFontDescriptor.AttributeName.traits: [UIFontDescriptor.TraitKey.weight: weight.weight]
            ])
        }

        let font: UIFont
        if let updatedDescriptor {
            font = UIFont(descriptor: updatedDescriptor, size: size)
        } else {
            font = UIFont(descriptor: descriptor, size: size)
        }

        self.cache.withLock { $0[key] = font }
        return font
    }
}

public extension TiebaFont {
    /// 等宽数字字体（Tabular Figures）：楼层号 / 回复数 / 点赞数 / 时间 / 等级等
    /// 数字列纵向对齐，数字变动不左右抖动（iOS 27 高密度目标规范 §3）。
    ///
    /// `textStyle` 非 nil 时再走 `UIFontMetrics.scaledFont(for:)`（随系统 Dynamic Type 缩放）；
    /// 缺省 nil = 精确字号，与既有调用点逐点一致。
    static func monospacedDigit(
        size: CGFloat,
        weight: UIFont.Weight = .regular,
        textStyle: UIFont.TextStyle? = nil
    ) -> UIFont {
        let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        guard let textStyle else { return font }
        return UIFontMetrics(forTextStyle: textStyle).scaledFont(for: font)
    }

    /// 把**任意既有字体**转成等宽数字版：保留字族/字号/字重，只把数字换成 Tabular Figures
    ///（`kNumberSpacingType + kMonospacedNumbersSelector`）。
    ///
    /// 与 `monospacedDigit(size:)` 的分工：那个从系统字体造字，给"还没定字体"的入口（如角标）；
    /// 本方法给**已经在用 TiebaSimpleText 可缩放字体**的调用点"只换数字宽度"（表单版本号/
    /// 计数、导航栏时间），不重建字号链，也不重复乘一次 Dynamic Type。
    static func tabular(_ font: UIFont) -> UIFont {
        let key = "tabular:\(font.fontName):\(font.pointSize):\(font.fontDescriptor.symbolicTraits.rawValue)"
        if let cached = self.cache.withLock({ $0[key] }) {
            return cached
        }
        let descriptor = font.fontDescriptor.addingAttributes([
            UIFontDescriptor.AttributeName.featureSettings: [
                [UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
                 UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector]
            ]
        ])
        let result = UIFont(descriptor: descriptor, size: font.pointSize)
        self.cache.withLock { $0[key] = result }
        return result
    }

    /// 清空字体描述符缓存（内存告警回调调用；UIFont 不可变，丢缓存后按需重建即可）。
    static func clearCache() {
        cache.withLock { $0.removeAll(keepingCapacity: false) }
    }
}
