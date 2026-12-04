// 「我的」tab 根屏（旧实现）：紧凑用户卡（头像/昵称/简介/
// 三等分等宽统计/登录 CTA）+ 分组列表（我的内容 / 设置）。数据：原生 KV 档案
// 缓存 + 快照登录态，资料走 TiebaUserAPI.profile（落后端不阻塞卡片）。
//
// 版式：头卡不再是列表外的 180pt 固定卡，而是列表第一个 Section 的唯一一行——
// 整页只有一条 UITableView 滚动，头卡随内容一起走，首屏固定开销 ≈ 112pt
//（56pt 头像 + 统计行 + 上下留白），不再是旧版 246pt。头卡材质就是系统分组白底
//（.secondarySystemGroupedBackground），不铺液态玻璃、不叠任何硬编码渐变；
// 强调色统一取 TiebaChromeTheme.current.tint（单屏唯一强调色）。
import UIKit

final class TiebaMyViewController: UIViewController, TiebaTabReselectable, TiebaNativeScreen {
  private enum Section: Int, CaseIterable {
    /// 用户卡（第一个 Section 的唯一一行，随列表一起滚）。
    case header
    case content
    case settings
  }

  private struct Row {
    let id: String
    let title: String
    let icon: String
  }

  /// 列表行高（紧凑档：系统标准 44pt 偏松，48-52 之间取 50）。
  private static let rowHeight: CGFloat = 50
  /// 行高随 Dynamic Type：固定 50 在 AX 大字号下会把 16pt 标题压裁（X5 走查）。
  /// 口径 = max(50, 标题行高 + 上下 9pt 呼吸)，与 TiebaMyLinkCell 的居中约束一致。
  private static var dynamicRowHeight: CGFloat {
    max(rowHeight, ceil(TiebaSimpleText.font(size: 16, weight: .regular).lineHeight + 18))
  }

  private let tableView = UITableView(frame: .zero, style: .insetGrouped)
  private let headerCell = TiebaMyHeaderCell()

  // TiebaNativeScreen：iOS 27 大标题。我的页是 tab 根屏（标题取路由表「我的」），
  // 进屏展开大标题、上滑收起；表格全屏出血，顶部让位交给系统安全区自动处理。
  var screenPrefersLargeTitle: Bool { true }

  private var contentRows: [Row] = []
  private let settingsRows: [Row] = [
    Row(id: "settings", title: "设置", icon: "gearshape"),
    Row(id: "about", title: "关于 贴吧Lite", icon: "info.circle"),
  ]

  private var account: TiebaAccountProfile?
  private var profile: TiebaUserProfile?
  /// profile 所属 uid（切号后旧资料作废）。
  private var profileUid = ""
  private var isLoadingProfile = false

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    setupTableView()
    // Dynamic Type 变化：行高/头卡统计行/头像列跟着重排（iOS 17 起用
    // registerForTraitChanges；traitCollectionDidChange 已弃用）。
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
    tableView.backgroundColor = TiebaListAppearance.pageBackground
    tableView.dataSource = self
    tableView.delegate = self
    tableView.rowHeight = Self.dynamicRowHeight
    tableView.estimatedRowHeight = Self.rowHeight
    tableView.register(TiebaMyLinkCell.self, forCellReuseIdentifier: TiebaMyLinkCell.reuseIdentifier)
    headerCell.onTap = { [weak self] in self?.handleCardTap() }
    view.addSubview(tableView)
    NSLayoutConstraint.activate([
      tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      tableView.topAnchor.constraint(equalTo: view.topAnchor),
      tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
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

  /// Dynamic Type 变化后重算行高并整表重配（头卡走 automaticDimension，行高变了
  /// 必须重开会话才量到新高度；reloadData 保留滚动位置）。
  private func applyDynamicType() {
    tableView.rowHeight = Self.dynamicRowHeight
    tableView.reloadData()
  }

  private func applyAccount() {
    let loggedIn = TiebaUserAPI.isLoggedIn
    let uid = account?.uid ?? TiebaUserAPI.uid
    // 已登录且有 uid 才给「个人主页 / 我的帖子 / 关注的吧」三行（与旧表单一致）。
    contentRows = buildContentRows(loggedIn: loggedIn, uid: uid)
    let nameSource = Self.firstNonEmpty(profile?.nameShow, account?.nameShow, account?.name) ?? "吧"
    headerCell.configure(
      loggedIn: loggedIn,
      name: loggedIn ? (Self.firstNonEmpty(profile?.nameShow, account?.nameShow, account?.name) ?? "贴吧用户") : "登录百度账号",
      intro: loggedIn ? introText() : "登录后查看个人信息、签到、收藏",
      avatarURL: loggedIn ? avatarURL() : "",
      initial: String(nameSource.prefix(1)),
      stats: loggedIn ? statValues() : [],
      tint: TiebaChromeTheme.current.tint
    )
    tableView.reloadData()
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
        Row(id: "profile", title: "个人主页", icon: "person"),
        Row(id: "threads", title: "我的帖子", icon: "doc.text"),
        Row(id: "forums", title: "关注的吧", icon: "square.grid.2x2"),
      ]
    }
    rows += [
      Row(id: "history", title: "浏览历史", icon: "clock"),
      Row(id: "threadstore", title: "我的收藏", icon: "bookmark"),
    ]
    return rows
  }

