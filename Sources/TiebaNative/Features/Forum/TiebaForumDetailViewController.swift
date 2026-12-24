// 吧详情（旧实现）：系统 insetGrouped 表格 + 两个自绘
// 卡片（资料卡 / 数据卡），数据与动作全在原生（TiebaForumAPI + TiebaLinkOpener）。
import UIKit

final class TiebaForumDetailViewController: UIViewController, TiebaNativeScreen {
  var screenTitle: String? { "吧信息" }

  /// 1–18 级头衔表入口（F-G）。走壳的右栏项，不额外改共享导航基础设施。
  var screenRightBarItems: [UIBarButtonItem]? {
    let item = UIBarButtonItem(
      image: UIImage(systemName: "list.number"),
      style: .plain,
      target: self,
      action: #selector(openLevelTableFromChrome)
    )
    item.accessibilityLabel = "吧等级头衔"
    item.accessibilityHint = "查看等级头衔与升级经验"
    return [item]
  }

  @objc private func openLevelTableFromChrome() {
    presentLevelTable()
  }

  private let name: String
  private let forumId: String
  /// 路由未带吧 ID 时由 bootstrap 解析出的真实 ID：统计/等级与子页路由要用它。
  private var resolvedForumId: String

  private let table = UITableView(frame: .zero, style: .insetGrouped)
  private let refreshControl = UIRefreshControl()
  private let stateView = UIContentUnavailableView(configuration: .loading())

  private enum Row {
    case profile
    case stats
    case trend
    case levelEntry
    case link(route: TiebaRoute, title: String, subtitle: String, icon: String, tint: UIColor)
    case text(String, icon: String?, color: UIColor?)
    case value(String, String)
    case browser
  }

  private struct Section {
    let title: String?
    var rows: [Row]
  }

  private var sections: [Section] = []
  private var detail: TiebaForumDetail?
  private var isLoading = false
  private var contentSizeRegistration: UITraitChangeRegistration?

  // F-G：近 7 天活跃/签到趋势（get_statistics，需吧务权限；失败静默隐藏）与
  // 1–18 级头衔表（get_forum_level，高亮当前等级）。
  private var statistics: TiebaForumStatAPI.ForumStatistics?
  private var levelInfo: TiebaForumStatAPI.ForumLevelInfo?
  private var statisticsRequested = false
  private var levelRequested = false
  private var reloadTask: Task<Void, Never>?
  private var statisticsTask: Task<Void, Never>?
  private var levelTask: Task<Void, Never>?
  /// 账号切换：isLike / 等级 / 吧务统计均是账号相关，切号/登出后清空重拉。
  private var observedSessionUid = ""
  private var reloadSeq = 0

  isolated deinit {
    reloadTask?.cancel()
    statisticsTask?.cancel()
    levelTask?.cancel()
    NotificationCenter.default.removeObserver(self)
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed else {
      return
    }
    reloadTask?.cancel()
    reloadTask = nil
    statisticsTask?.cancel()
    statisticsTask = nil
    levelTask?.cancel()
    levelTask = nil
    isLoading = false
  }

