// 「我的」tab 根屏（旗舰级 iOS 26 原生贴吧个人中心）：
// - 顶部原生 Large Title + 导航栏快捷按钮（账号管理 / 设置，实例缓存零闪烁）。
// - 顶部个人英雄卡（tableHeaderView）：
//     · 头像驱动的极柔环境模糊光晕（低像素下采样 + systemChromeMaterial + 垂直渐变遮罩，
//       随用户头像色温自适应融入卡片底色，无硬边、无廉价霓虹渐变）；
//     · 72pt 头像 + 同心细环 + 昵称/简介 + 右侧「主页 >」胶囊提示；
//     · 三列可独立点击的社交统计（关注 / 粉丝 / 帖子），集成 TiebaCountRollLabel 120Hz
//       数字滚轮与 TiebaLiquidAnimation 弹簧按压，点击直达关注/粉丝列表或我的帖子。
// - 贴吧高频快捷 Bento 舱（4 列等宽卡片，与 .insetGrouped 共享 16pt 栅格）：
//     · 一键签到（实时读取本地关注吧快照展示今日签到进度，如「12/18」或「已全签」）；
//     · 我的收藏 / 浏览历史 / 关注的吧（带吧数微标），每格独立 120Hz 弹簧按压反馈。
// - 下方 .insetGrouped 分组表单复用 TiebaFormRowCell，收拢社交资料与个性化设置。
import Nuke
import NukeExtensions
import UIKit

final class TiebaMyViewController: UIViewController, TiebaTabReselectable, TiebaNativeScreen {
  private enum Section: Int, CaseIterable {
    case social
    case system
  }

  private struct Row {
    let id: String
    let title: String
    let icon: String
    let tintHex: String
  }

  private let tableView = UITableView(frame: .zero, style: .insetGrouped)
  private let headerView = TiebaMyHeaderView()

  var screenPrefersLargeTitle: Bool { true }

