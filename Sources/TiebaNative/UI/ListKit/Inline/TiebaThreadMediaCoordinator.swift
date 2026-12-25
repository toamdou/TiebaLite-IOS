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
    /// 当前是否真的在播（模态覆盖只在播时暂停，关闭时只恢复被暂停的那些）。
    let isPlaying: (() -> Bool)?
    /// 模态关闭后恢复播放（与自动播放 resume 分开：用户手动起播的视频/语音也要恢复）。
    let modalResume: (() -> Void)?

    init(
      key: String,
      owner: AnyObject?,
      pause: @escaping () -> Void,
      resume: (() -> Void)?,
      isPlaying: (() -> Bool)?,
      modalResume: (() -> Void)?
    ) {
      self.key = key
      self.owner = owner
      self.hasOwner = owner != nil
      self.pause = pause
      self.resume = resume
      self.isPlaying = isPlaying
      self.modalResume = modalResume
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
  /// 图片查看器等模态覆盖期间挂起所有已注册媒体：查看器是 present 出来的，
  /// 底层列表仍在 window 内（可见性求交为真），只靠 visibleKeys 拦不住。
  private var modalSuspended = false
  /// 被模态暂停、待关闭后恢复播放的实例（只含暂停时真的在播的）。
  private var pausedByModal: Set<Token> = []

  private init() {}

  @discardableResult
  func register(
    key: String,
    owner: AnyObject? = nil,
    pause: @escaping () -> Void,
    resume: (() -> Void)? = nil,
    isPlaying: (() -> Bool)? = nil,
    modalResume: (() -> Void)? = nil
  ) -> Token {
    pruneStaleEntries()
    nextToken &+= 1
    let token = nextToken
    entries[token] = Entry(
      key: key,
      owner: owner,
      pause: pause,
      resume: resume,
      isPlaying: isPlaying,
      modalResume: modalResume
    )
    // 可见性已上报过后才注册的媒体（行复用时才 configure）/ 模态覆盖期间注册的：
    // 不自动起播（autoplay 查 isVisible 也返回 false），并按需暂停。
    if modalSuspended {
      if isPlaying?() == true {
        pausedByModal.insert(token)
        pause()
      }
    } else if let visibleKeys, !visibleKeys.contains(key) {
      pause()
    }
    return token
  }

  /// 按实例 token 注销（优先使用；不会误删同 URL 的其它实例）。
  func unregister(token: Token) {
    entries[token] = nil
    pausedByModal.remove(token)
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
      pausedByModal.remove(token)
      if activeToken == token {
        activeToken = nil
        activeKey = nil
      }
    }
  }

  /// 模态查看器开关：覆盖时暂停正在播的视频/语音，关闭后仅恢复原先在播的实例。
  /// 成对幂等；未注册/已复用释放的实例会被跳过。
  func setModalSuspended(_ suspended: Bool) {
    guard modalSuspended != suspended else { return }
    modalSuspended = suspended
    if suspended {
      pausedByModal.removeAll(keepingCapacity: true)
      let snapshot = Array(entries)
      for (token, entry) in snapshot where entry.isPlaying?() == true {
        pausedByModal.insert(token)
        entry.pause()
      }
      return
    }
    let tokens = pausedByModal
    pausedByModal.removeAll(keepingCapacity: true)
    for token in tokens {
      guard let entry = entries[token], !entry.isStale else { continue }
      // 查看器打开期间列表仍可能由上层的揭示移位程序性滚动：已不在可视集的不要恢复。
      if let visibleKeys, !visibleKeys.contains(entry.key) { continue }
      entry.modalResume?()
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
      // 模态覆盖期间可见的也不 resume（查看器关闭时统一恢复）。
      for entry in snapshot {
        if keys.contains(entry.key) {
          if !modalSuspended {
            entry.resume?()
          }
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
      } else if !wasVisible && nowVisible, let resume = entry.resume, !modalSuspended {
        resume()
      }
    }
  }

  /// 自动起播前查可见性：预取/复用的行可能已经上报过可视集且不在其中；
  /// 模态查看器覆盖期间一律视为不可见（避免底层行新起播）。
  func isVisible(key: String) -> Bool {
    guard !modalSuspended else { return false }
    guard let visibleKeys else { return true }
    return visibleKeys.contains(key)
  }

  /// 清理 owner 已释放但漏了 unregister 的句柄（视图 deinit 正常也会主动注销，这里兜底）。
  private func pruneStaleEntries() {
    guard !entries.isEmpty else { return }
    let staleTokens = entries.compactMap { $0.value.isStale ? $0.key : nil }
    for token in staleTokens {
      entries[token] = nil
      pausedByModal.remove(token)
      if activeToken == token {
        activeToken = nil
        activeKey = nil
      }
    }
  }
}
