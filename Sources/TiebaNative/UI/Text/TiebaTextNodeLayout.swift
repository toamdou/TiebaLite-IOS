// 移植自上游: submodules/Display/Source/TextNode.swift（上游 2989 行）与本仓同源的
// submodules/Display/Source/SubstringSearch.swift。
//
// 本文件 = 文本坐标系的"数据模型"：一次排版的完整结果（每行活 CTLine + frame + ascent/descent + NSRange +
// isRTL、下划线/删除线/附件矩形）以及基于它的命中测试与矩形查询。
// 排版算法与绘制在 TiebaTextNodeRenderer.swift（对应上游 :1205-2854 的静态实现），
// UIView 外壳在 TiebaTextView.swift（对应上游 :2856-2989）。三者合起来替代上游单个 TextNode.swift。
//
// 改动清单（逐条对应上游行号）：
//  1) [丢弃 ASDisplayNode 外壳] 上游 open class TextNode(:1205-2854, ASDisplayNode 子类)不搬；其中与视图无关的
//     排版/测量/绘制静态实现原样搬到 TiebaTextNode 命名空间。public protocol TextNodeProtocol(:1199) 继承
//     ASDisplayNode，无法保留。TextAccessibilityOverlayNode(:1088) 依赖 AccessibilityAreaNode + ASDisplayNode，
//     本仓无对应物，未搬（它的职责是给链接做无障碍元素，等无障碍层落地再补）。
//  2) [改名] 公开类型统一加 Tieba 前缀，避免与系统/本仓重名（铁律 6）：
//     TextRangeRectEdge → TiebaTextRangeRectEdge、
//     TextVerticalAlignment → TiebaTextVerticalAlignment、TextNodeLayoutArguments → TiebaTextNodeLayoutArguments、
//     TextNodeLayout → TiebaTextNodeLayout；内部类型 TextNodeLine / TextNodeStrikethrough /
//     TextNodeAttachment 同样加 Tieba 前缀。
//  3) [可见性] 上游把整套类型放在同一文件里，用 private/fileprivate 收敛；本模块按职责拆成 3 个文件，
//     故改为 internal（默认）——类型名都已带 Tieba 前缀，不会与本仓其他文件重名。
//  4) [删除未使用常量] 上游顶部 quoteIcon(:9) / codeIcon(:13) 走 AppBundle 的 UIImage(bundleImageName:)，
//     本仓没有 上游资源包；核对全文后确认这两个常量**从未被引用**，故整块删除（不是"取不到图"的降级）。
//  5) [依赖内联] 上游用到的 Display/上游核心模块 工具在本仓不存在（或属于其他同事的移植范围），这里以
//     Tieba 前缀的文件内函数内联，保证本目录自洽：UIScreenScale/floorToScreenPixels(:UIKitUtils:57,60)、
//     CGFloat.isEqual(to:)、CGRect.center(:ContainedViewLayoutTransition:7)、findSubstringRanges(:SubstringSearch)。
//     语义逐行照搬。
//  6) [Swift 6] UIScreen.main 在 iOS 26 SDK 里是 @MainActor 隔离且已弃用；改用
//     UIGraphicsImageRendererFormat.preferred().scale（SDK 语义即主屏 display scale，非隔离，且与本仓
//     TiebaUIKitUtils.swift 的同一做法一致），使 floorToScreenPixels 保持 nonisolated——
//     文本测量本来就要能在后台线程跑。
//  7) [Swift 6] 未使用 @preconcurrency / nonisolated(unsafe) / @unchecked Sendable。本文件全是纯数据 + 不可变
//     快照；CTLine 不是 Sendable，所以这些类型也不声明 Sendable，由调用方保证留在同一隔离域（见 21 号文档说明）。
//  8) 算法一行未改（只做了上述机械改名/可见性/依赖内联）。
//  9) [2026-12 死代码清理] 删掉全仓零调用方的四个特性（check 无任何属性设置方）：block quote
//     （TiebaTextNodeBlockQuoteData/BlockQuote 及专属排版路径）、剧透 TiebaTextNodeSpoiler、内嵌项
//     TiebaTextNodeEmbeddedItem、挖空 TiebaTextNodeCutout；TiebaTextNodeStrikethrough 类型保留（背景色/
//     下划线共用），但删除线数据来源（strikethroughStyle 属性）同步删除。下划线、附件矩形保留。
// 10) [2026-12 二次死代码清理] 全仓仍无调用方、且渲染路径恒不执行的部分已删：
//     textRangesRects / attributeSubstring / lineAndAttributeRects（TiebaTextView 同名 public 外壳一并删除）
//     及仅被前者使用的 tiebaTextFindSubstringRanges；块引用底色背景（上游 quote background，属性键
//     "TiebaBackground" 全仓无任何写入方 → backgrounds 恒空、绘制分支恒不执行）连同
//     TiebaTextNodeLine.backgrounds 字段、背景绘制块、withMultipliedAlpha、tiebaTextUIScreenPixel 一并删除；
//     文件末尾零调用的全局 tiebaTextAddAttachment 删除（Renderer 内嵌套同名函数才是在用实现）。
//     下划线（underlineStyle 由 TiebaPostRowText 写入）、附件表情（.attachment 由 TiebaPostRowText 写入）、
//     additionalTrailingLine（末行换行裁切时真实产生）保留。
// 11) [2026-12 三次死代码清理] TiebaTextNodeStrikethrough 的 Style 枚举与 wavy（波浪线）样式删除：
//     Renderer 只有 underlineStyle == NSUnderlineStyle.patternDot.rawValue 才会走 .wavy，而全仓唯一
//     underlineStyle 写入方是 TiebaPostRowText.swift:209 的 NSUnderlineStyle.single → wavy 分支不可达，
//     连同其正弦波绘制一并删除；下划线保留单实线样式（数据仍由 TiebaPostRowText 写入）。

