import Foundation

/// 贴吧 Lite 自研零依赖自检框架。
///
/// 与仓内既有的 `selfCheck()` 约定一致：只使用 Swift 标准库 + Foundation，
/// 不引入 XCTest，也不依赖 Xcode 测试运行时。纯逻辑测试、命令行自检都走这套入口。
final class TiebaSelfCheckSuite {
  private let name: String
  private let lock = NSLock()
  private var caseCount = 0
  private var failedCaseCount = 0
  private var failureCount = 0
  private var failures: [String] = []

  init(name: String) {
    self.name = name
  }

  func test(_ name: String, _ body: (TiebaSelfCheck) throws -> Void) {
    lock.lock()
    caseCount += 1
    let failureStart = failureCount
    lock.unlock()

    let check = TiebaSelfCheck(caseName: name) { [weak self] message in
      self?.recordFailure(message)
    }
    do {
      try body(check)
    } catch {
      check.record("抛出未捕获错误：\(error)")
    }

    lock.lock()
    let passed = failureCount == failureStart
    if !passed { failedCaseCount += 1 }
    lock.unlock()
    print("[\(passed ? "PASS" : "FAIL")] \(name)")
  }

  /// 返回进程退出码：0 = 全部通过，1 = 存在失败。
  func finish() -> Int32 {
    lock.lock()
    let cases = caseCount
    let failures = failures
    let failedCases = failedCaseCount
    lock.unlock()

    if failures.isEmpty {
      print("[SELF-CHECK] \(name): \(cases) cases passed")
      return 0
    }
    print("[SELF-CHECK] \(name): \(cases - failedCases)/\(cases) cases passed, \(failedCases) failed")
    for failure in failures {
      print("  - \(failure)")
    }
    return 1
  }

  private func recordFailure(_ message: String) {
    lock.lock()
    failureCount += 1
    failures.append(message)
    lock.unlock()
  }
}

struct TiebaSelfCheck {
  fileprivate let caseName: String
  fileprivate let recordFailure: (String) -> Void

  fileprivate init(caseName: String, recordFailure: @escaping (String) -> Void) {
    self.caseName = caseName
    self.recordFailure = recordFailure
  }

  func expect(
    _ condition: @autoclosure () -> Bool,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #fileID,
    line: UInt = #line
  ) {
    guard !condition() else { return }
    let detail = message()
    record("\(file):\(line) \(detail.isEmpty ? "条件不成立" : detail)")
  }

  func equal<T: Equatable>(
    _ actual: @autoclosure () -> T,
    _ expected: @autoclosure () -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #fileID,
    line: UInt = #line
  ) {
    let lhs = actual()
    let rhs = expected()
    guard lhs != rhs else { return }
    let detail = message()
    let prefix = detail.isEmpty ? "" : "\(detail) — "
    record("\(file):\(line) \(prefix)期望 \(rhs)，实际 \(lhs)")
  }

  func notEqual<T: Equatable>(
    _ actual: @autoclosure () -> T,
    _ expected: @autoclosure () -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #fileID,
    line: UInt = #line
  ) {
    let lhs = actual()
    let rhs = expected()
    guard lhs == rhs else { return }
    let detail = message()
    let prefix = detail.isEmpty ? "" : "\(detail) — "
    record("\(file):\(line) \(prefix)不应等于 \(rhs)")
  }

  func isNil<T>(
    _ value: @autoclosure () -> T?,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #fileID,
    line: UInt = #line
  ) {
    guard let actual = value() else { return }
    let detail = message()
    let prefix = detail.isEmpty ? "" : "\(detail) — "
    record("\(file):\(line) \(prefix)期望 nil，实际 \(actual)")
  }

  func notNil<T>(
    _ value: @autoclosure () -> T?,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #fileID,
    line: UInt = #line
  ) {
    guard value() == nil else { return }
    let detail = message()
    record("\(file):\(line) \(detail.isEmpty ? "期望非 nil，实际 nil" : detail)")
  }

  fileprivate func record(_ message: String) {
    recordFailure(message)
  }
}
