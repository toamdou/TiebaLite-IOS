// F-F · 吧内资料卡（user_forum_info）
//
// 入口：吧内有用户头像的场景（消息中心「收到的赞」行头像等）先弹本卡，展示该用户
// 在「当前吧」的等级/经验/头衔；资料卡加载失败时降级为「直接进入主页」，不挡路。
// 入口之外保留「进主页 / 拉黑 / 复制」三个动作（F-F 要求长按菜单替代后仍保留入口）。
//
// 数据：Core/Networking/TiebaUserCardAPI.userForumInfo(forumId:portrait:)（api1）。
// 失败语义：网络/格式错误 → 错误态 + 降级按钮；portrait 为空 → 直接降级。
import UIKit

/// 打开用户主页时携带的「吧上下文」：只有带吧上下文的入口（如帖子页/收到的赞）
/// 才知道用户属于哪个吧；主页据此可选展示吧内等级。
struct TiebaForumLevelContext: Sendable, Equatable, Hashable {
  let forumId: Int64
  let forumName: String
}

/// 吧上下文与用户主页之间的窄桥：发起方 stash，主页 viewDidLoad 时 consume。
///
/// 为什么不塞进 TiebaRoute.user(uid:tab:)：路由是共享基础设施（非本任务写域），
/// 且「吧上下文」只影响主页的**可选**展示，丢掉也不影响主页本身。
@MainActor
enum TiebaUserCardBridge {
  private static var pending: (uid: String, context: TiebaForumLevelContext)?

  /// 进主页前暂存吧上下文（uid 匹配才生效，避免串页）。
  static func stashProfileContext(uid: String, context: TiebaForumLevelContext) {
    pending = (uid: uid, context: context)
  }

  /// 用户主页读取后即清空：只对紧接的一次导航生效。
  static func consumeProfileContext(matching uid: String) -> TiebaForumLevelContext? {
    guard let pending, pending.uid == uid else { return nil }
    self.pending = nil
    return pending.context
  }
}

final class TiebaUserCardViewController: UIViewController, TiebaNativeScreen {
  private let forumId: Int64
  private let forumName: String
  private let userUid: String
  private let portrait: String

  private let scrollView = UIScrollView()
  private let contentStack = UIStackView()
  private let stateView = TiebaStateContentView()
  private let statusLabel = UILabel()

  private static let avatarSize: CGFloat = 60
  private let avatarView = TiebaForumAvatarView(size: TiebaUserCardViewController.avatarSize)
  private let nameLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let roleLabel = UILabel()
  private let introLabel = UILabel()
  private var introTask: Task<Void, Never>?

  private let levelCard = UIView()
  private let levelValueLabel = UILabel()
  private let levelTitleLabel = UILabel()
  private let scoreLabel = UILabel()
  private let progressView = UIProgressView(progressViewStyle: .default)