  /// 缓存导航栏按钮实例：避免 syncNativeScreenChrome 重复重建导致图标闪烁。
  private lazy var settingsBarItem: UIBarButtonItem = {
    let item = UIBarButtonItem(
      image: UIImage(systemName: "gearshape"),
      style: .plain,
      target: nil,
      action: nil
    )
    item.accessibilityLabel = "设置"
    item.primaryAction = UIAction { _ in
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.settings)
    }
    return item
  }()

  private lazy var accountBarItem: UIBarButtonItem = {
    let item = UIBarButtonItem(
      image: UIImage(systemName: "person.2"),
      style: .plain,
      target: nil,
      action: nil
    )
    item.accessibilityLabel = "账号管理"
    item.primaryAction = UIAction { _ in
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.account)
    }
    return item
  }()

  var screenRightBarItems: [UIBarButtonItem]? {
    TiebaUserAPI.isLoggedIn ? [settingsBarItem, accountBarItem] : [settingsBarItem]
  }

  private var socialRows: [Row] = []
  private var systemRows: [Row] = []

  private var account: TiebaAccountProfile?
  private var profile: TiebaUserProfile?
  private var profileUid = ""
  private var isLoadingProfile = false
  private var hasPlayedInitialEntrance = false
  private var measuredHeaderWidth: CGFloat = 0

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemGroupedBackground
    view.tintColor = TiebaChromeTheme.current.tint
    setupTableView()
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (self: Self, _: UITraitCollection) in
      self.applyDynamicType()
    }
    reload(force: true)
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    TiebaUserAPI.refreshLoginSnapshot()
    reload(force: false)
    (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if !hasPlayedInitialEntrance {
      hasPlayedInitialEntrance = true
      headerView.playEntranceIfNeeded()
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    layoutTableHeaderIfNeeded()
  }

  func tabReselected() {
    reload(force: true)
  }

  func screenThemeDidChange() {
    view.tintColor = TiebaChromeTheme.current.tint
    applyAccount(animateStats: false)
  }

  // MARK: - 列表

  private func setupTableView() {
    tableView.translatesAutoresizingMaskIntoConstraints = false
    tableView.backgroundColor = .systemGroupedBackground
    tableView.dataSource = self
    tableView.delegate = self
    tableView.rowHeight = UITableView.automaticDimension
    tableView.estimatedRowHeight = 46
    tableView.sectionHeaderHeight = UITableView.automaticDimension
    tableView.estimatedSectionHeaderHeight = 28
    tableView.register(TiebaFormRowCell.self, forCellReuseIdentifier: TiebaFormRowCell.reuseID)

    headerView.onProfileTap = { [weak self] in self?.handleCardTap() }
    headerView.onStatTap = { [weak self] index in self?.handleStatTap(index) }
    headerView.onQuickActionTap = { [weak self] id in self?.handleQuickAction(id) }

    view.addSubview(tableView)
    NSLayoutConstraint.activate([
      tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      tableView.topAnchor.constraint(equalTo: view.topAnchor),
      tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    layoutTableHeaderIfNeeded()
  }

  private func layoutTableHeaderIfNeeded() {
    let width = view.bounds.width
    guard width > 0 else { return }
    let height = headerView.fittingHeight(forWidth: width)
    let current = headerView.frame
    guard tableView.tableHeaderView !== headerView
      || measuredHeaderWidth != width
      || abs(current.height - height) > 0.5
    else { return }
    measuredHeaderWidth = width
    headerView.frame = CGRect(x: 0, y: 0, width: width, height: height)
    tableView.tableHeaderView = headerView
  }

  // MARK: - 数据

  private func reload(force: Bool) {
    let loggedIn = TiebaUserAPI.isLoggedIn
    account = loggedIn ? currentAccount() : nil
    if profileUid != (account?.uid ?? "") {
      profile = nil
      profileUid = ""
    }
    applyAccount(animateStats: false)
    let uid = (account?.uid).flatMap { $0.isEmpty ? nil : $0 } ?? TiebaUserAPI.uid
    guard loggedIn, !uid.isEmpty else {
      profile = nil
      profileUid = ""
      return
    }
    if !force, profile != nil, profileUid == uid { return }
    guard !isLoadingProfile else { return }
    isLoadingProfile = true
    Task { @MainActor in
      defer { isLoadingProfile = false }
      guard let result = try? await TiebaUserAPI.profile(uid: uid) else { return }
      guard TiebaUserAPI.uid == uid else { return }
      profile = result
      profileUid = uid
      applyAccount(animateStats: true)
    }
  }

  private func currentAccount() -> TiebaAccountProfile? {
    let uid = TiebaUserAPI.uid
    var merged = TiebaAccountProfile()
    if let cached = TiebaUserAPI.cachedAccount(), uid.isEmpty || cached.uid == uid {
      merged = cached
    }
    let meta = uid.isEmpty ? TiebaSession.currentAccount() : TiebaSession.account(uid: uid)
    guard !merged.uid.isEmpty || meta != nil || !uid.isEmpty else { return nil }
    if merged.uid.isEmpty { merged.uid = meta?.uid ?? uid }
    if merged.name.isEmpty { merged.name = meta?.name ?? "" }
    if merged.nameShow.isEmpty { merged.nameShow = meta?.nameShow ?? "" }
    if merged.portrait.isEmpty { merged.portrait = meta?.portrait ?? "" }
    if merged.intro.isEmpty { merged.intro = meta?.intro ?? "" }
    if merged.fansNum == 0 { merged.fansNum = meta?.fansNum ?? 0 }
    if merged.concernNum == 0 { merged.concernNum = meta?.concernNum ?? 0 }
    if merged.postNum == 0 { merged.postNum = meta?.postNum ?? 0 }
    return merged
  }

  private static func firstNonEmpty(_ values: String?...) -> String? {
    for value in values {
      if let value, !value.isEmpty { return value }
    }
    return nil
  }

  private func applyDynamicType() {
    headerView.applyDynamicType()
    tableView.reloadData()
    layoutTableHeaderIfNeeded()
  }

  private func applyAccount(animateStats: Bool) {
    let loggedIn = TiebaUserAPI.isLoggedIn
    let uid = account?.uid ?? TiebaUserAPI.uid
    socialRows = buildSocialRows(loggedIn: loggedIn, uid: uid)
    systemRows = buildSystemRows(loggedIn: loggedIn)

    let nameSource = Self.firstNonEmpty(profile?.nameShow, account?.nameShow, account?.name) ?? "吧"
    let quickActions = buildQuickActions(loggedIn: loggedIn)

    headerView.configure(
      loggedIn: loggedIn,
      name: loggedIn ? (Self.firstNonEmpty(profile?.nameShow, account?.nameShow, account?.name) ?? "贴吧用户") : "登录百度账号",
      intro: loggedIn ? introText() : "同步关注的贴吧、一键签到与收藏夹",
      avatarURL: loggedIn ? avatarURL() : "",
      initial: String(nameSource.prefix(1)),
      stats: loggedIn ? statValues() : [],
      quickActions: quickActions,
      tint: TiebaChromeTheme.current.tint,
      animateStats: animateStats
    )
    tableView.reloadData()
    layoutTableHeaderIfNeeded()
  }

  private func introText() -> String {
    let intro = Self.firstNonEmpty(profile?.intro, account?.intro) ?? ""
    return intro.isEmpty ? "这个人很懒，还没有填写简介" : intro
  }

  private func avatarURL() -> String {
    let portrait = Self.firstNonEmpty(profile?.portrait, account?.portrait) ?? ""
    return TiebaSimpleRowParser.avatarURL(portrait)?.absoluteString ?? ""
  }

  private func statValues() -> [String] {
    [
      profile?.concernNum ?? account?.concernNum ?? 0,
      profile?.fansNum ?? account?.fansNum ?? 0,
      profile?.postNum ?? account?.postNum ?? 0,
    ].map { TiebaForumFormat.count(max($0, 0)) }
  }

  private func buildQuickActions(loggedIn: Bool) -> [TiebaMyQuickAction] {
    let themeTintHex = TiebaSettingsForm.tintHex(dark: TiebaChromeTheme.current.dark)
    func resolveColor(_ defaultHex: String) -> UIColor {
      TiebaFormColor.resolve(themeTintHex ?? defaultHex) ?? .systemBlue
    }

    let signSubtitle: String
    let forumSubtitle: String
    if loggedIn, let forums = TiebaFollowedForums.currentSnapshot(), !forums.isEmpty {
      let signed = forums.filter(\.isSign).count
      signSubtitle = signed >= forums.count ? "今日已全签" : "\(signed)/\(forums.count)"
      forumSubtitle = "\(forums.count) 个吧"
    } else {
      signSubtitle = loggedIn ? "每日签到" : "登录后签到"
      forumSubtitle = loggedIn ? "已关注" : "去逛贴吧"
    }

    return [
      TiebaMyQuickAction(
        id: "oksign",
        title: "一键签到",
        subtitle: signSubtitle,
        icon: "checkmark.seal.fill",
        tint: resolveColor("#34C759")
      ),
      TiebaMyQuickAction(
        id: "threadstore",
        title: "我的收藏",
        subtitle: "帖子书签",
        icon: "bookmark.fill",
        tint: resolveColor("#FF3B30")
      ),
      TiebaMyQuickAction(
        id: "history",
        title: "浏览历史",
        subtitle: "最近看过",
        icon: "clock.fill",
        tint: resolveColor("#FF9500")
      ),
      TiebaMyQuickAction(
        id: "forums",
        title: "关注的吧",
        subtitle: forumSubtitle,
        icon: "square.grid.2x2.fill",
        tint: resolveColor("#007AFF")
      ),
    ]
  }

  private func buildSocialRows(loggedIn: Bool, uid: String) -> [Row] {
    var rows: [Row] = []
    if loggedIn, !uid.isEmpty {
      rows += [
        Row(id: "profile", title: "个人主页", icon: "person.crop.circle", tintHex: "#5856D6"),
        Row(id: "threads", title: "我的帖子", icon: "doc.text", tintHex: "#FF9500"),
        Row(id: "editProfile", title: "编辑资料", icon: "pencil.line", tintHex: "#007AFF"),
      ]
    }
    rows.append(Row(id: "blockSettings", title: "屏蔽管理", icon: "hand.raised", tintHex: "#FF3B30"))
    return rows
  }

  private func buildSystemRows(loggedIn: Bool) -> [Row] {
    var rows: [Row] = [
      Row(id: "theme", title: "外观与主题", icon: "paintbrush", tintHex: "#AF52DE"),
    ]
    if loggedIn {
      rows.append(Row(id: "account", title: "账号管理", icon: "person.2", tintHex: "#007AFF"))
    }
    rows += [
      Row(id: "settings", title: "通用设置", icon: "gearshape", tintHex: "#8E8E93"),
      Row(id: "about", title: "关于 贴吧Lite", icon: "info.circle", tintHex: "#5AC8FA"),
    ]
    return rows
  }

  private func rows(in section: Int) -> [Row] {
    switch Section(rawValue: section) {
    case .social: return socialRows
    case .system: return systemRows
    case nil: return []
    }
  }

  // MARK: - 行模型

  private func formRow(for row: Row) -> TiebaFormRow {
    let themeTintHex = TiebaSettingsForm.tintHex(dark: TiebaChromeTheme.current.dark)
    return TiebaFormRow(
      id: row.id,
      kind: .link,
      title: row.title,
      subtitle: nil,
      icon: row.icon,
      iconTint: TiebaFormColor.resolve(themeTintHex ?? row.tintHex)
    )
  }

  private var formCellContext: TiebaFormCellContext {
    TiebaFormCellContext(
      tint: TiebaChromeTheme.current.tint,
      explicitTint: TiebaSettingsForm.tintHex(dark: TiebaChromeTheme.current.dark) != nil,
      rowDisabled: false,
      onToggle: { _ in },
      onPick: { _ in },
      onRowPress: {},
      onMenuPick: { _ in },
      onTextChange: { _ in },
      onColorChange: { _ in },
      onSlide: { _ in },
      previewFont: { _ in TiebaSimpleText.uiFont(style: .body) }
    )
  }

  // MARK: - 动作

  private func handleCardTap() {
    guard TiebaUserAPI.isLoggedIn else { return }
    TiebaSceneHaptics.fire("press")
    TiebaUserAPI.navigateToOwnProfile()
  }

  private func handleStatTap(_ index: Int) {
    let uid = account?.uid ?? TiebaUserAPI.uid
    guard TiebaUserAPI.isLoggedIn, !uid.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    switch index {
    case 0:
      presentSocialSheet(uid: uid, fans: false)
    case 1:
      presentSocialSheet(uid: uid, fans: true)
    case 2:
      TiebaNavigator.shared.navigate(.user(uid: uid, tab: "threads"))
    default:
      break
    }
  }

  private func presentSocialSheet(uid: String, fans: Bool) {
    let controller = TiebaUserSocialViewController(uid: uid, fans: fans)
    let nav = UINavigationController(rootViewController: controller)
    if let sheet = nav.sheetPresentationController {
      sheet.detents = [.large()]
      sheet.prefersGrabberVisible = true
    }
    present(nav, animated: true)
  }

  private func handleQuickAction(_ id: String) {
    let uid = account?.uid ?? TiebaUserAPI.uid
    TiebaSceneHaptics.fire("press")
    switch id {
    case "oksign":
      if TiebaUserAPI.isLoggedIn {
        TiebaNavigator.shared.navigate(.settingsOKSign)
      } else {
        TiebaNavigator.shared.navigate(.login)
      }
    case "threadstore":
      TiebaNavigator.shared.navigate(.threadstore)
    case "history":
      TiebaNavigator.shared.navigate(.history())
    case "forums":
      if TiebaUserAPI.isLoggedIn, !uid.isEmpty {
        TiebaNavigator.shared.navigate(.user(uid: uid, tab: "forums"))
      } else {
        TiebaNavigator.shared.navigate(.index)
      }
    default:
      break
    }
  }

  private func handleRowPress(_ id: String) {
    let uid = account?.uid ?? TiebaUserAPI.uid
    let routes: [String: TiebaRoute] = [
      "profile": .user(uid: uid),
      "threads": .user(uid: uid, tab: "threads"),
      "editProfile": .editProfile,
      "blockSettings": .blockSettings,
      "theme": .settingsTheme,
      "account": .account,
      "settings": .settings,
      "about": .settingsAbout,
    ]
    guard let route = routes[id] else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(route)
  }
}

// MARK: - UITableViewDataSource / Delegate

extension TiebaMyViewController: UITableViewDataSource, UITableViewDelegate {
  func numberOfSections(in tableView: UITableView) -> Int {
    Section.allCases.count
  }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    rows(in: section).count
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    guard
      let cell = tableView.dequeueReusableCell(
        withIdentifier: TiebaFormRowCell.reuseID,
        for: indexPath
      ) as? TiebaFormRowCell
    else { return UITableViewCell() }
    let row = rows(in: indexPath.section)[indexPath.row]
    cell.apply(formRow(for: row), context: formCellContext)
    return cell
  }

  func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    let title: String
    switch Section(rawValue: section) {
    case .social: title = "社交与内容"
    case .system: title = "偏好与系统"
    case nil: return nil
    }
    let view = tableView.dequeueReusableHeaderFooterView(withIdentifier: "TiebaMySectionHeaderFooter")
      ?? UITableViewHeaderFooterView(reuseIdentifier: "TiebaMySectionHeaderFooter")
    var config = UIListContentConfiguration.groupedHeader()
    config.text = title
    config.textProperties.font = TiebaSimpleText.uiFont(style: .footnote)
    view.contentConfiguration = config
    return view
  }

  func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
    UITableView.automaticDimension
  }

  func tableView(_ tableView: UITableView, estimatedHeightForHeaderInSection section: Int) -> CGFloat {
    28
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    handleRowPress(rows(in: indexPath.section)[indexPath.row].id)
  }
}

