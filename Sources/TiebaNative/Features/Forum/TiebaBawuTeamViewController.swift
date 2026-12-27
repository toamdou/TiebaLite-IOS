// 吧务团队：统一子页壳下的连续列表。
// - 数据仍走 TiebaForumAPI.bawuTeam（角色分组 + 成员 + 总人数），保留幂等发布、刷新、
//   错误/空/不可用态、会话切换重拉与主题/字号即时刷新。
// - 行语言：概览行（管理团队 + 真实总人数）→ 角色分组头 → 成员行
//   （48pt 头像 / 昵称 / 靛蓝角色章 / 等级元信息 / 可点整行“主页”）。
// - 全部整行无障碍命中 ≥44pt；动态字号下自动撑高不裁切。
import UIKit

final class TiebaBawuTeamViewController: TiebaForumSubpageViewController {
  private let table = UITableView(frame: .zero, style: .plain)
  private let refreshControl = UIRefreshControl()
  private let retryFooter = TiebaForumLoadFooter(frame: .zero)
  private let stateView = TiebaStateContentView()

  private enum Row {
    case summary(total: Int)
    case roleHeader(name: String, count: Int)
    case member(TiebaBawuTeam.Member, fallbackRoleName: String)
  }

  private var team: TiebaBawuTeam?
  private var rows: [Row] = []
  private var isLoading = false
  private var reloadSeq = 0
  private var isUserRefresh = false
  private var observedSessionUid = ""
  private var currentState: State = .loading
  private var contentSizeRegistration: UITraitChangeRegistration?
  private var reloadTask: Task<Void, Never>?

  isolated deinit {
    reloadTask?.cancel()
    NotificationCenter.default.removeObserver(self)
  }

  init(name: String, forumId: String) {
    super.init(name: name, forumId: forumId, subpageDescription: "吧务成员与职责分工")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    applyTheme()
    table.dataSource = self
    table.delegate = self
    table.backgroundColor = TiebaListAppearance.pageBackground
    table.separatorStyle = .none
    table.rowHeight = UITableView.automaticDimension
    table.estimatedRowHeight = 72
    table.sectionHeaderTopPadding = 0
    table.contentInsetAdjustmentBehavior = .never
    table.register(
      TiebaBawuSummaryCell.self, forCellReuseIdentifier: TiebaBawuSummaryCell.reuseID)
    table.register(
      TiebaBawuRoleHeaderCell.self, forCellReuseIdentifier: TiebaBawuRoleHeaderCell.reuseID)
    table.register(
      TiebaBawuMemberCell.self, forCellReuseIdentifier: TiebaBawuMemberCell.reuseID)
    refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    table.refreshControl = refreshControl
    retryFooter.onLoadMore = { [weak self] in self?.reload() }

    stateView.translatesAutoresizingMaskIntoConstraints = false
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.skeletonVariant = .row
    stateView.skeletonCount = 8
    stateView.skeletonInsets = UIEdgeInsets(
      top: TiebaDesignSystem.Space.ms, left: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.l, right: TiebaDesignSystem.Space.m)
    stateView.onButtonPress = { [weak self] id in
      guard id == "retry" else { return }
      self?.reload()
    }
    contentHost.addSubview(table)
    contentHost.addSubview(stateView)
    TiebaForumReadableColumn.constrain(table, in: contentHost)
    TiebaForumReadableColumn.constrain(stateView, in: contentHost)
    NSLayoutConstraint.activate([
      table.topAnchor.constraint(equalTo: contentHost.topAnchor),
      table.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
      stateView.topAnchor.constraint(equalTo: contentHost.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
    ])
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaBawuTeamViewController, _: UITraitCollection) in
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

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed else {
      return
    }
    reloadTask?.cancel()
    reloadTask = nil
    isLoading = false
    refreshControl.endRefreshing()
  }