  private func rows(in section: Section) -> [Row] {
    switch section {
    case .header: return []
    case .content: return contentRows
    case .settings: return settingsRows
    }
  }

  // MARK: - 动作

  private func handleCardTap() {
    TiebaSceneHaptics.fire("press")
    if TiebaUserAPI.isLoggedIn {
      TiebaUserAPI.navigateToOwnProfile()
    } else {
      TiebaNavigator.shared.navigate(.login)
    }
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
    guard let section = Section(rawValue: section) else { return 0 }
    return section == .header ? 1 : rows(in: section).count
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    guard let section = Section(rawValue: indexPath.section) else { return UITableViewCell() }
    if section == .header { return headerCell }
    guard let cell = tableView.dequeueReusableCell(
      withIdentifier: TiebaMyLinkCell.reuseIdentifier,
      for: indexPath
    ) as? TiebaMyLinkCell else { return UITableViewCell() }
    let row = rows(in: section)[indexPath.row]
    cell.configure(title: row.title, icon: row.icon, tint: TiebaChromeTheme.current.tint)
    return cell
  }

  func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
    guard let section = Section(rawValue: indexPath.section) else { return Self.rowHeight }
    return section == .header ? UITableView.automaticDimension : Self.dynamicRowHeight
  }

  func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    switch Section(rawValue: section) {
    case .content: return "我的内容"
    case .settings: return "设置"
    case .header, nil: return nil
    }
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard let section = Section(rawValue: indexPath.section), section != .header else { return }
    handleRowPress(rows(in: section)[indexPath.row].id)
  }
}

// MARK: - 用户卡（列表第一个 Section 的唯一一行）

/// 紧凑用户卡：56pt 头像 + 昵称/简介 + 三等分等宽统计（登录态）/ 登录 CTA（未登录）。
/// 背景就是系统分组白，不铺玻璃/渐变；强调色只来自 tint（单屏唯一强调色）。
private final class TiebaMyHeaderCell: UITableViewCell {
  var onTap: (() -> Void)?

