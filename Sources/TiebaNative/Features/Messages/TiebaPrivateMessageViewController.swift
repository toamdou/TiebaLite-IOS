// F-G · 私信只读查看页（get_group_msg / set_msg_readed）
//
// 贴吧私信走 im.tieba.baidu.com:8000 的 WebSocket（cmd=202003 get_group_msg、
// cmd=205006 set_msg_readed），api1 只交付了 wire 编解码与门面方法：
//   TiebaMessageExtraAPI.privateMessageGroups(groupIds:lastMsgIds:getType:)
//   TiebaMessageExtraAPI.markPrivateMessagesRead(groupId:peerUid:msgId:)
// 并在传输层缺失时抛 unsupportedTransport（当前恒为 false 可用）。
//
// 本页职责：只读展示消息（左右气泡），不提供输入框与发送；通道不可用时给出明确的
// 边界态（而不是黑屏/崩溃），并保留重试。等 root 补齐 WS 传输层后本页无需改动即可用。
import UIKit

final class TiebaPrivateMessageViewController: UIViewController, TiebaNativeScreen {
  private let groupIds: [Int64]
  private let peerUid: Int64
  private let peerTitle: String

  private let table = UITableView(frame: .zero, style: .plain)
  private let stateView = TiebaStateContentView()
  private let skeletonView = TiebaMessageSkeletonView(variant: .conversation)
  private let footerLabel = UILabel()

  private var groups: [TiebaMessageExtraAPI.PrivateMessageGroup] = []
  private var messages: [TiebaMessageExtraAPI.PrivateMessage] = []
  private let owner = TiebaMessageCaches.currentUID()
  private var invalidated = false
  private var sessionObserver: TiebaPreferenceObservation?
  private var readTask: Task<Void, Never>?
  private var isLoading = false
  private var loadTask: Task<Void, Never>?
  private var styleRegistration: UITraitChangeRegistration?
  private var typographyObservation: TiebaPreferenceObservation?
  private var lastTableWidth: CGFloat = 0

  init(groupIds: [Int64] = [], peerUid: Int64 = 0, peerTitle: String = "私信") {
    self.groupIds = groupIds
    self.peerUid = peerUid
    self.peerTitle = peerTitle
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  isolated deinit {
    loadTask?.cancel()
    readTask?.cancel()
  }

  private var displayTitle: String {
    invalidated || owner != TiebaMessageCaches.currentUID() || peerTitle.isEmpty ? "私信" : peerTitle
  }

  var screenTitle: String? { displayTitle }

  private lazy var closeBarItem: UIBarButtonItem = {
    UIBarButtonItem(
      title: "关闭",
      image: nil,
      target: self,
      action: #selector(closeTapped)
    )
  }()

  var screenRightBarItems: [UIBarButtonItem]? {
    [closeBarItem]
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaMessageStyle.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    // sheet 里外层是普通 UINavigationController，不会走宿主 chrome：就地配标题与关闭。
    navigationItem.title = displayTitle
    navigationItem.rightBarButtonItem = closeBarItem

    table.delegate = self
    table.dataSource = self
    table.rowHeight = UITableView.automaticDimension
    table.estimatedRowHeight = 80
    table.backgroundColor = .clear
    table.separatorStyle = .none
    table.contentInsetAdjustmentBehavior = .never
    table.register(
      TiebaPrivateMessageCell.self,
      forCellReuseIdentifier: TiebaPrivateMessageCell.reuseIdentifier
    )
    table.tableFooterView = makeFooter()
    if #available(iOS 26, *) {
      table.sectionHeaderTopPadding = 0
    }

    stateView.isHidden = true
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.onButtonPress = { [weak self] id in
      if id == "login" {
        TiebaNavigator.shared.navigate(.login)
      } else {
        self?.load()
      }
    }
    skeletonView.isHidden = true

    styleRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (controller: TiebaPrivateMessageViewController, _) in
      TiebaTypography.invalidateForSystemContentSizeCategoryChange()
      controller.refreshTypography()
    }
    typographyObservation = TiebaPreferenceChange.observe(
      keys: TiebaMessageSurface.typographyKeys
    ) { [weak self] in
      self?.refreshTypography()
    }

