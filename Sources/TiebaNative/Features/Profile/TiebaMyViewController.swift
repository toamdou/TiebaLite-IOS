// 「我的」tab 根屏：顶部用户卡（头像/昵称/简介/三等分统计/登录 CTA）+ 设置页同款
// 分组表单（我的内容 / 设置）。数据：原生 KV 档案缓存 + 快照登录态，资料走
// TiebaUserAPI.profile（落后端不阻塞卡片）。
//
// 版式（X5 视觉回归，与设置页同一套视觉体系）：
// - 分组 = 系统 .insetGrouped；行 cell **直接复用设置页的 TiebaFormRowCell**
//   （29pt squircle 图标 / 17pt 标题 / 自动行高 / 分隔线对齐文字 / disclosure），
//   分组头 = groupedHeader + footnote，页面底色 .systemGroupedBackground。
//   ⇒ 行高、内边距、字号、图标尺寸、分隔线、配色与设置页同源，不再手搓一份。
// - 用户卡是列表的 tableHeaderView（随内容滚动，不再是导航栏下的固定卡）：
//   材质 = .secondarySystemGroupedBackground 纯色 + 16pt 连续圆角，不铺液态
//   玻璃、不叠任何硬编码渐变（旧版蓝色渐变已删）；卡片与分组卡同底色，
//   靠 16pt 外边距 + 分组标题拉开层级。
// - 强调色只来自 TiebaChromeTheme.current.tint（单屏单一强调色）。默认主题下
//   行图标沿用旧版彩色（与设置页「默认主题=行图标五彩」规则一致）；其余主题
//   全部收成主题强调色（TiebaSettingsForm.tintHex，同设置页 rowTint 规则）。
// - 登录态：已登录显真头像/昵称/简介/统计，点卡进个人主页；未登录不显示假
//   信息，只留登录引导 + 登录按钮（点按钮进登录页）。
import UIKit

final class TiebaMyViewController: UIViewController, TiebaTabReselectable, TiebaNativeScreen {
  private enum Section: Int, CaseIterable {
    case content
    case settings
  }

  /// 行模型：id（路由键）+ 标题 + SF Symbol + 默认主题下的图标底色。
  private struct Row {
    let id: String
    let title: String
    let icon: String
    let tintHex: String
  }

  private let tableView = UITableView(frame: .zero, style: .insetGrouped)
  private let headerView = TiebaMyHeaderView()

  // TiebaNativeScreen：iOS 27 大标题。我的页是 tab 根屏（标题取路由表「我的」），
  // 进屏展开大标题、上滑收起；表格全屏出血，顶部让位交给系统安全区自动处理。
  var screenPrefersLargeTitle: Bool { true }

  private var contentRows: [Row] = []
  private let settingsRows: [Row] = [
    Row(id: "settings", title: "设置", icon: "gearshape", tintHex: "#8E8E93"),
    Row(id: "about", title: "关于 贴吧Lite", icon: "info.circle", tintHex: "#5AC8FA"),
  ]

  private var account: TiebaAccountProfile?
  private var profile: TiebaUserProfile?
  /// profile 所属 uid（切号后旧资料作废）。
  private var profileUid = ""
  private var isLoadingProfile = false