  init(name: String, forumId: String) {
    // 吧名规范形 = 不带「吧」后缀（同 TiebaForumViewController），否则资料卡会显示「XX吧吧」。
    self.name = name.tiebaForumName
    let trimmedId = forumId.trimmingCharacters(in: .whitespacesAndNewlines)
    self.forumId = trimmedId
    self.resolvedForumId = trimmedId
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    applyTheme()
    table.dataSource = self
    table.delegate = self
    table.register(TiebaForumProfileCell.self, forCellReuseIdentifier: TiebaForumProfileCell.reuseID)
    table.register(TiebaForumStatsCell.self, forCellReuseIdentifier: TiebaForumStatsCell.reuseID)
    table.register(TiebaForumSelectableCell.self, forCellReuseIdentifier: TiebaForumSelectableCell.reuseID)
    table.register(TiebaForumTrendCell.self, forCellReuseIdentifier: TiebaForumTrendCell.reuseID)
    table.register(UITableViewCell.self, forCellReuseIdentifier: "default")
    refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    table.refreshControl = refreshControl
    stateView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(table)
    view.addSubview(stateView)
    TiebaForumReadableColumn.constrain(table, in: view)
    NSLayoutConstraint.activate([
      table.topAnchor.constraint(equalTo: view.topAnchor),
      table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: view.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaForumDetailViewController, _: UITraitCollection) in
      controller.handleContentSizeChange()
    }
    observedSessionUid = TiebaSession.activeUid
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleSessionDidChange(_:)),
      name: TiebaSession.didChangeNotification,
      object: nil
    )
    reload()
  }

  @objc private func handleSessionDidChange(_ notification: Notification) {
    guard isViewLoaded else { return }
    let uid = TiebaSession.activeUid
    guard uid != observedSessionUid else { return }
    observedSessionUid = uid
    reloadSeq &+= 1
    reloadTask?.cancel()
    reloadTask = nil
    statisticsTask?.cancel()
    statisticsTask = nil
    levelTask?.cancel()
    levelTask = nil
    isLoading = false
    isUserRefresh = false
    refreshControl.endRefreshing()
    statisticsRequested = false
    levelRequested = false
    statistics = nil
    levelInfo = nil
    detail = nil
    sections = []
    table.reloadData()
    showLoading()
    reload()
  }

  private func applyTheme() {
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    table.backgroundColor = TiebaListAppearance.pageBackground
    refreshControl.tintColor = TiebaChromeTheme.current.tint
  }

  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    applyTheme()
    table.reloadData()
  }

  private func handleContentSizeChange() {
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    table.reloadData()
  }

  // MARK: - 数据

  /// 下拉刷新与首载共用一条路径，只有用户下拉才补刷新触觉（原页面只在 onRefresh 里发）。
  private var isUserRefresh = false

  @objc private func handleRefresh() {
    isUserRefresh = true
    // 趋势/等级是附加数据：下拉刷新时允许重取，失败仍静默。
    statisticsRequested = false
    levelRequested = false
    reload()
  }

  @objc private func reload() {
    guard !isLoading else {
      isUserRefresh = false
      refreshControl.endRefreshing()
      return
    }
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !forumId.isEmpty else {
      isUserRefresh = false
      if detail == nil { showUnavailable("缺少吧名或吧 ID，无法加载") }
      refreshControl.endRefreshing()
      return
    }
    isLoading = true
    if detail == nil { showLoading() }
    let knownId = forumId
    let name = self.name
    reloadSeq &+= 1
    let seq = reloadSeq
    reloadTask?.cancel()
    reloadTask = Task { @MainActor [weak self] in
      defer {
        if let self, seq == self.reloadSeq {
          self.isLoading = false
          self.isUserRefresh = false
          self.refreshControl.endRefreshing()
          self.reloadTask = nil
        }
      }
      do {
        let targetId = knownId.isEmpty
          ? try await TiebaForumBoardAPI.resolveForumId(forumName: name) : knownId
        guard !Task.isCancelled, let self else { return }
        guard !targetId.isEmpty else {
          if self.detail == nil { self.showError("无法获取吧信息，请稍后重试") }
          return
        }
        let result = try await TiebaForumAPI.detail(forumId: targetId)
        guard !Task.isCancelled else { return }
        // 幂等发布：下拉刷新拿到与当前完全一致的内容时不动表格（不重建 cell、不丢滚动
        // 位置）；只有内容真的变化才重建 sections 并一次性 reloadData，取代「每次刷新
        // 都整表重载」。
        let unchanged = self.detail.map { Self.sameForumDetail($0, result) } ?? false
        self.detail = result
        self.resolvedForumId = result.forumId.isEmpty ? targetId : result.forumId
        if !unchanged {
          self.sections = self.buildSections(result)
          self.table.reloadData()
        }
        self.stateView.isHidden = true
        self.table.isHidden = false
        self.loadExtras()
        if self.isUserRefresh { TiebaSceneHaptics.fire("toggle") }
      } catch {
        guard !Task.isCancelled, let self else { return }
        let message = TiebaErrorCopy.message(for: error)
        if TiebaErrorAvailability.isPermanent(error) {
          self.showUnavailable(message)
        } else if self.detail == nil {
          self.showError(message)
        } else {
          TiebaStatusPill.shared.show(message: message, style: .error)
        }
      }
    }
  }

  /// 两次拉取的详情内容是否一致（模型未标 Equatable 且不在本文件，就地逐字段比较）。
  private static func sameForumDetail(_ lhs: TiebaForumDetail, _ rhs: TiebaForumDetail) -> Bool {
    lhs.forumId == rhs.forumId
      && lhs.name == rhs.name
      && lhs.avatar == rhs.avatar
      && lhs.slogan == rhs.slogan
      && lhs.intro == rhs.intro
      && lhs.memberCount == rhs.memberCount
      && lhs.threadCount == rhs.threadCount
      && lhs.postCount == rhs.postCount
      && lhs.isLike == rhs.isLike
      && lhs.hotText == rhs.hotText
      && lhs.recomReason == rhs.recomReason
  }

  private func buildSections(_ detail: TiebaForumDetail) -> [Section] {
    var sections: [Section] = [
      Section(title: nil, rows: [.profile, .stats]),
      Section(title: "吧管理", rows: [
        // 行直接带类型化路由（原 "bawu"/"members"/"rules" 字符串拼 path 的替换）。
        .link(route: .forumBawu(name: name, forumId: resolvedForumId), title: "吧务团队", subtitle: "查看本吧管理团队", icon: "person.2.fill", tint: .systemBlue),
        .link(route: .forumMembers(name: name, forumId: resolvedForumId), title: "吧成员", subtitle: "查看本吧成员信息", icon: "person.3.fill", tint: .systemGreen),
        .link(route: .forumRules(name: name, forumId: resolvedForumId), title: "吧规", subtitle: "查看吧内规则与说明", icon: "doc.text.fill", tint: .systemOrange),
      ]),
    ]
    if let statistics {
      // 少于两个点画不出折线，整块静默隐藏。
      let activity = statistics.last(7, of: statistics.post)
      if activity.count >= 2 {
        sections.append(Section(title: "近 7 天趋势", rows: [.trend]))
      }
    }
    sections.append(Section(title: "吧等级", rows: [.levelEntry]))
    if !detail.intro.isEmpty {
      sections.append(Section(title: "简介", rows: [.text(detail.intro, icon: nil, color: nil)]))
    }
    var dataRows: [Row] = []
    if !detail.recomReason.isEmpty {
      dataRows.append(.text(detail.recomReason, icon: "sparkles", color: .systemOrange))
    }
    if !detail.hotText.isEmpty {
      dataRows.append(.text(detail.hotText, icon: "flame.fill", color: .systemRed))
    }
    if !dataRows.isEmpty {
      sections.append(Section(title: "吧数据中心", rows: dataRows))
    }
    sections.append(Section(title: "吧信息", rows: [
      .value("吧名称", name),
      .value("吧ID", detail.forumId.isEmpty ? resolvedForumId : detail.forumId),
      .browser,
    ]))
    return sections
  }

  // MARK: - 附加数据（趋势 / 吧等级，失败静默）

  /// 详情主体加载完再 best-effort 拉统计与等级：两者都缺也不影响页面主体。
  private func loadExtras() {
    guard let numericId = Int64(resolvedForumId), numericId > 0 else { return }
    if !statisticsRequested {
      statisticsRequested = true
      statisticsTask?.cancel()
      statisticsTask = Task { @MainActor [weak self] in
        // get_statistics 需要吧务权限：普通吧友会报错，静默隐藏趋势卡。
        let value = try? await TiebaForumStatAPI.statistics(forumId: numericId)
        guard !Task.isCancelled, let self, let value else { return }
        self.statistics = value
        self.statisticsTask = nil
        self.rebuildSectionsIfPossible()
      }
    }
    if !levelRequested {
      levelRequested = true
      levelTask?.cancel()
      levelTask = Task { @MainActor [weak self] in
        // get_forum_level 未登录/失败时静默：头衔表入口仍可用（不带高亮）。
        let value = try? await TiebaForumStatAPI.forumLevel(forumId: numericId)
        guard !Task.isCancelled, let self, let value else { return }
        self.levelInfo = value
        self.levelTask = nil
        self.rebuildSectionsIfPossible()
      }
    }
  }

  private func rebuildSectionsIfPossible() {
    guard let detail else { return }
    sections = buildSections(detail)
    table.reloadData()
  }

  private var levelEntrySubtitle: String {
    guard let levelInfo, levelInfo.levelId > 0 else {
      return "查看 1–18 级头衔与升级经验门槛"
    }
    let title = levelInfo.levelName.isEmpty ? "吧等级" : levelInfo.levelName
    return "当前 Lv.\(levelInfo.levelId) \(title) · 查看 1–18 级头衔"
  }

  private func presentLevelTable() {
    TiebaSceneHaptics.fire("press")
    let table = TiebaForumLevelTableViewController(
      currentLevel: levelInfo?.levelId ?? 0,
      currentTitle: levelInfo?.levelName ?? ""
    )
    let nav = UINavigationController(rootViewController: table)
    // 深浅跟随窗口级 override（手动主题已锁窗口；跟随系统时保留系统切换能力），
    // 不在 sheet 上另写一份会随主题切换过期的 override。
    nav.modalPresentationStyle = .pageSheet
    if let sheet = nav.sheetPresentationController {
      sheet.detents = [.medium(), .large()]
      sheet.prefersGrabberVisible = true
    }
    present(nav, animated: true)
  }

  // MARK: - 状态

  private func showLoading() {
    stateView.configuration = UIContentUnavailableConfiguration.loading()
    stateView.isHidden = false
    table.isHidden = true
  }

  private func showError(_ message: String) {
    stateView.showError(message) { [weak self] in
      self?.detail = nil
      self?.reload()
    }
    table.isHidden = true
  }

  /// 路由缺少吧名/吧 ID：重试不会改变结果，给不可重试的空态而非死循环重试。
  private func showUnavailable(_ message: String) {
    stateView.showEmpty(
      image: "exclamationmark.triangle",
      text: "无法打开",
      secondaryText: message
    )
    table.isHidden = true
  }

  // MARK: - 动作

  private func open(_ row: Row) {
    switch row {
    case .link(let route, _, _, _, _):
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(route)
    case .levelEntry:
      presentLevelTable()
    case .trend:
      break
    case .browser:
      TiebaSceneHaptics.fire("press")
      // 原 handleOpenInBrowser = openLink(buildForumUrl(name))：贴吧吧链接命中
      // tryTiebaInApp，站内 push 到 /forum/<name>（不是开浏览器），保持一致。
      // [采用] 单个参数值编码集，见 TiebaURLQueryValue。
      let kw = name.addingPercentEncoding(withAllowedCharacters: .tiebaURLQueryValueAllowed) ?? name
      TiebaLinkOpener.open("https://tieba.baidu.com/f?kw=\(kw)")
    default:
      break
    }
  }
}

