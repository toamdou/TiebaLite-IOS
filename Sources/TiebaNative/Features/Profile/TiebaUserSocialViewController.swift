// 关注和粉丝（sheet）：顶部真实用户身份（TiebaProfileAPI.profile 可缓存拉取，
// 失败用真实 UID 兜底、不编造）+ 页内下划线分段（关注 / 粉丝）+
// 连续用户行（48 头像 / 16 用户名 / 元信息 / 关注按钮）+ 分页 / 下拉刷新 / 骨架 / 空错态。
//
// 保留：openUser 收起 sheet 后在主导航栈打开用户主页；loadSeq 代际取消；
// 关注/取关真实 API + 失败回滚 + 登录守卫；关闭/离屏取消在途任务。
import UIKit

final class TiebaUserSocialViewController: UIViewController, TiebaNativeScreen,
  UITableViewDataSource, UITableViewDelegate
{
  private enum LoadState {
    case loading
    case loaded
    case failed
  }

  private enum Phase {
    case loading
    case list
    case error(String)
  }

  private let uid: String
  private let list = UITableView(frame: .zero, style: .plain)
  private let refreshControl = UIRefreshControl()
  private let topBar = UIView()
  private let identityRow = UIView()
  private let avatarView = TiebaForumAvatarView(size: 40)
  private let avatarPlaceholder = TiebaProfileAvatarPlaceholderView(size: 40)
  private let nameLabel = UILabel()
  private let metaLabel = UILabel()
  private let segmented = TiebaProfileUnderlineSegmentedControl(items: [
    TiebaProfileUnderlineSegmentedControl.Item(title: "关注", value: "following"),
    TiebaProfileUnderlineSegmentedControl.Item(title: "粉丝", value: "fans"),
  ])
  private let topHairline = TiebaProfileHairlineView()
  private let skeletonView = TiebaSocialSkeletonView()
  private let stateHost = TiebaSocialPassthroughOverlayView()
  private let stateEmptyView = TiebaProfileEmptyStateView()
  private let footerView = TiebaSocialFooterView()
  private var topBarHeight: NSLayoutConstraint?
  private var identityHeight: NSLayoutConstraint?
  private var lastHeaderWidth: CGFloat = 0
  private var traitRegistration: UITraitChangeRegistration?
  private var contentSizeRegistration: UITraitChangeRegistration?
  private var appearanceObservation: TiebaPreferenceObservation?

  private var fans: Bool
  private var users: [TiebaProfileSocialUser] = []
  private var page = 1
  private var hasMore = false
  private var isLoading = false
  private var isLoadingMore = false
  private var loadSeq = 0
  private var phase: Phase = .loading
  private var footerState: TiebaUserSocialFooterState = .hidden
  private var overlayKey = ""
  /// 当前加载任务：离屏/关闭/释放时取消，任务在 await 期间不强持有页面。
  private var loadTask: Task<Void, Never>?

  // 顶部身份（真实资料；可缓存拉取）
  private var profile: TiebaProfileDetail?
  private var profileState: LoadState = .loading
  private var profileTask: Task<Void, Never>?
  private var profileSeq = 0

  // 关注状态（本人关注列表默认已关注；用户操作后覆盖；失败回滚）
  private var followStates: [String: Bool] = [:]
  private var knownFans = Set<String>()
  private var followTasks: [String: Task<Void, Never>] = [:]

  private var isOwnProfile: Bool {
    !uid.isEmpty && uid == TiebaBackgroundSnapshot.shared.uid
  }

  private static let cellIdentifier = "TiebaSocialUserCell"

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

    navigationItem.title = "关注和粉丝"
    let close = UIBarButtonItem(
      image: UIImage(systemName: "xmark"),
      style: .plain,
      target: nil,
      action: nil
    )
    close.accessibilityLabel = "关闭"
    close.primaryAction = UIAction { [weak self] _ in self?.dismiss(animated: true) }
    navigationItem.leftBarButtonItem = close

    buildHeader()
    buildList()
    buildOverlays()

    traitRegistration = registerForTraitChanges([UITraitUserInterfaceStyle.self]) {
      (vc: TiebaUserSocialViewController, _: UITraitCollection) in
      DispatchQueue.main.async { [weak vc] in vc?.applyTheme() }
    }
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (vc: TiebaUserSocialViewController, _: UITraitCollection) in
      vc.handleContentSizeChange()
    }
    appearanceObservation = TiebaPreferenceChange.observe(keys: [
      TiebaListAppearance.key,
      TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey, TiebaTypography.followsBodyKey,
    ]) { [weak self] in
      self?.handleAppearanceChange()
    }
    applyTheme()
    loadProfileHeader()
    reload(reset: true)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let top = TiebaDesignSystem.Space.xs
    let bottom = view.safeAreaInsets.bottom + TiebaDesignSystem.Space.l
    if list.contentInset.top != top || list.contentInset.bottom != bottom {
      list.contentInset = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
    }
    let indicator = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
    if list.verticalScrollIndicatorInsets != indicator {
      list.verticalScrollIndicatorInsets = indicator
    }
    if abs(view.bounds.width - lastHeaderWidth) > 0.5 {
      lastHeaderWidth = view.bounds.width
      updateHeaderHeight()
    }
    if footerState != .hidden, footerView.superview != nil,
      abs(footerView.frame.width - list.bounds.width) > 0.5
    {
      footerView.frame = CGRect(
        x: 0, y: 0, width: list.bounds.width, height: TiebaSocialFooterView.height)
      list.tableFooterView = footerView
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed
    else { return }
    profileSeq += 1
    profileTask?.cancel()
    profileTask = nil
    loadTask?.cancel()
    loadTask = nil
    for task in followTasks.values { task.cancel() }
    followTasks.removeAll()
  }

  isolated deinit {
    loadTask?.cancel()
    profileTask?.cancel()
    for task in followTasks.values { task.cancel() }
  }

  // MARK: - 布局

  private func buildHeader() {
    topBar.translatesAutoresizingMaskIntoConstraints = false
    topBar.backgroundColor = TiebaListAppearance.pageBackground
    view.addSubview(topBar)

    identityRow.translatesAutoresizingMaskIntoConstraints = false
    topBar.addSubview(identityRow)

    avatarView.translatesAutoresizingMaskIntoConstraints = false
    avatarView.isAccessibilityElement = false
    avatarView.isHidden = true
    avatarPlaceholder.translatesAutoresizingMaskIntoConstraints = false
    avatarPlaceholder.isAccessibilityElement = false
    identityRow.addSubview(avatarPlaceholder)
    identityRow.addSubview(avatarView)

    nameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold)
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.numberOfLines = 2
    nameLabel.lineBreakMode = .byWordWrapping
    nameLabel.accessibilityTraits = .header
    metaLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular)
    metaLabel.adjustsFontForContentSizeCategory = true
    metaLabel.textColor = TiebaSelectionTone.secondaryText
    metaLabel.numberOfLines = 2
    metaLabel.lineBreakMode = .byWordWrapping
    let textStack = UIStackView(arrangedSubviews: [nameLabel, metaLabel])
    textStack.axis = .vertical
    textStack.alignment = .fill
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.translatesAutoresizingMaskIntoConstraints = false
    textStack.isUserInteractionEnabled = false
    identityRow.addSubview(textStack)

    segmented.setSelectedIndex(fans ? 1 : 0, animated: false)
    segmented.onSelect = { [weak self] index in
      guard let self else { return }
      self.segmented.setSelectedIndex(index, animated: true)
      self.switchSegment(fans: index == 1)
    }
    topBar.addSubview(segmented)
    topBar.addSubview(topHairline)

    let guide = UILayoutGuide()
    topBar.addLayoutGuide(guide)
    let identityH = identityRow.heightAnchor.constraint(equalToConstant: 48)
    identityHeight = identityH
    let barH = topBar.heightAnchor.constraint(
      equalToConstant: 48 + segmented.barHeight + TiebaProfileMetrics.hairline)
    topBarHeight = barH
    NSLayoutConstraint.activate([
      guide.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
      guide.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaProfileMetrics.contentMaxWidth),
      guide.leadingAnchor.constraint(
        greaterThanOrEqualTo: topBar.leadingAnchor, constant: TiebaProfileMetrics.pageMargin),
      guide.trailingAnchor.constraint(
        lessThanOrEqualTo: topBar.trailingAnchor, constant: -TiebaProfileMetrics.pageMargin),

      identityRow.topAnchor.constraint(equalTo: topBar.topAnchor),
      identityRow.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
      identityRow.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
      identityH,

      avatarPlaceholder.leadingAnchor.constraint(equalTo: identityRow.leadingAnchor),
      avatarPlaceholder.centerYAnchor.constraint(equalTo: identityRow.centerYAnchor),
      avatarPlaceholder.topAnchor.constraint(
        greaterThanOrEqualTo: identityRow.topAnchor, constant: TiebaDesignSystem.Space.xs),
      avatarPlaceholder.bottomAnchor.constraint(
        lessThanOrEqualTo: identityRow.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
      avatarView.leadingAnchor.constraint(equalTo: avatarPlaceholder.leadingAnchor),
      avatarView.trailingAnchor.constraint(equalTo: avatarPlaceholder.trailingAnchor),
      avatarView.topAnchor.constraint(equalTo: avatarPlaceholder.topAnchor),
      avatarView.bottomAnchor.constraint(equalTo: avatarPlaceholder.bottomAnchor),

      textStack.leadingAnchor.constraint(
        equalTo: avatarPlaceholder.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.trailingAnchor.constraint(
        equalTo: identityRow.trailingAnchor),
      textStack.centerYAnchor.constraint(equalTo: identityRow.centerYAnchor),
      textStack.topAnchor.constraint(
        greaterThanOrEqualTo: identityRow.topAnchor, constant: TiebaDesignSystem.Space.s),
      textStack.bottomAnchor.constraint(
        lessThanOrEqualTo: identityRow.bottomAnchor, constant: -TiebaDesignSystem.Space.s),

      segmented.topAnchor.constraint(equalTo: identityRow.bottomAnchor),
      segmented.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
      segmented.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
      segmented.bottomAnchor.constraint(
        equalTo: topBar.bottomAnchor, constant: -TiebaProfileMetrics.hairline),
      topHairline.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
      topHairline.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
      topHairline.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
      barH,
      topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
    ])
    let fill = guide.widthAnchor.constraint(
      equalTo: topBar.widthAnchor, constant: -TiebaProfileMetrics.pageMargin * 2)
    fill.priority = UILayoutPriority(999)
    fill.isActive = true
  }

  private func buildList() {
    list.translatesAutoresizingMaskIntoConstraints = false
    list.backgroundColor = TiebaListAppearance.pageBackground
    list.separatorStyle = .none
    list.contentInsetAdjustmentBehavior = .never
    list.alwaysBounceVertical = true
    list.keyboardDismissMode = .interactive
    list.rowHeight = UITableView.automaticDimension
    list.estimatedRowHeight = 76
    list.dataSource = self
    list.delegate = self
    list.register(TiebaSocialUserCell.self, forCellReuseIdentifier: Self.cellIdentifier)
    refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    list.refreshControl = refreshControl
    view.addSubview(list)
    NSLayoutConstraint.activate([
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: topBar.bottomAnchor),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
  }

  private func buildOverlays() {
    skeletonView.isHidden = true
    skeletonView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(skeletonView)
    stateHost.isHidden = true
    stateHost.translatesAutoresizingMaskIntoConstraints = false
    stateHost.addSubview(stateEmptyView)
    view.addSubview(stateHost)
    NSLayoutConstraint.activate([
      skeletonView.leadingAnchor.constraint(equalTo: list.leadingAnchor),
      skeletonView.trailingAnchor.constraint(equalTo: list.trailingAnchor),
      skeletonView.topAnchor.constraint(equalTo: list.topAnchor),
      skeletonView.bottomAnchor.constraint(equalTo: list.bottomAnchor),
      stateHost.leadingAnchor.constraint(equalTo: list.leadingAnchor),
      stateHost.trailingAnchor.constraint(equalTo: list.trailingAnchor),
      stateHost.topAnchor.constraint(equalTo: list.topAnchor),
      stateHost.bottomAnchor.constraint(equalTo: list.bottomAnchor),
      stateEmptyView.leadingAnchor.constraint(equalTo: stateHost.leadingAnchor),
      stateEmptyView.trailingAnchor.constraint(equalTo: stateHost.trailingAnchor),
      stateEmptyView.topAnchor.constraint(equalTo: stateHost.topAnchor),
      stateEmptyView.bottomAnchor.constraint(equalTo: stateHost.bottomAnchor),
    ])
  }

  /// 顶部身份区高度按当前内容列宽与字号测量（昵称/元信息 AX 不截断）。
  private func updateHeaderHeight() {
    guard isViewLoaded else { return }
    let ax = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    nameLabel.numberOfLines = ax ? 0 : 2
    metaLabel.numberOfLines = ax ? 0 : 2
    let width = view.bounds.width > 0 ? view.bounds.width : UIScreen.main.bounds.width
    let guideWidth = max(
      1, min(width - TiebaProfileMetrics.pageMargin * 2, TiebaProfileMetrics.contentMaxWidth))
    let textWidth = max(1, guideWidth - 40 - TiebaDesignSystem.Space.ms)
    nameLabel.preferredMaxLayoutWidth = textWidth
    metaLabel.preferredMaxLayoutWidth = textWidth
    let nameHeight = measuredLabelHeight(nameLabel, width: textWidth, maxLines: ax ? 0 : 2)
    let metaHeight = measuredLabelHeight(metaLabel, width: textWidth, maxLines: ax ? 0 : 2)
    let textHeight = nameHeight + (metaLabel.text?.isEmpty == false ? TiebaDesignSystem.Space.xxs + metaHeight : 0)
    let rowHeight = max(48, ceil(textHeight + TiebaDesignSystem.Space.m))
    if let identityHeight, abs(identityHeight.constant - rowHeight) > 0.5 {
      identityHeight.constant = rowHeight
      topBarHeight?.constant = rowHeight + segmented.barHeight + TiebaProfileMetrics.hairline
      view.setNeedsLayout()
    } else if let topBarHeight {
      let expected = rowHeight + segmented.barHeight + TiebaProfileMetrics.hairline
      if abs(topBarHeight.constant - expected) > 0.5 {
        topBarHeight.constant = expected
        view.setNeedsLayout()
      }
    }
  }

  private func measuredLabelHeight(_ label: UILabel, width: CGFloat, maxLines: Int) -> CGFloat {
    let text = label.text ?? ""
    guard !text.isEmpty else { return 0 }
    let size = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    if maxLines > 0 {
      return min(ceil(size.height), ceil(label.font.lineHeight) * CGFloat(maxLines))
    }
    return ceil(size.height)
  }

  // MARK: - 顶部身份资料

  private func loadProfileHeader() {
    profileTask?.cancel()
    profileSeq += 1
    let seq = profileSeq
    let target = uid
    guard !target.isEmpty else {
      profile = nil
      profileState = .failed
      applyProfileHeader()
      return
    }
    profileState = .loading
    applyProfileHeader()
    profileTask = Task { @MainActor [weak self] in
      do {
        let detail = try await TiebaProfileAPI.profile(uid: target)
        guard let self, !Task.isCancelled, self.profileSeq == seq, self.uid == target else { return }
        self.profile = detail
        self.profileState = .loaded
        self.profileTask = nil
        self.applyProfileHeader()
      } catch {
        guard let self, !Task.isCancelled, self.profileSeq == seq, self.uid == target else { return }
        self.profile = nil
        self.profileState = .failed
        self.profileTask = nil
        self.applyProfileHeader()
      }
    }
  }

  private func applyProfileHeader() {
    guard isViewLoaded else { return }
    switch profileState {
    case .loading:
      avatarView.isHidden = true
      avatarPlaceholder.isHidden = false
      nameLabel.text = ""
      metaLabel.text = uid.isEmpty ? "" : "UID \(uid)"
    case .loaded:
      if let p = profile {
        let rawName = !p.nameShow.isEmpty ? p.nameShow : p.name
        let display = rawName.isEmpty ? "UID \(uid)" : rawName
        nameLabel.text = display
        if !p.name.isEmpty && p.name != display {
          metaLabel.text = "@\(p.name)"
        } else {
          let uidText = p.uidText.isEmpty ? uid : p.uidText
          metaLabel.text = uidText.isEmpty ? "" : "贴吧UID：\(uidText)"
        }
        let url = TiebaSimpleRowParser.avatarURL(p.portrait)?.absoluteString ?? ""
        if !url.isEmpty {
          avatarView.configure(url: url, initial: String(display.prefix(1)))
          avatarView.isHidden = false
          avatarPlaceholder.isHidden = true
        } else {
          avatarView.isHidden = true
          avatarPlaceholder.isHidden = false
        }
      } else {
        avatarView.isHidden = true
        avatarPlaceholder.isHidden = false
        nameLabel.text = uid.isEmpty ? "" : "UID \(uid)"
        metaLabel.text = ""
      }
    case .failed:
      avatarView.isHidden = true
      avatarPlaceholder.isHidden = false
      nameLabel.text = uid.isEmpty ? "" : "UID \(uid)"
      metaLabel.text = uid.isEmpty ? "缺少用户 ID" : "用户资料暂不可用"
    }
    metaLabel.isHidden = (metaLabel.text ?? "").isEmpty
    updateHeaderHeight()
  }

  // MARK: - 数据

  private func reload(reset: Bool) {
    guard !uid.isEmpty else {
      list.refreshControl?.endRefreshing()
      loadTask?.cancel()
      loadTask = nil
      isLoading = false
      isLoadingMore = false
      users = []
      phase = .error("缺少用户 ID")
      applyPhase()
      return
    }
    if reset {
      // reset（切段/刷新/重试）取消在途请求立刻发新请求：旧段响应不再按网络速度
      // 拖住新段，同时用新的 loadSeq 作废旧回包与旧 reveal/发布。
      loadSeq += 1
      loadTask?.cancel()
      loadTask = nil
      isLoading = false
      isLoadingMore = false
    } else {
      guard !isLoading else {
        // 翻页入口已把页脚置 loading：被在途请求挡回时收回，避免永久转圈。
        isLoadingMore = false
        footerState = hasMore ? .more : .hidden
        updateFooter()
        list.refreshControl?.endRefreshing()
        return
      }
    }
    isLoading = true
    let seq = loadSeq
    let target = reset ? 1 : page + 1
    let targetUid = uid
    let targetFans = fans
    if reset, users.isEmpty {
      showLoadingState()
    }
    if reset, !users.isEmpty {
      list.refreshControl?.beginRefreshing()
    }
    loadTask?.cancel()
    loadTask = Task { @MainActor [weak self] in
      defer {
        if let self, seq == self.loadSeq {
          self.isLoading = false
          self.loadTask = nil
          self.list.refreshControl?.endRefreshing()
        }
      }
      do {
        let result = try await TiebaProfileAPI.socialList(
          uid: targetUid, fans: targetFans, page: target
        )
        guard let self, !Task.isCancelled, seq == self.loadSeq,
          self.uid == targetUid, self.fans == targetFans
        else { return }
        if self.isOwnProfile {
          if targetFans {
            if reset { self.knownFans.removeAll() }
            self.knownFans.formUnion(result.items.map(\.uid).filter { !$0.isEmpty })
          } else {
            for user in result.items where !user.uid.isEmpty && self.followStates[user.uid] == nil {
              self.followStates[user.uid] = true
            }
          }
        }
        if reset {
          self.users = result.items
          self.page = 1
        } else {
          let offset = self.list.contentOffset
          self.users.append(contentsOf: result.items)
          self.page = target
          self.reloadTablePreservingOffset(offset)
        }
        // 翻页空页直接收口，避免 has_more 失真时触底反复请求下一页。
        self.hasMore = result.hasMore && (reset || !result.items.isEmpty)
        self.isLoadingMore = false
        if reset {
          self.footerState = self.hasMore ? .more : .hidden
          self.reloadTablePreservingOffset(.zero, reset: true)
          self.showListState()
        } else {
          self.footerState = self.hasMore ? .more : .hidden
          self.updateFooter()
        }
      } catch {
        guard let self, !Task.isCancelled, seq == self.loadSeq,
          self.uid == targetUid, self.fans == targetFans
        else { return }
        let message = TiebaErrorCopy.message(for: error)
        if self.users.isEmpty {
          self.isLoadingMore = false
          self.footerState = .hidden
          self.updateFooter()
          self.phase = .error(message)
          self.applyPhase()
        } else {
          // 失败也要复位页脚；翻页失败留可点「重试」（点按 → loadMore）。
          self.isLoadingMore = false
          self.footerState = reset ? (self.hasMore ? .more : .hidden) : .retry
          self.updateFooter()
          TiebaStatusPill.shared.show(
            message: TiebaErrorCopy.isOffline(error) ? "网络不可用，请检查连接后重试" : message,
            style: .error,
            in: self.view
          )
        }
      }
    }
  }

  private func reloadTablePreservingOffset(_ offset: CGPoint, reset: Bool = false) {
    guard isViewLoaded else { return }
    list.reloadData()
    list.layoutIfNeeded()
    if !reset, offset.y > 0 {
      let maxY = max(0, list.contentSize.height - list.bounds.height + list.contentInset.bottom)
      let target = min(max(offset.y, 0), maxY)
      if abs(list.contentOffset.y - target) > 0.5 {
        list.setContentOffset(CGPoint(x: 0, y: target), animated: false)
      }
    }
  }

  private func showLoadingState() {
    phase = .loading
    footerState = .hidden
    updateFooter()
    applyPhase()
  }

  private func showListState() {
    phase = .list
    applyPhase()
  }

  private func applyPhase() {
    guard isViewLoaded else { return }
    switch phase {
    case .loading:
      list.isHidden = true
      skeletonView.isHidden = false
      stateHost.isHidden = true
    case .list:
      skeletonView.isHidden = true
      list.isHidden = false
      applyEmptyOrHideOverlay()
    case .error(let message):
      skeletonView.isHidden = true
      list.isHidden = true
      configureErrorOverlay(message)
      stateHost.isHidden = false
      view.bringSubviewToFront(stateHost)
    }
    updateFooter()
    view.bringSubviewToFront(topBar)
  }

  private func applyEmptyOrHideOverlay() {
    guard users.isEmpty else {
      stateHost.isHidden = true
      overlayKey = ""
      return
    }
    configureEmptyOverlay()
    stateHost.isHidden = false
    view.bringSubviewToFront(stateHost)
    view.bringSubviewToFront(topBar)
  }

  private var emptyOverlayKey: String { fans ? "empty:fans" : "empty:following" }

  private func configureEmptyOverlay() {
    let key = emptyOverlayKey
    guard overlayKey != key else { return }
    overlayKey = key
    if fans {
      stateEmptyView.configure(
        icon: "person.2",
        title: "还没有粉丝",
        subtitle: "当有人关注这个用户后，会出现在这里；也可以返回主页分享给更多人。",
        buttonTitle: "返回主页",
        buttonImage: "chevron.backward",
        buttonStyle: .secondary
      ) { [weak self] in
        self?.dismiss(animated: true)
      }
    } else {
      stateEmptyView.configure(
        icon: "person.crop.circle.badge.plus",
        title: "还没有关注任何人",
        subtitle: "关注感兴趣的用户后，可以更快看到他们的内容。",
        buttonTitle: "去逛动态",
        buttonImage: "square.grid.2x2",
        buttonStyle: .primary
      ) { [weak self] in
        self?.dismiss(animated: true) {
          TiebaNavigator.shared.selectTab(1)
        }
      }
    }
  }

  private func configureErrorOverlay(_ message: String) {
    let key = "error:\(message)"
    guard overlayKey != key else { return }
    overlayKey = key
    stateEmptyView.configure(
      icon: "exclamationmark.triangle",
      title: "加载失败",
      subtitle: message,
      buttonTitle: "重试",
      buttonImage: "arrow.clockwise",
      buttonStyle: .primary
    ) { [weak self] in
      self?.reload(reset: true)
    }
  }

  // MARK: - 页脚

  private func updateFooter() {
    guard isViewLoaded else { return }
    guard footerState != .hidden else {
      if list.tableFooterView != nil {
        list.tableFooterView = nil
      }
      return
    }
    footerView.applyTheme()
    footerView.configure(state: footerState)
    footerView.onTap = { [weak self] in self?.loadMore() }
    let width = max(list.bounds.width, view.bounds.width)
    footerView.frame = CGRect(
      x: 0, y: 0, width: width, height: TiebaSocialFooterView.height)
    if list.tableFooterView !== footerView {
      list.tableFooterView = footerView
    }
  }

  // MARK: - 事件

  @objc private func handleRefresh() {
    TiebaSceneHaptics.fire("press")
    reload(reset: true)
  }

  private func loadMore() {
    guard hasMore, !isLoading, !isLoadingMore, !users.isEmpty else { return }
    isLoadingMore = true
    footerState = .loading
    updateFooter()
    // reload(reset:) 同步启动 loadTask（isLoading 随之为 true 挡住重复翻页）；
    // 不额外包一层 Task，避免离屏取消 loadTask 后外层任务又把请求发出去。
    reload(reset: false)
  }

  private func switchSegment(fans next: Bool) {
    guard next != fans else { return }
    TiebaSceneHaptics.fire("segment")
    fans = next
    list.setContentOffset(.zero, animated: false)
    users = []
    page = 1
    hasMore = false
    isLoadingMore = false
    footerState = .hidden
    overlayKey = ""
    list.reloadData()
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

  private func isFollowing(_ user: TiebaProfileSocialUser) -> Bool {
    if let state = followStates[user.uid] { return state }
    return false
  }

  private func toggleFollow(_ user: TiebaProfileSocialUser, confirmed: Bool = false) {
    guard !user.uid.isEmpty, !user.portrait.isEmpty,
      user.uid != TiebaBackgroundSnapshot.shared.uid else { return }
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      dismiss(animated: true) {
        TiebaNavigator.shared.navigate(.login)
      }
      return
    }
    guard followTasks[user.uid] == nil else { return }
    let uid = user.uid
    let next = !isFollowing(user)
    if !next && !confirmed {
      let viewer = TiebaBackgroundSnapshot.shared.uid
      TiebaDestructiveConfirm.present(
        title: "取消关注", message: "确定取消关注「\(user.displayName)」吗？",
        confirmTitle: "取消关注", from: self
      ) { [weak self] in
        guard let self, viewer == TiebaBackgroundSnapshot.shared.uid, self.isFollowing(user) else { return }
        self.toggleFollow(user, confirmed: true)
      }
      return
    }
    followStates[uid] = next
    updateFollowUI(uid: uid)
    let portrait = user.portrait
    followTasks[uid] = Task { @MainActor [weak self] in
      do {
        try await TiebaProfileAPI.follow(portrait: portrait, follow: next)
        guard let self, !Task.isCancelled else { return }
        self.followTasks[uid] = nil
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: next ? "已关注" : "已取消关注", style: .success)
      } catch {
        guard let self, !Task.isCancelled else { return }
        self.followTasks[uid] = nil
        if self.followStates[uid] == next {
          self.followStates[uid] = !next
          self.updateFollowUI(uid: uid)
        }
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(
          message: TiebaErrorCopy.message(for: error),
          style: .error
        )
      }
    }
  }

  private func updateFollowUI(uid: String) {
    guard let index = users.firstIndex(where: { $0.uid == uid }),
      let cell = list.cellForRow(at: IndexPath(row: index, section: 0)) as? TiebaSocialUserCell
    else { return }
    cell.setFollowing(isFollowing(users[index]), name: users[index].displayName)
  }

  // MARK: - UITableView

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    users.count
  }

  func tableView(
    _ tableView: UITableView,
    cellForRowAt indexPath: IndexPath
  ) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(
      withIdentifier: Self.cellIdentifier, for: indexPath) as! TiebaSocialUserCell
    guard users.indices.contains(indexPath.row) else { return cell }
    let user = users[indexPath.row]
    cell.configure(
      user: user,
      isFollowing: isFollowing(user),
      followsViewer: isOwnProfile && knownFans.contains(user.uid),
      onOpen: { [weak self] in self?.openUser(user.uid) },
      onFollow: { [weak self] in self?.toggleFollow(user) }
    )
    return cell
  }

  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    guard scrollView === list, hasMore, !isLoading, !isLoadingMore, !users.isEmpty,
      list.bounds.height > 0
    else { return }
    let visibleBottom = scrollView.contentOffset.y + scrollView.bounds.height
      - scrollView.contentInset.bottom
    let remaining = scrollView.contentSize.height - visibleBottom
    if remaining <= 240 {
      loadMore()
    }
  }

  // MARK: - 字号 / 主题

  private func handleContentSizeChange() {
    guard isViewLoaded else { return }
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    refreshTypographyLayout()
  }

  /// 字号偏好变化（应用内界面/正文字号）：重排身份栏、分段、在屏行与空态字体。
  private func handleAppearanceChange() {
    guard isViewLoaded else { return }
    refreshTypographyLayout()
  }

  private func refreshTypographyLayout() {
    nameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold)
    metaLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular)
    segmented.refreshTypography()
    updateHeaderHeight()
    let offset = list.contentOffset
    if !users.isEmpty {
      reloadTablePreservingOffset(offset)
    } else {
      list.reloadData()
    }
    updateFooter()
    stateEmptyView.applyTheme()
    view.setNeedsLayout()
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
    topBar.backgroundColor = TiebaListAppearance.pageBackground
    segmented.applyTheme()
    topHairline.applyTheme()
    list.backgroundColor = TiebaListAppearance.pageBackground
    refreshControl.tintColor = theme.tint
    skeletonView.applyTheme()
    stateEmptyView.applyTheme()
    footerView.applyTheme()
    avatarPlaceholder.applyTheme()
    for case let cell as TiebaSocialUserCell in list.visibleCells {
      cell.applyTheme()
    }
  }
}

