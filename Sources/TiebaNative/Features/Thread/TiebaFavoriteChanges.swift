import UIKit

/// 同一会话中的详情和收藏列表共享写入结果。只保存本次会话实际改过的帖子。
@MainActor
enum TiebaFavoriteChanges {
  struct State {
    let selected: Bool
    let pending: Bool
  }

  static let changed = Notification.Name("TiebaFavoriteChanges.changed")
  static let confirmed = Notification.Name("TiebaFavoriteChanges.confirmed")
  private static var owner = ""
  private static var epoch: UInt64 = 0
  private static var states: [String: State] = [:]

  static func state(_ id: String) -> State? {
    let uid = TiebaSession.activeUid
    if owner != uid || epoch != TiebaSession.currentSessionEpoch {
      states.removeAll()
      owner = uid
      epoch = TiebaSession.currentSessionEpoch
    }
    return states[id]
  }

  static func begin(_ id: String, selected: Bool) -> Bool {
    guard !id.isEmpty, state(id)?.pending != true, !owner.isEmpty else { return false }
    states[id] = State(selected: selected, pending: true)
    NotificationCenter.default.post(name: changed, object: id)
    return true
  }

  static func finish(_ id: String, selected: Bool, success: Bool, fromDetail: Bool = false) {
    guard state(id)?.pending == true else { return }
    states[id] = State(selected: selected, pending: false)
    NotificationCenter.default.post(name: changed, object: id)
    if success && fromDetail { NotificationCenter.default.post(name: confirmed, object: id) }
  }
}
