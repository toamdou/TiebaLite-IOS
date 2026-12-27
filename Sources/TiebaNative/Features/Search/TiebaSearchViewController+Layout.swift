// 导航栏下的系统分类分段、摘要与排序、历史覆盖层、结果列表与状态。
import UIKit

/// 固定高度顶栏/摘要行内的字体封顶：仍跟随 Dynamic Type 与界面字号，但不长到把
/// 44pt 固定栏撑破裁字；历史/建议/结果内容区保持完整 Dynamic Type。
private func searchChromeFont(
  size: CGFloat,
  weight: UIFont.Weight,
  maximum: CGFloat
) -> UIFont {
  TiebaSimpleText.cappedFont(
    size: size, weight: weight, maximumPointSize: maximum)
}

extension TiebaSearchViewController {

  // MARK: - 顶部容器

  func buildTopChrome() {
    scopeControl.translatesAutoresizingMaskIntoConstraints = false
    scopeControl.selectedSegmentIndex = activeTab.rawValue
    scopeControl.addTarget(self, action: #selector(handleScopeControlChange), for: .valueChanged)
    view.addSubview(scopeControl)
    let safe = view.safeAreaLayoutGuide
    let inset = TiebaDesignSystem.Space.m * 2
    let fill = scopeControl.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -inset)
    fill.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
      scopeControl.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
      scopeControl.topAnchor.constraint(equalTo: safe.topAnchor, constant: TiebaDesignSystem.Space.s),
      scopeControl.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - inset),
      fill,
    ])
    applyTopChromeColors()
  }

  func applyTopChromeTypography() {
    summaryLabel.font = searchChromeFont(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular, maximum: 18)
    rebuildSortMenu()
  }

  func applyTopChromeColors() {
    let page = TiebaForumSurface.pageBackground
    searchController.searchBar.tintColor = TiebaChromeTheme.current.tint
    summaryBar.backgroundColor = page
    summaryLabel.textColor = TiebaHomeAccessibleColor.secondaryText
    summaryHairline.backgroundColor = UIColor.separator.withAlphaComponent(0.08)
    historyView.backgroundColor = page
    list.backgroundColor = page
    // 连续阅读面（帖子 forumStyle / 吧、人透明行）统一页面底，容器与回弹底同色；
    // 贴吧/用户简单行共享底部细分割线（与帖子行发丝线同一节奏）。
    list.pageBackgroundOverride = page
    list.showsSimpleRowHairlines = true
    applyTopChromeTypography()
  }

  // MARK: - 结果摘要行

  func buildSummaryBar() {
    summaryBar.backgroundColor = TiebaForumSurface.pageBackground
    summaryBar.translatesAutoresizingMaskIntoConstraints = false
    summaryBar.clipsToBounds = true
    summaryBar.isHidden = true
    view.addSubview(summaryBar)
    summaryBar.addLayoutGuide(summaryColumnGuide)

    summaryLabel.translatesAutoresizingMaskIntoConstraints = false
    summaryLabel.numberOfLines = 1
    summaryLabel.lineBreakMode = .byTruncatingTail
    summaryLabel.textColor = TiebaHomeAccessibleColor.secondaryText
    summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    inlineLoadingIndicator.translatesAutoresizingMaskIntoConstraints = false
    inlineLoadingIndicator.hidesWhenStopped = true
    inlineLoadingIndicator.isUserInteractionEnabled = false
    inlineLoadingIndicator.color = TiebaChromeTheme.current.tint
    inlineLoadingIndicator.isHidden = true

    sortButton.translatesAutoresizingMaskIntoConstraints = false
    sortButton.showsMenuAsPrimaryAction = true
    sortButton.setContentHuggingPriority(.required, for: .horizontal)
    sortButton.setContentCompressionResistancePriority(.required, for: .horizontal)

    summaryTrailingStack.translatesAutoresizingMaskIntoConstraints = false
    summaryTrailingStack.axis = .horizontal
    summaryTrailingStack.alignment = .center
    summaryTrailingStack.spacing = TiebaDesignSystem.Space.xs
    summaryTrailingStack.addArrangedSubview(inlineLoadingIndicator)
    summaryTrailingStack.addArrangedSubview(sortButton)

    summaryHairline.translatesAutoresizingMaskIntoConstraints = false
    summaryHairline.backgroundColor = UIColor.separator.withAlphaComponent(0.08)
    summaryHairline.isUserInteractionEnabled = false

    summaryBar.addSubview(summaryLabel)
    summaryBar.addSubview(summaryTrailingStack)
    summaryBar.addSubview(summaryHairline)

    let columnFill = summaryColumnGuide.widthAnchor.constraint(
      equalTo: summaryBar.widthAnchor, constant: -TiebaDesignSystem.Space.m * 2)
    columnFill.priority = UILayoutPriority(999)
    let height = summaryBar.heightAnchor.constraint(equalToConstant: 0)
    summaryHeightConstraint = height

    NSLayoutConstraint.activate([
      summaryBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      summaryBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      summaryBar.topAnchor.constraint(equalTo: scopeControl.bottomAnchor, constant: TiebaDesignSystem.Space.s),
      height,

      summaryColumnGuide.centerXAnchor.constraint(equalTo: summaryBar.centerXAnchor),
      summaryColumnGuide.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - TiebaDesignSystem.Space.m * 2),
      columnFill,
      summaryColumnGuide.leadingAnchor.constraint(
        greaterThanOrEqualTo: summaryBar.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      summaryColumnGuide.topAnchor.constraint(equalTo: summaryBar.topAnchor),
      summaryColumnGuide.bottomAnchor.constraint(equalTo: summaryBar.bottomAnchor),

      summaryLabel.leadingAnchor.constraint(equalTo: summaryColumnGuide.leadingAnchor),
      summaryLabel.centerYAnchor.constraint(equalTo: summaryBar.centerYAnchor),
      summaryLabel.trailingAnchor.constraint(
        lessThanOrEqualTo: summaryTrailingStack.leadingAnchor, constant: -TiebaDesignSystem.Space.s),

      summaryTrailingStack.trailingAnchor.constraint(equalTo: summaryColumnGuide.trailingAnchor),
      summaryTrailingStack.centerYAnchor.constraint(equalTo: summaryBar.centerYAnchor),

      inlineLoadingIndicator.widthAnchor.constraint(equalToConstant: 20),
      inlineLoadingIndicator.heightAnchor.constraint(equalToConstant: 20),
      sortButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

      summaryHairline.leadingAnchor.constraint(equalTo: summaryBar.leadingAnchor),
      summaryHairline.trailingAnchor.constraint(equalTo: summaryBar.trailingAnchor),
      summaryHairline.bottomAnchor.constraint(equalTo: summaryBar.bottomAnchor),
      summaryHairline.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Surface.hairline),
    ])
  }

  func rebuildSortMenu() {
    let options: [(value: Int, title: String)] = [(5, "按时间"), (2, "按相关性")]
    let actions = options.map { option in
      UIAction(
        title: option.title,
        state: order == option.value ? .on : .off
      ) { [weak self] _ in
        guard let self, order != option.value, !keyword.isEmpty, activeTab == .thread,
          searchField.markedTextRange == nil else { return }
        cancelActiveSearch()
        guard order != option.value else { return }
        pendingSortRollback = order
        order = option.value
        rebuildSortMenu()
        updateSummaryBar(animated: false)
        runSearch(reset: true)
      }
    }
    sortButton.menu = UIMenu(title: "排序", children: actions)
    sortButton.accessibilityLabel = "搜索结果排序"
    sortButton.accessibilityValue = options.first { $0.value == order }?.title
    sortButton.accessibilityHint = "更改搜索结果排序方式"
    let currentTitle = order == 5 ? "按时间" : "按相关性"
    var config = UIButton.Configuration.plain()
    config.title = currentTitle
    config.image = UIImage(
      systemName: "chevron.down",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
    config.imagePlacement = .trailing
    config.imagePadding = TiebaDesignSystem.Space.xs
    config.baseForegroundColor = TiebaHomeAccessibleColor.secondaryText
    config.contentInsets = NSDirectionalEdgeInsets(
      top: 0, leading: TiebaDesignSystem.Space.s, bottom: 0, trailing: 0)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = searchChromeFont(
        size: TiebaDesignSystem.Typography.footnote, weight: .medium, maximum: 18)
      return outgoing
    }
    sortButton.configuration = config
  }

  /// 仅展示已加载数量，协议未提供总数。
  /// 始终显示在结果/空/错态上方；历史覆盖层覆盖其上方，关闭后布局零跳动。
  func updateSummaryBar(animated: Bool = false) {
    guard isViewLoaded else { return }
    let show = hasSearched
    if summaryBar.isHidden == show { summaryBar.isHidden = !show }
    let target: CGFloat = show ? max(44, ceil(summaryLabel.font.lineHeight) + 12,
      sortButton.intrinsicContentSize.height) : 0
    if let constraint = summaryHeightConstraint, abs(constraint.constant - target) > 0.5 {
      constraint.constant = target
    }
    let countText: String
    if currentCount == 0, case .loading = currentState {
      countText = "正在搜索"
    } else if currentCount == 0, case .error = currentState {
      countText = "搜索失败"
    } else {
      countText = "已显示 \(currentCount) 条"
    }
    summaryLabel.text = countText
    let isThread = activeTab == .thread
    if sortButton.isHidden == isThread { sortButton.isHidden = !isThread }
    if inlineLoadingVisible {
      inlineLoadingIndicator.isHidden = false
      if !inlineLoadingIndicator.isAnimating { inlineLoadingIndicator.startAnimating() }
    } else {
      if inlineLoadingIndicator.isAnimating { inlineLoadingIndicator.stopAnimating() }
      inlineLoadingIndicator.isHidden = true
    }
  }

  // MARK: - 内容区

  func buildContent() {
    for subview in [stateView, skeletonView, list, historyView, queryPrompt] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    stateView.isHidden = true
    skeletonView.isHidden = true
    list.isHidden = true
    historyView.isHidden = true
    queryPrompt.text = "输入关键词搜索帖子、贴吧或用户"
    queryPrompt.numberOfLines = 0
    queryPrompt.textAlignment = .center
    queryPrompt.textColor = .secondaryLabel
    queryPrompt.font = .preferredFont(forTextStyle: .subheadline)
    queryPrompt.adjustsFontForContentSizeCategory = true
    NSLayoutConstraint.activate([
      queryPrompt.topAnchor.constraint(equalTo: scopeControl.bottomAnchor, constant: 32),
      queryPrompt.leadingAnchor.constraint(equalTo: scopeControl.leadingAnchor),
      queryPrompt.trailingAnchor.constraint(equalTo: scopeControl.trailingAnchor),
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: summaryBar.bottomAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      skeletonView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      skeletonView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      skeletonView.topAnchor.constraint(equalTo: summaryBar.bottomAnchor),
      skeletonView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: summaryBar.bottomAnchor),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      historyView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      historyView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      historyView.topAnchor.constraint(equalTo: scopeControl.bottomAnchor, constant: TiebaDesignSystem.Space.s),
      historyView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
  }

  // MARK: - 偏好 / 主题

  /// 当前显示偏好的指纹：行选项、外观档与字号世代任一变化都要重发行与建议区。
  func preferenceSignature() -> String {
    let options = TiebaTypedFeedRowOptions.current()
    return "\(options.fontScale)#\(options.hideMedia)#\(options.disableImages)#\(options.showIpLocation)"
      + "#\(options.showBothUsername)#\(options.timestampStyle)#\(options.imageGridLayout)"
      + "#\(TiebaListAppearance.generation)#\(TiebaTypography.generation)"
  }

  /// 设置页改完显示偏好（或在栈里被后台改）→ 重发结果行、重刷历史/建议区与列表底色。
  func applyPreferenceChangesIfNeeded() {
    guard isViewLoaded else { return }
    let signature = preferenceSignature()
    guard signature != lastPreferenceSignature else { return }
    lastPreferenceSignature = signature
    view.backgroundColor = TiebaForumSurface.pageBackground
    applyTopChromeColors()
    list.palette = TiebaChromePalette.listPalette()
    list.backgroundColor = TiebaForumSurface.pageBackground
    refreshSuggestionDisplay(force: true)
    updateSummaryBar(animated: false)
    if hasSearched, currentState == nil {
      // 同页键重发：按新选项重建行输入并保留滚动位。
      publish(fresh: false)
    }
  }

  /// 主题变化：背景、空态、行色（行字典里的主题色是发布时注入的）一起重刷。
  func screenThemeDidChange() {
    view.backgroundColor = TiebaForumSurface.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    applyTopChromeColors()
    list.palette = TiebaChromePalette.listPalette()
    list.backgroundColor = TiebaForumSurface.pageBackground
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
    inlineLoadingIndicator.color = TiebaChromeTheme.current.tint
    refreshSuggestionDisplay(force: true)
    if hasSearched, !list.isHidden {
      // 主题只换色：同页键重推（fresh: false）保留滚动位与页缓存。
      publish(fresh: false)
    }
    updateSummaryBar(animated: false)
  }

  // MARK: - 编辑态 / 覆盖层

  func updateQueryPrompt() {
    let empty = (searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    queryPrompt.isHidden = hasSearched || !history.isEmpty || !empty
    historyView.isHidden = !queryPrompt.isHidden || (hasSearched && !searchField.isFirstResponder)
  }

  /// 聚焦/输入时以不透明覆盖层连续淡入历史/联想（200ms；Reduce Motion 直接终态）；
  /// 已提交后覆盖层叠在结果列表之上，结果列表状态与滚动位置完整保留。
  func updateChrome() {
    let editing = searchField.isFirstResponder
    let showHistory = !hasSearched || editing
    let wasHidden = historyView.isHidden
    updateQueryPrompt()
    if showHistory {
      view.bringSubviewToFront(historyView)
      if wasHidden {
        if hasSearched, !TiebaReduceMotion.isEnabled, view.window != nil {
          historyView.alpha = 0
          UIView.animate(
            withDuration: 0.20,
            delay: 0,
            options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]
          ) {
            self.historyView.alpha = 1
          }
        } else {
          historyView.alpha = 1
        }
      } else {
        historyView.alpha = 1
      }
      updateSummaryBar(animated: false)
      return
    }
    historyView.alpha = 1
    updateSummaryBar(animated: false)
    if let currentState {
      showState(currentState)
    } else {
      showList()
    }
  }

  func showState(_ state: TiebaState) {
    currentState = state
    let editing = searchField.isFirstResponder
    switch state {
    case .loading:
      let variant: TiebaSearchSkeletonView.Variant
      switch activeTab {
      case .thread: variant = .thread
      case .forum: variant = .forum
      case .user: variant = .user
      }
      skeletonView.configure(variant)
      if stateView.isHidden == false {
        stateView.isHidden = true
        stateView.alpha = 1
      }
      list.isHidden = true
      skeletonView.isHidden = false
      skeletonView.alpha = 1
    default:
      let wasSkeleton = skeletonView.isHidden == false
      stateView.state = state
      stateView.isHidden = false
      list.isHidden = true
      if wasSkeleton, !TiebaReduceMotion.isEnabled, view.window != nil, !editing {
        stateView.alpha = 0
        UIView.animate(
          withDuration: 0.20,
          delay: 0,
          options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]
        ) {
          self.stateView.alpha = 1
        } completion: { [weak self] _ in
          guard let self else { return }
          guard self.stateView.isHidden == false else { return }
          if case .loading = self.currentState { return }
          self.skeletonView.isHidden = true
          self.skeletonView.alpha = 1
        }
      } else {
        stateView.alpha = 1
        skeletonView.isHidden = true
        skeletonView.alpha = 1
      }
    }
    updateSummaryBar(animated: false)
    guard !editing else { return }
    let announcement: String
    switch state {
    case .loading:
      announcement = "正在搜索"
    case .empty(_, let text, let secondary, _):
      announcement = [text, secondary].compactMap { $0 }.joined(separator: "，")
    case .error(let message, _, _):
      announcement = "搜索失败，\(message)"
    case .login(let text, let secondary):
      announcement = "\(text)，\(secondary)"
    case .custom(_, let text, let secondary, _):
      announcement = [text, secondary].compactMap { $0 }.joined(separator: "，")
    }
    guard !announcement.isEmpty, announcement != lastStateAnnouncement else { return }
    lastStateAnnouncement = announcement
    UIAccessibility.post(notification: .announcement, argument: announcement)
  }

  func showList() {
    currentState = nil
    lastStateAnnouncement = ""
    let wasPlaceholder = !stateView.isHidden || !skeletonView.isHidden
    let wasHidden = list.isHidden
    list.isHidden = false
    updateSummaryBar(animated: false)
    let canAnimate = wasHidden && wasPlaceholder && !TiebaReduceMotion.isEnabled
      && view.window != nil && !searchField.isFirstResponder
    guard canAnimate else {
      stateView.isHidden = true
      stateView.alpha = 1
      skeletonView.isHidden = true
      skeletonView.alpha = 1
      list.alpha = 1
      return
    }
    // 骨架/状态内容继续垫在下方，列表 200ms 淡入后收尾，避免加载→内容出现空白帧。
    list.alpha = 0
    UIView.animate(
      withDuration: 0.20,
      delay: 0,
      options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]
    ) {
      self.list.alpha = 1
    } completion: { [weak self] _ in
      guard let self, self.currentState == nil else { return }
      self.stateView.isHidden = true
      self.stateView.alpha = 1
      self.skeletonView.isHidden = true
      self.skeletonView.alpha = 1
      self.list.alpha = 1
    }
  }

  /// 顶部轻量加载指示：刷新/改排序且旧结果仍可见时显示在摘要行内，不遮内容也不切骨架。
  func showInlineLoading() {
    guard !inlineLoadingVisible else { return }
    inlineLoadingVisible = true
    updateSummaryBar(animated: false)
    UIAccessibility.post(notification: .announcement, argument: "正在刷新搜索结果")
  }

  func hideInlineLoading() {
    guard inlineLoadingVisible else { return }
    inlineLoadingVisible = false
    updateSummaryBar(animated: false)
  }

  // MARK: - 动作辅助

  @objc func handleScopeControlChange() {
    guard searchField.markedTextRange == nil else {
      scopeControl.selectedSegmentIndex = activeTab.rawValue
      return
    }
    handleScopeChange(scopeControl.selectedSegmentIndex)
  }

  func handleStateButton(_ id: String) {
    if id == "login" {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    if let tab = Tab(buttonID: id) {
      forceSwitchTabAndSearch(tab)
      return
    }
    runSearch(reset: true)
  }

  /// 空态/分类按钮触发的真实切换 + 重搜（不命中旧缓存就当未搜桶重拉）。
  func forceSwitchTabAndSearch(_ tab: Tab) {
    cancelActiveSearch()
    activeTab = tab
    scopeControl.selectedSegmentIndex = tab.rawValue
    searchedTabs.remove(tab)
    updateChrome()
    guard hasSearched, !keyword.isEmpty else { return }
    runSearch(reset: true)
  }

  /// 清除输入并回到初始历史态（取消/清除共用）。
  func clearSearchQuery() {
    searchController.searchBar.text = ""
    cancelActiveSearch()
    cancelUIDMatch()
    resetForClearedQuery()
    suggestTask?.cancel()
    suggestTask = nil
    remoteSuggestions = []
    suggestions = []
    activeTab = .thread
    scopeControl.selectedSegmentIndex = Tab.thread.rawValue
    // 立刻清掉直接搜索行/旧联想，不等异步历史重读回来（否则覆盖层会残留旧关键词行）。
    refreshSuggestionDisplay()
    refreshHistory()
    updateChrome()
  }
}
