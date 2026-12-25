// TiebaPersistentStringHash —— 跨进程稳定的字符串哈希（行内容指纹的基石）。
//
// 移植自上游 submodules/PersistentStringHash/Sources/StringHash.swift。
// 本仓改动：仅此头注，正文逐行未改。
import Foundation

public extension String {
    var persistentHashValue: UInt64 {
        var result = UInt64(5381)
        // 直接迭代 utf8 视图，避免 [UInt8](utf8) 为每个字符串额外拷贝一份堆数组。
        for b in self.utf8 {
            result = 127 * (result & 0x00ffffffffffffff) + UInt64(b)
        }
        return result
    }
}