// MARK: - 表格

extension TiebaForumDetailViewController: UITableViewDataSource, UITableViewDelegate {
  func numberOfSections(in tableView: UITableView) -> Int { sections.count }

  func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    sections[section].title
  }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    sections[section].rows.count
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let row = sections[indexPath.section].rows[indexPath.row]
    switch row {
    case .profile:
      let cell = tableView.dequeueReusableCell(
        withIdentifier: TiebaForumProfileCell.reuseID, for: indexPath
      ) as! TiebaForumProfileCell
      cell.configure(name: name, slogan: detail?.slogan ?? "", avatar: detail?.avatar ?? "", isLike: detail?.isLike ?? false)
      return cell
    case .stats:
      let cell = tableView.dequeueReusableCell(
        withIdentifier: TiebaForumStatsCell.reuseID, for: indexPath
      ) as! TiebaForumStatsCell
      var stats: [(String, String)] = [
        ("关注", TiebaForumFormat.count(detail?.memberCount ?? 0)),
        ("主题", TiebaForumFormat.count(detail?.threadCount ?? 0)),
      ]
      if let postCount = detail?.postCount { stats.append(("回贴", TiebaForumFormat.count(postCount))) }
      cell.configure(stats: stats)
      return cell
    case .trend:
      let cell = tableView.dequeueReusableCell(
        withIdentifier: TiebaForumTrendCell.reuseID, for: indexPath
      ) as! TiebaForumTrendCell
      cell.configure(statistics: statistics)
      return cell
    case .levelEntry:
      let cell = tableView.dequeueReusableCell(withIdentifier: "default", for: indexPath)
      var config = UIListContentConfiguration.subtitleCell()
      config.text = "吧等级头衔"
      config.secondaryText = levelEntrySubtitle
      config.image = UIImage(systemName: "list.number")
      config.imageProperties.tintColor = TiebaChromeTheme.current.tint
      cell.contentConfiguration = config
      cell.accessoryType = .disclosureIndicator
      cell.selectionStyle = .default
      return cell
    default:
      // 简介 / 吧数据中心 / 吧ID：原页面这些 Text 都是 selectable，走自绘行。
      switch row {
      case .text(let text, let icon, let color):
        let cell = tableView.dequeueReusableCell(
          withIdentifier: TiebaForumSelectableCell.reuseID, for: indexPath
        ) as! TiebaForumSelectableCell
        cell.configure(text: text, icon: icon, iconColor: color)
        return cell
      case .value(let label, let value):
        let cell = tableView.dequeueReusableCell(
          withIdentifier: TiebaForumSelectableCell.reuseID, for: indexPath
        ) as! TiebaForumSelectableCell
        cell.configure(title: label, value: value)
        return cell
      default:
        break
      }
      let cell = tableView.dequeueReusableCell(withIdentifier: "default", for: indexPath)
      var config: UIListContentConfiguration
      var tappable = false
      switch row {
      case .link(_, let title, let subtitle, let icon, let tint):
        config = .subtitleCell()
        config.text = title
        config.secondaryText = subtitle
        config.image = UIImage(systemName: icon)
        config.imageProperties.tintColor = tint
        tappable = true
      case .browser:
        config = .cell()
        config.text = "在浏览器中打开"
        config.image = UIImage(systemName: "safari")
        config.imageProperties.tintColor = TiebaChromeTheme.current.tint
        tappable = true
      default:
        config = .cell()
      }
      cell.contentConfiguration = config
      cell.accessoryType = tappable ? .disclosureIndicator : .none
      cell.selectionStyle = tappable ? .default : .none
      return cell
    }
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    open(sections[indexPath.section].rows[indexPath.row])
  }
}

