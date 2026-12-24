// F-G · 私信只读查看页（get_group_msg / set_msg_readed）
//
// 贴吧私信走 im.tieba.baidu.com:8000 的 WebSocket（cmd=202003 get_group_msg、
// cmd=205006 set_msg_readed），api1 只交付了 wire 编解码与门面方法：
//   TiebaMessageExtraAPI.privateMessageGroups(groupIds:lastMsgIds:getType:)
//   TiebaMessageExtraAPI.markPrivateMessagesRead(groupId:peerUid:msgId:)
// 并在传输层缺失时抛 unsupportedTransport（当前恒为 false 可用）。
//
// 本页职责：只读展示消息，不提供输入框与发送；通道不可用时给出明确的边界态
// （而不是黑屏/崩溃），并保留重试。等 root 补齐 WS 传输层后本页无需改动即可用。
import UIKit

final class TiebaPrivateMessageViewController: UIViewController, TiebaNativeScreen {
  private let groupIds: [Int64]
  private let peerUid: Int64
  private let peerTitle: String

  private let table = UITableView(frame: .zero, style: .insetGrouped)
  private let stateView = TiebaStateContentView()
  private let footerLabel = UILabel()

  private var groups: [TiebaMessageExtraAPI.PrivateMessageGroup] = []
  private var messages: [TiebaMessageExtraAPI.PrivateMessage] = []
  private var isLoading = false
  private var loadTask: Task<Void, Never>?
  private var styleRegistration: UITraitChangeRegistration?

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
  }

  private var displayTitle: String {
    let name = peerTitle.isEmpty ? "私信" : peerTitle
    return "\(name) · 只读"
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
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    // sheet 里外层是普通 UINavigationController，不会走宿主 chrome：就地配标题与关闭。
    navigationItem.title = displayTitle
    navigationItem.rightBarButtonItem = closeBarItem
    table.delegate = self
    table.dataSource = self
    table.rowHeight = UITableView.automaticDimension
    table.estimatedRowHeight = 64
    table.backgroundColor = TiebaListAppearance.pageBackground
    table.register(UITableViewCell.self, forCellReuseIdentifier: "msg")
    table.tableFooterView = makeFooter()
    stateView.isHidden = true
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.onButtonPress = { [weak self] id in
      if id == "login" {
        TiebaNavigator.shared.navigate(.login)
      } else {
        self?.load()
      }
    }
    styleRegistration = registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (controller: TiebaPrivateMessageViewController, _) in
      controller.refreshTypography()
    }
    for subview in [table, stateView] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    // iPad 可读宽度：私信表最多 700pt 居中（窄屏/分屏铺满安全区，宽屏两侧留白与页面同底色）。
    let safe = view.safeAreaLayoutGuide
    let widthFill = table.widthAnchor.constraint(equalTo: safe.widthAnchor)
    widthFill.priority = UILayoutPriority(999)
    let widthCapped = table.widthAnchor.constraint(equalToConstant: TiebaLayout.maxContentWidth)
    widthCapped.priority = UILayoutPriority(998)
    NSLayoutConstraint.activate([
      table.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
      table.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth),
      widthFill,
      widthCapped,
      table.topAnchor.constraint(equalTo: view.topAnchor),
      table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
    ])
    if #available(iOS 26, *) {
      table.sectionHeaderTopPadding = 0
    }
    load()
  }

  /// 私信通道不可用的边界态（不是错误：能力尚未接入）。
  /// 传输层缺失不可通过重试恢复，因此不给会原地空转的「刷新」按钮。
  private func showUnavailable() {
    stateView.applyListState(
      .empty(
        image: "lock.slash",
        title: "私信通道尚未接入",
        subtitle: "贴吧私信依赖 WebSocket（ws_sec_key）传输层，当前版本尚未接入，暂无法查看或发送私信。",
        refresh: false
      )
    )
    stateView.isHidden = false
    table.isHidden = true
  }

  private func applyFooterFont() {
    footerLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta,
      weight: .regular
    )
  }

  /// Dynamic Type 档位变化：表格行与页脚都按新档位重算字体/行高。
  private func refreshTypography() {
    applyFooterFont()
    table.reloadData()
    view.setNeedsLayout()
  }

  private func makeFooter() -> UIView {
    applyFooterFont()
    footerLabel.textColor = tiebaTertiaryLabel
    footerLabel.textAlignment = .center
    footerLabel.numberOfLines = 0
    footerLabel.text = "只读模式 · 不提供发送"
    let container = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 56))
    container.addSubview(footerLabel)
    return container
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    guard let footer = table.tableFooterView else { return }
    let width = max(table.bounds.width, 1)
    let labelWidth = max(width - 32, 0)
    let textHeight = ceil(
      footerLabel.sizeThatFits(CGSize(width: labelWidth, height: .greatestFiniteMagnitude)).height
    )
    let height = max(56, textHeight + 20)
    let labelFrame = CGRect(x: 16, y: 10, width: labelWidth, height: textHeight)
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
    table.tableFooterView = footer
  }

  private var tiebaTertiaryLabel: UIColor {
    TiebaAccessibleColors.metadata
  }

  @objc private func closeTapped() {
    dismiss(animated: true)
  }

  func screenThemeDidChange() {
    let background = TiebaListAppearance.pageBackground
    view.backgroundColor = background
    view.tintColor = TiebaChromeTheme.current.tint
    table.backgroundColor = background
    footerLabel.textColor = tiebaTertiaryLabel
    stateView.isDark = TiebaChromeTheme.current.dark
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
    guard !isLoading else { return }
    guard TiebaMessageExtraAPI.isPrivateMessageTransportAvailable else {
      // api1 的门面当前恒抛 unsupportedTransport：直接给边界态，省一次无意义请求。
      showUnavailable()
      return
    }
    guard TiebaUserAPI.isLoggedIn else {
      stateView.state = .login(text: "请先登录", secondary: "登录后可查看私信")
      stateView.isHidden = false
      table.isHidden = true
      return
    }
    isLoading = true
    if messages.isEmpty {
      stateView.applyListState(.loading)
      stateView.isHidden = false
      table.isHidden = true
    }
    let requestedGroupIds = groupIds
    loadTask?.cancel()
    loadTask = Task { @MainActor [weak self] in
      defer { self?.isLoading = false }
      do {
        let result = try await TiebaMessageExtraAPI.privateMessageGroups(
          groupIds: requestedGroupIds,
          lastMsgIds: requestedGroupIds.map { _ in 0 }
        )
        guard !Task.isCancelled, let self else { return }
        self.groups = result
        let merged = result.flatMap(\.messages)
        var seenMsgIds = Set<Int64>()
        self.messages = merged.filter { message in
          message.msgId <= 0 || seenMsgIds.insert(message.msgId).inserted
        }.sorted {
          if $0.createTime != $1.createTime { return $0.createTime < $1.createTime }
          return $0.msgId < $1.msgId
        }
        if self.messages.isEmpty {
          self.stateView.applyListState(
            .empty(
              image: "bubble.left.and.bubble.right",
              title: "暂无消息",
              subtitle: "该会话还没有可展示的私信",
              refresh: true
            )
          )
          self.stateView.isHidden = false
          self.table.isHidden = true
        } else {
          self.stateView.isHidden = true
          self.table.isHidden = false
          self.table.reloadData()
          self.scrollToLatest()
          self.markLatestRead()
        }
      } catch {
        guard !Task.isCancelled, let self else { return }
        if self.messages.isEmpty {
          self.stateView.applyListState(.error(TiebaErrorCopy.message(for: error)))
          self.stateView.isHidden = false
          self.table.isHidden = true
        } else {
          // 已有消息保留展示，刷新失败给非阻断反馈（不把内容清成错误态）。
          self.stateView.isHidden = true
          self.table.isHidden = false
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
    Task { @MainActor in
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
    let cell = tableView.dequeueReusableCell(withIdentifier: "msg", for: indexPath)
    let message = messages[indexPath.row]
    let senderName = message.userName.isEmpty ? "贴吧用户" : message.userName
    let contentText = message.content.isEmpty ? "[非文本消息]" : message.content
    let time = TiebaTimeText.label(ms: message.createTime.timeIntervalSince1970 * 1000)
    var content = cell.defaultContentConfiguration()
    content.text = contentText
    content.textProperties.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body,
      weight: .regular
    )
    content.textProperties.numberOfLines = 0
    content.textProperties.lineBreakMode = .byWordWrapping
    content.secondaryText = time.isEmpty ? senderName : "\(senderName) · \(time)"
    content.secondaryTextProperties.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.caption,
      weight: .regular
    )
    content.secondaryTextProperties.color = TiebaAccessibleColors.metadata
    // 大字号下发送者与时间也允许换行，避免单行截断。
    content.secondaryTextProperties.numberOfLines = 0
    content.secondaryTextProperties.lineBreakMode = .byWordWrapping
    cell.contentConfiguration = content
    cell.selectionStyle = .none
    cell.isAccessibilityElement = true
    cell.accessibilityLabel = [senderName, time, contentText]
      .filter { !$0.isEmpty }
      .joined(separator: "，")
    cell.accessibilityTraits = .staticText
    return cell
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
        UIAction(title: "复制", image: UIImage(systemName: "doc.on.doc")) { _ in
          TiebaClipboard.setString(text)
          TiebaSceneHaptics.fire("action-success")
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
    nav.view.backgroundColor = theme.background
    nav.modalPresentationStyle = .pageSheet
    if let sheet = nav.sheetPresentationController {
      sheet.detents = [.medium(), .large()]
      sheet.prefersGrabberVisible = true
    }
    presenter.present(nav, animated: true)
  }
}
