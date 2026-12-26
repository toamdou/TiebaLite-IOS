// TiebaHabitSettingsViewController —— 习惯设置
//
// 顶层保留「首页与列表 / 阅读与贴子 / 媒体与隐私」三个二级入口与说明 footer；
// 数据面（31 个偏好键、默认档、白名单清洗、写盘/回推约定）与旧实现完全一致，
// 仅换成统一中性卡片 + 轻量开关 / 选择器 / 链接行。账号同步保持异步状态读取、
// 登录守卫、合并策略文案、触觉 / 胶囊提示 / VoiceOver 播报与状态回推。
import UIKit

// MARK: - 顶层（三个入口）

final class TiebaHabitSettingsViewController: TiebaSettingsPageController {
  override var settingsScreenTitle: String? { "习惯设置" }

  override func makeSettingsContent() -> [UIView] {
    let rows: [UIView] = [
      makeLink(
        title: "首页与列表",
        detail: "历史吧、关注吧列表、启动默认页、默认排序与收藏",
        page: .homeAndList
      ),
      makeLink(
        title: "阅读与贴子",
        detail: "无痕浏览、内置浏览器、贴内展示项与排序规则",
        page: .reading
      ),
      makeLink(
        title: "媒体与隐私",
        detail: "图片布局与渐显、搜索卡样式、屏蔽与过滤规则",
        page: .mediaPrivacy
      ),
    ]
    return [
      makeSettingsSection(
        title: "分类",
        footer: "每页只放一类偏好：首页与列表管入口页面、起始页与收藏列表；阅读与贴子管浏览行为、贴内展示与排序；媒体与隐私管图片布局、渐显与屏蔽过滤。",
        card: TiebaSettingsCardView(rows: rows)
      )
    ]
  }

  private func makeLink(
    title: String, detail: String, page: TiebaHabitSettingsDetailViewController.Page
  ) -> TiebaSettingsLinkRow {
    let row = TiebaSettingsLinkRow()
    row.configure(title: title, detail: detail)
    row.onTap = { [weak self] in
      self?.pushLocal(TiebaHabitSettingsDetailViewController(page: page))
    }
    return row
  }
}

// MARK: - 二级（原 31 行内容，按页切分）

final class TiebaHabitSettingsDetailViewController: TiebaSettingsPageController {
  enum Page {
    case homeAndList
    case reading
    case mediaPrivacy

    var title: String {
      switch self {
      case .homeAndList: return "首页与列表"
      case .reading: return "阅读与贴子"
      case .mediaPrivacy: return "媒体与隐私"
      }
    }
  }

  private static let startTabs: [(value: String, label: String)] = [
    ("index", "关注"), ("explore", "动态"), ("notifications", "消息"), ("profile", "我的"),
  ]
  private static let sortTypes: [(value: String, label: String)] = [
    ("0", "按回复时间"), ("1", "按发贴时间"),
  ]
  /// 帖子页回复默认排序（issue #10）；value = TiebaThreadSort.rawValue。
  private static let postSortTypes: [(value: String, label: String)] = [
    ("2", "热门"), ("0", "正序"), ("1", "倒序"),
  ]
  private static let fabFunctions: [(value: String, label: String)] = [
    ("refresh", "刷新"), ("back_to_top", "回到顶部"), ("hide", "不显示"),
  ]
  /// 搜索结果卡图片比例（issue #16）：只影响显示宽高比，不额外下载字节。
  private static let searchImageRatios: [(value: String, label: String)] = [
    ("original", "原始比例"), ("square", "正方形 1:1"), ("portrait", "竖图 9:16"),
  ]
  private static let timestampStyles: [(value: String, label: String)] = [
    ("relative", "相对时间（刚刚、x分钟前）"), ("absolute", "绝对时间（年-月-日 时:分）"),
  ]

