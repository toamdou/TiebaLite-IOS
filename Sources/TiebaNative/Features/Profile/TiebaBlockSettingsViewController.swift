// 屏蔽设置：页内下划线分段（屏蔽词 / 屏蔽用户 / 屏蔽贴吧）+ 统一卡片/输入面。
//
// 本地屏蔽项读写原生 KV（TiebaBlockStore，与旧实现屏蔽存储同一份，不改数据格式）；
// 云端黑名单/屏蔽吧走 TiebaSocialAPI，保留加载/错误重试/解除确认/请求取消全部逻辑。
import UIKit

final class TiebaBlockSettingsViewController: UIViewController, TiebaNativeScreen,
  UITextFieldDelegate
{
  private enum Tab: String, CaseIterable {
    case keyword
    case user
    case forums

    var label: String {
      switch self {
      case .keyword: return "屏蔽词"
      case .user: return "屏蔽用户"
      case .forums: return "屏蔽贴吧"
      }
    }
  }

  private enum LoadState {
    case loading
    case loaded
    case failed
  }

  private let topBar = UIView()
  private let segmented = TiebaProfileUnderlineSegmentedControl(items: [
    TiebaProfileUnderlineSegmentedControl.Item(title: "屏蔽词", value: Tab.keyword.rawValue),
    TiebaProfileUnderlineSegmentedControl.Item(title: "屏蔽用户", value: Tab.user.rawValue),
    TiebaProfileUnderlineSegmentedControl.Item(title: "屏蔽贴吧", value: Tab.forums.rawValue),
  ])
  private let topHairline = TiebaProfileHairlineView()
  private let scrollView = UIScrollView()
  private let contentStack = UIStackView()
  private var topBarHeight: NSLayoutConstraint?
  private var contentSizeRegistration: UITraitChangeRegistration?
  private var appearanceObservation: TiebaPreferenceObservation?
  private var themeAppliers: [() -> Void] = []

  private weak var inputField: UITextField?
  private weak var inputErrorLabel: UILabel?
  private weak var inputSurface: TiebaBlockInputSurfaceView?
  private weak var regexSwitch: UISwitch?
  private weak var whitelistSwitch: UISwitch?

  private var activeTab: Tab = .keyword
  private var drafts: [Tab: (text: String, regex: Bool, whitelist: Bool)] = [:]
  private var words: [TiebaBlockedWord] = []
  private var users: [TiebaBlockedUser] = []
  private var input = ""
  private var inputErrorText = ""
  private var isRegex = false
  private var isWhitelist = false
  private var blacklist: [TiebaSocialAPI.BlacklistUser] = []
  private var blacklistState: LoadState = .loading
  private var removingUid: String?
  private var dislikeForums: [TiebaSocialAPI.DislikeForum] = []
  private var dislikeState: LoadState = .loading
  /// 云端列表与解除请求：离屏/出栈时取消，避免旧回包写回已离屏页面。
  private var blacklistTask: Task<Void, Never>?
  private var dislikeTask: Task<Void, Never>?
  private var removeTask: Task<Void, Never>?
  private var dislikeAvatarWork: DispatchWorkItem?
  private var needsRebuildAfterCancel = false
  private var deferredRebuild = false
  private var viewer = TiebaSession.activeUid

  override var keyCommands: [UIKeyCommand]? {
    [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(endInput))]
  }

  @objc private func endInput() {
    guard presentedViewController == nil else { return }
    if inputField?.isFirstResponder == true { view.endEditing(true) }
    else { _ = TiebaNavigator.shared.goBack() }
  }

  override func accessibilityPerformEscape() -> Bool {
    guard presentedViewController == nil else { return false }
    endInput()
    return true
  }

  @objc private func sessionChanged() {
    guard viewer != TiebaSession.activeUid else { return }
    viewer = TiebaSession.activeUid
    removeTask?.cancel()
    dislikeAvatarWork?.cancel()
    removingUid = nil
    blacklist = []
    dislikeForums = []
    deferredRebuild = false
    view.endEditing(true)
    drafts.removeAll()
    input = ""
    inputErrorText = ""
    isRegex = false
    isWhitelist = false
    words = TiebaBlockStore.words()
    users = TiebaBlockStore.users()
    loadBlacklist()
    loadDislikeForums()
    rebuildContent(preservingOffset: false)
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    // 本地数据先就绪，首帧直接按当前分段构建。
    words = TiebaBlockStore.words()
    users = TiebaBlockStore.users()
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    view.tintColor = TiebaChromeTheme.current.tint
    additionalSafeAreaInsets.bottom = TiebaDesignSystem.Space.m
    buildLayout()
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(sessionChanged), name: TiebaSession.didChangeNotification, object: nil)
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
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaBlockSettingsViewController, _: UITraitCollection) in
      controller.handleAppearanceChange()
    }
    appearanceObservation = TiebaPreferenceChange.observe(keys: [
      TiebaListAppearance.key,
      TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey, TiebaTypography.followsBodyKey,
    ]) { [weak self] in
      self?.handleAppearanceChange()
    }
    rebuildContent(preservingOffset: false)
    loadBlacklist()
    loadDislikeForums()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    if needsRebuildAfterCancel {
      needsRebuildAfterCancel = false
      rebuildContent(preservingOffset: true)
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed
    else { return }
    blacklistTask?.cancel()
    blacklistTask = nil
    dislikeTask?.cancel()
    dislikeTask = nil
    removeTask?.cancel()
    removeTask = nil
    dislikeAvatarWork?.cancel()
    dislikeAvatarWork = nil
    if removingUid != nil {
      removingUid = nil
      needsRebuildAfterCancel = true
    }
  }

  isolated deinit {
    blacklistTask?.cancel()
    dislikeTask?.cancel()
    removeTask?.cancel()
    dislikeAvatarWork?.cancel()
  }

  // MARK: - 布局

  private func buildLayout() {
    topBar.translatesAutoresizingMaskIntoConstraints = false
    topBar.backgroundColor = TiebaChromeTheme.current.groupedBackground
    view.addSubview(topBar)
    topBar.addSubview(segmented)
    topBar.addSubview(topHairline)
    segmented.onSelect = { [weak self] index in
      guard let self else { return }
      self.segmented.setSelectedIndex(index, animated: true)
      self.switchTab(index)
    }
    let guide = UILayoutGuide()
    topBar.addLayoutGuide(guide)
    let height = topBar.heightAnchor.constraint(
      equalToConstant: segmented.barHeight + TiebaProfileMetrics.hairline)
    topBarHeight = height
    NSLayoutConstraint.activate([
      guide.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
      guide.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaProfileMetrics.contentMaxWidth),
      guide.leadingAnchor.constraint(
        greaterThanOrEqualTo: topBar.leadingAnchor, constant: TiebaProfileMetrics.pageMargin),
      guide.trailingAnchor.constraint(
        lessThanOrEqualTo: topBar.trailingAnchor, constant: -TiebaProfileMetrics.pageMargin),
      segmented.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
      segmented.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
      segmented.topAnchor.constraint(equalTo: topBar.topAnchor),
      segmented.bottomAnchor.constraint(
        equalTo: topBar.bottomAnchor, constant: -TiebaProfileMetrics.hairline),
      topHairline.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
      topHairline.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
      topHairline.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
      height,
    ])
    let guideFill = guide.widthAnchor.constraint(
      equalTo: topBar.widthAnchor, constant: -TiebaProfileMetrics.pageMargin * 2)
    guideFill.priority = UILayoutPriority(999)
    guideFill.isActive = true

    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.alwaysBounceVertical = true
    scrollView.keyboardDismissMode = .interactive
    scrollView.contentInsetAdjustmentBehavior = .never
    view.addSubview(scrollView)
    NSLayoutConstraint.activate([
      topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
      scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
    ])

    contentStack.axis = .vertical
    contentStack.alignment = .fill
    contentStack.spacing = TiebaDesignSystem.Space.m
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    scrollView.addSubview(contentStack)
    let contentGuide = UILayoutGuide()
    scrollView.addLayoutGuide(contentGuide)
    NSLayoutConstraint.activate([
      contentGuide.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
      contentGuide.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaProfileMetrics.contentMaxWidth),
      contentGuide.leadingAnchor.constraint(
        greaterThanOrEqualTo: scrollView.frameLayoutGuide.leadingAnchor,
        constant: TiebaProfileMetrics.pageMargin),
      contentGuide.trailingAnchor.constraint(
        lessThanOrEqualTo: scrollView.frameLayoutGuide.trailingAnchor,
        constant: -TiebaProfileMetrics.pageMargin),
      contentStack.leadingAnchor.constraint(equalTo: contentGuide.leadingAnchor),
      contentStack.trailingAnchor.constraint(equalTo: contentGuide.trailingAnchor),
      contentStack.topAnchor.constraint(
        equalTo: scrollView.contentLayoutGuide.topAnchor, constant: TiebaDesignSystem.Space.ms),
      contentStack.bottomAnchor.constraint(
        equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -TiebaDesignSystem.Space.l),
    ])
    let fillWidth = contentGuide.widthAnchor.constraint(
      equalTo: scrollView.frameLayoutGuide.widthAnchor,
      constant: -TiebaProfileMetrics.pageMargin * 2)
    fillWidth.priority = UILayoutPriority(999)
    fillWidth.isActive = true
  }

  private func updateTopBarHeight() {
    guard isViewLoaded else { return }
    topBarHeight?.constant = segmented.barHeight + TiebaProfileMetrics.hairline
  }

  /// 字号 / 列表外观偏好变化：重排分段与全部卡片/行字体，保留滚动位置与输入焦点。
  private func handleAppearanceChange() {
    guard isViewLoaded else { return }
    segmented.refreshTypography()
    updateTopBarHeight()
    view.setNeedsLayout()
    rebuildContent(preservingOffset: true)
    screenThemeDidChange()
  }

  private func switchTab(_ index: Int) {
    let tabs = Tab.allCases
    guard tabs.indices.contains(index) else { return }
    let next = tabs[index]
    guard next != activeTab else { return }
    TiebaSceneHaptics.fire("segment")
    view.endEditing(true)
    drafts[activeTab] = (inputField?.text ?? input, isRegex, isWhitelist)
    activeTab = next
    let draft = drafts.removeValue(forKey: next)
    input = draft?.text ?? ""
    inputErrorText = ""
    isRegex = draft?.regex ?? false
    isWhitelist = draft?.whitelist ?? false
    view.layoutIfNeeded()
    rebuildContent(preservingOffset: false)
    if activeTab == .forums, case .loaded = dislikeState {
      ensureDislikeForumAvatars()
    }
  }

  // MARK: - 内容构建

  private func rebuildContent(preservingOffset: Bool) {
    guard isViewLoaded else { return }
    if preservingOffset, inputField?.markedTextRange != nil {
      deferredRebuild = true
      return
    }
    deferredRebuild = false
    let offset = scrollView.contentOffset.y
    let wasEditing = inputField?.isFirstResponder == true
    let selection = inputField.flatMap { field -> NSRange? in
      guard field.text == input, let range = field.selectedTextRange else { return nil }
      return NSRange(location: field.offset(from: field.beginningOfDocument, to: range.start),
                     length: field.offset(from: range.start, to: range.end))
    }
    themeAppliers.removeAll()
    for subview in contentStack.arrangedSubviews {
      contentStack.removeArrangedSubview(subview)
      subview.removeFromSuperview()
    }
    inputField = nil
    inputErrorLabel = nil
    inputSurface = nil
    regexSwitch = nil
    whitelistSwitch = nil

    switch activeTab {
    case .keyword:
      buildKeywordSections()
    case .user:
      buildUserSections()
    case .forums:
      buildForumSections()
    }

    view.setNeedsLayout()
    scrollView.layoutIfNeeded()
    let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
    let target = preservingOffset ? min(max(offset, 0), maxY) : 0
    if abs(scrollView.contentOffset.y - target) > 0.5 {
      scrollView.setContentOffset(CGPoint(x: 0, y: target), animated: false)
    }
    if wasEditing {
      inputField?.becomeFirstResponder()
      if let field = inputField, let selection,
        let start = field.position(from: field.beginningOfDocument, offset: selection.location),
        let end = field.position(from: start, offset: selection.length) {
        field.selectedTextRange = field.textRange(from: start, to: end)
      }
    }
  }

  private func appendSection(
    title: String?,
    footer: String? = nil,
    views: [UIView]
  ) {
    let section = UIStackView()
    section.axis = .vertical
    section.alignment = .fill
    section.spacing = TiebaDesignSystem.Space.s
    section.translatesAutoresizingMaskIntoConstraints = false
    if let title, !title.isEmpty {
      section.addArrangedSubview(TiebaProfileSectionHeader.make(title))
    }
    for view in views {
      section.addArrangedSubview(view)
    }
    if let footer, !footer.isEmpty {
      let label = UILabel()
      label.text = footer
      label.font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.meta, weight: .regular)
      label.adjustsFontForContentSizeCategory = true
      label.textColor = TiebaSelectionTone.secondaryText
      label.numberOfLines = 0
      label.lineBreakMode = .byWordWrapping
      section.addArrangedSubview(label)
    }
    contentStack.addArrangedSubview(section)
  }

  private func makeInputCard(
    placeholder: String,
    buttonTitle: String,
    keyboardType: UIKeyboardType,
    onAdd: @escaping () -> Void
  ) -> UIView {
    let card = TiebaProfileCardView(surface: .primary)
    registerTheme(card) { $0.applyTheme() }

    let surface = TiebaBlockInputSurfaceView()
    inputSurface = surface
    registerTheme(surface) { $0.applyTheme() }

    let field = UITextField()
    inputField = field
    field.translatesAutoresizingMaskIntoConstraints = false
    field.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    field.adjustsFontForContentSizeCategory = true
    field.textColor = .label
    field.tintColor = TiebaChromeTheme.current.tint
    field.placeholder = placeholder
    field.text = input
    field.clearButtonMode = .whileEditing
    field.keyboardType = keyboardType
    field.returnKeyType = .done
    field.autocorrectionType = .no
    field.autocapitalizationType = .none
    field.smartQuotesType = .no
    field.smartDashesType = .no
    field.delegate = self
    field.accessibilityLabel = activeTab == .keyword ? "屏蔽关键词" : "用户ID"
    field.addTarget(self, action: #selector(handleInputChanged(_:)), for: .editingChanged)
    surface.addSubview(field)
    NSLayoutConstraint.activate([
      field.leadingAnchor.constraint(
        equalTo: surface.leadingAnchor, constant: TiebaDesignSystem.Space.ms),
      field.trailingAnchor.constraint(
        equalTo: surface.trailingAnchor, constant: -TiebaDesignSystem.Space.ms),
      field.topAnchor.constraint(equalTo: surface.topAnchor),
      field.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
      surface.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
    ])

    let errorLabel = UILabel()
    inputErrorLabel = errorLabel
    errorLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    errorLabel.adjustsFontForContentSizeCategory = true
    errorLabel.textColor = TiebaDangerTone.foreground
    errorLabel.numberOfLines = 0
    errorLabel.lineBreakMode = .byWordWrapping
    errorLabel.text = inputErrorText
    errorLabel.isHidden = inputErrorText.isEmpty
    errorLabel.accessibilityTraits = .staticText

    let button = makeThemedButton(
      title: buttonTitle,
      systemImage: "plus",
      style: .primary,
      action: onAdd
    )
    button.accessibilityLabel = buttonTitle

    let stack = UIStackView(arrangedSubviews: [surface, errorLabel, button])
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = TiebaDesignSystem.Space.ms
    stack.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(
        equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      stack.trailingAnchor.constraint(
        equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      stack.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),
      stack.bottomAnchor.constraint(
        equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
    ])
    return card
  }

  private func makeHintCard(icon: String, title: String, subtitle: String) -> UIView {
    let card = TiebaProfileCardView(surface: .secondary)
    registerTheme(card) { $0.applyTheme() }
    let hint = TiebaBlockInlineHintView(icon: icon, title: title, subtitle: subtitle)
    registerTheme(hint) { $0.applyTheme() }
    card.addSubview(hint)
    NSLayoutConstraint.activate([
      hint.leadingAnchor.constraint(
        equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      hint.trailingAnchor.constraint(
        equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      hint.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),
      hint.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
    ])
    return card
  }

  private func makeLoadingCard(_ text: String) -> UIView {
    let card = TiebaProfileCardView(surface: .primary)
    registerTheme(card) { $0.applyTheme() }
    let spinner = UIActivityIndicatorView(style: .medium)
    spinner.translatesAutoresizingMaskIntoConstraints = false
    spinner.hidesWhenStopped = true
    spinner.color = TiebaSelectionTone.secondaryText
    spinner.startAnimating()
    let label = UILabel()
    label.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = TiebaSelectionTone.secondaryText
    label.text = text
    label.numberOfLines = 0
    let stack = UIStackView(arrangedSubviews: [spinner, label])
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = TiebaDesignSystem.Space.s
    stack.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(
        equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      stack.trailingAnchor.constraint(
        lessThanOrEqualTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      stack.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),
      stack.bottomAnchor.constraint(
        equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
    ])
    return card
  }

  private func makeErrorCard(
    _ message: String,
    retryTitle: String,
    onRetry: @escaping () -> Void
  ) -> UIView {
    let card = TiebaProfileCardView(surface: .primary)
    registerTheme(card) { $0.applyTheme() }
    let label = UILabel()
    label.text = message
    label.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = TiebaSelectionTone.secondaryText
    label.numberOfLines = 0
    let button = makeThemedButton(
      title: retryTitle, systemImage: "arrow.clockwise", style: .secondary, action: onRetry)
    let stack = UIStackView(arrangedSubviews: [label, button])
    stack.axis = .vertical
    stack.alignment = .leading
    stack.spacing = TiebaDesignSystem.Space.ms
    stack.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(
        equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      stack.trailingAnchor.constraint(
        equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      stack.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.m),
      stack.bottomAnchor.constraint(
        equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.m),
    ])
    return card
  }

  private func buildKeywordSections() {
    appendSection(
      title: "添加屏蔽词",
      views: [
        makeInputCard(
          placeholder: "输入屏蔽关键词",
          buttonTitle: "添加屏蔽词",
          keyboardType: .default
        ) { [weak self] in self?.add() }
      ]
    )

    let toggleCard = TiebaProfileCardView(surface: .primary)
    registerTheme(toggleCard) { $0.applyTheme() }
    let regexRow = TiebaBlockToggleRowView(title: "使用正则表达式", isOn: isRegex) {
      [weak self] on in
      self?.isRegex = on
    }
    let whitelistRow = TiebaBlockToggleRowView(
      title: "设为白名单", isOn: isWhitelist, showsSeparator: false
    ) { [weak self] on in
      self?.isWhitelist = on
    }
    regexSwitch = regexRow.toggle
    whitelistSwitch = whitelistRow.toggle
    registerTheme(regexRow) { $0.applyTheme() }
    registerTheme(whitelistRow) { $0.applyTheme() }
    let toggleStack = UIStackView(arrangedSubviews: [regexRow, whitelistRow])
    toggleStack.axis = .vertical
    toggleStack.alignment = .fill
    toggleStack.spacing = 0
    toggleStack.translatesAutoresizingMaskIntoConstraints = false
    toggleCard.addSubview(toggleStack)
    NSLayoutConstraint.activate([
      toggleStack.leadingAnchor.constraint(equalTo: toggleCard.leadingAnchor),
      toggleStack.trailingAnchor.constraint(equalTo: toggleCard.trailingAnchor),
      toggleStack.topAnchor.constraint(equalTo: toggleCard.topAnchor),
      toggleStack.bottomAnchor.constraint(equalTo: toggleCard.bottomAnchor),
    ])
    appendSection(
      title: "高级选项",
      footer: "选项仅对下一次添加的屏蔽词生效。",
      views: [toggleCard]
    )

    let listView: UIView
    if words.isEmpty {
      listView = makeHintCard(
        icon: "nosign",
        title: "还没有屏蔽词",
        subtitle: "在上方输入关键词并添加，包含该词的帖子与回复将被隐藏。"
      )
    } else {
      let card = TiebaProfileCardView(surface: .primary)
      registerTheme(card) { $0.applyTheme() }
      let models = words.map { word -> TiebaBlockTagFlowView.Model in
        TiebaBlockTagFlowView.Model(
          id: word.id, keyword: word.keyword,
          isRegex: word.isRegex == true, isWhitelist: word.isWhitelist)
      }
      let flow = TiebaBlockTagFlowView(models: models) { [weak self] id in
        self?.promptRemoveLocal("word:\(id)")
      }
      registerTheme(flow) { $0.applyTheme() }
      card.addSubview(flow)
      NSLayoutConstraint.activate([
        flow.leadingAnchor.constraint(
          equalTo: card.leadingAnchor, constant: TiebaDesignSystem.Space.m),
        flow.trailingAnchor.constraint(
          equalTo: card.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
        flow.topAnchor.constraint(equalTo: card.topAnchor, constant: TiebaDesignSystem.Space.ms),
        flow.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      ])
      listView = card
    }
    appendSection(
      title: "已屏蔽词（\(words.count)）",
      footer: words.isEmpty ? nil : "点标签上的 × 或长按标签可移除。",
      views: [listView]
    )
  }

  private func buildUserSections() {
    appendSection(
      title: "添加屏蔽用户",
      views: [
        makeInputCard(
          placeholder: "输入用户ID（纯数字贴吧号）",
          buttonTitle: "添加屏蔽用户",
          keyboardType: .numberPad
        ) { [weak self] in self?.add() }
      ]
    )

    if users.isEmpty {
      appendSection(
        title: "已屏蔽用户（0）",
        views: [
          makeHintCard(
            icon: "person.crop.circle.badge.xmark",
            title: "还没有屏蔽用户",
            subtitle: "输入贴吧号添加到上方列表；屏蔽后该用户的帖子与回复将被隐藏。"
          )
        ]
      )
    } else {
      let card = TiebaProfileCardView(surface: .primary)
      registerTheme(card) { $0.applyTheme() }
      let stack = UIStackView()
      stack.axis = .vertical
      stack.alignment = .fill
      stack.spacing = 0
      stack.translatesAutoresizingMaskIntoConstraints = false
      for (index, user) in users.enumerated() {
        let row = TiebaBlockLocalUserRowView(
          user: user, showsSeparator: index < users.count - 1
        ) { [weak self] in
          self?.promptRemoveLocal("user:\(user.uid)")
        }
        registerTheme(row) { $0.applyTheme() }
        stack.addArrangedSubview(row)
      }
      card.addSubview(stack)
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
        stack.topAnchor.constraint(equalTo: card.topAnchor),
        stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
      ])
      appendSection(
        title: "已屏蔽用户（\(users.count)）",
        footer: nil,
        views: [card]
      )
    }

    let cloudViews: [UIView]
    switch blacklistState {
    case .loading:
      cloudViews = [makeLoadingCard("正在加载云端黑名单…")]
    case .failed:
      cloudViews = [
        makeErrorCard(
          "云端黑名单加载失败，请检查网络后重试。", retryTitle: "重试"
        ) { [weak self] in self?.loadBlacklist() }
      ]
    case .loaded:
      if blacklist.isEmpty {
        cloudViews = [
          makeHintCard(
            icon: "person.crop.circle.badge.xmark",
            title: "暂无云端黑名单",
            subtitle: "你还没有在贴吧服务端拉黑过用户。"
          )
        ]
      } else {
        let card = TiebaProfileCardView(surface: .primary)
        registerTheme(card) { $0.applyTheme() }
        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (index, user) in blacklist.enumerated() {
          let row = TiebaBlockCloudUserRowView(
            user: user,
            showsSeparator: index < blacklist.count - 1,
            isBusy: removingUid == user.uid,
            isEnabled: removingUid == nil
          ) { [weak self] in
            self?.promptRemoveBlacklist(uid: user.uid)
          }
          registerTheme(row) { $0.applyTheme() }
          stack.addArrangedSubview(row)
        }
        card.addSubview(stack)
        NSLayoutConstraint.activate([
          stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
          stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
          stack.topAnchor.constraint(equalTo: card.topAnchor),
          stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        cloudViews = [card]
      }
    }
    appendSection(
      title: "云端黑名单",
      footer: "由贴吧服务端维护的社交黑名单，与本地屏蔽相互独立；解除前会再次确认。",
      views: cloudViews
    )
  }

  private func buildForumSections() {
    let views: [UIView]
    switch dislikeState {
    case .loading:
      views = [
        makeHintCard(
          icon: "hand.raised.fill",
          title: "屏蔽贴吧",
          subtitle: "由贴吧服务端记录被屏蔽的贴吧，正在同步列表…"
        ),
        makeLoadingCard("正在加载屏蔽贴吧…"),
      ]
    case .failed:
      views = [
        makeErrorCard(
          "屏蔽吧列表加载失败，请检查网络后重试。", retryTitle: "重试"
        ) { [weak self] in self?.loadDislikeForums() }
      ]
    case .loaded:
      if dislikeForums.isEmpty {
        views = [
          makeHintCard(
            icon: "hand.raised.fill",
            title: "暂无屏蔽贴吧",
            subtitle: "在贴吧服务端屏蔽贴吧后，会显示在这里。"
          )
        ]
      } else {
        let card = TiebaProfileCardView(surface: .primary)
        registerTheme(card) { $0.applyTheme() }
        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (index, forum) in dislikeForums.enumerated() {
          let row = TiebaBlockCloudForumRowView(
            forum: forum, showsSeparator: index < dislikeForums.count - 1)
          registerTheme(row) { $0.applyTheme() }
          stack.addArrangedSubview(row)
        }
        card.addSubview(stack)
        NSLayoutConstraint.activate([
          stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
          stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
          stack.topAnchor.constraint(equalTo: card.topAnchor),
          stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        views = [card]
      }
    }
    appendSection(
      title: "屏蔽贴吧（云端）",
      footer: "由贴吧服务端记录，解除请在贴吧客户端中操作。",
      views: views
    )
  }

  // MARK: - 主题

  private func registerTheme<T: UIView>(_ view: T, _ apply: @escaping (T) -> Void) {
    themeAppliers.append { [weak view] in
      guard let view else { return }
      apply(view)
    }
  }

  private func makeThemedButton(
    title: String,
    systemImage: String?,
    style: TiebaProfileButtonStyle,
    action: @escaping () -> Void
  ) -> TiebaProfilePressButton {
    let button = TiebaProfilePressButton(type: .system)
    button.translatesAutoresizingMaskIntoConstraints = false
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: TiebaProfileMetrics.minTapHeight)
      .isActive = true
    TiebaProfileButtons.configure(
      button, title: title, systemImage: systemImage, style: style)
    button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    registerTheme(button) { [weak self] view in
      guard self != nil else { return }
      TiebaProfileButtons.configure(
        view, title: title, systemImage: systemImage, style: style)
    }
    return button
  }

  func screenThemeDidChange() {
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    view.tintColor = TiebaChromeTheme.current.tint
    topBar.backgroundColor = TiebaChromeTheme.current.groupedBackground
    segmented.applyTheme()
    topHairline.applyTheme()
    for apply in themeAppliers { apply() }
    inputField?.tintColor = TiebaChromeTheme.current.tint
  }

  // MARK: - 输入 / 添加

  @objc private func handleInputChanged(_ field: UITextField) {
    guard field === inputField, field.markedTextRange == nil else { return }
    input = field.text ?? ""
    if deferredRebuild {
      DispatchQueue.main.async { [weak self, weak field] in
        guard let self, let field, field === self.inputField, self.deferredRebuild else { return }
        self.rebuildContent(preservingOffset: true)
      }
    }
    if !inputErrorText.isEmpty {
      inputErrorText = ""
      inputErrorLabel?.text = nil
      inputErrorLabel?.isHidden = true
    }
  }

  func textFieldDidEndEditing(_ textField: UITextField) {
    // 取消候选词时可能没有最后一次 editingChanged。
    guard deferredRebuild, textField === inputField else { return }
    handleInputChanged(textField)
  }

  private func showInputError(_ message: String) {
    inputErrorText = message
    if let label = inputErrorLabel {
      label.text = message
      label.isHidden = false
    }
    TiebaSceneHaptics.fire("action-fail")
    UIAccessibility.post(notification: .announcement, argument: message)
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    guard textField === inputField, textField.markedTextRange == nil else { return false }
    if activeTab == .keyword {
      add()
    } else {
      textField.resignFirstResponder()
    }
    return true
  }

  func textFieldDidBeginEditing(_ textField: UITextField) {
    DispatchQueue.main.async { [weak self] in
      self?.ensureInputVisible(animated: true)
    }
  }

  private func ensureInputVisible(animated: Bool) {
    guard let surface = inputSurface, surface.window != nil else { return }
    let rect = surface.convert(surface.bounds, to: scrollView)
      .insetBy(dx: 0, dy: -TiebaDesignSystem.Space.m)
    scrollView.scrollRectToVisible(rect, animated: animated && !TiebaReduceMotion.isEnabled)
  }

  private func add() {
    guard viewer == TiebaSession.activeUid, let inputField, inputField.markedTextRange == nil else { return }
    let raw = (inputField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty else {
      showInputError(activeTab == .keyword ? "请输入屏蔽关键词" : "请输入用户ID")
      return
    }
    if activeTab == .keyword {
      if isRegex, (try? NSRegularExpression(pattern: raw)) == nil {
        showInputError("请输入有效的正则表达式")
        return
      }
      if words.contains(where: { $0.keyword == raw }) {
        showInputError("该屏蔽词已在列表中")
        return
      }
      let word = TiebaBlockedWord(
        id: Self.timestampId(),
        keyword: raw,
        isRegex: isRegex,
        category: isWhitelist ? "whitelist" : "blacklist"
      )
      do {
        try TiebaBlockStore.add(word: word)
      } catch {
        showInputError(message(for: error))
        return
      }
      if !words.contains(where: { $0.keyword == raw }) { words.append(word) }
    } else {
      guard Self.isValidUid(raw) else {
        showInputError("用户ID无效：请输入纯数字的贴吧号")
        return
      }
      if users.contains(where: { $0.uid == raw }) {
        showInputError("该用户已在屏蔽列表中")
        return
      }
      let user = TiebaBlockedUser(id: Self.timestampId(), uid: raw)
      do {
        try TiebaBlockStore.add(user: user)
      } catch {
        showInputError(message(for: error))
        return
      }
      if !users.contains(where: { $0.uid == raw }) { users.append(user) }
    }
    input = ""
    inputErrorText = ""
    isRegex = false
    isWhitelist = false
    TiebaSceneHaptics.fire("action-success")
    rebuildContent(preservingOffset: true)
    ensureInputVisible(animated: false)
    UIAccessibility.post(notification: .layoutChanged, argument: self.inputField)
    UIAccessibility.post(notification: .announcement, argument: activeTab == .keyword ? "已添加屏蔽词" : "已屏蔽用户")
  }

  // MARK: - 本地移除

  /// 旧版 ConfirmationDialog 语义不变：标题「移除屏蔽项」+「确定要移除此屏蔽项吗？」+
  /// 删除（低饱和红危险确认）/取消；统一走 TiebaDestructiveConfirm。
  private func promptRemoveLocal(_ id: String) {
    let owner = viewer
    TiebaDestructiveConfirm.present(
      title: "移除屏蔽项",
      message: "确定要移除此屏蔽项吗？",
      confirmTitle: "删除",
      from: self
    ) { [weak self] in
      guard self?.viewer == owner else { return }
      self?.removeLocal(id)
    }
  }

  private func removeLocal(_ id: String) {
    let isWord = id.hasPrefix("word:")
    let target = String(id.dropFirst(isWord ? "word:".count : "user:".count))
    do {
      if isWord {
        try TiebaBlockStore.removeWord(id: target)
        words.removeAll { $0.id == target }
      } else {
        try TiebaBlockStore.removeUser(uid: target)
        users.removeAll { $0.uid == target }
      }
      TiebaSceneHaptics.fire("action-success")
      rebuildContent(preservingOffset: true)
      UIAccessibility.post(notification: .announcement, argument: isWord ? "已移除屏蔽词" : "已移除屏蔽用户")
    } catch {
      TiebaSceneHaptics.fire("action-fail")
      presentAlert("删除失败", message(for: error))
    }
  }

  // MARK: - 云端黑名单 / 屏蔽吧

  private func promptRemoveBlacklist(uid: String) {
    let owner = viewer
    guard removingUid == nil, let user = blacklist.first(where: { $0.uid == uid }) else { return }
    TiebaDestructiveConfirm.present(
      title: "解除云端黑名单",
      message: "确定要解除对「\(user.displayName)」的黑名单吗？",
      confirmTitle: "解除",
      from: self
    ) { [weak self] in
      guard self?.viewer == owner else { return }
      self?.removeBlacklist(uid)
    }
  }

  private func removeBlacklist(_ uid: String) {
    guard removingUid == nil else { return }
    removingUid = uid
    rebuildContent(preservingOffset: true)
    removeTask?.cancel()
    removeTask = Task { @MainActor [weak self] in
      do {
        try await TiebaSocialAPI.removeBlacklist(uid: uid)
        guard let self, !Task.isCancelled else { return }
        self.blacklist.removeAll { $0.uid == uid }
        TiebaSceneHaptics.fire("action-success")
        UIAccessibility.post(notification: .announcement, argument: "已解除云端黑名单")
      } catch {
        guard let self, !Task.isCancelled else { return }
        TiebaSceneHaptics.fire("action-fail")
        self.presentAlert("解除失败", self.message(for: error))
      }
      guard let self else { return }
      self.removingUid = nil
      self.removeTask = nil
      self.rebuildContent(preservingOffset: true)
    }
  }

  private func loadBlacklist() {
    blacklistTask?.cancel()
    blacklistState = .loading
    // 只有当前正看「屏蔽用户」分段才需要重刷内容；后台拉完/加载中不重建无关分段的整页。
    if activeTab == .user { rebuildContent(preservingOffset: true) }
    blacklistTask = Task { @MainActor [weak self] in
      do {
        let list = try await TiebaSocialAPI.blacklist()
        guard let self, !Task.isCancelled else { return }
        self.blacklist = list
        self.blacklistState = .loaded
      } catch {
        guard let self, !Task.isCancelled else { return }
        self.blacklistState = .failed
      }
      guard let self else { return }
      self.blacklistTask = nil
      if self.activeTab == .user { self.rebuildContent(preservingOffset: true) }
    }
  }

  private func loadDislikeForums() {
    dislikeTask?.cancel()
    dislikeState = .loading
    if activeTab == .forums { rebuildContent(preservingOffset: true) }
    dislikeTask = Task { @MainActor [weak self] in
      do {
        let list = try await TiebaSocialAPI.dislikeForums(pn: 1, rn: 50)
        guard let self, !Task.isCancelled else { return }
        self.dislikeForums = list
        self.dislikeState = .loaded
      } catch {
        guard let self, !Task.isCancelled else { return }
        self.dislikeState = .failed
      }
      guard let self else { return }
      self.dislikeTask = nil
      if self.activeTab == .forums {
        self.rebuildContent(preservingOffset: true)
        self.ensureDislikeForumAvatars()
      }
    }
  }

  private func ensureDislikeForumAvatars() {
    let pending = TiebaForumAvatarCache.entries(
      from: dislikeForums.map { (forumId: $0.fid, forumName: $0.fname) }
    )
    guard !pending.isEmpty else { return }
    TiebaForumAvatarCache.shared.ensure(entries: pending) { [weak self] in
      guard let self, self.activeTab == .forums, case .loaded = self.dislikeState else { return }
      self.dislikeAvatarWork?.cancel()
      let work = DispatchWorkItem { [weak self] in
        guard let self, self.activeTab == .forums, self.view.window != nil else { return }
        self.dislikeAvatarWork = nil
        self.rebuildContent(preservingOffset: true)
      }
      self.dislikeAvatarWork = work
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }
  }

  // MARK: - 工具

  private func presentAlert(_ title: String, _ message: String) {
    guard presentedViewController == nil else { return }
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "确定", style: .default))
    present(alert, animated: true)
  }

  /// 旧文案约定：无服务端/本地错误描述时用「网络错误，请稍后重试」。
  private func message(for error: Error) -> String {
    (error as? LocalizedError)?.errorDescription ?? "网络错误，请稍后重试"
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

  /// 把键盘遮挡折进底部安全区：滚动内容/输入框随键盘抬高，可滚到键盘上方。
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
    } completion: { [weak self] _ in
      guard let self, self.inputField?.isFirstResponder == true else { return }
      self.ensureInputVisible(animated: true)
    }
  }

  /// 贴吧号：1…20 位 ASCII 数字（与搜索页 uid 精准命中口径一致）。
  private static func isValidUid(_ text: String) -> Bool {
    (1...20).contains(text.count) && text.allSatisfy { $0.isASCII && $0.isNumber }
  }

  /// 原 id: Date.now().toString()
  private static func timestampId() -> String {
    String(Int(Date().timeIntervalSince1970 * 1000))
  }
}

