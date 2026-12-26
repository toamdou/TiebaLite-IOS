// 帖级快照（旧实现 threadSnapshot）：列表→详情携带已知数据，帖子页首帧
// 画右上角吧信息（吧名/吧头像），不等首包（iOS News 同款状态转场）。
//
// 原生语义 = 一次性交付：点卡片写入、帖子页首帧按同 id 消费一次即失效。不需要 TTL，
// 也不在 id 不符时清缓存——交付窗口只有"点击到下一屏首帧"，一次消费即无残留。
// 只在主线程读写。
import Foundation

struct TiebaThreadSnapshot {
  var id = ""
  /// 卡片所属吧：顶栏右侧的吧按钮在首包落地前就靠它画（否则按钮"突然"出现，
  /// 用户 2026-09-25 实证）。深链无快照时仍等首包。
  var forumName = ""
  var forumAvatarURL: URL?
}

extension TiebaThreadSnapshot {
  /// 信息流卡片行 → 快照（点卡片时写入；与旧实现 setThreadSnapshot(thread) 同源）。
  init(row: TiebaFeedRowModel) {
    self.init()
    id = row.threadId
    forumName = row.forumName
    forumAvatarURL = row.forumAvatarURL
  }
}

@MainActor
enum TiebaThreadSnapshots {
  private static var cached: TiebaThreadSnapshot?

  static func set(_ snapshot: TiebaThreadSnapshot) {
    guard !snapshot.id.isEmpty else { return }
    cached = snapshot
  }

  /// 首帧消费一次：同 id 才命中并取走；id 不符不动缓存（留给它自己的帖子页）。
  static func consume(id: String) -> TiebaThreadSnapshot? {
    guard let snapshot = cached, snapshot.id == id else { return nil }
    cached = nil
    return snapshot
  }

  /// 内存告警/明确放弃转场时释放单槽。
  static func clear() {
    cached = nil
  }
}