  @objc private func handleSessionDidChange(_ notification: Notification) {
    guard isViewLoaded else { return }
    let uid = TiebaSession.activeUid
    guard uid != observedSessionUid else { return }
    observedSessionUid = uid
    reloadSeq &+= 1
    reloadTask?.cancel()
    reloadTask = nil
    isLoading = false
    isUserRefresh = false
    refreshControl.endRefreshing()
    team = nil
    table.tableFooterView = nil
    rows = []
    table.reloadData()
    showState(.loading)
    reload()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyInsets()
    if table.tableFooterView === retryFooter { updateRetryFooter() }
  }

  // 吧务接口一次返回整份名单，仅在刷新失败时复用排行的重试行。
  private func updateRetryFooter() {
    retryFooter.configure(hasMore: true, loading: isLoading, failed: true)
    let width = max(table.bounds.width, 1)
    let fit = retryFooter.systemLayoutSizeFitting(
      CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
    let size = CGSize(width: width, height: max(60, ceil(fit.height)))
    guard table.tableFooterView !== retryFooter || retryFooter.frame.size != size else { return }
    retryFooter.frame.size = size
    table.tableFooterView = retryFooter
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyInsets()
  }

  private func applyInsets() {
    let bottom = TiebaLayout.bottomContentInset(safeAreaBottom: view.safeAreaInsets.bottom)
    if abs(table.contentInset.bottom - bottom) > 0.5 {
      table.contentInset.bottom = bottom
    }
    let indicator = UIEdgeInsets(top: 0, left: 0, bottom: bottom, right: 0)
    if table.verticalScrollIndicatorInsets != indicator {
      table.verticalScrollIndicatorInsets = indicator
    }
  }

  private func applyTheme() {
    applyShellTheme()
    table.backgroundColor = TiebaListAppearance.pageBackground
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    stateView.isDark = TiebaChromeTheme.current.dark
  }

  override func refreshMediaVisibility() {
    table.reloadData()
  }

  override func screenThemeDidChange() {
    guard isViewLoaded else { return }
    applyTheme()
    if case .content = currentState {
      refreshVisibleAppearances()
    }
  }

  private func refreshVisibleAppearances() {
    for cell in table.visibleCells {
      switch cell {
      case let cell as TiebaBawuSummaryCell: cell.refreshAppearance()
      case let cell as TiebaBawuRoleHeaderCell: cell.refreshAppearance()
      case let cell as TiebaBawuMemberCell: cell.refreshAppearance()
      default: break
      }
    }
  }

  private func handleContentSizeChange() {
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    // 字号变化只重配可见行并让自动行高重算；离屏行滚入时按新字号现配，不整表重建。
    let visible = table.indexPathsForVisibleRows ?? []
    if !visible.isEmpty {
      table.reloadRows(at: visible, with: .none)
    }
    table.beginUpdates()
    table.endUpdates()
    refreshVisibleAppearances()
  }

  // MARK: - 数据

  @objc private func handleRefresh() {
    isUserRefresh = true
    reload()
  }

  @objc private func reload() {
    guard !isLoading else {
      isUserRefresh = false
      refreshControl.endRefreshing()
      return
    }
    guard !forumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !forumId.isEmpty else {
      isUserRefresh = false
      if team == nil { showState(.unavailable("缺少吧名或吧 ID，无法加载")) }
      refreshControl.endRefreshing()
      return
    }
    isLoading = true
    if table.tableFooterView === retryFooter { updateRetryFooter() }
    if team == nil { showState(.loading) }
    let knownId = forumId
    let name = forumName
    reloadSeq &+= 1
    let seq = reloadSeq
    reloadTask?.cancel()
    reloadTask = Task { @MainActor [weak self] in
      defer {
        if let self, seq == self.reloadSeq {
          self.isLoading = false
          if self.table.tableFooterView === self.retryFooter { self.updateRetryFooter() }
          self.isUserRefresh = false
          self.refreshControl.endRefreshing()
          self.reloadTask = nil
        }
      }
      do {
        let targetId = knownId.isEmpty
          ? try await TiebaForumBoardAPI.resolveForumId(forumName: name) : knownId
        guard let self, !Task.isCancelled, seq == self.reloadSeq else { return }
        guard !targetId.isEmpty else {
          if self.team == nil { self.showState(.error("无法获取吧信息，请稍后重试")) }
          return
        }
        let result = try await TiebaForumAPI.bawuTeam(forumId: targetId)
        guard !Task.isCancelled, seq == self.reloadSeq else { return }
        self.team = result
        self.table.tableFooterView = nil
        guard !result.roles.isEmpty else {
          self.rows = []
          self.table.reloadData()
          self.showState(.empty)
          return
        }
        self.rows = self.makeRows(result)
        self.table.reloadData()
        self.showState(.content)
        if self.isUserRefresh { TiebaSceneHaptics.fire("toggle") }
      } catch {
        guard let self, !Task.isCancelled, seq == self.reloadSeq else { return }
        if self.team == nil {
          self.showState(.error(TiebaErrorCopy.message(for: error)))
        } else {
          if !self.rows.isEmpty { self.updateRetryFooter() }
          TiebaStatusPill.shared.show(message: TiebaErrorCopy.message(for: error), style: .error)
        }
      }
    }
  }

  private func makeRows(_ team: TiebaBawuTeam) -> [Row] {
    let total = team.totalNum > 0 ? team.totalNum : team.memberCount
    var built: [Row] = [.summary(total: total)]
    for role in team.roles {
      let roleName = role.name.trimmingCharacters(in: .whitespacesAndNewlines)
      let displayRole = roleName.isEmpty ? "吧务" : roleName
      built.append(.roleHeader(name: displayRole, count: role.members.count))
      for member in role.members {
        built.append(.member(member, fallbackRoleName: displayRole))
      }
    }
    return built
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
    currentState = state
    stateView.isDark = TiebaChromeTheme.current.dark
    switch state {
    case .content:
      stateView.isHidden = true
      table.isHidden = false
    case .loading:
      stateView.state = .loading
      stateView.isHidden = false
      table.isHidden = true
    case .empty:
      stateView.state = .empty(
        image: "person.2",
        text: "暂无吧务信息",
        secondary: "这个吧还没有公开管理团队"
      )
      stateView.isHidden = false
      table.isHidden = true
    case .error(let message):
      stateView.state = .error(message: message)
      stateView.isHidden = false
      table.isHidden = true
    case .unavailable(let message):
      stateView.state = .custom(
        image: "exclamationmark.triangle",
        text: "无法打开",
        secondary: message,
        buttons: []
      )
      stateView.isHidden = false
      table.isHidden = true
    }
  }
}

// MARK: - 表格

extension TiebaBawuTeamViewController: UITableViewDataSource, UITableViewDelegate {
  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    rows.count
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    guard rows.indices.contains(indexPath.row) else {
      return UITableViewCell()
    }
    switch rows[indexPath.row] {
    case .summary(let total):
      let cell = tableView.dequeueReusableCell(
        withIdentifier: TiebaBawuSummaryCell.reuseID, for: indexPath
      ) as! TiebaBawuSummaryCell
      cell.configure(forumName: forumName, total: total)
      return cell
    case .roleHeader(let name, let count):
      let cell = tableView.dequeueReusableCell(
        withIdentifier: TiebaBawuRoleHeaderCell.reuseID, for: indexPath
      ) as! TiebaBawuRoleHeaderCell
      cell.configure(name: name, count: count)
      return cell
    case .member(let member, let fallbackRoleName):
      let cell = tableView.dequeueReusableCell(
        withIdentifier: TiebaBawuMemberCell.reuseID, for: indexPath
      ) as! TiebaBawuMemberCell
      cell.configure(
        member: member,
        fallbackRoleName: fallbackRoleName,
        onTap: {
          guard !member.userId.isEmpty else { return }
          TiebaSceneHaptics.fire("press")
          TiebaNavigator.shared.navigate(.user(uid: member.userId))
        }
      )
      return cell
    }
  }
}