import Foundation
import UIKit
import CoreText

// MARK: - 上游分散工具的本地内联

// [移植] 上游 Display/Source/UIKitUtils.swift:57 `UIScreenScale`。
// iOS 26 SDK 里 UIScreen.main 是 @MainActor 且被标记弃用，改用 UIGraphicsImageRendererFormat.preferred().scale：
// SDK 文档对该方法的定义就是"主屏当前配置下最合适的 scale"，即主屏 display scale，取值与 UIScreen.main.scale 相同。
let tiebaTextScreenScale: CGFloat = UIGraphicsImageRendererFormat.preferred().scale

// [移植] 上游 Display/Source/UIKitUtils.swift:60 floorToScreenPixels（逐行照搬，只把全局量换成上面的 scale）。
func tiebaTextFloorToScreenPixels(_ value: CGFloat) -> CGFloat {
    return floor(value * tiebaTextScreenScale) / tiebaTextScreenScale
}

// [移植] 上游 CGFloat 的 isEqual(to:)（Display/上游核心模块 提供的浮点容差比较）。本仓没有该扩展，
// 按同一语义（容差 0.0001）内联。用它的三个场景都是"排版结果是否可复用"与"光标两侧偏移是否重合"，
// 直接 == 会在浮点尾差上抖动，故保留容差语义。
func tiebaTextIsEqual(_ lhs: CGFloat, _ rhs: CGFloat) -> Bool {
    return abs(lhs - rhs) < 0.0001
}

// [移植] 上游 Display/Source/ContainedViewLayoutTransition.swift:7 `CGRect.center`。
// 该扩展由本仓 UI/Transition 组移植，为避免同名重复声明，这里以函数内联。
func tiebaTextCenter(_ rect: CGRect) -> CGPoint {
    return CGPoint(x: rect.midX, y: rect.midY)
}

// MARK: - 上游 :7-1018（类型与 TextNodeLayout）

let tiebaTextDefaultFont = UIFont.systemFont(ofSize: 15.0)

final class TiebaTextNodeStrikethrough {
    let range: NSRange
    let frame: CGRect
    let color: UIColor?
    
    init(range: NSRange, frame: CGRect, color: UIColor?) {
        self.range = range
        self.frame = frame
        self.color = color
    }
}

final class TiebaTextNodeAttachment {
    let range: NSRange
    let frame: CGRect
    let attachment: UIImage
    