// MARK: - 可选中文本行

/// 自绘行：承载 `TiebaSelectableLabel`。系统 `UIListContentConfiguration` 的文字
/// 不可选中，而原页面的简介 / 吧数据中心 / 吧ID 都是 `selectable`。
private final class TiebaForumSelectableCell: UITableViewCell {
  static let reuseID = "TiebaForumSelectableCell"

  private let iconView = UIImageView()
  private let titleLabel = UILabel()
  private let textView = TiebaSelectableLabel(
    font: TiebaSimpleText.uiFont(style: .body), color: .label
  )

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none

    iconView.contentMode = .scaleAspectFit
    iconView.setContentHuggingPriority(.required, for: .horizontal)
    iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

    titleLabel.font = TiebaSimpleText.uiFont(style: .body)
    titleLabel.textColor = TiebaAccessibleColors.metadata
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.setContentHuggingPriority(.required, for: .horizontal)
    titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    let row = UIStackView(arrangedSubviews: [iconView, titleLabel, textView])
    row.axis = .horizontal
    row.alignment = .top
    row.spacing = 8
    row.translatesAutoresizingMaskIntoConstraints = false
    iconView.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      row.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 11),
      row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -11),
      iconView.widthAnchor.constraint(equalToConstant: 15),
      iconView.heightAnchor.constraint(equalToConstant: 15),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// 正文行（原 `<Text selectable>`，可带前置图标）。
  func configure(text: String, icon: String?, iconColor: UIColor?) {
    iconView.isHidden = icon == nil
    iconView.image = icon.flatMap { UIImage(systemName: $0) }
    iconView.tintColor = iconColor
    titleLabel.isHidden = true
    textView.textAlignment = .natural
    textView.textColor = TiebaAccessibleColors.metadata
    textView.text = text
  }

  /// 值行（原 infoRow 左标签 + 右值；吧ID 原本就是 selectable）。
  func configure(title: String, value: String) {
    iconView.isHidden = true
    titleLabel.isHidden = false
    titleLabel.text = title
    textView.textAlignment = .right
    textView.textColor = .label
    textView.text = value
  }
}