  /// 表头卡片最近一次量高用的宽度（宽度/内容变化才重算，避免布局循环）。
  private var measuredHeaderWidth: CGFloat = 0

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemGroupedBackground
    view.tintColor = TiebaChromeTheme.current.tint
    setupTableView()
    // Dynamic Type 变化：行高/头卡文字跟着重排（iOS 17 起用 registerForTraitChanges；
    // traitCollectionDidChange 已弃用）。
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (self: Self, _: UITraitCollection) in
      self.applyDynamicType()
    }
    reload(force: true)
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    TiebaUserAPI.refreshLoginSnapshot()
    // 每次出现现读账号（登录/登出/切号后回来即最新）；资料只在需要时拉。
    reload(force: false)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    layoutTableHeaderIfNeeded()
  }

  /// 底栏重复点击：重拉资料。
  func tabReselected() {
    reload(force: true)
  }

  /// 主题变化（含跟随系统实时切换）：重取强调色并整表重刷。
  func screenThemeDidChange() {
    view.tintColor = TiebaChromeTheme.current.tint
    applyAccount()
  }

  // MARK: - 列表

  private func setupTableView() {
    tableView.translatesAutoresizingMaskIntoConstraints = false
    tableView.backgroundColor = .systemGroupedBackground
    tableView.dataSource = self
    tableView.delegate = self
    // 与设置页（TiebaFormListView）同一套行度量：行高自动，44pt 起。
    tableView.rowHeight = UITableView.automaticDimension
    tableView.estimatedRowHeight = 44
    tableView.sectionHeaderHeight = UITableView.automaticDimension
    tableView.estimatedSectionHeaderHeight = 28
    tableView.register(TiebaFormRowCell.self, forCellReuseIdentifier: TiebaFormRowCell.reuseID)
    headerView.onTap = { [weak self] in self?.handleCardTap() }
    view.addSubview(tableView)
    NSLayoutConstraint.activate([
      tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      tableView.topAnchor.constraint(equalTo: view.topAnchor),
      tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    layoutTableHeaderIfNeeded()
  }

  /// 用户卡 = tableHeaderView（随内容滚动）。高度由卡片 Auto Layout 量出，
  /// 宽度/内容变化时重设 frame（tableHeaderView 不吃 Auto Layout，必须手量）。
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
    if tableView.tableHeaderView !== headerView {
      tableView.tableHeaderView = headerView
    }
  }

  // MARK: - 数据

  private func reload(force: Bool) {
    let loggedIn = TiebaUserAPI.isLoggedIn
    account = loggedIn ? currentAccount() : nil
    // 切号/登出：旧账号资料立即作废（防卡片串号）。
    if profileUid != (account?.uid ?? "") {
      profile = nil
      profileUid = ""
    }
    applyAccount()
    let uid = (account?.uid).flatMap { $0.isEmpty ? nil : $0 } ?? TiebaUserAPI.uid
    guard loggedIn, !uid.isEmpty else {
      profile = nil
      profileUid = ""
      return
    }
    // 已有同一账号的资料且非强制刷新：只走本地（旧实现只在挂载/重按时拉网络）。
    if !force, profile != nil, profileUid == uid { return }
    guard !isLoadingProfile else { return }
    isLoadingProfile = true
    Task { @MainActor in
      defer { isLoadingProfile = false }
      guard let result = try? await TiebaUserAPI.profile(uid: uid) else { return }
      // 账号已切换/登出：结果作废（防串号）。
      guard TiebaUserAPI.uid == uid else { return }
      profile = result
      profileUid = uid
      applyAccount()
    }
  }

  /// 账号来源合并（旧实现 account 的字段来源序）：档案缓存（TiebaUserAPI，键与
  /// 旧实现的 account_profile_cache_v1 同一份）优先，空字段回落账号元数据 KV
  ///（TiebaSession，与旧实现 @tiebalite:account:<uid> 同一份）。两者都缺时昵称才
  /// 会落固定文案——这也是老版本残留数据下"只显示贴吧用户"的根因。
  private func currentAccount() -> TiebaAccountProfile? {
    let uid = TiebaUserAPI.uid
    var merged = TiebaAccountProfile()
    // 档案缓存 uid 与快照不一致（切号窗口）＝缓存作废，不拿上一个账号的昵称。
    if let cached = TiebaUserAPI.cachedAccount(), uid.isEmpty || cached.uid == uid {
      merged = cached
    }
    // 只认快照 uid 的元数据（active_id 可能落后快照，切号窗口不串号）。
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

  /// 第一个非空串（旧实现的 `a || b` 语义，用于 nameShow/name/portrait/intro 链）。
  private static func firstNonEmpty(_ values: String?...) -> String? {
    for value in values {
      if let value, !value.isEmpty { return value }
    }
    return nil
  }

  /// Dynamic Type 变化后重排头卡文字并整表重配（行高走自动量高，reloadData 即可）。
  private func applyDynamicType() {
    headerView.applyDynamicType()
    tableView.reloadData()
    layoutTableHeaderIfNeeded()
  }

  private func applyAccount() {
    let loggedIn = TiebaUserAPI.isLoggedIn
    let uid = account?.uid ?? TiebaUserAPI.uid
    // 已登录且有 uid 才给「个人主页 / 我的帖子 / 关注的吧」三行（与旧表单一致）。
    contentRows = buildContentRows(loggedIn: loggedIn, uid: uid)
    let nameSource = Self.firstNonEmpty(profile?.nameShow, account?.nameShow, account?.name) ?? "吧"
    headerView.configure(
      loggedIn: loggedIn,
      name: loggedIn ? (Self.firstNonEmpty(profile?.nameShow, account?.nameShow, account?.name) ?? "贴吧用户") : "登录百度账号",
      intro: loggedIn ? introText() : "登录后查看个人信息、签到、收藏",
      avatarURL: loggedIn ? avatarURL() : "",
      initial: String(nameSource.prefix(1)),
      stats: loggedIn ? statValues() : [],
      tint: TiebaChromeTheme.current.tint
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

  /// 三等分统计（关注/粉丝/帖子）：计数在这里格式化，卡片侧只负责排版。
  private func statValues() -> [String] {
    [
      profile?.concernNum ?? account?.concernNum ?? 0,
      profile?.fansNum ?? account?.fansNum ?? 0,
      profile?.postNum ?? account?.postNum ?? 0,
    ].map { TiebaForumFormat.count(max($0, 0)) }
  }

  private func buildContentRows(loggedIn: Bool, uid: String) -> [Row] {
    var rows: [Row] = []
    if loggedIn, !uid.isEmpty {
      rows += [
        Row(id: "profile", title: "个人主页", icon: "person", tintHex: "#5856D6"),
        Row(id: "threads", title: "我的帖子", icon: "doc.text", tintHex: "#FF9500"),
        Row(id: "forums", title: "关注的吧", icon: "square.grid.2x2", tintHex: "#34C759"),
      ]
    }
    rows += [
      Row(id: "history", title: "浏览历史", icon: "clock", tintHex: "#FF9500"),
      Row(id: "threadstore", title: "我的收藏", icon: "bookmark", tintHex: "#FF3B30"),
    ]
    return rows
  }

  private func rows(in section: Int) -> [Row] {
    switch Section(rawValue: section) {
    case .content: return contentRows
    case .settings: return settingsRows
    case nil: return []
    }
  }

  // MARK: - 行模型（设置页同源）

  /// Row → 设置页行模型。默认主题保留旧版彩色图标，其余主题收成主题强调色。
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

  /// 设置页 cell 的配置上下文（我的页只出 .link 行，事件全走 didSelectRowAt）。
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

  private func handleRowPress(_ id: String) {
    let uid = account?.uid ?? TiebaUserAPI.uid
    // 行 id → 类型化路由：原 "/user/<uid>?tab=xxx" 查询串改由 tab 领域值携带。
    let routes: [String: TiebaRoute] = [
      "profile": .user(uid: uid),
      "threads": .user(uid: uid, tab: "threads"),
      "forums": .user(uid: uid, tab: "forums"),
      "history": .history(),
      "threadstore": .threadstore,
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

  /// 分组头与设置页同源：系统 groupedHeader + footnote 字号。
  func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    let title: String
    switch Section(rawValue: section) {
    case .content: title = "我的内容"
    case .settings: title = "设置"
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

// MARK: - 用户卡（列表 tableHeaderView）

/// 顶部用户卡：纯色 raised 卡片 + 16pt 连续圆角（不铺玻璃、不叠渐变）。
/// 已登录：64pt 头像 + 昵称/简介 + 三等分等宽统计（关注/粉丝/帖子），点卡进个人主页。
/// 未登录：头像占位 + 登录引导 + 登录按钮（点按钮进登录页，不显示假信息）。
private final class TiebaMyHeaderView: UIView {
  var onTap: (() -> Void)?

  private let card = UIView()
  private let avatar = TiebaForumAvatarView(size: 64)
  private let avatarBox = UIView()
  private let avatarPlaceholder = UIView()
  private let avatarPlaceholderIcon = UIImageView()
  private let nameLabel = UILabel()
  private let introLabel = UILabel()
  private let loginButton = UIButton(type: .system)
  private let headerRow = UIStackView()
  private let textColumn = UIStackView()
  private let contentStack = UIStackView()
  private let cardTap = UITapGestureRecognizer()

  /// 统计行（三列复合视图，字体随界面字号/动态字号重建）。
  private var statsRow: TiebaStatColumnsRow?
  private var statsHeight: NSLayoutConstraint?
  private var statsValueFont: UIFont?
  private var statsLabelFont: UIFont?

  // 最近一次配置：Dynamic Type / 主题变化时原样重排（不重拉数据、不重建视图树）。
  private var loggedIn = false
  private var nameText = ""
  private var introText = ""
  private var avatarURLText = ""
  private var avatarInitial = ""
  private var statTexts: [String] = []
  private var tint = UIColor.tintColor

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    build()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func build() {
    // 卡片：内容卡面 = 纯色 raised（与设置页分组卡同底色），圆角取设计系统 card 档。
    card.translatesAutoresizingMaskIntoConstraints = false
    card.backgroundColor = .secondarySystemGroupedBackground
    card.layer.cornerRadius = TiebaDesignSystem.Radius.card
    card.layer.cornerCurve = .continuous
    card.clipsToBounds = true

    // 头像：真头像与占位图同位同尺寸，只显示一个（未登录不给假头像）。
    avatar.translatesAutoresizingMaskIntoConstraints = false
    avatarPlaceholder.translatesAutoresizingMaskIntoConstraints = false
    avatarPlaceholder.backgroundColor = .secondarySystemFill
    avatarPlaceholder.layer.cornerRadius = 32
    avatarPlaceholder.clipsToBounds = true
    avatarPlaceholderIcon.image = UIImage(
      systemName: "person.crop.circle",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 26, weight: .regular)
    )
    avatarPlaceholderIcon.tintColor = .tertiaryLabel
    avatarPlaceholderIcon.contentMode = .center
    avatarPlaceholderIcon.translatesAutoresizingMaskIntoConstraints = false
    avatarPlaceholder.addSubview(avatarPlaceholderIcon)
    avatarBox.addSubview(avatar)
    avatarBox.addSubview(avatarPlaceholder)
    NSLayoutConstraint.activate([
      avatarBox.widthAnchor.constraint(equalToConstant: 64),
      avatarBox.heightAnchor.constraint(equalToConstant: 64),
      avatar.widthAnchor.constraint(equalToConstant: 64),
      avatar.heightAnchor.constraint(equalToConstant: 64),
      avatar.leadingAnchor.constraint(equalTo: avatarBox.leadingAnchor),
      avatar.topAnchor.constraint(equalTo: avatarBox.topAnchor),
      avatarPlaceholder.widthAnchor.constraint(equalToConstant: 64),
      avatarPlaceholder.heightAnchor.constraint(equalToConstant: 64),
      avatarPlaceholder.leadingAnchor.constraint(equalTo: avatarBox.leadingAnchor),
      avatarPlaceholder.topAnchor.constraint(equalTo: avatarBox.topAnchor),
      avatarPlaceholderIcon.centerXAnchor.constraint(equalTo: avatarPlaceholder.centerXAnchor),
      avatarPlaceholderIcon.centerYAnchor.constraint(equalTo: avatarPlaceholder.centerYAnchor),
    ])

    // 文本列：昵称（标题级）+ 简介（footnote 次级灰，最多 2 行）。
    nameLabel.numberOfLines = 1
    nameLabel.textColor = .label
    nameLabel.adjustsFontForContentSizeCategory = true
    introLabel.numberOfLines = 2
    introLabel.textColor = .secondaryLabel
    introLabel.adjustsFontForContentSizeCategory = true
    textColumn.axis = .vertical
    textColumn.alignment = .fill
    textColumn.spacing = TiebaDesignSystem.Space.xxs
    textColumn.addArrangedSubview(nameLabel)
    textColumn.addArrangedSubview(introLabel)

    headerRow.axis = .horizontal
    headerRow.alignment = .center
    headerRow.spacing = TiebaDesignSystem.Space.m
    headerRow.addArrangedSubview(avatarBox)
    headerRow.addArrangedSubview(textColumn)

    // 登录 CTA：filled capsule，底色 = 主题强调色（单屏唯一强调色）；仅未登录显示。
    loginButton.addAction(
      UIAction { _ in
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.navigate(.login)
      },
      for: .touchUpInside
    )
    // 44pt 触达下限用 999 优先级：未登录收起时由 stack 的隐藏约束接管，不产生冲突。
    let buttonHeight = loginButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
    buttonHeight.priority = UILayoutPriority(999)

    contentStack.axis = .vertical
    contentStack.alignment = .fill
    contentStack.spacing = TiebaDesignSystem.Space.m
    contentStack.addArrangedSubview(headerRow)
    contentStack.addArrangedSubview(loginButton)
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    headerRow.setContentHuggingPriority(.required, for: .vertical)

    card.addSubview(contentStack)
    addSubview(card)

    cardTap.addTarget(self, action: #selector(handleTap))
    card.addGestureRecognizer(cardTap)

    NSLayoutConstraint.activate([
      buttonHeight,
      card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      card.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.s),
      card.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -TiebaDesignSystem.Space.m),
      contentStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      contentStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      contentStack.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),
      contentStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
    ])
  }

  /// 卡片按给定宽度量高（tableHeaderView 不吃 Auto Layout，调用方重设 frame）。
  func fittingHeight(forWidth width: CGFloat) -> CGFloat {
    let size = systemLayoutSizeFitting(
      CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    )
    return max(ceil(size.height), 1)
  }

  /// Dynamic Type 变化：重建字号/统计行（数值保持不变）。
  func applyDynamicType() {
    apply()
  }

  func configure(
    loggedIn: Bool,
    name: String,
    intro: String,
    avatarURL: String,
    initial: String,
    stats: [String],
    tint: UIColor
  ) {
    self.loggedIn = loggedIn
    nameText = name
    introText = intro
    avatarURLText = avatarURL
    avatarInitial = initial
    statTexts = stats
    self.tint = tint
    apply()
  }

  private func apply() {
    // 字号：昵称 heading 档（22 semibold），简介 footnote 档，统计值 headline（17）
    // 等宽数字、标签 caption（12）——全部走 TiebaSimpleText（应用内界面字号 × Dynamic Type）。
    nameLabel.font = TiebaSimpleText.uiFont(style: .title2, weight: .semibold)
    introLabel.font = TiebaSimpleText.uiFont(style: .footnote)
    nameLabel.text = nameText
    introLabel.text = introText
    introLabel.isHidden = introText.isEmpty

    avatar.isHidden = !loggedIn
    avatarPlaceholder.isHidden = loggedIn
    if loggedIn {
      avatar.configure(url: avatarURLText, initial: avatarInitial)
    }

    refreshStatsRowIfNeeded()
    setStatsVisible(loggedIn && !statTexts.isEmpty)
    if loggedIn, statTexts.count >= 3 {
      statsRow?.setColumns(
        values: statTexts,
        labels: ["关注", "粉丝", "帖子"],
        valueColor: .label,
        labelColor: .secondaryLabel
      )
    }

    loginButton.isHidden = loggedIn
    var config = loginButton.configuration ?? UIButton.Configuration.filled()
    config.title = "立即登录"
    config.image = UIImage(systemName: "person.crop.circle.badge.checkmark")
    config.imagePadding = 6
    config.cornerStyle = .capsule
    config.baseForegroundColor = .white
    config.baseBackgroundColor = tint
    config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20)
    loginButton.configuration = config

    // 点卡只在已登录时生效（未登录时登录按钮才是唯一入口，避免手势抢按钮）。
    cardTap.isEnabled = loggedIn

    applyAccessibility()
    setNeedsLayout()
  }

  /// 统计行字体/高度随界面字号与 Dynamic Type 重建（行模型只读，重建最省心）。
  private func refreshStatsRowIfNeeded() {
    let valueFont = TiebaFont.tabular(TiebaSimpleText.uiFont(style: .headline))
    let labelFont = TiebaSimpleText.uiFont(style: .caption1)
    guard statsRow == nil || statsValueFont != valueFont || statsLabelFont != labelFont else {
      return
    }
    statsValueFont = valueFont
    statsLabelFont = labelFont
    statsHeight?.isActive = false
    if let old = statsRow {
      contentStack.removeArrangedSubview(old)
      old.removeFromSuperview()
    }
    let row = TiebaStatColumnsRow(
      valueFont: valueFont,
      labelFont: labelFont,
      separator: .fill(inset: 4)
    )
    row.translatesAutoresizingMaskIntoConstraints = false
    let height = max(48, ceil(valueFont.lineHeight + 2 + labelFont.lineHeight + 10))
    let constraint = row.heightAnchor.constraint(equalToConstant: height)
    contentStack.insertArrangedSubview(row, at: 1)
    statsRow = row
    statsHeight = constraint
    constraint.isActive = false
  }

  /// 统计行显示/收起：先挂/摘高度约束再翻 isHidden，避免与 stack 隐藏约束冲突。
  private func setStatsVisible(_ visible: Bool) {
    guard let row = statsRow, let height = statsHeight else { return }
    if visible {
      row.isHidden = false
      height.isActive = true
    } else {
      height.isActive = false
      row.isHidden = true
    }
  }

  private func applyAccessibility() {
    if loggedIn {
      textColumn.isAccessibilityElement = false
      card.isAccessibilityElement = true
      card.accessibilityTraits = .button
      var parts = [nameText]
      if !introText.isEmpty { parts.append(introText) }
      if statTexts.count >= 3 {
        parts.append("关注 \(statTexts[0])，粉丝 \(statTexts[1])，帖子 \(statTexts[2])")
      }
      card.accessibilityLabel = parts.joined(separator: "，")
      card.accessibilityHint = "打开个人主页"
    } else {
      card.isAccessibilityElement = false
      card.accessibilityElements = [textColumn, loginButton]
      textColumn.isAccessibilityElement = true
      textColumn.accessibilityTraits = .staticText
      textColumn.accessibilityLabel = introText.isEmpty ? nameText : "\(nameText)，\(introText)"
    }
  }

  @objc private func handleTap() {
    onTap?()
  }
}