    for subview in [table, stateView, skeletonView] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    let safe = view.safeAreaLayoutGuide
    NSLayoutConstraint.activate([
      // 表格全宽（安全区左右），内容列由 cell 内部按 16pt 边距 / iPad 700pt 居中。
      table.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
      table.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
      table.topAnchor.constraint(equalTo: view.topAnchor),
      table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.topAnchor.constraint(equalTo: safe.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
      // 会话骨架：钉在安全区顶部（内部顶部留白 Space.s = 内容顶 +8），与表格 contentInset.top 同线。
      skeletonView.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
      skeletonView.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
      skeletonView.topAnchor.constraint(equalTo: safe.topAnchor),
      skeletonView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    TiebaMessageSurface.pinStateColumn(stateView, in: view)
    applyInsets()
    let token = NotificationCenter.default.addObserver(
      forName: TiebaSession.didChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.checkOwner() }
    }
    sessionObserver = TiebaPreferenceObservation(observer: token)
    checkOwner()
    load()
  }

  private func checkOwner() {
    guard !invalidated, owner != TiebaMessageCaches.currentUID() else { return }
    invalidated = true
    loadTask?.cancel()
    readTask?.cancel()
    groups.removeAll()
    messages.removeAll()
    table.reloadData()
    navigationItem.title = displayTitle
    (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
    showStateView {
      stateView.applyListState(.empty(image: "person.crop.circle", title: "账号已变更",
        subtitle: "请关闭后重新打开私信", refresh: false))
    }
  }

  /// 私信通道不可用的边界态（不是错误：能力尚未接入）。
  /// 传输层缺失不可通过重试恢复，因此不给会原地空转的「刷新」按钮。
  private func showUnavailable() {
    let wasHidden = stateView.isHidden
    stateView.applyListState(
      .empty(
        image: "lock.slash",
        title: "私信通道尚未接入",
        subtitle: "贴吧私信依赖 WebSocket（ws_sec_key）传输层，当前版本尚未接入，暂无法查看或发送私信。",
        refresh: false
      )
    )
    TiebaMessageSurface.handOff(
      incoming: stateView, hiding: [table, skeletonView], in: view
    )
    TiebaMessageSurface.presentStateEntrance(
      stateView, animated: wasHidden && view.window != nil
    )
  }

  private func showLoginRequired() {
    let wasHidden = stateView.isHidden
    stateView.state = .login(text: "请先登录", secondary: "登录后可查看私信")
    TiebaMessageSurface.handOff(
      incoming: stateView, hiding: [table, skeletonView], in: view
    )
    TiebaMessageSurface.presentStateEntrance(
      stateView, animated: wasHidden && view.window != nil
    )
    // 登录态变化会影响壳体感知（右栏/标题等）：通知宿主同步一次原生屏壳。
    (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
  }

  private func showStateView(_ apply: () -> Void) {
    let wasHidden = stateView.isHidden
    apply()
    TiebaMessageSurface.handOff(
      incoming: stateView, hiding: [table, skeletonView], in: view
    )
    TiebaMessageSurface.presentStateEntrance(
      stateView, animated: wasHidden && view.window != nil
    )
  }

  private func showSkeleton() {
    skeletonView.refreshColors()
    let wasHidden = skeletonView.isHidden
    TiebaMessageSurface.handOff(
      incoming: skeletonView, hiding: [table, stateView], in: view
    )
    TiebaMessageSurface.presentStateEntrance(
      skeletonView, animated: wasHidden && view.window != nil
    )
  }

  private func showConversation(_ next: [TiebaMessageExtraAPI.PrivateMessage]) {
    let previous = messages
    if !table.isHidden, !previous.isEmpty {
      guard previous != next else { return }
      let atBottom = table.contentOffset.y + table.bounds.height >=
        table.contentSize.height + table.adjustedContentInset.bottom - 2
      let anchor = table.indexPathsForVisibleRows?.sorted().first.flatMap { path -> (Int64, CGFloat)? in
        guard previous.indices.contains(path.row), previous[path.row].msgId > 0 else { return nil }
        return (previous[path.row].msgId, table.rectForRow(at: path).minY - table.contentOffset.y)
      }
      messages = next
      var applied = false
      if previous.allSatisfy({ $0.msgId > 0 }), next.allSatisfy({ $0.msgId > 0 }),
        let change = TiebaMessageListUpdate.diff(
          from: previous, to: next, key: { String($0.msgId) }, isEqual: { $0 == $1 }
        )
      {
        applied = TiebaMessageListUpdate.apply(change, from: previous.count, to: next.count, on: table)
      }
      if !applied { table.reloadData() }
      if atBottom {
        scrollToLatest()
      } else if let (id, delta) = anchor, let row = next.firstIndex(where: { $0.msgId == id }) {
        table.layoutIfNeeded()
        let y = table.rectForRow(at: IndexPath(row: row, section: 0)).minY - delta
        let bottom = table.contentSize.height + table.adjustedContentInset.bottom - table.bounds.height
        table.contentOffset.y = max(-table.adjustedContentInset.top, min(y, bottom))
      }
      return
    }
    messages = next
    table.reloadData()
    let wasHidden = table.isHidden
    TiebaMessageSurface.handOff(
      incoming: table, hiding: [stateView, skeletonView], in: view
    )
    TiebaMessageSurface.presentStateEntrance(
      table, animated: wasHidden && view.window != nil
    )
    scrollToLatest()
    markLatestRead()
  }

  private func applyInsets() {
    guard isViewLoaded else { return }
    let insets = UIEdgeInsets(
      top: view.safeAreaInsets.top + TiebaDesignSystem.Space.s,
      left: 0,
      bottom: view.safeAreaInsets.bottom + TiebaDesignSystem.Space.m,
      right: 0
    )
    let wasAtTop = table.contentOffset.y <= -table.adjustedContentInset.top + 0.5
    var changed = false
    if table.contentInset != insets {
      table.contentInset = insets
      changed = true
    }
    if table.verticalScrollIndicatorInsets != insets {
      table.verticalScrollIndicatorInsets = insets
    }
    if changed, wasAtTop {
      table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
    }
  }

  private func applyFooterFont() {
    footerLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta,
      weight: .regular
    )
  }

  /// Dynamic Type / 应用内字号变化：表格行与页脚都按新档位重算字体/行高；
  /// 原本停在最新一条底部时保持贴底，避免重载后看到中间某条。
  private func refreshTypography() {
    guard isViewLoaded else { return }
    applyFooterFont()
    let scrollView = table
    let minY = -scrollView.adjustedContentInset.top
    let maxY = max(
      minY,
      scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
    )
    let wasAtBottom = scrollView.contentOffset.y >= maxY - 2
    let offsetBefore = scrollView.contentOffset.y
    table.reloadData()
    view.setNeedsLayout()
    guard !messages.isEmpty, !table.isHidden else { return }
    view.layoutIfNeeded()
    if wasAtBottom {
      scrollToLatest()
    } else {
      let newMin = -scrollView.adjustedContentInset.top
      let newMax = max(
        newMin,
        scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
      )
      let target = min(max(offsetBefore, newMin), newMax)
      if abs(scrollView.contentOffset.y - target) > 0.5 {
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: target), animated: false)
      }
    }
  }