// MARK: - 资料卡

private final class TiebaForumProfileCell: UITableViewCell {
  static let reuseID = "TiebaForumProfileCell"

  private let avatarView = TiebaForumAvatarView(size: 76)
  private let nameLabel = UILabel()
  private let sloganLabel = UILabel()
  private let chip = UIStackView()
  private let chipView = UIView()
  private let chipIcon = UIImageView(image: UIImage(systemName: "checkmark.seal.fill"))
  private let chipLabel = UILabel()

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none

    nameLabel.font = TiebaSimpleText.font(size: 24, weight: .bold)
    nameLabel.textColor = .label
    nameLabel.textAlignment = .center
    nameLabel.numberOfLines = 0
    nameLabel.lineBreakMode = .byWordWrapping
    nameLabel.adjustsFontForContentSizeCategory = true
    sloganLabel.font = TiebaSimpleText.uiFont(style: .footnote)
    sloganLabel.textColor = TiebaAccessibleColors.metadata
    sloganLabel.textAlignment = .center
    sloganLabel.numberOfLines = 0
    sloganLabel.lineBreakMode = .byWordWrapping
    sloganLabel.adjustsFontForContentSizeCategory = true

    chipIcon.contentMode = .scaleAspectFit
    chipLabel.font = TiebaSimpleText.uiFont(style: .caption1)
    chipLabel.adjustsFontForContentSizeCategory = true
    chipLabel.text = "已关注"
    chip.axis = .horizontal
    chip.alignment = .center
    chip.spacing = 4
    chip.addArrangedSubview(chipIcon)
    chip.addArrangedSubview(chipLabel)
    chipView.layer.cornerRadius = TiebaDesignSystem.Radius.media
    chipView.addSubview(chip)

