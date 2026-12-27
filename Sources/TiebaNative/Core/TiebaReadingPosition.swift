import Foundation

/// 布局行范围使用 UTF-16。仅在原块发生变化时按自然段重新定位。
enum TiebaReadingPosition {
  struct Match: Equatable {
    let block: Int
    let character: Int
    let approximate: Bool
  }

  static func locate(text: String, character: Int, block: Int, count: Int,
                     source: (Int) -> String?) -> Match? {
    let old = text as NSString
    guard count > 0, character >= 0, character < old.length else { return nil }
    if block >= 0, block < count, source(block)?.utf16.elementsEqual(text.utf16) == true {
      return Match(block: block, character: character, approximate: false)
    }
    let range = old.paragraphRange(for: NSRange(location: character, length: 0))
    let paragraph = old.substring(with: range).trimmingCharacters(in: .newlines)
    var best: Match?
    var distance = (Int.max, Int.max)
    var fallback: Match?
    var nearest = distance
    for index in 0..<count {
      guard let value = source(index), !value.isEmpty else { continue }
      let body = value as NSString
      var start = 0
      while start < body.length {
        let part = body.paragraphRange(for: NSRange(location: start, length: 0))
        guard NSMaxRange(part) > start else { break }
        let candidate = (abs(index - block), abs(part.location - range.location))
        let string = body.substring(with: part).trimmingCharacters(in: .newlines)
        if !string.isEmpty {
          if candidate < nearest {
            nearest = candidate
            fallback = Match(block: index, character: start, approximate: true)
          }
          if candidate < distance, string.utf16.elementsEqual(paragraph.utf16) {
            distance = candidate
            let offset = min(character - range.location, string.utf16.count - 1)
            best = Match(block: index, character: start + offset, approximate: false)
          }
        }
        start = NSMaxRange(part)
      }
    }
    return best ?? fallback
  }
}
