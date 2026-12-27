// 吧内搜索：接入统一子页壳（上下文栏 + 16/700 内容列），结构对齐全站搜索。
// - 顶栏保留系统返回 + 路由标题「吧内搜索」；上下文栏内追加一段 44pt 搜索框
//   （统一 elevated 表面 + 10pt 圆角 + 放大镜 + 16pt 输入 + 清除/取消 ≥44pt）。
// - 只有帖子一个真实范围（TiebaSearchAPI.posts 仅支持 fname + st/tt），不绘假分段；
//   结果摘要行显示关键词与已加载数量，排序（时间/相关性）与筛选（全部/仅主题贴）
//   均为服务端真实参数，走紧凑 UIMenu。
// - 历史/直接搜索覆盖层与全站搜索共用 TiebaSearchHistoryView；结果走原
//   TiebaKindListContentView + TiebaRowPageDriver，过滤/去重/300 上限/翻页/footer/
//   取消/键盘内白/登录守卫与深链语义原样保留。
import UIKit

/// 固定顶栏用字体：跟随 Dynamic Type 与应用字号，但封顶避免把 44pt 搜索框撑破裁字。
@MainActor
private func forumSearchChromeFont(
  size: CGFloat,
  weight: UIFont.Weight,
  maximum: CGFloat
) -> UIFont {
  TiebaSearchFieldStyle.cappedFont(size: size, weight: weight, maximum: maximum)
}

final class TiebaForumSearchViewController: TiebaForumSubpageViewController {
  // MARK: - 上下文栏内的搜索行

  private let searchRow = UIView()
  private let searchInput = TiebaSearchInputView()
  private var searchField: UITextField { searchInput.textField }
  private let cancelButton = TiebaForumHitTargetButton(type: .system)

  // MARK: - 结果摘要行

  private let summaryBar = UIView()
  private let summaryColumnGuide = UILayoutGuide()
  private let summaryLabel = UILabel()
  private let sortButton = TiebaForumHitTargetButton(type: .system)
  private let filterButton = TiebaForumHitTargetButton(type: .system)
  private let summaryTrailingStack = UIStackView()
  private let summaryHairline = TiebaForumHairlineView(tone: .separator)
  private var summaryHeightConstraint: NSLayoutConstraint?

  // MARK: - 内容