  /// 三页合计展示的全部偏好键（行 id 与键逐字同名；在屏时被别处改写要即时回推）。
  private static let preferenceKeys: [String] = [
    "homePageShowHistoryForum", "forumListSingle", "startTab", "incognitoMode",
    "useBuiltInBrowser",
    "navBarDoubleTapToTop", "tabBarMinimizeEnabled", "defaultSortType", "defaultPostSort",
    "hideMedia",
    "imageGridLayout",
    "showBothUsername", "showShortcutInThread", "threadShowForumName", "forumFabFunction",
    "timestampStyle",
    "showIpLocation", "showLevelBadge", "showLevelTitle", "hideBlockedContent", "blockVideo",
    "filterAdThreads", "filterDeletedThreads", "filterReplyFeedCards", "imageFadeIn",
    "searchImageRatio", "searchImagePortrait916", "searchCardTwoLine", "cardContentFlush",
    "collectSeeLz", "collectDescSort",
  ]

  private struct PickerSpec {
    let table: [(value: String, label: String)]
    let fallback: () -> String
  }

  private let page: Page

  private var prefToken: TiebaPreferenceObservation?
  private var sessionObserver: TiebaPreferenceObservation?
  private var syncStatusTexts: [TiebaAccountSyncService.Kind: String] = [:]

  private var toggleRows: [String: TiebaSettingsToggleRow] = [:]
  private var toggleDefaults: [String: Bool] = [:]
  private var pickerRows: [String: TiebaSettingsPickerRow] = [:]
  private var pickerSpecs: [String: PickerSpec] = [:]
  private var syncBlacklistRow: TiebaSettingsLinkRow?
  private var syncDislikeRow: TiebaSettingsLinkRow?

  init(page: Page) {
    self.page = page
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var settingsScreenTitle: String? { page.title }

  override func viewDidLoad() {
    super.viewDidLoad()
    prefToken = TiebaPreferenceChange.observe(keys: Self.preferenceKeys) { [weak self] in
      self?.refreshDisplayedValues()
    }
    let sessionToken = NotificationCenter.default.addObserver(
      forName: TiebaSession.didChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.syncStatusTexts.removeAll()
        self.refreshDisplayedValues()
        self.refreshSyncStatusTexts()
      }
    }
    sessionObserver = TiebaPreferenceObservation(observer: sessionToken)
    refreshSyncStatusTexts()
  }

  /// 异步刷新两行同步状态：`statusTexts()` 在后台串行队列完成反感吧镜像加载，
  /// 落地后只在文案变化时刷新行（首帧不触发同步 KV 扫描）。
  private func refreshSyncStatusTexts() {
    Task { @MainActor [weak self] in
      let texts = await TiebaAccountSyncService.statusTexts()
      guard let self, texts != self.syncStatusTexts else { return }
      self.syncStatusTexts = texts
      self.refreshDisplayedValues()
    }
  }

  // MARK: - 内容

  override func makeSettingsContent() -> [UIView] {
    toggleRows.removeAll()
    toggleDefaults.removeAll()
    pickerRows.removeAll()
    pickerSpecs.removeAll()
    syncBlacklistRow = nil
    syncDislikeRow = nil

    switch page {
    case .homeAndList:
      return homeAndListSections()
    case .reading:
      return readingSections()
    case .mediaPrivacy:
      return mediaPrivacySections()
    }
  }

  private func homeAndListSections() -> [UIView] {
    let homeCard = TiebaSettingsCardView(rows: [
      addToggle("homePageShowHistoryForum", "显示历史吧", fallback: true),
      addToggle("forumListSingle", "关注吧列表单列", fallback: true),
      addPicker(
        "startTab", "启动默认页", table: Self.startTabs,
        detail: "冷启动后直接落在的底栏页面",
        fallback: { "index" }
      ),
    ])
    let listCard = TiebaSettingsCardView(rows: [
      addPicker(
        "defaultSortType", "吧默认排序方式", table: Self.sortTypes,
        detail: "进入贴吧列表时默认使用的排序",
        fallback: { "0" }
      ),
      addToggle("collectSeeLz", "收藏贴子只看楼主", fallback: true),
      addToggle("collectDescSort", "收藏贴子倒序查看", fallback: false),
    ])
    return [
      makeSettingsSection(title: "首页", footer: nil, card: homeCard),
      makeSettingsSection(title: "列表与收藏", footer: nil, card: listCard),
    ]
  }