  private func makeFooter() -> UIView {
    applyFooterFont()
    footerLabel.textColor = TiebaMessageStyle.textTertiary
    footerLabel.textAlignment = .center
    footerLabel.numberOfLines = 0
    footerLabel.text = "只读模式 · 不提供发送"
    let container = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 56))
    container.backgroundColor = .clear
    container.addSubview(footerLabel)
    return container
  }

  private func layoutFooterIfNeeded() {
    guard let footer = table.tableFooterView else { return }
    let width = max(table.bounds.width, 1)
    let columnWidth = TiebaLayout.contentColumnWidth(for: width)
    let labelX = (width - columnWidth) / 2
    let textHeight = ceil(
      footerLabel.sizeThatFits(
        CGSize(width: max(columnWidth, 1), height: .greatestFiniteMagnitude)
      ).height
    )
    let height = max(56, textHeight + 20)
    let labelFrame = CGRect(x: labelX, y: 10, width: max(columnWidth, 1), height: textHeight)
    // UITableView 会把 footer 宽度铺到表宽，但不会布局我们手动添加的 label：
    // 首帧如果只比较 footer.frame，label 会停在 .zero 导致页脚文字不显示。
    guard abs(footer.frame.width - width) > 0.5
      || abs(footer.frame.height - height) > 0.5
      || abs(footerLabel.frame.width - labelFrame.width) > 0.5
      || abs(footerLabel.frame.height - labelFrame.height) > 0.5
      || abs(footerLabel.frame.minX - labelFrame.minX) > 0.5
      || abs(footerLabel.frame.minY - labelFrame.minY) > 0.5
    else {
      return
    }
    footer.frame = CGRect(x: 0, y: 0, width: width, height: height)
    footerLabel.frame = labelFrame
    // 同实例重复赋值在 UITableView 上不一定重算 footer 高度：先摘再挂。
    table.tableFooterView = nil
    table.tableFooterView = footer
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyInsets()
    layoutFooterIfNeeded()
    let width = table.bounds.width
    guard width > 0 else { return }
    let widthChanged = lastTableWidth > 0 && abs(width - lastTableWidth) > 0.5
    lastTableWidth = width
    guard widthChanged, !messages.isEmpty, !table.isHidden else { return }
    // 旋转 / 分屏 / sheet 档位变化：内容列内缩随表宽变化，重载重算气泡换行高度并保滚动位。
    let offsetBefore = table.contentOffset.y
    table.reloadData()
    table.layoutIfNeeded()
    let minY = -table.adjustedContentInset.top
    let maxY = max(
      minY,
      table.contentSize.height - table.bounds.height + table.adjustedContentInset.bottom
    )
    let target = min(max(offsetBefore, minY), maxY)
    if abs(table.contentOffset.y - target) > 0.5 {
      table.setContentOffset(CGPoint(x: table.contentOffset.x, y: target), animated: false)
    }
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyInsets()
  }

  @objc private func closeTapped() {
    dismiss(animated: true)
  }

  func screenThemeDidChange() {
    let theme = TiebaChromeTheme.current
    view.backgroundColor = TiebaMessageStyle.pageBackground
    view.tintColor = theme.tint
    navigationController?.navigationBar.tintColor = theme.navTint
    stateView.isDark = theme.dark
    skeletonView.refreshColors()
    footerLabel.textColor = TiebaMessageStyle.textTertiary
    if let visible = table.indexPathsForVisibleRows, !visible.isEmpty {
      table.reconfigureRows(at: visible)
    }
  }

  @discardableResult
  func screenScrollToTop(animated: Bool) -> Bool {
    guard !table.isHidden else { return false }
    let effectiveAnimated = animated && !TiebaReduceMotion.isEnabled
    table.setContentOffset(
      CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: effectiveAnimated)
    return true
  }

  // MARK: - 数据

  private func load() {
    guard !invalidated, owner == TiebaMessageCaches.currentUID(), !isLoading else { return }
    guard TiebaMessageExtraAPI.isPrivateMessageTransportAvailable else {
      // api1 的门面当前恒抛 unsupportedTransport：直接给边界态，省一次无意义请求。
      showUnavailable()
      return
    }
    guard !owner.isEmpty, TiebaUserAPI.isLoggedIn else {
      showLoginRequired()
      return
    }
    isLoading = true
    if messages.isEmpty {
      showSkeleton()
    }
    let requestedGroupIds = groupIds
    loadTask?.cancel()
    loadTask = Task { @MainActor [weak self] in
      defer { self?.isLoading = false }
      guard !Task.isCancelled, self?.invalidated == false,
        self?.owner == TiebaMessageCaches.currentUID() else { return }
      do {
        let result = try await TiebaMessageExtraAPI.privateMessageGroups(
          groupIds: requestedGroupIds,
          lastMsgIds: requestedGroupIds.map { _ in 0 }
        )
        guard !Task.isCancelled, let self, !self.invalidated, self.owner == TiebaMessageCaches.currentUID() else { return }
        self.groups = result
        let merged = result.flatMap(\.messages)
        var seenMsgIds = Set<Int64>()
        let next = merged.filter { message in
          message.msgId <= 0 || seenMsgIds.insert(message.msgId).inserted
        }.sorted {
          if $0.createTime != $1.createTime { return $0.createTime < $1.createTime }
          return $0.msgId < $1.msgId
        }
        if next.isEmpty {
          if !self.messages.isEmpty {
            self.messages = []
            self.table.reloadData()
          }
          self.showStateView {
            self.stateView.applyListState(
              .empty(
                image: "bubble.left.and.bubble.right",
                title: "暂无消息",
                subtitle: "该会话还没有可展示的私信",
                refresh: true
              )
            )
          }
        } else {
          self.showConversation(next)
        }
      } catch {
        guard !Task.isCancelled, let self, !self.invalidated, self.owner == TiebaMessageCaches.currentUID() else { return }
        if self.messages.isEmpty {
          self.showStateView {
            self.stateView.applyListState(.error(TiebaErrorCopy.message(for: error)))
          }
        } else {
          // 已有消息保留展示，刷新失败给非阻断反馈（不把内容清成错误态）。
          TiebaMessageSurface.handOff(
            incoming: self.table, hiding: [self.stateView, self.skeletonView], in: self.view
          )
          TiebaMessageSurface.presentStateEntrance(self.table, animated: false)
          TiebaStatusPill.shared.show(
            message: "加载失败：\(TiebaErrorCopy.message(for: error))",
            style: .error
          )
        }
      }
    }
  }

  /// 会话按时间升序展示：加载完成定位到最新一条（底部）。
  private func scrollToLatest() {
    guard !messages.isEmpty else { return }
    table.layoutIfNeeded()
    let last = IndexPath(row: messages.count - 1, section: 0)
    table.scrollToRow(at: last, at: .bottom, animated: false)
  }

  /// 末条已读回执：set_msg_readed（WS）。失败静默 —— 只读查看不能因回执失败而中断。
  private func markLatestRead() {
    guard let latest = messages.last else { return }
    let groupId = groups.first(where: { $0.messages.contains(where: { $0.id == latest.id }) })?.groupId
      ?? groups.first?.groupId
      ?? 0
    let targetUid = latest.userId != 0 ? latest.userId : peerUid
    guard groupId > 0, latest.msgId > 0, targetUid > 0 else { return }
    readTask?.cancel()
    readTask = Task { @MainActor [weak self] in
      guard let self, !Task.isCancelled, !self.invalidated, self.owner == TiebaMessageCaches.currentUID() else { return }
      _ = try? await TiebaMessageExtraAPI.markPrivateMessagesRead(
        groupId: groupId,
        peerUid: targetUid,
        msgId: latest.msgId
      )
    }
  }
}

