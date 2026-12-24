// TiebaEmoji —— emoji 序列识别与按字素簇截断。
//
// 移植自上游 submodules/Emoji/Sources/EmojiUtils.swift。
// 本仓改动：删除未使用的 CoreText / AVFoundation import（源码无任何对应符号引用；
//       上游此处仅为强制链接框架，移植后不需要）。其余逐字保留。

import Foundation

public extension Character {
    var isSimpleEmoji: Bool {
        guard let firstScalar = unicodeScalars.first else { return false }
        return (firstScalar.properties.isEmoji && firstScalar.value > 0x238C) || firstScalar.isEmoji
    }

    var isCombinedIntoEmoji: Bool {
        return self.unicodeScalars.count > 1 && self.unicodeScalars.first?.properties.isEmoji ?? false
    }

    var isEmoji: Bool {
        return self.isSimpleEmoji || self.isCombinedIntoEmoji
    }
}

public extension UnicodeScalar {
    var isEmoji: Bool {
        switch self.value {
            case 0x1F600...0x1F64F, 0x1F300...0x1F5FF, 0x1F680...0x1F6FF, 0x1F1E6...0x1F1FF, 0xE0020...0xE007F, 0xFE00...0xFE0F, 0x1F900...0x1F9FF, 0x1F018...0x1F0F5, 0x1F200...0x1F270, 65024...65039, 9100...9300, 8400...8447, 0x1F004, 0x1F18E, 0x1F191...0x1F19A, 0x1F5E8, 0x1FA70...0x1FA73, 0x1FA78...0x1FA7A, 0x1FA80...0x1FA82, 0x1FA90...0x1FA95, 0x1FAE0, 0x1FAF0...0x1FAF6, 0x1F382:
                return true
            case 0x2603, 0x265F, 0x267E, 0x2692, 0x26C4, 0x26C8, 0x26CE, 0x26CF, 0x26D1...0x26D3, 0x26E9, 0x26F0...0x26F9, 0x2705, 0x270A, 0x270B, 0x2728, 0x274E, 0x2753...0x2755, 0x274C, 0x2795...0x2797, 0x27B0, 0x27BF:
                return true
            default:
                return false
        }
    }
    
}

public extension String {
    var isSingleEmoji: Bool {
        return self.count == 1 && self.containsEmoji
    }
    
    var containsEmoji: Bool {
        return self.contains { $0.isEmoji }
    }
    
    var strippedEmoji: String {
        var string = ""
        for scalar in self.unicodeScalars {
            if scalar.value != 0xfe0f {
                string.unicodeScalars.append(scalar)
            }
        }
        return string
    }

    /// 丢弃数据层损坏留下的 Unicode 替换符（U+FFFD）。
    ///
    /// Swift String 不可能持有未配对代理项；界面里成串的 U+FFFD（菱形问号）只可能是解码
    /// 阶段已写入的 U+FFFD（例如昵称/楼中楼正文按错编码解出）。留着只会渲染成一串
    /// 菱形，清洗后再交给排版/测量（两端同源，宽度与绘制一致）。
    var tiebaWithoutReplacementCharacters: String {
        let hasDamagedReplyPrefix = contains("回复")
            && range(of: "^\\s*回复\\s+[:：]", options: .regularExpression) != nil
        guard contains("\u{FFFD}") || hasDamagedReplyPrefix else { return self }
        var text = self
        // 「回复 <损坏昵称> : 正文」里的损坏昵称被剥掉后会变成突兀的「回复 :」；
        // 先把紧跟「回复」的损坏串兜底成「吧友」（后面的冒号一并收掉），再清理其余替换符。
        if let regex = try? NSRegularExpression(pattern: "(回复)\\s*\u{FFFD}+\\s*([:：])?") {
            text = regex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: "$1吧友$2"
            )
        }
        text = text.replacingOccurrences(of: "\u{FFFD}", with: "")
        // 昵称整段缺失时数据里只剩「回复 : 正文」/「回复  : 正文」：补上吧友，
        // 避免留下没有主语的「回复 :」。限定行首，不误伤正文里的普通文字。
        if let regex = try? NSRegularExpression(pattern: "^(\\s*回复)\\s+([:：])") {
            text = regex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: "$1吧友$2"
            )
        }
        // 冒号后没有正文时不留孤立冒号/空格：「回复 :」→「回复吧友」。
        if let regex = try? NSRegularExpression(pattern: "^(\\s*回复)\\s*[:：]\\s*$") {
            text = regex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: "$1吧友"
            )
        }
        if let regex = try? NSRegularExpression(pattern: "^(\\s*回复吧友)\\s*[:：]\\s*$") {
            text = regex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: "$1"
            )
        }
        return text
    }
}