  private lazy var statRow = TiebaStatColumnsRow(
    valueFont: TiebaSimpleText.font(
      size: 20, weight: .semibold),
    labelFont: TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.caption, weight: .regular),
    separator: .fixed(height: 0)
  )

  private let primaryButton = UIButton(type: .system)
  private let blockButton = UIButton(type: .system)
  private let copyButton = UIButton(type: .system)

  private var card: TiebaUserCardAPI.ForumUserCard?
  private var isLoading = false
  private var blocked = false
  private var statusHideWorkItem: DispatchWorkItem?
  private var loadTask: Task<Void, Never>?
  private var traitRegistration: UITraitChangeRegistration?

  init(forumId: Int64, forumName: String, uid: String, portrait: String) {
    self.forumId = forumId
    self.forumName = forumName
    self.userUid = uid
    self.portrait = portrait
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  // MARK: - TiebaNativeScreen

  var screenTitle: String? { "吧内名片" }
  var screenRightBarItems: [UIBarButtonItem]? {
    [UIBarButtonItem(title: "关闭", image: nil, target: self, action: #selector(closeTapped))]
  }

  @objc private func closeTapped() {
    dismiss(animated: true)
  }

  // MARK: - 生命周期

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaListAppearance.pageBackground
    // sheet 里外层是普通 UINavigationController，不会走宿主 chrome：就地配标题与关闭。
    navigationItem.title = "吧内名片"
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      title: "关闭",
      image: nil,
      target: self,
      action: #selector(closeTapped)
    )
    buildStaticLayout()
    syncBlockedState()
    updateBlockButton()
    applyTheme()
    // 本页是独立 sheet（不在路由壳的 live host 树里）：系统深浅切换时自己兜底重刷。
    traitRegistration = registerForTraitChanges([UITraitUserInterfaceStyle.self]) {
      (vc: TiebaUserCardViewController, _: UITraitCollection) in
      DispatchQueue.main.async { [weak vc] in vc?.applyTheme() }
    }
    load()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    syncBlockedState()
    updateBlockButton()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed
    else { return }
    loadTask?.cancel()
    loadTask = nil
    introTask?.cancel()
  }

  isolated deinit {
    introTask?.cancel()
    loadTask?.cancel()
    statusHideWorkItem?.cancel()
  }

  func screenThemeDidChange() {
    applyTheme()
  }

  private func applyTheme() {
    guard isViewLoaded else { return }
    let tint = TiebaChromeTheme.current.tint
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = tint
    TiebaDesignSystem.Surface.applyCard(to: levelCard)
    stateView.tintColor = tint
    if stateView.imageColor != nil { stateView.imageColor = tint }
    roleLabel.textColor = tint
    if !roleLabel.isHidden {
      roleLabel.backgroundColor = tint.withAlphaComponent(0.12)
    }
    levelValueLabel.textColor = tint
    progressView.progressTintColor = tint
    progressView.trackTintColor = .separator
    configureActionButton(
      primaryButton,
      title: "进主页",
      icon: "person.crop.circle",
      prominent: true
    )
    configureActionButton(
      copyButton,
      title: "复制贴吧号",
      icon: "doc.on.doc",
      prominent: false
    )
    updateBlockButton()
  }

  private func buildStaticLayout() {
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    contentStack.axis = .vertical
    contentStack.spacing = TiebaDesignSystem.Space.l
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    contentStack.isHidden = true

    stateView.isHidden = true
    stateView.onButtonPress = { [weak self] id in
      guard let self else { return }
      if id == "home" {
        self.openProfile()
      } else {
        self.load()
      }
    }
    stateView.translatesAutoresizingMaskIntoConstraints = false

    // 头部：头像 + 昵称 + 吧上下文 + 吧内身份 chip。
    let header = UIStackView()
    header.axis = .horizontal
    header.spacing = TiebaDesignSystem.Space.m
    header.alignment = .center
    avatarView.setContentHuggingPriority(.required, for: .horizontal)
    let headerText = UIStackView()
    headerText.axis = .vertical
    headerText.spacing = TiebaDesignSystem.Space.xxs
    nameLabel.font = TiebaSimpleText.font(
      size: 22,
      weight: .semibold
    )
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.numberOfLines = 0
    nameLabel.lineBreakMode = .byWordWrapping
    subtitleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta,
      weight: .regular
    )
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = .secondaryLabel
    subtitleLabel.numberOfLines = 0
    subtitleLabel.lineBreakMode = .byWordWrapping
    roleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.caption,
      weight: .semibold
    )
    roleLabel.adjustsFontForContentSizeCategory = true
    roleLabel.textColor = TiebaChromeTheme.current.tint
    roleLabel.textAlignment = .center
    roleLabel.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    roleLabel.layer.masksToBounds = true
    roleLabel.isHidden = true
    let roleRow = UIStackView(arrangedSubviews: [roleLabel, UIView()])
    roleRow.axis = .horizontal
    roleRow.spacing = TiebaDesignSystem.Space.xs
    headerText.addArrangedSubview(nameLabel)
    headerText.addArrangedSubview(subtitleLabel)
    headerText.addArrangedSubview(roleRow)
    header.addArrangedSubview(avatarView)
    header.addArrangedSubview(headerText)
    contentStack.addArrangedSubview(header)
    introLabel.font = TiebaSimpleText.font(size: 15, weight: .regular)
    introLabel.adjustsFontForContentSizeCategory = true
    introLabel.numberOfLines = 3
    introLabel.textColor = .secondaryLabel
    introLabel.isHidden = true
    contentStack.addArrangedSubview(introLabel)

    // 等级卡：Lv / 头衔 / 经验进度（无数据整卡隐藏）。主卡表面 = 16 圆角 + 细边框。
    TiebaDesignSystem.Surface.applyCard(to: levelCard)
    let levelStack = UIStackView()
    levelStack.axis = .vertical
    levelStack.spacing = TiebaDesignSystem.Space.xs
    levelStack.translatesAutoresizingMaskIntoConstraints = false
    levelCard.addSubview(levelStack)
    NSLayoutConstraint.activate([
      levelStack.leadingAnchor.constraint(
        equalTo: levelCard.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      levelStack.trailingAnchor.constraint(
        equalTo: levelCard.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      levelStack.topAnchor.constraint(
        equalTo: levelCard.topAnchor, constant: TiebaDesignSystem.Space.m),
      levelStack.bottomAnchor.constraint(
        equalTo: levelCard.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
    ])
    let levelRow = UIStackView()
    levelRow.axis = .horizontal
    levelRow.alignment = .firstBaseline
    levelRow.spacing = TiebaDesignSystem.Space.s
    levelValueLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.heading,
      weight: .bold
    )
    levelValueLabel.adjustsFontForContentSizeCategory = true
    levelValueLabel.textColor = TiebaChromeTheme.current.tint
    levelTitleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body,
      weight: .medium
    )
    levelTitleLabel.adjustsFontForContentSizeCategory = true
    levelTitleLabel.textColor = .label
    levelRow.addArrangedSubview(levelValueLabel)
    levelRow.addArrangedSubview(levelTitleLabel)
    levelRow.addArrangedSubview(UIView())
    scoreLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta,
      weight: .regular
    )
    scoreLabel.adjustsFontForContentSizeCategory = true
    scoreLabel.textColor = .secondaryLabel
    scoreLabel.numberOfLines = 0
    progressView.accessibilityLabel = "本吧经验进度"
    progressView.progressTintColor = TiebaChromeTheme.current.tint
    progressView.trackTintColor = .separator
    levelStack.addArrangedSubview(levelRow)
    levelStack.addArrangedSubview(progressView)
    levelStack.addArrangedSubview(scoreLabel)
    levelCard.isHidden = true
    contentStack.addArrangedSubview(levelCard)

    // 吧内统计三列。
    statRow.isHidden = true
    contentStack.addArrangedSubview(statRow)

    // 动作：进主页（主）/ 拉黑 / 复制。
    configureActionButton(
      primaryButton,
      title: "进主页",
      icon: "person.crop.circle",
      prominent: true
    )
    primaryButton.addAction(
      UIAction { [weak self] _ in self?.openProfile() }, for: .touchUpInside)
    configureActionButton(
      copyButton,
      title: "复制贴吧号",
      icon: "doc.on.doc",
      prominent: false
    )
    copyButton.addAction(
      UIAction { [weak self] _ in self?.copyUid() }, for: .touchUpInside)
    blockButton.addAction(
      UIAction { [weak self] _ in self?.toggleBlock() }, for: .touchUpInside)
    for button in [primaryButton, blockButton, copyButton] {
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    }
    let actions = UIStackView(arrangedSubviews: [primaryButton, blockButton, copyButton])
    actions.axis = .vertical
    actions.spacing = TiebaDesignSystem.Space.s
    contentStack.addArrangedSubview(actions)

    // 状态提示（复制成功/拉黑失败等）。
    statusLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.caption,
      weight: .regular
    )
    statusLabel.adjustsFontForContentSizeCategory = true
    statusLabel.textColor = .secondaryLabel
    statusLabel.textAlignment = .center
    statusLabel.numberOfLines = 0
    statusLabel.isHidden = true
    contentStack.addArrangedSubview(statusLabel)

    let contentCanvas = UIView()
    contentCanvas.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scrollView)
    view.addSubview(stateView)
    scrollView.addSubview(contentCanvas)
    contentCanvas.addSubview(contentStack)
    let contentFill = contentStack.widthAnchor.constraint(
      equalTo: contentCanvas.widthAnchor, constant: -TiebaDesignSystem.Space.m * 2)
    contentFill.priority = UILayoutPriority(750)
    NSLayoutConstraint.activate([
      // 左右收进安全区（横屏刘海/分屏）：避免自动 contentInset 的左右安全区再把整块
      // 内容横移/溢出；纵向仍交给自动内白（导航栏/Home Indicator）。
      scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      scrollView.topAnchor.constraint(equalTo: view.topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      contentCanvas.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
      contentCanvas.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
      contentCanvas.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
      contentCanvas.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
      contentCanvas.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
      // iPad 可读宽度：内容列最宽 700 - 2×16 居中（窄屏保持左右 16）。
      contentStack.centerXAnchor.constraint(equalTo: contentCanvas.centerXAnchor),
      contentStack.leadingAnchor.constraint(
        greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor,
        constant: TiebaDesignSystem.Space.m),
      contentStack.trailingAnchor.constraint(
        lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor,
        constant: -TiebaDesignSystem.Space.m),
      contentStack.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - TiebaDesignSystem.Space.m * 2),
      contentFill,
      contentStack.topAnchor.constraint(
        equalTo: contentCanvas.topAnchor, constant: TiebaDesignSystem.Space.m),
      contentStack.bottomAnchor.constraint(
        equalTo: contentCanvas.bottomAnchor, constant: -TiebaDesignSystem.Space.l),
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
    ])
    applyHeader()
  }

  private func configureActionButton(
    _ button: UIButton,
    title: String,
    icon: String,
    prominent: Bool
  ) {
    var configuration: UIButton.Configuration = prominent ? .borderedProminent() : .bordered()
    configuration.title = title
    configuration.image = UIImage(systemName: icon)
    configuration.imagePadding = TiebaDesignSystem.Space.xs
    configuration.cornerStyle = .fixed
    configuration.background.cornerRadius = TiebaDesignSystem.Radius.media
    configuration.baseForegroundColor = prominent ? nil : TiebaChromeTheme.current.tint
    button.configuration = configuration
    button.contentHorizontalAlignment = .center
  }

  // MARK: - 数据

  private func load() {
    guard !isLoading else { return }
    guard forumId > 0 else {
      showFailure(message: "缺少吧 ID，无法加载吧内资料")
      return
    }
    isLoading = true
    stateView.applyListState(.loading)
    stateView.isHidden = false
    contentStack.isHidden = true
    let targetForumId = forumId
    let targetPortrait = portrait
    loadTask?.cancel()
    loadTask = Task { @MainActor [weak self] in
      defer {
        self?.isLoading = false
        self?.loadTask = nil
      }
      do {
        let card = try await TiebaUserCardAPI.userForumInfo(
          forumId: targetForumId,
          portrait: targetPortrait
        )
        guard let self, !Task.isCancelled else { return }
        self.card = card
        self.render(card)
        self.stateView.isHidden = true
        self.contentStack.isHidden = false
        self.loadIntro()
      } catch {
        guard let self, !Task.isCancelled else { return }
        self.showFailure(message: TiebaErrorCopy.message(for: error))
      }
    }
  }

  private func loadIntro() {
    let uid = effectiveUid
    guard !uid.isEmpty else { return }
    introTask?.cancel()
    introTask = Task { @MainActor [weak self] in
      guard let profile = try? await TiebaProfileAPI.profile(uid: uid),
        !Task.isCancelled, let self, self.effectiveUid == uid, profile.uid == uid else { return }
      let intro = profile.intro.trimmingCharacters(in: .whitespacesAndNewlines)
      self.introLabel.text = intro
      self.introLabel.isHidden = intro.isEmpty
    }
  }

  private var displayName: String {
    if let card {
      if !card.nickName.isEmpty { return card.nickName }
      if !card.userName.isEmpty { return card.userName }
      if !card.userId.isEmpty { return card.userId }
    }
    return userUid
  }

  private var effectiveUid: String {
    if let card, !card.userId.isEmpty { return card.userId }
    return userUid
  }

  /// 以当前有效 uid 对齐本地拉黑态（资料卡加载后 uid 才确定，且别处可能已改屏蔽表）。
  private func syncBlockedState() {
    let uid = effectiveUid
    blocked = !uid.isEmpty && TiebaBlockStore.users().contains { $0.uid == uid }
  }

  private func applyHeader() {
    let rawPortrait: String
    if let cardPortrait = card?.portrait, !cardPortrait.isEmpty {
      rawPortrait = cardPortrait
    } else {
      rawPortrait = portrait
    }
    avatarView.configure(
      url: TiebaSimpleRowParser.avatarURL(rawPortrait)?.absoluteString ?? "",
      initial: String(displayName.prefix(1))
    )
    nameLabel.text = displayName
    blockButton.isHidden = effectiveUid.isEmpty || effectiveUid == TiebaBackgroundSnapshot.shared.uid
    let name = (card?.forumName.isEmpty == false ? card?.forumName : nil) ?? forumName
    subtitleLabel.text = name.isEmpty ? "吧内资料" : "\(name)吧"
    if let role = card?.roleName, !role.isEmpty {
      roleLabel.text = "  \(role)  "
      roleLabel.backgroundColor = TiebaChromeTheme.current.tint.withAlphaComponent(0.12)
      roleLabel.isHidden = false
    } else {
      roleLabel.isHidden = true
    }
  }

  private func render(_ card: TiebaUserCardAPI.ForumUserCard) {
    applyHeader()
    // 等级卡：服务端没给等级/头衔/经验 → 整卡隐藏（「无数据隐藏」）。
    let hasLevel = card.levelId > 0 || !card.levelName.isEmpty || card.currentScore > 0
    levelCard.isHidden = !hasLevel
    if hasLevel {
      let hasLevelId = card.levelId > 0
      levelValueLabel.text = hasLevelId ? "Lv.\(card.levelId)" : ""
      levelValueLabel.isHidden = !hasLevelId
      levelTitleLabel.text = card.levelName.isEmpty ? "吧等级" : card.levelName
      if card.levelUpScore > 0 {
        let progress = min(max(CGFloat(card.currentScore) / CGFloat(card.levelUpScore), 0), 1)
        progressView.progress = Float(progress)
        progressView.isHidden = false
        if let remaining = card.remainingScore {
          scoreLabel.text =
            "本吧经验 \(card.currentScore) / \(card.levelUpScore) · 距升级 \(remaining)"
        } else {
          scoreLabel.text = "本吧经验 \(card.currentScore) / \(card.levelUpScore)"
        }
      } else {
        progressView.isHidden = true
        scoreLabel.text = "本吧经验 \(card.currentScore)"
      }
    }
    // 统计三列：全 0 时隐藏（dayPostCount 当前没有对应列，别让它单独把空统计撑出来）。
    let hasStats = card.threadCount > 0 || card.signDays > 0 || card.followDays > 0
    statRow.isHidden = !hasStats
    if hasStats {
      statRow.setColumns(
        values: [
          TiebaForumFormat.count(max(card.threadCount, 0)),
          card.signDays > 0 ? TiebaForumFormat.count(card.signDays) : "-",
          card.followDays > 0 ? TiebaForumFormat.count(card.followDays) : "-",
        ],
        labels: ["发帖", "签到", "关注天"],
        valueColor: .label,
        labelColor: .secondaryLabel
      )
    }
    subtitleLabel.text = {
      let name = card.forumName.isEmpty ? forumName : card.forumName
      let prefix = name.isEmpty ? "吧内资料" : "\(name)吧"
      if card.followDays > 0 { return "\(prefix) · 关注 \(card.followDays) 天" }
      if card.daySignNo > 0 { return "\(prefix) · 今日已签到" }
      return prefix
    }()
    primaryButton.isEnabled = !effectiveUid.isEmpty
    copyButton.isEnabled = !effectiveUid.isEmpty
    syncBlockedState()
    updateBlockButton()
  }

  /// 加载失败：错误态 + 「直接进入主页」降级按钮（不挡用户去看主页）。
  private func showFailure(message: String) {
    contentStack.isHidden = true
    stateView.isHidden = false
    stateView.imageName = "person.crop.circle.badge.questionmark"
    stateView.imageColor = TiebaChromeTheme.current.tint
    stateView.text = "吧内资料加载失败"
    stateView.secondaryText = message
    stateView.showsSpinner = false
    stateView.buttons = [
      TiebaStateButton(raw: [
        "id": "retry",
        "title": "重试",
        "style": "bordered",
        "icon": "arrow.clockwise",
        "capsule": false,
      ]),
      TiebaStateButton(raw: [
        "id": "home",
        "title": "直接进入主页",
        "style": "borderedProminent",
        "icon": "person.crop.circle",
        "capsule": false,
      ]),
    ]
  }

  // MARK: - 动作

  private func openProfile() {
    let uid = effectiveUid
    guard !uid.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    dismiss(animated: true) {
      TiebaUserCardBridge.stashProfileContext(
        uid: uid,
        context: TiebaForumLevelContext(forumId: self.forumId, forumName: self.forumName)
      )
      TiebaNavigator.shared.navigate(.user(uid: uid))
    }
  }

  private func copyUid() {
    let uid = effectiveUid
    guard !uid.isEmpty else { return }
    TiebaClipboard.setString(uid)
    TiebaSceneHaptics.fire("action-success")
    showStatus("已复制贴吧号 \(uid)")
  }

  private func toggleBlock() {
    guard !userUid.isEmpty, !effectiveUid.isEmpty, effectiveUid != TiebaBackgroundSnapshot.shared.uid else { return }
    guard TiebaUserAPI.isLoggedIn else {
      let alert = UIAlertController(title: "提示", message: "请先登录后再拉黑", preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "取消", style: .cancel))
      alert.addAction(UIAlertAction(title: "去登录", style: .default) { _ in
        TiebaNavigator.shared.navigate(.login)
      })
      present(alert, animated: true)
      return
    }
    let uid = effectiveUid
    let target = !blocked
    let targetName = displayName
    blockButton.isEnabled = false
    Task { @MainActor [weak self] in
      defer { self?.blockButton.isEnabled = true }
      do {
        try await TiebaProfileAPI.setBlack(uid: uid, black: target)
        if target {
          let record = TiebaBlockedUser(
            id: "\(Int(Date().timeIntervalSince1970 * 1000))",
            uid: uid,
            username: targetName
          )
          // 服务端已生效：本地持久化失败只影响后续本地过滤，不能把结果报成操作失败。
          try? TiebaBlockStore.add(user: record)
        } else {
          try? TiebaBlockStore.removeUser(uid: uid)
        }
        guard let self else { return }
        self.blocked = target
        self.updateBlockButton()
        TiebaSceneHaptics.fire(target ? "action-success" : "toggle")
        self.showStatus(target ? "已拉黑" : "已取消拉黑")
      } catch {
        TiebaSceneHaptics.fire("action-fail")
        self?.showStatus("操作失败：\(TiebaErrorCopy.message(for: error))")
      }
    }
  }

  private func updateBlockButton() {
    var configuration = UIButton.Configuration.bordered()
    configuration.title = blocked ? "取消拉黑" : "拉黑"
    configuration.image = UIImage(systemName: blocked ? "hand.raised.slash" : "hand.raised")
    configuration.imagePadding = TiebaDesignSystem.Space.xs
    configuration.cornerStyle = .fixed
    configuration.background.cornerRadius = TiebaDesignSystem.Radius.media
    configuration.baseForegroundColor = blocked ? TiebaChromeTheme.current.tint : .systemRed
    blockButton.configuration = configuration
  }

  private func showStatus(_ text: String) {
    statusHideWorkItem?.cancel()
    statusLabel.text = text
    statusLabel.isHidden = false
    UIAccessibility.post(notification: .announcement, argument: text)
    let item = DispatchWorkItem { [weak self] in self?.statusLabel.isHidden = true }
    statusHideWorkItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: item)
  }

  // MARK: - 进入主页（供消息页等直接复用）

  /// 以 sheet 形式打开吧内资料卡（外层包 UINavigationController，方便「关闭」）。
  static func makeSheet(
    forumId: Int64,
    forumName: String,
    uid: String,
    portrait: String
  ) -> UIViewController {
    let card = TiebaUserCardViewController(
      forumId: forumId,
      forumName: forumName,
      uid: uid,
      portrait: portrait
    )
    let nav = UINavigationController(rootViewController: card)
    nav.modalPresentationStyle = .pageSheet
    if let sheet = nav.sheetPresentationController {
      sheet.detents = [.medium(), .large()]
      sheet.prefersGrabberVisible = true
    }
    return nav
  }
}