    let stack = UIStackView(arrangedSubviews: [avatarView, nameLabel, sloganLabel, chipView])
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 8
    stack.setCustomSpacing(12, after: avatarView)
    stack.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(stack)
    avatarView.translatesAutoresizingMaskIntoConstraints = false
    avatarView.accessibilityElementsHidden = true
    chip.translatesAutoresizingMaskIntoConstraints = false
    chipIcon.isAccessibilityElement = false
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 18),
      stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -18),
      chip.leadingAnchor.constraint(equalTo: chipView.leadingAnchor, constant: 10),
      chip.trailingAnchor.constraint(equalTo: chipView.trailingAnchor, constant: -10),
      chip.topAnchor.constraint(equalTo: chipView.topAnchor, constant: 4),
      chip.bottomAnchor.constraint(equalTo: chipView.bottomAnchor, constant: -4),
      chipIcon.widthAnchor.constraint(equalToConstant: 12),
      chipIcon.heightAnchor.constraint(equalToConstant: 12),
    ])
    applyTint()
  }

  private func applyTint() {
    let tint = TiebaChromeTheme.current.tint
    chipLabel.textColor = tint
    chipIcon.tintColor = tint
    chipView.backgroundColor = tint.withAlphaComponent(0.1)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(name: String, slogan: String, avatar: String, isLike: Bool) {
    applyTint()
    nameLabel.text = "\(name)吧"
    sloganLabel.text = slogan
    sloganLabel.isHidden = slogan.isEmpty
    chipView.isHidden = !isLike
    // [N6] 同 Members：吧头像字段也是裸 id（对齐吧页 TiebaForumViewController 的现成口径）。
    avatarView.configure(url: TiebaSimpleRowParser.avatarURL(avatar)?.absoluteString ?? "", initial: name)
  }
}

// MARK: - 数据卡

private final class TiebaForumStatsCell: UITableViewCell {
  static let reuseID = "TiebaForumStatsCell"

  private let statsRow = TiebaStatColumnsRow(
    valueFont: TiebaSimpleText.font(size: 21, weight: .bold),
    labelFont: TiebaSimpleText.uiFont(style: .caption1),
    separator: .fixed(height: 30)
  )

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    statsRow.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(statsRow)
    NSLayoutConstraint.activate([
      statsRow.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      statsRow.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      statsRow.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
      statsRow.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -16),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(stats: [(String, String)]) {
    statsRow.setColumns(
      values: stats.map(\.1),
      labels: stats.map(\.0),
      valueColor: .label,
      labelColor: TiebaAccessibleColors.metadata
    )
  }
}

// MARK: - 近 7 天趋势卡（F-G）

/// 趋势卡配色：系统绿在白底上仅约 2.2:1，作 11pt 图例/折线时先按当前
/// 卡片底色调到 ≥4.5:1（暗色端系统绿本身已达标，保持原色）。
private enum TiebaForumTrendPalette {
  static func signColor(for traits: UITraitCollection) -> UIColor {
    let base = UIColor.systemGreen.resolvedColor(with: traits)
    let card = UIColor.secondarySystemGroupedBackground.resolvedColor(with: traits)
    return TiebaChromeTheme.accessibleForeground(from: base, on: card)
  }
}

/// 近 7 天活跃（发帖数）/ 签到率折线卡。数据来自吧务后台 get_statistics；
/// 取不到数据（普通吧友无权限 / 接口失败）时整块 section 不出现，此 cell 也就不会
/// 被创建 —— 渲染侧只负责画图，不做降级判断。
private final class TiebaForumTrendCell: UITableViewCell {
  static let reuseID = "TiebaForumTrendCell"

  private let titleLabel = UILabel()
  private let legendLabel = UILabel()
  private let chart = TiebaForumSparklineView(frame: .zero)

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none

    titleLabel.font = TiebaSimpleText.font(size: 17, weight: .semibold)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.text = "近 7 天活跃 / 签到"

    legendLabel.font = TiebaSimpleText.font(size: 11, weight: .regular)
    legendLabel.adjustsFontForContentSizeCategory = true
    legendLabel.numberOfLines = 0

    chart.translatesAutoresizingMaskIntoConstraints = false
    let stack = UIStackView(arrangedSubviews: [titleLabel, legendLabel, chart])
    stack.axis = .vertical
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
      stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14),
      chart.heightAnchor.constraint(equalToConstant: 72),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(statistics: TiebaForumStatAPI.ForumStatistics?) {
    guard let statistics else { return }
    let activity = statistics.last(7, of: statistics.post).map { CGFloat($0) }
    let signRate = statistics.last(7, of: statistics.signRatio).map { CGFloat($0) }
    chart.configure(activity: activity, signRate: signRate)

    let todayActivity = activity.last.map { Int($0) } ?? 0
    let todaySign = signRate.last ?? 0
    let legend = NSMutableAttributedString()
    legend.append(NSAttributedString(
      string: "● 活跃",
      attributes: [
        .font: TiebaSimpleText.font(size: 11, weight: .semibold),
        .foregroundColor: TiebaChromeTheme.current.tint,
      ]
    ))
    legend.append(NSAttributedString(
      string: "   今日 \(todayActivity) 篇",
      attributes: [
        .font: TiebaSimpleText.font(size: 11, weight: .regular),
        .foregroundColor: TiebaAccessibleColors.metadata,
      ]
    ))
    legend.append(NSAttributedString(
      string: "   ● 签到",
      attributes: [
        .font: TiebaSimpleText.font(size: 11, weight: .semibold),
        .foregroundColor: TiebaForumTrendPalette.signColor(for: traitCollection),
      ]
    ))
    legend.append(NSAttributedString(
      string: "   签到率 \(Int(todaySign))%",
      attributes: [
        .font: TiebaSimpleText.font(size: 11, weight: .regular),
        .foregroundColor: TiebaAccessibleColors.metadata,
      ]
    ))
    legendLabel.attributedText = legend
    accessibilityLabel = "近 7 天活跃与签到趋势，今日发帖 \(todayActivity) 篇，签到率 \(Int(todaySign))%"
    isAccessibilityElement = true
  }
}