    init(range: NSRange, frame: CGRect, attachment: UIImage) {
        self.range = range
        self.frame = frame
        self.attachment = attachment
    }
}

public struct TiebaTextRangeRectEdge: Equatable {
    public var x: CGFloat
    public var y: CGFloat
    public var height: CGFloat
    
    public init(x: CGFloat, y: CGFloat, height: CGFloat) {
        self.x = x
        self.y = y
        self.height = height
    }
}

final class TiebaTextNodeLine {
    let line: CTLine
    var frame: CGRect
    let ascent: CGFloat
    let descent: CGFloat
    let range: NSRange?
    let isRTL: Bool
    var underlines: [TiebaTextNodeStrikethrough]
    var attachments: [TiebaTextNodeAttachment]
    let additionalTrailingLine: (CTLine, Double)?
    
    init(line: CTLine, frame: CGRect, ascent: CGFloat, descent: CGFloat, range: NSRange?, isRTL: Bool, underlines: [TiebaTextNodeStrikethrough], attachments: [TiebaTextNodeAttachment], additionalTrailingLine: (CTLine, Double)?) {
        self.line = line
        self.frame = frame
        self.ascent = ascent
        self.descent = descent
        self.range = range
        self.isRTL = isRTL
        self.underlines = underlines
        self.attachments = attachments
        self.additionalTrailingLine = additionalTrailingLine
    }
}


let tiebaTextDrawUnderlinesManually: Bool = {
    return true
}()

func tiebaTextDisplayLineFrame(frame: CGRect, isRTL: Bool, boundingRect: CGRect) -> CGRect {
    if tiebaTextIsEqual(frame.width, boundingRect.width) {
        return frame
    }
    var lineFrame = frame

    if isRTL {
        lineFrame.origin.x = max(0.0, floor(boundingRect.width - lineFrame.size.width))
    }
    return lineFrame
}

public enum TiebaTextVerticalAlignment {
    case top
    case middle
    case bottom
}

public final class TiebaTextNodeLayoutArguments {
    public let attributedString: NSAttributedString?
    public let backgroundColor: UIColor?
    public let minimumNumberOfLines: Int
    public let maximumNumberOfLines: Int
    public let truncationType: CTLineTruncationType
    public let constrainedSize: CGSize
    public let alignment: NSTextAlignment
    public let verticalAlignment: TiebaTextVerticalAlignment
    public let lineSpacing: CGFloat
    public let insets: UIEdgeInsets
    public let lineColor: UIColor?
    public let textShadowColor: UIColor?
    public let textShadowBlur: CGFloat?
    public let textStroke: (UIColor, CGFloat)?
    public let customTruncationToken: NSAttributedString?
    
    public init(
        attributedString: NSAttributedString?,
        backgroundColor: UIColor? = nil,
        minimumNumberOfLines: Int = 0,
        maximumNumberOfLines: Int,
        truncationType: CTLineTruncationType,
        constrainedSize: CGSize,
        alignment: NSTextAlignment = .natural,
        verticalAlignment: TiebaTextVerticalAlignment = .top,
        lineSpacing: CGFloat = 0.12,
        insets: UIEdgeInsets = UIEdgeInsets(),
        lineColor: UIColor? = nil,
        textShadowColor: UIColor? = nil,
        textShadowBlur: CGFloat? = nil,
        textStroke: (UIColor, CGFloat)? = nil,
        customTruncationToken: NSAttributedString? = nil
    ) {
        self.attributedString = attributedString
        self.backgroundColor = backgroundColor
        self.minimumNumberOfLines = minimumNumberOfLines
        self.maximumNumberOfLines = maximumNumberOfLines
        self.truncationType = truncationType
        self.constrainedSize = constrainedSize
        self.alignment = alignment
        self.verticalAlignment = verticalAlignment
        self.lineSpacing = lineSpacing
        self.insets = insets
        self.lineColor = lineColor
        self.textShadowColor = textShadowColor
        self.textShadowBlur = textShadowBlur
        self.textStroke = textStroke
        self.customTruncationToken = customTruncationToken
    }
    
}

