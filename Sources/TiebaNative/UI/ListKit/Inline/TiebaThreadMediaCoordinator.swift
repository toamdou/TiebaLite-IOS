// 从 TiebaPostRowInline.swift 拆出（按类型分文件，纯搬运、整类型逐字搬走）。

import Foundation

// MARK: - 媒体互斥 / 离屏暂停（原 mediaBusStore 的原生等价）

@MainActor
final class TiebaThreadMediaCoordinator {
  static let shared = TiebaThreadMediaCoordinator()

  /// 单个视图实例的注册标识。同一个 URL key 可能同时对应多个视图实例（复用残留、
  /// 同帖多楼同视频/同语音），句柄必须按实例 token 区分；可见性仍按 key（URL）匹配。
  typealias Token = UInt64

  private final class Entry {
    let key: String
    weak var owner: AnyObject?
    let hasOwner: Bool
    let pause: () -> Void
    let resume: (() -> Void)?

    init(key: String, owner: AnyObject?, pause: @escaping () -> Void, resume: (() -> Void)?) {
      self.key = key
      self.owner = owner
      self.hasOwner = owner != nil
      self.pause = pause
      self.resume = resume
    }

    var isStale: Bool {
      hasOwner && owner == nil
    }
  }

  private var nextToken: Token = 0
  private var entries: [Token: Entry] = [:]
  private var activeToken: Token?
  private var activeKey: String?
  private var visibleKeys: Set<String>?

  private init() {}

  @discardableResult
  func register(
    key: String,
    owner: AnyObject? = nil,
    pause: @escaping () -> Void,
    resume: (() -> Void)? = nil
  ) -> Token {
    pruneStaleEntries()
    nextToken &+= 1
    let token = nextToken
    entries[token] = Entry(key: key, owner: owner, pause: pause, resume: resume)
    // 可见性已上报过后才注册的媒体（行复用时才 configure）：不在可视集就先暂停。
    if let visibleKeys, !visibleKeys.contains(key) {
      pause()
    }
    return token
  }

  /// 按实例 token 注销（优先使用；不会误删同 URL 的其它实例）。
  func unregister(token: Token) {
    entries[token] = nil
    if activeToken == token {
      activeToken = nil
      activeKey = nil
    }
  }

  /// 兼容旧入口：删除所有匹配 key 的实例。新调用点应保存 `register` 返回的 token。
  func unregister(key: String) {
    for token in Array(entries.keys) {
      guard let entry = entries[token], entry.key == key else { continue }
      entries[token] = nil
      if activeToken == token {
        activeToken = nil
        activeKey = nil
      }
    }
  }

  /// 抢占总线（后激活者胜）；旧的 active 立即暂停。
  func activate(token: Token) {
    pruneStaleEntries()
    guard let entry = entries[token] else { return }
    let previous = activeToken
    activeToken = token
    activeKey = entry.key
    if let previous, previous != token, let prev = entries[previous] {
      prev.pause()
    }
  }

  /// 兼容旧入口：按 key 激活该 key 的已注册实例。
  func activate(key: String) {
    pruneStaleEntries()
    guard let match = entries.first(where: { $0.value.key == key }) else { return }
    activate(token: match.key)
  }

  func deactivate(token: Token) {
    if activeToken == token {
      activeToken = nil
      activeKey = nil
    }
  }

  func deactivate(key: String) {
    if activeKey == key {
      activeToken = nil
      activeKey = nil
    }
  }

  /// 列表层上报可视媒体 key；nil = 未接入可见性（视为全部可见）。
  func setVisibleKeys(_ keys: Set<String>?) {
    pruneStaleEntries()
    let previous = visibleKeys
    // 合并重复上报：同一集合（或都未上报）不重复遍历/暂停/恢复。
    guard previous != keys else { return }
    visibleKeys = keys
    guard let keys else { return }
    // 只对可见性真正翻转的实例调 pause/resume（仍可见的实例不再重复 resume）。
    let snapshot = Array(entries.values)
    if previous == nil {
      // 首次上报（之前按「未接入可见性」）：保持旧语义，离屏 pause、可见 resume 各触发一次。
      for entry in snapshot {
        if keys.contains(entry.key) {
          entry.resume?()
        } else {
          entry.pause()
        }
      }
      return
    }
    for entry in snapshot {
      let wasVisible = previous?.contains(entry.key) ?? true
      let nowVisible = keys.contains(entry.key)
      if wasVisible && !nowVisible {
        entry.pause()
      } else if !wasVisible && nowVisible, let resume = entry.resume {
        resume()
      }
    }
  }

  /// 自动起播前查可见性：预取/复用的行可能已经上报过可视集且不在其中。
  func isVisible(key: String) -> Bool {
    guard let visibleKeys else { return true }
    return visibleKeys.contains(key)
  }

  /// 清理 owner 已释放但漏了 unregister 的句柄（视图 deinit 正常也会主动注销，这里兜底）。
  private func pruneStaleEntries() {
    guard !entries.isEmpty else { return }
    let staleTokens = entries.compactMap { $0.value.isStale ? $0.key : nil }
    for token in staleTokens {
      entries[token] = nil
      if activeToken == token {
        activeToken = nil
        activeKey = nil
      }
    }
  }
}