// MARK: - 快捷 Bento 模型与单格视图

private struct TiebaMyQuickAction {
  let id: String
  let title: String
  let subtitle: String
  let icon: String
  let tint: UIColor
}

private final class TiebaMyQuickActionTile: UIControl {
  private let iconWell = UIView()
  private let iconView = UIImageView()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let stack = UIStackView()

  var actionID = ""
  var onTap: ((String) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .secondarySystemGroupedBackground
    layer.cornerRadius = TiebaDesignSystem.Radius.card
    layer.cornerCurve = .continuous
    clipsToBounds = true
    isAccessibilityElement = true
    accessibilityTraits = .button

    iconWell.translatesAutoresizingMaskIntoConstraints = false
    iconWell.layer.cornerRadius = TiebaDesignSystem.Radius.media
    iconWell.layer.cornerCurve = .continuous
    iconWell.isUserInteractionEnabled = false

    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.contentMode = .scaleAspectFit
    iconView.isUserInteractionEnabled = false
    iconWell.addSubview(iconView)

    titleLabel.font = TiebaSimpleText.font(size: 13, weight: .semibold)
    titleLabel.textColor = .label
    titleLabel.textAlignment = .center
    titleLabel.numberOfLines = 1
    titleLabel.adjustsFontSizeToFitWidth = true
    titleLabel.minimumScaleFactor = 0.85
    titleLabel.isUserInteractionEnabled = false

    subtitleLabel.font = TiebaFont.tabular(TiebaSimpleText.font(size: 11, weight: .regular))
    subtitleLabel.textColor = .secondaryLabel
    subtitleLabel.textAlignment = .center
    subtitleLabel.numberOfLines = 1
    subtitleLabel.adjustsFontSizeToFitWidth = true
    subtitleLabel.minimumScaleFactor = 0.85
    subtitleLabel.isUserInteractionEnabled = false

    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 4
    stack.isUserInteractionEnabled = false
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(iconWell)
    stack.setCustomSpacing(8, after: iconWell)
    stack.addArrangedSubview(titleLabel)
    stack.addArrangedSubview(subtitleLabel)
    addSubview(stack)

    NSLayoutConstraint.activate([
      iconWell.widthAnchor.constraint(equalToConstant: 36),
      iconWell.heightAnchor.constraint(equalToConstant: 36),
      iconView.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor),
      iconView.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),
      iconView.widthAnchor.constraint(equalToConstant: 19),
      iconView.heightAnchor.constraint(equalToConstant: 19),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
    ])

    addTarget(self, action: #selector(handleTouchUpInside), for: .touchUpInside)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      TiebaLiquidAnimation.press(
        self,
        isPressed: isHighlighted,
        animated: TiebaMotionWiring.isPressFeedbackAnimated,
        scale: 0.94
      )
      alpha = isHighlighted ? 0.82 : 1.0
    }
  }

  func configure(_ action: TiebaMyQuickAction) {
    actionID = action.id
    iconWell.backgroundColor = action.tint.withAlphaComponent(0.13)
    iconView.image = UIImage(
      systemName: action.icon,
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
    )
    iconView.tintColor = action.tint
    titleLabel.text = action.title
    subtitleLabel.text = action.subtitle
    accessibilityLabel = "\(action.title)，\(action.subtitle)"
  }

  func applyDynamicType() {
    titleLabel.font = TiebaSimpleText.font(size: 13, weight: .semibold)
    subtitleLabel.font = TiebaFont.tabular(TiebaSimpleText.font(size: 11, weight: .regular))
  }

  @objc private func handleTouchUpInside() {
    onTap?(actionID)
  }
}

