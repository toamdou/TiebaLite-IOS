// TiebaHabitSettingsViewController —— 使用习惯（旧实现）
//
// [2026-10 审查 P1] 31 行平铺 → 「首页与列表 / 阅读与贴子 / 媒体与隐私」三个二级入口。
// 理由（style.txt 183-192 设置与表单）：31 个开关挤在一页，用户找不到目标项，
// 而且每次进入都要构建 31 个 cell；拆成三页后每页 6–11 行，顶层只留入口行。
// 数据面（键名、默认档、白名单清洗、写盘/回推约定）一字未改：内容整体搬到
// TiebaHabitSettingsDetailViewController，旧实现的每条注释与判定都随行迁移。
//
// F-E（账号同步）：媒体与隐私页新增「账号同步」分节，手动同步账号黑名单 / 反感吧；
// 合并策略以本地为准（只推本地新增、绝不删本地），失败不影响本地，成功用 pill 提示。
//
// 全部行直接经 TiebaPreferences 读写；每个开关/选择器先 fire('toggle') 再落库
//（与旧实现一致）。枚举选择器的当前值必须过白名单（脏值不得直通消费侧）；布尔行
// id 与偏好键逐字同名。
import UIKit

// MARK: - 顶层（三个入口）

final class TiebaHabitSettingsViewController: TiebaFormPageController {
  override func viewDidLoad() {
    super.viewDidLoad()
    additionalSafeAreaInsets.bottom = 16
  }

  override func makeSections(dark: Bool) -> [TiebaFormSection] {
    [
      TiebaFormSection(
        title: "分类",
        footer: "每页只放一类偏好：首页与列表管入口页面、起始页与收藏列表；阅读与贴子管浏览行为、贴内展示与排序；媒体与隐私管图片布局、渐显与屏蔽过滤。",
        rows: [
          TiebaFormRow(
            id: "habit.homeAndList",
            kind: .link,
            title: "首页与列表",
            subtitle: "历史吧、关注吧列表、启动默认页、默认排序与收藏",
            icon: "house.fill"
          ),
          TiebaFormRow(
            id: "habit.reading",
            kind: .link,
            title: "阅读与贴子",
            subtitle: "无痕浏览、内置浏览器、贴内展示项与排序规则",
            icon: "text.book.closed.fill"
          ),
          TiebaFormRow(
            id: "habit.mediaPrivacy",
            kind: .link,
            title: "媒体与隐私",
            subtitle: "图片布局与渐显、搜索卡样式、屏蔽与过滤规则",
            icon: "photo.on.rectangle.angled"
          ),
        ]
      )
    ]
  }

  override func handle(_ event: TiebaFormEvent) {
    guard case .press(let id) = event else { return }
    let page: TiebaHabitSettingsDetailViewController.Page
    switch id {
    case "habit.homeAndList": page = .homeAndList
    case "habit.reading": page = .reading
    case "habit.mediaPrivacy": page = .mediaPrivacy
    default: return
    }
    let detail = TiebaHabitSettingsDetailViewController(page: page)
    if let nav = navigationController {
      nav.pushViewController(detail, animated: true)
    } else {
      present(UINavigationController(rootViewController: detail), animated: true)
    }
  }
}

// MARK: - 二级（原 31 行内容，按页切分）

final class TiebaHabitSettingsDetailViewController: TiebaFormPageController {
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
  /// 跨页共用一份：详情页各自只渲染自己那页的行，setValue 对不在屏的行无害。
  private static let preferenceKeys = [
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

  private let page: Page

  /// 偏好订阅句柄：TiebaPreferenceObservation 释放即自动注销（RAII），
  /// 页面不再在 deinit 里手写 removeObserver。
  private var prefToken: TiebaPreferenceObservation?
  /// 登录/切号后刷新账号同步行的「上次同步」时间与登录态。
  private var sessionObserver: TiebaPreferenceObservation?


  init(page: Page) {
    self.page = page
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = page.title
    navigationItem.largeTitleDisplayMode = .never
    additionalSafeAreaInsets.bottom = 16
    // 在屏时被别处改写就就地回推行值（枚举仍过白名单，脏值不进选择器）。
    prefToken = TiebaPreferenceChange.observe(keys: Self.preferenceKeys) { [weak self] in
      self?.refreshDisplayedValues()
    }
    let sessionToken = NotificationCenter.default.addObserver(
      forName: TiebaSession.didChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.reload() }
    }
    sessionObserver = TiebaPreferenceObservation(observer: sessionToken)
  }