public final class TiebaTextNodeLayout: NSObject {
    public let attributedString: NSAttributedString?
    let maximumNumberOfLines: Int
    let truncationType: CTLineTruncationType
    let backgroundColor: UIColor?
    let constrainedSize: CGSize
    let explicitAlignment: NSTextAlignment
    public let resolvedAlignment: NSTextAlignment
    let verticalAlignment: TiebaTextVerticalAlignment
    let lineSpacing: CGFloat
    public let insets: UIEdgeInsets
    public let size: CGSize
    public let rawTextSize: CGSize
    public let truncated: Bool
    let firstLineOffset: CGFloat
    let lines: [TiebaTextNodeLine]
    let lineColor: UIColor?
    let textShadowColor: UIColor?
    let textShadowBlur: CGFloat?
    let textStroke: (UIColor, CGFloat)?
    public let hasRTL: Bool
    
    init(attributedString: NSAttributedString?, maximumNumberOfLines: Int, truncationType: CTLineTruncationType, constrainedSize: CGSize, explicitAlignment: NSTextAlignment, resolvedAlignment: NSTextAlignment, verticalAlignment: TiebaTextVerticalAlignment, lineSpacing: CGFloat, insets: UIEdgeInsets, size: CGSize, rawTextSize: CGSize, truncated: Bool, firstLineOffset: CGFloat, lines: [TiebaTextNodeLine], backgroundColor: UIColor?, lineColor: UIColor?, textShadowColor: UIColor?, textShadowBlur: CGFloat?, textStroke: (UIColor, CGFloat)?) {
        self.attributedString = attributedString
        self.maximumNumberOfLines = maximumNumberOfLines
        self.truncationType = truncationType
        self.constrainedSize = constrainedSize
        self.explicitAlignment = explicitAlignment
        self.resolvedAlignment = resolvedAlignment
        self.verticalAlignment = verticalAlignment
        self.lineSpacing = lineSpacing
        self.insets = insets
        self.size = size
        self.rawTextSize = rawTextSize
        self.truncated = truncated
        self.firstLineOffset = firstLineOffset
        self.lines = lines
        self.backgroundColor = backgroundColor
        self.lineColor = lineColor
        self.textShadowColor = textShadowColor
        self.textShadowBlur = textShadowBlur
        self.textStroke = textStroke
        var hasRTL = false
        for line in lines {
            if line.isRTL {
                hasRTL = true
            }
        }
        self.hasRTL = hasRTL
    }
    
    public var numberOfLines: Int {
        return self.lines.count
    }
    
    public var trailingLineWidth: CGFloat {
        if let lastLine = self.lines.last {
            return lastLine.frame.maxX
        } else {
            return 0.0
        }
    }

