// 账号管理：当前账号主卡（头像 60 / 用户名 20 / 真实 @handle / 当前使用中标签）+
// 账号列表（切换 / 移除确认）+ 账号操作（编辑资料 / 切换账号 / 添加账号）+
// 危险操作（退出当前账号，低饱和红）。数据与动作全走 TiebaSession。
import UIKit

final class TiebaAccountViewController: UIViewController, TiebaNativeScreen {
  private let scrollView = UIScrollView()
  private let stack = UIStackView()
  private var accounts: [TiebaAccount] = []
  private var currentUid = ""
  private var isSwitching = false
  private var switchTask: Task<Void, Never>?
  private var removeTask: Task<Void, Never>?
  private var logoutTask: Task<Void, Never>?
  private var busy: Bool { isSwitching || removeTask != nil || logoutTask != nil }

  private func setBusyMessage(_ message: String?) {
    stack.isUserInteractionEnabled = message == nil
    stack.accessibilityElementsHidden = message != nil
    navigationItem.prompt = message
    (parent as? TiebaRouteHostViewController)?.navigationItem.prompt = message
    if let message { UIAccessibility.post(notification: .announcement, argument: message) }
  }

  private func reportFailure(_ error: Error) {
    tiebaReload()
    guard viewIfLoaded?.window != nil, presentedViewController == nil else { return }
    TiebaSceneHaptics.fire("action-fail")
    let alert = UIAlertController(title: "账号操作未完成", message: TiebaErrorCopy.message(for: error), preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "好", style: .cancel))
    present(alert, animated: true)
  }
  private var appearanceObservation: TiebaPreferenceObservation?
  private var traitRegistration: UITraitChangeRegistration?

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    additionalSafeAreaInsets.bottom = TiebaDesignSystem.Space.m
    buildLayout()
    tiebaReload()
    NotificationCenter.default.addObserver(
      self, selector: #selector(sessionDidChange), name: TiebaSession.didChangeNotification, object: nil
    )
    appearanceObservation = TiebaPreferenceChange.observe(keys: [
      TiebaListAppearance.key,
      TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey, TiebaTypography.followsBodyKey,
    ]) { [weak self] in
      self?.tiebaReload()
    }
    traitRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (controller: TiebaAccountViewController, _: UITraitCollection) in
      controller.tiebaReload()
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    tiebaReload()
  }

  isolated deinit {
    switchTask?.cancel()
    removeTask?.cancel()
    logoutTask?.cancel()
  }

  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    tiebaReload()
  }

  @objc private func sessionDidChange() {
    tiebaReload()
  }

  // MARK: - 布局

  private func buildLayout() {
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.alwaysBounceVertical = true
    scrollView.keyboardDismissMode = .onDrag
    view.addSubview(scrollView)
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 0
    stack.translatesAutoresizingMaskIntoConstraints = false
    scrollView.addSubview(stack)

    NSLayoutConstraint.activate([
      scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scrollView.topAnchor.constraint(equalTo: view.topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      stack.topAnchor.constraint(
        equalTo: scrollView.contentLayoutGuide.topAnchor, constant: TiebaDesignSystem.Space.m),
      stack.bottomAnchor.constraint(
        equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -TiebaDesignSystem.Space.l),
      stack.centerXAnchor.constraint(equalTo: scrollView.safeAreaLayoutGuide.centerXAnchor),
      stack.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - TiebaDesignSystem.Space.m * 2),
      stack.leadingAnchor.constraint(
        greaterThanOrEqualTo: scrollView.safeAreaLayoutGuide.leadingAnchor,
        constant: TiebaDesignSystem.Space.m),
      stack.trailingAnchor.constraint(
        lessThanOrEqualTo: scrollView.safeAreaLayoutGuide.trailingAnchor,
        constant: -TiebaDesignSystem.Space.m),
    ])
    let fillWidth = stack.widthAnchor.constraint(
      equalTo: scrollView.safeAreaLayoutGuide.widthAnchor,
      constant: -TiebaDesignSystem.Space.m * 2)
    fillWidth.priority = UILayoutPriority(999)
    fillWidth.isActive = true
  }

  private func clearStack() {
    for view in stack.arrangedSubviews {
      stack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
  }

  private func addCard(_ card: UIView, title: String?, topSpacing: CGFloat) {
    if let previous = stack.arrangedSubviews.last {
      stack.setCustomSpacing(topSpacing, after: previous)
    }
    if let title, !title.isEmpty {
      let label = TiebaProfileSectionHeader.make(title)
      stack.addArrangedSubview(label)
      stack.setCustomSpacing(TiebaDesignSystem.Space.s, after: label)
    }
    stack.addArrangedSubview(card)
  }

  // MARK: - 数据

  private func tiebaReload() {
    guard isViewLoaded else { return }
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    accounts = TiebaSession.accounts()
    currentUid = TiebaSession.activeUid
    let current = accounts.first(where: { $0.uid == currentUid })
    let loggedIn = TiebaSession.isLoggedIn && current != nil
    clearStack()

    if loggedIn, let current {
      addCard(makeCurrentAccountCard(current), title: nil, topSpacing: 0)
    } else {
      addCard(makeLoginGuideCard(), title: nil, topSpacing: 0)
    }

    if !accounts.isEmpty {
      addCard(makeAccountListCard(), title: "已登录账号", topSpacing: TiebaDesignSystem.Space.l)
    }

    addCard(makeActionsCard(loggedIn: loggedIn), title: "账号操作", topSpacing: TiebaDesignSystem.Space.l)

    if loggedIn {
      addCard(makeDangerCard(), title: "危险操作", topSpacing: TiebaDesignSystem.Space.l)
    }
    view.setNeedsLayout()
  }

  private func makeCurrentAccountCard(_ account: TiebaAccount) -> UIView {
    let card = TiebaProfileCardView(surface: .primary)
    let content = UIStackView()
    content.axis = .vertical
    content.alignment = .fill
    content.spacing = TiebaDesignSystem.Space.ms
    content.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(content)
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(
        equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      content.trailingAnchor.constraint(
        equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      content.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),
      content.bottomAnchor.constraint(
        equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
    ])

    let avatar = TiebaForumAvatarView(size: 60)
    avatar.translatesAutoresizingMaskIntoConstraints = false
    avatar.isAccessibilityElement = false
    let displayName = account.displayName
    avatar.configure(
      url: account.portrait.isEmpty
        ? "" : TiebaSimpleRowParser.avatarURL(account.portrait)?.absoluteString ?? account.portrait,
      initial: String(displayName.prefix(2))
    )

    let nameLabel = UILabel()
    nameLabel.text = displayName
    nameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.titleLarge, weight: .semibold)
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.numberOfLines = 0
    nameLabel.lineBreakMode = .byWordWrapping

    let handleLabel = UILabel()
    let handle = account.name.trimmingCharacters(in: .whitespacesAndNewlines)
    if !handle.isEmpty {
      handleLabel.text = "@\(handle)"
    } else if !account.uid.isEmpty {
      handleLabel.text = "UID \(account.uid)"
    } else {
      handleLabel.text = nil
    }
    handleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    handleLabel.adjustsFontForContentSizeCategory = true
    handleLabel.textColor = TiebaSelectionTone.secondaryText
    handleLabel.numberOfLines = 0
    handleLabel.lineBreakMode = .byWordWrapping
    handleLabel.isHidden = handleLabel.text == nil

    let tag = TiebaProfileStatusTagView(text: "当前使用中")
    let tagRow = UIStackView(arrangedSubviews: [tag])
    tagRow.axis = .horizontal
    tagRow.alignment = .center
    tagRow.spacing = 0

    let info = UIStackView(arrangedSubviews: [nameLabel, handleLabel, tagRow])
    info.axis = .vertical
    info.alignment = .leading
    info.spacing = TiebaDesignSystem.Space.xs
    info.translatesAutoresizingMaskIntoConstraints = false

    let topRow = UIStackView(arrangedSubviews: [avatar, info])
    topRow.axis = .horizontal
    topRow.alignment = .center
    topRow.spacing = TiebaDesignSystem.Space.ms
    topRow.translatesAutoresizingMaskIntoConstraints = false
    content.addArrangedSubview(topRow)
    return card
  }

  private func makeLoginGuideCard() -> UIView {
    let card = TiebaProfileCardView(surface: .primary)
    let content = UIStackView()
    content.axis = .vertical
    content.alignment = .fill
    content.spacing = TiebaDesignSystem.Space.m
    content.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(content)
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(
        equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      content.trailingAnchor.constraint(
        equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      content.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),
      content.bottomAnchor.constraint(
        equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
    ])

    let avatar = TiebaProfileAvatarPlaceholderView(size: 60, symbol: "person.fill")
    let titleLabel = UILabel()
    titleLabel.text = "登录贴吧Lite"
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.titleLarge, weight: .semibold)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 0
    let subtitleLabel = UILabel()
    subtitleLabel.text = "同步关注贴吧、签到、收藏和个人资料"
    subtitleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = TiebaSelectionTone.secondaryText
    subtitleLabel.numberOfLines = 0

    let info = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
    info.axis = .vertical
    info.alignment = .leading
    info.spacing = TiebaDesignSystem.Space.xs
    let topRow = UIStackView(arrangedSubviews: [avatar, info])
    topRow.axis = .horizontal
    topRow.alignment = .center
    topRow.spacing = TiebaDesignSystem.Space.ms
    content.addArrangedSubview(topRow)

    let loginButton = TiebaProfileButtons.make(
      title: "登录百度账号", systemImage: nil, style: .primary)
    loginButton.addAction(
      UIAction { _ in
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.navigate(.login)
      }, for: .touchUpInside)
    content.addArrangedSubview(loginButton)
    return card
  }

  private func makeAccountListCard() -> UIView {
    let card = TiebaProfileCardView(surface: .primary)
    let rows = UIStackView()
    rows.axis = .vertical
    rows.alignment = .fill
    rows.spacing = 0
    rows.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(rows)
    NSLayoutConstraint.activate([
      rows.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      rows.trailingAnchor.constraint(equalTo: card.trailingAnchor),
      rows.topAnchor.constraint(equalTo: card.topAnchor),
      rows.bottomAnchor.constraint(equalTo: card.bottomAnchor),
    ])
    let count = accounts.count
    for (index, account) in accounts.enumerated() {
      let isCurrent = account.uid == currentUid
      let row = TiebaAccountRowView(
        account: account,
        isCurrent: isCurrent,
        showsSeparator: index < count - 1
      )
      row.onSelect = { [weak self] in
        self?.switchAccount(account)
      }
      row.onRemove = { [weak self] in
        self?.presentRemoveAlert(account)
      }
      rows.addArrangedSubview(row)
    }
    return card
  }

  private func makeActionsCard(loggedIn: Bool) -> UIView {
    let card = TiebaProfileCardView(surface: .primary)
    let rows = UIStackView()
    rows.axis = .vertical
    rows.alignment = .fill
    rows.spacing = 0
    rows.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(rows)
    NSLayoutConstraint.activate([
      rows.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      rows.trailingAnchor.constraint(equalTo: card.trailingAnchor),
      rows.topAnchor.constraint(equalTo: card.topAnchor),
      rows.bottomAnchor.constraint(equalTo: card.bottomAnchor),
    ])

    var items: [(title: String, icon: TiebaMenuIcon, action: () -> Void)] = []
    if loggedIn {
      items.append((
        "编辑个人资料", .editProfile,
        {
          TiebaSceneHaptics.fire("press")
          TiebaNavigator.shared.navigate(.editProfile)
        }
      ))
      items.append((
        "切换账号", .switchAccount,
        { [weak self] in
          TiebaSceneHaptics.fire("press")
          self?.presentSwitchAccountPicker()
        }
      ))
    }
    items.append((
      "添加账号", .addAccount,
      {
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.navigate(.login)
      }
    ))
    for (index, item) in items.enumerated() {
      let row = TiebaProfileRowControl()
      row.configure(
        title: item.title,
        icon: item.icon,
        showsChevron: item.icon != .switchAccount,
        showsSeparator: index < items.count - 1
      )
      row.onTap = item.action
      rows.addArrangedSubview(row)
    }
    return card
  }

  private func makeDangerCard() -> UIView {
    let card = TiebaProfileCardView(surface: .primary)
    let rows = UIStackView()
    rows.axis = .vertical
    rows.alignment = .fill
    rows.spacing = 0
    rows.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(rows)
    NSLayoutConstraint.activate([
      rows.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      rows.trailingAnchor.constraint(equalTo: card.trailingAnchor),
      rows.topAnchor.constraint(equalTo: card.topAnchor),
      rows.bottomAnchor.constraint(equalTo: card.bottomAnchor),
    ])
    let row = TiebaProfileRowControl()
    row.configure(
      title: "退出当前账号",
      icon: .logout,
      showsChevron: false,
      destructive: true,
      showsSeparator: false
    )
    row.onTap = { [weak self] in
      self?.presentLogoutConfirm()
    }
    rows.addArrangedSubview(row)
    return card
  }

  // MARK: - 动作

  private func switchAccount(_ account: TiebaAccount) {
    guard account.uid != currentUid, !busy else { return }
    isSwitching = true
    setBusyMessage("正在切换账号…")
    switchTask = Task { @MainActor [weak self] in
      defer {
        self?.isSwitching = false
        self?.switchTask = nil
        self?.setBusyMessage(nil)
      }
      do {
        try await TiebaSession.switchAccount(uid: account.uid)
        guard !Task.isCancelled, TiebaSession.activeUid == account.uid, self?.viewIfLoaded?.window != nil else { return }
        TiebaSceneHaptics.fire("action-success")
        UIAccessibility.post(notification: .announcement, argument: "已切换到\(account.displayName)")
      } catch {
        guard !Task.isCancelled else { return }
        self?.reportFailure(error)
        return
      }
      guard !Task.isCancelled else { return }
      self?.tiebaReload()
    }
  }

  private func presentSwitchAccountPicker() {
    let owner = currentUid
    let others = accounts.filter { $0.uid != currentUid }
    guard !others.isEmpty else {
      TiebaStatusPill.shared.show(message: "暂无可切换的其他账号", style: .info)
      return
    }
    // 统一选择 sheet：当前账号也作为选项展示并打勾（选中当前账号时 switchAccount 守卫为 no-op）。
    let options = accounts.map {
      TiebaSelectionSheetViewController.Option(id: $0.uid, title: $0.displayName)
    }
    TiebaSelectionSheetViewController.present(
      title: "切换账号",
      options: options,
      selectedId: currentUid,
      from: self
    ) { [weak self] id in
      guard let self, TiebaSession.activeUid == owner,
        let account = self.accounts.first(where: { $0.uid == id }) else { return }
      self.switchAccount(account)
    }
  }

  private func presentRemoveAlert(_ account: TiebaAccount) {
    let owner = currentUid
    let isCurrent = account.uid == currentUid
    TiebaDestructiveConfirm.present(
      title: "移除账号",
      message: isCurrent
        ? "移除当前账号「\(account.displayName)」后将退出登录。"
        : "确定要移除账号「\(account.displayName)」吗？",
      confirmTitle: "移除",
      from: self
    ) { [weak self] in
      guard TiebaSession.activeUid == owner else { return }
      self?.remove(account, isCurrent: isCurrent)
    }
  }

  private func remove(_ account: TiebaAccount, isCurrent: Bool) {
    guard !busy, (account.uid == TiebaSession.activeUid) == isCurrent else { return }
    setBusyMessage("正在移除账号…")
    removeTask = Task { @MainActor [weak self] in
      defer {
        self?.removeTask = nil
        self?.setBusyMessage(nil)
      }
      guard !Task.isCancelled, (account.uid == TiebaSession.activeUid) == isCurrent else { return }
      if isCurrent {
        do {
          _ = try await TiebaSession.logout()
          guard !Task.isCancelled else { return }
          TiebaSceneHaptics.fire("action-success")
        } catch {
          guard !Task.isCancelled else { return }
          self?.reportFailure(error)
          return
        }
      } else {
        TiebaSession.deleteAccount(uid: account.uid)
        guard !Task.isCancelled else { return }
        TiebaSceneHaptics.fire("action-success")
      }
      guard !Task.isCancelled else { return }
      self?.tiebaReload()
      UIAccessibility.post(notification: .announcement, argument: "已移除账号\(account.displayName)")
    }
  }

  private func presentLogoutConfirm() {
    let owner = currentUid
    TiebaDestructiveConfirm.present(
      title: "退出登录",
      message: "确定要退出当前账号吗？",
      confirmTitle: "退出",
      from: self
    ) { [weak self] in
      guard TiebaSession.activeUid == owner else { return }
      self?.performLogout()
    }
  }

  private func performLogout() {
    guard !busy else { return }
    setBusyMessage("正在退出账号…")
    let owner = currentUid
    logoutTask = Task { @MainActor [weak self] in
      defer {
        self?.logoutTask = nil
        self?.setBusyMessage(nil)
      }
      guard !Task.isCancelled, owner == TiebaSession.activeUid else { return }
      do {
        _ = try await TiebaSession.logout()
        guard !Task.isCancelled, self?.viewIfLoaded?.window != nil else { return }
        TiebaSceneHaptics.fire("action-success")
        UIAccessibility.post(notification: .announcement, argument: "已退出登录")
        _ = TiebaNavigator.shared.goBack()
      } catch {
        guard !Task.isCancelled else { return }
        self?.reportFailure(error)
      }
    }
  }
}

