// TiebaThreadViewController 的第二片（由 TiebaThreadViewController.swift 拆出，逐字搬运；成员跨文件可见性只在确实被引用的那一处放宽）。

import UIKit

extension TiebaThreadViewController {
  func forumBarItems() -> [UIBarButtonItem]? {
    // 数据没落地时用快照（点卡片进帖必写）：否则首包前右侧是空的，首包一到吧按钮
    // 才"突然"出现（用户实证）。深链无快照时仍等首包。
    let forumName = thread?.forumName ?? knownSnapshot?.forumName ?? ""
    guard !forumName.isEmpty else { return nil }
    let label = "进入\(forumName)吧"
    let avatar = thread?.forumAvatar ?? knownSnapshot?.forumAvatarURL?.absoluteString ?? ""
    // 缓存命中即复用（签名 = 吧名|头像|是否显示吧名）：加载更多回复时 apply 会再调
    // syncNativeScreenChrome，若重建 customView，头像会重新异步加载而闪一下。
    let showsForumNameForCache = TiebaPreferenceSnapshot.bool("threadShowForumName", default: true)
    // 主题也进签名：深浅色切换要换 navTint / 头像占位底色，不能复用旧 item。
    let signature = "\(forumName)|\(avatar)|\(showsForumNameForCache)|\(TiebaChromeTheme.current.dark)"
    if let cachedForumBarSignature, cachedForumBarSignature == signature,
       let cachedForumBarItems {
      return cachedForumBarItems
    }
    func remember(_ items: [UIBarButtonItem]) -> [UIBarButtonItem] {
      cachedForumBarSignature = signature
      cachedForumBarItems = items
      return items
    }
    guard !avatar.isEmpty, let url = URL(string: avatar) else {
      // 缺吧头像：退化成通用头像符号（与原 headerRight 的 symbolItem 分支同语义）。
      let item = UIBarButtonItem(
        image: UIImage(systemName: "person.crop.circle"),
        style: .plain,
        target: nil,
        action: nil
      )
      item.accessibilityLabel = label
      item.accessibilityHint = "打开吧主页"
      item.primaryAction = UIAction { [weak self] _ in self?.openForum() }
      item.tintColor = TiebaChromeTheme.current.navTint
      return remember([item])
    }
    // 头像 + 吧名（issue #8）：只给头像时用户不知道当前是哪个吧，右侧直接带上
    // 吧名文字（随头像一起作为同一个 bar item 点击进吧）。吧名文字可由
    // 「设置 → 贴子 → 帖子页显示吧名」关闭（需求），关闭时只留头像。
    let showsForumName = showsForumNameForCache
    let item = TiebaThreadForumAvatarItem(frame: CGRect(x: 0, y: 0, width: 30, height: 30))
    item.setForumName(showsForumName ? forumName : "")
    let button = item.button
    button.accessibilityLabel = label
    button.accessibilityHint = "打开吧主页"
    button.load(url: url)
    button.onTap = { [weak self] in self?.openForum() }
    return remember([UIBarButtonItem(customView: item)])
  }

  private func openForum() {
    let name = thread?.forumName ?? knownSnapshot?.forumName ?? ""
    guard !name.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.forum(name: name, forumId: thread?.forumId ?? ""))
  }

  // MARK: - 浏览记录 / 收藏图片快照（原生 KV / SQLite，与旧实现同一份存储）

  func recordVisitIfNeeded() {
    guard !recordedVisit, let thread, !thread.id.isEmpty else { return }
    guard !TiebaPreferenceSnapshot.bool("incognitoMode", default: false) else { return }
    recordedVisit = true
    let now = Int(Date().timeIntervalSince1970 * 1000)
    let values: [[String: Any]] = [
      ["v": "thread"], ["v": thread.id], ["v": thread.forumId],
      ["v": thread.forumName], ["v": ""], ["v": thread.title],
      ["v": thread.authorName], ["v": thread.authorPortrait], ["v": now],
    ]
    Task.detached(priority: .utility) {
      let database = TiebaSQLite.mainDatabase
      _ = try? TiebaSQLite.shared.run(
        database: database,
        sql: "DELETE FROM visit_history WHERE type = ? AND thread_id = ?",
        params: [["v": "thread"], ["v": thread.id]]
      )
      _ = try? TiebaSQLite.shared.run(
        database: database,
        sql: """
          INSERT INTO visit_history (
            type, thread_id, forum_id, forum_name, avatar, title, author_name, author_portrait, timestamp
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        params: values
      )
      _ = try? TiebaSQLite.shared.run(
        database: database,
        sql: """
          DELETE FROM visit_history WHERE id NOT IN (
            SELECT id FROM visit_history ORDER BY timestamp DESC, id DESC LIMIT ?
          )
          """,
        params: [["v": 200]]
      )
    }
  }

  private static let favoriteImagesKey = "@tiebalite:favorite_images_v1"

  func saveFavoriteImages(threadId: String) {
    let images = (mainPost?.images ?? [])
      .map { $0.src.isEmpty ? $0.originSrc : $0.src }
      .filter { !$0.isEmpty }
      .prefix(6)
    guard !images.isEmpty else { return }
    var map = favoriteImagesMap()
    map[threadId] = Array(images)
    if map.count > 200 {
      for key in map.keys.prefix(map.count - 200) { map.removeValue(forKey: key) }
    }
    guard let data = try? JSONSerialization.data(withJSONObject: map),
          let text = String(data: data, encoding: .utf8) else { return }
    try? TiebaKvStore.shared.set(key: Self.favoriteImagesKey, value: text)
  }

  func removeFavoriteImages(threadId: String) {
    var map = favoriteImagesMap()
    guard map[threadId] != nil else { return }
    map.removeValue(forKey: threadId)
    guard let data = try? JSONSerialization.data(withJSONObject: map),
          let text = String(data: data, encoding: .utf8) else { return }
    try? TiebaKvStore.shared.set(key: Self.favoriteImagesKey, value: text)
  }

  private func favoriteImagesMap() -> [String: [String]] {
    guard let raw = TiebaKvStore.shared.get(key: Self.favoriteImagesKey),
          let data = raw.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: [String]]
    else { return [:] }
    return object
  }
}
