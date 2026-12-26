// 轻量阅读来源上下文桥（话题页 / 热榜 → 帖子页）。
//
// 设计约束：
//   · 不改 TiebaRoute.thread、不改网络协议与数据模型（Thread 路由仍只有 thread id 等现有字段）；
//   · 只在从话题/热榜点开帖子的当下，按 threadId 记录一条真实 UI 来源；
//   · 不持久化、不编造，跨线程/超时自动失效（深链或其它入口进帖没有上下文）；
//   · Thread 页（Features/Thread）由另一代理维护，本文件不修改它；提供只读/一次性消费接口。
//
// Thread 页接入（建议，一行）：
//   1) 在 `TiebaThreadViewController.init` 里：
//        self.sourceContext = TiebaReadingContextStore.consume(threadId: threadId)
//   2) 需要展示时（顶部导航/上下文条）使用：
//        sourceContext?.sourceLabel   // 例如「来自话题 · 游戏讨论」/「来自热榜 · 第3名」
//      例如 `var screenTitle: String? { sourceContext?.sourceLabel ?? ... }` 或放在自绘上下文条。
//   返回话题页/热榜时原 VC 与列表实例都未重建，分段与滚动位置天然保留。
import Foundation

/// 一张帖子卡片被点开时的真实 UI 来源。
enum TiebaReadingContext: Equatable, Sendable {
  /// 从话题页进入，name 为该话题的真实名称。
  case topic(name: String)
  /// 从热榜进入，rank 为该行当时的真实榜单名次（1 起）。
  case hotRank(rank: Int)

  /// 供 Thread 页直接展示的短标签；没有数据时不渲染。
  var sourceLabel: String {
    switch self {
    case .topic(let name):
      let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? "" : "来自话题 · \(trimmed)"
    case .hotRank(let rank):
      return rank > 0 ? "来自热榜 · 第\(rank)名" : ""
    }
  }
}

/// 主线程 UI 上下文存储（导航与 Thread 首屏都在主线程消费）。
/// 仅保存「刚刚点过的那一下」：TLL 300s、最多 32 条，`consume` 取出即删除，
/// 避免列表闲逛时残留旧上下文串到别的帖子。
@MainActor
enum TiebaReadingContextStore {
  private struct Entry {
    let context: TiebaReadingContext
    let createdAt: TimeInterval
  }

  private static var entries: [String: Entry] = [:]
  private static let ttl: TimeInterval = 300
  private static let capacity = 32

  /// 从话题/热榜点开帖子前调用；threadId 为空或来源无效时忽略。
  static func record(_ context: TiebaReadingContext, forThreadId threadId: String) {
    let id = threadId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !id.isEmpty, !context.sourceLabel.isEmpty else { return }
    let now = Date().timeIntervalSince1970
    pruneExpired(now: now)
    if entries.count >= capacity, let oldest = entries.min(by: { $0.value.createdAt < $1.value.createdAt })?.key {
      entries.removeValue(forKey: oldest)
    }
    entries[id] = Entry(context: context, createdAt: now)
  }

  /// 只读查看（不删除）；不会过期串用。
  static func peek(threadId: String) -> TiebaReadingContext? {
    let id = threadId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !id.isEmpty else { return nil }
    let now = Date().timeIntervalSince1970
    pruneExpired(now: now)
    return entries[id]?.context
  }

  /// Thread 页初始化时一次性消费（同 threadId 以最近一次记录为准）。
  static func consume(threadId: String) -> TiebaReadingContext? {
    let id = threadId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !id.isEmpty else { return nil }
    let now = Date().timeIntervalSince1970
    pruneExpired(now: now)
    let context = entries.removeValue(forKey: id)?.context
    return context?.sourceLabel.isEmpty == false ? context : nil
  }

  /// 退出登录/测试清理用。
  static func clear() {
    entries.removeAll()
  }

  private static func pruneExpired(now: TimeInterval) {
    guard !entries.isEmpty else { return }
    entries = entries.filter { now - $0.value.createdAt <= ttl }
  }
}
