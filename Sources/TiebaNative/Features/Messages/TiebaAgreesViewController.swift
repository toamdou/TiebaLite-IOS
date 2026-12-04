// F-G · 消息中心「收到的赞」页（新 src/components/notifications 的 AgreeTabList）
//
// 数据 = TiebaMessageExtraAPI.agrees（JSON /c/u/feed/agreeme，游标分页：把上一页最后
// 一条的 agree_id 作为下一页的 id 参数）。行 = TiebaSimpleRows 的 message 变体（与
// 回复/提到两页同字号与色板，只换图标与副标题口径），列表 = TiebaKindListContentView。
//
// 复用口径：分页代际守卫 / 待补拉合并 / 骨架首屏 / footer 分页 / 空态失败不破坏消息
// 根屏，全部沿用 TiebaMessageListViewController 的成熟实现。
import UIKit

final class TiebaAgreesViewController: UIViewController, TiebaMessagePage {
  private let list = TiebaKindListContentView()
  private let stateView = TiebaStateContentView()
  private let pill = TiebaPhotoBrowserPillView()

  private var items: [TiebaMessageExtraAPI.AgreeItem] = []
  private var visibleItems: [TiebaMessageExtraAPI.AgreeItem] = []
  /// 游标：下一页请求带上一页最后一条的 agree_id（没有页码语义）。
  private var nextAgreeId: Int64 = 0
  private var hasMore = true
  private var page = 1
  private var isLoading = false
  private var isLoadingMore = false
  private var isUserRefresh = false
  private var reloadRequested = false
  private var listGeneration = 0
  private var lastLoadedAt = Date.distantPast
  private lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "agrees")

  private var palette: TiebaSimpleRowPalette = .default

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
    applyPalette()
    list.isHidden = true
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    stateView.isHidden = true
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.skeletonVariant = .row
    stateView.skeletonInsets = UIEdgeInsets(top: 8, left: 16, bottom: 24, right: 16)
    list.horizontalInset = 16
    stateView.onButtonPress = { [weak self] _ in self?.reload() }
    for subview in [list, stateView, pill] as [UIView] {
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
      pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      pill.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
      pill.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.82),
      pill.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.floatingMaxWidth),
    ])
    load()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyInsets()
    driver.updateWidth(list.bounds.width - list.horizontalInset * 2)
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyInsets()
  }

  private func applyInsets() {
    list.contentInsetTop = 6
    list.contentInsetBottom = view.safeAreaInsets.bottom + 16
  }

  func screenThemeDidChange() {
    applyPalette()
    guard !visibleItems.isEmpty else { return }
    publish(fresh: false)
  }

  private func applyPalette() {
    palette = TiebaChromePalette.listPalette()
    list.palette = palette
  }

  // MARK: - 外部驱动（TiebaMessagePage）

  private weak var cachedTrackedScrollView: UIScrollView?
  func resolvedTrackedScrollView() -> UIScrollView? {
    if let cached = cachedTrackedScrollView, cached.window != nil { return cached }
    let resolved = list.primaryScrollView()
    cachedTrackedScrollView = resolved
    return resolved
  }

  func loadIfNeeded() {
    if items.isEmpty, !isLoading { load() }
  }

  func refreshFromReselect() {
    list.scrollToTop(animated: true)
    isUserRefresh = true
    reload()
  }

  func handleBecameVisible() {
    guard !items.isEmpty else { return }
    if Date().timeIntervalSince(lastLoadedAt) > 300 {
      reload()
      return
    }
    republishIfEvicted()
  }

  // MARK: - 数据

  private func load() {
    guard !isLoading else {
      reloadRequested = true
      list.endRefreshing()
      return
    }
    guard TiebaUserAPI.isLoggedIn else {
      reloadRequested = false
      list.endRefreshing()
      return
    }
    nextAgreeId = 0
    page = 1
    hasMore = true
    isLoading = true
    reloadRequested = false
    listGeneration &+= 1
    let generation = listGeneration
    if items.isEmpty { showState(.loading) }
    let targetPage = page
    Task { @MainActor in
      defer {
        isLoading = false
        isUserRefresh = false
        list.endRefreshing()
        if reloadRequested { load() }
      }
      do {
        let result = try await TiebaMessageExtraAPI.agrees(
          lastAgreeId: 0,
          count: 20,
          page: targetPage
        )
        guard generation == listGeneration else { return }
        items = result.items
        hasMore = result.hasMore
        nextAgreeId = result.nextAgreeId ?? items.last?.agreeId ?? 0
        page = targetPage + 1
        lastLoadedAt = Date()
        isLoadingMore = false
        applyFilter()
        publish(fresh: true)
        if visibleItems.isEmpty {
          showState(.empty)
        } else {
          list.footerState = hasMore ? .more : .none
          showList()
        }
        if isUserRefresh { TiebaSceneHaptics.fire("toggle") }
      } catch {
        if items.isEmpty {
          showState(.error(error.localizedDescription))
        } else {
          pill.showResult(success: false, text: "加载失败")
        }
      }
    }
  }

  private func reload() {
    reloadRequested = true
    load()
  }

  private func loadMore() {
    guard hasMore, !isLoading, !isLoadingMore, nextAgreeId > 0 else { return }
    isLoadingMore = true
    list.footerState = .loading
    let cursor = nextAgreeId
    let targetPage = page
    let generation = listGeneration
    Task { @MainActor in
      defer {
        isLoadingMore = false
        if generation == listGeneration {
          list.footerState = hasMore ? .more : .none
        }
      }
      do {
        let result = try await TiebaMessageExtraAPI.agrees(
          lastAgreeId: cursor,
          count: 20,
          page: targetPage
        )
        guard generation == listGeneration else { return }
        // 游标翻页只 append；服务端可能因新赞插入而回吐重复 agree_id，去重保序。
        let known = Set(items.map(\.agreeId))
        let fresh = result.items.filter { !known.contains($0.agreeId) }
        page = targetPage + 1
        hasMore = result.hasMore && !fresh.isEmpty
        nextAgreeId = result.nextAgreeId ?? result.items.last?.agreeId ?? cursor
        items.append(contentsOf: fresh)
        lastLoadedAt = Date()
        applyFilter()
        publish(fresh: false)
      } catch {
        pill.showResult(success: false, text: "加载失败")
      }
    }
  }

  private func applyFilter() {
    let filter = TiebaPostBlockFilter.load()
    if filter.isEmpty, filter.users.isEmpty {
      visibleItems = items
      return
    }
    visibleItems = items.filter { item in
      if filter.isContentBlocked(item.postText) || filter.isContentBlocked(item.threadTitle) {
        return false
      }
      if !item.userUid.isEmpty,
        filter.isUserBlocked(uid: item.userUid, name: item.userName)
      {
        return false
      }
      return true
    }
  }

  // MARK: - 发布

  private func publish(fresh: Bool) {
    driver.publish(fresh: fresh) { [weak self] () -> [[String: Any]] in
      guard let self else { return [] }
      return visibleItems.map { Self.row(for: $0, palette: palette) }
    }
  }

  private func republishIfEvicted() {
    guard !driver.pageKey.isEmpty, !visibleItems.isEmpty, list.bounds.width > 0 else { return }
    let live = TiebaKindRowPages.shared.liveRowCount(
      pageKey: driver.pageKey,
      containerWidth: TiebaLayout.quantize(list.bounds.width - list.horizontalInset * 2)
    )
    guard live < visibleItems.count else { return }
    publish(fresh: false)
  }

  /// 行字典：message 变体（与 TiebaMessageAPI.row 同键同字号，只换图标/副标题）。
  static func row(
    for item: TiebaMessageExtraAPI.AgreeItem,
    palette: TiebaSimpleRowPalette
  ) -> [String: Any] {
    let subtitle: String
    if !item.threadTitle.isEmpty, !item.forumName.isEmpty {
      subtitle = "【\(item.objectType.title)】\(item.forumName)吧 · \(item.threadTitle)"
    } else if !item.threadTitle.isEmpty {
      subtitle = "【\(item.objectType.title)】\(item.threadTitle)"
    } else if !item.forumName.isEmpty {
      subtitle = "【\(item.objectType.title)】\(item.forumName)吧"
    } else {
      subtitle = "【\(item.objectType.title)】"
    }
    let content = item.postText.isEmpty ? item.threadTitle : item.postText
    return [
      "variant": "message",
      "a11y": "\(item.displayName) 赞了\(item.objectType.title)",
      "avatar": item.avatarURL?.absoluteString ?? "",
      "avatarInitial": item.displayName.isEmpty ? "吧" : String(item.displayName.prefix(1)),
      "unread": false,
      "name": item.displayName,
      "nameSize": 15,
      "nameWeight": 600,
      "nameLineHeight": 20,
      "icon": "hand.thumbsup.fill",
      "iconSize": 13,
      "content": content.isEmpty ? "..." : content,
      "contentSize": 15,
      "contentWeight": 400,
      "contentLineHeight": 20,
      "contentLines": 2,
      "threadTitle": subtitle,
      "threadSize": 12,
      "threadWeight": 400,
      "threadLineHeight": 16,
      "time": TiebaTimeText.label(ms: item.createTime.timeIntervalSince1970 * 1000),
      "timeSize": 11,
      "timeWeight": 400,
      "timeLineHeight": 13,
      "colors": [
        "bg": TiebaMessageAPI.hex(palette.base.card),
        "unreadDotColor": TiebaMessageAPI.hex(palette.base.primary),
        "iconColor": TiebaMessageAPI.hex(palette.success),
      ],
    ]
  }

  // MARK: - 状态

  private enum State {
    case loading
    case empty
    case error(String)
  }

  private func showState(_ state: State) {
    switch state {
    case .loading:
      stateView.applyListState(.loading)
    case .empty:
      // 与「消息」页骨架一致：空态不占满整页，仍在本页滚动容器里。
      stateView.applyListState(
        .empty(
          image: "hand.thumbsup",
          title: "暂无收到的赞",
          subtitle: "你收到的赞会显示在这里",
          refresh: true
        )
      )
    case .error(let message):
      stateView.applyListState(.error(message))
    }
    stateView.isHidden = false
    list.isHidden = true
  }

  private func showList() {
    list.revealWhenReady { [weak self] in
      self?.stateView.isHidden = true
      self?.list.isHidden = false
    }
  }

  // MARK: - 事件

  private func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, let region, _):
      handleRowTap(index: index, region: region)
    case .reachEnd, .footerTap:
      loadMore()
    case .refreshRequested:
      isUserRefresh = true
      reload()
    default:
      break
    }
  }

  private func handleRowTap(index: Int, region: String) {
    guard visibleItems.indices.contains(index) else { return }
    let item = visibleItems[index]
    if region == "avatar" {
      guard !item.userUid.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      // F-F：有吧上下文的点用户头像 → 先弹吧内资料卡（等级/经验/头衔），
      // 资料卡失败时按钮降级为直接进主页；没有吧上下文则维持原样跳主页。
      if item.forumId > 0, !item.forumName.isEmpty {
        presentUserCard(for: item)
      } else {
        TiebaNavigator.shared.navigate(.user(uid: item.userUid))
      }
      return
    }
    guard item.threadId > 0 else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(
      .thread(
        id: String(item.threadId),
        postId: item.postId > 0 ? String(item.postId) : nil
      )
    )
  }

  /// F-F：吧内资料卡（复用根屏同一套 sheet 呈现）。
  private func presentUserCard(for item: TiebaMessageExtraAPI.AgreeItem) {
    let card = TiebaUserCardViewController.makeSheet(
      forumId: item.forumId,
      forumName: item.forumName,
      uid: item.userUid,
      portrait: item.portrait
    )
    present(card, animated: true)
  }
}