extension TiebaPrivateMessageViewController: UITableViewDataSource, UITableViewDelegate {
  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    messages.count
  }

  func tableView(
    _ tableView: UITableView,
    cellForRowAt indexPath: IndexPath
  ) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(
      withIdentifier: TiebaPrivateMessageCell.reuseIdentifier, for: indexPath
    )
    guard let messageCell = cell as? TiebaPrivateMessageCell else { return cell }
    let message = messages[indexPath.row]
    let senderName = message.userName.isEmpty ? "贴吧用户" : message.userName
    let contentText = message.content.isEmpty ? "[非文本消息]" : message.content
    let time = TiebaTimeText.label(ms: message.createTime.timeIntervalSince1970 * 1000)
    let currentUid = Int64(TiebaMessageCaches.currentUID()) ?? 0
    // 自己的消息靠右（userId == 当前登录 UID）；其余（对方 / 未知）一律靠左。
    let isOwn = currentUid != 0 && message.userId == currentUid
    messageCell.configure(
      sender: senderName,
      time: time,
      content: contentText,
      isOwn: isOwn
    )
    return messageCell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
  }

  func tableView(
    _ tableView: UITableView,
    contextMenuConfigurationForRowAt indexPath: IndexPath,
    point: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard messages.indices.contains(indexPath.row) else { return nil }
    let text = messages[indexPath.row].content
    guard !text.isEmpty else { return nil }
    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
      UIMenu(children: [
        UIAction(title: "复制", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
          guard let self, !self.invalidated, self.owner == TiebaMessageCaches.currentUID() else { return }
          TiebaClipboard.setString(text)
          TiebaToast.show("已复制", success: true)
        }
      ])
    }
  }
}

