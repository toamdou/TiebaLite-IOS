// 广场 · 签到榜（F-D）：排名 / 吧名 / 签到人数，「我关注的吧」高亮。
//
// 数据：TiebaSquareAPI.rankForums(forumName:type:page:)（sign/index 落地页）。
// 该页是「贴吧排行榜」目录级榜单（以某个吧所属目录为单位统计），没有真·全站榜，
// 所以页内提供目录 chip；默认「游戏」，切换目录即换 kw。
// 自己高亮：拉取关注吧列表（TiebaProfileAPI.likedForums），命中的行加「我关注」badge。
import UIKit

final class TiebaSignRankViewController: UIViewController {
  private struct Catalog {
    let title: String
    /// sign/index 的 kw：任一属于目标目录的吧名（实测：游戏/娱乐/生活/百度/综合/贴吧）。
    let keyword: String
  }

  private static let catalogs: [Catalog] = [
    Catalog(title: "游戏", keyword: "游戏"),
    Catalog(title: "娱乐", keyword: "娱乐"),
    Catalog(title: "生活", keyword: "生活"),
    Catalog(title: "数码", keyword: "百度"),
    Catalog(title: "综合", keyword: "综合"),
    Catalog(title: "服务中心", keyword: "贴吧"),
  ]

  private let chipsScroll = UIScrollView()
  private let chipsStack = UIStackView()
  private let typeControl = UISegmentedControl(items: TiebaSquareAPI.RankType.allCases.map(\.title))
  private let noteLabel = UILabel()
  private let list = TiebaKindListContentView()
  private let stateView = TiebaStateContentView()
  private let pill = TiebaPhotoBrowserPillView()
  private lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "square-sign-rank")

  private var items: [TiebaSquareAPI.RankForum] = []
  private var likedForums: Set<String> = []
  private var catalogIndex = 0
  private var type: TiebaSquareAPI.RankType = .weekly
  private var page = 1
  private var hasMore = false
  private var isLoading = false
  private var loaded = false
  private var requestSeq = 0
  private var chipButtons: [UIButton] = []

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
    setupHeader()
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    list.onPageDataMissing = { [weak self] in self?.driver.republishCurrentPage() }
    stateView.skeletonVariant = .row
    stateView.skeletonCount = 8
    stateView.isHidden = true
    for subview in [list, stateView, pill] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    NSLayoutConstraint.activate([
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: noteLabel.bottomAnchor, constant: 8),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: list.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: list.bottomAnchor),
      pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      pill.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -40),
      pill.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.82),
    ])
    selectCatalog(index: 0, force: true)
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

  // MARK: - 头部（目录 chip + 周期分段 + 口径说明）

  private func setupHeader() {
    chipsScroll.translatesAutoresizingMaskIntoConstraints = false
    chipsScroll.showsHorizontalScrollIndicator = false
    chipsScroll.contentInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
    chipsStack.translatesAutoresizingMaskIntoConstraints = false
    chipsStack.axis = .horizontal
    chipsStack.spacing = 8
    view.addSubview(chipsScroll)
    chipsScroll.addSubview(chipsStack)

    typeControl.selectedSegmentIndex = TiebaSquareAPI.RankType.allCases.firstIndex(of: type) ?? 0
    typeControl.addTarget(self, action: #selector(handleTypeChange), for: .valueChanged)
    if #available(iOS 26.0, *) {
      typeControl.selectedSegmentTintColor = nil
    }

    noteLabel.numberOfLines = 0
    noteLabel.text = "贴吧排行榜以目录为单位统计（选任一同目录吧名即可切换目录）"
    noteLabel.font = .preferredFont(forTextStyle: .caption1)
    noteLabel.textColor = .secondaryLabel
    noteLabel.translatesAutoresizingMaskIntoConstraints = false
    typeControl.translatesAutoresizingMaskIntoConstraints = false
    for subview in [typeControl, noteLabel] as [UIView] {
      view.addSubview(subview)
    }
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
      typeControl.topAnchor.constraint(equalTo: chipsScroll.bottomAnchor, constant: 2),
      typeControl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
      typeControl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
      noteLabel.topAnchor.constraint(equalTo: typeControl.bottomAnchor, constant: 6),
      noteLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
      noteLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
    ])
    for (index, catalog) in Self.catalogs.enumerated() {
      var config = UIButton.Configuration.gray()
      config.title = catalog.title
      config.cornerStyle = .capsule
      config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14)
      let button = UIButton(configuration: config)
      button.tag = index
      button.addTarget(self, action: #selector(handleChipTap(_:)), for: .touchUpInside)
      chipButtons.append(button)
      chipsStack.addArrangedSubview(button)
    }
    applyChipSelection()
  }

  private func applyChipSelection() {
    let tint = TiebaChromeTheme.current.tint
    for (offset, button) in chipButtons.enumerated() {
      let selected = offset == catalogIndex
      button.configuration?.baseBackgroundColor = selected
        ? tint.withAlphaComponent(0.18) : nil
      button.configuration?.baseForegroundColor = selected ? tint : .secondaryLabel
    }
  }

  private func selectCatalog(index: Int, force: Bool = false) {
    guard Self.catalogs.indices.contains(index) else { return }
    guard force || index != catalogIndex else { return }
    catalogIndex = index
    applyChipSelection()
    reload(resetHighlight: force || likedForums.isEmpty)
  }

  @objc private func handleChipTap(_ sender: UIButton) {
    guard Self.catalogs.indices.contains(sender.tag), sender.tag != catalogIndex else { return }
    TiebaSceneHaptics.fire("segment")
    selectCatalog(index: sender.tag)
  }

  @objc private func handleTypeChange() {
    guard let next = TiebaSquareAPI.RankType(rawValue: typeControl.selectedSegmentIndex),
          next != type else { return }
    TiebaSceneHaptics.fire("segment")
    type = next
    reload()
  }

  // MARK: - 数据

  func squareReloadIfNeeded() {
    guard !loaded, !isLoading else { return }
    reload(resetHighlight: true)
  }

  private func reload(resetHighlight: Bool = false) {
    requestSeq += 1
    let seq = requestSeq
    let keyword = Self.catalogs[catalogIndex].keyword
    isLoading = true
    showState(.loading)
    if resetHighlight {
      loadLikedForums()
    }
    Task { @MainActor in
      defer {
        if seq == requestSeq { isLoading = false }
      }
      do {
        let result = try await TiebaSquareAPI.rankForums(
          forumName: keyword, type: type, page: 1
        )
        guard seq == requestSeq else { return }
        items = result.items
        page = 1
        hasMore = result.hasMore
        loaded = true
        guard !result.items.isEmpty else {
          showState(.empty(image: "trophy", text: "这个目录暂时没有榜单数据", retryTitle: "刷新"))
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
    let keyword = Self.catalogs[catalogIndex].keyword
    let seq = requestSeq
    Task { @MainActor in
      defer {
        if seq == requestSeq { isLoading = false }
      }
      do {
        let result = try await TiebaSquareAPI.rankForums(
          forumName: keyword, type: type, page: next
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

  /// 「自己高亮」：关注吧名单（未登录/失败静默，不阻断榜单本身）。
  private func loadLikedForums() {
    let uid = TiebaBackgroundSnapshot.shared.uid
    guard !uid.isEmpty else {
      likedForums = []
      return
    }
    Task { @MainActor in
      var names: Set<String> = []
      var cursor = 1
      while cursor <= 5 {
        guard let result = try? await TiebaProfileAPI.likedForums(uid: uid, page: cursor) else {
          break
        }
        names.formUnion(result.items.map(\.forumName).filter { !$0.isEmpty })
        guard result.hasMore, !result.items.isEmpty else { break }
        cursor += 1
      }
      guard names != likedForums else { return }
      likedForums = names
      if !items.isEmpty { publish(fresh: false) }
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
      let followed = likedForums.contains(forum.name)
      var row: [String: Any] = [
        "kind": "simple",
        "variant": "user",
        "a11y": "第 \(forum.rank) 名，\(forum.name)，签到 \(forum.signCount) 人",
        "avatarInitial": String(forum.name.prefix(1)),
        "avatarSize": 46,
        "title": "\(forum.rank). \(forum.name)",
        "titleSize": 16,
        "titleWeight": 600,
        "titleLineHeight": 21,
        "subtitle": "签到 \(self.formatted(forum.signCount)) 人 · 会员 \(self.formatted(forum.memberCount))",
        "subtitleSize": 13,
        "subtitleLineHeight": 18,
        "subtitleMarginTop": 2,
        "chevron": false,
        "marginH": 14,
        "marginV": 4,
        "paddingH": 14,
        "paddingV": 11,
        "radius": 20,
        "gap": 12,
        "borderWidth": 0.5,
      ]
      if followed {
        row["badge"] = "我关注"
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
    if value >= 10_000 { return String(format: "%.1f万", Double(value) / 10_000) }
    return "\(value)"
  }

  // MARK: - 事件

  private func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, _, _):
      guard items.indices.contains(index) else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.forum(name: items[index].name))
    case .reachEnd:
      loadMore()
    case .refreshRequested:
      reload()
    default:
      break
    }
  }
}

extension TiebaSignRankViewController: TiebaSquareReloadable, TiebaSquareThemeable {
  func squareThemeDidChange() {
    applyChipSelection()
    noteLabel.textColor = .secondaryLabel
    if !items.isEmpty { publish(fresh: false) }
  }
}
