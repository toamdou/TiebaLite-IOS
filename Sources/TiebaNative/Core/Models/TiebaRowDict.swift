import UIKit

/// 行字典取值（旧实现字典的宽容读取 + 头像/URL 规整）：TiebaFeedRowParser 与
/// TiebaSimpleRowParser 都转发到这里，规则只有这一份。
nonisolated enum TiebaRowDict {
  static func string(_ value: Any?) -> String? {
    guard let value, !(value is NSNull) else { return nil }
    if let string = value as? String { return string }
    if let number = value as? NSNumber {
      if CFGetTypeID(number) == CFBooleanGetTypeID() {
        return number.boolValue ? "true" : "false"
      }
      return number.stringValue
    }
    return nil
  }

  static func nonEmpty(_ value: Any?) -> String? {
    guard let string = string(value), !string.isEmpty else { return nil }
    return string
  }

  /// 可见文案（缺省 = ""）：非空**且含非空白字符**才算有值。
  /// 与 nonEmpty 的分工：需要「有这段内容」的渲染输入（标题/摘要）用它 —— 纯空白的串
  /// 排出来是一行高度却没有字形，留着就是一条无内容的空白（见 TiebaFeedRowModel 正文段）。
  static func visible(_ value: Any?) -> String {
    guard let raw = nonEmpty(value) else { return "" }
    let string = raw.tiebaWithoutReplacementCharacters
    guard string.contains(where: { !$0.isWhitespace }) else { return "" }
    return string
  }

  /// 单行文案（标题）：把数据层偶发的换行/制表/连续空白压成单个空格并 trim。
  ///
  /// 为什么必须有这一道：TextKit 把**行尾换行**也算一行——`"标题\n"` 量出来是两行
  /// （44pt），`"\r\n\r\n"` 是 66pt；这些空白行照样占高度、却一个字形都不画，
  /// 落在标题与正文之间就是用户看到的「有的帖子标题和正文隔了一大片空白」
  ///（贴吧服务端会把正文首行/复制粘贴的 \r\n 带进标题）。判据与渲染同源：
  /// 先规整再量高，量多少画多少。
  static func singleLine(_ value: Any?) -> String {
    let raw = visible(value)
    guard !raw.isEmpty else { return "" }
    var flattened = ""
    flattened.reserveCapacity(raw.count)
    var pendingSpace = false
    for scalar in raw.unicodeScalars {
      if scalar == "\r" || scalar == "\n" || scalar == "\t" || CharacterSet.whitespaces.contains(scalar) {
        pendingSpace = !flattened.isEmpty
        continue
      }
      if pendingSpace {
        flattened.unicodeScalars.append(" ")
        pendingSpace = false
      }
      flattened.unicodeScalars.append(scalar)
    }
    return flattened
  }

  /// 多行预览文案（摘要/引用正文）：去掉**首尾**空白（含换行），CRLF 归一，
  /// 把 3 个以上连续换行压成一个空行。
  ///
  /// 与 singleLine 的分工：摘要里的换行是内容（分段），不能抹平；但首尾空白与
  /// 连续的空白行只会变成「标题下面/正文末尾的一大片空白」——正是用户报的那种
  /// 不规则空白（有的帖子有、有的没有，取决于这条数据的首尾有没有 \r\n）。
  static func multiline(_ value: Any?) -> String {
    let raw = visible(value)
    guard !raw.isEmpty else { return "" }
    let normalized = raw
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    // 首尾空白（含换行/全角空格）先削掉：否则首行是空行，整段正文整体下移一行。
    let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    // 连续空行最多留一个（"\n\n\n" → "\n\n"）：空行是排版，不是内容。
    var result = ""
    result.reserveCapacity(trimmed.count)
    var newlineRun = 0
    for character in trimmed {
      if character == "\n" {
        newlineRun += 1
        if newlineRun <= 2 { result.append(character) }
      } else {
        newlineRun = 0
        result.append(character)
      }
    }
    return result
  }

  static func double(_ value: Any?) -> Double? {
    guard let value, !(value is NSNull) else { return nil }
    if let number = value as? NSNumber { return number.doubleValue }
    if let string = value as? String { return Double(string) }
    return nil
  }

  static func bool(_ value: Any?) -> Bool? {
    guard let value, !(value is NSNull) else { return nil }
    if let bool = value as? Bool { return bool }
    if let number = value as? NSNumber { return number.boolValue }
    if let string = value as? String { return (string as NSString).boolValue }
    return nil
  }

  /// http / 协议相对 → https（ATS 禁明文；thumbnailUrl 同语义），并建 URL。
  /// URL(string:) 拒绝非 ASCII：失败时按 percent-encoding 兜底。
  static func sanitizedURL(_ raw: String) -> URL? {
    guard !raw.isEmpty else { return nil }
    var value = raw
    if value.hasPrefix("//") {
      value = "https:" + value
    } else if value.hasPrefix("http://") {
      value = "https://" + value.dropFirst("http://".count)
    }
    if let url = URL(string: value) { return url }
    guard let encoded = value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
      return nil
    }
    return URL(string: encoded)
  }

  /// 头像 URL 生成（旧实现的工具逻辑，已内联）：完整 URL 直通；本地 URI 直通；
  /// portrait id 拼 himg.bdimg.com 前缀。
  static func avatarURL(_ portrait: String) -> URL? {
    guard !portrait.isEmpty else { return nil }
    if portrait.hasPrefix("file://") || portrait.hasPrefix("ph://") {
      return URL(string: portrait)
    }
    if portrait.hasPrefix("http://") || portrait.hasPrefix("https://") {
      return sanitizedURL(portrait)
    }
    return sanitizedURL("https://himg.bdimg.com/sys/portrait/item/\(portrait)")
  }
}