extension TiebaPrivateMessageViewController {
  /// 从私信列表/消息根屏打开（无可用会话时也给同一入口）。
  static func open(from presenter: UIViewController) {
    let controller = TiebaPrivateMessageViewController()
    let nav = UINavigationController(rootViewController: controller)
    // 独立 sheet 导航栈不走宿主 chrome：栏按钮与容器底色对齐当前主题。
    let theme = TiebaChromeTheme.current
    nav.navigationBar.tintColor = theme.navTint
    nav.view.backgroundColor = TiebaMessageStyle.pageBackground
    nav.modalPresentationStyle = .pageSheet
    if let sheet = nav.sheetPresentationController {
      sheet.detents = [.medium(), .large()]
      sheet.prefersGrabberVisible = true
    }
    presenter.present(nav, animated: true)
  }
}

// MARK: - 私信只读气泡行

/// 私信只读气泡：对方靠左（主表面 / incomingBubbleSurface）、自己靠右（低饱和品牌主表面），
/// 16pt 圆角、正文 16pt、气泡内边距 12/8、最大宽 = 内容列 78%；时间 12pt 等宽数字在气泡下方居中。
/// 用于两行或大字号的自动高度，不提供输入/发送。
final class TiebaPrivateMessageCell: UITableViewCell {
  static let reuseIdentifier = "msg"