// MARK: - 用户行（48 头像 / 16 用户名 / 元信息≤2行 / 小型关注按钮 44 命中）

final class TiebaSocialUserCell: UITableViewCell {
  private let contentControl = TiebaSocialRowControl()
  private let avatar = TiebaForumAvatarView(size: 48)
  private let nameLabel = UILabel()
  private let metaLabel = UILabel()
  private let followButton = TiebaProfilePressButton(type: .system)
  private let hairline = TiebaProfileHairlineView()
  private let contentGuide = UILayoutGuide()

  private var onOpen: (() -> Void)?
  private var onFollow: (() -> Void)?
  private var isFollowing = false
  private var followsViewer = false
  private var displayName = ""
  private var traitRegistration: UITraitChangeRegistration?

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    selectionStyle = .none
    isAccessibilityElement = false

    contentControl.translatesAutoresizingMaskIntoConstraints = false
    contentControl.addTarget(self, action: #selector(handleOpen), for: .touchUpInside)
    contentView.addSubview(contentControl)

    avatar.translatesAutoresizingMaskIntoConstraints = false
    avatar.isAccessibilityElement = false
    avatar.isUserInteractionEnabled = false
    contentView.addSubview(avatar)

    nameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .semibold)
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.numberOfLines = 2
    nameLabel.lineBreakMode = .byWordWrapping
    nameLabel.isAccessibilityElement = false
    metaLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular)
    metaLabel.adjustsFontForContentSizeCategory = true
    metaLabel.textColor = TiebaSelectionTone.secondaryText
    metaLabel.numberOfLines = 2
    metaLabel.lineBreakMode = .byWordWrapping
    metaLabel.isAccessibilityElement = false
    let textStack = UIStackView(arrangedSubviews: [nameLabel, metaLabel])
    textStack.axis = .vertical
    textStack.alignment = .leading
    textStack.spacing = TiebaDesignSystem.Space.xxs
    textStack.translatesAutoresizingMaskIntoConstraints = false
    textStack.isUserInteractionEnabled = false
    contentView.addSubview(textStack)

    followButton.translatesAutoresizingMaskIntoConstraints = false
    followButton.setContentCompressionResistancePriority(.required, for: .horizontal)
    followButton.setContentHuggingPriority(.required, for: .horizontal)
    followButton.addTarget(self, action: #selector(handleFollow), for: .touchUpInside)
    contentView.addSubview(followButton)

    contentView.addLayoutGuide(contentGuide)
    contentView.addSubview(hairline)
    NSLayoutConstraint.activate([
      contentGuide.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
      contentGuide.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaProfileMetrics.contentMaxWidth),
      contentGuide.leadingAnchor.constraint(
        greaterThanOrEqualTo: contentView.leadingAnchor, constant: TiebaProfileMetrics.pageMargin),
      contentGuide.trailingAnchor.constraint(
        lessThanOrEqualTo: contentView.trailingAnchor, constant: -TiebaProfileMetrics.pageMargin),

      contentControl.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      contentControl.trailingAnchor.constraint(equalTo: followButton.leadingAnchor),
      contentControl.topAnchor.constraint(equalTo: contentView.topAnchor),
      contentControl.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

      avatar.leadingAnchor.constraint(equalTo: contentGuide.leadingAnchor),
      avatar.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      avatar.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.ms),
      avatar.bottomAnchor.constraint(
        lessThanOrEqualTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),

      textStack.leadingAnchor.constraint(
        equalTo: avatar.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.trailingAnchor.constraint(
        equalTo: followButton.leadingAnchor, constant: -TiebaDesignSystem.Space.ms),
      textStack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      textStack.topAnchor.constraint(
        greaterThanOrEqualTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.bottomAnchor.constraint(
        lessThanOrEqualTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),

      followButton.trailingAnchor.constraint(equalTo: contentGuide.trailingAnchor),
      followButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      followButton.topAnchor.constraint(
        greaterThanOrEqualTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.ms),
      followButton.bottomAnchor.constraint(
        lessThanOrEqualTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      followButton.heightAnchor.constraint(greaterThanOrEqualToConstant: TiebaProfileMetrics.minTapHeight),

      contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 72),

      hairline.leadingAnchor.constraint(equalTo: contentGuide.leadingAnchor),
      hairline.trailingAnchor.constraint(equalTo: contentGuide.trailingAnchor),
      hairline.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
    ])
    let fill = contentGuide.widthAnchor.constraint(
      equalTo: contentView.widthAnchor, constant: -TiebaProfileMetrics.pageMargin * 2)
    fill.priority = UILayoutPriority(999)
    fill.isActive = true

    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (cell: TiebaSocialUserCell, _: UITraitCollection) in
      cell.applyTypography()
    }
    applyTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(
    user: TiebaProfileSocialUser,
    isFollowing: Bool,
    followsViewer: Bool,
    onOpen: @escaping () -> Void,
    onFollow: @escaping () -> Void
  ) {
    self.onOpen = onOpen
    self.onFollow = onFollow
    self.displayName = user.displayName
    self.followsViewer = followsViewer
    followButton.isHidden = user.uid.isEmpty || user.portrait.isEmpty || user.uid == TiebaBackgroundSnapshot.shared.uid
    let handle = user.userName.trimmingCharacters(in: .whitespacesAndNewlines)
    let meta: String
    if !handle.isEmpty && handle != displayName {
      meta = "@\(handle)"
    } else if !user.uid.isEmpty && user.uid != displayName {
      meta = "UID \(user.uid)"
    } else {
      meta = ""
    }
    nameLabel.text = displayName
    metaLabel.text = meta
    metaLabel.isHidden = meta.isEmpty
    let url = TiebaSimpleRowParser.avatarURL(user.portrait)?.absoluteString ?? ""
    avatar.configure(url: url.isEmpty ? user.portrait : url, initial: String(displayName.prefix(1)))
    contentControl.isAccessibilityElement = true
    contentControl.accessibilityLabel = meta.isEmpty ? "\(displayName)，查看主页" : "\(displayName)，\(meta)，查看主页"
    contentControl.accessibilityHint = "双击打开用户主页"
    contentControl.accessibilityTraits = .button
    applyTypography()
    setFollowing(isFollowing, name: displayName)
  }

  func setFollowing(_ following: Bool, name: String) {
    isFollowing = following
    displayName = name
    updateFollowButton()
  }

  private func updateFollowButton() {
    let mutual = isFollowing && followsViewer
    let title = mutual ? "互相关注" : (isFollowing ? "已关注" : "关注")
    TiebaProfileButtons.configure(
      followButton,
      title: title,
      systemImage: mutual ? "arrow.left.arrow.right" : nil,
      style: isFollowing ? .secondary : .primary)
    followButton.accessibilityLabel = isFollowing
      ? "\(title) \(displayName)，双击取消关注" : "关注 \(displayName)"
  }

  func applyTypography() {
    let ax = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    nameLabel.numberOfLines = ax ? 0 : 2
    metaLabel.numberOfLines = ax ? 0 : 2
    nameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .semibold)
    metaLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular)
    updateFollowButton()
  }

  func applyTheme() {
    contentControl.applyTheme()
    hairline.applyTheme()
    updateFollowButton()
  }

  @objc private func handleOpen() {
    onOpen?()
  }

  @objc private func handleFollow() {
    TiebaSceneHaptics.fire("press")
    onFollow?()
  }
}