// MARK: - 概览行

private final class TiebaBawuSummaryCell: UITableViewCell {
  static let reuseID = "TiebaBawuSummaryCell"

  private let iconBox = UIView()
  private let iconView = UIImageView()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let separator = TiebaForumHairlineView(tone: .separator)
  private let rowStack = UIStackView()
  private var configuredTitle = ""

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    iconBox.translatesAutoresizingMaskIntoConstraints = false
    iconBox.layer.cornerRadius = TiebaDesignSystem.Radius.media
    iconBox.layer.cornerCurve = .continuous
    iconView.image = UIImage(systemName: "shield.lefthalf.filled")
    iconView.contentMode = .scaleAspectFit
    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconBox.addSubview(iconView)
    iconBox.accessibilityElementsHidden = true
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = TiebaAccessibleColors.metadata
    subtitleLabel.numberOfLines = 0
    subtitleLabel.lineBreakMode = .byWordWrapping
    let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xxs
    rowStack.axis = .horizontal
    rowStack.alignment = .center
    rowStack.spacing = TiebaDesignSystem.Space.ms
    rowStack.addArrangedSubview(iconBox)
    rowStack.addArrangedSubview(textStack)
    rowStack.accessibilityElementsHidden = true
    rowStack.translatesAutoresizingMaskIntoConstraints = false
    separator.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(rowStack)
    contentView.addSubview(separator)
    NSLayoutConstraint.activate([
      iconBox.widthAnchor.constraint(equalToConstant: 36),
      iconBox.heightAnchor.constraint(equalToConstant: 36),
      iconView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
      iconView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
      iconView.widthAnchor.constraint(equalToConstant: 18),
      iconView.heightAnchor.constraint(equalToConstant: 18),
      rowStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      rowStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      rowStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.m),
      rowStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      separator.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      separator.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      separator.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
    ])
    isAccessibilityElement = true
    refreshAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func refreshAppearance() {
    TiebaDesignSystem.Surface.applyInset(to: iconBox)
    iconBox.backgroundColor = UIColor.systemIndigo.withAlphaComponent(0.12)
    iconView.tintColor = .systemIndigo
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold)
    subtitleLabel.font = TiebaForumSubpageTone.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.footnote, weight: .regular))
    titleLabel.textColor = .label
    subtitleLabel.textColor = TiebaAccessibleColors.metadata
    separator.applyTheme()
  }

  func configure(forumName: String, total: Int) {
    let forumLabel = forumName.isEmpty ? "本吧" : "\(forumName)吧"
    configuredTitle = "\(forumLabel)管理团队"
    titleLabel.text = configuredTitle
    subtitleLabel.text = "共 \(total) 名吧务成员"
    accessibilityLabel = "\(configuredTitle)，共 \(total) 名吧务成员"
    accessibilityTraits = .staticText
    refreshAppearance()
  }
}