// MARK: - 输入容器表面（10 圆角 / 细边 / 浅色表面）

final class TiebaBlockInputSurfaceView: UIView {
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
    ]) { (view: TiebaBlockInputSurfaceView, _: UITraitCollection) in
      view.applyTheme()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme() {
    let theme = TiebaChromeTheme.current
    backgroundColor = theme.surface(.secondary)
    layer.borderWidth = max(
      TiebaDesignSystem.Surface.borderWidth(
        displayScale: traitCollection.displayScale > 0 ? traitCollection.displayScale : 3),
      0.5)
    layer.borderColor = TiebaSelectionTone.fieldBorder.resolvedColor(with: traitCollection).cgColor
  }
}

// MARK: - 开关行（正则 / 白名单）

final class TiebaBlockToggleRowView: UIControl {
  let toggle = UISwitch()
  private let label = UILabel()
  private let separator = TiebaProfileHairlineView()
  private let onChange: (Bool) -> Void

  init(title: String, isOn: Bool, showsSeparator: Bool = true, onChange: @escaping (Bool) -> Void) {
    self.onChange = onChange
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    label.translatesAutoresizingMaskIntoConstraints = false
    label.text = title
    label.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = .label
    label.numberOfLines = 0
    label.lineBreakMode = .byWordWrapping
    label.isAccessibilityElement = false
    addSubview(label)
    toggle.translatesAutoresizingMaskIntoConstraints = false
    toggle.isOn = isOn
    toggle.onTintColor = TiebaChromeTheme.current.tint
    toggle.accessibilityLabel = title
    toggle.addTarget(self, action: #selector(handleToggle), for: .valueChanged)
    isAccessibilityElement = false
    addTarget(self, action: #selector(toggleRow), for: .touchUpInside)
    addSubview(toggle)
    separator.isHidden = !showsSeparator
    addSubview(separator)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      label.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      label.bottomAnchor.constraint(
        lessThanOrEqualTo: bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      label.centerYAnchor.constraint(equalTo: centerYAnchor),
      label.trailingAnchor.constraint(
        lessThanOrEqualTo: toggle.leadingAnchor, constant: -TiebaDesignSystem.Space.ms),
      toggle.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      toggle.centerYAnchor.constraint(equalTo: centerYAnchor),
      toggle.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 4),
      toggle.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -4),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
      separator.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      separator.trailingAnchor.constraint(equalTo: trailingAnchor),
      separator.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme() {
    label.textColor = .label
    toggle.onTintColor = TiebaChromeTheme.current.tint
    separator.applyTheme()
  }

  @objc private func toggleRow() {
    guard toggle.isEnabled else { return }
    toggle.setOn(!toggle.isOn, animated: !TiebaReduceMotion.isEnabled)
    handleToggle()
  }

  @objc private func handleToggle() {
    onChange(toggle.isOn)
  }
}

// MARK: - 轻量内联提示（空态上下文）

final class TiebaBlockInlineHintView: UIView {
  private let iconView = UIImageView()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()

  init(icon: String, title: String, subtitle: String) {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.image = UIImage(
      systemName: icon,
      withConfiguration: UIImage.SymbolConfiguration(
        pointSize: TiebaDesignSystem.Typography.titleLarge, weight: .regular))
    iconView.contentMode = .scaleAspectFit
    iconView.tintColor = TiebaSelectionTone.tertiaryText
    iconView.isAccessibilityElement = false
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .semibold)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.text = title
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    subtitleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = TiebaSelectionTone.secondaryText
    subtitleLabel.text = subtitle
    subtitleLabel.numberOfLines = 0
    subtitleLabel.lineBreakMode = .byWordWrapping
    let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
    textStack.axis = .vertical
    textStack.alignment = .leading
    textStack.spacing = TiebaDesignSystem.Space.xs
    let stack = UIStackView(arrangedSubviews: [iconView, textStack])
    stack.axis = .horizontal
    stack.alignment = .top
    stack.spacing = TiebaDesignSystem.Space.ms
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      iconView.widthAnchor.constraint(equalToConstant: 28),
      iconView.heightAnchor.constraint(equalToConstant: 32),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    isAccessibilityElement = true
    accessibilityLabel = "\(title)，\(subtitle)"
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme() {
    iconView.tintColor = TiebaSelectionTone.tertiaryText
    titleLabel.textColor = .label
    subtitleLabel.textColor = TiebaSelectionTone.secondaryText
  }
}

// MARK: - 屏蔽词流式标签（6 圆角 / 44 命中 / 删除 + 长按）

final class TiebaBlockTagFlowView: UIView {
  struct Model {
    let id: String
    let keyword: String
    let isRegex: Bool
    let isWhitelist: Bool

    var displayText: String {
      var text = keyword
      if isRegex { text += " · 正则" }
      if isWhitelist { text += " · 白名单" }
      return text
    }
  }

  private var models: [Model] = []
  private var chips: [TiebaBlockWordChip] = []
  private var heightConstraint: NSLayoutConstraint?
  private var computedHeight: CGFloat = 44
  private var traitRegistration: UITraitChangeRegistration?
  private let onRemove: (String) -> Void

  init(models: [Model], onRemove: @escaping (String) -> Void) {
    self.models = models
    self.onRemove = onRemove
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    clipsToBounds = false
    for model in models {
      let chip = TiebaBlockWordChip(
        text: model.displayText,
        accessibilityLabel: model.displayText,
        onRemove: { [weak self] in self?.onRemove(model.id) }
      )
      addSubview(chip)
      chips.append(chip)
    }
    let height = heightAnchor.constraint(equalToConstant: 44)
    heightConstraint = height
    height.isActive = true
    height.priority = .required
    setContentCompressionResistancePriority(.required, for: .vertical)
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (view: TiebaBlockTagFlowView, _: UITraitCollection) in
      view.applyTypography()
      view.setNeedsLayout()
      view.superview?.setNeedsLayout()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme() {
    for chip in chips { chip.applyTheme() }
  }

  func applyTypography() {
    for chip in chips { chip.applyTypography() }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let width = bounds.width
    guard width > 0 else { return }
    let spacing = TiebaDesignSystem.Space.s
    let minHeight: CGFloat = 44
    var x: CGFloat = 0
    var y: CGFloat = 0
    var rowHeight: CGFloat = 0
    var computed: CGFloat = 0
    for chip in chips {
      let size = chip.measuredSize(maxWidth: width)
      if x > 0, x + size.width > width + 0.5 {
        x = 0
        y += rowHeight + spacing
        rowHeight = 0
      }
      chip.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
      chip.setNeedsLayout()
      x += size.width + spacing
      rowHeight = max(rowHeight, size.height)
      computed = y + rowHeight
    }
    let finalHeight = max(minHeight, ceil(chips.isEmpty ? minHeight : computed))
    if abs(finalHeight - computedHeight) > 0.5 || abs((heightConstraint?.constant ?? 0) - finalHeight) > 0.5 {
      computedHeight = finalHeight
      heightConstraint?.constant = finalHeight
      invalidateIntrinsicContentSize()
    }
  }

  override var intrinsicContentSize: CGSize {
    CGSize(width: UIView.noIntrinsicMetric, height: computedHeight)
  }
}

/// 单个屏蔽词标签：6 圆角浅色底 + 1px 细边；整块命中区 ≥44；× 删除 / 长按删除。
final class TiebaBlockWordChip: UIView {
  private let titleLabel = UILabel()
  private let deleteButton = TiebaBlockHitButton(type: .system)
  private var traitRegistration: UITraitChangeRegistration?
  private let onRemove: () -> Void

  private static let labelLeading: CGFloat = 12
  private static let trailingReserve: CGFloat = 46
  private static let deleteWidth: CGFloat = 44
  private static let verticalPadding: CGFloat = 20
  private static var font: UIFont {
    TiebaSimpleText.font(size: TiebaDesignSystem.Typography.action, weight: .regular)
  }

  init(text: String, accessibilityLabel: String, onRemove: @escaping () -> Void) {
    self.onRemove = onRemove
    super.init(frame: .zero)
    layer.cornerRadius = TiebaDesignSystem.Radius.micro
    layer.cornerCurve = .continuous
    clipsToBounds = false

    titleLabel.font = Self.font
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.text = text
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.isAccessibilityElement = true
    addSubview(titleLabel)

    deleteButton.setImage(
      UIImage(
        systemName: "xmark",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)),
      for: .normal)
    deleteButton.tintColor = TiebaSelectionTone.secondaryText
    deleteButton.accessibilityLabel = "移除屏蔽词 \(accessibilityLabel)"
    deleteButton.isPointerInteractionEnabled = true
    deleteButton.addTarget(self, action: #selector(handleRemove), for: .touchUpInside)
    addSubview(deleteButton)

    let press = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
    press.minimumPressDuration = 0.45
    addGestureRecognizer(press)

    isAccessibilityElement = false
    applyTheme()
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self,
      UITraitDisplayScale.self,
    ]) { (view: TiebaBlockWordChip, _: UITraitCollection) in
      view.applyTheme()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTypography() {
    titleLabel.font = Self.font
  }

  func applyTheme() {
    let theme = TiebaChromeTheme.current
    backgroundColor = theme.surface(.secondary)
    layer.borderWidth = max(
      TiebaDesignSystem.Surface.borderWidth(
        displayScale: traitCollection.displayScale > 0 ? traitCollection.displayScale : 3),
      0.5)
    layer.borderColor = TiebaSelectionTone.fieldBorder.resolvedColor(with: traitCollection).cgColor
    titleLabel.textColor = .label
    deleteButton.tintColor = TiebaSelectionTone.secondaryText
  }

  func measuredSize(maxWidth: CGFloat) -> CGSize {
    let font = Self.font
    let text = titleLabel.text ?? ""
    let fullTextWidth = ceil(
      (text as NSString).size(withAttributes: [.font: font]).width)
    let textAvailableWidth: CGFloat
    let width: CGFloat
    let rect: CGRect
    if fullTextWidth + Self.labelLeading + Self.trailingReserve <= maxWidth {
      textAvailableWidth = fullTextWidth
      width = max(60, fullTextWidth + Self.labelLeading + Self.trailingReserve)
      rect = CGRect(x: 0, y: 0, width: fullTextWidth, height: ceil(font.lineHeight))
    } else {
      textAvailableWidth = max(1, maxWidth - Self.labelLeading - Self.trailingReserve)
      width = maxWidth
      rect = (text as NSString).boundingRect(
        with: CGSize(width: textAvailableWidth, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading],
        attributes: [.font: font],
        context: nil
      )
    }
    let textHeight = ceil(rect.height)
    let height = max(44, textHeight + Self.verticalPadding)
    return CGSize(width: ceil(width), height: height)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let deleteW = Self.deleteWidth
    deleteButton.frame = CGRect(
      x: bounds.width - deleteW - 2, y: 0, width: deleteW, height: bounds.height)
    let textWidth = max(0, bounds.width - Self.labelLeading - Self.trailingReserve)
    let font = Self.font
    let text = titleLabel.text ?? ""
    let measured = (text as NSString).boundingRect(
      with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading],
      attributes: [.font: font],
      context: nil
    )
    let textHeight = min(bounds.height, ceil(measured.height))
    let singleHeight = ceil(font.lineHeight)
    let height = min(bounds.height, max(textHeight, singleHeight))
    titleLabel.frame = CGRect(
      x: Self.labelLeading,
      y: (bounds.height - height) / 2,
      width: textWidth,
      height: height
    )
  }

  @objc private func handleRemove() {
    onRemove()
  }

  @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
    guard gesture.state == .began else { return }
    TiebaSceneHaptics.fire("press")
    onRemove()
  }
}

// MARK: - 本地屏蔽用户行（44 头像 + 用户名；长按 / 菜单移除）

final class TiebaBlockLocalUserRowView: UIView, UIContextMenuInteractionDelegate {
  private let avatar = TiebaForumAvatarView(size: 44)
  private let nameLabel = UILabel()
  private let detailLabel = UILabel()
  private let separator = TiebaProfileHairlineView()
  private var onRemove: (() -> Void)?