  private let list = TiebaKindListContentView()
  private lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "forum-search")
  private let stateView = TiebaStateContentView()
  private let historyView = TiebaSearchHistoryView()
  private let pill = TiebaPhotoBrowserPillView()

  // MARK: - 状态

  private var hits: [TiebaSearchAPI.PostHit] = []
  private var history: [TiebaSearchHistory.Item] = []
  private var keyword = ""
  private var hasSearched = false
  private var sortType = 1
  private var filterType = 2
  private var pendingConditions: (sort: Int, filter: Int)?
  private var page = 1
  private var hasMore = false
  private var isLoading = false
  /// 翻页数据到位后等列表真正 land 再收 footer（避免 spinner 先消失、行后到）。
  private var loadMoreAwaitingLand = false
  private var requestSeq = 0
  private var isUserRefresh = false
  private var historyExpanded = true
  private var searchTask: Task<Void, Never>?
  private var historyTask: Task<Void, Never>?
  private var lastLayoutWidth: CGFloat = 0
  private var lastLayoutInsetBottom: CGFloat = -1
  private var keyboardOverlap: CGFloat = 0
  private var didAutoFocusSearchBar = false
  private var isCommitting = false
  /// 最近一次提交的空/错/加载态；编辑覆盖层收起后按它恢复，不在编辑结束误闪空态。
  private var committedState: TiebaState?
  private var traitRegistration: UITraitChangeRegistration?
  private var chromeTraitRegistration: UITraitChangeRegistration?
  private var preferenceObservation: TiebaPreferenceObservation?

  private static let maxHistory = 10
  /// 搜索结果列表上限：翻页去重后不再无限累积行模型/富文本（与吧页 200 / 帖页 400 同纪律）。
  private static let maxHits = 300

  init(name: String, forumId: String) {
    let normalized = name.tiebaForumName
    let trimmedId = forumId.trimmingCharacters(in: .whitespacesAndNewlines)
    // 与旧实现 / 历史表同一口径：没有显式 forumId 时用规范吧名作为本吧历史作用域。
    let resolvedId = trimmedId.isEmpty ? normalized : trimmedId
    super.init(name: name, forumId: resolvedId, subpageDescription: "吧内帖子搜索")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  isolated deinit {
    searchTask?.cancel()
    historyTask?.cancel()
    NotificationCenter.default.removeObserver(self)
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    buildSearchRow()
    buildContent()
    contextBar.setAccessory(searchRow)
    configureHistoryView()
    registerChromeTraits()
    preferenceObservation = TiebaPreferenceChange.observe(keys: [
      TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey,
      TiebaTypography.followsBodyKey, TiebaTypography.legacyScaleKey,
      "imageLoadType", "hideMedia", "imageGridLayout", "showBothUsername", "timestampStyle",
    ]) { [weak self] in
      guard let self, self.isViewLoaded else { return }
      self.handleContentSizeChange()
    }
    setupSummaryButtons()
    applyTheme()
    rebuildMenus()
    updateSummaryChrome()
    list.isHidden = true
    stateView.isHidden = true
    historyView.isHidden = false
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
    applyHistory([])
    refreshHistory()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard !didAutoFocusSearchBar, !hasSearched else { return }
    didAutoFocusSearchBar = true
    DispatchQueue.main.async { [weak self] in
      guard let self, self.view.window != nil, !self.hasSearched else { return }
      self.searchField.becomeFirstResponder()
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // 行宽契约 = 列表宽 − 2×horizontalInset（内缩含内容列居中留白）。
    let width = list.bounds.width - list.horizontalInset * 2
    if width.isFinite, width > 0, abs(width - lastLayoutWidth) > 0.5 {
      lastLayoutWidth = width
      driver.updateWidth(width)
    }
    applyListBottomInset()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    guard isViewLoaded else { return }
    applyListBottomInset()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed else {
      return
    }
    searchTask?.cancel()
    historyTask?.cancel()
  }

  // MARK: - 构建

  private func buildSearchRow() {
    searchInput.onTextChange = { [weak self] _ in
      self?.handleSearchTextChange()
    }
    searchInput.onReturn = { [weak self] text in
      self?.commit(text)
    }
    searchInput.onClear = { [weak self] in
      guard let self else { return }
      TiebaSceneHaptics.fire("press")
      self.searchField.becomeFirstResponder()
    }
    searchInput.onEditingChanged = { [weak self] editing in
      self?.handleSearchEditingChanged(editing)
    }

    cancelButton.translatesAutoresizingMaskIntoConstraints = false
    cancelButton.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      TiebaSceneHaptics.fire("press")
      let text = (self.searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      if text.isEmpty {
        self.searchField.resignFirstResponder()
        TiebaNavigator.shared.goBack()
        return
      }
      self.searchInput.setText("")
      self.resetForClearedQuery()
      self.searchField.resignFirstResponder()
    }, for: .touchUpInside)

    searchRow.addSubview(searchInput)
    searchRow.addSubview(cancelButton)

    NSLayoutConstraint.activate([
      searchInput.leadingAnchor.constraint(equalTo: searchRow.leadingAnchor),
      searchInput.topAnchor.constraint(equalTo: searchRow.topAnchor),
      searchInput.bottomAnchor.constraint(equalTo: searchRow.bottomAnchor),
      searchInput.heightAnchor.constraint(equalToConstant: 44),

      cancelButton.leadingAnchor.constraint(
        equalTo: searchInput.trailingAnchor, constant: TiebaDesignSystem.Space.xs),
      cancelButton.trailingAnchor.constraint(equalTo: searchRow.trailingAnchor),
      cancelButton.topAnchor.constraint(equalTo: searchRow.topAnchor),
      cancelButton.bottomAnchor.constraint(equalTo: searchRow.bottomAnchor),
      cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
      cancelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
  }

  private func buildContent() {
    summaryBar.translatesAutoresizingMaskIntoConstraints = false
    summaryBar.clipsToBounds = true
    summaryBar.isHidden = true
    summaryBar.addLayoutGuide(summaryColumnGuide)

    summaryLabel.translatesAutoresizingMaskIntoConstraints = false
    summaryLabel.numberOfLines = 1
    summaryLabel.lineBreakMode = .byTruncatingTail
    summaryLabel.adjustsFontForContentSizeCategory = true
    summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    summaryTrailingStack.translatesAutoresizingMaskIntoConstraints = false
    summaryTrailingStack.axis = .horizontal
    summaryTrailingStack.alignment = .center
    summaryTrailingStack.spacing = TiebaDesignSystem.Space.xs
    summaryTrailingStack.addArrangedSubview(sortButton)
    summaryTrailingStack.addArrangedSubview(filterButton)

    summaryBar.addSubview(summaryLabel)
    summaryBar.addSubview(summaryTrailingStack)
    summaryBar.addSubview(summaryHairline)
    // 先在共同祖先下挂载，再激活 summaryBar ↔ contentHost 的外部约束。
    contentHost.addSubview(summaryBar)

    let columnFill = summaryColumnGuide.widthAnchor.constraint(
      equalTo: summaryBar.widthAnchor, constant: -TiebaDesignSystem.Space.m * 2)
    columnFill.priority = UILayoutPriority(999)
    let height = summaryBar.heightAnchor.constraint(equalToConstant: 0)
    summaryHeightConstraint = height

    let centerGuide = summaryColumnGuide
    NSLayoutConstraint.activate([
      summaryBar.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
      summaryBar.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
      summaryBar.topAnchor.constraint(equalTo: contentHost.topAnchor),
      height,

      centerGuide.centerXAnchor.constraint(equalTo: summaryBar.centerXAnchor),
      centerGuide.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - TiebaDesignSystem.Space.m * 2),
      columnFill,
      centerGuide.leadingAnchor.constraint(
        greaterThanOrEqualTo: summaryBar.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      centerGuide.topAnchor.constraint(equalTo: summaryBar.topAnchor),
      centerGuide.bottomAnchor.constraint(equalTo: summaryBar.bottomAnchor),

      summaryLabel.leadingAnchor.constraint(equalTo: centerGuide.leadingAnchor),
      summaryLabel.centerYAnchor.constraint(equalTo: summaryBar.centerYAnchor),
      summaryLabel.trailingAnchor.constraint(
        lessThanOrEqualTo: summaryTrailingStack.leadingAnchor, constant: -TiebaDesignSystem.Space.s),

      summaryTrailingStack.trailingAnchor.constraint(equalTo: centerGuide.trailingAnchor),
      summaryTrailingStack.centerYAnchor.constraint(equalTo: summaryBar.centerYAnchor),

      sortButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      sortButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
      filterButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      filterButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),

      summaryHairline.leadingAnchor.constraint(equalTo: summaryBar.leadingAnchor),
      summaryHairline.trailingAnchor.constraint(equalTo: summaryBar.trailingAnchor),
      summaryHairline.bottomAnchor.constraint(equalTo: summaryBar.bottomAnchor),
    ])

    list.translatesAutoresizingMaskIntoConstraints = false
    stateView.translatesAutoresizingMaskIntoConstraints = false
    historyView.translatesAutoresizingMaskIntoConstraints = false
    pill.translatesAutoresizingMaskIntoConstraints = false
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.skeletonVariant = .thread
    stateView.skeletonCount = 6
    stateView.skeletonInsets = UIEdgeInsets(
      top: TiebaDesignSystem.Space.s, left: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.l, right: TiebaDesignSystem.Space.m)
    stateView.onButtonPress = { [weak self] _ in self?.runSearch(reset: true) }
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    list.pageBackgroundOverride = TiebaListAppearance.pageBackground
    list.showsSimpleRowHairlines = true

    contentHost.addSubview(list)
    contentHost.addSubview(stateView)
    contentHost.addSubview(historyView)
    contentHost.addSubview(pill)
    NSLayoutConstraint.activate([
      list.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
      list.topAnchor.constraint(equalTo: summaryBar.bottomAnchor),
      list.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: summaryBar.bottomAnchor),
      stateView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
      historyView.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
      historyView.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
      historyView.topAnchor.constraint(equalTo: contentHost.topAnchor),
      historyView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
      pill.centerXAnchor.constraint(equalTo: contentHost.centerXAnchor),
      pill.bottomAnchor.constraint(
        equalTo: contentHost.safeAreaLayoutGuide.bottomAnchor,
        constant: -TiebaDesignSystem.Space.m),
      pill.widthAnchor.constraint(lessThanOrEqualTo: contentHost.widthAnchor, multiplier: 0.82),
      pill.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.floatingMaxWidth),
    ])
  }

  private func configureHistoryView() {
    historyView.onSelect = { [weak self] text in self?.commit(text) }
    historyView.onDelete = { [weak self] text in self?.confirmDeleteHistory(text) }
    historyView.onClear = { [weak self] in self?.clearHistory() }
    historyView.onDirectSearch = { [weak self] text in self?.commit(text) }
    historyView.onToggleExpand = { [weak self] in
      guard let self else { return }
      self.historyExpanded.toggle()
      // 展开态只是内存数据的展示开关：直接重用已加载历史，不再读盘/走异步任务。
      self.applyHistory(self.history)
    }
  }

  private func registerChromeTraits() {
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaForumSearchViewController, _: UITraitCollection) in
      controller.handleContentSizeChange()
    }
    chromeTraitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
      UITraitDisplayScale.self,
    ]) { (controller: TiebaForumSearchViewController, _: UITraitCollection) in
      controller.applySearchChrome()
      controller.rebuildMenus()
      controller.updateSummaryChrome()
    }
  }

  /// 系统字号档 / 应用内界面字号变化：重配固定 chrome 并让结果行按新字体重量。
  private func handleContentSizeChange() {
    guard isViewLoaded else { return }
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    applySearchChrome()
    rebuildMenus()
    updateSummaryChrome()
    guard hasSearched, !hits.isEmpty, !list.isHidden else { return }
    driver.publishTypedRows(fresh: false) { [weak self] in self?.makeTypedRows() ?? [] }
  }

  private func setupSummaryButtons() {
    for button in [sortButton, filterButton] {
      button.showsMenuAsPrimaryAction = true
      button.setContentHuggingPriority(.required, for: .horizontal)
      button.setContentCompressionResistancePriority(.required, for: .horizontal)
    }
  }

  private func applyTheme() {
    applyShellTheme()
    applySearchChrome()
    list.palette = TiebaChromePalette.listPalette()
    list.pageBackgroundOverride = TiebaListAppearance.pageBackground
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
    historyView.backgroundColor = TiebaListAppearance.pageBackground
  }

  private func applySearchChrome() {
    let resolved = traitCollection
    let scope = forumName.isEmpty ? "本吧" : "\(forumName)吧"
    searchInput.apply(style: TiebaSearchInputStyle(
      placeholder: "搜索\(scope)内帖子",
      font: TiebaSearchFieldStyle.cappedFont(
        size: TiebaDesignSystem.Typography.body, weight: .regular, maximum: 22),
      placeholderColor: TiebaAccessibleColors.metadata,
      textColor: .label,
      tintColor: TiebaChromeTheme.current.tint,
      boxBackgroundColor: .secondarySystemFill,
      iconColor: TiebaAccessibleColors.metadata,
      clearColor: TiebaAccessibleColors.metadata,
      borderColor: TiebaForumSubpageTone.fieldBorder,
      borderWidth: resolved.accessibilityContrast == .high
        ? TiebaDesignSystem.Surface.borderWidth(displayScale: resolved.displayScale) : 0
    ))
    var cancelConfig = UIButton.Configuration.plain()
    cancelConfig.title = "取消"
    cancelConfig.baseForegroundColor = TiebaChromeTheme.current.tint
    cancelConfig.contentInsets = NSDirectionalEdgeInsets(
      top: 0, leading: TiebaDesignSystem.Space.s, bottom: 0, trailing: 0)
    cancelConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
      incoming in
      var outgoing = incoming
      outgoing.font = TiebaSearchFieldStyle.cappedFont(
        size: TiebaDesignSystem.Typography.action, weight: .medium, maximum: 20)
      return outgoing
    }
    cancelButton.configuration = cancelConfig
    cancelButton.accessibilityLabel = "取消搜索"
    cancelButton.accessibilityHint = "清空并退出搜索"

    summaryBar.backgroundColor = TiebaListAppearance.pageBackground
    summaryLabel.textColor = TiebaAccessibleColors.metadata
    summaryLabel.font = TiebaSearchFieldStyle.cappedFont(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular, maximum: 18)
    summaryHairline.applyTheme()
    list.backgroundColor = TiebaListAppearance.pageBackground
  }

  private func handleSearchEditingChanged(_ editing: Bool) {
    if editing {
      historyView.isHidden = false
      list.isHidden = true
      stateView.isHidden = true
      applyHistory(history)
      updateSummaryChrome()
      return
    }
    guard !isCommitting else { return }
    guard hasSearched else {
      applyHistory(history)
      return
    }
    searchInput.setText(keyword)
    historyView.isHidden = true
    if hits.isEmpty {
      let state = committedState ?? makeEmptyState()
      showState(state)
    } else {
      showList()
    }
    updateSummaryChrome()
  }

  // MARK: - 主题 / 生命周期

  override func screenThemeDidChange() {
    guard isViewLoaded else { return }
    applyTheme()
    rebuildMenus()
    updateSummaryChrome()
    if hasSearched, !hits.isEmpty {
      driver.publishTypedRows(fresh: false) { [weak self] in self?.makeTypedRows() ?? [] }
    }
    (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
  }

  /// 结果列表同样不自动避让键盘：重新点搜索框编辑时，末行要能滚到键盘上方；
  /// 历史区自己有键盘处理，这里只管结果列表（iPad 浮动键盘不按遮挡计）。
  private func applyListBottomInset() {
    let insetBottom = max(view.safeAreaInsets.bottom, keyboardOverlap) + TiebaDesignSystem.Space.m
    guard abs(insetBottom - lastLayoutInsetBottom) > 0.5 else { return }
    lastLayoutInsetBottom = insetBottom
    list.contentInsetBottom = insetBottom
    list.collectionView.verticalScrollIndicatorInsets = UIEdgeInsets(
      top: 0, left: 0, bottom: insetBottom, right: 0
    )
  }

  @objc private func handleKeyboardFrameChange(_ note: Notification) {
    guard isViewLoaded, view.window != nil,
      let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
    else { return }
    let converted = view.convert(frame, from: nil)
    let docked = converted.maxY >= view.bounds.maxY - 1
      && converted.maxX > view.bounds.minX && converted.minX < view.bounds.maxX
    keyboardOverlap = docked ? max(0, view.bounds.maxY - converted.minY) : 0
    applyListBottomInset()
  }

  @objc private func handleKeyboardWillHide(_ note: Notification) {
    guard isViewLoaded else { return }
    keyboardOverlap = 0
    applyListBottomInset()
  }

  // MARK: - 菜单 / 摘要

  private func rebuildMenus() {
    let sorts: [(value: Int, title: String)] = [(1, "按时间"), (2, "按相关性")]
    let filters: [(value: Int, title: String)] = [(2, "全部"), (1, "仅主题贴")]
    sortButton.menu = UIMenu(title: "排序", children: sorts.map { option in
      UIAction(title: option.title, state: sortType == option.value ? .on : .off) {
        [weak self] _ in
        guard let self, !self.searchInput.isComposing, self.sortType != option.value else { return }
        if self.hasSearched, self.pendingConditions == nil {
          self.pendingConditions = (self.sortType, self.filterType)
        }
        self.sortType = option.value
        self.rebuildMenus()
        self.updateSummaryChrome()
        if self.hasSearched {
          self.isUserRefresh = false
          self.runSearch(reset: true)
        }
      }
    })
    filterButton.menu = UIMenu(title: "筛选", children: filters.map { option in
      UIAction(title: option.title, state: filterType == option.value ? .on : .off) {
        [weak self] _ in
        guard let self, !self.searchInput.isComposing, self.filterType != option.value else { return }
        if self.hasSearched, self.pendingConditions == nil {
          self.pendingConditions = (self.sortType, self.filterType)
        }
        self.filterType = option.value
        self.rebuildMenus()
        self.updateSummaryChrome()
        if self.hasSearched {
          self.isUserRefresh = false
          self.runSearch(reset: true)
        }
      }
    })
    let sortTitle = sorts.first { $0.value == sortType }?.title ?? "按时间"
    let filterTitle = filters.first { $0.value == filterType }?.title ?? "全部"
    configureSummaryButton(
      sortButton,
      title: sortTitle,
      accessibilityLabel: "排序方式",
      accessibilityValue: sortTitle,
      accessibilityHint: "打开排序菜单"
    )
    configureSummaryButton(
      filterButton,
      title: filterTitle,
      accessibilityLabel: "筛选范围",
      accessibilityValue: filterTitle,
      accessibilityHint: "打开筛选菜单"
    )
  }

  private func configureSummaryButton(
    _ button: UIButton,
    title: String,
    accessibilityLabel: String,
    accessibilityValue: String,
    accessibilityHint: String
  ) {
    var config = UIButton.Configuration.plain()
    config.title = title
    config.background.backgroundColor = TiebaChromeTheme.current.tint.withAlphaComponent(0.12)
    config.background.backgroundInsets = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)
    config.cornerStyle = .capsule
    config.image = UIImage(
      systemName: "chevron.down",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
    config.imagePlacement = .trailing
    config.imagePadding = TiebaDesignSystem.Space.xxs
    config.contentInsets = NSDirectionalEdgeInsets(
      top: 0, leading: TiebaDesignSystem.Space.s, bottom: 0, trailing: TiebaDesignSystem.Space.s)
    config.baseForegroundColor = .label
    let titleFont = forumSearchChromeFont(
      size: TiebaDesignSystem.Typography.footnote, weight: .medium, maximum: 18)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
      incoming in
      var outgoing = incoming
      outgoing.font = titleFont
      return outgoing
    }
    button.configuration = config
    button.accessibilityLabel = accessibilityLabel
    button.accessibilityValue = accessibilityValue
    button.accessibilityHint = accessibilityHint
  }

  private func updateSummaryChrome() {
    guard isViewLoaded else { return }
    let show = hasSearched && historyView.isHidden
    if summaryBar.isHidden == show { summaryBar.isHidden = !show }
    let target: CGFloat = show ? max(44, ceil(summaryLabel.font.lineHeight) + 12,
      sortButton.intrinsicContentSize.height, filterButton.intrinsicContentSize.height) : 0
    if let constraint = summaryHeightConstraint, abs(constraint.constant - target) > 0.5 {
      constraint.constant = target
    }
    let countText: String
    if pendingConditions != nil {
      countText = "正在更新"
    } else if let state = committedState, case .loading = state {
      countText = "正在搜索"
    } else if let state = committedState, case .error = state {
      countText = "搜索失败"
    } else if let state = committedState, case .custom = state {
      countText = "无法搜索"
    } else {
      countText = "已显示 \(hits.count) 条"
    }
    summaryLabel.text = countText
    summaryLabel.accessibilityLabel = "搜索“\(keyword)”，\(countText)"
  }

  // MARK: - 历史

  private func applyHistory(_ items: [TiebaSearchHistory.Item]) {
    history = items
    let direct = historyView.isHidden
      ? ""
      : (searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    historyView.directSearchKeyword = direct
    historyView.configure(
      suggestions: [],
      history: items,
      expanded: historyExpanded,
      emptyText: forumName.isEmpty ? "搜索本吧帖子" : "搜索\(forumName)吧内帖子"
    )
  }

  private func refreshHistory() {
    historyTask?.cancel()
    let forumId = self.forumId
    historyTask = Task { @MainActor [weak self] in
      let items = await TiebaSearchHistory.loadAsync(
        forumId: forumId,
        limit: Self.maxHistory
      )
      guard !Task.isCancelled, let self else { return }
      self.applyHistory(items)
    }
  }

  private func confirmDeleteHistory(_ text: String) {
    guard presentedViewController == nil else { return }
    TiebaDestructiveConfirm.present(
      title: "删除搜索历史",
      message: "确定删除“\(text)”？",
      confirmTitle: "删除",
      cancelTitle: "取消",
      from: self
    ) { [weak self] in
      guard let self else { return }
      self.historyTask?.cancel()
      let forumId = self.forumId
      self.historyTask = Task { @MainActor [weak self] in
        let items = await TiebaSearchHistory.removeAsync(
          keyword: text,
          forumId: forumId,
          limit: Self.maxHistory
        )
        guard !Task.isCancelled, let self else { return }
        self.applyHistory(items)
      }
    }
  }

  private func clearHistory() {
    guard !history.isEmpty else { return }
    TiebaDestructiveConfirm.present(title: "清空吧内搜索历史", message: "将删除本吧的所有搜索记录，操作无法撤销。",
      confirmTitle: "清空", cancelTitle: "取消", from: self) { [weak self] in
      self?.performClearHistory()
    }
  }

  private func performClearHistory() {
    historyTask?.cancel()
    let forumId = self.forumId
    historyTask = Task { @MainActor [weak self] in
      await TiebaSearchHistory.clearAsync(forumId: forumId)
      guard !Task.isCancelled, let self else { return }
      // 以落库后的真实列表为准：写盘失败时不能假装已清空（与全站搜索页同口径）。
      let items = await TiebaSearchHistory.loadAsync(forumId: forumId, limit: Self.maxHistory)
      guard !Task.isCancelled else { return }
      self.applyHistory(items)
      if items.isEmpty {
        UIAccessibility.post(notification: .announcement, argument: "搜索历史已清空")
      } else {
        self.pill.showResult(success: false, text: "清空搜索历史失败，请重试")
      }
    }
  }

  // MARK: - 搜索

  /// 清空输入/取消搜索：取消在途搜索并回到历史态，旧结果不再残留。
  private func resetForClearedQuery() {
    restoreConditions()
    searchTask?.cancel()
    searchTask = nil
    requestSeq += 1
    // 作废在途发布及其落地闭包/待执行揭示，避免旧搜索的行落地后把历史区顶回列表。
    driver.discardPendingPublish()
    list.pendingReveal = nil
    isLoading = false
    loadMoreAwaitingLand = false
    isUserRefresh = false
    list.endRefreshing()
    keyword = ""
    hasSearched = false
    hits = []
    hasMore = false
    page = 1
    committedState = nil
    list.footerState = .none
    list.isHidden = true
    stateView.isHidden = true
    historyView.isHidden = false
    updateSummaryChrome()
    applyHistory(history)
  }

  private func restoreConditions() {
    guard let previous = pendingConditions else { return }
    pendingConditions = nil
    sortType = previous.sort
    filterType = previous.filter
    rebuildMenus()
  }

  private func commit(_ text: String) {
    guard !searchInput.isComposing else { return }
    restoreConditions()
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      // 纯空白提交等同于清空：回历史态，不能留着上一轮关键词的结果和搜索框空白。
      searchInput.setText("")
      resetForClearedQuery()
      searchField.resignFirstResponder()
      return
    }
    searchInput.setText(trimmed)
    if searchField.isFirstResponder {
      isCommitting = true
      searchField.resignFirstResponder()
      isCommitting = false
    }
    keyword = trimmed
    hasSearched = true
    isUserRefresh = false
    historyView.isHidden = true
    list.isHidden = true
    stateView.isHidden = true
    updateSummaryChrome()
    runSearch(reset: true)
    // 历史写盘（3 条写 + 重读）不在主线程同步跑；回来后只更内存副本。
    // 走 historyTask 跟踪：清空/删除/离页可取消，避免晚到的旧写结果覆盖新历史。
    historyTask?.cancel()
    let forumId = self.forumId
    historyTask = Task { @MainActor [weak self] in
      let items = await TiebaSearchHistory.append(
        keyword: trimmed,
        forumId: forumId,
        limit: Self.maxHistory
      )
      guard !Task.isCancelled, let self else { return }
      self.applyHistory(items)
    }
  }

  private func makeEmptyState() -> TiebaState {
    .empty(
      image: "doc.text.magnifyingglass",
      text: "未找到相关内容",
      secondary: "换个关键词试试吧"
    )
  }

  private func showState(_ state: TiebaState) {
    committedState = state
    stateView.state = state
    stateView.isHidden = false
    list.isHidden = true
    updateSummaryChrome()
  }

  private func showList() {
    committedState = nil
    // 数据到手 ≠ 行能画：整页测量在后台跑，提前让位就是状态视图先消失、正文空白。
    list.revealWhenReady { [weak self] in
      guard let self, self.historyView.isHidden, self.committedState == nil else { return }
      self.stateView.isHidden = true
      self.list.isHidden = false
    }
    updateSummaryChrome()
  }

  private func runSearch(reset: Bool) {
    guard !forumName.isEmpty else {
      isUserRefresh = false
      isLoading = false
      loadMoreAwaitingLand = false
      list.endRefreshing()
      if !reset { list.footerState = hasMore ? .more : .none }
      if reset {
        showState(.custom(
          image: "exclamationmark.triangle",
          text: "无法搜索",
          secondary: "缺少吧名，无法搜索",
          buttons: []
        ))
      }
      return
    }
    guard !keyword.isEmpty else {
      if !reset { list.footerState = hasMore ? .more : .none }
      return
    }
    // 新搜索/切排序筛选/切 tab 都作废旧请求（取消 + 代际双保险），避免旧响应落地。
    searchTask?.cancel()
    if reset {
      loadMoreAwaitingLand = false
      if list.footerState == .loading { list.footerState = hasMore ? .more : .none }
    }
    // 下一页页码只在成功后提交：失败不回退就会跳过一页（page 保持原值可重试）。
    let requestPage = reset ? 1 : page + 1
    requestSeq += 1
    let seq = requestSeq
    let keyword = self.keyword
    let forumName = self.forumName
    let sortType = self.sortType
    let filterType = self.filterType
    let userInitiated = isUserRefresh
    // 下拉刷新失败不能把已有结果擦掉：有内容时保留旧结果，成功再整体替换。
    let changingConditions = pendingConditions != nil
    let keepsExistingHits = reset && (userInitiated || changingConditions) && !hits.isEmpty
    isLoading = true
    if reset, !keepsExistingHits {
      hits = []
      driver.publishTypedRows(fresh: true, makeRows: { [weak self] in self?.makeTypedRows() ?? [] })
      showState(.loading)
    }
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if seq == self.requestSeq {
          // 翻页成功时 isLoading 保持到真正 land（onLanded 收口），避免测量期再次触底重发。
          if !self.loadMoreAwaitingLand { self.isLoading = false }
          self.list.endRefreshing()
          self.isUserRefresh = false
        }
      }
      do {
        let result = try await TiebaSearchAPI.posts(
          keyword: keyword,
          forumName: forumName,
          page: requestPage,
          sortType: sortType,
          filterType: filterType
        )
        guard seq == self.requestSeq, !Task.isCancelled else { return }
        self.pendingConditions = nil
        let visible = Self.filteredHits(result.hits)
        let merged: [TiebaSearchAPI.PostHit]
        if reset {
          merged = Self.dedupedHits(visible, existing: [])
        } else {
          // 翻页必须保留已加载的前几页，只在尾部追加上去重后的新命中。
          merged = self.hits + Self.dedupedHits(visible, existing: self.hits)
        }
        let capped = merged.count >= Self.maxHits
        self.hits = capped ? Array(merged.prefix(Self.maxHits)) : merged
        self.page = requestPage
        // 翻页空页直接收口，避免 has_more 失真时触底循环请求；到上限也收口。
        self.hasMore = !capped && result.hasMore && (reset || !result.hits.isEmpty)
        if !reset { self.loadMoreAwaitingLand = true }
        self.driver.publishTypedRows(
          fresh: true,
          onLanded: { [weak self] in
            guard let self, seq == self.requestSeq else { return }
            if changingConditions, reset, !self.hits.isEmpty { self.list.scrollToTop(animated: false) }
            if !reset {
              self.loadMoreAwaitingLand = false
              self.isLoading = false
            }
            self.list.footerState = self.hasMore ? .more : .none
          },
          makeRows: { [weak self] in self?.makeTypedRows() ?? [] }
        )
        // 编辑中（用户重新聚焦搜索框）：结果先留在后台，别把历史区顶成列表/空态，
        // 结束编辑后由 textFieldDidEndEditing 统一呈现。
        let editing = self.searchField.isFirstResponder
        if self.hits.isEmpty {
          let empty = self.makeEmptyState()
          self.committedState = empty
          if !editing {
            self.showState(empty)
            if reset {
              UIAccessibility.post(notification: .announcement, argument: "未找到相关内容")
            }
          }
        } else {
          if editing {
            self.committedState = nil
            self.historyView.isHidden = false
            self.list.isHidden = true
            self.stateView.isHidden = true
            self.updateSummaryChrome()
          } else {
            self.showList()
          }
          if userInitiated { TiebaSceneHaptics.fire("toggle") }
          if reset {
            UIAccessibility.post(
              notification: .announcement,
              argument: userInitiated ? "刷新完成" : "找到 \(self.hits.count) 条结果"
            )
          }
        }
      } catch {
        guard seq == self.requestSeq, !Task.isCancelled else { return }
        self.restoreConditions()
        let message = TiebaErrorCopy.isOffline(error)
          ? "网络不可用，请检查连接后重试"
          : TiebaErrorCopy.message(for: error)
        if self.hits.isEmpty {
          let state = TiebaState.error(message: message, image: "exclamationmark.triangle")
          self.committedState = state
          if self.historyView.isHidden { self.showState(state) }
        } else {
          // 翻页失败保留可点重试页脚；刷新失败保留旧结果不擦除，只复位页脚并提示。
          self.loadMoreAwaitingLand = false
          self.isLoading = false
          self.list.footerState = reset ? (self.hasMore ? .more : .none) : .retry
          self.pill.showResult(success: false, text: message)
          self.updateSummaryChrome()
        }
      }
    }
    searchTask = task
  }

  private func loadMore() {
    guard hasMore, !isLoading, hits.count < Self.maxHits else { return }
    list.footerState = .loading
    runSearch(reset: false)
  }

  /// 与全站搜索/吧页同一口径：落地前过滤屏蔽词与屏蔽用户，避免搜索结果绕过屏蔽。
  private static func filteredHits(
    _ hits: [TiebaSearchAPI.PostHit]
  ) -> [TiebaSearchAPI.PostHit] {
    let filter = TiebaPostBlockFilter.load()
    let hasContentFilter = !filter.isEmpty
    let hasUserFilter = !filter.users.isEmpty
    guard hasContentFilter || hasUserFilter else { return hits }
    return hits.filter { hit in
      if hasUserFilter, filter.isUserBlocked(uid: "", name: hit.row.name) { return false }
      if hasContentFilter {
        let text = "\(hit.row.threadTitle) \(hit.row.content)"
        if filter.isContentBlocked(text.strippedEmoji) { return false }
      }
      return true
    }
  }

  /// 跨页按 (threadId, postId) 去重：搜索翻页偏移漂移时服务端会重复下发同一条。
  private static func dedupedHits(
    _ incoming: [TiebaSearchAPI.PostHit],
    existing: [TiebaSearchAPI.PostHit]
  ) -> [TiebaSearchAPI.PostHit] {
    var seen = Set<String>()
    for hit in existing {
      seen.insert("\(hit.threadId)\u{1F}\(hit.postId)")
    }
    return incoming.filter { hit in
      if hit.threadId.isEmpty, hit.postId.isEmpty { return true }
      return seen.insert("\(hit.threadId)\u{1F}\(hit.postId)").inserted
    }
  }

  // MARK: - 发布行

  private func makeTypedRows() -> [TiebaTypedKindRow] {
    let options = TiebaTypedFeedRowOptions.current(
      closeMenuOptions: [], imageContextMenu: false, cardContextMenu: false, hideActions: true)
    return hits.map { hit in
      let row = hit.row
      // 接口只保留相对时间文本，不能逆推时间戳。保留在摘要末尾。
      let summary = [row.content, row.time].filter { !$0.isEmpty }.joined(separator: " · ")
      let item = TiebaTypedFeedItem(
        id: "\(hit.threadId):\(hit.postId)", threadId: hit.threadId, postId: hit.postId,
        title: row.threadTitle, abstractText: summary, forumId: forumId, forumName: forumName,
        authorName: row.name, authorPortrait: row.avatar)
      return .feed(TiebaTypedFeedRowInput(
        item: item, options: options, highlightQuery: keyword, searchCard: true, forumStyle: true))
    }
  }

  // MARK: - 事件

  private func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, _, _):
      guard hits.indices.contains(index) else { return }
      openPost(hits[index])
    case .reachEnd, .footerTap:
      loadMore()
    case .refreshRequested:
      isUserRefresh = true
      runSearch(reset: true)
    default:
      break
    }
  }

  /// 带 pid 的结果直达楼中楼；无 pid 退化进主帖。
  /// 「上一级回复」卡由楼中楼自身的 floorPost 提供（服务端随响应下发），
  /// 不再需要旧实现的父帖缓存快照。
  private func openPost(_ hit: TiebaSearchAPI.PostHit) {
    guard !hit.threadId.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    // 回复命中（type=2）→ 带 pid 直达楼中楼；主贴命中（type=1，pid 只是代表楼）
    // 必须进帖子页，否则整帖被套进楼中楼的“回复”外壳（用户实证）。
    if hit.isReply, !hit.postId.isEmpty {
      TiebaNavigator.shared.navigate(
        .subposts(
          threadId: hit.threadId,
          postId: hit.postId,
          forumId: forumId,
          floor: hit.floor > 0 ? hit.floor : nil,
          threadAuthorId: "",
          forumName: forumName,
          threadTitle: ""
        )
      )
      return
    }
    TiebaNavigator.shared.navigate(.thread(id: hit.threadId))
  }

  // MARK: - 输入

  private func handleSearchTextChange() {
    let trimmed = (searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    // 清空输入 = 回到历史态；否则旧结果会挂在空搜索框下，且关键词仍可被重发。
    if trimmed.isEmpty, hasSearched || !keyword.isEmpty {
      resetForClearedQuery()
      return
    }
    if !historyView.isHidden {
      // 联想/直接搜索行随当前输入刷新（无服务端联想接口，仅本地历史 + 直接搜索）。
      applyHistory(history)
    }
    updateSummaryChrome()
  }
}