  private let columnView = UIView()
  private let bubbleView = UIView()
  private let contentLabel = UILabel()
  private let metaLabel = UILabel()
  private var columnLeading: NSLayoutConstraint?
  private var columnTrailing: NSLayoutConstraint?
  private var bubbleLeading: NSLayoutConstraint?
  private var bubbleTrailing: NSLayoutConstraint?
  private var appliedColumnInset: CGFloat = -1

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    selectionStyle = .none
    isAccessibilityElement = true
    accessibilityTraits = .staticText

    var background = UIBackgroundConfiguration.clear()
    background.backgroundColor = .clear
    background.cornerRadius = 0
    backgroundConfiguration = background

    columnView.translatesAutoresizingMaskIntoConstraints = false
    columnView.backgroundColor = .clear
    contentView.addSubview(columnView)

    bubbleView.translatesAutoresizingMaskIntoConstraints = false
    bubbleView.layer.cornerRadius = TiebaMessageStyle.cardRadius
    bubbleView.layer.cornerCurve = .continuous
    bubbleView.clipsToBounds = true
    columnView.addSubview(bubbleView)

    contentLabel.translatesAutoresizingMaskIntoConstraints = false
    contentLabel.numberOfLines = 0
    contentLabel.lineBreakMode = .byWordWrapping
    contentLabel.isAccessibilityElement = false
    contentLabel.setContentCompressionResistancePriority(.required, for: .vertical)
    bubbleView.addSubview(contentLabel)