  init(user: TiebaBlockedUser, showsSeparator: Bool, onRemove: @escaping () -> Void) {
    self.onRemove = onRemove
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    let username = (user.username ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let title = username.isEmpty ? user.uid : username
    let detail = username.isEmpty ? "" : "UID \(user.uid)"
    let remove = UIButton(type: .system)
    remove.setTitle("移除", for: .normal)
    remove.accessibilityLabel = "移除屏蔽用户\(title)"
    remove.translatesAutoresizingMaskIntoConstraints = false
    remove.setContentCompressionResistancePriority(.required, for: .horizontal)
    remove.addAction(UIAction { [weak self] _ in self?.onRemove?() }, for: .touchUpInside)
    addSubview(remove)
    NSLayoutConstraint.activate([
      remove.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      remove.centerYAnchor.constraint(equalTo: centerYAnchor),
      remove.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
      remove.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      remove.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 4),
    ])
    avatar.translatesAutoresizingMaskIntoConstraints = false
    avatar.configure(url: "", initial: String(title.prefix(1)))
    addSubview(avatar)

    nameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .medium)
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.text = title
    nameLabel.numberOfLines = 0
    nameLabel.lineBreakMode = .byWordWrapping
    detailLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular)
    detailLabel.adjustsFontForContentSizeCategory = true
    detailLabel.textColor = TiebaSelectionTone.secondaryText
    detailLabel.text = detail
    detailLabel.numberOfLines = 0
    detailLabel.lineBreakMode = .byWordWrapping
    detailLabel.isHidden = detail.isEmpty
    let textStack = UIStackView(arrangedSubviews: [nameLabel, detailLabel])
    textStack.axis = .vertical
    textStack.alignment = .leading
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(textStack)