    public func attributesAtPoint(_ point: CGPoint, orNearest: Bool) -> (Int, [NSAttributedString.Key: Any])? {
        if let attributedString = self.attributedString {
            let transformedPoint = CGPoint(x: point.x - self.insets.left, y: point.y - self.insets.top)
            if orNearest {
                var lineIndex = -1
                var closestLine: (Int, CGRect, CGFloat)?
                for line in self.lines {
                    lineIndex += 1
                    var lineFrame = CGRect(origin: CGPoint(x: line.frame.origin.x, y: line.frame.origin.y - line.frame.size.height + line.descent), size: line.frame.size)
                    switch self.resolvedAlignment {
                    case .center:
                        lineFrame.origin.x = floor((self.size.width - lineFrame.size.width) / 2.0)
                    case .natural:
                        lineFrame = tiebaTextDisplayLineFrame(frame: lineFrame, isRTL: line.isRTL, boundingRect: CGRect(origin: CGPoint(), size: self.size))
                    case .right:
                        lineFrame.origin.x = self.size.width - lineFrame.size.width
                    default:
                        break
                    }
                    
                    let currentDistance = (tiebaTextCenter(lineFrame).y - point.y) * (tiebaTextCenter(lineFrame).y - point.y)
                    if let current = closestLine {
                        if current.2 > currentDistance {
                            closestLine = (lineIndex, lineFrame, currentDistance)
                        }
                    } else {
                        closestLine = (lineIndex, lineFrame, currentDistance)
                    }
                }
                
                if let (index, lineFrame, _) = closestLine {
                    let line = self.lines[index]
                    
                    let lineRange = CTLineGetStringRange(line.line)
                    var index: Int
                    if transformedPoint.x <= lineFrame.minX {
                        index = lineRange.location
                    } else if transformedPoint.x >= lineFrame.maxX {
                        index = lineRange.location + lineRange.length
                    } else {
                        index = CTLineGetStringIndexForPosition(line.line, CGPoint(x: transformedPoint.x - lineFrame.minX, y: floor(lineFrame.height / 2.0)))
                        if index != 0 {
                            var glyphStart: CGFloat = 0.0
                            CTLineGetOffsetForStringIndex(line.line, index, &glyphStart)
                            if transformedPoint.x < glyphStart {
                                var closestLowerIndex: Int?
                                let glyphRuns = CTLineGetGlyphRuns(line.line) as NSArray
                                if glyphRuns.count != 0 {
                                    for run in glyphRuns {
                                        let run = run as! CTRun
                                        let glyphCount = CTRunGetGlyphCount(run)
                                        for i in 0 ..< glyphCount {
                                            var glyphIndex: CFIndex = 0
                                            CTRunGetStringIndices(run, CFRangeMake(i, 1), &glyphIndex)
                                            if glyphIndex < index {
                                                if let closestLowerIndexValue = closestLowerIndex {
                                                    if closestLowerIndexValue < glyphIndex {
                                                        closestLowerIndex = glyphIndex
                                                    }
                                                } else {
                                                    closestLowerIndex = glyphIndex
                                                }
                                            }
                                        }
                                    }
                                }
                                if let closestLowerIndex = closestLowerIndex {
                                    index = closestLowerIndex
                                }
                            }
                        }
                    }
                    return (index, [:])
                }
            }
            var lineIndex = -1
            for line in self.lines {
                lineIndex += 1
                var lineFrame = CGRect(origin: CGPoint(x: line.frame.origin.x, y: line.frame.origin.y - line.frame.size.height + line.descent), size: line.frame.size)
                switch self.resolvedAlignment {
                    case .center:
                        lineFrame.origin.x = floor((self.size.width - lineFrame.size.width) / 2.0)
                    case .natural:
                        lineFrame = tiebaTextDisplayLineFrame(frame: lineFrame, isRTL: line.isRTL, boundingRect: CGRect(origin: CGPoint(), size: self.size))
                    case .right:
                        lineFrame.origin.x = self.size.width - lineFrame.size.width
                    default:
                        break
                }
                if lineFrame.contains(transformedPoint) {
                    var index = CTLineGetStringIndexForPosition(line.line, CGPoint(x: transformedPoint.x - lineFrame.minX, y: transformedPoint.y - lineFrame.minY))
                    if index == attributedString.length {
                        var closestLowerIndex: Int?
                        let glyphRuns = CTLineGetGlyphRuns(line.line) as NSArray
                        if glyphRuns.count != 0 {
                            for run in glyphRuns {
                                let run = run as! CTRun
                                let glyphCount = CTRunGetGlyphCount(run)
                                for i in 0 ..< glyphCount {
                                    var glyphIndex: CFIndex = 0
                                    CTRunGetStringIndices(run, CFRangeMake(i, 1), &glyphIndex)
                                    if glyphIndex < index {
                                        if let closestLowerIndexValue = closestLowerIndex {
                                            if closestLowerIndexValue < glyphIndex {
                                                closestLowerIndex = glyphIndex
                                            }
                                        } else {
                                            closestLowerIndex = glyphIndex
                                        }
                                    }
                                }
                            }
                        }
                        if let closestLowerIndex = closestLowerIndex {
                            index = closestLowerIndex
                        }
                    } else if index != 0 {
                        var glyphStart: CGFloat = 0.0
                        CTLineGetOffsetForStringIndex(line.line, index, &glyphStart)
                        if transformedPoint.x < glyphStart {
                            var closestLowerIndex: Int?
                            let glyphRuns = CTLineGetGlyphRuns(line.line) as NSArray
                            if glyphRuns.count != 0 {
                                for run in glyphRuns {
                                    let run = run as! CTRun
                                    let glyphCount = CTRunGetGlyphCount(run)
                                    for i in 0 ..< glyphCount {
                                        var glyphIndex: CFIndex = 0
                                        CTRunGetStringIndices(run, CFRangeMake(i, 1), &glyphIndex)
                                        if glyphIndex < index {
                                            if let closestLowerIndexValue = closestLowerIndex {
                                                if closestLowerIndexValue < glyphIndex {
                                                    closestLowerIndex = glyphIndex
                                                }
                                            } else {
                                                closestLowerIndex = glyphIndex
                                            }
                                        }
                                    }
                                }
                            }
                            if let closestLowerIndex = closestLowerIndex {
                                index = closestLowerIndex
                            }
                        }
                    }
                    if index >= 0 && index < attributedString.length {
                        if let range = line.range, index < range.location + range.length {
                            return (index, attributedString.attributes(at: index, effectiveRange: nil))
                        }
                    }
                    break
                }
            }
            lineIndex = -1
            for line in self.lines {
                lineIndex += 1
                var lineFrame = CGRect(origin: CGPoint(x: line.frame.origin.x, y: line.frame.origin.y - line.frame.size.height + line.descent), size: line.frame.size)
                switch self.resolvedAlignment {
                    case .center:
                        lineFrame.origin.x = floor((self.size.width - lineFrame.size.width) / 2.0)
                    case .natural:
                        lineFrame = tiebaTextDisplayLineFrame(frame: lineFrame, isRTL: line.isRTL, boundingRect: CGRect(origin: CGPoint(), size: self.size))
                    case .right:
                        lineFrame.origin.x = self.size.width - lineFrame.size.width
                    default:
                        break
                }
                if lineFrame.offsetBy(dx: 0.0, dy: -lineFrame.size.height).insetBy(dx: -3.0, dy: -3.0).contains(transformedPoint) {
                    var index = CTLineGetStringIndexForPosition(line.line, CGPoint(x: transformedPoint.x - lineFrame.minX, y: transformedPoint.y - lineFrame.minY))
                    if index == attributedString.length {
                        var closestLowerIndex: Int?
                        let glyphRuns = CTLineGetGlyphRuns(line.line) as NSArray
                        if glyphRuns.count != 0 {
                            for run in glyphRuns {
                                let run = run as! CTRun
                                let glyphCount = CTRunGetGlyphCount(run)
                                for i in 0 ..< glyphCount {
                                    var glyphIndex: CFIndex = 0
                                    CTRunGetStringIndices(run, CFRangeMake(i, 1), &glyphIndex)
                                    if glyphIndex < index {
                                        if let closestLowerIndexValue = closestLowerIndex {
                                            if closestLowerIndexValue < glyphIndex {
                                                closestLowerIndex = glyphIndex
                                            }
                                        } else {
                                            closestLowerIndex = glyphIndex
                                        }
                                    }
                                }
                            }
                        }
                        if let closestLowerIndex = closestLowerIndex {
                            index = closestLowerIndex
                        }
                    } else if index != 0 {
                        var glyphStart: CGFloat = 0.0
                        CTLineGetOffsetForStringIndex(line.line, index, &glyphStart)
                        if transformedPoint.x < glyphStart {
                            var closestLowerIndex: Int?
                            let glyphRuns = CTLineGetGlyphRuns(line.line) as NSArray
                            if glyphRuns.count != 0 {
                                for run in glyphRuns {
                                    let run = run as! CTRun
                                    let glyphCount = CTRunGetGlyphCount(run)
                                    for i in 0 ..< glyphCount {
                                        var glyphIndex: CFIndex = 0
                                        CTRunGetStringIndices(run, CFRangeMake(i, 1), &glyphIndex)
                                        if glyphIndex < index {
                                            if let closestLowerIndexValue = closestLowerIndex {
                                                if closestLowerIndexValue < glyphIndex {
                                                    closestLowerIndex = glyphIndex
                                                }
                                            } else {
                                                closestLowerIndex = glyphIndex
                                            }
                                        }
                                    }
                                }
                            }
                            if let closestLowerIndex = closestLowerIndex {
                                index = closestLowerIndex
                            }
                        }
                    }
                    if index >= 0 && index < attributedString.length {
                        if let range = line.range, index < range.location + range.length {
                            return (index, attributedString.attributes(at: index, effectiveRange: nil))
                        }
                    }
                    break
                }
            }
        }
        return nil
    }
    
