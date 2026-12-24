import UIKit

/// 屏蔽设置（旧实现）：分段 = 屏蔽词 / 屏蔽用户 / 黑名单 / 屏蔽吧。
///
/// 本地屏蔽项读写原生 KV（TiebaBlockStore，与旧实现屏蔽存储同一份）；
/// 云端黑名单/屏蔽吧走 TiebaSocialAPI。⚠️ 旧实现侧的屏蔽过滤缓存只认它自己写入的
/// 变更（blockEvents），原生写入不会让它失效——本页增删在其消费者删除前对
/// 旧渲染的列表要到下次启动才生效（迁移报告已点名）。
final class TiebaBlockSettingsViewController: TiebaFormPageController {
  private enum Tab: String, CaseIterable {
    case keyword
    case user
    case blacklist
    case forums

    var label: String {
      switch self {
      case .keyword: return "屏蔽词"
      case .user: return "屏蔽用户"
      case .blacklist: return "黑名单"
      case .forums: return "屏蔽吧"
      }
    }
  }

  private enum LoadState {
    case loading
    case loaded
    case failed
  }

  private var activeTab: Tab = .keyword
  private var words: [TiebaBlockedWord] = []
  private var users: [TiebaBlockedUser] = []
  private var input = ""
  private var isRegex = false
  private var isWhitelist = false
  private var blacklist: [TiebaSocialAPI.BlacklistUser] = []
  private var blacklistState: LoadState = .loading
  private var removingUid: String?
  private var dislikeForums: [TiebaSocialAPI.DislikeForum] = []
  private var dislikeState: LoadState = .loading
  /// 云端列表与解除请求：离屏/出栈时取消，避免旧回包写回已离屏页面。
  private var blacklistTask: Task<Void, Never>?
  private var dislikeTask: Task<Void, Never>?
  private var removeTask: Task<Void, Never>?

  /// 本页跟导航壳主题（不是偏好直读），并取壳主题色。
  override var formIsDark: Bool { TiebaChromeTheme.current.dark }
  override var formTintHex: String? {
    let themeName = TiebaPreferenceSnapshot.string(formIsDark ? "darkTheme" : "lightTheme") ?? "default"
    guard themeName != "default" else { return nil }
    return TiebaFormListView.hexString(from: TiebaChromeTheme.current.tint)
  }

  override func viewDidLoad() {
    // 基类 viewDidLoad 末尾会 reload()：本地数据先就绪，避免首帧空表再刷一次。
    words = TiebaBlockStore.words()
    users = TiebaBlockStore.users()
    super.viewDidLoad()
    let center = NotificationCenter.default
    center.addObserver(
      self,
      selector: #selector(handleKeyboardFrameChange(_:)),
      name: UIResponder.keyboardWillChangeFrameNotification,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(handleKeyboardWillHide(_:)),
      name: UIResponder.keyboardWillHideNotification,
      object: nil
    )
    loadBlacklist()
    loadDislikeForums()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed
    else { return }
    blacklistTask?.cancel()
    blacklistTask = nil
    dislikeTask?.cancel()
    dislikeTask = nil
    removeTask?.cancel()
    removeTask = nil
    removingUid = nil
  }

  isolated deinit {
    blacklistTask?.cancel()
    dislikeTask?.cancel()
    removeTask?.cancel()
  }

  // MARK: - 行模型

  override func makeSections(dark: Bool) -> [TiebaFormSection] {
    var sections = [TiebaFormSection(
      rows: [TiebaFormRow(
        id: "tab",
        kind: .segmented,
        value: activeTab.rawValue,
        options: Tab.allCases.map { TiebaFormOption(value: $0.rawValue, label: $0.label) }
      )]
    )]
    switch activeTab {
    case .keyword, .user:
      sections.append(addSection())
      sections.append(localSection())
    case .blacklist:
      sections.append(TiebaFormSection(
        title: "云端黑名单",
        footer: "由贴吧服务端维护的社交黑名单，与本地屏蔽相互独立。",
        rows: blacklistRows()
      ))
    case .forums:
      sections.append(TiebaFormSection(
        title: "屏蔽吧（云端）",
        footer: "由贴吧服务端记录，解除请在贴吧客户端中操作。",
        rows: dislikeRows()
      ))
    }
    return sections
  }