final class TiebaSocialRowControl: UIControl {
  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      backgroundColor = isHighlighted ? TiebaChromeTheme.current.surface(.secondary) : .clear
    }
  }

  func applyTheme() {
    if !isHighlighted { backgroundColor = .clear }
  }
}

// MARK: - 页脚（加载中 / 重试 / 加载更多）

final class TiebaSocialFooterView: UIView {
  static let height: CGFloat = 64
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let button = TiebaProfilePressButton(type: .system)
  private let contentGuide = UILayoutGuide()
  private var storedTitle = ""
  private var storedStyle: TiebaProfileButtonStyle = .plain
  var onTap: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    autoresizingMask = [.flexibleWidth]
    addLayoutGuide(contentGuide)
    spinner.translatesAutoresizingMaskIntoConstraints = false
    spinner.hidesWhenStopped = true
    spinner.color = TiebaSelectionTone.secondaryText
    addSubview(spinner)
    button.translatesAutoresizingMaskIntoConstraints = false
    button.addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    addSubview(button)
    NSLayoutConstraint.activate([
      contentGuide.centerXAnchor.constraint(equalTo: centerXAnchor),
      contentGuide.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaProfileMetrics.contentMaxWidth),
      contentGuide.leadingAnchor.constraint(
        greaterThanOrEqualTo: leadingAnchor, constant: TiebaProfileMetrics.pageMargin),
      contentGuide.trailingAnchor.constraint(
        lessThanOrEqualTo: trailingAnchor, constant: -TiebaProfileMetrics.pageMargin),
      spinner.centerXAnchor.constraint(equalTo: contentGuide.centerXAnchor),
      spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
      button.centerXAnchor.constraint(equalTo: contentGuide.centerXAnchor),
      button.centerYAnchor.constraint(equalTo: centerYAnchor),
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: TiebaProfileMetrics.minTapHeight),
      button.leadingAnchor.constraint(greaterThanOrEqualTo: contentGuide.leadingAnchor),
      button.trailingAnchor.constraint(lessThanOrEqualTo: contentGuide.trailingAnchor),
    ])
    let fill = contentGuide.widthAnchor.constraint(
      equalTo: widthAnchor, constant: -TiebaProfileMetrics.pageMargin * 2)
    fill.priority = UILayoutPriority(999)
    fill.isActive = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(state: TiebaUserSocialFooterState) {
    switch state {
    case .hidden:
      spinner.stopAnimating()
      spinner.isHidden = true
      button.isHidden = true
    case .loading:
      spinner.isHidden = false
      spinner.startAnimating()
      button.isHidden = true
    case .more:
      spinner.stopAnimating()
      spinner.isHidden = true
      button.isHidden = false
      storedTitle = "加载更多"
      storedStyle = .plain
      TiebaProfileButtons.configure(button, title: storedTitle, style: storedStyle)
      button.accessibilityLabel = "加载更多"
    case .retry:
      spinner.stopAnimating()
      spinner.isHidden = true
      button.isHidden = false
      storedTitle = "加载失败，点击重试"
      storedStyle = .plain
      TiebaProfileButtons.configure(button, title: storedTitle, style: storedStyle)
      button.accessibilityLabel = "加载失败，点击重试"
    }
  }

  func applyTheme() {
    spinner.color = TiebaSelectionTone.secondaryText
    if !button.isHidden, !storedTitle.isEmpty {
      TiebaProfileButtons.configure(
        button, title: storedTitle, style: storedStyle, theme: .current)
    }
  }

  @objc private func handleTap() {
    onTap?()
  }
}