    public func rangeRects(in range: NSRange) -> (rects: [CGRect], start: TiebaTextRangeRectEdge, end: TiebaTextRangeRectEdge)? {
        guard let _ = self.attributedString, range.length != 0 else {
            return nil
        }
        var rects: [(CGRect, CGRect)] = []
        var startEdge: TiebaTextRangeRectEdge?
        var endEdge: TiebaTextRangeRectEdge?
        for line in self.lines {
            guard let rangeValue = line.range else {
                continue
            }
            let lineRange = NSIntersectionRange(range, rangeValue)
            if lineRange.length != 0 {
                var leftOffset: CGFloat = 0.0
                if lineRange.location != rangeValue.location || line.isRTL {
                    leftOffset = floor(CTLineGetOffsetForStringIndex(line.line, lineRange.location, nil))
                }
                var rightOffset: CGFloat = line.frame.width
                if lineRange.location + lineRange.length != rangeValue.upperBound || line.isRTL {
                    var secondaryOffset: CGFloat = 0.0
                    let rawOffset = CTLineGetOffsetForStringIndex(line.line, lineRange.location + lineRange.length, &secondaryOffset)
                    rightOffset = ceil(rawOffset)
                    if !tiebaTextIsEqual(rawOffset, secondaryOffset) {
                        rightOffset = ceil(secondaryOffset)
                    }
                }
                var lineFrame = CGRect(origin: CGPoint(x: line.frame.origin.x, y: line.frame.origin.y - line.frame.size.height + line.descent), size: line.frame.size)
                
                lineFrame = tiebaTextDisplayLineFrame(frame: lineFrame, isRTL: line.isRTL, boundingRect: CGRect(origin: CGPoint(), size: self.size))
                
                let width = max(0.0, abs(rightOffset - leftOffset))
                
                if rangeValue.contains(range.lowerBound) {
                    let offsetX = floor(CTLineGetOffsetForStringIndex(line.line, range.lowerBound, nil))
                    startEdge = TiebaTextRangeRectEdge(x: lineFrame.minX + offsetX, y: lineFrame.minY, height: lineFrame.height)
                }
                if rangeValue.contains(range.upperBound - 1) {
                    let offsetX: CGFloat
                    if rangeValue.upperBound == range.upperBound {
                        offsetX = lineFrame.maxX
                    } else {
                        var secondaryOffset: CGFloat = 0.0
                        let primaryOffset = floor(CTLineGetOffsetForStringIndex(line.line, range.upperBound - 1, &secondaryOffset))
                        secondaryOffset = floor(secondaryOffset)
                        let nextOffet = floor(CTLineGetOffsetForStringIndex(line.line, range.upperBound, &secondaryOffset))
                        
                        if primaryOffset != secondaryOffset {
                            offsetX = secondaryOffset
                        } else {
                            offsetX = nextOffet
                        }
                    }
                    endEdge = TiebaTextRangeRectEdge(x: lineFrame.minX + offsetX, y: lineFrame.minY, height: lineFrame.height)
                }
                
                rects.append((lineFrame, CGRect(origin: CGPoint(x: lineFrame.minX + min(leftOffset, rightOffset) + self.insets.left, y: lineFrame.minY + self.insets.top), size: CGSize(width: width, height: lineFrame.size.height))))
            }
        }
        if !rects.isEmpty, var startEdge = startEdge, var endEdge = endEdge {
            startEdge.x += self.insets.left
            startEdge.y += self.insets.top
            endEdge.x += self.insets.left
            endEdge.y += self.insets.top
            return (rects.map { $1 }, startEdge, endEdge)
        }
        return nil
    }
}