  private func addSection() -> TiebaFormSection {
    var rows = [TiebaFormRow(
      id: "input",
      kind: .textField,
      value: input,
      placeholder: activeTab == .keyword ? "输入屏蔽关键词" : "输入用户ID"
    )]
    if activeTab == .keyword {
      rows.append(TiebaFormRow(id: "regex", kind: .toggle, title: "使用正则表达式", value: isRegex ? "1" : "0"))
      rows.append(TiebaFormRow(id: "whitelist", kind: .toggle, title: "设为白名单", value: isWhitelist ? "1" : "0"))
    }
    rows.append(TiebaFormRow(id: "add", kind: .button, title: "添加", icon: "plus.circle.fill"))
    return TiebaFormSection(title: activeTab == .keyword ? "添加屏蔽词" : "添加屏蔽用户", rows: rows)
  }

  /// 本地屏蔽项：menu 行（副标题显示 正则/白名单）+ 行尾 ellipsis 删除菜单；
  /// 点行本体与旧版一致弹「移除屏蔽项」确认框。
  private func localSection() -> TiebaFormSection {
    var rows: [TiebaFormRow]
    if activeTab == .keyword {
      rows = words.map { word in
        var tags: [String] = []
        if word.isRegex == true { tags.append("正则") }
        if word.isWhitelist { tags.append("白名单") }
        let subtitle = tags.joined(separator: " · ")
        return TiebaFormRow(
          id: "word:\(word.id)",
          kind: .menu,
          title: word.keyword,
          subtitle: subtitle,
          menuItems: [TiebaFormMenuItem(id: "delete", title: "删除", destructive: true)]
        )
      }
    } else {
      rows = users.map { user in
        TiebaFormRow(
          id: "user:\(user.uid)",
          kind: .menu,
          title: user.username ?? user.uid,
          menuItems: [TiebaFormMenuItem(id: "delete", title: "删除", destructive: true)]
        )
      }
    }
    if rows.isEmpty { rows = [TiebaFormRow(id: "empty", kind: .text, title: "暂无屏蔽项")] }
    let title = activeTab == .keyword ? "屏蔽词列表 (\(words.count))" : "屏蔽用户 (\(users.count))"
    return TiebaFormSection(title: title, rows: rows)
  }

  private func blacklistRows() -> [TiebaFormRow] {
    switch blacklistState {
    case .loading:
      return [TiebaFormRow(id: "loading", kind: .spinner)]
    case .failed:
      return errorRows("云端黑名单加载失败", retry: "retryBlacklist")
    case .loaded:
      if blacklist.isEmpty {
        return [TiebaFormRow(
          id: "emptyBlacklist",
          kind: .empty,
          title: "暂无云端黑名单",
          subtitle: "你还没有在贴吧服务端拉黑过用户",
          icon: "person.crop.circle.badge.xmark"
        )]
      }
      return blacklist.map { user in
        TiebaFormRow(
          id: "blacklist:\(user.uid)",
          kind: .avatar,
          title: user.displayName,
          subtitle: blacklistDetail(user),
          avatarURL: TiebaSimpleRowParser.avatarURL(user.portrait)?.absoluteString ?? "",
          initials: String(user.displayName.prefix(1)),
          trailingStyle: "button",
          trailingIcon: "minus.circle.fill",
          trailingColor: TiebaFormColor.resolve("systemRed"),
          trailingBusy: removingUid == user.uid,
          trailingDisabled: removingUid != nil
        )
      }
    }
  }