/// 供页脚配置复用的状态别名（与 VC 私有枚举隔离）。
enum TiebaUserSocialFooterState {
  case hidden
  case more
  case loading
  case retry
}

// MARK: - 空态透传宿主（只拦截按钮，其余触摸穿透给列表下拉刷新）

final class TiebaSocialPassthroughOverlayView: UIView {
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard let hit = super.hitTest(point, with: event) else { return nil }
    var current: UIView? = hit
    while let view = current {
      if view is UIControl { return hit }
      current = view.superview
    }
    return nil
  }
}

// MARK: - 骨架（与用户行同几何：48 头像 + 名字/元信息 + 关注按钮骨块）

final class TiebaSocialSkeletonView: TiebaProfileSkeletonContainerView {
  private var traitRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = true
    buildRows()
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
    ]) { (view: TiebaSocialSkeletonView, _: UITraitCollection) in
      view.applyTheme()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func buildRows() {
    let guide = UILayoutGuide()
    addLayoutGuide(guide)
    let stack = UIStackView()
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 0
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    for index in 0..<4 {
      stack.addArrangedSubview(makeRowSkeleton(showsHairline: index < 3))
    }
    NSLayoutConstraint.activate([
      guide.centerXAnchor.constraint(equalTo: centerXAnchor),
      guide.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaProfileMetrics.contentMaxWidth),
      guide.leadingAnchor.constraint(
        greaterThanOrEqualTo: leadingAnchor, constant: TiebaProfileMetrics.pageMargin),
      guide.trailingAnchor.constraint(
        lessThanOrEqualTo: trailingAnchor, constant: -TiebaProfileMetrics.pageMargin),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: TiebaDesignSystem.Space.s),
      stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
      stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -TiebaDesignSystem.Space.l),
    ])
    let fill = guide.widthAnchor.constraint(
      equalTo: widthAnchor, constant: -TiebaProfileMetrics.pageMargin * 2)
    fill.priority = UILayoutPriority(999)
    fill.isActive = true
  }

  private func makeRowSkeleton(showsHairline: Bool) -> UIView {
    let row = UIView()
    row.translatesAutoresizingMaskIntoConstraints = false
    let avatar = makeBone(radius: 24)
    avatar.translatesAutoresizingMaskIntoConstraints = false
    row.addSubview(avatar)
    let name = makeBar(height: 16)
    name.widthAnchor.constraint(equalToConstant: 132).isActive = true
    let meta = makeBar(height: 12)
    meta.widthAnchor.constraint(equalToConstant: 88).isActive = true
    let textStack = UIStackView(arrangedSubviews: [name, meta])
    textStack.axis = .vertical
    textStack.alignment = .leading
    textStack.spacing = TiebaDesignSystem.Space.s
    textStack.translatesAutoresizingMaskIntoConstraints = false
    row.addSubview(textStack)
    let button = makeBar(height: 36, radius: TiebaDesignSystem.Radius.media)
    button.widthAnchor.constraint(equalToConstant: 68).isActive = true
    button.translatesAutoresizingMaskIntoConstraints = false
    row.addSubview(button)
    NSLayoutConstraint.activate([
      avatar.leadingAnchor.constraint(equalTo: row.leadingAnchor),
      avatar.centerYAnchor.constraint(equalTo: row.centerYAnchor),
      avatar.widthAnchor.constraint(equalToConstant: 48),
      avatar.heightAnchor.constraint(equalToConstant: 48),
      avatar.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: TiebaDesignSystem.Space.ms),
      avatar.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
      textStack.leadingAnchor.constraint(
        equalTo: avatar.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
      textStack.centerYAnchor.constraint(equalTo: row.centerYAnchor),
      textStack.trailingAnchor.constraint(
        lessThanOrEqualTo: button.leadingAnchor, constant: -TiebaDesignSystem.Space.s),
      button.trailingAnchor.constraint(equalTo: row.trailingAnchor),
      button.centerYAnchor.constraint(equalTo: row.centerYAnchor),
      button.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: TiebaDesignSystem.Space.ms),
      row.heightAnchor.constraint(equalToConstant: 76),
    ])
    if showsHairline {
      let line = makeBar(height: 0.5)
      row.addSubview(line)
      NSLayoutConstraint.activate([
        line.leadingAnchor.constraint(equalTo: row.leadingAnchor),
        line.trailingAnchor.constraint(equalTo: row.trailingAnchor),
        line.bottomAnchor.constraint(equalTo: row.bottomAnchor),
      ])
    }
    return row
  }

  func applyTheme() {
    // 骨块色随系统语义色自适应；保留入口便于主题回调。
  }
}
