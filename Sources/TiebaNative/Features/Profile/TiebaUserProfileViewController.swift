// 用户主页（原 src/app/user/[uid].tsx）：资料卡 + 分段（贴子/回复/关注的吧）+
// 信息流卡片行 / 吧行；关注、拉黑、UID 复制、主页分享、粉丝关注列表全原生。
//
// 数据 TiebaProfileAPI；行渲染 TiebaKindListContentView（feed 行复用
// TiebaFeedRowView/TiebaRowMetrics，吧行走 TiebaSimpleRows 的 user 变体），
// 资料卡 = TiebaUserProfileHeaderView（滚动头，挂 headerSpec 的 userProfile）。
import UIKit

final class TiebaUserProfileViewController: UIViewController, TiebaNativeScreen {
  var screenTitle: String? { detail?.displayName }
  var screenRightBarItems: [UIBarButtonItem]? { (shareBarItem() ?? []) + forumCardBarItem() }

  private let uid: String
  private let list = TiebaKindListContentView()
  private let stateView = UIContentUnavailableView(configuration: .loading())
  /// 首屏资料骨架（原 user/[uid].tsx SkeletonList variant="row" count={8}）
  private let skeletonView = TiebaSkeletonList(variant: .row, count: 8)
  private let pill = TiebaPhotoBrowserPillView()