/// 双折线小图：统一归一化后叠加绘制（避免两条量级不同的序列互相压扁）。
/// 圆角/色彩走 TiebaDesignSystem 与主题 tint，不自绘任何装饰性奇形。
private final class TiebaForumSparklineView: UIView {
  private let gridLayer = CAShapeLayer()
  private let activityLayer = CAShapeLayer()
  private let signLayer = CAShapeLayer()
  private let activityDot = CAShapeLayer()
  private let signDot = CAShapeLayer()
  private var activity: [CGFloat] = []
  private var signRate: [CGFloat] = []
  private var lastRebuiltSize: CGSize = .zero
  private let chartInsets = UIEdgeInsets(top: 6, left: 3, bottom: 6, right: 3)
  private var styleRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = false
    backgroundColor = .clear
    for layer in [gridLayer, activityLayer, signLayer, activityDot, signDot] {
      layer.fillColor = nil
      self.layer.addSublayer(layer)
    }
    gridLayer.lineWidth = 1 / max(traitCollection.displayScale, 1)
    gridLayer.lineDashPattern = [2, 3]
    for layer in [activityLayer, signLayer] {
      layer.lineWidth = 2
      layer.lineCap = .round
      layer.lineJoin = .round
    }
    styleRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (view: TiebaForumSparklineView, _: UITraitCollection) in
      view.rebuild()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(activity: [CGFloat], signRate: [CGFloat]) {
    self.activity = activity
    self.signRate = signRate
    lastRebuiltSize = .zero
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard bounds.size != lastRebuiltSize else { return }
    lastRebuiltSize = bounds.size
    gridLayer.lineWidth = 1 / max(traitCollection.displayScale, 1)
    rebuild()
  }

  private func rebuild() {
    let rect = bounds.inset(by: chartInsets)
    guard rect.width > 0, rect.height > 0 else { return }
    // 子 layer 的 path/strokeColor 默认带 0.25s 隐式动画：尺寸变化/主题切换时会
    // 出现整条折线变形淡入；重绘一律直接落终态。
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    let grid = UIBezierPath()
    for step in 0...2 {
      let y = rect.minY + rect.height * CGFloat(step) / 2
      grid.move(to: CGPoint(x: rect.minX, y: y))
      grid.addLine(to: CGPoint(x: rect.maxX, y: y))
    }
    let traits = traitCollection
    gridLayer.path = grid.cgPath
    // CGColor 是 trait 快照：显式按本视图 trait 解析，切深浅/增强对比度后不残留旧色。
    gridLayer.strokeColor = UIColor.separator.resolvedColor(with: traits).cgColor
    draw(series: activity, layer: activityLayer, dot: activityDot, rect: rect,
         color: TiebaChromeTheme.current.tint.resolvedColor(with: traits))
    draw(series: signRate, layer: signLayer, dot: signDot, rect: rect,
         color: TiebaForumTrendPalette.signColor(for: traits))
  }

  private func draw(
    series: [CGFloat],
    layer: CAShapeLayer,
    dot: CAShapeLayer,
    rect: CGRect,
    color: UIColor
  ) {
    guard series.count >= 2 else {
      layer.path = nil
      dot.path = nil
      return
    }
    let maxValue = max(series.max() ?? 1, 1)
    let stepX = rect.width / CGFloat(series.count - 1)
    let path = UIBezierPath()
    var lastPoint = CGPoint(x: rect.minX, y: rect.maxY)
    for (index, value) in series.enumerated() {
      let x = rect.minX + stepX * CGFloat(index)
      let normalized = max(min(value / maxValue, 1), 0)
      let y = rect.maxY - normalized * rect.height
      let point = CGPoint(x: x, y: y)
      lastPoint = point
      if index == 0 {
        path.move(to: point)
      } else {
        path.addLine(to: point)
      }
    }
    layer.path = path.cgPath
    layer.strokeColor = color.cgColor
    dot.path = UIBezierPath(
      ovalIn: CGRect(x: lastPoint.x - 2.5, y: lastPoint.y - 2.5, width: 5, height: 5)
    ).cgPath
    dot.fillColor = color.cgColor
  }
}