  private func dislikeRows() -> [TiebaFormRow] {
    switch dislikeState {
    case .loading:
      return [TiebaFormRow(id: "loading", kind: .spinner)]
    case .failed:
      return errorRows("屏蔽吧列表加载失败", retry: "retryDislike")
    case .loaded:
      if dislikeForums.isEmpty {
        return [TiebaFormRow(
          id: "emptyDislike",
          kind: .empty,
          title: "暂无屏蔽吧",
          subtitle: "未发现被屏蔽的贴吧",
          icon: "hand.raised.fill"
        )]
      }
      return dislikeForums.map { forum in
        TiebaFormRow(
          id: "dislike:\(forum.fid)",
          kind: .avatar,
          title: forum.fname,
          subtitle: "\(TiebaForumFormat.count(forum.memberNum)) 成员 · \(TiebaForumFormat.count(forum.postNum)) 帖子",
          initials: String(forum.fname.prefix(1)),
          trailingStyle: "text",
          trailingTitle: "需在贴吧客户端解除"
        )
      }
    }
  }

  private func errorRows(_ text: String, retry: String) -> [TiebaFormRow] {
    [
      TiebaFormRow(
        id: "\(retry)Text",
        kind: .text,
        title: text,
        override: TiebaFormColor.resolve("secondaryLabel"),
        textStyle: "subheadline"
      ),
      TiebaFormRow(id: retry, kind: .button, title: "重试", icon: "arrow.clockwise"),
    ]
  }

  private func blacklistDetail(_ user: TiebaSocialAPI.BlacklistUser) -> String {
    var base = (!user.userName.isEmpty && !user.nickName.isEmpty) ? "@\(user.userName)" : "UID \(user.uid)"
    let type = Self.blacklistTypeLabel(user.btype)
    if !type.isEmpty { base += " · \(type)" }
    return base
  }

  /// 原 blacklistTypeLabel：btype 位串 → 中文标签。
  private static func blacklistTypeLabel(_ btype: String) -> String {
    let map = ["FOLLOW": "禁关注", "INTERACT": "禁互动", "CHAT": "禁聊天"]
    return btype.split(separator: ",").map { map[String($0)] ?? String($0) }.joined(separator: "/")
  }

  // MARK: - 动作

  override func handle(_ event: TiebaFormEvent) {
    switch event {
    case .press(let id):
      handleRowPress(id)
    case .toggle(let id, let value):
      handleToggle(id, value)
    case .pick(let id, let value):
      handlePick(id, value)
    case .text(_, let value):
      input = value
    default:
      break
    }
  }

  private func handlePick(_ id: String, _ value: String) {
    if id == "tab", let next = Tab(rawValue: value) {
      activeTab = next
      input = ""
      isRegex = false
      isWhitelist = false
      view.endEditing(true)
      reload()
      return
    }
    // 行尾 ellipsis 菜单的删除项（menu 行）
    if value == "delete", id.hasPrefix("word:") || id.hasPrefix("user:") {
      promptRemoveLocal(id)
    }
  }

  /// 两个开关是页面内状态（不是偏好键）：就地回推，不整表重建。
  private func handleToggle(_ id: String, _ value: Bool) {
    if id == "regex" { isRegex = value }
    if id == "whitelist" { isWhitelist = value }
    form.setValue(id: id, value: value ? "1" : "0")
  }

  private func handleRowPress(_ id: String) {
    switch id {
    case "add":
      add()
    case "retryBlacklist":
      loadBlacklist()
    case "retryDislike":
      loadDislikeForums()
    default:
      if id.hasPrefix("blacklist:") {
        promptRemoveBlacklist(uid: String(id.dropFirst("blacklist:".count)))
      } else if id.hasPrefix("word:") || id.hasPrefix("user:") {
        promptRemoveLocal(id)
      }
    }
  }