  /// 行 id 与偏好键同名，就地回推即可；本页没有增删行，不整表重建。
  /// 默认档与 makeSections 逐行同值（键缺失时界面显示的就是默认档）。
  private func refreshDisplayedValues() {
    setFlag("homePageShowHistoryForum", default: true)
    setFlag("forumListSingle", default: true)
    setFlag("incognitoMode", default: false)
    setFlag("useBuiltInBrowser", default: true)
    setFlag("navBarDoubleTapToTop", default: true)
    setFlag("tabBarMinimizeEnabled", default: true)
    setFlag("hideMedia", default: false)
    setFlag("imageGridLayout", default: false)
    setFlag("showBothUsername", default: false)
    setFlag("showShortcutInThread", default: true)
    setFlag("threadShowForumName", default: true)
    setFlag("showIpLocation", default: true)
    setFlag("showLevelBadge", default: true)
    setFlag("showLevelTitle", default: false)
    setFlag("hideBlockedContent", default: false)
    setFlag("blockVideo", default: false)
    setFlag("filterAdThreads", default: true)
    setFlag("filterDeletedThreads", default: true)
    setFlag("filterReplyFeedCards", default: true)
    setFlag("imageFadeIn", default: true)
    form.setValue(
      id: "searchImageRatio",
      value: TiebaPreferences.string(
        "searchImageRatio",
        allowed: Self.searchImageRatios.map(\.value),
        default: TiebaPreferences.bool("searchImagePortrait916", default: false)
          ? "portrait" : "original"))
    setFlag("searchCardTwoLine", default: true)
    setFlag("cardContentFlush", default: true)
    setFlag("collectSeeLz", default: true)
    setFlag("collectDescSort", default: false)
    form.setValue(
      id: "startTab",
      value: TiebaPreferences.string(
        "startTab", allowed: Self.startTabs.map(\.value), default: "index"))
    form.setValue(
      id: "defaultSortType",
      value: TiebaPreferences.string(
        "defaultSortType", allowed: Self.sortTypes.map(\.value), default: "0"))
    form.setValue(
      id: "defaultPostSort",
      value: TiebaPreferences.string(
        "defaultPostSort", allowed: Self.postSortTypes.map(\.value), default: "2"))
    form.setValue(
      id: "forumFabFunction",
      value: TiebaPreferences.string(
        "forumFabFunction", allowed: Self.fabFunctions.map(\.value), default: "refresh"))
    form.setValue(
      id: "timestampStyle",
      value: TiebaPreferences.string(
        "timestampStyle", allowed: Self.timestampStyles.map(\.value), default: "relative"))
  }

  private func setFlag(_ id: String, default fallback: Bool) {
    form.setValue(id: id, value: TiebaPreferences.bool(id, default: fallback) ? "1" : "0")
  }

  /// 默认值必须与旧实现的偏好默认表（DEFAULT_PREFERENCES）一致：
  /// 键缺失（用户从未改过）时界面显示的就是默认档。
  private func toggle(
    _ id: String, _ title: String, _ icon: String, default fallback: Bool,
    subtitle: String? = nil
  ) -> TiebaFormRow {
    var row = TiebaFormRow(
      id: id,
      kind: .toggle,
      title: title,
      icon: icon,
      value: TiebaPreferences.bool(id, default: fallback) ? "1" : "0"
    )
    row.subtitle = subtitle
    return row
  }

  private func picker(
    _ id: String, _ title: String, table: [(value: String, label: String)], value: String,
    icon: String, subtitle: String? = nil
  ) -> TiebaFormRow {
    // 图标：同组 toggle 行都有 29pt 图槽，picker 不给图标会导致同组文字左边缘锯齿。
    var row = TiebaFormRow(
      id: id,
      kind: .picker,
      title: title,
      icon: icon,
      value: value,
      options: options(table)
    )
    row.subtitle = subtitle
    return row
  }

  override func makeSections(dark: Bool) -> [TiebaFormSection] {
    switch page {
    case .homeAndList:
      return homeAndListSections()
    case .reading:
      return readingSections()
    case .mediaPrivacy:
      return mediaPrivacySections()
    }
  }

  private func homeAndListSections() -> [TiebaFormSection] {
    let startTab = TiebaPreferences.string(
      "startTab", allowed: Self.startTabs.map(\.value), default: "index")
    // 吧默认排序也走白名单（TiebaForumViewController 直接消费，脏值不能直通）。
    let sortType = TiebaPreferences.string(
      "defaultSortType", allowed: Self.sortTypes.map(\.value), default: "0")
    return [
      TiebaFormSection(
        title: "首页",
        rows: [
          toggle("homePageShowHistoryForum", "显示历史吧", "clock.fill", default: true),
          toggle("forumListSingle", "关注吧列表单列", "list.bullet", default: true),
          picker(
            "startTab", "启动默认页", table: Self.startTabs, value: startTab,
            icon: "square.grid.2x2.fill",
            subtitle: "冷启动后直接落在的底栏页面"),
        ]
      ),
      TiebaFormSection(
        title: "列表与收藏",
        rows: [
          picker(
            "defaultSortType", "吧默认排序方式", table: Self.sortTypes, value: sortType,
            icon: "arrow.up.arrow.down",
            subtitle: "进入贴吧列表时默认使用的排序"),
          toggle("collectSeeLz", "收藏贴子只看楼主", "person.fill", default: true),
          toggle("collectDescSort", "收藏贴子倒序查看", "arrow.up.arrow.down", default: false),
        ]
      ),
    ]
  }