    separator.isHidden = !showsSeparator
    addSubview(separator)
    NSLayoutConstraint.activate([
      avatar.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      avatar.centerYAnchor.constraint(equalTo: centerYAnchor),
      avatar.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.leadingAnchor.constraint(
        equalTo: avatar.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.trailingAnchor.constraint(equalTo: remove.leadingAnchor, constant: -8),
      textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
      textStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.bottomAnchor.constraint(
        lessThanOrEqualTo: bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 68),
      separator.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      separator.trailingAnchor.constraint(equalTo: trailingAnchor),
      separator.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    let menu = UIContextMenuInteraction(delegate: self)
    addInteraction(menu)
    isAccessibilityElement = true
    accessibilityLabel = detail.isEmpty ? title : "\(title)，\(detail)"
    accessibilityTraits = .staticText
    accessibilityCustomActions = [
      UIAccessibilityCustomAction(name: "移除屏蔽用户") { [weak self] _ in
        self?.onRemove?()
        return true
      }
    ]
    applyTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme() {
    nameLabel.textColor = .label
    detailLabel.textColor = TiebaSelectionTone.secondaryText
    separator.applyTheme()
  }

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configurationForMenuAtLocation location: CGPoint
  ) -> UIContextMenuConfiguration? {
    UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
      guard let self else { return nil }
      let remove = UIAction(
        title: "移除屏蔽用户",
        image: UIImage(systemName: "trash"),
        attributes: .destructive
      ) { _ in
        TiebaSceneHaptics.fire("destructive")
        self.onRemove?()
      }
      return UIMenu(title: "", children: [remove])
    }
  }
}

// MARK: - 云端黑名单行（44 头像 + 名称 + 解除按钮）

final class TiebaBlockCloudUserRowView: UIView {
  private let avatar = TiebaForumAvatarView(size: 44)
  private let nameLabel = UILabel()
  private let detailLabel = UILabel()
  private let removeButton = TiebaBlockHitButton(type: .system)
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let separator = TiebaProfileHairlineView()