  private let avatar = TiebaForumAvatarView(size: 56)
  private let avatarBox = UIView()
  private let avatarPlaceholder = UIView()
  private let avatarPlaceholderIcon = UIImageView()
  private let nameLabel = UILabel()
  private let introLabel = UILabel()
  /// 统计行（等宽数字 + 小标签）：值 16 semibold monospacedDigit，标签 10。
  /// 等宽数字满足「计数/时间用 tabular figures」的审美收口。
  private lazy var statsRow = TiebaStatColumnsRow(
    // 值 16 semibold + tabular figures：走 TiebaSimpleText（应用内界面字号×Dynamic
    // Type）再换等宽数字，不再用裸 monoSystemFont（漏掉应用内字号倍率）。
    valueFont: TiebaFont.tabular(TiebaSimpleText.font(size: 16, weight: .semibold)),
    labelFont: TiebaSimpleText.font(size: 10, weight: .regular),
    separator: .fill(inset: 4)
  )
  /// 统计行最小高（AX 大字号下按值/标签实际行高放宽，避免行内文字被挤裁）。
  private lazy var statsRowHeight = statsRow.heightAnchor.constraint(equalToConstant: 34)
  private let loginButton = UIButton(type: .system)
  /// 横向：头像 + 文本列；纵向：该行 + 统计行 + 登录 CTA（隐藏即收起，不留白）。
  private let headerRow = UIStackView()
  private let contentStack = UIStackView()

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .secondarySystemGroupedBackground
    contentView.backgroundColor = .clear
    build()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func build() {
    nameLabel.font = TiebaSimpleText.font(size: 17, weight: .semibold)
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.numberOfLines = 0
    introLabel.font = TiebaSimpleText.font(size: 13, weight: .regular)
    introLabel.adjustsFontForContentSizeCategory = true
    introLabel.textColor = .secondaryLabel
    introLabel.numberOfLines = 0

    // 头像容器：真头像与占位图同位同尺寸，只显示一个（列表行无真图时不塌高）。
    avatar.translatesAutoresizingMaskIntoConstraints = false
    avatarPlaceholder.translatesAutoresizingMaskIntoConstraints = false
    avatarPlaceholder.backgroundColor = .secondarySystemFill
    avatarPlaceholder.layer.cornerRadius = 28
    avatarPlaceholder.clipsToBounds = true
    avatarPlaceholderIcon.image = UIImage(systemName: "person.crop.circle")
    avatarPlaceholderIcon.tintColor = .tertiaryLabel
    avatarPlaceholderIcon.contentMode = .center
    avatarPlaceholderIcon.translatesAutoresizingMaskIntoConstraints = false
    avatarPlaceholder.addSubview(avatarPlaceholderIcon)
    avatarBox.addSubview(avatar)
    avatarBox.addSubview(avatarPlaceholder)
    NSLayoutConstraint.activate([
      avatarBox.widthAnchor.constraint(equalToConstant: 56),
      avatarBox.heightAnchor.constraint(equalToConstant: 56),
      avatar.leadingAnchor.constraint(equalTo: avatarBox.leadingAnchor),
      avatar.topAnchor.constraint(equalTo: avatarBox.topAnchor),
      avatar.widthAnchor.constraint(equalToConstant: 56),
      avatar.heightAnchor.constraint(equalToConstant: 56),
      avatarPlaceholder.leadingAnchor.constraint(equalTo: avatarBox.leadingAnchor),
      avatarPlaceholder.topAnchor.constraint(equalTo: avatarBox.topAnchor),
      avatarPlaceholder.widthAnchor.constraint(equalToConstant: 56),
      avatarPlaceholder.heightAnchor.constraint(equalToConstant: 56),
      avatarPlaceholderIcon.centerXAnchor.constraint(equalTo: avatarPlaceholder.centerXAnchor),
      avatarPlaceholderIcon.centerYAnchor.constraint(equalTo: avatarPlaceholder.centerYAnchor),
    ])

    var config = UIButton.Configuration.filled()
    config.title = "立即登录"
    config.image = UIImage(systemName: "person.crop.circle.badge.checkmark")
    config.imagePadding = 6
    config.cornerStyle = .capsule
    config.baseForegroundColor = .white
    config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16)
    loginButton.configuration = config
    loginButton.addAction(UIAction { [weak self] _ in self?.onTap?() }, for: .touchUpInside)
    // M-B：登录按钮按压液态反馈（0.97 缩放；Reduce Motion / 高速滚动期由组件与闸门兜底）。
    loginButton.addTarget(
      self, action: #selector(handlePressDown(_:)), for: [.touchDown, .touchDragEnter])
    loginButton.addTarget(
      self,
      action: #selector(handlePressUp(_:)),
      for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
    )

    let textColumn = UIStackView(arrangedSubviews: [nameLabel, introLabel])
    textColumn.axis = .vertical
    textColumn.spacing = 2
    textColumn.alignment = .fill

    headerRow.axis = .horizontal
    // 文本列可折行（AX 大字号）：顶部对齐，头像贴着昵称首行，不再随文本变高居中漂移。
    headerRow.alignment = .top
    headerRow.spacing = 12
    headerRow.addArrangedSubview(avatarBox)
    headerRow.addArrangedSubview(textColumn)

    statsRowHeight.isActive = true

    contentStack.axis = .vertical
    contentStack.spacing = 4
    contentStack.alignment = .fill
    contentStack.addArrangedSubview(headerRow)
    contentStack.addArrangedSubview(statsRow)
    contentStack.addArrangedSubview(loginButton)
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(contentStack)

    let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
    contentView.addGestureRecognizer(tap)

    NSLayoutConstraint.activate([
      contentStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
      contentStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
      contentStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
      contentStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
    ])
  }