  private func readingSections() -> [TiebaFormSection] {
    // 帖子页回复默认排序白名单（issue #10）。
    let postSort = TiebaPreferences.string(
      "defaultPostSort", allowed: Self.postSortTypes.map(\.value), default: "2")
    let fabFunction = TiebaPreferences.string(
      "forumFabFunction", allowed: Self.fabFunctions.map(\.value), default: "refresh")
    let timestamp = TiebaPreferences.string(
      "timestampStyle", allowed: Self.timestampStyles.map(\.value), default: "relative")
    return [
      TiebaFormSection(
        title: "阅读",
        rows: [
          toggle("incognitoMode", "无痕模式", "theatermasks.fill", default: false),
          toggle("useBuiltInBrowser", "使用内置浏览器", "safari.fill", default: true),
          toggle("navBarDoubleTapToTop", "双击顶栏回顶", "arrow.up.circle", default: true),
          toggle(
            "tabBarMinimizeEnabled", "底栏滚动收纳", "menubar.rectangle", default: true,
            subtitle: "上滑收起底部栏、下滑恢复；关闭后底栏常驻"),
        ]
      ),
      TiebaFormSection(
        title: "贴子",
        rows: [
          toggle("showBothUsername", "显示两个用户名", "person.2.fill", default: false),
          toggle("showShortcutInThread", "贴内显示快捷按钮", "bolt.fill", default: true),
          picker(
            "defaultPostSort", "帖子排序规则", table: Self.postSortTypes, value: postSort,
            icon: "arrow.up.arrow.down.circle",
            subtitle: "打开帖子页时回复的默认顺序"),
          toggle(
            "threadShowForumName", "帖子页显示吧名", "textformat", default: true,
            subtitle: "帖子页右上角吧头像旁显示当前吧名（如「iphone吧」）；关闭后只显示头像"),
          picker(
            "forumFabFunction", "悬浮按钮功能", table: Self.fabFunctions, value: fabFunction,
            icon: "hand.point.up.left.fill",
            subtitle: "帖子页右下角悬浮按钮执行的动作"),
          picker(
            "timestampStyle", "时间显示格式", table: Self.timestampStyles, value: timestamp,
            icon: "clock.fill",
            subtitle: "楼层时间显示为相对时间或绝对时间"),
          toggle("showIpLocation", "显示 IP 属地", "location.fill", default: true),
          toggle("showLevelBadge", "显示等级徽标", "shield.fill", default: true),
          toggle(
            "showLevelTitle", "等级后显示头衔", "tag.fill", default: false,
            subtitle: "如「Lv.5 F2.8」；头衔取该吧自定义等级名（服务端随作者下发）"),
        ]
      ),
    ]
  }