// MARK: - 账号行（头像 44 / 名字 16 / @handle 12 / 切换 / 移除 44 命中）

private final class TiebaAccountRowView: UIView {
  var onSelect: (() -> Void)?
  var onRemove: (() -> Void)?

  private let contentControl = UIControl()
  private let avatarView = TiebaForumAvatarView(size: 44)
  private let nameLabel = UILabel()
  private let handleLabel = UILabel()
  private let trailingIcon = UIImageView()
  private let removeButton = UIButton(type: .system)
  private let separator = TiebaProfileHairlineView()
  private let isCurrent: Bool

  init(account: TiebaAccount, isCurrent: Bool, showsSeparator: Bool) {
    self.isCurrent = isCurrent
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear

    contentControl.translatesAutoresizingMaskIntoConstraints = false
    contentControl.backgroundColor = .clear
    contentControl.addTarget(self, action: #selector(handleSelect), for: .touchUpInside)
    contentControl.isUserInteractionEnabled = !isCurrent
    addSubview(contentControl)

    avatarView.translatesAutoresizingMaskIntoConstraints = false
    avatarView.isAccessibilityElement = false
    let displayName = account.displayName
    avatarView.configure(
      url: account.portrait.isEmpty
        ? "" : TiebaSimpleRowParser.avatarURL(account.portrait)?.absoluteString ?? account.portrait,
      initial: String(displayName.prefix(2))
    )
    contentControl.addSubview(avatarView)

    nameLabel.text = displayName
    nameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .medium)
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.numberOfLines = 0
    nameLabel.lineBreakMode = .byWordWrapping

    let handle = account.name.trimmingCharacters(in: .whitespacesAndNewlines)
    if !handle.isEmpty {
      handleLabel.text = "@\(handle)"
    } else if !account.uid.isEmpty {
      handleLabel.text = "UID \(account.uid)"
    } else {
      handleLabel.text = nil
    }
    handleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular)
    handleLabel.adjustsFontForContentSizeCategory = true
    handleLabel.textColor = TiebaSelectionTone.secondaryText
    handleLabel.numberOfLines = 0
    handleLabel.lineBreakMode = .byWordWrapping
    handleLabel.isHidden = handleLabel.text == nil

