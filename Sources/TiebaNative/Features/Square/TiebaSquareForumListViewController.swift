// 广场 · 找吧（F-D）：分类 chip + 吧卡列表。
//
// 数据：TiebaSquareAPI.squareForums(className:page:count:)（proto 309653）。
// 吧卡：首字图标 + 吧名 + 「关注 N · 帖子 M」+ 已关注 badge；点击进吧。
// 关注：行右滑（关注/取关），调用 TiebaForumFeedAPI.like/unlike。
//   服务端 SquareForum 只有 forum_id/forum_name/is_like/member_count/thread_count，
//   没有 icon/intro 字段，所以图标用吧名首字、简介用关注数/帖子数代替（见报告，
//   跨域需求：请 api1 在 SquareForum 里补 icon/intro，这里已有降级路径）。
import UIKit

final class TiebaSquareForumListViewController: UIViewController {
  private struct Category {
    let value: String
    let title: String
  }

  /// className 直接透传 proto 的 class_name；空串 = 全部（服务端热门集合）。
  private static let categories: [Category] = [
    Category(value: "", title: "全部"),
    Category(value: "游戏", title: "游戏"),
    Category(value: "娱乐", title: "娱乐"),
    Category(value: "生活", title: "生活"),
    Category(value: "数码", title: "数码"),
  ]