  private func add() {
    let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty else {
      presentAlert("提示", activeTab == .keyword ? "请输入屏蔽关键词" : "请输入用户ID")
      return
    }
    if activeTab == .keyword {
      if isRegex, (try? NSRegularExpression(pattern: raw)) == nil {
        presentAlert("正则表达式无效", "请输入有效的正则表达式")
        return
      }
      if words.contains(where: { $0.keyword == raw }) {
        presentAlert("提示", "该屏蔽词已在列表中")
        return
      }
      let word = TiebaBlockedWord(
        id: Self.timestampId(),
        keyword: raw,
        isRegex: isRegex,
        category: isWhitelist ? "whitelist" : "blacklist"
      )
      do {
        try TiebaBlockStore.add(word: word)
      } catch {
        TiebaSceneHaptics.fire("action-fail")
        presentAlert("添加失败", message(for: error))
        return
      }
      if !words.contains(where: { $0.keyword == raw }) { words.append(word) }
    } else {
      guard Self.isValidUid(raw) else {
        presentAlert("用户ID无效", "请输入纯数字的贴吧号")
        return
      }
      if users.contains(where: { $0.uid == raw }) {
        presentAlert("提示", "该用户已在屏蔽列表中")
        return
      }
      let user = TiebaBlockedUser(id: Self.timestampId(), uid: raw)
      do {
        try TiebaBlockStore.add(user: user)
      } catch {
        TiebaSceneHaptics.fire("action-fail")
        presentAlert("添加失败", message(for: error))
        return
      }
      if !users.contains(where: { $0.uid == raw }) { users.append(user) }
    }
    input = ""
    isRegex = false
    isWhitelist = false
    TiebaSceneHaptics.fire("action-success")
    // 受控输入行只在非第一响应者时写回（TiebaFormListView 的既有约束）：
    // 先收键盘，重置后的空值才会落到输入框。
    view.endEditing(true)
    reload()
  }