// MARK: - 角色分组头

private final class TiebaBawuRoleHeaderCell: UITableViewCell {
  static let reuseID = "TiebaBawuRoleHeaderCell"

  private let nameLabel = UILabel()
  private let countLabel = UILabel()
  private let rowStack = UIStackView()

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = TiebaAccessibleColors.metadata
    nameLabel.numberOfLines = 0
    nameLabel.lineBreakMode = .byWordWrapping
    countLabel.adjustsFontForContentSizeCategory = true
    countLabel.textColor = TiebaAccessibleColors.metadata
    countLabel.numberOfLines = 0
    countLabel.textAlignment = .natural
    countLabel.setContentHuggingPriority(.required, for: .horizontal)
    countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    rowStack.axis = .horizontal
    rowStack.alignment = .firstBaseline
    rowStack.spacing = TiebaDesignSystem.Space.s
    rowStack.addArrangedSubview(nameLabel)
    rowStack.addArrangedSubview(countLabel)
    rowStack.accessibilityElementsHidden = true
    rowStack.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(rowStack)
    NSLayoutConstraint.activate([
      rowStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      rowStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      rowStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.m),
      rowStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
    isAccessibilityElement = true
    accessibilityTraits = .header
    refreshAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func refreshAppearance() {
    nameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .semibold)
    let stacked = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    rowStack.axis = stacked ? .vertical : .horizontal
    rowStack.alignment = stacked ? .leading : .firstBaseline
    countLabel.font = TiebaForumSubpageTone.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.meta, weight: .regular))
    nameLabel.textColor = TiebaAccessibleColors.metadata
    countLabel.textColor = TiebaAccessibleColors.metadata
  }

  func configure(name: String, count: Int) {
    nameLabel.text = name
    let hasCount = count > 0
    countLabel.text = hasCount ? "\(count)人" : ""
    countLabel.isHidden = !hasCount
    accessibilityLabel = hasCount ? "\(name)，\(count)人" : name
    refreshAppearance()
  }
}