  private func mediaPrivacySections() -> [TiebaFormSection] {
    let searchRatio = TiebaPreferences.string(
      "searchImageRatio",
      allowed: Self.searchImageRatios.map(\.value),
      default: TiebaPreferences.bool("searchImagePortrait916", default: false)
        ? "portrait" : "original")
    return [
      TiebaFormSection(
        title: "媒体",
        rows: [
          toggle("hideMedia", "隐藏媒体内容", "photo.on.rectangle.angled", default: false),
          toggle(
            "imageGridLayout", "多图网格", "square.grid.3x2", default: false,
            subtitle: "两张并排、三到四张四宫格、五张以上六宫格；超过 6 张时第 6 格显示 +N"),
          toggle(
            "imageFadeIn", "图片渐显动画", "sparkles", default: true,
            subtitle: "图片加载完成时淡入；关闭后直接就绪上屏，进帖看图更跟手"),
          picker(
            "searchImageRatio", "搜索页图片比例", table: Self.searchImageRatios,
            value: searchRatio,
            icon: "aspectratio",
            subtitle: "搜索结果里的图片按原比例或固定比例裁切显示"),
          toggle(
            "searchCardTwoLine", "搜索页两行作者信息", "person.text.rectangle", default: true,
            subtitle: "作者区拆成两行：名字一行、发帖时间与吧名一行；标题与头像左对齐，不再缩进"),
          toggle(
            "cardContentFlush", "卡片正文与头像左对齐", "text.alignleft", default: true,
            subtitle: "动态流、吧页、搜索等所有帖子卡的标题/摘要/图片与头像左边缘对齐，正文不再缩进到名字列"),
        ]
      ),
      TiebaFormSection(
        title: "隐私与过滤",
        rows: [
          toggle("hideBlockedContent", "隐藏屏蔽内容", "nosign", default: false),
          toggle("blockVideo", "不显示视频贴", "video.slash.fill", default: false),
          toggle(
            "filterAdThreads", "过滤广告与直播贴", "cup.and.saucer.fill", default: true,
            subtitle: "关闭后信息流与吧内的广告、直播卡片原样展示"),
          toggle(
            "filterDeletedThreads", "过滤已删除的动态帖", "trash.slash.fill", default: true,
            subtitle: "动态流里原帖或引用的回复已删除、点进去只显示「帖子已被删除」的卡片直接隐藏"),
          toggle(
            "filterReplyFeedCards", "过滤回复类推荐卡", "text.bubble", default: true,
            subtitle: "动态流里「回复：…」开头的推荐卡点进去常只剩「帖子已被删除」，默认隐藏；关闭后原样显示"),
        ]
      ),
      TiebaFormSection(
        title: "账号同步",
        footer: "以本地为准、只增不删：黑名单只把本地新增推到云端，不把云端多出的条目写入本地；"
          + "反感吧会把云端已有的条目补进本地。单条推送失败不影响本地，每次同步都会记录时间。",
        rows: [
          TiebaFormRow(
            id: Self.syncBlacklistRowID,
            kind: .link,
            title: "同步账号黑名单",
            subtitle: syncSubtitle(.blacklist, rowID: Self.syncBlacklistRowID),
            icon: "person.crop.circle.badge.xmark",
            disabled: syncingRowIDs.contains(Self.syncBlacklistRowID)
          ),
          TiebaFormRow(
            id: Self.syncDislikeRowID,
            kind: .link,
            title: "同步反感吧",
            subtitle: syncSubtitle(.dislikeForums, rowID: Self.syncDislikeRowID),
            icon: "hand.thumbsdown.fill",
            disabled: syncingRowIDs.contains(Self.syncDislikeRowID)
          ),
        ]
      ),
    ]
  }

  // MARK: - 账号同步（F-E）

  private static let syncBlacklistRowID = "accountSync.blacklist"
  private static let syncDislikeRowID = "accountSync.dislikeForums"
  private var syncingRowIDs: Set<String> = []

  private func syncSubtitle(_ kind: TiebaAccountSyncService.Kind, rowID: String) -> String {
    if syncingRowIDs.contains(rowID) { return "同步中…" }
    return TiebaAccountSyncService.statusText(kind)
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
    reload()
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
        self.reload()
      } catch {
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(
          message: "\(kind.title)同步失败，本地数据未受影响：\(TiebaErrorCopy.message(for: error))",
          style: .error
        )
        guard let self else { return }
        self.syncingRowIDs.remove(rowID)
        self.reload()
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

  override func handle(_ event: TiebaFormEvent) {
    switch event {
    case .press(let id):
      if id == Self.syncBlacklistRowID {
        startSync(.blacklist, rowID: id)
      } else if id == Self.syncDislikeRowID {
        startSync(.dislikeForums, rowID: id)
      } else {
        super.handle(event)
      }
    case .toggle(let id, let value):
      // 触觉不在页面层补发：行内控件（cell.toggleChanged）拨动时已经发过一次，
      // 再补一次就是背靠背两次相同 pattern（用户口径「手感发糊」）。
      guard write(id, bool: value) else { return }
      // 底栏收纳立即生效（原生壳的唯一开关入口；旧实现侧内存副本见报告）。
      if id == "tabBarMinimizeEnabled" {
        TiebaNavigator.shared.setTabBarMinimizeEnabled(value)
      }
    case .pick(let id, let value):
      // 写入前按本页选项表白名单校验，脏值不得落库直达消费侧。
      let allowed: [String]
      switch id {
      case "startTab": allowed = Self.startTabs.map(\.value)
      case "defaultSortType": allowed = Self.sortTypes.map(\.value)
      case "defaultPostSort": allowed = Self.postSortTypes.map(\.value)
      case "forumFabFunction": allowed = Self.fabFunctions.map(\.value)
      case "timestampStyle": allowed = Self.timestampStyles.map(\.value)
      case "searchImageRatio": allowed = Self.searchImageRatios.map(\.value)
      default: return
      }
      guard allowed.contains(value) else { return }
      TiebaSceneHaptics.fire("toggle")
      // 行 id 与偏好键逐字同名（见 makeSections）：落库 + 回推走基类默认实现。
      super.handle(event)
    default:
      super.handle(event)
    }
  }
}
