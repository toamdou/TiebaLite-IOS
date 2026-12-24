// TiebaSearchViewController 的布局/外观片（由 TiebaSearchViewController.swift 拆出，逐字搬运；
// 成员跨文件可见性只在确实被引用的那一处放宽）。
//
// 导航栏搜索控件（UISearchController 挂载/排序菜单/右侧按钮）、主题刷新、编辑态 chrome
// 切换，以及结果区状态视图与列表的显隐。

import UIKit

extension TiebaSearchViewController {

  // MARK: - 顶部控件

  /// 搜索栏挂宿主 navigationItem.searchController：系统负责键盘/清空钮/取消钮/
  /// 分段栏（scopeButtonTitles）与导航栏联动，低版本 iOS 17 同样可用。
  func setupSearchBar() {
    if let host = parent as? TiebaRouteHostViewController {
      self.host = host
    }
    searchController.searchBar.delegate = self
    searchController.searchBar.placeholder = "搜吧、搜贴、搜人"
    searchController.searchBar.returnKeyType = .search
    searchController.searchBar.autocorrectionType = .no
    searchController.searchBar.autocapitalizationType = .none
    // 「贴 / 吧 / 人」= 系统分段（scope bar），替代旧实现自绘 UISegmentedControl。
    searchController.searchBar.scopeButtonTitles = Tab.allCases.map(\.title)
    searchController.searchBar.selectedScopeButtonIndex = Tab.thread.rawValue
    // 结果由本页自己画（searchResultsController = nil），不要系统盖一层遮罩。
    searchController.obscuresBackgroundDuringPresentation = false
    // 保留导航栏（返回键）在搜索激活时仍可见，不整条顶栏消失。
    searchController.hidesNavigationBarDuringPresentation = false
  }

  /// 搜索栏挂在宿主上：离开本屏（push/切屏/弹面板）时摘掉，回来再挂，避免
  /// 搜索栏泄漏到别的屏；同时固定 .stacked 放置（iOS 26 默认可能走 integrated），
  /// 保证搜索栏始终是标题下方整行，而不是被塞进尾随边。
  func installSearchBar() {
    guard let host else { return }
    host.navigationItem.searchController = searchController
    host.navigationItem.hidesSearchBarWhenScrolling = false
    if #available(iOS 16.0, *) {
      host.navigationItem.preferredSearchBarPlacement = .stacked
    }
  }

  func uninstallSearchBar() {
    guard let host else { return }
    if searchController.isActive { searchController.isActive = false }
    if host.navigationItem.searchController === searchController {
      host.navigationItem.searchController = nil
    }
  }

  func setupSortButton() {
    rebuildSortMenu()
  }

  private func rebuildSortMenu() {
    let options: [(value: Int, title: String)] = [(5, "按时间"), (2, "按相关性")]
    let actions = options.map { option in
      UIAction(
        title: option.title,
        state: order == option.value ? .on : .off
      ) { [weak self] _ in
        guard let self, order != option.value else { return }
        order = option.value
        rebuildSortMenu()
        if !keyword.isEmpty {
          // 改排序 = 同词重搜：保留旧结果 + 轻量加载指示，同时取消旧搜索/预取任务。
          cancelActiveSearch()
          runSearch(reset: true)
        }
      }
    }
    sortItem.menu = UIMenu(title: "排序", children: actions)
    sortItem.accessibilityLabel = options.first { $0.value == order }?.title ?? "排序"
  }

  /// 右上角排序按钮的显示条件（原生 UIMenu 收入导航栏；不占内容区高度）。
  private var showsSortItem: Bool { hasSearched && activeTab == .thread }

  var screenRightBarItems: [UIBarButtonItem]? {
    showsSortItem ? [sortItem] : nil
  }

  /// 数据/选中态变化后向宿主重同步顶栏（搜索栏 + 排序按钮都挂在宿主上）。
  func syncBarItems() {
    host?.syncNativeScreenChrome()
  }

  /// 主题变化：背景、空态、行色（行字典里的主题色是发布时注入的）一起重刷。
  func screenThemeDidChange() {
    view.backgroundColor = TiebaListAppearance.pageBackground
    scopeBackdrop.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    searchBar.tintColor = TiebaChromeTheme.current.tint
    list.palette = TiebaChromePalette.listPalette()
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
    inlineLoadingIndicator.color = TiebaChromeTheme.current.tint
    refreshSuggestionDisplay()
    if hasSearched, !list.isHidden {
      // 主题只换色：同页键重推（fresh: false）保留滚动位与页缓存。
      publish(fresh: false)
    }
    syncBarItems()
  }

  func updateChrome() {
    // 聚焦就进历史/建议区（含"搜索后再点搜索框改词"，输入中的联想词才有地方显示）；
    // 收起键盘（commit / 滚动列表）立刻回到结果列表。
    let editing = searchBar.isFirstResponder
    let showHistory = !hasSearched || editing
    historyView.isHidden = !showHistory
    if showHistory {
      list.isHidden = true
      stateView.isHidden = true
    } else if let currentState {
      // 退出编辑态要把结果区按原状态放回来：只藏不还原（清空后又输入）会剩下
      // 整块空白——historyView 藏了、列表还被关着。
      showState(currentState)
    } else {
      showList()
    }
    syncBarItems()
  }

  func showState(_ state: TiebaState) {
    if case .loading = state {
      // 贴 tab 的真实行是信息流卡片 → thread 同形；吧/人 = 通用行
      stateView.skeletonVariant = activeTab == .thread ? .thread : .row
    }
    currentState = state
    stateView.state = state
    // 编辑态（历史/建议区）不露出结果状态：只记账，退出编辑后由 updateChrome 还原。
    let editing = searchBar.isFirstResponder
    stateView.isHidden = editing
    list.isHidden = true
  }

  func showList() {
    currentState = nil
    stateView.isHidden = true
    list.isHidden = false
  }

  /// 顶部轻量加载指示：刷新/改排序且旧结果仍可见时用，不遮内容也不切骨架。
  /// 展示时列表顶部多让出 28pt，转圈独占一条呼吸带，不压住首行文字。
  func showInlineLoading() {
    guard !inlineLoadingVisible else { return }
    inlineLoadingVisible = true
    inlineLoadingIndicator.isHidden = false
    inlineLoadingIndicator.startAnimating()
    syncListTopInset()
  }

  func hideInlineLoading() {
    guard inlineLoadingVisible else { return }
    inlineLoadingVisible = false
    inlineLoadingIndicator.stopAnimating()
    syncListTopInset()
  }
}