// MARK: - 1–18 级头衔表（F-G）

/// 吧等级头衔表：1–18 级 + 本地可算的累计经验门槛，当前等级高亮。
/// 头衔文案只有服务端下发当前级（每吧自定义），其余级回退 "Lv.N"。
private final class TiebaForumLevelTableViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
  private let table = UITableView(frame: .zero, style: .insetGrouped)
  private let rows: [TiebaForumStatAPI.ForumLevelRow]
  private var contentSizeRegistration: UITraitChangeRegistration?
  private var headerWidth: CGFloat = 0

  init(currentLevel: Int, currentTitle: String) {
    rows = TiebaForumLevelCatalog.rows(currentLevel: currentLevel, currentTitle: currentTitle)
    super.init(nibName: nil, bundle: nil)
    title = "吧等级头衔"
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      title: "关闭", style: .plain, target: self, action: #selector(closeTapped)
    )
    table.dataSource = self
    table.delegate = self
    table.backgroundColor = TiebaListAppearance.pageBackground
    table.register(UITableViewCell.self, forCellReuseIdentifier: "level")
    view.addSubview(table)
    TiebaForumReadableColumn.constrain(table, in: view)
    NSLayoutConstraint.activate([
      table.topAnchor.constraint(equalTo: view.topAnchor),
      table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    rebuildHeader()
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaForumLevelTableViewController, _: UITraitCollection) in
      TiebaTypography.invalidateForSystemContentSizeCategoryChange()
      controller.rebuildHeader()
      controller.table.reloadData()
    }
  }

  @objc private func closeTapped() {
    dismiss(animated: true)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let width = table.bounds.width
    if width > 1, abs(width - headerWidth) > 0.5 {
      rebuildHeader()
    }
  }

  /// 表格在 iPad/宽屏下收进 700pt 居中列；页头宽度必须随表格实际宽（旋转/分屏也会变），
  /// 否则页头文字按旧宽或固定 320 排版，超宽会横向溢出、过窄会留大片空白。
  private func rebuildHeader() {
    let tableWidth = table.bounds.width
    let width: CGFloat
    if tableWidth > 1 {
      width = tableWidth
    } else if view.bounds.width > 1 {
      width = min(view.bounds.width, TiebaLayout.maxContentWidth)
    } else {
      width = 320
    }
    headerWidth = width
    table.tableHeaderView = makeHeader(width: width)
  }

  private func makeHeader(width: CGFloat) -> UIView {
    let label = UILabel()
    label.font = TiebaSimpleText.font(size: 12, weight: .regular)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = TiebaAccessibleColors.metadata
    label.numberOfLines = 0
    label.text = "等级头衔由各吧自定义；升级经验门槛为累计值（Lv.2 需 5 经验，之后逐级递增）。当前等级已高亮。"
    let safeWidth = max(width, 1)
    let size = label.sizeThatFits(CGSize(width: max(safeWidth - 48, 1), height: .greatestFiniteMagnitude))
    label.frame = CGRect(x: 20, y: 8, width: max(safeWidth - 40, 1), height: size.height + 12)
    let container = UIView(frame: CGRect(x: 0, y: 0, width: safeWidth, height: size.height + 20))
    container.addSubview(label)
    return container
  }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    rows.count
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let row = rows[indexPath.row]
    let cell = tableView.dequeueReusableCell(withIdentifier: "level", for: indexPath)
    var configuration = UIListContentConfiguration.subtitleCell()
    configuration.text = "Lv.\(row.level)  \(row.title)"
    configuration.secondaryText = row.threshold > 0
      ? "升级所需累计经验 \(row.threshold)"
      : "初始等级"
    configuration.image = UIImage(systemName: row.isCurrent ? "star.circle.fill" : "circle")
    let tint = TiebaChromeTheme.current.tint
    configuration.imageProperties.tintColor = row.isCurrent ? tint : .secondaryLabel
    configuration.textProperties.color = row.isCurrent ? tint : .label
    if row.isCurrent {
      configuration.textProperties.font = TiebaSimpleText.font(size: 16, weight: .semibold)
    }
    cell.contentConfiguration = configuration
    cell.accessoryType = row.isCurrent ? .checkmark : .none
    cell.tintColor = tint
    cell.selectionStyle = .none
    cell.backgroundColor = row.isCurrent ? tint.withAlphaComponent(0.08) : .secondarySystemGroupedBackground
    return cell
  }
}