    metaLabel.translatesAutoresizingMaskIntoConstraints = false
    metaLabel.numberOfLines = 0
    metaLabel.lineBreakMode = .byWordWrapping
    metaLabel.isAccessibilityElement = false
    metaLabel.setContentCompressionResistancePriority(.required, for: .vertical)
    columnView.addSubview(metaLabel)

    let leading = columnView.leadingAnchor.constraint(
      equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m)
    let trailing = columnView.trailingAnchor.constraint(
      equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m)
    columnLeading = leading
    columnTrailing = trailing

    let bubbleLead = bubbleView.leadingAnchor.constraint(equalTo: columnView.leadingAnchor)
    let bubbleTrail = bubbleView.trailingAnchor.constraint(equalTo: columnView.trailingAnchor)
    bubbleLeading = bubbleLead
    bubbleTrailing = bubbleTrail

    NSLayoutConstraint.activate([
      leading,
      trailing,
      columnView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.xs),
      columnView.bottomAnchor.constraint(
        equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),

      bubbleView.topAnchor.constraint(equalTo: columnView.topAnchor),
      bubbleView.widthAnchor.constraint(lessThanOrEqualTo: columnView.widthAnchor, multiplier: 0.78),
      bubbleView.leadingAnchor.constraint(greaterThanOrEqualTo: columnView.leadingAnchor),
      bubbleView.trailingAnchor.constraint(lessThanOrEqualTo: columnView.trailingAnchor),

      contentLabel.leadingAnchor.constraint(
        equalTo: bubbleView.leadingAnchor, constant: TiebaDesignSystem.Space.ms),
      contentLabel.trailingAnchor.constraint(
        equalTo: bubbleView.trailingAnchor, constant: -TiebaDesignSystem.Space.ms),
      contentLabel.topAnchor.constraint(
        equalTo: bubbleView.topAnchor, constant: TiebaDesignSystem.Space.s),
      contentLabel.bottomAnchor.constraint(
        equalTo: bubbleView.bottomAnchor, constant: -TiebaDesignSystem.Space.s),

      metaLabel.topAnchor.constraint(
        equalTo: bubbleView.bottomAnchor, constant: TiebaDesignSystem.Space.xs),
      metaLabel.bottomAnchor.constraint(equalTo: columnView.bottomAnchor),
      metaLabel.centerXAnchor.constraint(equalTo: columnView.centerXAnchor),
      metaLabel.leadingAnchor.constraint(greaterThanOrEqualTo: columnView.leadingAnchor),
      metaLabel.trailingAnchor.constraint(lessThanOrEqualTo: columnView.trailingAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard bounds.width > 0 else { return }
    let inset = TiebaLayout.horizontalContentInset(for: bounds.width)
    if abs(inset - appliedColumnInset) > 0.5 {
      appliedColumnInset = inset
      columnLeading?.constant = inset
      columnTrailing?.constant = -inset
      contentView.layoutIfNeeded()
    }
  }

  func configure(
    sender: String,
    time: String,
    content: String,
    isOwn: Bool
  ) {
    contentLabel.text = content
    contentLabel.font = TiebaMessageStyle.bubbleFont
    contentLabel.textColor = TiebaMessageStyle.textPrimary

    metaLabel.text = time.isEmpty ? sender : time
    metaLabel.font = TiebaMessageStyle.metaFont
    metaLabel.textColor = TiebaMessageStyle.textTertiary
    metaLabel.textAlignment = .center

    bubbleView.backgroundColor = isOwn
      ? TiebaMessageStyle.outgoingBubbleSurface
      : TiebaMessageStyle.incomingBubbleSurface

    bubbleLeading?.isActive = !isOwn
    bubbleTrailing?.isActive = isOwn

    accessibilityLabel = [sender, time, content]
      .filter { !$0.isEmpty }
      .joined(separator: "，")
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    contentLabel.text = nil
    metaLabel.text = nil
    accessibilityLabel = nil
  }
}