// MARK: - 可交互统计单列（带 120Hz 数字滚轮 + 弹簧按压）

private final class TiebaMyStatColumnButton: UIControl {
  private let rollLabel = TiebaCountRollLabel()
  private let titleLabel = UILabel()
  private let stack = UIStackView()

  var onTap: (() -> Void)?

  init(title: String) {
    super.init(frame: .zero)
    backgroundColor = .clear
    layer.cornerRadius = TiebaDesignSystem.Radius.media
    layer.cornerCurve = .continuous
    isAccessibilityElement = true
    accessibilityTraits = .button

    rollLabel.isUserInteractionEnabled = false
    rollLabel.textColor = .label
    titleLabel.text = title
    titleLabel.textColor = .secondaryLabel
    titleLabel.textAlignment = .center
    titleLabel.numberOfLines = 1
    titleLabel.isUserInteractionEnabled = false

    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 2
    stack.isUserInteractionEnabled = false
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(rollLabel)
    stack.addArrangedSubview(titleLabel)
    addSubview(stack)

    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
    ])

    applyFonts()
    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      TiebaLiquidAnimation.press(
        self,
        isPressed: isHighlighted,
        animated: TiebaMotionWiring.isPressFeedbackAnimated,
        scale: 0.94
      )
      backgroundColor = isHighlighted ? UIColor.tertiarySystemFill : .clear
    }
  }

  func applyFonts() {
    rollLabel.font = TiebaFont.tabular(TiebaSimpleText.uiFont(style: .headline, weight: .semibold))
    titleLabel.font = TiebaSimpleText.uiFont(style: .caption1)
  }

  func setValue(_ text: String, animated: Bool) {
    rollLabel.setText(text, animated: animated)
    accessibilityLabel = "\(titleLabel.text ?? "") \(text)"
  }

  @objc private func handleTap() {
    onTap?()
  }
}

