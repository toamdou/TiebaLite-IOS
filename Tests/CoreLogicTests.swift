import XCTest

/// 极小回归网：只测纯逻辑（Foundation-only），不依赖 UIKit/网络/数据库。
final class CoreLogicTests: XCTestCase {

  // MARK: - URL 查询值转义集合

  func testQueryValueAllowedDropsDelimiters() {
    let allowed = CharacterSet.tiebaURLQueryValueAllowed
    XCTAssertFalse(allowed.contains(":"))
    XCTAssertFalse(allowed.contains("#"))
    XCTAssertFalse(allowed.contains("["))
    XCTAssertFalse(allowed.contains("]"))
    XCTAssertFalse(allowed.contains("@"))
    XCTAssertFalse(allowed.contains("&"))
    XCTAssertFalse(allowed.contains("="))
    XCTAssertTrue(allowed.contains("a"))
    // urlQueryAllowed 不含 CJK（必须百分号编码），这是有意的基线。
    XCTAssertFalse(allowed.contains("中"))
  }

  // MARK: - Emoji 判定

  func testSingleEmoji() {
    XCTAssertTrue("😀".isSingleEmoji)
    XCTAssertFalse("a😀".isSingleEmoji)
    XCTAssertFalse("ab".isSingleEmoji)
  }

  func testContainsEmojiAndStripping() {
    XCTAssertTrue("a😀b".containsEmoji)
    XCTAssertFalse("abc".containsEmoji)
    // strippedEmoji 只负责去掉变体选择符 U+FE0F（其余组合交由 emojis 枚举）。
    XCTAssertEqual("❤️".strippedEmoji, "❤")
  }

  // MARK: - 转写/搜索折叠

  func testTransliterationStripped() {
    XCTAssertEqual(TiebaTransliteration.stripped("café"), "cafe")
    XCTAssertEqual(TiebaTransliteration.stripped("hello"), "hello")
  }

  func testSearchFoldedLowercasesAndStrips() {
    XCTAssertEqual(TiebaTransliteration.searchFolded("Tieba"), "tieba")
    XCTAssertEqual(TiebaTransliteration.searchFolded("Café"), "cafe")
  }

  // MARK: - 自适应节流

  func testAdaptiveThrottlePassesFirstThenThrottles() {
    var throttle = TiebaAdaptiveThrottle(minInterval: 0.1, intervalIncrement: 0.05, maxInterval: 0.3)
    XCTAssertTrue(throttle.shouldPass(now: 0))
    XCTAssertFalse(throttle.shouldPass(now: 0.05))
    XCTAssertTrue(throttle.shouldPass(now: 0.2))
  }

  func testAdaptiveThrottleInactiveUsesMaxInterval() {
    var throttle = TiebaAdaptiveThrottle(minInterval: 0.1, intervalIncrement: 0.05, maxInterval: 0.3)
    XCTAssertTrue(throttle.shouldPass(now: 0))
    XCTAssertFalse(throttle.shouldPass(now: 0.2, inactive: true))
    XCTAssertTrue(throttle.shouldPass(now: 0.31, inactive: true))
  }

  // MARK: - 稳定字符串哈希

  func testPersistentHashIsStableAndDiscriminating() {
    XCTAssertEqual("hello".persistentHashValue, "hello".persistentHashValue)
    XCTAssertNotEqual("hello".persistentHashValue, "hellp".persistentHashValue)
    XCTAssertNotEqual("".persistentHashValue, "a".persistentHashValue)
  }
}
