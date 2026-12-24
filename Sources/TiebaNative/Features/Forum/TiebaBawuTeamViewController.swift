// 吧务团队（旧实现）：行渲染已是原生 TiebaKindListContentView，
// 本类只补数据（TiebaForumAPI.bawuTeam）与行模型（概览卡 / 角色分组 / 成员行）。
import UIKit

final class TiebaBawuTeamViewController: UIViewController, TiebaNativeScreen {
  private let name: String
  private let forumId: String

  private let list = TiebaKindListContentView()
  private let stateView = UIContentUnavailableView(configuration: .loading())

  private var team: TiebaBawuTeam?
  private var rowItems: [TiebaBawuTeam.Member?] = []
  private var rows: [TiebaTypedKindRow] = []
  /// 行页发布（页键守卫 + 整页后台测量都收敛在 driver）。
  private lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "bawu-\(forumId)")
  private var isLoading = false
  private var contentSizeRegistration: UITraitChangeRegistration?
  private var reloadTask: Task<Void, Never>?

  isolated deinit {
    reloadTask?.cancel()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed else {
      return
    }
    reloadTask?.cancel()
    reloadTask = nil
    isLoading = false
  }

  init(name: String, forumId: String) {
    // 吧名规范形 = 不带「吧」后缀，概览卡自己补「吧」，避免「XX吧吧管理团队」。
    self.name = name.hasSuffix("吧") ? String(name.dropLast()) : name
    self.forumId = forumId
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    list.translatesAutoresizingMaskIntoConstraints = false
    list.palette = TiebaChromePalette.listPalette()
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    list.isHidden = true
    stateView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(list)
    view.addSubview(stateView)
    NSLayoutConstraint.activate([
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: view.topAnchor),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: view.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaBawuTeamViewController, _: UITraitCollection) in
      controller.handleContentSizeChange()
    }
    reload()
  }

  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    list.palette = TiebaChromePalette.listPalette()
    guard let team else { return }
    let built = makeRows(team)
    rows = built.rows
    rowItems = built.items
    if !rows.isEmpty {
      publish(fresh: false)
    }
  }

  private func handleContentSizeChange() {
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    list.refreshHeaderForContentSizeChange()
    guard let team else { return }
    let built = makeRows(team)
    rows = built.rows
    rowItems = built.items
    if !rows.isEmpty {
      publish(fresh: true)
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyInsets()
    // 行宽契约 = 列表宽 − 2×horizontalInset（内缩含内容列居中留白）。
    driver.updateWidth(list.bounds.width - list.horizontalInset * 2)
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyInsets()
  }

  /// 原生列表自己不做安全区（contentInsetAdjustmentBehavior = .never），
  /// 顶部内白 = 状态栏 + 导航栏。
  private func applyInsets() {
    let top = view.safeAreaInsets.top
    let bottom = view.safeAreaInsets.bottom + 24
    list.contentInsetTop = top
    list.contentInsetBottom = bottom
    let indicatorInsets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
    if list.collectionView.verticalScrollIndicatorInsets != indicatorInsets {
      list.collectionView.verticalScrollIndicatorInsets = indicatorInsets
    }
  }

  // MARK: - 数据

  /// 下拉刷新与首载共用一条路径，只有用户下拉才补刷新触觉（原页面只在 onRefresh 里发）。
  private var isUserRefresh = false

  @objc private func reload() {
    guard !isLoading else {
      list.endRefreshing()
      return
    }
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !forumId.isEmpty else {
      isUserRefresh = false
      if team == nil { showState(.unavailable("缺少吧名或吧 ID，无法加载")) }
      list.endRefreshing()
      return
    }
    isLoading = true
    if team == nil { showState(.loading) }
    let knownId = forumId
    let name = self.name
    reloadTask?.cancel()
    reloadTask = Task { @MainActor [weak self] in
      defer {
        if let self {
          self.isLoading = false
          self.isUserRefresh = false
          self.list.endRefreshing()
          self.reloadTask = nil
        }
      }
      do {
        let targetId = knownId.isEmpty
          ? try await TiebaForumBoardAPI.resolveForumId(forumName: name) : knownId
        guard !Task.isCancelled, let self else { return }
        guard !targetId.isEmpty else {
          if self.team == nil { self.showState(.error("无法获取吧信息，请稍后重试")) }
          return
        }
        let result = try await TiebaForumAPI.bawuTeam(forumId: targetId)
        guard !Task.isCancelled else { return }
        self.team = result
        guard !result.roles.isEmpty else {
          self.showState(.empty)
          return
        }
        let built = self.makeRows(result)
        self.rows = built.rows
        self.rowItems = built.items
        self.showState(.content)
        self.publish(fresh: true)
        if self.isUserRefresh { TiebaSceneHaptics.fire("toggle") }
      } catch {
        guard !Task.isCancelled, let self else { return }
        if self.team == nil {
          self.showState(.error(TiebaErrorCopy.message(for: error)))
        } else {
          TiebaStatusPill.shared.show(message: TiebaErrorCopy.message(for: error), style: .error)
        }
      }
    }
  }

  private func publish(fresh: Bool) {
    driver.publishTypedRows(fresh: fresh) { [weak self] in
      self?.rows ?? []
    }
  }

  // MARK: - 强类型行模型

  private func makeRows(_ team: TiebaBawuTeam) -> (rows: [TiebaTypedKindRow], items: [TiebaBawuTeam.Member?]) {
    let theme = TiebaTypedSimpleRowColors.currentTheme()
    var rows: [TiebaTypedKindRow] = []
    var items: [TiebaBawuTeam.Member?] = []

    let total = team.totalNum > 0 ? team.totalNum : team.memberCount
    let forumLabel = name.isEmpty ? "本吧" : "\(name)吧"
    var summaryColors = theme
    summaryColors.bg = theme.iconBg
    summaryColors.iconBg = theme.badgeBg
    rows.append(.simple(TiebaTypedSimpleRow(
      variant: .summary,
      a11y: "\(forumLabel)管理团队",
      title: "\(forumLabel)管理团队",
      subtitle: "共 \(total) 名吧务成员",
      icon: "shield.lefthalf.filled",
      subtitleMarginTop: 2,
      iconSize: 20,
      iconBox: 40,
      iconBoxRadius: 12,
      titleSize: 16,
      titleWeight: 600,
      titleLineHeight: 21,
      subtitleSize: 12,
      subtitleWeight: 400,
      subtitleLineHeight: 16,
      colors: summaryColors
    )))
    items.append(nil)

    for role in team.roles {
      let roleName = role.name.isEmpty ? "吧务" : role.name
      rows.append(.simple(TiebaTypedSimpleRow(
        variant: .section,
        a11y: roleName,
        title: roleName,
        count: role.members.isEmpty ? "" : "\(role.members.count)人",
        colors: theme
      )))
      items.append(nil)

      for member in role.members {
        rows.append(.simple(TiebaTypedSimpleRow(
          variant: .user,
          a11y: member.displayName,
          title: member.displayName,
          subtitle: member.levelName.isEmpty ? member.roleName : "\(member.roleName) · \(member.levelName)",
          badge: member.userLevel > 0 ? "Lv.\(member.userLevel)" : "",
          avatar: member.portrait,
          avatarInitial: String(member.displayName.prefix(1)),
          showsChevron: true,
          marginH: 16,
          marginV: 4,
          paddingH: 14,
          paddingV: 11,
          gap: 12,
          radius: 20,
          borderWidth: 0.5,
          avatarSize: 46,
          chevronSize: 13,
          chevronWeight: 600,
          subtitleMarginTop: 2,
          badgePaddingH: 5,
          badgePaddingV: 1,
          badgeRadius: 8,
          badgeSpacing: 6,
          titleSize: 16,
          titleWeight: 600,
          titleLineHeight: 21,
          subtitleSize: 12,
          subtitleWeight: 400,
          subtitleLineHeight: 16,
          badgeSize: 10,
          badgeWeight: 700,
          badgeLineHeight: 14,
          colors: theme
        )))
        items.append(member)
      }
    }
    return (rows, items)
  }

  /// 行色板：行视图默认值就是迁移前的默认主题色，这里把自适应色按当前深浅解析成
  /// 串下发（默认值里的 user 行卡片底是固定白，深色下会亮块），主色换成主题主色。
  private func colorStrings() -> [String: String] {
    let palette = TiebaSimpleRowPalette.default
    let dark = TiebaChromeTheme.current.dark
    let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)

    func hex(_ color: UIColor) -> String {
      let resolved = color.resolvedColor(with: traits)
      var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
      resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
      if a >= 0.999 {
        return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
      }
      return String(
        format: "rgba(%d,%d,%d,%.2f)",
        Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()), a
      )
    }

    let tint = TiebaChromeTheme.current.tint
    return [
      "primary": hex(tint),
      "primarySoft": hex(tint.withAlphaComponent(0.12)),
      "card": hex(palette.base.card),
      "groupFill": hex(palette.groupFill),
      "surfaceSecondary": hex(palette.surfaceSecondary),
      "textTertiary": hex(TiebaAccessibleColors.metadata),
      "textDisabled": hex(palette.textDisabled),
      "divider": hex(palette.divider),
    ]
  }

  // MARK: - 事件

  private func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, _, _):
      guard index >= 0, index < rowItems.count,
        let member = rowItems[index], !member.userId.isEmpty
      else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.user(uid: member.userId))
    case .refreshRequested:
      isUserRefresh = true
      reload()
    default:
      break
    }
  }

  // MARK: - 状态

  private enum State {
    case loading
    case content
    case empty
    case error(String)
    case unavailable(String)
  }

  private func showState(_ state: State) {
    switch state {
    case .content:
      // 数据到手 ≠ 行能画：让位由列表在 setPage 落地时自己补（publish 紧随其后）。
      list.revealWhenReady { [weak self] in
        self?.stateView.isHidden = true
        self?.list.isHidden = false
      }
    case .loading:
      stateView.configuration = UIContentUnavailableConfiguration.loading()
      stateView.isHidden = false
      list.isHidden = true
    case .empty:
      stateView.showEmpty(
        image: "person.2",
        text: "暂无吧务信息",
        secondaryText: "这个吧还没有公开管理团队"
      )
      list.isHidden = true
    case .error(let message):
      stateView.showError(message) { [weak self] in self?.reload() }
      list.isHidden = true
    case .unavailable(let message):
      stateView.showEmpty(
        image: "exclamationmark.triangle",
        text: "无法打开",
        secondaryText: message
      )
      list.isHidden = true
    }
  }
}