// MARK: - 英雄用户卡 + 快捷 Bento 舱（tableHeaderView）

private final class TiebaMyHeaderView: UIView {
  var onProfileTap: (() -> Void)?
  var onStatTap: ((Int) -> Void)?
  var onQuickActionTap: ((String) -> Void)?

  private let outerStack = UIStackView()

  // 英雄卡片容器
  private let heroCard = UIView()
  /// 头像驱动的极柔顶缘色温背板（低分辨率下采样 + GPU 双线性柔化，零 UIVisualEffectView 离屏模糊）。
  private let ambientImageView = UIImageView()
  private let ambientMaskLayer = CAGradientLayer()

  /// 头部可点控制层（支持 120Hz 弹簧按压，不影响下方统计列点击）。
  private let profileTouchControl = UIControl()
  private let avatarRing = UIView()
  private let avatar = TiebaForumAvatarView(size: 68)
  private let avatarPlaceholder = UIView()
  private let avatarPlaceholderIcon = UIImageView()
  private let nameLabel = UILabel()
  private let introLabel = UILabel()
  private let profilePill = UIView()
  private let profilePillLabel = UILabel()
  private let profilePillChevron = UIImageView()
  private let headerRow = UIStackView()
  private let textColumn = UIStackView()
  private let cardContentStack = UIStackView()

  /// 三列可点统计栏（关注 / 粉丝 / 帖子）+ 细分隔线。
  private let statsDivider = UIView()
  private let statsContainer = UIStackView()
  private let statButtons: [TiebaMyStatColumnButton] = [
    TiebaMyStatColumnButton(title: "关注"),
    TiebaMyStatColumnButton(title: "粉丝"),
    TiebaMyStatColumnButton(title: "帖子"),
  ]
  private let statSeparators: [UIView] = [UIView(), UIView()]

  /// 登录 CTA（仅未登录显示）。
  private let loginButton = UIButton(type: .system)

  /// 4 列快捷 Bento 舱。
  private let quickGrid = UIStackView()
  private var quickTiles: [TiebaMyQuickActionTile] = []