  private func readingSections() -> [UIView] {
    let readingCard = TiebaSettingsCardView(rows: [
      addToggle("incognitoMode", "无痕模式", fallback: false),
      addToggle("useBuiltInBrowser", "使用内置浏览器", fallback: true),
      addToggle("navBarDoubleTapToTop", "双击顶栏回顶", fallback: true),
      addToggle(
        "tabBarMinimizeEnabled", "底栏滚动收纳", detail: "上滑收起底部栏、下滑恢复；关闭后底栏常驻",
        fallback: true
      ),
    ])
    let threadCard = TiebaSettingsCardView(rows: [
      addToggle("showBothUsername", "显示两个用户名", fallback: false),
      addToggle("showShortcutInThread", "贴内显示快捷按钮", fallback: true),
      addPicker(
        "defaultPostSort", "帖子排序规则", table: Self.postSortTypes,
        detail: "打开帖子页时回复的默认顺序",
        fallback: { "2" }
      ),
      addToggle(
        "threadShowForumName", "帖子页显示吧名",
        detail: "帖子页右上角吧头像旁显示当前吧名（如「iphone吧」）；关闭后只显示头像",
        fallback: true
      ),
      addPicker(
        "forumFabFunction", "悬浮按钮功能", table: Self.fabFunctions,
        detail: "帖子页右下角悬浮按钮执行的动作",
        fallback: { "refresh" }
      ),
      addPicker(
        "timestampStyle", "时间显示格式", table: Self.timestampStyles,
        detail: "楼层时间显示为相对时间或绝对时间",
        fallback: { "relative" }
      ),
      addToggle("showIpLocation", "显示 IP 属地", fallback: true),
      addToggle("showLevelBadge", "显示等级徽标", fallback: true),
      addToggle(
        "showLevelTitle", "等级后显示头衔",
        detail: "如「Lv.5 F2.8」；头衔取该吧自定义等级名（服务端随作者下发）",
        fallback: false
      ),
    ])
    return [
      makeSettingsSection(title: "阅读", footer: nil, card: readingCard),
      makeSettingsSection(title: "贴子", footer: nil, card: threadCard),
    ]
  }

  private func mediaPrivacySections() -> [UIView] {
    let mediaCard = TiebaSettingsCardView(rows: [
      addToggle("hideMedia", "隐藏媒体内容", fallback: false),
      addToggle(
        "imageGridLayout", "多图网格",
        detail: "两张并排、三到四张四宫格、五张以上六宫格；超过 6 张时第 6 格显示 +N",
        fallback: false
      ),
      addToggle(
        "imageFadeIn", "图片渐显动画",
        detail: "图片加载完成时淡入；关闭后直接就绪上屏，进帖看图更跟手",
        fallback: true
      ),
      addPicker(
        "searchImageRatio", "搜索页图片比例", table: Self.searchImageRatios,
        detail: "搜索结果里的图片按原比例或固定比例裁切显示",
        fallback: {
          TiebaPreferences.bool("searchImagePortrait916", default: false)
            ? "portrait" : "original"
        }
      ),
      addToggle(
        "searchCardTwoLine", "搜索页两行作者信息",
        detail: "作者区拆成两行：名字一行、发帖时间与吧名一行；标题与头像左对齐，不再缩进",
        fallback: true
      ),
      addToggle(
        "cardContentFlush", "卡片正文与头像左对齐",
        detail: "动态流、吧页、搜索等所有帖子卡的标题/摘要/图片与头像左边缘对齐，正文不再缩进到名字列",
        fallback: true
      ),
    ])
    let privacyCard = TiebaSettingsCardView(rows: [
      addToggle("hideBlockedContent", "隐藏屏蔽内容", fallback: false),
      addToggle("blockVideo", "不显示视频贴", fallback: false),
      addToggle(
        "filterAdThreads", "过滤广告与直播贴",
        detail: "关闭后信息流与吧内的广告、直播卡片原样展示",
        fallback: true
      ),
      addToggle(
        "filterDeletedThreads", "过滤已删除的动态帖",
        detail: "动态流里原帖或引用的回复已删除、点进去只显示「帖子已被删除」的卡片直接隐藏",
        fallback: true
      ),
      addToggle(
        "filterReplyFeedCards", "过滤回复类推荐卡",
        detail: "动态流里「回复：…」开头的推荐卡点进去常只剩「帖子已被删除」，默认隐藏；关闭后原样显示",
        fallback: true
      ),
    ])

    let blacklistRow = makeSyncRow(
      title: "同步账号黑名单",
      kind: .blacklist,
      rowID: Self.syncBlacklistRowID
    )
    syncBlacklistRow = blacklistRow
    let dislikeRow = makeSyncRow(
      title: "同步反感吧",
      kind: .dislikeForums,
      rowID: Self.syncDislikeRowID
    )
    syncDislikeRow = dislikeRow
    let syncCard = TiebaSettingsCardView(rows: [blacklistRow, dislikeRow])

    return [
      makeSettingsSection(title: "媒体", footer: nil, card: mediaCard),
      makeSettingsSection(title: "隐私与过滤", footer: nil, card: privacyCard),
      makeSettingsSection(
        title: "账号同步",
        footer: "以本地为准、只增不删：黑名单只把本地新增推到云端，不把云端多出的条目写入本地；反感吧会把云端已有的条目补进本地。单条推送失败不影响本地，每次同步都会记录时间。",
        card: syncCard
      ),
    ]
  }

