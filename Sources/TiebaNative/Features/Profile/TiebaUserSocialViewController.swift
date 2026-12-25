// 粉丝 / 关注列表（旧实现）：分段切换 +
// 头像行 + 分页 + 下拉刷新。旧实现是盖在用户主页上的自绘覆盖层，这里改为系统
// sheet（同一能力，手势返回与滚动链路交给系统）。
import UIKit

final class TiebaUserSocialViewController: UIViewController, TiebaNativeScreen {
  private let uid: String
  private let list = TiebaKindListContentView()
  private let stateView = UIContentUnavailableView(configuration: .loading())
  private let segmented = TiebaScaledSegmentedControl(items: ["粉丝", "关注"])

  private var fans: Bool
  private var users: [TiebaProfileSocialUser] = []
  private var page = 1
  private var hasMore = false
  private var isLoading = false
  private var isLoadingMore = false
  /// 翻页数据到位后等列表真正 land 再收 footer（见 MessageList 同名字段）。
  private var loadMoreAwaitingLand = false
  private var loadSeq = 0
  /// 当前加载任务：离屏/关闭/释放时取消，任务在 await 期间不强持有页面。
  private var loadTask: Task<Void, Never>?
  private var traitRegistration: UITraitChangeRegistration?
  private var contentSizeRegistration: UITraitChangeRegistration?
  /// 切段撞上在途请求时把重置挂起（早退分支只作废在途结果，不能把这次切段丢掉）。
  private var pendingReset = false
  /// 行页发布（页键守卫 + 整页后台测量都收敛在 driver）。
  private lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "social-\(uid)")

  init(uid: String, fans: Bool) {
    self.uid = uid
    self.fans = fans
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    applySegmentedTypography()
    navigationItem.titleView = segmented
    segmented.selectedSegmentIndex = fans ? 0 : 1
    segmented.addTarget(self, action: #selector(handleSegmentChange), for: .valueChanged)
    let close = UIBarButtonItem(
      image: UIImage(systemName: "xmark"),
      style: .plain,
      target: nil,
      action: nil
    )
    close.accessibilityLabel = "关闭"
    close.primaryAction = UIAction { [weak self] _ in self?.dismiss(animated: true) }
    navigationItem.leftBarButtonItem = close

    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    list.palette = TiebaChromePalette.listPalette()
    list.horizontalInset = 10
    list.separatorHeight = 8
    list.reachEndThreshold = 0.3
    for subview in [list, stateView] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    NSLayoutConstraint.activate([
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: view.topAnchor),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
    ])
    // 本页是独立 sheet（不在路由壳的 live host 树里）：系统深浅切换时自己兜底
    // 重刷底色/列表色板（延后一拍等窗口级主题先落定）。
    traitRegistration = registerForTraitChanges([UITraitUserInterfaceStyle.self]) {
      (vc: TiebaUserSocialViewController, _: UITraitCollection) in
      DispatchQueue.main.async { [weak vc] in vc?.applyTheme() }
    }
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (vc: TiebaUserSocialViewController, _: UITraitCollection) in
      vc.handleContentSizeChange()
    }
    reload(reset: true)
  }

  /// 分段标题随 Dynamic Type / 界面字号缩放并抬高控件高度，避免大字号下被裁。
  private func applySegmentedTypography() {
    let font = TiebaSimpleText.uiFont(style: .footnote, weight: .medium)
    segmented.applyScaledTitleFont(font)
  }

  private func handleContentSizeChange() {
    guard isViewLoaded else { return }
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    applySegmentedTypography()
    if !users.isEmpty { publish(fresh: true) }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed
    else { return }
    loadTask?.cancel()
    loadTask = nil
  }

  isolated deinit {
    loadTask?.cancel()
  }

  /// 应用主题变化（导航壳回调 / sheet 自己的 trait 兜底）：刷新底色、色板与在屏行色。
  func screenThemeDidChange() {
    applyTheme()
  }

  private func applyTheme() {
    guard isViewLoaded else { return }
    let theme = TiebaChromeTheme.current
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = theme.tint
    list.palette = TiebaChromePalette.listPalette()
    stateView.tintColor = theme.tint
    list.refreshVisibleRowsSurface()
    if !users.isEmpty { publish(fresh: false) }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // [N5] 本页在 sheet 里是裸 UINavigationController 的子页：列表四边钉满 view（y=0），而列表
    // 固定不自调 inset（contentInsetAdjustmentBehavior = .never）、本页此前只设了 bottom ⇒
    // 首行用户卡上半被悬浮导航栏盖住、scrollToTop 停在栏下、下拉刷新 spinner 静止位也在栏后。
    // 与全仓其它列表页同口径（Forum / UserProfile / History / ThreadStore）补上顶部让位。
    let top = view.safeAreaInsets.top
    let bottom = view.safeAreaInsets.bottom + 24
    list.contentInsetTop = top
    list.contentInsetBottom = bottom
    let indicatorInsets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
    if list.collectionView.verticalScrollIndicatorInsets != indicatorInsets {
      list.collectionView.verticalScrollIndicatorInsets = indicatorInsets
    }
    // 行宽契约 = 列表宽 − 2×horizontalInset（本表 10pt 内缩）。
    driver.updateWidth(list.bounds.width - list.horizontalInset * 2)
  }

  // MARK: - 数据

  private func reload(reset: Bool) {
    guard !isLoading else {
      // 在途请求只认 loadSeq：切段（reset）时必须先作废它，否则旧段（粉丝/关注）结果
      // 会照常通过守卫写进已清空的新段，页号与 hasMore 也被旧段续写。
      if reset {
        loadSeq += 1
        pendingReset = true
        isLoadingMore = false
        loadMoreAwaitingLand = false
        if list.footerState == .loading { list.footerState = hasMore ? .more : .none }
        if users.isEmpty { showState(.loading) }
      } else {
        // 翻页入口已把页脚置 .loading：被在途请求挡回时收回，避免永久转圈。
        isLoadingMore = false
        loadMoreAwaitingLand = false
        list.footerState = hasMore ? .more : .none
      }
      list.endRefreshing()
      return
    }
    guard !uid.isEmpty else {
      list.endRefreshing()
      showState(.error("缺少用户 ID"))
      return
    }
    if reset {
      isLoadingMore = false
      loadMoreAwaitingLand = false
      if list.footerState == .loading { list.footerState = hasMore ? .more : .none }
    }
    isLoading = true
    if reset { loadSeq += 1 }
    let seq = loadSeq
    let target = reset ? 1 : page + 1
    let targetUid = uid
    let targetFans = fans
    if reset, users.isEmpty { showState(.loading) }
    loadTask?.cancel()
    loadTask = Task { @MainActor [weak self] in
      defer {
        if let self {
          self.isLoading = false
          self.loadTask = nil
          self.list.endRefreshing()
          // 刚才被作废的那次切段在这里补做（不补的话页面会一直停在空列表上）。
          let shouldReload = !Task.isCancelled && self.pendingReset
          self.pendingReset = false
          if shouldReload { self.reload(reset: true) }
        }
      }
      do {
        let result = try await TiebaProfileAPI.socialList(
          uid: targetUid, fans: targetFans, page: target
        )
        guard let self, !Task.isCancelled, seq == self.loadSeq else { return }
        if reset {
          self.users = result.items
          self.page = 1
        } else {
          self.users.append(contentsOf: result.items)
          self.page = target
        }
        // 翻页空页直接收口，避免 has_more 失真时触底反复请求下一页。
        self.hasMore = result.hasMore && (reset || !result.items.isEmpty)
        // 数据到手 ≠ 行能画：整页测量在后台跑，提前让位就是状态视图先消失、正文空白。
        self.list.revealWhenReady { [weak self] in
          self?.stateView.isHidden = true
          self?.list.isHidden = false
        }
        // 分页同页键重推；刷新/切段才换页键。翻页成功必须等 land 后再收 footer。
        if reset {
          self.publish(fresh: true) { [weak self] in
            guard let self else { return }
            self.list.footerState = self.hasMore ? .more : .none
          }
        } else {
          self.loadMoreAwaitingLand = true
          self.publish(fresh: false)
        }
      } catch {
        guard let self, !Task.isCancelled, seq == self.loadSeq else { return }
        let message = TiebaErrorCopy.message(for: error)
        if self.users.isEmpty {
          self.isLoadingMore = false
          self.loadMoreAwaitingLand = false
          self.list.footerState = .none
          self.showState(.error(message))
        } else {
          // 失败也要复位页脚：加载更多的入口把页脚设成了 .loading，没人复位就会
          // 永远停在转圈上；翻页失败改留一颗可点的「重试」（footerTap → loadMore）。
          self.isLoadingMore = false
          self.loadMoreAwaitingLand = false
          self.list.footerState = reset ? (self.hasMore ? .more : .none) : .retry
          TiebaStatusPill.shared.show(
            message: TiebaErrorCopy.isOffline(error) ? "网络不可用，请检查连接后重试" : message,
            style: .error,
            in: self.view
          )
        }
      }
    }
  }

  private func publish(fresh: Bool, onLanded: (@MainActor () -> Void)? = nil) {
    driver.publishTypedRows(
      fresh: fresh,
      onLanded: { [weak self] in
        guard let self else { return }
        if self.loadMoreAwaitingLand {
          self.loadMoreAwaitingLand = false
          self.isLoadingMore = false
          self.list.footerState = self.hasMore ? .more : .none
        }
        onLanded?()
      }
    ) { [weak self] () -> [TiebaTypedKindRow] in
      guard let self else { return [] }
      let theme = TiebaTypedSimpleRowColors.currentTheme()
      return users.isEmpty ? emptyRows(theme: theme) : users.map { .simple(row($0, theme: theme)) }
    }
  }

  private func emptyRows(theme: TiebaTypedSimpleRowColors) -> [TiebaTypedKindRow] {
    let icon = fans ? "person.crop.circle.badge.questionmark" : "person.crop.circle.badge.plus"
    let description = fans ? "还没有人关注 TA" : "TA 还没有关注任何人"
    let title = fans ? "暂无粉丝" : "暂无关注"
    return [
      .simple(TiebaTypedSimpleRow(
        variant: .summary,
        a11y: title,
        title: title,
        subtitle: description,
        icon: icon,
        marginH: 0,
        marginBottom: 0,
        colors: theme
      ))
    ]
  }

  private func row(_ user: TiebaProfileSocialUser, theme: TiebaTypedSimpleRowColors) -> TiebaTypedSimpleRow {
    TiebaTypedSimpleRow(
      variant: .user,
      a11y: user.displayName,
      title: user.displayName,
      subtitle: user.userName.isEmpty || user.userName == user.displayName
        ? "" : "@\(user.userName)",
      avatar: user.portrait,
      avatarInitial: String(user.displayName.prefix(2)),
      showsChevron: true,
      marginH: 0,
      marginV: 0,
      paddingH: 12,
      paddingV: 12,
      gap: 10,
      radius: 20,
      colors: theme
    )
  }

  private enum State {
    case loading
    case error(String)
  }

  private func showState(_ state: State) {
    switch state {
    case .loading:
      stateView.configuration = UIContentUnavailableConfiguration.loading()
      stateView.isHidden = false
    case .error(let message):
      stateView.showError(message) { [weak self] in self?.reload(reset: true) }
    }
    list.isHidden = true
  }

  // MARK: - 事件

  private func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, _, _):
      guard users.indices.contains(index) else { return }
      openUser(users[index].uid)
    case .reachEnd, .footerTap:
      loadMore()
    case .refreshRequested:
      TiebaSceneHaptics.fire("press")
      reload(reset: true)
    default:
      break
    }
  }

  private func loadMore() {
    guard hasMore, !isLoading, !isLoadingMore else { return }
    isLoadingMore = true
    list.footerState = .loading
    // reload(reset:) 同步启动 loadTask（isLoading 随之为 true 挡住重复翻页）；
    // 不额外包一层 Task，避免离屏取消 loadTask 后外层任务又把请求发出去。
    reload(reset: false)
  }

  @objc private func handleSegmentChange() {
    TiebaSceneHaptics.fire("segment")
    fans = segmented.selectedSegmentIndex == 0
    list.scrollToTop(animated: false)
    users = []
    hasMore = false
    isLoadingMore = false
    loadMoreAwaitingLand = false
    list.footerState = .none
    // 新段清空后直接进入加载态（reload 在途时挂起重载也会先显示 loading），
    // 不能先 publish 空行把「暂无粉丝/关注」当新段结果闪出来。
    reload(reset: true)
  }

  /// 行点击：收起本 sheet 后在主导航栈里打开该用户主页（本 sheet 无路由壳）。
  private func openUser(_ uid: String) {
    guard !uid.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    dismiss(animated: true) {
      TiebaNavigator.shared.navigate(.user(uid: uid))
    }
  }
}