  init(
    user: TiebaSocialAPI.BlacklistUser,
    showsSeparator: Bool,
    isBusy: Bool,
    isEnabled: Bool,
    onRemove: @escaping () -> Void
  ) {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    let url = TiebaSimpleRowParser.avatarURL(user.portrait)?.absoluteString ?? ""
    avatar.translatesAutoresizingMaskIntoConstraints = false
    avatar.configure(url: url, initial: String(user.displayName.prefix(1)))
    addSubview(avatar)

    nameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .medium)
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.text = user.displayName
    nameLabel.numberOfLines = 0
    nameLabel.lineBreakMode = .byWordWrapping
    detailLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular)
    detailLabel.adjustsFontForContentSizeCategory = true
    detailLabel.textColor = TiebaSelectionTone.secondaryText
    detailLabel.text = Self.blacklistDetail(user)
    detailLabel.numberOfLines = 0
    detailLabel.lineBreakMode = .byWordWrapping
    detailLabel.isHidden = detailLabel.text?.isEmpty != false
    let textStack = UIStackView(arrangedSubviews: [nameLabel, detailLabel])
    textStack.axis = .vertical
    textStack.alignment = .leading
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(textStack)

    removeButton.translatesAutoresizingMaskIntoConstraints = false
    removeButton.setImage(
      UIImage(
        systemName: "trash",
        withConfiguration: UIImage.SymbolConfiguration(
          pointSize: TiebaDesignSystem.Typography.body, weight: .regular)),
      for: .normal)
    removeButton.tintColor = TiebaDangerTone.foreground
    removeButton.accessibilityLabel = "解除对\(user.displayName)的黑名单"
    removeButton.isEnabled = isEnabled
    removeButton.isHidden = isBusy
    removeButton.addAction(UIAction { _ in
      TiebaSceneHaptics.fire("destructive")
      onRemove()
    }, for: .touchUpInside)
    addSubview(removeButton)
    spinner.translatesAutoresizingMaskIntoConstraints = false
    spinner.hidesWhenStopped = true
    spinner.color = TiebaSelectionTone.secondaryText
    spinner.isHidden = !isBusy
    if isBusy { spinner.startAnimating() }
    addSubview(spinner)