// MARK: - 成员行

private final class TiebaBawuMemberCell: UITableViewCell {
  static let reuseID = "TiebaBawuMemberCell"

  private let avatar = TiebaForumAvatarView(size: 48)
  private let nameLabel = UILabel()
  private let roleTag = TiebaForumTagView()
  private let metaLabel = UILabel()
  private let metaSpacer = UIView()
  private let metaRow = UIStackView()
  private let trailingLabel = UILabel()
  private let chevronView = UIImageView()
  private let trailingStack = UIStackView()
  private let textStack = UIStackView()
  private let rowStack = UIStackView()
  private let separator = TiebaForumHairlineView(tone: .separator)
  private let hitButton = TiebaForumHitTargetButton(type: .custom)
  private var memberTap: (() -> Void)?

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    avatar.accessibilityElementsHidden = true
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.numberOfLines = 0
    nameLabel.lineBreakMode = .byWordWrapping
    roleTag.kind = .role
    roleTag.setContentHuggingPriority(.required, for: .horizontal)
    metaLabel.adjustsFontForContentSizeCategory = true
    metaLabel.textColor = TiebaAccessibleColors.metadata
    metaLabel.numberOfLines = 0
    metaLabel.lineBreakMode = .byWordWrapping
    metaSpacer.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
    metaSpacer.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
    metaRow.axis = .horizontal
    metaRow.alignment = .center
    metaRow.spacing = TiebaDesignSystem.Space.s
    metaRow.addArrangedSubview(roleTag)
    metaRow.addArrangedSubview(metaLabel)
    metaRow.addArrangedSubview(metaSpacer)
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xs
    textStack.addArrangedSubview(nameLabel)
    textStack.addArrangedSubview(metaRow)
    textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    trailingLabel.text = "主页"
    trailingLabel.adjustsFontForContentSizeCategory = true
    trailingLabel.textColor = TiebaAccessibleColors.metadata
    trailingLabel.setContentHuggingPriority(.required, for: .horizontal)
    trailingLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    chevronView.image = UIImage(
      systemName: "chevron.forward",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
    chevronView.contentMode = .scaleAspectFit
    chevronView.tintColor = TiebaAccessibleColors.metadata
    chevronView.setContentHuggingPriority(.required, for: .horizontal)
    chevronView.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    trailingStack.axis = .horizontal
    trailingStack.alignment = .center
    trailingStack.spacing = TiebaDesignSystem.Space.xxs
    trailingStack.addArrangedSubview(trailingLabel)
    trailingStack.addArrangedSubview(chevronView)
    trailingStack.setContentHuggingPriority(.required, for: .horizontal)
    trailingStack.setContentCompressionResistancePriority(.required, for: .horizontal)
    rowStack.axis = .horizontal
    rowStack.alignment = .center
    rowStack.spacing = TiebaDesignSystem.Space.ms
    rowStack.addArrangedSubview(avatar)
    rowStack.addArrangedSubview(textStack)
    rowStack.addArrangedSubview(trailingStack)
    rowStack.accessibilityElementsHidden = true
    rowStack.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(rowStack)
    separator.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(separator)
    hitButton.backgroundColor = .clear
    hitButton.translatesAutoresizingMaskIntoConstraints = false
    hitButton.addAction(UIAction { [weak self] _ in
      self?.memberTap?()
    }, for: .touchUpInside)
    contentView.addSubview(hitButton)
    NSLayoutConstraint.activate([
      chevronView.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaDesignSystem.Space.ms),
      chevronView.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Space.ms),
      rowStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      rowStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      rowStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.ms),
      rowStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 72),
      separator.leadingAnchor.constraint(equalTo: rowStack.leadingAnchor, constant: 60),
      separator.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      separator.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      hitButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      hitButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      hitButton.topAnchor.constraint(equalTo: contentView.topAnchor),
      hitButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
    ])
    refreshAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func refreshAppearance() {
    nameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold)
    roleTag.setFont(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.caption, weight: .medium))
    let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      || nameLabel.font.pointSize > 21 || (roleTag.text?.count ?? 0) > 4
    metaRow.axis = large ? .vertical : .horizontal
    metaRow.alignment = large ? .leading : .center
    metaSpacer.isHidden = large
    trailingLabel.isHidden = trailingStack.isHidden || large || (metaLabel.text?.count ?? 0) > 8
    roleTag.applyTheme()
    metaLabel.font = TiebaForumSubpageTone.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.footnote, weight: .regular))
    trailingLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .medium)
    nameLabel.textColor = .label
    metaLabel.textColor = TiebaAccessibleColors.metadata
    trailingLabel.textColor = TiebaAccessibleColors.metadata
    chevronView.tintColor = TiebaAccessibleColors.metadata
    separator.applyTheme()
  }

  func configure(
    member: TiebaBawuTeam.Member,
    fallbackRoleName: String,
    onTap: @escaping () -> Void
  ) {
    let displayName = member.displayName
    let roleText = member.roleName.trimmingCharacters(in: .whitespacesAndNewlines)
    let fallback = fallbackRoleName.trimmingCharacters(in: .whitespacesAndNewlines)
    let tagText = roleText.isEmpty ? fallback : roleText
    let hasTag = !tagText.isEmpty
    roleTag.text = hasTag ? tagText : nil
    roleTag.isHidden = !hasTag

    var metaParts: [String] = []
    if member.userLevel > 0 { metaParts.append("Lv.\(member.userLevel)") }
    let levelName = member.levelName.trimmingCharacters(in: .whitespacesAndNewlines)
    if !levelName.isEmpty, levelName != "Lv.\(member.userLevel)" {
      metaParts.append(levelName)
    }
    let metaText = metaParts.joined(separator: " · ")
    metaLabel.text = metaText
    metaLabel.isHidden = metaText.isEmpty
    metaRow.isHidden = !hasTag && metaText.isEmpty

    let normalizedAvatar = TiebaSimpleRowParser.avatarURL(member.portrait)?.absoluteString ?? ""
    avatar.configure(url: TiebaForumHeaderMetrics.allowsAvatar ? normalizedAvatar : "", initial: displayName)
    nameLabel.text = displayName

    let canTap = !member.userId.isEmpty
    trailingStack.isHidden = !canTap
    hitButton.isHidden = !canTap
    hitButton.isUserInteractionEnabled = canTap
    var spoken = [displayName]
    if hasTag { spoken.append(tagText) }
    if !metaText.isEmpty { spoken.append(metaText) }
    let spokenText = spoken.joined(separator: "，")
    if canTap {
      memberTap = onTap
      isAccessibilityElement = false
      hitButton.isAccessibilityElement = true
      hitButton.accessibilityLabel = spokenText
      hitButton.accessibilityHint = "打开个人主页"
      hitButton.accessibilityTraits = .button
    } else {
      memberTap = nil
      hitButton.isAccessibilityElement = false
      isAccessibilityElement = true
      accessibilityLabel = spokenText
      accessibilityTraits = .staticText
    }
    refreshAppearance()
  }
}
