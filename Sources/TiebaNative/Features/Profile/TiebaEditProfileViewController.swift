// 编辑资料：顶部实时预览（头像 88 / 昵称 / 简介）+ 统一 10 圆角细边输入容器
// （昵称 / 性别 / 个人简介）+ 底部固定单一保存主按钮。
//
// 保留全部既有数据逻辑：头像相册选择 + 压缩上传 / 失败就地重试 / 换一张图 /
// 资料每 uid 只拉一次 / 失败说明 + 重试 / 资料未加载确认 / 保存后
// TiebaSession.refreshProfile 回填 / uid + seq 代际与离屏取消 / 键盘避让 / 未登录态。
import UIKit

final class TiebaEditProfileViewController: UIViewController, TiebaNativeScreen,
  UITextFieldDelegate, UITextViewDelegate
{
  private static let sexOptions: [(value: Int, title: String)] = [
    (0, "保密"), (1, "男"), (2, "女"),
  ]
  private static let avatarSize: CGFloat = 88
  private static let maxNickLength = 30
  private static let maxIntroLength = 200

  private var protectsDraft = false
  private var previousPopEnabled: Bool?

  private func protectInteractivePop(_ protect: Bool) {
    guard let gesture = navigationController?.interactivePopGestureRecognizer else { return }
    if protect, previousPopEnabled == nil, viewIfLoaded?.window != nil {
      previousPopEnabled = gesture.isEnabled
      gesture.isEnabled = false
    } else if !protect, let previousPopEnabled {
      gesture.isEnabled = previousPopEnabled
      self.previousPopEnabled = nil
    }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    protectInteractivePop(protectsDraft)
  }

  override func viewWillDisappear(_ animated: Bool) {
    protectInteractivePop(false)
    super.viewWillDisappear(animated)
  }
  private lazy var cancelItem = UIBarButtonItem(
    title: "取消", style: .plain, target: self, action: #selector(cancelEditing))
  var screenLeftBarItems: [UIBarButtonItem]? { protectsDraft ? [cancelItem] : nil }

  override var keyCommands: [UIKeyCommand]? {
    guard presentedViewController == nil else { return super.keyCommands }
    var commands = [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escapeEditing))]
    if isViewLoaded, saveButton.isEnabled {
      let save = UIKeyCommand(input: "s", modifierFlags: .command, action: #selector(handleSaveTap))
      save.discoverabilityTitle = "保存个人资料"
      commands.append(save)
    }
    return commands
  }

  @objc private func escapeEditing() {
    guard presentedViewController == nil else { return }
    if nickField.isFirstResponder || introView.isFirstResponder { view.endEditing(true) }
    else { cancelEditing() }
  }

  override func accessibilityPerformEscape() -> Bool {
    guard presentedViewController == nil else { return false }
    escapeEditing()
    return true
  }

  @objc private func cancelEditing() {
    guard presentedViewController == nil, !saving, !uploading else { return }
    guard protectsDraft else { _ = TiebaNavigator.shared.goBack(); return }
    let target = uid
    TiebaDestructiveConfirm.present(
      title: "舍弃未保存的资料？", message: "已上传的头像不会撤回。", confirmTitle: "舍弃修改", from: self
    ) { [weak self] in
      guard let self, self.uid == target, self.viewIfLoaded?.window != nil else { return }
      _ = TiebaNavigator.shared.goBack()
    }
  }

  private let scrollView = UIScrollView()
  private let contentStack = UIStackView()
  private let loggedOutView = TiebaProfileEmptyStateView()
  private let bottomBar = UIView()
  private let saveButton = TiebaProfilePressButton(type: .system)

  // 预览
  private let previewCard = TiebaProfileCardView(surface: .primary)
  private let previewAvatar = TiebaForumAvatarView(size: TiebaEditProfileViewController.avatarSize)
  private let previewNameLabel = UILabel()
  private let previewIntroLabel = UILabel()
  private let avatarActionButton = TiebaProfilePressButton(type: .system)
  private let avatarErrorLabel = UILabel()
  private let repickButton = TiebaProfilePressButton(type: .system)
  private let avatarActionHolder = UIView()
  private let avatarFailureStack = UIStackView()

  // 输入容器
  private let inputSurface = TiebaEditInputSurfaceView()
  private let nickField = UITextField()
  private let introView = UITextView()
  private lazy var introHeight = introView.heightAnchor.constraint(equalToConstant: 84)
  private let introPlaceholder = UILabel()
  private let introCountLabel = UILabel()
  private let introCountRow = UIStackView()
  private var sexButtons: [UIButton] = []
  private let nickLabel = UILabel()
  private let sexLabel = UILabel()
  private let introLabel = UILabel()

  // 状态展示
  private let loadingRow = UIStackView()
  private let loadingIndicator = UIActivityIndicatorView(style: .medium)
  private let loadingLabel = UILabel()
  private let profileErrorCard = TiebaProfileCardView(surface: .secondary)
  private let profileErrorLabel = UILabel()
  private let profileRetryButton = TiebaProfilePressButton(type: .system)

  private var sessionObserver: TiebaPreferenceObservation?
  private var appearanceObservation: TiebaPreferenceObservation?
  private var contentSizeRegistration: UITraitChangeRegistration?

  private var observedLoggedIn = false
  private var observedUid = ""
  private var uid = ""
  private var portrait = ""

  private var nickName = ""
  private var intro = ""
  private var sex = 0

  private var nickEditedByUser = false
  private var introEditedByUser = false
  private var composingNick = false
  private var composingIntro = false
  private var sexEditedByUser = false

  private var fetchedUid = ""
  private var failedUid = ""
  /// 拉取失败的原因。失败后本页的简介/性别停在初始默认值，静默保存会把默认值写回服务端，
  /// 所以失败必须在页面上可见。
  private var failedProfileReason = ""
  private var loading = false
  private var saving = false
  private var uploading = false
  /// 上传失败的那张图 + 失败原因：非空 = 错误挂在头像区上就地重试。
  private var failedPortrait: (uri: String, reason: String)?

  private var fetched = false
  private var loadTask: Task<Void, Never>?
  private var saveTask: Task<Void, Never>?
  private var uploadTask: Task<Void, Never>?
  /// 任务代际：取消旧任务后立刻发起新任务（切号）时，旧任务的 defer 不得清掉新任务状态。
  private var profileLoadSeq = 0
  private var saveSeq = 0
  private var uploadSeq = 0

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    additionalSafeAreaInsets.bottom = TiebaDesignSystem.Space.m
    buildViews()
    applyTypography()
    tiebaRefreshUI()
    let sessionToken = NotificationCenter.default.addObserver(
      forName: TiebaSession.didChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.handleSessionChange() }
    }
    sessionObserver = TiebaPreferenceObservation(observer: sessionToken)
    appearanceObservation = TiebaPreferenceChange.observe(keys: [
      TiebaListAppearance.key,
      TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey, TiebaTypography.followsBodyKey,
    ]) { [weak self] in
      self?.applyTypography()
      self?.tiebaRefreshUI()
    }
    contentSizeRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (controller: TiebaEditProfileViewController, _: UITraitCollection) in
      controller.applyTypography()
      controller.tiebaRefreshUI()
    }
    let center = NotificationCenter.default
    center.addObserver(
      self,
      selector: #selector(handleKeyboardFrameChange(_:)),
      name: UIResponder.keyboardWillChangeFrameNotification,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(handleKeyboardWillHide(_:)),
      name: UIResponder.keyboardWillHideNotification,
      object: nil
    )
    loadAccount()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    if TiebaSession.isLoggedIn != observedLoggedIn {
      loadAccount()
      return
    }
    if !fetched, !loading { loadProfile() }
  }

  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    bottomBar.backgroundColor = TiebaChromeTheme.current.groupedBackground
    inputSurface.applyTheme()
    loggedOutView.applyTheme()
    tiebaRefreshUI()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed
    else { return }
    profileLoadSeq += 1
    saveSeq += 1
    uploadSeq += 1
    loadTask?.cancel()
    loadTask = nil
    saveTask?.cancel()
    saveTask = nil
    uploadTask?.cancel()
    uploadTask = nil
  }

  isolated deinit {
    loadTask?.cancel()
    saveTask?.cancel()
    uploadTask?.cancel()
  }

  // MARK: - 视图装配

  private func buildViews() {
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.alwaysBounceVertical = true
    scrollView.keyboardDismissMode = .interactive
    scrollView.contentInsetAdjustmentBehavior = .never
    view.addSubview(scrollView)

    contentStack.axis = .vertical
    contentStack.alignment = .fill
    contentStack.spacing = TiebaDesignSystem.Space.ms
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    scrollView.addSubview(contentStack)

    NSLayoutConstraint.activate([
      scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),

      contentStack.topAnchor.constraint(
        equalTo: scrollView.contentLayoutGuide.topAnchor, constant: TiebaDesignSystem.Space.m),
      contentStack.bottomAnchor.constraint(
        equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -TiebaDesignSystem.Space.l),
      contentStack.centerXAnchor.constraint(equalTo: scrollView.safeAreaLayoutGuide.centerXAnchor),
      contentStack.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - TiebaDesignSystem.Space.m * 2),
      contentStack.leadingAnchor.constraint(
        greaterThanOrEqualTo: scrollView.safeAreaLayoutGuide.leadingAnchor,
        constant: TiebaDesignSystem.Space.m),
      contentStack.trailingAnchor.constraint(
        lessThanOrEqualTo: scrollView.safeAreaLayoutGuide.trailingAnchor,
        constant: -TiebaDesignSystem.Space.m),
    ])
    let fillWidth = contentStack.widthAnchor.constraint(
      equalTo: scrollView.safeAreaLayoutGuide.widthAnchor,
      constant: -TiebaDesignSystem.Space.m * 2)
    fillWidth.priority = UILayoutPriority(999)
    fillWidth.isActive = true

    // 底部保存栏
    bottomBar.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(bottomBar)
    let bottomHairline = TiebaProfileHairlineView()
    bottomBar.addSubview(bottomHairline)
    saveButton.translatesAutoresizingMaskIntoConstraints = false
    saveButton.addTarget(self, action: #selector(handleSaveTap), for: .primaryActionTriggered)
    saveButton.isPointerInteractionEnabled = true
    bottomBar.addSubview(saveButton)
    NSLayoutConstraint.activate([
      bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      bottomBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

      bottomHairline.topAnchor.constraint(equalTo: bottomBar.topAnchor),
      bottomHairline.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor),
      bottomHairline.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor),

      saveButton.topAnchor.constraint(
        equalTo: bottomBar.topAnchor, constant: TiebaDesignSystem.Space.ms),
      saveButton.bottomAnchor.constraint(
        equalTo: bottomBar.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      saveButton.centerXAnchor.constraint(equalTo: bottomBar.centerXAnchor),
      saveButton.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - TiebaDesignSystem.Space.m * 2),
      saveButton.leadingAnchor.constraint(
        greaterThanOrEqualTo: bottomBar.safeAreaLayoutGuide.leadingAnchor,
        constant: TiebaDesignSystem.Space.m),
      saveButton.trailingAnchor.constraint(
        lessThanOrEqualTo: bottomBar.safeAreaLayoutGuide.trailingAnchor,
        constant: -TiebaDesignSystem.Space.m),
      saveButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),

      scrollView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),
    ])
    let saveFill = saveButton.widthAnchor.constraint(
      equalTo: bottomBar.safeAreaLayoutGuide.widthAnchor,
      constant: -TiebaDesignSystem.Space.m * 2)
    saveFill.priority = UILayoutPriority(999)
    saveFill.isActive = true

    // 未登录引导
    loggedOutView.isHidden = true
    view.addSubview(loggedOutView)
    NSLayoutConstraint.activate([
      loggedOutView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      loggedOutView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      loggedOutView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      loggedOutView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
    ])
    loggedOutView.configure(
      icon: "person.crop.circle",
      title: "登录贴吧Lite",
      subtitle: "登录后可编辑个人资料",
      buttonTitle: "登录百度账号",
      buttonStyle: .primary
    ) { [weak self] in
      self?.view.endEditing(true)
      TiebaNavigator.shared.navigate(.login)
      _ = self
    }

    buildPreviewCard()
    buildInputSurface()
    buildStatusViews()
    contentStack.addArrangedSubview(previewCard)
    contentStack.addArrangedSubview(inputSurface)
    contentStack.addArrangedSubview(loadingRow)
    contentStack.addArrangedSubview(profileErrorCard)
  }

  private func buildPreviewCard() {
    let stack = UIStackView()
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = TiebaDesignSystem.Space.s
    stack.translatesAutoresizingMaskIntoConstraints = false
    previewCard.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(
        equalTo: previewCard.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      stack.trailingAnchor.constraint(
        equalTo: previewCard.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      stack.topAnchor.constraint(equalTo: previewCard.topAnchor, constant: TiebaDesignSystem.Space.m),
      stack.bottomAnchor.constraint(
        equalTo: previewCard.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
    ])

    previewAvatar.translatesAutoresizingMaskIntoConstraints = false
    previewAvatar.isAccessibilityElement = false
    let avatarHolder = UIView()
    avatarHolder.translatesAutoresizingMaskIntoConstraints = false
    avatarHolder.addSubview(previewAvatar)
    NSLayoutConstraint.activate([
      previewAvatar.centerXAnchor.constraint(equalTo: avatarHolder.centerXAnchor),
      previewAvatar.topAnchor.constraint(equalTo: avatarHolder.topAnchor),
      previewAvatar.bottomAnchor.constraint(equalTo: avatarHolder.bottomAnchor),
      previewAvatar.leadingAnchor.constraint(greaterThanOrEqualTo: avatarHolder.leadingAnchor),
      previewAvatar.trailingAnchor.constraint(lessThanOrEqualTo: avatarHolder.trailingAnchor),
    ])
    stack.addArrangedSubview(avatarHolder)
    stack.setCustomSpacing(TiebaDesignSystem.Space.ms, after: avatarHolder)

    previewNameLabel.textAlignment = .center
    previewNameLabel.adjustsFontForContentSizeCategory = true
    previewNameLabel.numberOfLines = 0
    previewNameLabel.lineBreakMode = .byWordWrapping
    previewNameLabel.textColor = .label
    stack.addArrangedSubview(previewNameLabel)

    previewIntroLabel.textAlignment = .center
    previewIntroLabel.adjustsFontForContentSizeCategory = true
    previewIntroLabel.numberOfLines = 2
    previewIntroLabel.lineBreakMode = .byTruncatingTail
    previewIntroLabel.textColor = TiebaSelectionTone.secondaryText
    stack.addArrangedSubview(previewIntroLabel)

    avatarActionButton.translatesAutoresizingMaskIntoConstraints = false
    avatarActionButton.addTarget(self, action: #selector(handleAvatarTap), for: .touchUpInside)
    avatarActionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    avatarActionHolder.translatesAutoresizingMaskIntoConstraints = false
    avatarActionHolder.addSubview(avatarActionButton)
    NSLayoutConstraint.activate([
      avatarActionButton.centerXAnchor.constraint(equalTo: avatarActionHolder.centerXAnchor),
      avatarActionButton.topAnchor.constraint(equalTo: avatarActionHolder.topAnchor, constant: 4),
      avatarActionButton.bottomAnchor.constraint(equalTo: avatarActionHolder.bottomAnchor),
      avatarActionButton.leadingAnchor.constraint(
        greaterThanOrEqualTo: avatarActionHolder.leadingAnchor),
      avatarActionButton.trailingAnchor.constraint(
        lessThanOrEqualTo: avatarActionHolder.trailingAnchor),
    ])
    stack.addArrangedSubview(avatarActionHolder)
    stack.setCustomSpacing(TiebaDesignSystem.Space.s, after: avatarActionHolder)

    avatarFailureStack.axis = .vertical
    avatarFailureStack.alignment = .center
    avatarFailureStack.spacing = TiebaDesignSystem.Space.xs
    avatarFailureStack.addArrangedSubview(avatarErrorLabel)
    repickButton.translatesAutoresizingMaskIntoConstraints = false
    repickButton.addTarget(self, action: #selector(handleRepickTap), for: .touchUpInside)
    repickButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    avatarFailureStack.addArrangedSubview(repickButton)
    stack.addArrangedSubview(avatarFailureStack)

    avatarErrorLabel.textAlignment = .center
    avatarErrorLabel.numberOfLines = 0
    avatarErrorLabel.lineBreakMode = .byWordWrapping
    avatarErrorLabel.textColor = TiebaDangerTone.foreground
  }

  private func buildInputSurface() {
    let stack = UIStackView()
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 0
    stack.translatesAutoresizingMaskIntoConstraints = false
    inputSurface.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: inputSurface.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: inputSurface.trailingAnchor),
      stack.topAnchor.constraint(equalTo: inputSurface.topAnchor),
      stack.bottomAnchor.constraint(equalTo: inputSurface.bottomAnchor),
    ])

    // 昵称行
    nickLabel.adjustsFontForContentSizeCategory = true
    nickLabel.textColor = .label
    nickLabel.numberOfLines = 0
    nickLabel.setContentHuggingPriority(.required, for: .horizontal)
    nickLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    nickField.translatesAutoresizingMaskIntoConstraints = false
    nickField.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    nickField.adjustsFontForContentSizeCategory = true
    nickField.textColor = .label
    nickField.tintColor = TiebaChromeTheme.current.tint
    nickField.placeholder = "请输入昵称"
    nickField.delegate = self
    nickField.returnKeyType = .done
    nickField.clearButtonMode = .whileEditing
    nickField.accessibilityLabel = "昵称"
    nickField.addTarget(self, action: #selector(handleNickChanged), for: .editingChanged)
    let nickRow = UIView()
    nickRow.translatesAutoresizingMaskIntoConstraints = false
    nickRow.addSubview(nickLabel)
    nickRow.addSubview(nickField)
    NSLayoutConstraint.activate([
      nickLabel.leadingAnchor.constraint(
        equalTo: nickRow.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      nickLabel.topAnchor.constraint(
        greaterThanOrEqualTo: nickRow.topAnchor, constant: TiebaDesignSystem.Space.m),
      nickLabel.bottomAnchor.constraint(
        lessThanOrEqualTo: nickRow.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
      nickLabel.centerYAnchor.constraint(equalTo: nickRow.centerYAnchor),
      nickLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 56),
      nickField.leadingAnchor.constraint(
        equalTo: nickLabel.trailingAnchor, constant: TiebaDesignSystem.Space.m),
      nickField.trailingAnchor.constraint(
        equalTo: nickRow.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      nickField.topAnchor.constraint(equalTo: nickRow.topAnchor, constant: TiebaDesignSystem.Space.s),
      nickField.bottomAnchor.constraint(
        equalTo: nickRow.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      nickRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
    ])
    stack.addArrangedSubview(nickRow)
    let line1 = wrapInsetHairline()
    stack.addArrangedSubview(line1)

    // 性别行
    sexLabel.adjustsFontForContentSizeCategory = true
    sexLabel.textColor = .label
    sexLabel.numberOfLines = 0
    sexLabel.setContentHuggingPriority(.required, for: .horizontal)
    sexLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    let sexStack = UIStackView()
    sexStack.axis = .horizontal
    sexStack.alignment = .center
    sexStack.spacing = TiebaDesignSystem.Space.s
    sexStack.translatesAutoresizingMaskIntoConstraints = false
    sexStack.distribution = .fillEqually
    sexButtons = Self.sexOptions.map { option in
      let button = UIButton(type: .system)
      button.translatesAutoresizingMaskIntoConstraints = false
      button.tag = option.value
      button.setTitle(option.title, for: .normal)
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
      button.addTarget(self, action: #selector(handleSexTap(_:)), for: .touchUpInside)
      sexStack.addArrangedSubview(button)
      return button
    }
    let sexRow = UIView()
    sexRow.translatesAutoresizingMaskIntoConstraints = false
    sexRow.addSubview(sexLabel)
    sexRow.addSubview(sexStack)
    NSLayoutConstraint.activate([
      sexLabel.leadingAnchor.constraint(
        equalTo: sexRow.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      sexLabel.centerYAnchor.constraint(equalTo: sexRow.centerYAnchor),
      sexLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 56),
      sexLabel.topAnchor.constraint(
        greaterThanOrEqualTo: sexRow.topAnchor, constant: TiebaDesignSystem.Space.ms),
      sexLabel.bottomAnchor.constraint(
        lessThanOrEqualTo: sexRow.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      sexStack.leadingAnchor.constraint(
        equalTo: sexLabel.trailingAnchor, constant: TiebaDesignSystem.Space.m),
      sexStack.trailingAnchor.constraint(
        equalTo: sexRow.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      sexStack.topAnchor.constraint(equalTo: sexRow.topAnchor, constant: TiebaDesignSystem.Space.s),
      sexStack.bottomAnchor.constraint(
        equalTo: sexRow.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      sexRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
    ])
    stack.addArrangedSubview(sexRow)
    let line2 = wrapInsetHairline()
    stack.addArrangedSubview(line2)

    // 简介行
    introLabel.adjustsFontForContentSizeCategory = true
    introLabel.textColor = .label
    introLabel.numberOfLines = 0
    introCountLabel.textAlignment = .right
    introCountLabel.adjustsFontForContentSizeCategory = true
    introCountLabel.textColor = TiebaSelectionTone.tertiaryText
    introCountLabel.setContentHuggingPriority(.required, for: .horizontal)
    introLabel.setContentHuggingPriority(.required, for: .horizontal)
    introCountRow.axis = .horizontal
    introCountRow.alignment = .center
    introCountRow.spacing = TiebaDesignSystem.Space.s
    introCountRow.addArrangedSubview(introLabel)
    introCountRow.addArrangedSubview(introCountLabel)
    introCountRow.translatesAutoresizingMaskIntoConstraints = false

    introView.translatesAutoresizingMaskIntoConstraints = false
    introView.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    introView.adjustsFontForContentSizeCategory = true
    introView.textColor = .label
    introView.tintColor = TiebaChromeTheme.current.tint
    introView.backgroundColor = .clear
    introView.isScrollEnabled = false
    introView.textContainerInset = .zero
    introView.textContainer.lineFragmentPadding = 0
    introView.delegate = self
    introView.accessibilityLabel = "个人简介"
    introHeight.isActive = true

    introPlaceholder.translatesAutoresizingMaskIntoConstraints = false
    introPlaceholder.text = "介绍一下自己"
    introPlaceholder.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    introPlaceholder.adjustsFontForContentSizeCategory = true
    introPlaceholder.textColor = TiebaSelectionTone.tertiaryText
    introPlaceholder.isUserInteractionEnabled = false
    introPlaceholder.isAccessibilityElement = false

    let introRow = UIView()
    introRow.translatesAutoresizingMaskIntoConstraints = false
    introRow.addSubview(introCountRow)
    introRow.addSubview(introView)
    introRow.addSubview(introPlaceholder)
    NSLayoutConstraint.activate([
      introCountRow.leadingAnchor.constraint(
        equalTo: introRow.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      introCountRow.trailingAnchor.constraint(
        equalTo: introRow.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      introCountRow.topAnchor.constraint(
        equalTo: introRow.topAnchor, constant: TiebaDesignSystem.Space.ms),

      introView.leadingAnchor.constraint(
        equalTo: introRow.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      introView.trailingAnchor.constraint(
        equalTo: introRow.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      introView.topAnchor.constraint(
        equalTo: introCountRow.bottomAnchor, constant: TiebaDesignSystem.Space.s),
      introView.bottomAnchor.constraint(
        equalTo: introRow.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
      introView.heightAnchor.constraint(greaterThanOrEqualToConstant: 84),

      introPlaceholder.leadingAnchor.constraint(equalTo: introView.leadingAnchor),
      introPlaceholder.topAnchor.constraint(equalTo: introView.topAnchor),
      introPlaceholder.trailingAnchor.constraint(lessThanOrEqualTo: introView.trailingAnchor),
    ])
    stack.addArrangedSubview(introRow)
  }

  private func wrapInsetHairline() -> UIView {
    let wrapper = UIView()
    wrapper.translatesAutoresizingMaskIntoConstraints = false
    let line = TiebaProfileHairlineView()
    wrapper.addSubview(line)
    NSLayoutConstraint.activate([
      line.leadingAnchor.constraint(
        equalTo: wrapper.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      line.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
      line.topAnchor.constraint(equalTo: wrapper.topAnchor),
      line.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
    ])
    return wrapper
  }

  private func buildStatusViews() {
    loadingRow.axis = .horizontal
    loadingRow.alignment = .center
    loadingRow.spacing = TiebaDesignSystem.Space.s
    loadingRow.translatesAutoresizingMaskIntoConstraints = false
    loadingIndicator.translatesAutoresizingMaskIntoConstraints = false
    loadingIndicator.hidesWhenStopped = true
    loadingIndicator.color = TiebaSelectionTone.secondaryText
    loadingLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    loadingLabel.adjustsFontForContentSizeCategory = true
    loadingLabel.textColor = TiebaSelectionTone.secondaryText
    loadingLabel.text = "正在同步资料…"
    loadingLabel.numberOfLines = 0
    loadingRow.addArrangedSubview(loadingIndicator)
    loadingRow.addArrangedSubview(loadingLabel)
    let loadingIconHolder = UIView()
    loadingIconHolder.translatesAutoresizingMaskIntoConstraints = false
    loadingIndicator.removeFromSuperview()
    loadingIconHolder.addSubview(loadingIndicator)
    NSLayoutConstraint.activate([
      loadingIndicator.centerXAnchor.constraint(equalTo: loadingIconHolder.centerXAnchor),
      loadingIndicator.centerYAnchor.constraint(equalTo: loadingIconHolder.centerYAnchor),
      loadingIndicator.widthAnchor.constraint(equalToConstant: 20),
      loadingIndicator.heightAnchor.constraint(equalToConstant: 20),
      loadingIconHolder.widthAnchor.constraint(equalToConstant: 20),
      loadingIconHolder.heightAnchor.constraint(equalToConstant: 20),
    ])
    loadingRow.insertArrangedSubview(loadingIconHolder, at: 0)

    profileErrorLabel.numberOfLines = 0
    profileErrorLabel.lineBreakMode = .byWordWrapping
    profileErrorLabel.adjustsFontForContentSizeCategory = true
    profileErrorLabel.textColor = TiebaSelectionTone.secondaryText
    profileRetryButton.translatesAutoresizingMaskIntoConstraints = false
    profileRetryButton.addTarget(self, action: #selector(handleRetryProfileTap), for: .touchUpInside)
    profileRetryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    let errorStack = UIStackView(arrangedSubviews: [profileErrorLabel, profileRetryButton])
    errorStack.axis = .vertical
    errorStack.alignment = .leading
    errorStack.spacing = TiebaDesignSystem.Space.ms
    errorStack.translatesAutoresizingMaskIntoConstraints = false
    profileErrorCard.addSubview(errorStack)
    NSLayoutConstraint.activate([
      errorStack.leadingAnchor.constraint(
        equalTo: profileErrorCard.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      errorStack.trailingAnchor.constraint(
        equalTo: profileErrorCard.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      errorStack.topAnchor.constraint(
        equalTo: profileErrorCard.topAnchor, constant: TiebaDesignSystem.Space.m),
      errorStack.bottomAnchor.constraint(
        equalTo: profileErrorCard.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
    ])
  }

  // MARK: - 字体 / 主题

  private func applyTypography() {
    previewNameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.titleLarge, weight: .semibold)
    previewIntroLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    nickLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    sexLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    introLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    introCountLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular)
    nickField.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    introView.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    introPlaceholder.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    loadingLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    profileErrorLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    avatarErrorLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    nickLabel.text = "昵称"
    sexLabel.text = "性别"
    introLabel.text = "个人简介"
  }

  // MARK: - 数据

  private func loadAccount() {
    let loggedIn = TiebaSession.isLoggedIn
    let account = loggedIn ? TiebaSession.currentAccount() : nil
    observedLoggedIn = loggedIn
    observedUid = account?.uid ?? ""
    guard let account else {
      showLoggedOutState()
      return
    }
    loggedOutView.isHidden = true
    scrollView.isHidden = false
    bottomBar.isHidden = false
    if account.uid != uid {
      view.endEditing(true)
      profileLoadSeq += 1
      saveSeq += 1
      uploadSeq += 1
      loadTask?.cancel()
      loadTask = nil
      saveTask?.cancel()
      saveTask = nil
      uploadTask?.cancel()
      uploadTask = nil
      loading = false
      saving = false
      uploading = false
      intro = ""
      sex = 0
      fetched = false
      fetchedUid = ""
      failedUid = ""
      failedProfileReason = ""
      failedPortrait = nil
      nickEditedByUser = false
      introEditedByUser = false
      sexEditedByUser = false
      uid = account.uid
      portrait = account.portrait
      nickName = account.nameShow.isEmpty ? account.name : account.nameShow
      syncFieldsFromState(force: true)
      if uid.isEmpty { tiebaRefreshUI() }
    }
    loadProfile()
    tiebaRefreshUI()
  }

  /// 未登录不显示可编辑的空表单：给与其他页一致的登录引导。
  private func showLoggedOutState() {
    view.endEditing(true)
    composingNick = false
    composingIntro = false
    profileLoadSeq += 1
    saveSeq += 1
    uploadSeq += 1
    loadTask?.cancel()
    loadTask = nil
    saveTask?.cancel()
    saveTask = nil
    uploadTask?.cancel()
    uploadTask = nil
    loading = false
    saving = false
    uploading = false
    uid = ""
    portrait = ""
    nickName = ""
    intro = ""
    sex = 0
    fetched = false
    fetchedUid = ""
    failedUid = ""
    failedProfileReason = ""
    failedPortrait = nil
    nickEditedByUser = false
    introEditedByUser = false
    sexEditedByUser = false
    nickField.text = ""
    introView.text = ""
    scrollView.isHidden = true
    bottomBar.isHidden = true
    loggedOutView.isHidden = false
    tiebaRefreshUI()
  }

  private func handleSessionChange() {
    let loggedIn = TiebaSession.isLoggedIn
    let nextUid = loggedIn ? (TiebaSession.currentAccount()?.uid ?? "") : ""
    guard loggedIn != observedLoggedIn || nextUid != observedUid else { return }
    loadAccount()
  }

  /// 资料拉取只做一次（每 uid）：失败记 failedUid 不再重试（用户可点重试），成功记 fetchedUid。
  private func loadProfile() {
    guard !uid.isEmpty, fetchedUid != uid, failedUid != uid else { return }
    loading = true
    tiebaRefreshUI()
    let target = uid
    profileLoadSeq += 1
    let seq = profileLoadSeq
    loadTask?.cancel()
    loadTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if self.profileLoadSeq == seq {
          self.loading = false
          self.fetched = true
          self.loadTask = nil
          if self.viewIfLoaded?.window != nil { self.tiebaRefreshUI() }
        }
      }
      do {
        let detail = try await TiebaProfileAPI.profile(uid: target)
        guard !Task.isCancelled, target == self.uid, self.profileLoadSeq == seq else { return }
        if !self.nickEditedByUser {
          self.nickName = detail.nameShow.isEmpty ? detail.name : detail.nameShow
        }
        if !self.introEditedByUser { self.intro = detail.intro }
        if !self.sexEditedByUser { self.sex = detail.sex }
        self.fetchedUid = target
        self.failedUid = ""
        self.failedProfileReason = ""
        self.syncFieldsFromState(force: false)
      } catch {
        guard !Task.isCancelled, self.profileLoadSeq == seq else { return }
        self.failedUid = target
        self.failedProfileReason = TiebaErrorCopy.message(for: error)
        if self.viewIfLoaded?.window != nil {
          UIAccessibility.post(notification: .announcement, argument: "资料加载失败，可重试。\(self.failedProfileReason)")
        }
      }
    }
  }

  /// 将状态值同步进输入控件：force = 切号/首次（覆盖）；否则只覆盖用户尚未编辑的字段。
  private func syncFieldsFromState(force: Bool) {
    guard isViewLoaded else { return }
    if force {
      composingNick = false
      composingIntro = false
    }
    if force || !nickEditedByUser {
      let value = String(nickName.prefix(Self.maxNickLength))
      if nickField.text != value { nickField.text = value }
    }
    if force || !introEditedByUser {
      let value = String(intro.prefix(Self.maxIntroLength))
      if introView.text != value { introView.text = value }
    }
    if force || !sexEditedByUser {
      // sex 按钮状态在 tiebaRefreshUI 里统一刷新
    }
    tiebaRefreshUI()
  }

  /// 状态 → 界面（不重建视图、不覆写输入框文本；输入变化时实时刷新预览）。
  private func tiebaRefreshUI() {
    guard isViewLoaded else { return }
    let dirty = !uid.isEmpty && (nickEditedByUser || introEditedByUser || sexEditedByUser || failedPortrait != nil)
    if protectsDraft != dirty {
      protectsDraft = dirty
      protectInteractivePop(dirty)
      (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
    }
    cancelItem.isEnabled = !saving && !uploading
    let theme = TiebaChromeTheme.current
    let trimmedNick = nickName.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedIntro = intro.trimmingCharacters(in: .whitespacesAndNewlines)
    let displayName = trimmedNick.isEmpty ? "未填写昵称" : trimmedNick
    previewNameLabel.text = displayName
    previewNameLabel.textColor = trimmedNick.isEmpty ? TiebaSelectionTone.secondaryText : .label
    previewIntroLabel.text = trimmedIntro.isEmpty ? "还没有填写简介" : trimmedIntro
    previewIntroLabel.textColor = TiebaSelectionTone.secondaryText
    previewAvatar.configure(
      url: previewAvatarURL(),
      initial: trimmedNick.isEmpty ? "?" : String(trimmedNick.prefix(1))
    )

    // 头像操作状态
    let failure = uploading ? nil : failedPortrait
    let actionTitle = uploading ? "上传中…" : (failure == nil ? "更换头像" : "重试上传")
    let actionIcon = failure == nil ? "camera.fill" : "arrow.clockwise"
    TiebaProfileButtons.configure(
      avatarActionButton, title: actionTitle, systemImage: actionIcon, style: .secondary, theme: theme)
    if uploading, var config = avatarActionButton.configuration {
      config.showsActivityIndicator = true
      avatarActionButton.configuration = config
    }
    avatarActionButton.isEnabled = !uploading && !saving
    avatarActionButton.alpha = uploading ? 0.65 : 1
    avatarFailureStack.isHidden = failure == nil
    if let failure {
      avatarErrorLabel.text = "头像上传失败：\(failure.reason)"
      TiebaProfileButtons.configure(
        repickButton, title: "换一张图", systemImage: "photo.on.rectangle", style: .plain, theme: theme)
    }

    // 保存按钮
    TiebaProfileButtons.configure(
      saveButton,
      title: saving ? "保存中…" : "保存",
      systemImage: nil,
      style: .primary,
      theme: theme
    )
    if saving, var config = saveButton.configuration {
      config.showsActivityIndicator = true
      saveButton.configuration = config
    }
    saveButton.isEnabled = !saving && !uploading && !loading && !uid.isEmpty
      && nickField.markedTextRange == nil && introView.markedTextRange == nil
    saveButton.alpha = saveButton.isEnabled ? 1 : 0.65
    nickField.isEnabled = !saving
    introView.isEditable = !saving
    repickButton.isEnabled = !saving
    profileRetryButton.isEnabled = !saving
    nickField.accessibilityHint = "最多 \(Self.maxNickLength) 个字符"
    introView.accessibilityHint = "最多 \(Self.maxIntroLength) 个字符，回车换行"

    // 输入辅助状态
    nickLabel.text = nickField.isFirstResponder ? "昵称\n\(nickName.count)/\(Self.maxNickLength)" : "昵称"
    introCountLabel.text = "\(intro.count)/\(Self.maxIntroLength)"
    introPlaceholder.isHidden = !introView.text.isEmpty
    for button in sexButtons {
      let selected = button.tag == sex
      button.isEnabled = !saving
      var config = UIButton.Configuration.plain()
      if selected { config.image = UIImage(systemName: "checkmark") }
      config.title = Self.sexOptions.first(where: { $0.value == button.tag })?.title
      config.baseForegroundColor = selected
        ? TiebaChromeTheme.accessibleForeground(
          from: theme.tint, on: theme.surface(.primary))
        : theme.unselectedControl
      config.background.backgroundColor = selected
        ? theme.tint.resolvedColor(with: traitCollection).withAlphaComponent(0.12) : .clear
      config.background.cornerRadius = TiebaDesignSystem.Radius.media
      config.cornerStyle = .fixed
      config.contentInsets = NSDirectionalEdgeInsets(
        top: TiebaDesignSystem.Space.s, leading: TiebaDesignSystem.Space.s,
        bottom: TiebaDesignSystem.Space.s, trailing: TiebaDesignSystem.Space.s)
      let font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.action,
        weight: selected ? .semibold : .regular)
      config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
        var out = incoming
        out.font = font
        return out
      }
      button.configuration = config
      button.accessibilityTraits = selected ? [.button, .selected] : .button
      button.accessibilityLabel = config.title
    }

    // 加载 / 错误
    loadingRow.isHidden = !loading
    if loading { loadingIndicator.startAnimating() } else { loadingIndicator.stopAnimating() }
    let profileLoadFailed = !uid.isEmpty && failedUid == uid && !loading
    profileErrorCard.isHidden = !profileLoadFailed
    if profileLoadFailed {
      profileErrorLabel.text = "资料未能加载：\(failedProfileReason)。简介与性别仍是默认值，保存会按默认值覆盖服务端。"
      TiebaProfileButtons.configure(
        profileRetryButton, title: "重试加载资料", systemImage: "arrow.clockwise",
        style: .secondary, theme: theme)
    }
    contentStack.setCustomSpacing(
      TiebaDesignSystem.Space.ms, after: inputSurface)
    if loadingRow.isHidden && profileErrorCard.isHidden {
      // 无状态项时不占额外间距
    }
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    bottomBar.backgroundColor = TiebaChromeTheme.current.groupedBackground
    inputSurface.applyTheme()
  }

  private func previewAvatarURL() -> String {
    let trimmed = portrait.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    if trimmed.hasPrefix("file://") || trimmed.hasPrefix("ph://") {
      return trimmed
    }
    return TiebaSimpleRowParser.avatarURL(trimmed)?.absoluteString ?? trimmed
  }

  // MARK: - 输入事件

  @objc private func handleNickChanged() {
    nickEditedByUser = true
    composingNick = nickField.markedTextRange != nil
    guard !composingNick else { tiebaRefreshUI(); return }
    let text = nickField.text ?? ""
    nickName = String(text.prefix(Self.maxNickLength))
    if text != nickName {
      nickField.text = nickName
      UIAccessibility.post(notification: .announcement, argument: "昵称最多 \(Self.maxNickLength) 个字符")
    }
    tiebaRefreshUI()
  }

  @objc private func handleSexTap(_ sender: UIButton) {
    let next = sender.tag
    guard next != sex else { return }
    TiebaSceneHaptics.fire("press")
    sex = next
    sexEditedByUser = true
    tiebaRefreshUI()
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    guard textField.markedTextRange == nil else { return false }
    textField.resignFirstResponder()
    return true
  }

  func textFieldDidBeginEditing(_ textField: UITextField) {
    nickLabel.text = "昵称\n\(nickName.count)/\(Self.maxNickLength)"
    ensureVisible(rect: textField.bounds, in: textField)
  }

  func textFieldDidEndEditing(_ textField: UITextField) {
    if composingNick { handleNickChanged() }
    nickLabel.text = "昵称"
  }

  func textFieldDidChangeSelection(_ textField: UITextField) {
    guard composingNick else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.composingNick, self.nickField.markedTextRange == nil else { return }
      self.handleNickChanged()
    }
  }

  func textViewDidChange(_ textView: UITextView) {
    introEditedByUser = true
    composingIntro = textView.markedTextRange != nil
    guard !composingIntro else {
      tiebaRefreshUI()
      introPlaceholder.isHidden = true
      return
    }
    var text = textView.text ?? ""
    if text.count > Self.maxIntroLength {
      text = String(text.prefix(Self.maxIntroLength))
      textView.text = text
      UIAccessibility.post(notification: .announcement, argument: "简介最多 \(Self.maxIntroLength) 个字符")
    }
    intro = text
    view.setNeedsLayout()
    tiebaRefreshUI()
  }

  func textViewDidChangeSelection(_ textView: UITextView) {
    guard composingIntro else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.composingIntro, self.introView.markedTextRange == nil else { return }
      self.textViewDidChange(self.introView)
    }
  }

  func textViewDidEndEditing(_ textView: UITextView) {
    if composingIntro { textViewDidChange(textView) }
  }

  func textViewDidBeginEditing(_ textView: UITextView) {
    ensureVisible(rect: textView.bounds, in: textView)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let width = introView.bounds.width
    guard width > 0 else { return }
    let limit = max(84, min(240, scrollView.bounds.height * 0.6))
    let height = ceil(introView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    let target = min(limit, max(84, height))
    if introHeight.constant != target { introHeight.constant = target }
    if introView.isScrollEnabled != (height > limit) { introView.isScrollEnabled = height > limit }
  }

  private func ensureVisible(rect: CGRect?, in coordinateView: UIView?) {
    guard let coordinateView else { return }
    let target = coordinateView.convert(rect ?? coordinateView.bounds, to: scrollView)
    DispatchQueue.main.async { [weak self] in
      self?.scrollView.scrollRectToVisible(
        target.insetBy(dx: 0, dy: -TiebaDesignSystem.Space.m), animated: !TiebaReduceMotion.isEnabled)
    }
  }

  // MARK: - 动作

  @objc private func handleAvatarTap() {
    if let failure = failedPortrait {
      uploadPortrait(failure.uri)
    } else {
      openPicker()
    }
  }

  @objc private func handleRepickTap() {
    openPicker()
  }

  @objc private func handleRetryProfileTap() {
    retryLoadProfile()
  }

  @objc private func handleSaveTap() {
    guard presentedViewController == nil, saveButton.isEnabled,
      nickField.markedTextRange == nil, introView.markedTextRange == nil else { return }
    save()
  }

  private func retryLoadProfile() {
    failedUid = ""
    failedProfileReason = ""
    fetched = false
    loadProfile()
    tiebaRefreshUI()
  }

  private func save() {
    guard !uid.isEmpty else {
      presentAlert("提示", "请先登录")
      return
    }
    guard !saving else { return }
    // 资料没拉到就提交 = 用本页初始默认值（简介空、性别保密）覆写服务端昵称之外的字段。
    // 先把后果讲清楚，用户选「仍然保存」才真的写。
    guard fetchedUid == uid else {
      presentUnloadedProfileConfirm()
      return
    }
    performSave()
  }

  /// 资料未加载时的保存确认：说清"简介/性别会按默认值写回"，并给"重试加载"这条正路。
  /// 统一操作菜单 sheet：重试加载（普通）/ 仍然保存（底部低饱和红危险）/ 取消。
  private func presentUnloadedProfileConfirm() {
    let target = uid
    let message = failedProfileReason.isEmpty
      ? "简介与性别仍是默认值，继续保存会用默认值覆盖服务端。"
      : "资料未能加载（\(failedProfileReason)），继续保存会用默认值覆盖服务端。"
    let presenter = TiebaTopViewController.find() ?? self
    TiebaActionSheetViewController.present(
      title: "资料未加载",
      message: message,
      actions: [
        .init(title: "重试加载", iconName: "arrow.clockwise") { [weak self] in
          self?.retryLoadProfile()
        },
        .init(title: "仍然保存", iconName: "exclamationmark.triangle", isDestructive: true) {
          [weak self] in
          guard self?.uid == target else { return }
          self?.performSave()
        },
      ],
      cancelTitle: "取消",
      from: presenter
    )
  }

  private func performSave() {
    guard saveButton.isEnabled, uid == TiebaSession.activeUid, !saving,
      nickField.markedTextRange == nil, introView.markedTextRange == nil else { return }
    view.endEditing(true)
    saving = true
    tiebaRefreshUI()
    let nick = nickName.trimmingCharacters(in: .whitespacesAndNewlines)
    let bio = intro.trimmingCharacters(in: .whitespacesAndNewlines)
    let sexValue = sex
    let targetUid = uid
    saveSeq += 1
    let seq = saveSeq
    saveTask?.cancel()
    saveTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if self.saveSeq == seq {
          self.saving = false
          self.saveTask = nil
          if self.viewIfLoaded?.window != nil { self.tiebaRefreshUI() }
        }
      }
      do {
        try await TiebaSocialAPI.modifyProfile(intro: bio, sex: sexValue, nickName: nick)
        // 档案缓存立即回填：否则改造过的昵称/简介要到过期或重登才生效。
        guard !Task.isCancelled, self.saveSeq == seq, targetUid == TiebaSession.activeUid else { return }
        await TiebaSession.refreshProfile(uid: targetUid)
        guard !Task.isCancelled, self.saveSeq == seq else { return }
        TiebaSceneHaptics.fire("action-success")
        guard self.viewIfLoaded?.window != nil else { return }
        TiebaStatusPill.shared.show(message: "个人资料已更新", style: .success)
        _ = TiebaNavigator.shared.goBack()
      } catch {
        guard !Task.isCancelled, self.saveSeq == seq, self.viewIfLoaded?.window != nil else { return }
        TiebaSceneHaptics.fire("action-fail")
        self.presentAlert("保存失败，修改已保留", TiebaErrorCopy.message(for: error))
      }
    }
  }

  private func openPicker() {
    guard !uploading, !saving else { return }
    let target = uid
    let generation = uploadSeq
    TiebaPhotoPicker.presentSingleImage { [weak self] result in
      guard let self, target == self.uid, generation == self.uploadSeq, target == TiebaSession.activeUid else { return }
      switch result {
      case .success(let uri):
        guard !uri.isEmpty else { return }  // 用户取消
        self.uploadPortrait(uri)
      case .failure(let error):
        TiebaSceneHaptics.fire("action-fail")
        self.presentAlert("打开相册失败", error.localizedDescription)
      }
    }
  }

  private func uploadPortrait(_ uri: String) {
    guard !uploading else { return }
    uploading = true
    failedPortrait = nil
    tiebaRefreshUI()
    let targetUid = uid
    uploadSeq += 1
    let seq = uploadSeq
    uploadTask?.cancel()
    uploadTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if self.uploadSeq == seq {
          self.uploading = false
          self.uploadTask = nil
          if self.viewIfLoaded?.window != nil { self.tiebaRefreshUI() }
        }
      }
      do {
        let tbs = try await TiebaSession.requireTbs()
        try await TiebaSocialAPI.uploadPortrait(fileUri: uri, tbs: tbs)
        guard !Task.isCancelled, self.uploadSeq == seq, self.uid == targetUid else { return }
        self.portrait = uri
        self.failedPortrait = nil
        // 不把 Caches 临时路径写进会话档案：refreshProfile 成功后会写服务端值。
        if self.viewIfLoaded?.window != nil {
          TiebaSceneHaptics.fire("action-success")
          TiebaStatusPill.shared.show(message: "头像已更新", style: .success)
        }
        // 服务端最终头像 ID 异步收敛（本地 uri 只作即时预览）。
        Task { await TiebaSession.refreshProfile(uid: targetUid) }
      } catch {
        guard !Task.isCancelled, self.uploadSeq == seq, self.uid == targetUid else { return }
        TiebaSceneHaptics.fire("action-fail")
        // 就地可操作：选中的图留在预览位（只写本页 portrait，不写会话/档案），
        // 失败原因挂在头像区，按钮变「重试上传」并出现「换一张图」。
        self.portrait = uri
        self.failedPortrait = (uri, TiebaErrorCopy.message(for: error))
        if self.viewIfLoaded?.window != nil {
          UIAccessibility.post(notification: .announcement, argument: "头像上传失败，可重试上传或换一张图。\(TiebaErrorCopy.message(for: error))")
        }
      }
    }
  }

  private func presentAlert(_ title: String, _ message: String) {
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "好", style: .cancel))
    present(alert, animated: true)
  }

  // MARK: - 键盘避让

  @objc private func handleKeyboardFrameChange(_ note: Notification) {
    guard let view = viewIfLoaded, view.window != nil,
      let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
    else { return }
    let converted = view.convert(frame, from: nil)
    // 只认贴底停靠键盘；iPad 浮动/分屏键盘悬空时不抬内白。
    let docked = converted.maxY >= view.bounds.maxY - 1
      && converted.maxX > view.bounds.minX && converted.minX < view.bounds.maxX
    applyKeyboardOverlap(docked ? max(0, view.bounds.maxY - converted.minY) : 0, note: note)
  }

  @objc private func handleKeyboardWillHide(_ note: Notification) {
    guard viewIfLoaded?.window != nil else { return }
    applyKeyboardOverlap(0, note: note)
  }

  /// 把键盘遮挡折进底部安全区：底部保存栏/滚动视图随之抬高，输入区可滚到键盘上方。
  private func applyKeyboardOverlap(_ overlap: CGFloat, note: Notification) {
    guard let view = viewIfLoaded else { return }
    let baseBottom = max(view.safeAreaInsets.bottom - additionalSafeAreaInsets.bottom, 0)
    let target = max(baseBottom, overlap)
    // 底部常驻 Space.m 呼吸边距；键盘抬起时不得被 extra 抹掉。
    let extra = max(0, target - baseBottom) + TiebaDesignSystem.Space.m
    guard abs(additionalSafeAreaInsets.bottom - extra) > 0.5 else { return }
    let duration =
      (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
    let curve =
      (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt) ?? 7
    UIView.animate(
      withDuration: duration,
      delay: 0,
      options: [UIView.AnimationOptions(rawValue: curve << 16), .beginFromCurrentState]
    ) {
      var insets = self.additionalSafeAreaInsets
      insets.bottom = extra
      self.additionalSafeAreaInsets = insets
      view.layoutIfNeeded()
      if self.nickField.isFirstResponder { self.ensureVisible(rect: self.nickField.bounds, in: self.nickField) }
      if self.introView.isFirstResponder { self.ensureVisible(rect: self.introView.bounds, in: self.introView) }
    }
  }
}

// MARK: - 输入容器表面（10 圆角 / 细边 / 浅色表面）

private final class TiebaEditInputSurfaceView: UIView {
  private var traitRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    layer.cornerRadius = TiebaDesignSystem.Radius.media
    layer.cornerCurve = .continuous
    clipsToBounds = false
    applyTheme()
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self, UITraitDisplayScale.self,
    ]) { (view: TiebaEditInputSurfaceView, _: UITraitCollection) in
      view.applyTheme()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme() {
    let theme = TiebaChromeTheme.current
    backgroundColor = theme.surface(.primary)
    layer.borderWidth = max(
      TiebaDesignSystem.Surface.borderWidth(
        displayScale: traitCollection.displayScale > 0 ? traitCollection.displayScale : 3),
      0.5)
    layer.borderColor = TiebaSelectionTone.fieldBorder.resolvedColor(with: traitCollection).cgColor
  }
}