  private func addToggle(
    _ id: String, _ title: String, detail: String? = nil, fallback: Bool
  ) -> TiebaSettingsToggleRow {
    let row = TiebaSettingsToggleRow()
    row.configure(
      id: id,
      title: title,
      detail: detail,
      isOn: TiebaPreferences.bool(id, default: fallback)
    )
    row.onToggle = { [weak self, weak row] value in
      guard let self else { return }
      // 触觉不在页面层补发：开关本体拨动时已发过一次 toggle。
      guard self.writeBool(id, value) else {
        row?.setOn(TiebaPreferences.bool(id, default: fallback), animated: true)
        return
      }
      // 底栏收纳立即生效（原生壳的唯一开关入口）。
      if id == "tabBarMinimizeEnabled" {
        TiebaNavigator.shared.setTabBarMinimizeEnabled(value)
      }
    }
    toggleRows[id] = row
    toggleDefaults[id] = fallback
    return row
  }

  private func addPicker(
    _ id: String, _ title: String, table: [(value: String, label: String)],
    detail: String? = nil, fallback: @escaping () -> String
  ) -> TiebaSettingsPickerRow {
    let value = TiebaPreferences.string(
      id, allowed: table.map(\.value), default: fallback())
    let row = TiebaSettingsPickerRow()
    row.configure(
      id: id, title: title, detail: detail, options: table, selectedValue: value)
    row.onPick = { [weak self, weak row] picked in
      guard let self else { return }
      guard table.map(\.value).contains(picked) else { return }
      TiebaSceneHaptics.fire("toggle")
      guard self.writeString(id, picked) else {
        self.refreshDisplayedValues()
        return
      }
      row?.setValue(picked)
    }
    pickerRows[id] = row
    pickerSpecs[id] = PickerSpec(table: table, fallback: fallback)
    return row
  }

  private func makeSyncRow(
    title: String, kind: TiebaAccountSyncService.Kind, rowID: String
  ) -> TiebaSettingsLinkRow {
    let row = TiebaSettingsLinkRow()
    row.configure(
      title: title,
      detail: syncSubtitle(kind, rowID: rowID),
      status: nil,
      showsChevron: true,
      enabled: !syncingRowIDs.contains(rowID)
    )
    row.onTap = { [weak self] in
      self?.startSync(kind, rowID: rowID)
    }
    return row
  }

  // MARK: - 账号同步（F-E）