    let textStack = UIStackView(arrangedSubviews: [nameLabel, handleLabel])
    textStack.axis = .vertical
    textStack.alignment = .leading
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.translatesAutoresizingMaskIntoConstraints = false
    contentControl.addSubview(textStack)

    trailingIcon.translatesAutoresizingMaskIntoConstraints = false
    trailingIcon.contentMode = .center
    trailingIcon.tintColor = isCurrent
      ? TiebaChromeTheme.current.tintForeground(on: TiebaChromeTheme.current.surface(.primary))
      : TiebaSelectionTone.tertiaryText
    trailingIcon.image = UIImage(
      systemName: isCurrent ? "checkmark.circle.fill" : "arrow.left.arrow.right",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
    trailingIcon.isUserInteractionEnabled = false
    contentControl.addSubview(trailingIcon)

    var config = UIButton.Configuration.plain()
    config.title = "移除"
    config.baseForegroundColor = TiebaDangerTone.foreground
    config.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.ms,
      leading: TiebaDesignSystem.Space.s,
      bottom: TiebaDesignSystem.Space.ms,
      trailing: TiebaDesignSystem.Space.s
    )
    let font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .semibold)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var out = incoming
      out.font = font
      return out
    }
    removeButton.configuration = config
    removeButton.isPointerInteractionEnabled = true
    removeButton.translatesAutoresizingMaskIntoConstraints = false
    removeButton.accessibilityLabel = "移除\(displayName)的账号"
    removeButton.addTarget(self, action: #selector(handleRemove), for: .touchUpInside)
    addSubview(removeButton)

    separator.isHidden = !showsSeparator
    addSubview(separator)

    NSLayoutConstraint.activate([
      contentControl.leadingAnchor.constraint(equalTo: leadingAnchor),
      contentControl.topAnchor.constraint(equalTo: topAnchor),
      contentControl.bottomAnchor.constraint(equalTo: bottomAnchor),
      contentControl.heightAnchor.constraint(greaterThanOrEqualToConstant: 64),
      contentControl.trailingAnchor.constraint(
        lessThanOrEqualTo: removeButton.leadingAnchor, constant: -TiebaDesignSystem.Space.xs),

      avatarView.leadingAnchor.constraint(
        equalTo: contentControl.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      avatarView.centerYAnchor.constraint(equalTo: contentControl.centerYAnchor),
      avatarView.topAnchor.constraint(
        greaterThanOrEqualTo: contentControl.topAnchor, constant: TiebaDesignSystem.Space.s),
      avatarView.bottomAnchor.constraint(
        lessThanOrEqualTo: contentControl.bottomAnchor, constant: -TiebaDesignSystem.Space.s),

      textStack.leadingAnchor.constraint(
        equalTo: avatarView.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.trailingAnchor.constraint(
        lessThanOrEqualTo: trailingIcon.leadingAnchor, constant: -TiebaDesignSystem.Space.s),
      textStack.centerYAnchor.constraint(equalTo: contentControl.centerYAnchor),
      textStack.topAnchor.constraint(
        greaterThanOrEqualTo: contentControl.topAnchor, constant: TiebaDesignSystem.Space.s),
      textStack.bottomAnchor.constraint(
        lessThanOrEqualTo: contentControl.bottomAnchor, constant: -TiebaDesignSystem.Space.s),

      trailingIcon.trailingAnchor.constraint(
        equalTo: contentControl.trailingAnchor, constant: -TiebaDesignSystem.Space.xs),
      trailingIcon.centerYAnchor.constraint(equalTo: contentControl.centerYAnchor),
      trailingIcon.widthAnchor.constraint(equalToConstant: 18),
      trailingIcon.heightAnchor.constraint(equalToConstant: 20),

      removeButton.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.xs),
      removeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
      removeButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      removeButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),

      separator.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m + 44 + TiebaDesignSystem.Space.ms),
      separator.trailingAnchor.constraint(equalTo: trailingAnchor),
      separator.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    contentControl.isAccessibilityElement = true
    if isCurrent {
      contentControl.accessibilityTraits = [.staticText, .selected]
      contentControl.accessibilityLabel = "当前账号 \(displayName)"
      contentControl.accessibilityValue = "当前使用中"
    } else {
      contentControl.accessibilityTraits = .button
      contentControl.accessibilityLabel = "切换到 \(displayName)"
      contentControl.accessibilityHint = "点击切换账号"
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  @objc private func handleSelect() {
    guard !isCurrent else { return }
    onSelect?()
  }

  @objc private func handleRemove() {
    onRemove?()
  }
}