  private var loggedIn = false
  private var nameText = ""
  private var introText = ""
  private var avatarURLText = ""
  private var lastAmbientURL = ""
  private var avatarInitial = ""
  private var statTexts: [String] = []
  private var quickActions: [TiebaMyQuickAction] = []
  private var tint = UIColor.tintColor

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    build()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    let ambientHeight = min(heroCard.bounds.height, 118)
    let ambientFrame = CGRect(x: 0, y: 0, width: heroCard.bounds.width, height: ambientHeight)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    ambientImageView.frame = ambientFrame
    ambientMaskLayer.frame = ambientFrame
    CATransaction.commit()
  }

  func playEntranceIfNeeded() {
    TiebaEntrance.play(on: heroCard, index: 0)
    for (idx, tile) in quickTiles.enumerated() {
      TiebaEntrance.play(on: tile, index: idx + 1)
    }
  }

  private func build() {
    heroCard.translatesAutoresizingMaskIntoConstraints = false
    heroCard.backgroundColor = .secondarySystemGroupedBackground
    heroCard.layer.cornerRadius = TiebaDesignSystem.Radius.card
    heroCard.layer.cornerCurve = .continuous
    heroCard.clipsToBounds = true

    // 极柔顶缘色温层（24px 低采样图经 GPU 硬件双线性平滑放大 + 轻透明度渐变融入卡面，无离屏高斯模糊）。
    ambientImageView.contentMode = .scaleAspectFill
    ambientImageView.alpha = 0.14
    ambientImageView.isUserInteractionEnabled = false
    ambientMaskLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
    ambientMaskLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
    ambientMaskLayer.locations = [0.0, 0.55, 1.0]
    ambientMaskLayer.colors = [
      UIColor.black.cgColor,
      UIColor.black.withAlphaComponent(0.30).cgColor,
      UIColor.clear.cgColor,
    ]
    ambientImageView.layer.mask = ambientMaskLayer
    heroCard.addSubview(ambientImageView)

    // 72pt 头像环（68pt 头像 + 2pt 呼吸环）。
    avatarRing.translatesAutoresizingMaskIntoConstraints = false
    avatarRing.layer.cornerRadius = 36
    avatarRing.layer.borderWidth = 1
    avatarRing.layer.borderColor = UIColor.separator.withAlphaComponent(0.35).cgColor
    avatarRing.backgroundColor = .secondarySystemGroupedBackground
    avatarRing.isUserInteractionEnabled = false

    avatar.translatesAutoresizingMaskIntoConstraints = false
    avatarPlaceholder.translatesAutoresizingMaskIntoConstraints = false
    avatarPlaceholder.backgroundColor = .secondarySystemFill
    avatarPlaceholder.layer.cornerRadius = 34
    avatarPlaceholder.clipsToBounds = true
    avatarPlaceholderIcon.image = UIImage(
      systemName: "person.crop.circle",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .regular)
    )
    avatarPlaceholderIcon.tintColor = .tertiaryLabel
    avatarPlaceholderIcon.contentMode = .center
    avatarPlaceholderIcon.translatesAutoresizingMaskIntoConstraints = false
    avatarPlaceholder.addSubview(avatarPlaceholderIcon)
    avatarRing.addSubview(avatar)
    avatarRing.addSubview(avatarPlaceholder)

    NSLayoutConstraint.activate([
      avatarRing.widthAnchor.constraint(equalToConstant: 72),
      avatarRing.heightAnchor.constraint(equalToConstant: 72),
      avatar.centerXAnchor.constraint(equalTo: avatarRing.centerXAnchor),
      avatar.centerYAnchor.constraint(equalTo: avatarRing.centerYAnchor),
      avatarPlaceholder.widthAnchor.constraint(equalToConstant: 68),
      avatarPlaceholder.heightAnchor.constraint(equalToConstant: 68),
      avatarPlaceholder.centerXAnchor.constraint(equalTo: avatarRing.centerXAnchor),
      avatarPlaceholder.centerYAnchor.constraint(equalTo: avatarRing.centerYAnchor),
      avatarPlaceholderIcon.centerXAnchor.constraint(equalTo: avatarPlaceholder.centerXAnchor),
      avatarPlaceholderIcon.centerYAnchor.constraint(equalTo: avatarPlaceholder.centerYAnchor),
    ])

    // 文本列。
    nameLabel.numberOfLines = 1
    nameLabel.textColor = .label
    nameLabel.adjustsFontForContentSizeCategory = true
    introLabel.numberOfLines = 2
    introLabel.textColor = .secondaryLabel
    introLabel.adjustsFontForContentSizeCategory = true
    textColumn.axis = .vertical
    textColumn.alignment = .fill
    textColumn.spacing = TiebaDesignSystem.Space.xs
    textColumn.isUserInteractionEnabled = false
    textColumn.addArrangedSubview(nameLabel)
    textColumn.addArrangedSubview(introLabel)

    // 右侧「主页 >」微胶囊提示。
    profilePill.translatesAutoresizingMaskIntoConstraints = false
    profilePill.backgroundColor = .tertiarySystemFill
    profilePill.layer.cornerRadius = 13
    profilePill.layer.cornerCurve = .continuous
    profilePill.isUserInteractionEnabled = false
    profilePillLabel.text = "主页"
    profilePillLabel.font = TiebaSimpleText.font(size: 12, weight: .medium)
    profilePillLabel.textColor = .secondaryLabel
    profilePillLabel.translatesAutoresizingMaskIntoConstraints = false
    profilePillChevron.image = UIImage(
      systemName: "chevron.right",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
    )
    profilePillChevron.tintColor = .tertiaryLabel
    profilePillChevron.translatesAutoresizingMaskIntoConstraints = false
    profilePill.addSubview(profilePillLabel)
    profilePill.addSubview(profilePillChevron)
    NSLayoutConstraint.activate([
      profilePill.heightAnchor.constraint(equalToConstant: 26),
      profilePillLabel.leadingAnchor.constraint(equalTo: profilePill.leadingAnchor, constant: 9),
      profilePillLabel.centerYAnchor.constraint(equalTo: profilePill.centerYAnchor),
      profilePillChevron.leadingAnchor.constraint(equalTo: profilePillLabel.trailingAnchor, constant: 2),
      profilePillChevron.trailingAnchor.constraint(equalTo: profilePill.trailingAnchor, constant: -8),
      profilePillChevron.centerYAnchor.constraint(equalTo: profilePill.centerYAnchor),
    ])
    profilePill.setContentHuggingPriority(.required, for: .horizontal)
    profilePill.setContentCompressionResistancePriority(.required, for: .horizontal)

    headerRow.axis = .horizontal
    headerRow.alignment = .center
    headerRow.spacing = 14
    headerRow.isUserInteractionEnabled = false
    headerRow.translatesAutoresizingMaskIntoConstraints = false
    headerRow.addArrangedSubview(avatarRing)
    headerRow.addArrangedSubview(textColumn)
    headerRow.addArrangedSubview(profilePill)

    profileTouchControl.translatesAutoresizingMaskIntoConstraints = false
    profileTouchControl.addSubview(headerRow)
    profileTouchControl.addTarget(self, action: #selector(handleProfileTouchDown), for: .touchDown)
    profileTouchControl.addTarget(
      self,
      action: #selector(handleProfileTouchUp),
      for: [.touchUpInside, .touchUpOutside, .touchCancel]
    )
    profileTouchControl.addTarget(self, action: #selector(handleProfileTapped), for: .touchUpInside)
    NSLayoutConstraint.activate([
      headerRow.leadingAnchor.constraint(equalTo: profileTouchControl.leadingAnchor),
      headerRow.trailingAnchor.constraint(equalTo: profileTouchControl.trailingAnchor),
      headerRow.topAnchor.constraint(equalTo: profileTouchControl.topAnchor),
      headerRow.bottomAnchor.constraint(equalTo: profileTouchControl.bottomAnchor),
    ])

    // 统计分隔线 + 三等分可点击统计列。
    statsDivider.translatesAutoresizingMaskIntoConstraints = false
    statsDivider.backgroundColor = UIColor.separator.withAlphaComponent(0.35)
    let dividerHeight = statsDivider.heightAnchor.constraint(equalToConstant: 0.5)
    dividerHeight.priority = UILayoutPriority(999)
    dividerHeight.isActive = true

    statsContainer.axis = .horizontal
    statsContainer.alignment = .center
    statsContainer.distribution = .fill
    statsContainer.spacing = 0
    statsContainer.translatesAutoresizingMaskIntoConstraints = false
    for (idx, button) in statButtons.enumerated() {
      button.onTap = { [weak self] in self?.onStatTap?(idx) }
      statsContainer.addArrangedSubview(button)
      if idx < statSeparators.count {
        let sep = statSeparators[idx]
        sep.translatesAutoresizingMaskIntoConstraints = false
        sep.backgroundColor = UIColor.separator.withAlphaComponent(0.35)
        NSLayoutConstraint.activate([
          sep.widthAnchor.constraint(equalToConstant: 0.5),
          sep.heightAnchor.constraint(equalToConstant: 20),
        ])
        statsContainer.addArrangedSubview(sep)
      }
    }
    NSLayoutConstraint.activate([
      statButtons[1].widthAnchor.constraint(equalTo: statButtons[0].widthAnchor),
      statButtons[2].widthAnchor.constraint(equalTo: statButtons[0].widthAnchor),
    ])

    // 登录按钮。
    loginButton.addAction(
      UIAction { _ in
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.navigate(.login)
      },
      for: .touchUpInside
    )
    loginButton.configurationUpdateHandler = { button in
      TiebaLiquidAnimation.press(
        button,
        isPressed: button.isHighlighted,
        animated: TiebaMotionWiring.isPressFeedbackAnimated,
        scale: 0.97
      )
    }
    let loginHeight = loginButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
    loginHeight.priority = UILayoutPriority(999)
    loginHeight.isActive = true

    cardContentStack.axis = .vertical
    cardContentStack.alignment = .fill
    cardContentStack.spacing = 12
    cardContentStack.translatesAutoresizingMaskIntoConstraints = false
    cardContentStack.addArrangedSubview(profileTouchControl)
    cardContentStack.addArrangedSubview(statsDivider)
    cardContentStack.addArrangedSubview(statsContainer)
    cardContentStack.addArrangedSubview(loginButton)
    heroCard.addSubview(cardContentStack)

    NSLayoutConstraint.activate([
      cardContentStack.leadingAnchor.constraint(equalTo: heroCard.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      cardContentStack.trailingAnchor.constraint(equalTo: heroCard.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      cardContentStack.topAnchor.constraint(equalTo: heroCard.topAnchor, constant: TiebaDesignSystem.Space.m),
      cardContentStack.bottomAnchor.constraint(equalTo: heroCard.bottomAnchor, constant: -14),
    ])

    // 4 列快捷 Bento 舱。
    quickGrid.axis = .horizontal
    quickGrid.alignment = .fill
    quickGrid.distribution = .fillEqually
    quickGrid.spacing = TiebaDesignSystem.Space.s
    quickGrid.translatesAutoresizingMaskIntoConstraints = false

    outerStack.axis = .vertical
    outerStack.alignment = .fill
    outerStack.spacing = 12
    outerStack.translatesAutoresizingMaskIntoConstraints = false
    outerStack.addArrangedSubview(heroCard)
    outerStack.addArrangedSubview(quickGrid)
    addSubview(outerStack)

    NSLayoutConstraint.activate([
      outerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      outerStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      outerStack.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.s),
      outerStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.s),
    ])
  }

  func fittingHeight(forWidth width: CGFloat) -> CGFloat {
    let size = systemLayoutSizeFitting(
      CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    )
    return max(ceil(size.height), 1)
  }

  func applyDynamicType() {
    apply(animateStats: false)
    for tile in quickTiles { tile.applyDynamicType() }
    for button in statButtons { button.applyFonts() }
  }

  func configure(
    loggedIn: Bool,
    name: String,
    intro: String,
    avatarURL: String,
    initial: String,
    stats: [String],
    quickActions: [TiebaMyQuickAction],
    tint: UIColor,
    animateStats: Bool
  ) {
    self.loggedIn = loggedIn
    self.nameText = name
    self.introText = intro
    self.avatarURLText = avatarURL
    self.avatarInitial = initial
    self.statTexts = stats
    self.quickActions = quickActions
    self.tint = tint
    apply(animateStats: animateStats)
  }

  private func apply(animateStats: Bool) {
    nameLabel.font = TiebaSimpleText.uiFont(style: .title2, weight: .semibold)
    introLabel.font = TiebaSimpleText.uiFont(style: .footnote)
    nameLabel.text = nameText
    introLabel.text = introText
    introLabel.isHidden = introText.isEmpty

    avatar.isHidden = !loggedIn
    avatarPlaceholder.isHidden = loggedIn
    profilePill.isHidden = !loggedIn
    profileTouchControl.isEnabled = loggedIn

    if loggedIn {
      avatar.configure(url: avatarURLText, initial: avatarInitial)
      updateAmbientBackdrop(urlString: avatarURLText)
    } else {
      cancelRequest(for: ambientImageView)
      ambientImageView.image = nil
      ambientImageView.isHidden = true
      lastAmbientURL = ""
    }

    let showStats = loggedIn && statTexts.count >= 3
    statsDivider.isHidden = !showStats
    statsContainer.isHidden = !showStats
    if showStats {
      for idx in 0..<3 {
        statButtons[idx].setValue(statTexts[idx], animated: animateStats)
      }
    }

    loginButton.isHidden = loggedIn
    var config = loginButton.configuration ?? UIButton.Configuration.filled()
    config.title = "立即登录"
    config.image = UIImage(systemName: "person.crop.circle.badge.checkmark")
    config.imagePadding = 6
    config.cornerStyle = .capsule
    config.baseForegroundColor = .white
    config.baseBackgroundColor = tint
    config.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 20, bottom: 11, trailing: 20)
    loginButton.configuration = config

    syncQuickTiles()
    applyAccessibility()
    setNeedsLayout()
  }

  private func updateAmbientBackdrop(urlString: String) {
    let disableBlur = UIAccessibility.isReduceTransparencyEnabled
    guard !disableBlur, !urlString.isEmpty, let url = URL(string: urlString) else {
      ambientImageView.isHidden = true
      return
    }
    ambientImageView.isHidden = false
    guard urlString != lastAmbientURL else { return }
    lastAmbientURL = urlString
    loadImage(
      with: TiebaNuke.secureURL(url),
      options: TiebaNuke.options(maxPixel: 24),
      into: ambientImageView
    )
  }

  private func syncQuickTiles() {
    while quickTiles.count < quickActions.count {
      let tile = TiebaMyQuickActionTile()
      tile.onTap = { [weak self] id in self?.onQuickActionTap?(id) }
      quickTiles.append(tile)
      quickGrid.addArrangedSubview(tile)
    }
    for (idx, tile) in quickTiles.enumerated() {
      if idx < quickActions.count {
        tile.isHidden = false
        tile.configure(quickActions[idx])
      } else {
        tile.isHidden = true
      }
    }
  }

  private func applyAccessibility() {
    profileTouchControl.isAccessibilityElement = loggedIn
    profileTouchControl.accessibilityTraits = .button
    profileTouchControl.accessibilityLabel = introText.isEmpty ? nameText : "\(nameText)，\(introText)"
    profileTouchControl.accessibilityHint = loggedIn ? "打开个人主页" : nil
  }

  @objc private func handleProfileTouchDown() {
    TiebaLiquidAnimation.press(
      heroCard,
      isPressed: true,
      animated: TiebaMotionWiring.isPressFeedbackAnimated,
      scale: 0.985
    )
  }

  @objc private func handleProfileTouchUp() {
    TiebaLiquidAnimation.press(
      heroCard,
      isPressed: false,
      animated: TiebaMotionWiring.isPressFeedbackAnimated,
      scale: 0.985
    )
  }

  @objc private func handleProfileTapped() {
    onProfileTap?()
  }
}