    separator.isHidden = !showsSeparator
    addSubview(separator)
    NSLayoutConstraint.activate([
      avatar.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      avatar.centerYAnchor.constraint(equalTo: centerYAnchor),
      avatar.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.leadingAnchor.constraint(
        equalTo: avatar.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.trailingAnchor.constraint(
        lessThanOrEqualTo: removeButton.leadingAnchor, constant: -TiebaDesignSystem.Space.s),
      textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
      textStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.bottomAnchor.constraint(
        lessThanOrEqualTo: bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      removeButton.trailingAnchor.constraint(equalTo: trailingAnchor),
      removeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
      removeButton.widthAnchor.constraint(equalToConstant: 48),
      removeButton.heightAnchor.constraint(equalToConstant: 48),
      spinner.centerXAnchor.constraint(equalTo: removeButton.centerXAnchor),
      spinner.centerYAnchor.constraint(equalTo: removeButton.centerYAnchor),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 68),
      separator.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      separator.trailingAnchor.constraint(equalTo: trailingAnchor),
      separator.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    applyTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme() {
    nameLabel.textColor = .label
    detailLabel.textColor = TiebaSelectionTone.secondaryText
    removeButton.tintColor = TiebaDangerTone.foreground
    separator.applyTheme()
  }

  private static func blacklistDetail(_ user: TiebaSocialAPI.BlacklistUser) -> String {
    var base = (!user.userName.isEmpty && !user.nickName.isEmpty)
      ? "@\(user.userName)" : "UID \(user.uid)"
    let type = blacklistTypeLabel(user.btype)
    if !type.isEmpty { base += " · \(type)" }
    return base
  }

  /// 原 blacklistTypeLabel：btype 位串 → 中文标签。
  private static func blacklistTypeLabel(_ btype: String) -> String {
    let map = ["FOLLOW": "禁关注", "INTERACT": "禁互动", "CHAT": "禁聊天"]
    return btype.split(separator: ",").map { map[String($0)] ?? String($0) }.joined(separator: "/")
  }
}

// MARK: - 云端屏蔽吧行（44 头像 + 吧名 + 元信息）

final class TiebaBlockCloudForumRowView: UIView {
  private let avatar = TiebaForumAvatarView(size: 44)
  private let nameLabel = UILabel()
  private let detailLabel = UILabel()
  private let separator = TiebaProfileHairlineView()

  init(forum: TiebaSocialAPI.DislikeForum, showsSeparator: Bool) {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    let key = TiebaForumAvatarCache.key(forumId: forum.fid, forumName: forum.fname) ?? ""
    let avatarURL = TiebaForumAvatarCache.shared.cached(key: key)
    avatar.translatesAutoresizingMaskIntoConstraints = false
    avatar.configure(url: avatarURL, initial: String(forum.fname.prefix(1)))
    addSubview(avatar)

    nameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .medium)
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.text = forum.fname
    nameLabel.numberOfLines = 0
    nameLabel.lineBreakMode = .byWordWrapping
    detailLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular)
    detailLabel.adjustsFontForContentSizeCategory = true
    detailLabel.textColor = TiebaSelectionTone.secondaryText
    detailLabel.text =
      "\(TiebaForumFormat.count(forum.memberNum)) 成员 · \(TiebaForumFormat.count(forum.postNum)) 帖子\n需在贴吧客户端解除"
    detailLabel.numberOfLines = 0
    detailLabel.lineBreakMode = .byWordWrapping
    let textStack = UIStackView(arrangedSubviews: [nameLabel, detailLabel])
    textStack.axis = .vertical
    textStack.alignment = .leading
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(textStack)

    separator.isHidden = !showsSeparator
    addSubview(separator)
    NSLayoutConstraint.activate([
      avatar.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      avatar.centerYAnchor.constraint(equalTo: centerYAnchor),
      avatar.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.leadingAnchor.constraint(
        equalTo: avatar.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
      textStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.bottomAnchor.constraint(
        lessThanOrEqualTo: bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 68),
      separator.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: TiebaDesignSystem.Space.m),
      separator.trailingAnchor.constraint(equalTo: trailingAnchor),
      separator.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    applyTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func applyTheme() {
    nameLabel.textColor = .label
    detailLabel.textColor = TiebaSelectionTone.secondaryText
    separator.applyTheme()
  }
}

/// 命中区 ≥44 的轻量按钮（视觉尺寸不变，透明扩展命中）。
final class TiebaBlockHitButton: UIButton {
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    let dx = max(44 - bounds.width, 0) / 2
    let dy = max(44 - bounds.height, 0) / 2
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }
}