  private let chipsScroll = UIScrollView()
  private let chipsStack = UIStackView()
  private let list = TiebaKindListContentView()
  private let stateView = TiebaStateContentView()
  private let pill = TiebaPhotoBrowserPillView()
  private lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "square-forums")

  private var items: [TiebaSquareAPI.SquareForum] = []
  /// 关注态的本地覆盖（乐观更新；服务端字段只给初始值，见 rows）。
  private var followedOverride: [Int64: Bool] = [:]
  private var className = ""
  private var page = 1
  private var hasMore = false
  private var isLoading = false
  private var loaded = false
  private var requestSeq = 0
  private var chipButtons: [UIButton] = []
  private var selectedChipIndex = 0

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
    setupChipBar()
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    list.onPageDataMissing = { [weak self] in self?.driver.republishCurrentPage() }
    // 右滑两个动作：关注 / 取关（系统动作条不按行变化，故两条常驻；
    // 行上的 badge 才是当前态，点错也不会重复关注——点赞接口幂等，失败会回滚）。
    list.swipeActions = [
      [
        "action": "follow", "title": "关注", "icon": "plus.circle.fill",
        "backgroundColor": "#34C759",
      ],
      [
        "action": "unfollow", "title": "取关", "icon": "minus.circle.fill",
        "backgroundColor": "#8E8E93",
      ],
    ]
    stateView.skeletonVariant = .row
    stateView.skeletonCount = 6
    stateView.isHidden = true
    for subview in [list, stateView, pill] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    NSLayoutConstraint.activate([
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: chipsScroll.bottomAnchor, constant: 8),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: list.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: list.bottomAnchor),
      pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      pill.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -40),
      pill.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.82),
    ])
    selectChip(index: 0)
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    list.contentInsetBottom = view.safeAreaInsets.bottom + 24
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let width = TiebaLayout.quantize(list.bounds.width - list.horizontalInset * 2)
    driver.updateWidth(width)
  }

  // MARK: - 分类 chip 条

  private func setupChipBar() {
    chipsScroll.translatesAutoresizingMaskIntoConstraints = false
    chipsScroll.showsHorizontalScrollIndicator = false
    chipsScroll.contentInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
    chipsStack.translatesAutoresizingMaskIntoConstraints = false
    chipsStack.axis = .horizontal
    chipsStack.spacing = 8
    view.addSubview(chipsScroll)
    chipsScroll.addSubview(chipsStack)
    NSLayoutConstraint.activate([
      chipsScroll.topAnchor.constraint(equalTo: view.topAnchor),
      chipsScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      chipsScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      chipsScroll.heightAnchor.constraint(equalToConstant: 40),
      chipsStack.topAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.topAnchor),
      chipsStack.bottomAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.bottomAnchor),
      chipsStack.leadingAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.leadingAnchor),
      chipsStack.trailingAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.trailingAnchor),
      chipsStack.heightAnchor.constraint(equalTo: chipsScroll.frameLayoutGuide.heightAnchor),
    ])
    for (index, category) in Self.categories.enumerated() {
      var config = UIButton.Configuration.gray()
      config.title = category.title
      config.cornerStyle = .capsule
      config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14)
      config.baseForegroundColor = TiebaChromeTheme.current.background.isBright
        ? .label : .white
      let button = UIButton(configuration: config)
      button.tag = index
      button.addTarget(self, action: #selector(handleChipTap(_:)), for: .touchUpInside)
      chipButtons.append(button)
      chipsStack.addArrangedSubview(button)
    }
  }

  private func selectChip(index: Int) {
    guard Self.categories.indices.contains(index) else { return }
    selectedChipIndex = index
    let tint = TiebaChromeTheme.current.tint
    for (offset, button) in chipButtons.enumerated() {
      let selected = offset == index
      button.configuration?.baseBackgroundColor = selected
        ? tint.withAlphaComponent(0.18) : nil
      button.configuration?.baseForegroundColor = selected ? tint : .secondaryLabel
    }
    let next = Self.categories[index].value
    guard next != className || !loaded else { return }
    className = next
    reload()
  }

  @objc private func handleChipTap(_ sender: UIButton) {
    guard Self.categories.indices.contains(sender.tag) else { return }
    TiebaSceneHaptics.fire("segment")
    selectChip(index: sender.tag)
  }

  // MARK: - 数据

  func squareReloadIfNeeded() {
    guard !loaded, !isLoading else { return }
    reload()
  }

  private func reload() {
    requestSeq += 1
    let seq = requestSeq
    isLoading = true
    showState(.loading)
    Task { @MainActor in
      defer {
        if seq == requestSeq { isLoading = false }
      }
      do {
        let result = try await TiebaSquareAPI.squareForums(
          className: className, page: 1, count: 30
        )
        guard seq == requestSeq else { return }
        items = result.items
        page = 1
        hasMore = result.hasMore
        loaded = true
        guard !result.items.isEmpty else {
          showState(.empty(image: "square.grid.2x2", text: "这个分类下还没有吧", retryTitle: "刷新"))
          return
        }
        list.footerState = result.hasMore ? .more : .none
        publish(fresh: true, reveal: true)
      } catch {
        guard seq == requestSeq else { return }
        showState(.error(message: error.localizedDescription))
      }
    }
  }

  private func loadMore() {
    guard hasMore, !isLoading else { return }
    isLoading = true
    list.footerState = .loading
    let next = page + 1
    let seq = requestSeq
    Task { @MainActor in
      defer {
        if seq == requestSeq { isLoading = false }
      }
      do {
        let result = try await TiebaSquareAPI.squareForums(
          className: className, page: next, count: 30
        )
        guard seq == requestSeq else { return }
        items.append(contentsOf: result.items)
        page = next
        hasMore = result.hasMore
        list.footerState = result.hasMore ? .more : .none
        publish(fresh: false)
      } catch {
        guard seq == requestSeq else { return }
        list.footerState = hasMore ? .more : .none
        pill.showResult(success: false, text: "加载失败")
      }
    }
  }

  // MARK: - 行

  private func publish(fresh: Bool, reveal: Bool = false) {
    var onLanded: (@MainActor () -> Void)?
    if reveal {
      onLanded = { [weak self] in
        guard let self else { return }
        stateView.isHidden = true
        list.isHidden = false
      }
    }
    driver.publish(fresh: fresh, onLanded: onLanded) { [weak self] in
      self?.rows() ?? []
    }
  }

  private func rows() -> [[String: Any]] {
    items.map { forum in
      let liked = followedOverride[forum.forumId] ?? forum.isLiked
      var row: [String: Any] = [
        "kind": "simple",
        "variant": "user",
        "a11y": "\(forum.name)，关注 \(self.formatted(forum.memberCount))，帖子 \(self.formatted(forum.threadCount))",
        "avatarInitial": String(forum.name.prefix(1)),
        "avatarSize": 46,
        "title": forum.name,
        "titleSize": 16,
        "titleWeight": 600,
        "titleLineHeight": 21,
        "subtitle": "关注 \(self.formatted(forum.memberCount)) · 帖子 \(self.formatted(forum.threadCount))",
        "subtitleSize": 13,
        "subtitleLineHeight": 18,
        "subtitleMarginTop": 2,
        "chevron": true,
        "chevronSize": 13,
        "marginH": 14,
        "marginV": 4,
        "paddingH": 14,
        "paddingV": 11,
        "radius": 20,
        "gap": 12,
        "borderWidth": 0.5,
      ]
      if liked {
        row["badge"] = "已关注"
        row["badgeSize"] = 12
        row["badgeWeight"] = 600
        row["badgePaddingH"] = 7
        row["badgePaddingV"] = 3
        row["badgeRadius"] = 8
      }
      row["colors"] = TiebaRowTheme.colors()
      return row
    }
  }

  private func showState(_ state: TiebaState) {
    stateView.state = state
    stateView.isHidden = false
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.onButtonPress = { [weak self] _ in self?.reload() }
    list.isHidden = true
  }

  private func formatted(_ value: Int) -> String {
    if value >= 10_000 {
      return String(format: "%.1f万", Double(value) / 10_000)
    }
    return "\(value)"
  }

  // MARK: - 事件

  private func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, _, _):
      guard items.indices.contains(index) else { return }
      let forum = items[index]
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.forum(name: forum.name, forumId: String(forum.forumId)))
    case .swipeAction(let index, let action):
      guard items.indices.contains(index) else { return }
      switch action {
      case "follow": toggleFollow(items[index], follow: true, index: index)
      case "unfollow": toggleFollow(items[index], follow: false, index: index)
      default: break
      }
    case .reachEnd:
      loadMore()
    case .refreshRequested:
      reload()
    default:
      break
    }
  }

  private func toggleFollow(_ forum: TiebaSquareAPI.SquareForum, follow: Bool, index: Int) {
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaSceneHaptics.fire("action-fail")
      TiebaNavigator.shared.navigate(.login)
      return
    }
    let before = followedOverride[forum.forumId] ?? forum.isLiked
    guard before != follow else {
      pill.showResult(success: true, text: follow ? "已关注" : "已取消关注")
      return
    }
    followedOverride[forum.forumId] = follow
    TiebaSceneHaptics.fire("favorite")
    publish(fresh: false)
    Task { @MainActor in
      do {
        let tbs = (try? await TiebaSession.requireTbs()) ?? ""
        if follow {
          _ = try await TiebaForumFeedAPI.like(
            forumId: String(forum.forumId), forumName: forum.name, tbs: tbs
          )
        } else {
          try await TiebaForumFeedAPI.unlike(
            forumId: String(forum.forumId), forumName: forum.name, tbs: tbs
          )
        }
        TiebaSceneHaptics.fire("action-success")
        pill.showResult(success: true, text: follow ? "已关注 \(forum.name)" : "已取消关注")
      } catch {
        followedOverride[forum.forumId] = before
        TiebaSceneHaptics.fire("action-fail")
        pill.showResult(success: false, text: follow ? "关注失败，请稍后重试" : "取关失败，请稍后重试")
        publish(fresh: false)
      }
    }
  }
}

extension TiebaSquareForumListViewController: TiebaSquareReloadable, TiebaSquareThemeable {
  func squareThemeDidChange() {
    selectChip(index: selectedChipIndex)
    // 已发布的行字色/底色在字典里是发布时刻的色板：重推一遍。
    if !items.isEmpty { publish(fresh: false) }
  }
}

private extension UIColor {
  /// 粗略亮度判断：用于 chip 选中态的默认前景色（浅底深字/深底浅字）。
  var isBright: Bool {
    var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
    guard getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return true }
    return (0.299 * red + 0.587 * green + 0.114 * blue) > 0.6
  }
}