  /// 旧版 ConfirmationDialog：标题「移除屏蔽项」+「确定要移除此屏蔽项吗？」+
  /// 删除（destructive）/取消。
  private func promptRemoveLocal(_ id: String) {
    let alert = UIAlertController(title: "移除屏蔽项", message: "确定要移除此屏蔽项吗？", preferredStyle: .actionSheet)
    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
    alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
      self?.removeLocal(id)
    })
    presentActionSheet(alert)
  }

  private func removeLocal(_ id: String) {
    let isWord = id.hasPrefix("word:")
    let target = String(id.dropFirst(isWord ? "word:".count : "user:".count))
    do {
      if isWord {
        try TiebaBlockStore.removeWord(id: target)
        words.removeAll { $0.id == target }
      } else {
        try TiebaBlockStore.removeUser(uid: target)
        users.removeAll { $0.uid == target }
      }
      TiebaSceneHaptics.fire("action-success")
      reload()
    } catch {
      TiebaSceneHaptics.fire("action-fail")
      presentAlert("删除失败", message(for: error))
    }
  }

  private func promptRemoveBlacklist(uid: String) {
    guard removingUid == nil, let user = blacklist.first(where: { $0.uid == uid }) else { return }
    let alert = UIAlertController(
      title: "解除云端黑名单",
      message: "确定要解除对「\(user.displayName)」的黑名单吗？",
      preferredStyle: .actionSheet
    )
    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
    alert.addAction(UIAlertAction(title: "解除", style: .destructive) { [weak self] _ in
      self?.removeBlacklist(uid)
    })
    presentActionSheet(alert)
  }

  /// iPad 上 actionSheet 必须有 popover 锚点（缺失会崩）。
  private func presentActionSheet(_ alert: UIAlertController) {
    if let popover = alert.popoverPresentationController {
      popover.sourceView = view
      popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
    }
    present(alert, animated: true)
  }

  private func removeBlacklist(_ uid: String) {
    guard removingUid == nil else { return }
    TiebaSceneHaptics.fire("destructive")
    removingUid = uid
    reload()
    removeTask?.cancel()
    removeTask = Task { @MainActor [weak self] in
      do {
        try await TiebaSocialAPI.removeBlacklist(uid: uid)
        guard let self, !Task.isCancelled else { return }
        self.blacklist.removeAll { $0.uid == uid }
        TiebaSceneHaptics.fire("action-success")
      } catch {
        guard let self, !Task.isCancelled else { return }
        TiebaSceneHaptics.fire("action-fail")
        self.presentAlert("解除失败", message(for: error))
      }
      guard let self else { return }
      self.removingUid = nil
      self.removeTask = nil
      self.reload()
    }
  }

  // MARK: - 数据

  private func loadBlacklist() {
    blacklistTask?.cancel()
    blacklistState = .loading
    // 只有当前正看黑名单分段才需要刷表单；后台拉完/加载中不重建无关分段的整张表。
    if activeTab == .blacklist { reload() }
    blacklistTask = Task { @MainActor [weak self] in
      do {
        let list = try await TiebaSocialAPI.blacklist()
        guard let self, !Task.isCancelled else { return }
        self.blacklist = list
        self.blacklistState = .loaded
      } catch {
        guard let self, !Task.isCancelled else { return }
        self.blacklistState = .failed
      }
      guard let self else { return }
      self.blacklistTask = nil
      if self.activeTab == .blacklist { self.reload() }
    }
  }

  private func loadDislikeForums() {
    dislikeTask?.cancel()
    dislikeState = .loading
    if activeTab == .forums { reload() }
    dislikeTask = Task { @MainActor [weak self] in
      do {
        let list = try await TiebaSocialAPI.dislikeForums(pn: 1, rn: 50)
        guard let self, !Task.isCancelled else { return }
        self.dislikeForums = list
        self.dislikeState = .loaded
      } catch {
        guard let self, !Task.isCancelled else { return }
        self.dislikeState = .failed
      }
      guard let self else { return }
      self.dislikeTask = nil
      if self.activeTab == .forums { self.reload() }
    }
  }

  // MARK: - 工具

  private func presentAlert(_ title: String, _ message: String) {
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "确定", style: .default))
    present(alert, animated: true)
  }

  /// 旧文案约定：无服务端/本地错误描述时用「网络错误，请稍后重试」。
  private func message(for error: Error) -> String {
    (error as? LocalizedError)?.errorDescription ?? "网络错误，请稍后重试"
  }

  // MARK: - 键盘避让

  @objc private func handleKeyboardFrameChange(_ note: Notification) {
    guard let view = viewIfLoaded, view.window != nil,
      let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
    else { return }
    let converted = view.convert(frame, from: nil)
    // 只认贴底停靠键盘；iPad 浮动/分屏键盘悬空时不抬内白。
    let docked = converted.maxY >= view.bounds.maxY - 1
      && converted.maxX > view.bounds.minX && converted.minX < view.bounds.maxX
    applyKeyboardOverlap(docked ? max(0, view.bounds.maxY - converted.minY) : 0, note: note)
  }

  @objc private func handleKeyboardWillHide(_ note: Notification) {
    guard viewIfLoaded?.window != nil else { return }
    applyKeyboardOverlap(0, note: note)
  }

  /// 把键盘遮挡折进底部安全区：表单表格自动内白/滚动条随之抬高，输入行可滚到键盘上方。
  private func applyKeyboardOverlap(_ overlap: CGFloat, note: Notification) {
    guard let view = viewIfLoaded else { return }
    let baseBottom = max(view.safeAreaInsets.bottom - additionalSafeAreaInsets.bottom, 0)
    let target = max(baseBottom, overlap)
    let extra = max(0, target - baseBottom)
    guard abs(additionalSafeAreaInsets.bottom - extra) > 0.5 else { return }
    let duration =
      (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
    let curve =
      (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt) ?? 7
    UIView.animate(
      withDuration: duration,
      delay: 0,
      options: [UIView.AnimationOptions(rawValue: curve << 16), .beginFromCurrentState]
    ) {
      var insets = self.additionalSafeAreaInsets
      insets.bottom = extra
      self.additionalSafeAreaInsets = insets
      view.layoutIfNeeded()
    }
  }

  /// 贴吧号：1…20 位 ASCII 数字（与搜索页 uid 精准命中口径一致）。
  private static func isValidUid(_ text: String) -> Bool {
    (1...20).contains(text.count) && text.allSatisfy { $0.isASCII && $0.isNumber }
  }

  /// 原 id: Date.now().toString()
  private static func timestampId() -> String {
    String(Int(Date().timeIntervalSince1970 * 1000))
  }
}