  private static let syncBlacklistRowID = "accountSync.blacklist"
  private static let syncDislikeRowID = "accountSync.dislikeForums"
  private var syncingRowIDs: Set<String> = []

  private func syncSubtitle(_ kind: TiebaAccountSyncService.Kind, rowID: String) -> String {
    if syncingRowIDs.contains(rowID) { return "同步中…" }
    return syncStatusTexts[kind] ?? "正在读取本地数据…"
  }

  /// 手动同步：不影响本地数据；结果用 pill 提示，行副标题回推上次同步时间。
  private func startSync(_ kind: TiebaAccountSyncService.Kind, rowID: String) {
    guard !syncingRowIDs.contains(rowID) else { return }
    guard TiebaAccountSyncService.isLoggedIn else {
      TiebaSceneHaptics.fire("action-fail")
      TiebaStatusPill.shared.show(message: "登录后才能同步\(kind.title)", style: .error)
      return
    }
    syncingRowIDs.insert(rowID)
    refreshDisplayedValues()
    announce("正在同步\(kind.title)")
    Task { @MainActor [weak self] in
      do {
        let summary: TiebaAccountSyncService.Summary
        switch kind {
        case .blacklist: summary = try await TiebaAccountSyncService.syncBlacklist()
        case .dislikeForums: summary = try await TiebaAccountSyncService.syncDislikeForums()
        }
        let hadFailures = summary.failed > 0
        TiebaSceneHaptics.fire(hadFailures ? "action-warning" : "action-success")
        TiebaStatusPill.shared.show(
          message: Self.successText(summary), style: hadFailures ? .error : .success)
        guard let self else { return }
        self.syncingRowIDs.remove(rowID)
        self.syncStatusTexts = await TiebaAccountSyncService.statusTexts()
        self.refreshDisplayedValues()
      } catch {
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(
          message: "\(kind.title)同步失败，本地数据未受影响：\(TiebaErrorCopy.message(for: error))",
          style: .error
        )
        guard let self else { return }
        self.syncingRowIDs.remove(rowID)
        self.syncStatusTexts = await TiebaAccountSyncService.statusTexts()
        self.refreshDisplayedValues()
      }
    }
  }

  private func announce(_ message: String) {
    if UIAccessibility.isVoiceOverRunning {
      UIAccessibility.post(notification: .announcement, argument: message)
    }
  }

  private static func successText(_ summary: TiebaAccountSyncService.Summary) -> String {
    var parts: [String] = []
    if summary.pushed > 0 { parts.append("推送 \(summary.pushed) 条") }
    if summary.fetched > 0 { parts.append("补全 \(summary.fetched) 条") }
    if summary.failed > 0 { parts.append("失败 \(summary.failed) 条") }
    let detail = parts.isEmpty ? "已是最新" : parts.joined(separator: "，")
    return "\(summary.kind.title)同步完成：\(detail)"
  }

  // MARK: - 刷新

  override func refreshSettingsValues() {
    refreshDisplayedValues()
  }

  /// 默认档与 makeSettingsContent 逐行同值（键缺失时界面显示的就是默认档）。
  private func refreshDisplayedValues() {
    for (id, row) in toggleRows {
      guard let fallback = toggleDefaults[id] else { continue }
      row.setOn(TiebaPreferences.bool(id, default: fallback), animated: false)
    }
    for (id, row) in pickerRows {
      guard let spec = pickerSpecs[id] else { continue }
      row.setValue(
        TiebaPreferences.string(
          id, allowed: spec.table.map(\.value), default: spec.fallback()))
    }
    if let syncBlacklistRow {
      syncBlacklistRow.setDetail(syncSubtitle(.blacklist, rowID: Self.syncBlacklistRowID))
      syncBlacklistRow.setRowEnabled(!syncingRowIDs.contains(Self.syncBlacklistRowID))
    }
    if let syncDislikeRow {
      syncDislikeRow.setDetail(syncSubtitle(.dislikeForums, rowID: Self.syncDislikeRowID))
      syncDislikeRow.setRowEnabled(!syncingRowIDs.contains(Self.syncDislikeRowID))
    }
  }
}