  private var detail: TiebaProfileDetail?
  private var isFollowing = false
  private var isBlocked = false
  private var isOwn = false
  private var activeTab: String
  private var rows: [[String: Any]] = []
  private var page = 1
  private var hasMore = false
  private var isLoading = false
  private var isLoadingMore = false
  private var isUserRefresh = false
  private var loadSeq = 0
  /// 行页发布（页键守卫 + 整页后台测量都收敛在 driver）。
  private lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "user-\(uid)")
  private var expandedKeys: Set<String> = []
  private var likeMirror: [String: Bool] = [:]
  /// 头像补齐后的合并重推任务（见 scheduleAvatarRepublish）。
  private var avatarRepublishWork: DispatchWorkItem?
  /// F-F：带吧上下文的入口（收到的赞等）进来时可选项展示该用户「在本吧等级」。
  private var forumContext: TiebaForumLevelContext?
  private var forumCard: TiebaUserCardAPI.ForumUserCard?
  private var forumCardRequested = false

  private static let tabs: [(label: String, value: String)] = [
    ("贴子", "threads"), ("回复", "replies"), ("关注的吧", "forums"),
  ]

  /// 页面级栅格：内容列只保留**一层** 16pt 内缩（列表 horizontalInset 归零，
  /// 16pt 由行内 paddingH 统一产出，页头/骨架沿同一栅格，不再叠成 20/22pt）。
  private enum Metrics {
    /// 资料卡上方留白 = 8 + 4 = 12（Space 令牌组合，与旧版视觉同值）。
    static let headerTopGap: CGFloat = TiebaDesignSystem.Space.s + TiebaDesignSystem.Space.xs
    /// 内容列左右内缩：全页唯一一层。
    static let contentInsetH: CGFloat = TiebaDesignSystem.Space.m
  }

  init(uid: String, tab: String) {
    self.uid = uid
    self.activeTab = ["threads", "replies", "forums"].contains(tab) ? tab : "threads"
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaChromeTheme.current.background
    applyPalette()
    forumContext = TiebaUserCardBridge.consumeProfileContext(matching: uid)
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    list.isHidden = true
    stateView.isHidden = true
    skeletonView.isHidden = true
    registerBlockedState()
    for subview in [list, stateView, skeletonView, pill] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    NSLayoutConstraint.activate([
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: view.topAnchor),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: view.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      skeletonView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      skeletonView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      skeletonView.topAnchor.constraint(equalTo: view.topAnchor),
      skeletonView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      pill.bottomAnchor.constraint(
        equalTo: view.safeAreaLayoutGuide.bottomAnchor,
        constant: -TiebaDesignSystem.Space.l
      ),
      pill.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.floatingMaxWidth),
    ])
    reload()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyInsets()
    // 行宽契约 = 列表宽 − 2×horizontalInset（列表内缩恒 0，宽度直接用 list 宽）。
    driver.updateWidth(list.bounds.width - list.horizontalInset * 2)
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyInsets()
  }

  private func applyInsets() {
    // 顶部让位 = 状态栏 + 导航栏 + 资料卡上方留白。
    let top = view.safeAreaInsets.top + Metrics.headerTopGap
    list.contentInsetTop = top
    list.contentInsetBottom = view.safeAreaInsets.bottom + TiebaDesignSystem.Space.l
    // 骨架与真实行同栅格：左右各一层 16pt（Space.m），不再与行内 padding 叠第二层。
    skeletonView.contentInsets = UIEdgeInsets(
      top: top,
      left: Metrics.contentInsetH,
      bottom: TiebaDesignSystem.Space.l,
      right: Metrics.contentInsetH
    )
  }

  // MARK: - 数据

  @objc private func reload() {
    guard !isLoading else {
      list.endRefreshing()
      return
    }
    guard !uid.isEmpty else {
      list.endRefreshing()
      showState(.error("缺少用户 ID"))
      return
    }
    isLoading = true
    if detail == nil { showState(.loading) }
    Task { @MainActor in
      defer {
        isLoading = false
        isUserRefresh = false
        list.endRefreshing()
      }
      // 列表 tab 校正要在并发前定下来（loadList 一进去就读 activeTab）：回复 tab
      // 只在本人主页存在，别人的主页被指到 replies 时回落贴子（旧页同判据）。
      if uid != TiebaBackgroundSnapshot.shared.uid, activeTab == "replies" { activeTab = "threads" }
      // 资料卡与第一页列表**并发**（原来 profile → userpost 串两个 RTT，首屏白等
      // 一个来回）。两边都回来后各走各的落地：列表落地在 loadList 里。
      async let profileTask = TiebaProfileAPI.profile(uid: uid)
      async let listTask: Void = loadList(reset: true)
      do {
        let result = try await profileTask
        detail = result
        isFollowing = result.isConcerned
        isOwn = result.uid == TiebaBackgroundSnapshot.shared.uid
        if !isOwn, activeTab == "replies" { activeTab = "threads" }
        // 行还没测量落地时不让位：列表行由 loadList 另路发布，数据到手 ≠ 行能画，
        // 这里提前让位就是页头先画出来、正文空白。
        list.revealWhenReady { [weak self] in
          self?.stateView.isHidden = true
          self?.skeletonView.isHidden = true
          self?.list.isHidden = false
        }
        syncHeader()
        loadForumCardIfNeeded()
        // 标题来自资料卡（路由表标题为空），到数据后让壳重刷一次。
        (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
        await listTask
        if isUserRefresh { TiebaSceneHaptics.fire("toggle") }
      } catch {
        if detail == nil {
          showState(.error(error.localizedDescription))
        } else {
          pill.showResult(success: false, text: "主页信息刷新失败")
        }
      }
    }
  }

  /// 列表加载（reset = 回第 1 页；否则追加下一页）。
  private func loadList(reset: Bool) async {
    let seq = reset ? (loadSeq + 1) : loadSeq
    if reset { loadSeq += 1 }
    let tab = activeTab
    if reset { page = 1 }
    let targetPage = reset ? 1 : page + 1
    do {
      let result = try await fetch(tab: tab, page: targetPage)
      guard seq == loadSeq, tab == activeTab else { return }
      if reset {
        rows = result.rows
        rowItems = result.items
        page = 1
        expandedKeys.removeAll()
      } else {
        rows.append(contentsOf: result.rows)
        // 与 rows 严格同序同步追加：rowItems 曾是「整表替换」，翻到第 2 页后
        // 前半段行的点击索引会错位/越界（旧页被新页 items 顶掉）。
        rowItems.append(contentsOf: result.items)
        page = targetPage
      }
      hasMore = result.hasMore
      // 吧头像补齐（userPost 不下发吧头像）：命中先写回行，未命中异步拉取后重推。
      if tab != "forums" {
        fillCachedForumAvatars()
        ensureForumAvatars(seq: seq, tab: tab)
      }
      // 分页同页键重推（换页键会整页重测）；刷新/切 tab 才换页键。
      publish(fresh: reset)
    } catch {
      guard seq == loadSeq, tab == activeTab else { return }
      if reset {
        rows = []
        rowItems = []
        hasMore = false
        page = 1
        publish(fresh: true)
        pill.showResult(success: false, text: error.localizedDescription)
      } else {
        pill.showResult(success: false, text: "加载失败")
      }
    }
    list.footerState = hasMore ? .more : .none
  }

  private struct FetchResult {
    var rows: [[String: Any]]
    var items: [Any]
    var hasMore: Bool
  }

  /// 行源数据（与 rows 同序，用于点击定位；吧 tab 为 nil 占位）。
  private var rowItems: [Any] = []

  private func fetch(tab: String, page: Int) async throws -> FetchResult {
    switch tab {
    case "forums":
      let result = try await TiebaProfileAPI.likedForums(uid: uid, page: page)
      return FetchResult(
        rows: result.items.map(forumRow),
        items: result.items,
        hasMore: result.hasMore
      )
    default:
      let result = try await TiebaProfileAPI.posts(
        uid: uid,
        page: page,
        isThread: tab == "threads",
        detail: detail
      )
      let prepared = result.rows.map { row -> [String: Any] in
        var next = row
        next["kind"] = TiebaKindRowKind.feed.rawValue
        next["timeType"] = "create"
        next["showForumPill"] = true
        // 正文列与头像左对齐（与动态流/搜索同一档；偏好 cardContentFlush 是总开关）
        next["flushContent"] = true
        next["expanded"] = expandedKeys.contains(rowKey(row))
        next["closeMenuOptions"] = ["block", "copy-title"]
        next["imageContextMenu"] = true
        next.merge(TiebaFeedRowPreferences.current()) { _, new in new }
        return next
      }
      return FetchResult(rows: prepared, items: result.rows, hasMore: result.hasMore)
    }
  }

  private func rowKey(_ row: [String: Any]) -> String {
    "\(TiebaSimpleRowParser.string(row["threadId"]) ?? "")-\(TiebaSimpleRowParser.string(row["firstPostId"]) ?? "")"
  }

  /// 吧头像补齐：userPost 接口不下发吧头像（行内 `forumAvatar` 恒空），与浏览记录 /
  /// 我的收藏同一做法——按 forumId 优先、退 `n:<吧名>` 走全站缓存，未命中现拉。
  private func ensureForumAvatars(seq: Int, tab: String) {
    let pending = TiebaForumAvatarCache.entries(
      from: rows.map {
        (
          forumId: TiebaSimpleRowParser.string($0["forumId"]) ?? "",
          forumName: TiebaSimpleRowParser.string($0["forumName"]) ?? ""
        )
      }
    )
    guard !pending.isEmpty else { return }
    TiebaForumAvatarCache.shared.ensure(entries: pending) { [weak self] in
      // 旧页后到不覆盖新页：页序号/分段变过就当本次回调没发生（同 loadList 守卫）。
      guard let self, self.loadSeq == seq, self.activeTab == tab else { return }
      self.scheduleAvatarRepublish(seq: seq, tab: tab)
    }
  }

  /// 补齐后的重推必须换页键：图只随换行重建（同行重配会保留在途/旧图，见
  /// TiebaFeedRowView.configureChip），而 ensure 每个 key 各回调一次（2 并发 +
  /// 120ms 间隔），逐次换键会连闪——尾部合并成一次。
  private func scheduleAvatarRepublish(seq: Int, tab: String) {
    avatarRepublishWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.loadSeq == seq, self.activeTab == tab, !self.rows.isEmpty
      else { return }
      self.fillCachedForumAvatars()
      self.publish(fresh: true)
    }
    avatarRepublishWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
  }

  /// 缓存命中即写回行字典（只补空值），行模型与吧徽章点击都按同一份行数据取。
  private func fillCachedForumAvatars() {
    for index in rows.indices {
      let row = rows[index]
      guard (TiebaSimpleRowParser.string(row["forumAvatar"]) ?? "").isEmpty,
        let key = TiebaForumAvatarCache.key(
          forumId: TiebaSimpleRowParser.string(row["forumId"]) ?? "",
          forumName: TiebaSimpleRowParser.string(row["forumName"]) ?? ""
        )
      else { continue }
      let avatar = TiebaForumAvatarCache.shared.cached(key: key)
      if !avatar.isEmpty { rows[index]["forumAvatar"] = avatar }
    }
  }

  private func forumRow(_ forum: TiebaProfileForum) -> [String: Any] {
    var row: [String: Any] = [
      "kind": TiebaKindRowKind.simple.rawValue,
      "variant": "user",
      "a11y": "\(forum.forumName)吧",
      "avatar": forum.avatar,
      "avatarInitial": String(forum.forumName.prefix(2)),
      "avatarSize": 36,
      "title": "\(forum.forumName)吧",
      "titleSize": 14,
      "titleWeight": 600,
      "subtitle": forum.levelName,
      "subtitleSize": 11,
      "subtitleWeight": 400,
      "subtitleMarginTop": Double(TiebaDesignSystem.Space.xxs),
      "chevron": true,
      // 单层缩进：列表 horizontalInset 恒 0，16pt 只由 paddingH 产出一层；
      // 行卡圆角/间距沿统一令牌（16 / 4 / 8），不再用 20/10 这类散值。
      "marginV": Double(TiebaDesignSystem.Space.xs),
      "paddingH": Double(Metrics.contentInsetH),
      "paddingV": 12,
      "gap": Double(TiebaDesignSystem.Space.s),
      "radius": Double(TiebaDesignSystem.Radius.card),
    ]
    row.merge(TiebaRowTheme.colors()) { _, new in new }
    return row
  }

  // MARK: - 发布

  private func publish(fresh: Bool) {
    // 双缩进根因：这里曾给「关注的吧」再叠 10pt 列表内缩，行内 paddingH 又是一层，
    // 内容列比页头多缩 22pt。现在列表内缩恒 0，16pt 只由行内 paddingH 产出一层。
    list.horizontalInset = 0
    driver.updateWidth(list.bounds.width - list.horizontalInset * 2)
    driver.publish(fresh: fresh) { [weak self] () -> [[String: Any]] in
      guard let self else { return [] }
      return displayRows()
    }
  }

  /// 显示序列：吧内等级行（可选）固定第 0 行，其后是数据行（或空态占位行）。
  /// rows/rowItems 本身不插行，点击索引统一走 contentIndex(for:)，避免整套索引错位。
  private func displayRows() -> [[String: Any]] {
    let content = rows.isEmpty ? emptyRows() : rows
    guard let cardRow = forumCardRow else { return content }
    return [cardRow] + content
  }

  private var forumCardRow: [String: Any]? {
    guard let card = forumCard else { return nil }
    var row: [String: Any] = [
      "kind": TiebaKindRowKind.simple.rawValue,
      "variant": "user",
      "a11y": "在本吧等级 Lv.\(card.levelId)",
      "avatar": card.forumAvatar,
      "avatarInitial": String(card.forumName.prefix(2)),
      "avatarSize": 36,
      "title": "在本吧等级 Lv.\(card.levelId)",
      "titleSize": 14,
      "titleWeight": 600,
      "subtitle": forumCardSubtitle(card),
      "subtitleSize": 11,
      "subtitleWeight": 400,
      "subtitleMarginTop": Double(TiebaDesignSystem.Space.xxs),
      "chevron": true,
      "marginV": Double(TiebaDesignSystem.Space.xs),
      "paddingH": Double(Metrics.contentInsetH),
      "paddingV": 12,
      "gap": Double(TiebaDesignSystem.Space.s),
      "radius": Double(TiebaDesignSystem.Radius.card),
    ]
    row.merge(TiebaRowTheme.colors()) { _, new in new }
    return row
  }

  private func forumCardSubtitle(_ card: TiebaUserCardAPI.ForumUserCard) -> String {
    var parts: [String] = []
    if !card.forumName.isEmpty { parts.append("\(card.forumName)吧") }
    parts.append("头衔 \(card.levelName.isEmpty ? "Lv.\(card.levelId)" : card.levelName)")
    if card.levelUpScore > 0 {
      parts.append("经验 \(card.currentScore)/\(card.levelUpScore)")
    } else if card.currentScore > 0 {
      parts.append("经验 \(card.currentScore)")
    }
    return parts.joined(separator: " · ")
  }

  /// 可选吧内等级：仅当入口带吧上下文且资料卡已就绪才拉；失败静默不插行（降级 = 主页照旧）。
  private func loadForumCardIfNeeded() {
    guard let forumContext, !forumCardRequested, let detail else { return }
    guard !detail.portrait.isEmpty else {
      self.forumContext = nil
      return
    }
    forumCardRequested = true
    let forumId = forumContext.forumId
    let portrait = detail.portrait
    Task { @MainActor in
      do {
        forumCard = try await TiebaUserCardAPI.userForumInfo(
          forumId: forumId,
          portrait: portrait
        )
        publish(fresh: true)
        (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
      } catch {
        // 降级：不展示吧内等级（无数据隐藏），主页其余功能不受影响。
        forumCard = nil
      }
    }
  }

  /// 空 tab 的占位行（列表头仍在，滚动不塌）。
  private func emptyRows() -> [[String: Any]] {
    let description: String
    switch activeTab {
    case "replies": description = "还没有回复"
    case "forums": description = "还没有关注的吧"
    default: description = "还没有发过贴子"
    }
    return [
      TiebaEmptyPlaceholderRow.make(
        a11y: "暂无内容",
        icon: "tray",
        title: "暂无内容",
        subtitle: description
      )
    ]
  }

  /// 滚动头：资料卡 + 分段（数据/关注态/选中段变化时同步）。
  private func syncHeader() {
    guard let detail else {
      list.headerSpec = nil
      return
    }
    // 回复段只在本人主页出现（旧页同判据）；过滤只做在这里，页头只管显示与回传。
    let visibleTabs = isOwn ? Self.tabs : Self.tabs.filter { $0.value != "replies" }
    var spec: [String: Any] = [
      "kind": "userProfile",
      "name": detail.name,
      "nameShow": detail.nameShow,
      "portrait": detail.portrait,
      "intro": detail.intro,
      "uidText": detail.uidText,
      "sex": detail.sex,
      "ip": detail.ipLocation,
      "tbAge": detail.tbAge,
      "showIp": TiebaPreferenceSnapshot.bool("showIpLocation", default: true),
      "concernNum": detail.concernNum,
      "fansNum": detail.fansNum,
      "agreeNum": detail.totalAgreeNum,
      "following": isFollowing,
      "blocked": isBlocked,
      "own": isOwn,
      "loggedIn": !TiebaBackgroundSnapshot.shared.bduss.isEmpty,
      "tabs": visibleTabs.map(\.label),
      // 标签只管显示，回传的是值：页头把标签当值传回来会把「贴子」当成数据 tab 名。
      "tabValues": visibleTabs.map(\.value),
      "tabValue": activeTab,
      "colors": TiebaRowTheme.colors(),
    ]
    if !detail.bazhuDesc.isEmpty { spec["bazhuDesc"] = detail.bazhuDesc }
    if detail.godStatus != 0 {
      spec["godField"] = detail.godFieldName.isEmpty ? "大神认证" : detail.godFieldName
    }
    list.headerSpec = spec
  }

  // MARK: - 状态

  private enum State {
    case loading
    case error(String)
  }

  private func showState(_ state: State) {
    switch state {
    case .loading:
      // 首次加载且无资料：骨架（原 loadingProfile && !user 分支）
      stateView.configuration = UIContentUnavailableConfiguration.loading()
      stateView.isHidden = true
      skeletonView.isHidden = false
    case .error(let message):
      stateView.showError(message) { [weak self] in self?.reload() }
      skeletonView.isHidden = true
    }
    list.isHidden = true
  }

  /// 拉黑本页用户后网络层会把作者内容过滤掉：本地屏蔽表里有它即提示（不猜服务端）。
  private func registerBlockedState() {
    isBlocked = TiebaBlockStore.users().contains { $0.uid == uid }
  }

  // MARK: - 顶栏

  private func shareBarItem() -> [UIBarButtonItem]? {
    let item = UIBarButtonItem(
      image: UIImage(systemName: "square.and.arrow.up"),
      style: .plain,
      target: nil,
      action: nil
    )
    item.accessibilityLabel = "分享主页"
    item.tintColor = TiebaChromeTheme.current.navTint
    item.primaryAction = UIAction { [weak self] _ in self?.shareProfile() }
    return [item]
  }

  private func forumCardBarItem() -> [UIBarButtonItem] {
    guard forumCard != nil else { return [] }
    let item = UIBarButtonItem(
      image: UIImage(systemName: "person.text.rectangle"),
      style: .plain,
      target: nil,
      action: nil
    )
    item.accessibilityLabel = "吧内名片"
    item.tintColor = TiebaChromeTheme.current.navTint
    item.primaryAction = UIAction { [weak self] _ in self?.openForumCard() }
    return [item]
  }

  private func openForumCard() {
    guard let forumContext else { return }
    TiebaSceneHaptics.fire("press")
    present(
      TiebaUserCardViewController.makeSheet(
        forumId: forumContext.forumId,
        forumName: forumContext.forumName,
        uid: uid,
        portrait: forumCard?.portrait.isEmpty == false ? forumCard!.portrait : (detail?.portrait ?? "")
      ),
      animated: true
    )
  }

  private func shareProfile() {
    guard let detail else { return }
    let id = detail.portrait.isEmpty ? uid : detail.portrait
    // [采用] 单个参数值编码集，见 TiebaURLQueryValue。
    let link = "https://tieba.baidu.com/home/main?id=\(id.addingPercentEncoding(withAllowedCharacters: .tiebaURLQueryValueAllowed) ?? id)"
    TiebaClipboard.setString(link)
    TiebaSceneHaptics.fire("action-success")
    pill.showResult(success: true, text: "已复制用户主页链接")
  }

  // MARK: - 事件

  private func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .headerAction(let action, let payload):
      handleHeaderAction(action: action, payload: payload)
    case .rowTap(let index, let region, let actionIndex):
      handleRowTap(index: index, region: region, actionIndex: actionIndex)
    case .reachEnd, .footerTap:
      loadMore()
    case .refreshRequested:
      isUserRefresh = true
      reload()
    default:
      break
    }
  }

  /// 页头动作（本页页头 = TiebaUserProfileHeaderAction；payload 只带 avatar 的测量矩形）。
  private func handleHeaderAction(action: TiebaKindListHeaderAction, payload: [String: Any]) {
    guard case .userProfile(let headerAction) = action else { return }
    switch headerAction {
    case .avatar:
      openAvatarPreview(payload)
    case .follow:
      toggleFollow()
    case .block:
      toggleBlock()
    case .copyUid:
      copyUid()
    case .social(let mode):
      presentSocial(mode: mode)
    case .tab(let value):
      switchTab(value)
    }
  }

  private func openAvatarPreview(_ payload: [String: Any]) {
    guard let detail, !detail.portrait.isEmpty,
      let url = TiebaSimpleRowParser.avatarURL(detail.portrait)
    else { return }
    TiebaSceneHaptics.fire("press")
    // payload 只带页头测量的头像矩形（协议约定的唯一字典通路）→ 转场取测量值。
    let sourceFrame = TiebaPhotoTransition.measuredFrame(in: payload)
    TiebaPhotoBrowser.present(
      items: [
        TiebaPhotoItem(
          url: url,
          thumbUrl: url,
          isLong: false,
          width: 0,
          height: 0
        )
      ],
      initialIndex: 0,
      transition: TiebaPhotoTransition(
        frame: sourceFrame,
        contextTitle: nil
      ),
      // 页头头像是圆形：源 Cell 直接点名圆角，省掉查看器对整窗视图树的扫描。
      sourceCornerRadius: sourceFrame.map { $0.width / 2 }
    )
  }

  private func switchTab(_ value: String) {
    guard value != activeTab else { return }
    TiebaSceneHaptics.fire("toggle")
    activeTab = value
    list.scrollToTop(animated: false)
    syncHeader()
    // 换 tab = 同一个列表换数据：先清空（空态占位行），避免旧 tab 数据残留。
    rows = []
    rowItems = []
    publish(fresh: true)
    Task { @MainActor in await loadList(reset: true) }
  }

  private func loadMore() {
    guard hasMore, !isLoading, !isLoadingMore else { return }
    isLoadingMore = true
    list.footerState = .loading
    Task { @MainActor in
      await loadList(reset: false)
      isLoadingMore = false
    }
  }

  private func handleRowTap(index: Int, region: String, actionIndex: Int?) {
    if forumCardRow != nil {
      guard index != 0 else {
        openForumCard()
        return
      }
    }
    let contentIndex = index - (forumCardRow == nil ? 0 : 1)
    guard rows.indices.contains(contentIndex) else { return }
    let row = rows[contentIndex]
    if activeTab == "forums" {
      guard let forum = rowItems[safe: contentIndex] as? TiebaProfileForum else { return }
      openForum(forum.forumName)
      return
    }
    switch region {
    case "chip":
      openForum(TiebaSimpleRowParser.string(row["forumName"]) ?? "")
    case "avatar":
      openUser(TiebaSimpleRowParser.string(row["authorId"]) ?? "")
    case "showMore":
      let key = rowKey(row)
      guard expandedKeys.insert(key).inserted else { return }
      TiebaSceneHaptics.fire("toggle")
      // publish(fresh: false) 复用已存的 rows：必须就地写入 expanded 才会被重新量高。
      rows[contentIndex]["expanded"] = true
      publish(fresh: false)
    case "action":
      switch actionIndex {
      case 1: shareThread(row)
      case 2: toggleLike(contentIndex)
      default: openThread(row)
      }
    case "quote":
      // 转发引用卡 → 原帖；老数据缺 tid 退回整卡进帖。
      if let quoteId = TiebaFeedRowInteraction.quotedThreadId(in: row) {
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.navigate(.thread(id: quoteId))
      } else {
        openThread(row)
      }
    default:
      openThread(row)
    }
  }

  private func openThread(_ row: [String: Any]) {
    let id = TiebaSimpleRowParser.string(row["threadId"]) ?? ""
    guard !id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.thread(id: id))
  }

  private func openForum(_ name: String) {
    guard !name.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.forum(name: name))
  }

  private func openUser(_ uid: String) {
    guard !uid.isEmpty, uid != self.uid else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.user(uid: uid))
  }

  private func shareThread(_ row: [String: Any]) {
    let id = TiebaSimpleRowParser.string(row["threadId"]) ?? ""
    guard !id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    let url = "https://tieba.baidu.com/p/\(id)"
    let title = TiebaSimpleRowParser.string(row["title"]) ?? ""
    TiebaShareSheet.present(text: title.isEmpty ? url : "\(title)\n\(url)", from: self)
  }

  /// 点赞：乐观翻转 + 失败回滚（镜像表防连点）。
  private func toggleLike(_ index: Int) {
    guard rows.indices.contains(index) else { return }
    let row = rows[index]
    let id = TiebaSimpleRowParser.string(row["threadId"]) ?? ""
    guard !id.isEmpty else { return }
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    let latest = likeMirror[id] ?? (TiebaSimpleRowParser.bool(row["hasAgree"]) ?? false)
    let next = !latest
    likeMirror[id] = next
    TiebaSceneHaptics.fire("like")
    applyLike(index, next)
    let postId = TiebaSimpleRowParser.string(row["firstPostId"]) ?? ""
    Task { @MainActor in
      do {
        try await TiebaThreadActionAPI.setAgree(
          threadId: id,
          postId: postId.isEmpty ? id : postId,
          agree: next
        )
        TiebaSceneHaptics.fire("action-success")
        pill.showResult(success: true, text: next ? "点赞成功" : "已取消点赞")
      } catch {
        if let vmError = error as? TiebaViewModelError, vmError.message.contains("点过赞") {
          TiebaSceneHaptics.fire("action-success")
          return
        }
        TiebaSceneHaptics.fire("action-fail")
        likeMirror[id] = latest
        if let current = rows.firstIndex(where: { (TiebaSimpleRowParser.string($0["threadId"]) ?? "") == id }) {
          applyLike(current, latest)
        }
        pill.showResult(success: false, text: "点赞失败，请稍后重试")
      }
    }
  }

  private func applyLike(_ index: Int, _ liked: Bool) {
    guard rows.indices.contains(index) else { return }
    rows[index]["hasAgree"] = liked
    let count = TiebaSimpleRowParser.double(rows[index]["zanNum"]) ?? 0
    rows[index]["zanNum"] = max(0, count + (liked ? 1 : -1))
    publish(fresh: false)
  }

  // MARK: - 动作

  private func toggleFollow() {
    guard let detail else { return }
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    let portrait = detail.portrait
    let next = !isFollowing
    isFollowing = next
    syncHeader()
    Task { @MainActor in
      do {
        try await TiebaProfileAPI.follow(portrait: portrait, follow: next)
        TiebaSceneHaptics.fire("action-success")
        pill.showResult(success: true, text: next ? "已关注" : "已取消关注")
      } catch {
        isFollowing = !next
        syncHeader()
        TiebaSceneHaptics.fire("action-fail")
        pill.showResult(success: false, text: error.localizedDescription)
      }
    }
  }

  private func toggleBlock() {
    guard let detail else { return }
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    let next = !isBlocked
    Task { @MainActor in
      do {
        try await TiebaProfileAPI.setBlack(uid: uid, black: next)
        if next {
          try? TiebaBlockStore.add(user: TiebaBlockedUser(
            id: String(Int(Date().timeIntervalSince1970 * 1000)),
            uid: uid,
            username: detail.displayName
          ))
        } else {
          try? TiebaBlockStore.removeUser(uid: uid)
        }
        isBlocked = next
        syncHeader()
        TiebaSceneHaptics.fire(next ? "action-success" : "toggle")
        pill.showResult(success: true, text: next ? "已拉黑该用户" : "已取消拉黑")
      } catch {
        TiebaSceneHaptics.fire("action-fail")
        pill.showResult(success: false, text: next ? "拉黑失败" : "取消拉黑失败")
      }
    }
  }

  private func copyUid() {
    guard let detail else { return }
    TiebaClipboard.setString(detail.uidText)
    TiebaSceneHaptics.fire("action-success")
    pill.showResult(success: true, text: "已复制贴吧UID：\(detail.uidText)")
  }

  private func presentSocial(mode: String) {
    guard !uid.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    let controller = TiebaUserSocialViewController(uid: uid, fans: mode != "follows")
    let nav = UINavigationController(rootViewController: controller)
    if let sheet = nav.sheetPresentationController {
      sheet.detents = [.large()]
      sheet.prefersGrabberVisible = true
    }
    present(nav, animated: true)
  }

  /// 列表色板跟导航壳主题（自定义主题的强调色与底栏一致；其余为默认语义色）。
  /// 主题变化（含跟随系统时的实时切换）→ 重取主题重刷自绘色（页面底色/列表色板/页头）。
  func screenThemeDidChange() {
    applyPalette()
    // 根背景与滚动头卡也要跟主题：此前只刷了列表色板/骨架深浅，
    // 切深色或换主题后页面底与页头仍是旧色（漏刷）。
    view.backgroundColor = TiebaChromeTheme.current.background
    syncHeader()
  }

  private func applyPalette() {
    list.palette = TiebaChromePalette.listPalette()
    skeletonView.isDark = TiebaChromeTheme.current.dark
  }
}

private extension Array {
  subscript(safe index: Int) -> Element? {
    indices.contains(index) ? self[index] : nil
  }
}