  /// - Parameters:
  ///   - stats: 统计值（已格式化），空 = 未登录（隐藏统计行、露登录 CTA）。
  func configure(
    loggedIn: Bool,
    name: String,
    intro: String,
    avatarURL: String,
    initial: String,
    stats: [String],
    tint: UIColor
  ) {
    nameLabel.text = name
    introLabel.text = intro
    avatar.isHidden = !loggedIn
    avatarPlaceholder.isHidden = loggedIn
    if loggedIn {
      avatar.configure(url: avatarURL, initial: initial)
    }
    statsRow.isHidden = stats.isEmpty
    // 统计行最小高按「值行高 + 标签行高 + 4」放宽（固定 34 只够默认字号）。
    statsRowHeight.constant = max(34, ceil(intrinsicValueHeight + 4))
    if !stats.isEmpty {
      statsRow.setColumns(
        values: stats,
        labels: ["关注", "粉丝", "帖子"],
        valueColor: .label,
        labelColor: .secondaryLabel
      )
    }
    loginButton.isHidden = loggedIn
    var config = loginButton.configuration ?? UIButton.Configuration.filled()
    config.baseBackgroundColor = tint
    loginButton.configuration = config
    accessoryType = loggedIn ? .disclosureIndicator : .none
    // 无障碍：整卡是自绘的（头像 + 昵称 + 简介 + 三列统计），合成一个可访问元素，
    // VoiceOver 一次读全；角色 = 按钮（点卡 = 进个人主页 / 登录）。
    isAccessibilityElement = true
    accessibilityTraits = .button
    if loggedIn {
      var parts = [name]
      if !intro.isEmpty { parts.append(intro) }
      if stats.count >= 3 { parts.append("关注 \(stats[0])，粉丝 \(stats[1])，帖子 \(stats[2])") }
      accessibilityLabel = parts.joined(separator: "，")
      accessibilityHint = "打开个人主页"
    } else {
      accessibilityLabel = intro.isEmpty ? name : "\(name)，\(intro)"
      accessibilityHint = "打开登录页"
    }
  }

  /// 统计行内容高度（值行高 + 2 + 标签行高），供 Dynamic Type 下放宽行高。
  var intrinsicValueHeight: CGFloat {
    let value = TiebaSimpleText.font(size: 16, weight: .semibold).lineHeight
    let label = TiebaSimpleText.font(size: 10, weight: .regular).lineHeight
    return ceil(value + 2 + label)
  }

  @objc private func handleTap() {
    onTap?()
  }

  @objc private func handlePressDown(_ control: UIControl) {
    TiebaLiquidAnimation.press(
      control, isPressed: true, animated: TiebaMotionWiring.isPressFeedbackAnimated)
  }

  @objc private func handlePressUp(_ control: UIControl) {
    TiebaLiquidAnimation.press(
      control, isPressed: false, animated: TiebaMotionWiring.isPressFeedbackAnimated)
  }
}

// MARK: - 列表行（squircle 图标 + 标题 + disclosureIndicator）

private final class TiebaMyLinkCell: UITableViewCell {
  static let reuseIdentifier = "TiebaMyLinkCell"

  private let iconContainer = UIView()
  private let iconView = UIImageView()
  private let titleLabel = UILabel()

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    accessoryType = .disclosureIndicator
    backgroundColor = .secondarySystemGroupedBackground

    // 图标底座 = 28pt squircle（micro 圆角档 6 → continuous 8，贴近系统图标底）。
    iconContainer.translatesAutoresizingMaskIntoConstraints = false
    iconContainer.layer.cornerRadius = 8
    iconContainer.layer.cornerCurve = .continuous
    iconContainer.clipsToBounds = true
    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.contentMode = .scaleAspectFit
    iconContainer.addSubview(iconView)

    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.font = TiebaSimpleText.font(size: 16, weight: .regular)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    // AX 大字号下行高已随 Dynamic Type 放宽，标题也不许单行截断。
    titleLabel.numberOfLines = 0

    contentView.addSubview(iconContainer)
    contentView.addSubview(titleLabel)
    NSLayoutConstraint.activate([
      iconContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
      iconContainer.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      iconContainer.widthAnchor.constraint(equalToConstant: 28),
      iconContainer.heightAnchor.constraint(equalToConstant: 28),
      iconView.centerXAnchor.constraint(equalTo: iconContainer.centerXAnchor),
      iconView.centerYAnchor.constraint(equalTo: iconContainer.centerYAnchor),
      iconView.widthAnchor.constraint(equalToConstant: 17),
      iconView.heightAnchor.constraint(equalToConstant: 17),
      titleLabel.leadingAnchor.constraint(equalTo: iconContainer.trailingAnchor, constant: 12),
      titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -8),
      titleLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(title: String, icon: String, tint: UIColor) {
    titleLabel.text = title
    iconView.image = UIImage(
      systemName: icon,
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
    )
    iconView.tintColor = tint
    iconContainer.backgroundColor = tint.withAlphaComponent(0.12)
  }
}
