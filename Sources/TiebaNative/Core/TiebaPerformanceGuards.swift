import Foundation

struct TiebaAnimationResourceKey: Hashable, Sendable {
  let identity: String
  let bytes: Data

  // 哈希仅用于选择桶。相等性由 Swift 合成，比较 identity 和完整 Data。
  func hash(into hasher: inout Hasher) {
    hasher.combine(identity)
    hasher.combine(bytes.count)
    hasher.combine(bytes.prefix(32))
    hasher.combine(bytes.suffix(32))
  }
}

// 每次后台准备独占一批写入。工作任务结束并通过主线程代次检查后才发布。
// 只在同步 prepare 中收集，await work.value 后所有权移交给主线程。
nonisolated final class TiebaPageBatch: @unchecked Sendable {
  @TaskLocal static var current: TiebaPageBatch?
  private var writes: [() -> Void] = []

  static func stage(_ write: @escaping () -> Void) {
    guard let current else { write(); return }
    current.writes.append(write)
  }

  @MainActor func commit(ifCurrent valid: Bool) {
    guard valid else { writes.removeAll(); return }
    for write in writes { write() }
    writes.removeAll()
  }
}

// 前台请求保留并发余量。降档后排队任务在发出前重新检查。
enum TiebaWorkAdmission: String {
  case policy, foreground, capacity, admitted
  static func decide(blocked: Bool, reduced: Bool, visible: Int, active: Int) -> Self {
    if blocked { return .policy }
    if visible >= 2 { return .foreground }
    if active >= (reduced ? 1 : 3) { return .capacity }
    return .admitted
  }
}
