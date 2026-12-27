// 吧规：统一子页壳（上下文栏 + 16/700 内容列）下的阅读文档。
// - 数据/状态/高度缓存/幂等发布仍走 TiebaForumAPI.rules；不重建列表刷新主题。
// - 文本/图片/引用/链接/换行/前后言全部保留，正文 16pt、标题 17pt、段距 16–24。
// - 图片点击走共享查图器（转场源 = 当前图片视图 frame + 已加载位图）。
import UIKit
import Nuke
import NukeExtensions

final class TiebaForumRulesViewController: TiebaForumSubpageViewController {
  var screenTitle: String? { "吧规" }

  private let table = UITableView(frame: .zero, style: .plain)
  private let refreshControl = UIRefreshControl()
  private let chapters = UIButton(type: .system)
  private let stateView = TiebaStateContentView()
  private var rules: TiebaForumRules?
  private var isLoading = false

  private enum Row {
    case title(String)
    case author(name: String, portrait: String, time: String)
    case preface(String)
    case segment(TiebaRuleSegment)
    case footer(String)
  }

  private struct Section {
    let title: String?
    let number: Int
    var rows: [Row]
  }

  private var sections: [Section] = []
  private var contentSizeRegistration: UITraitChangeRegistration?
  private var currentState: State = .loading
  /// P2-11：自撑行高缓存（表宽 + 动态字体档 + 字号世代 + 行内容指纹）。
  /// 首次显示由 UIKit 自撑量一次，willDisplay 记下实际高度；之后 reload/滚动复用，
  /// 避免长吧规反复跑 systemLayoutSizeFitting。
  private var rowHeightCache: [String: CGFloat] = [:]
  private var reloadTask: Task<Void, Never>?
  private static let lineBreakHeight = TiebaDesignSystem.Space.ms

  isolated deinit {
    reloadTask?.cancel()
  }

  init(name: String, forumId: String) {
    super.init(name: name, forumId: forumId, subpageDescription: "吧内规则与说明")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private static let headerReuseID = "TiebaRuleSectionHeader"

  override func viewDidLoad() {
    super.viewDidLoad()
    chapters.setImage(UIImage(systemName: "list.number"), for: .normal)
    chapters.accessibilityLabel = "跳至吧规章节"
    chapters.showsMenuAsPrimaryAction = true
    chapters.isHidden = true
    contextBar.addTrailingControl(chapters)
    applyTheme()
    table.dataSource = self
    table.delegate = self
    table.backgroundColor = TiebaListAppearance.pageBackground
    table.separatorStyle = .none
    table.sectionHeaderTopPadding = 0
    table.contentInsetAdjustmentBehavior = .never
    table.register(TiebaRuleTitleCell.self, forCellReuseIdentifier: TiebaRuleTitleCell.reuseID)
    table.register(TiebaRuleAuthorCell.self, forCellReuseIdentifier: TiebaRuleAuthorCell.reuseID)
    table.register(TiebaRulePrefaceCell.self, forCellReuseIdentifier: TiebaRulePrefaceCell.reuseID)
    table.register(TiebaRuleTextCell.self, forCellReuseIdentifier: TiebaRuleTextCell.reuseID)
    table.register(TiebaRuleQuoteCell.self, forCellReuseIdentifier: TiebaRuleQuoteCell.reuseID)
    table.register(TiebaRuleImageCell.self, forCellReuseIdentifier: TiebaRuleImageCell.reuseID)
    table.register(TiebaRuleLinkCell.self, forCellReuseIdentifier: TiebaRuleLinkCell.reuseID)
    table.register(TiebaRuleSpacerCell.self, forCellReuseIdentifier: TiebaRuleSpacerCell.reuseID)
    table.register(TiebaRuleFooterCell.self, forCellReuseIdentifier: TiebaRuleFooterCell.reuseID)
    table.register(
      TiebaRuleSectionHeaderView.self, forHeaderFooterViewReuseIdentifier: Self.headerReuseID)
    table.rowHeight = UITableView.automaticDimension
    table.estimatedRowHeight = TiebaDesignSystem.Space.xl * 2
    refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    table.refreshControl = refreshControl

    stateView.translatesAutoresizingMaskIntoConstraints = false
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.skeletonVariant = .row
    stateView.skeletonCount = 6
    stateView.skeletonInsets = UIEdgeInsets(
      top: TiebaDesignSystem.Space.s, left: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.l, right: TiebaDesignSystem.Space.m)
    stateView.onButtonPress = { [weak self] id in
      guard id == "retry" else { return }
      self?.reload()
    }
    contentHost.addSubview(table)
    contentHost.addSubview(stateView)
    TiebaForumReadableColumn.constrain(table, in: contentHost)
    table.widthAnchor.constraint(lessThanOrEqualToConstant: 620).isActive = true
    TiebaForumReadableColumn.constrain(stateView, in: contentHost)
    stateView.widthAnchor.constraint(equalTo: table.widthAnchor).isActive = true
    NSLayoutConstraint.activate([
      table.topAnchor.constraint(equalTo: contentHost.topAnchor),
      table.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
      stateView.topAnchor.constraint(equalTo: contentHost.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
    ])
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaForumRulesViewController, _: UITraitCollection) in
      controller.handleContentSizeChange()
    }
    reload()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed else {
      return
    }
    reloadTask?.cancel()
    reloadTask = nil
    isLoading = false
    refreshControl.endRefreshing()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyInsets()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyInsets()
  }

  private func applyInsets() {
    let bottom = TiebaLayout.bottomContentInset(safeAreaBottom: view.safeAreaInsets.bottom)
    if abs(table.contentInset.bottom - bottom) > 0.5 {
      table.contentInset.bottom = bottom
    }
    let indicator = UIEdgeInsets(top: 0, left: 0, bottom: bottom, right: 0)
    if table.verticalScrollIndicatorInsets != indicator {
      table.verticalScrollIndicatorInsets = indicator
    }
  }

  private func applyTheme() {
    applyShellTheme()
    table.backgroundColor = TiebaListAppearance.pageBackground
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    stateView.isDark = TiebaChromeTheme.current.dark
  }

  override func refreshMediaVisibility() {
    rowHeightCache.removeAll(keepingCapacity: true)
    table.reloadData()
  }

  override func screenThemeDidChange() {
    guard isViewLoaded else { return }
    applyTheme()
    switch currentState {
    case .content:
      // 主题变化只刷新可见 cell/节头的主色元素，不整表重建（避免吧规图片重新请求）。
      refreshVisibleAppearance()
    case .loading, .empty, .error, .unavailable:
      showState(currentState)
    }
  }

  /// 主题变化：就地重配可见 cell 与节头的主色，不重建列表、不重新请求图片。
  private func refreshVisibleAppearance() {
    for cell in table.visibleCells {
      switch cell {
      case let cell as TiebaRuleTitleCell: cell.refreshAppearance()
      case let cell as TiebaRuleAuthorCell: cell.refreshAppearance()
      case let cell as TiebaRulePrefaceCell: cell.refreshAppearance()
      case let cell as TiebaRuleTextCell: cell.refreshAppearance()
      case let cell as TiebaRuleQuoteCell: cell.refreshAppearance()
      case let cell as TiebaRuleImageCell: cell.refreshAppearance()
      case let cell as TiebaRuleLinkCell: cell.refreshAppearance()
      case let cell as TiebaRuleFooterCell: cell.refreshAppearance()
      default: break
      }
    }
    for section in 0..<sections.count {
      (table.headerView(forSection: section) as? TiebaRuleSectionHeaderView)?.refreshAppearance()
    }
  }

  private func handleContentSizeChange() {
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    rowHeightCache.removeAll(keepingCapacity: true)
    // 字号变化只重配可见行并让表格重算行/节头高度；离屏行滚入时现取新字号，
    // 不整表重建，避免吧规图片被无谓地重新请求。
    let visible = table.indexPathsForVisibleRows ?? []
    if !visible.isEmpty {
      table.reloadRows(at: visible, with: .none)
    }
    table.beginUpdates()
    table.endUpdates()
    refreshVisibleAppearance()
  }

  // MARK: - 数据

  /// 下拉刷新与首载共用一条路径，只有用户下拉才补刷新触觉（原页面只在 onRefresh 里发）。
  private var isUserRefresh = false

  @objc private func handleRefresh() {
    isUserRefresh = true
    reload()
  }

  @objc private func reload() {
    guard !isLoading else {
      isUserRefresh = false
      refreshControl.endRefreshing()
      return
    }
    guard !forumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !forumId.isEmpty else {
      isUserRefresh = false
      if rules == nil { showState(.unavailable("缺少吧名或吧 ID，无法加载")) }
      refreshControl.endRefreshing()
      return
    }
    isLoading = true
    if rules == nil { showState(.loading) }
    let knownId = forumId
    let name = forumName
    reloadTask?.cancel()
    reloadTask = Task { @MainActor [weak self] in
      defer {
        if let self {
          self.isLoading = false
          self.isUserRefresh = false
          self.refreshControl.endRefreshing()
          self.reloadTask = nil
        }
      }
      do {
        let targetId = knownId.isEmpty
          ? try await TiebaForumBoardAPI.resolveForumId(forumName: name) : knownId
        guard !Task.isCancelled, let self else { return }
        guard !targetId.isEmpty else {
          if self.rules == nil { self.showState(.error("无法获取吧信息，请稍后重试")) }
          return
        }
        let result = try await TiebaForumAPI.rules(forumId: targetId)
        guard !Task.isCancelled else { return }
        // 幂等发布：内容与当前一致时跳过整表 reloadData（长吧规尤其贵，会重建所有自撑
        // 高度 cell 并丢掉滚动位置）；只有内容变化才重建 sections 并一次性发布。
        let previous = self.rules
        self.rules = result
        if let result {
          let unchanged = previous.map { Self.sameRules($0, result) } ?? false
          if !unchanged {
            self.buildSections(result)
            self.table.reloadData()
          }
          self.showState(.content)
        } else {
          self.showState(.empty)
        }
        if self.isUserRefresh { TiebaSceneHaptics.fire("toggle") }
      } catch {
        guard !Task.isCancelled, let self else { return }
        if self.rules == nil {
          self.showState(.error(TiebaErrorCopy.message(for: error)))
        } else {
          TiebaStatusPill.shared.show(message: TiebaErrorCopy.message(for: error), style: .error)
        }
      }
    }
  }

  /// 两次拉取的吧规内容是否一致（模型未标 Equatable 且不在本文件，就地逐字段比较）。
  private static func sameRules(_ lhs: TiebaForumRules, _ rhs: TiebaForumRules) -> Bool {
    lhs.title == rhs.title
      && lhs.publishTime == rhs.publishTime
      && lhs.preface == rhs.preface
      && lhs.authorName == rhs.authorName
      && lhs.authorPortrait == rhs.authorPortrait
      && lhs.sections.count == rhs.sections.count
      && zip(lhs.sections, rhs.sections).allSatisfy { pair in
        let (left, right) = pair
        return left.title == right.title && sameSegments(left.segments, right.segments)
      }
  }

  private static func sameSegments(_ lhs: [TiebaRuleSegment], _ rhs: [TiebaRuleSegment]) -> Bool {
    guard lhs.count == rhs.count else { return false }
    return zip(lhs, rhs).allSatisfy { pair in
      let (left, right) = pair
      switch (left, right) {
      case let (.text(a, aBold), .text(b, bBold)):
        return a == b && aBold == bBold
      case let (.image(a, aWidth, aHeight), .image(b, bWidth, bHeight)):
        return a == b && aWidth == bWidth && aHeight == bHeight
      case let (.link(aURL, aTitle), .link(bURL, bTitle)):
        return aURL == bURL && aTitle == bTitle
      case let (.quote(a), .quote(b)):
        return a == b
      case (.lineBreak, .lineBreak):
        return true
      default:
        return false
      }
    }
  }

  // MARK: - 内容

  private func buildSections(_ rules: TiebaForumRules) {
    let rawTitle: String
    if rules.title.isEmpty {
      rawTitle = forumName.isEmpty ? "本吧吧规" : "\(forumName)吧规"
    } else {
      rawTitle = rules.title.replacingOccurrences(of: "吧吧规", with: "吧规")
    }
    let title = rawTitle
    var head: [Row] = [.title(title)]
    if !rules.authorName.isEmpty || !rules.publishTime.isEmpty {
      head.append(
        .author(
          name: rules.authorName.isEmpty
            ? (forumName.isEmpty ? "本吧管理团队" : "\(forumName)吧管理团队")
            : rules.authorName,
          portrait: rules.authorPortrait,
          time: rules.publishTime
        )
      )
    }
    if !rules.preface.isEmpty { head.append(.preface(rules.preface)) }
    var built: [Section] = [Section(title: nil, number: 0, rows: head)]
    for (index, section) in rules.sections.enumerated() {
      built.append(
        Section(
          title: section.title.isEmpty ? "条款" : section.title,
          number: index + 1,
          rows: section.segments.map(Row.segment)
        )
      )
    }
    built.append(
      Section(
        title: nil,
        number: 0,
        rows: [.footer("以上内容来自\(forumName.isEmpty ? "本" : forumName)吧管理团队发布的管理规范")]
      )
    )
    sections = built
    let actions = sections.enumerated().compactMap { index, section -> UIAction? in
      guard let title = section.title else { return nil }
      return UIAction(title: "\(section.number). \(title)") { [weak self] _ in
        guard let self, self.sections.indices.contains(index), self.sections[index].title == title,
              self.table.numberOfSections > index else { return }
        self.table.layoutIfNeeded()
        let header = self.table.rectForHeader(inSection: index)
        let end = self.table.contentSize.height - self.table.bounds.height + self.table.adjustedContentInset.bottom
        let offset = max(0, min(header.minY, end))
        let focus = UIAccessibility.isVoiceOverRunning
        self.table.setContentOffset(CGPoint(x: 0, y: offset), animated: !focus && !TiebaReduceMotion.isEnabled)
        if focus {
          self.table.layoutIfNeeded()
          if let target = self.table.headerView(forSection: index) {
            UIAccessibility.post(notification: .layoutChanged, argument: target)
          }
        }
      }
    }
    chapters.menu = UIMenu(title: "吧规目录", children: actions)
    chapters.isHidden = actions.isEmpty
    rowHeightCache.removeAll(keepingCapacity: true)
  }

  /// 自撑行高缓存键：宽度/字体档/字号世代/行内容任一变化即失效，保留 Dynamic Type 与旋转正确性。
  private func heightCacheKey(for row: Row, width: CGFloat) -> String {
    var hasher = Hasher()
    hasher.combine(Int(width.rounded()))
    hasher.combine(traitCollection.preferredContentSizeCategory.rawValue)
    hasher.combine(TiebaTypography.generation)
    switch row {
    case .title(let text):
      hasher.combine(0)
      hasher.combine(text)
    case .author(let name, let portrait, let time):
      hasher.combine(1)
      hasher.combine(name)
      hasher.combine(portrait)
      hasher.combine(time)
    case .preface(let text):
      hasher.combine(2)
      hasher.combine(text)
    case .segment(let segment):
      switch segment {
      case .text(let text, let bold):
        hasher.combine(3)
        hasher.combine(text)
        hasher.combine(bold)
      case .image(let src, let w, let h):
        hasher.combine(4)
        hasher.combine(src)
        hasher.combine(w)
        hasher.combine(h)
      case .link(let url, let title):
        hasher.combine(5)
        hasher.combine(url)
        hasher.combine(title)
      case .quote(let text):
        hasher.combine(6)
        hasher.combine(text)
      case .lineBreak:
        hasher.combine(7)
      }
    case .footer(let text):
      hasher.combine(8)
      hasher.combine(text)
    }
    return String(hasher.finalize())
  }

  /// 图片显示宽度 = 表格宽（≤700）− 左右 16×2；下采样按实际显示宽 × 屏幕 scale。
  private func imageMaxPixel() -> CGFloat {
    let tableWidth = table.bounds.width > 0 ? table.bounds.width : view.bounds.width
    let width = max(min(tableWidth, TiebaLayout.maxContentWidth) - TiebaDesignSystem.Space.m * 2, 1)
    return width * max(traitCollection.displayScale, 1)
  }

  // MARK: - 状态

  private enum State {
    case loading
    case content
    case empty
    case error(String)
    case unavailable(String)
  }

  private func showState(_ state: State) {
    currentState = state
    chapters.isHidden = true
    stateView.isDark = TiebaChromeTheme.current.dark
    switch state {
    case .content:
      chapters.isHidden = chapters.menu?.children.isEmpty != false
      stateView.isHidden = true
      table.isHidden = false
    case .loading:
      stateView.state = .loading
      stateView.isHidden = false
      table.isHidden = true
    case .empty:
      stateView.state = .empty(
        image: "doc.text",
        text: "暂无吧规",
        secondary: "\(forumName.isEmpty ? "这个" : forumName)吧还没有设置吧规"
      )
      stateView.isHidden = false
      table.isHidden = true
    case .error(let message):
      stateView.state = .error(message: message)
      stateView.onButtonPress = { [weak self] id in
        guard id == "retry" else { return }
        self?.reload()
      }
      stateView.isHidden = false
      table.isHidden = true
    case .unavailable(let message):
      stateView.state = .custom(
        image: "exclamationmark.triangle",
        text: "无法打开",
        secondary: message,
        buttons: []
      )
      stateView.isHidden = false
      table.isHidden = true
    }
  }

  // MARK: - 图片预览

  private func previewRuleImage(from cell: TiebaRuleImageCell) {
    guard TiebaForumHeaderMetrics.allowsAvatar, let source = cell.previewSource() else { return }
    TiebaSceneHaptics.fire("press")
    let secureURL = TiebaNuke.secureURL(source.url)
    let item = TiebaPhotoItem(
      url: secureURL,
      thumbUrl: nil,
      isLong: false,
      width: Double(max(source.width, 0)),
      height: Double(max(source.height, 0))
    )
    _ = TiebaPhotoBrowser.present(
      items: [item],
      initialIndex: 0,
      transition: TiebaPhotoTransition(frame: source.frame, contextTitle: "吧规图片"),
      sourceImage: source.image,
      sourceCornerRadius: TiebaDesignSystem.Radius.media
    )
  }
}

// MARK: - 表格

extension TiebaForumRulesViewController: UITableViewDataSource, UITableViewDelegate {
  func numberOfSections(in tableView: UITableView) -> Int { sections.count }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    sections[section].rows.count
  }

  func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    guard let title = sections[section].title else { return nil }
    // 走复用队列：此前每次显示都新建（子视图 + 5 条约束全建），下拉刷新 reloadData 后
    // 全部重建；configure 已是就地更新语义。
    let header = table.dequeueReusableHeaderFooterView(withIdentifier: Self.headerReuseID)
      as? TiebaRuleSectionHeaderView
      ?? TiebaRuleSectionHeaderView(reuseIdentifier: Self.headerReuseID)
    header.configure(number: sections[section].number, title: title)
    return header
  }

  func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
    sections[section].title == nil ? 0 : UITableView.automaticDimension
  }

  func tableView(_ tableView: UITableView, estimatedHeightForHeaderInSection section: Int) -> CGFloat {
    sections[section].title == nil ? 0 : 40
  }

  func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
    guard sections.indices.contains(indexPath.section),
          sections[indexPath.section].rows.indices.contains(indexPath.row)
    else { return UITableView.automaticDimension }
    let row = sections[indexPath.section].rows[indexPath.row]
    // 空行固定 12pt（cell 内约束同值），直接给精确高度省掉一次自撑。
    if case .segment(.lineBreak) = row { return Self.lineBreakHeight }
    let width = tableView.bounds.width
    guard width > 1 else { return UITableView.automaticDimension }
    return rowHeightCache[heightCacheKey(for: row, width: width)] ?? UITableView.automaticDimension
  }

  func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
    let width = tableView.bounds.width
    guard width > 1,
          sections.indices.contains(indexPath.section),
          sections[indexPath.section].rows.indices.contains(indexPath.row)
    else { return }
    let row = sections[indexPath.section].rows[indexPath.row]
    if case .segment(.lineBreak) = row { return }
    let height = cell.bounds.height
    guard height > 0 else { return }
    if rowHeightCache.count > 400 { rowHeightCache.removeAll(keepingCapacity: true) }
    rowHeightCache[heightCacheKey(for: row, width: width)] = height
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let row = sections[indexPath.section].rows[indexPath.row]
    switch row {
    case .title(let text):
      let cell = tableView.dequeueReusableCell(
        withIdentifier: TiebaRuleTitleCell.reuseID, for: indexPath
      ) as! TiebaRuleTitleCell
      cell.configure(text: text)
      return cell
    case .author(let name, let portrait, let time):
      let cell = tableView.dequeueReusableCell(
        withIdentifier: TiebaRuleAuthorCell.reuseID, for: indexPath
      ) as! TiebaRuleAuthorCell
      cell.configure(name: name, portrait: portrait, time: time)
      return cell
    case .preface(let text):
      let cell = tableView.dequeueReusableCell(
        withIdentifier: TiebaRulePrefaceCell.reuseID, for: indexPath
      ) as! TiebaRulePrefaceCell
      cell.configure(text: text)
      return cell
    case .footer(let text):
      let cell = tableView.dequeueReusableCell(
        withIdentifier: TiebaRuleFooterCell.reuseID, for: indexPath
      ) as! TiebaRuleFooterCell
      cell.configure(text: text)
      return cell
    case .segment(let segment):
      switch segment {
      case .text(let text, let bold):
        if TiebaRulePrefaceCell.isWarning(text) {
          let cell = tableView.dequeueReusableCell(
            withIdentifier: TiebaRulePrefaceCell.reuseID, for: indexPath
          ) as! TiebaRulePrefaceCell
          cell.configure(text: text)
          return cell
        }
        let cell = tableView.dequeueReusableCell(
          withIdentifier: TiebaRuleTextCell.reuseID, for: indexPath
        ) as! TiebaRuleTextCell
        cell.configure(text: text, bold: bold)
        return cell
      case .quote(let text):
        let cell = tableView.dequeueReusableCell(
          withIdentifier: TiebaRuleQuoteCell.reuseID, for: indexPath
        ) as! TiebaRuleQuoteCell
        cell.configure(text: text)
        return cell
      case .image(let src, let width, let height):
        let cell = tableView.dequeueReusableCell(
          withIdentifier: TiebaRuleImageCell.reuseID, for: indexPath
        ) as! TiebaRuleImageCell
        cell.configure(src: src, width: width, height: height, maxPixel: imageMaxPixel())
        cell.onPreview = { [weak self, weak cell] in
          guard let self, let cell else { return }
          self.previewRuleImage(from: cell)
        }
        return cell
      case .link(let url, let title):
        let cell = tableView.dequeueReusableCell(
          withIdentifier: TiebaRuleLinkCell.reuseID, for: indexPath
        ) as! TiebaRuleLinkCell
        cell.configure(url: url, title: title)
        return cell
      case .lineBreak:
        return tableView.dequeueReusableCell(
          withIdentifier: TiebaRuleSpacerCell.reuseID, for: indexPath
        )
      }
    }
  }
}

// MARK: - 分组头（中性序号 + 标题）

private final class TiebaRuleSectionHeaderView: UITableViewHeaderFooterView {
  private let numberLabel = UILabel()
  private let titleLabel = UILabel()

  override init(reuseIdentifier: String?) {
    super.init(reuseIdentifier: reuseIdentifier)
    contentView.backgroundColor = .clear
    numberLabel.adjustsFontForContentSizeCategory = true
    numberLabel.setContentHuggingPriority(.required, for: .horizontal)
    numberLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping

    let row = UIStackView(arrangedSubviews: [numberLabel, titleLabel])
    row.axis = .horizontal
    row.alignment = .firstBaseline
    row.spacing = TiebaDesignSystem.Space.s
    row.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(row)
    NSLayoutConstraint.activate([
      numberLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: TiebaDesignSystem.Space.l),
      row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.l),
      row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
    ])
    applyFonts()
    applyTheme()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func applyFonts() {
    numberLabel.font = TiebaForumSubpageTone.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.footnote, weight: .semibold)
    )
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold)
  }

  private func applyTheme() {
    numberLabel.textColor = TiebaHomeAccessibleColor.brandForeground
    titleLabel.textColor = .label
  }

  func refreshAppearance() {
    applyFonts()
    applyTheme()
  }

  func configure(number: Int, title: String) {
    refreshAppearance()
    numberLabel.text = String(format: "%02d", number)
    titleLabel.text = title
    isAccessibilityElement = true
    accessibilityLabel = "第\(number)条，\(title)"
    accessibilityTraits = .header
    numberLabel.isAccessibilityElement = false
    titleLabel.isAccessibilityElement = false
  }
}

// MARK: - 单元格

/// 标题（17pt semibold 可选中文本）。
private final class TiebaRuleTitleCell: UITableViewCell {
  static let reuseID = "TiebaRuleTitleCell"
  private let symbol = UIImageView(image: UIImage(systemName: "doc.text.fill"))
  private let label = TiebaSelectableLabel(
    font: TiebaSimpleText.font(size: 23, weight: .semibold),
    color: .label
  )

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    label.accessibilityTraits.insert(.header)
    label.translatesAutoresizingMaskIntoConstraints = false
    symbol.tintColor = TiebaHomeAccessibleColor.brandForeground
    symbol.contentMode = .scaleAspectFit
    symbol.isAccessibilityElement = false
    let stack = UIStackView(arrangedSubviews: [symbol, label])
    stack.alignment = .top
    stack.spacing = TiebaDesignSystem.Space.s
    stack.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(stack)
    NSLayoutConstraint.activate([
      symbol.widthAnchor.constraint(equalToConstant: 22),
      symbol.heightAnchor.constraint(equalToConstant: 22),
      stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.m),
      stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func refreshAppearance() {
    label.font = TiebaSimpleText.font(
      size: 23, weight: .semibold)
    label.textColor = .label
    label.backgroundColor = .clear
  }

  func configure(text: String) {
    label.text = text
    refreshAppearance()
  }
}

/// 作者行（头像 28 + 昵称/发布时间）。
private final class TiebaRuleAuthorCell: UITableViewCell {
  static let reuseID = "TiebaRuleAuthorCell"
  private static let avatarSize: CGFloat = 28
  private let avatar = TiebaForumAvatarView(size: TiebaRuleAuthorCell.avatarSize)
  private let nameLabel = UILabel()
  private let timeLabel = UILabel()

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    avatar.accessibilityElementsHidden = true
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.numberOfLines = 0
    nameLabel.lineBreakMode = .byWordWrapping
    timeLabel.adjustsFontForContentSizeCategory = true
    timeLabel.textColor = TiebaAccessibleColors.metadata
    timeLabel.numberOfLines = 0
    timeLabel.lineBreakMode = .byWordWrapping
    let column = UIStackView(arrangedSubviews: [nameLabel, timeLabel])
    column.axis = .vertical
    column.spacing = TiebaDesignSystem.Space.xxs
    let row = UIStackView(arrangedSubviews: [avatar, column])
    row.axis = .horizontal
    row.alignment = .center
    row.spacing = TiebaDesignSystem.Space.s
    row.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      row.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.xs),
      row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func refreshAppearance() {
    nameLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.action, weight: .medium)
    timeLabel.font = TiebaForumSubpageTone.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.meta, weight: .regular))
    nameLabel.textColor = .label
    timeLabel.textColor = TiebaAccessibleColors.metadata
  }

  func configure(name: String, portrait: String, time: String) {
    // 同 Members：portrait 是裸 id，必须先过 avatarURL 归一化再下发。
    avatar.configure(
      url: TiebaForumHeaderMetrics.allowsAvatar ? (TiebaSimpleRowParser.avatarURL(portrait)?.absoluteString ?? "") : "",
      initial: name.isEmpty ? "吧" : name
    )
    nameLabel.text = name
    timeLabel.text = time
    timeLabel.isHidden = time.isEmpty
    refreshAppearance()
  }
}

/// 前言块（secondary 内嵌面，无边框；引用图标 + 说明）。
private final class TiebaRulePrefaceCell: UITableViewCell {
  static let reuseID = "TiebaRulePrefaceCell"
  private let box = UIView()
  private let label = TiebaSelectableLabel(
    font: TiebaSimpleText.font(size: TiebaDesignSystem.Typography.action, weight: .regular),
    color: TiebaAccessibleColors.metadata
  )
  private let icon = UIImageView(image: UIImage(systemName: "text.quote"))
  private var warning = false

  static func isWarning(_ text: String) -> Bool {
    let start = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return ["警告", "【警告】", "违规处罚", "严禁", "禁止", "⚠"].contains { start.hasPrefix($0) }
  }

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    box.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(box)
    icon.contentMode = .scaleAspectFit
    icon.setContentHuggingPriority(.required, for: .horizontal)
    icon.setContentCompressionResistancePriority(.required, for: .horizontal)
    icon.isAccessibilityElement = false
    label.translatesAutoresizingMaskIntoConstraints = false
    let stack = UIStackView(arrangedSubviews: [icon, label])
    stack.axis = .horizontal
    stack.alignment = .top
    stack.spacing = TiebaDesignSystem.Space.s
    stack.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(stack)
    NSLayoutConstraint.activate([
      box.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      box.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      box.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.s),
      box.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      icon.widthAnchor.constraint(equalToConstant: TiebaDesignSystem.Space.m),
      icon.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Space.m),
      stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: TiebaDesignSystem.Space.ms),
      stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -TiebaDesignSystem.Space.ms),
      stack.topAnchor.constraint(equalTo: box.topAnchor, constant: TiebaDesignSystem.Space.ms),
      stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
    ])
    refreshAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func refreshAppearance() {
    TiebaDesignSystem.Surface.applyInset(to: box)
    if warning { box.backgroundColor = UIColor.systemRed.withAlphaComponent(0.09) }
    icon.image = UIImage(systemName: warning ? "exclamationmark.triangle.fill" : "text.quote")
    icon.tintColor = warning ? TiebaHomeAccessibleColor.liked : TiebaAccessibleColors.metadata
    label.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: warning ? .medium : .regular)
    label.textColor = warning ? TiebaHomeAccessibleColor.liked : .label
    label.backgroundColor = .clear
  }

  func configure(text: String) {
    warning = Self.isWarning(text)
    label.text = text
    refreshAppearance()
  }
}

/// 正文段（16pt 可选中；bold = 强调段）。
private final class TiebaRuleTextCell: UITableViewCell {
  static let reuseID = "TiebaRuleTextCell"
  private let label = TiebaSelectableLabel(
    font: TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .regular),
    color: .label
  )
  private var isBold = false

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    label.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      label.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.s),
      label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func refreshAppearance() {
    let font = TiebaSimpleText.font(size: 17, weight: isBold ? .semibold : .regular)
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = ceil(max(font.lineHeight, font.pointSize * 27 / 17))
    paragraph.paragraphSpacing = font.pointSize * 0.35
    label.attributedText = NSAttributedString(string: label.text ?? "", attributes: [
      .font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph,
    ])
    label.textColor = .label
    label.backgroundColor = .clear
  }

  func configure(text: String, bold: Bool) {
    isBold = bold
    label.text = text
    refreshAppearance()
  }
}

/// 引用段（2pt 中性竖条 + secondary 内嵌面 + 16pt 可选中文本）。
private final class TiebaRuleQuoteCell: UITableViewCell {
  static let reuseID = "TiebaRuleQuoteCell"
  private var warning = false
  private let box = UIView()
  private let bar = UIView()
  private let label = TiebaSelectableLabel(
    font: TiebaSimpleText.font(size: TiebaDesignSystem.Typography.body, weight: .regular),
    color: TiebaAccessibleColors.metadata
  )

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    box.translatesAutoresizingMaskIntoConstraints = false
    box.clipsToBounds = true
    contentView.addSubview(box)
    bar.translatesAutoresizingMaskIntoConstraints = false
    bar.isUserInteractionEnabled = false
    box.addSubview(bar)
    label.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(label)
    NSLayoutConstraint.activate([
      box.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      box.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      box.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.s),
      box.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      bar.leadingAnchor.constraint(equalTo: box.leadingAnchor),
      bar.topAnchor.constraint(equalTo: box.topAnchor),
      bar.bottomAnchor.constraint(equalTo: box.bottomAnchor),
      bar.widthAnchor.constraint(equalToConstant: TiebaDesignSystem.Space.xxs),
      label.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
      label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -TiebaDesignSystem.Space.ms),
      label.topAnchor.constraint(equalTo: box.topAnchor, constant: TiebaDesignSystem.Space.ms),
      label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -TiebaDesignSystem.Space.ms),
    ])
    refreshAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func refreshAppearance() {
    TiebaDesignSystem.Surface.applyInset(to: box)
    if warning { box.backgroundColor = UIColor.systemRed.withAlphaComponent(0.09) }
    bar.backgroundColor = warning ? .systemRed : .separator
    label.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular)
    label.textColor = warning ? TiebaHomeAccessibleColor.liked : TiebaAccessibleColors.metadata
    label.backgroundColor = .clear
  }

  func configure(text: String) {
    warning = TiebaRulePrefaceCell.isWarning(text)
    label.text = text
    refreshAppearance()
  }
}

/// 图片段（src 为空 = 原页面的「[图片]」占位；有宽高按比例、高上限同单图，否则 180 兜底）。
/// 图片可点：转场源取自身 frame + 已加载位图；同 src 复用不重复请求。
private final class TiebaRuleImageCell: UITableViewCell {
  static let reuseID = "TiebaRuleImageCell"
  private let ruleImageView = UIImageView()
  private let overlayButton = UIButton(type: .custom)
  private let placeholder = UILabel()
  private var aspectConstraint: NSLayoutConstraint?
  private var fallbackHeight: NSLayoutConstraint?
  private var loadedSrc = ""
  private var retry: (() -> Void)?
  private var requestVersion = 0
  private var loadedURL: URL?
  private var segmentWidth: CGFloat = 0
  private var segmentHeight: CGFloat = 0
  private static let placeholderHeight: CGFloat = 28
  private static let defaultImageHeight: CGFloat = 180

  var onPreview: (() -> Void)?

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    ruleImageView.contentMode = .scaleAspectFit
    ruleImageView.clipsToBounds = true
    ruleImageView.layer.cornerRadius = TiebaDesignSystem.Radius.media
    ruleImageView.layer.cornerCurve = .continuous
    ruleImageView.backgroundColor = TiebaChromeTheme.current.surface(.secondary)
    ruleImageView.isAccessibilityElement = false
    ruleImageView.translatesAutoresizingMaskIntoConstraints = false
    placeholder.text = "[图片]"
    placeholder.numberOfLines = 0
    placeholder.textAlignment = .center
    placeholder.adjustsFontForContentSizeCategory = true
    placeholder.textColor = TiebaAccessibleColors.metadata
    placeholder.translatesAutoresizingMaskIntoConstraints = false
    overlayButton.translatesAutoresizingMaskIntoConstraints = false
    overlayButton.backgroundColor = .clear
    overlayButton.accessibilityLabel = "查看吧规图片"
    overlayButton.accessibilityHint = "双击查看大图"
    overlayButton.accessibilityTraits = .button
    overlayButton.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      if let retry = self.retry { retry() } else { self.onPreview?() }
    }, for: .touchUpInside)
    contentView.addSubview(ruleImageView)
    contentView.addSubview(placeholder)
    contentView.addSubview(overlayButton)
    NSLayoutConstraint.activate([
      ruleImageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      ruleImageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      ruleImageView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.s),
      ruleImageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      // 高度上限与单图同值（TiebaPostRowLayout.singleImageMaxHeight）。
      ruleImageView.heightAnchor.constraint(
        lessThanOrEqualToConstant: TiebaPostRowLayout.singleImageMaxHeight
      ),
      placeholder.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      placeholder.trailingAnchor.constraint(equalTo: ruleImageView.trailingAnchor),
      placeholder.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      overlayButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      overlayButton.heightAnchor.constraint(greaterThanOrEqualTo: placeholder.heightAnchor),

      overlayButton.leadingAnchor.constraint(equalTo: ruleImageView.leadingAnchor),
      overlayButton.trailingAnchor.constraint(equalTo: ruleImageView.trailingAnchor),
      overlayButton.topAnchor.constraint(equalTo: contentView.topAnchor),
      overlayButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
    ])
    refreshAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func prepareForReuse() {
    super.prepareForReuse()
    // 取消在途请求但保留已加载图片：字号/布局刷新复用 cell 时同一 src 不重复请求。
    requestVersion &+= 1
    retry = nil
    cancelRequest(for: ruleImageView)
    onPreview = nil
  }

  func refreshAppearance() {
    ruleImageView.backgroundColor = TiebaChromeTheme.current.surface(.secondary)
    placeholder.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.footnote, weight: .regular)
    placeholder.textColor = TiebaAccessibleColors.metadata
  }

  func configure(src: String, width: CGFloat, height: CGFloat, maxPixel: CGFloat) {
    requestVersion &+= 1
    retry = nil
    aspectConstraint?.isActive = false
    aspectConstraint = nil
    fallbackHeight?.isActive = false
    fallbackHeight = nil
    segmentWidth = width
    segmentHeight = height
    refreshAppearance()
    let allowed = TiebaForumHeaderMetrics.allowsAvatar
    guard allowed, !src.isEmpty, let url = URL(string: src),
      let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
      url.host?.isEmpty == false
    else {
      loadedSrc = ""
      loadedURL = nil
      cancelRequest(for: ruleImageView)
      ruleImageView.isHidden = true
      ruleImageView.image = nil
      placeholder.text = allowed ? "图片不可用" : "图片已隐藏"
      placeholder.isAccessibilityElement = true
      placeholder.isHidden = false
      overlayButton.isHidden = true
      overlayButton.isUserInteractionEnabled = false
      // 占位也要给图片视图一个确定高度，否则自适应高无解。
      let fixed = ruleImageView.heightAnchor.constraint(equalToConstant: max(Self.placeholderHeight, ceil(placeholder.font.lineHeight * 2)))
      fixed.isActive = true
      fallbackHeight = fixed
      return
    }
    placeholder.text = "重试"
    placeholder.isHidden = true
    placeholder.isAccessibilityElement = false
    overlayButton.accessibilityLabel = "查看吧规图片"
    overlayButton.accessibilityHint = "打开大图"
    ruleImageView.isHidden = false
    overlayButton.isHidden = false
    overlayButton.isUserInteractionEnabled = true
    if width > 0, height > 0, (height / width).isFinite, height / width > 0 {
      let ratio = ruleImageView.heightAnchor.constraint(
        equalTo: ruleImageView.widthAnchor, multiplier: height / width
      )
      ratio.priority = UILayoutPriority(999)
      ratio.isActive = true
      aspectConstraint = ratio
      // 长图上限：自然高超过 singleImageMaxHeight 时让 ratio (999) 让位，
      // 由等高上限 (998) 钉在最大高度（否则 750 ratio 直接被丢弃后高度无解）。
      let cap = ruleImageView.heightAnchor.constraint(
        equalToConstant: TiebaPostRowLayout.singleImageMaxHeight
      )
      cap.priority = UILayoutPriority(998)
      cap.isActive = true
      fallbackHeight = cap
    } else {
      let fixed = ruleImageView.heightAnchor.constraint(equalToConstant: Self.defaultImageHeight)
      fixed.isActive = true
      fallbackHeight = fixed
    }
    loadedURL = url
    let targetURL = TiebaNuke.secureURL(url)
    if loadedSrc == src, ruleImageView.image != nil {
      refreshAppearance()
      return
    }
    // 换了 src：先清旧图避免复用瞬间串图，再发起新请求。
    if loadedSrc != src { ruleImageView.image = nil }
    loadedSrc = src
    refreshAppearance()
    let version = requestVersion
    loadImage(
      with: targetURL,
      options: TiebaNuke.options(maxPixel: maxPixel),
      into: ruleImageView
    ) { [weak self] result in
      guard let self, self.requestVersion == version, self.loadedSrc == src,
            case .failure = result else { return }
      self.ruleImageView.image = nil
      self.placeholder.isHidden = false
      self.overlayButton.accessibilityLabel = "吧规图片加载失败"
      self.overlayButton.accessibilityHint = "重新加载图片"
      self.retry = { [weak self] in
        self?.configure(src: src, width: width, height: height, maxPixel: maxPixel)
      }
    }
  }

  /// 供查看器转场取源：窗口坐标 frame + 已加载位图 + 真实/回退尺寸。
  func previewSource() -> (url: URL, image: UIImage?, frame: CGRect, width: CGFloat, height: CGFloat)? {
    guard let loadedURL, !ruleImageView.isHidden, !overlayButton.isHidden else { return nil }
    let frame = ruleImageView.convert(ruleImageView.bounds, to: nil)
    let imageSize = ruleImageView.image?.size ?? .zero
    let width = segmentWidth > 0 ? segmentWidth : max(imageSize.width, frame.width)
    let height = segmentHeight > 0
      ? segmentHeight
      : max(imageSize.height, frame.height)
    return (loadedURL, ruleImageView.image, frame, width, height)
  }
}

/// 链接段（中性内嵌面上的一行品牌色链接）。
private final class TiebaRuleLinkCell: UITableViewCell {
  static let reuseID = "TiebaRuleLinkCell"
  private let button = TiebaForumHitTargetButton(type: .system)
  private var url = ""
  private var linkTitle = ""

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    button.contentHorizontalAlignment = .leading
    button.titleLabel?.numberOfLines = 0
    button.titleLabel?.lineBreakMode = .byWordWrapping
    button.translatesAutoresizingMaskIntoConstraints = false
    button.addAction(UIAction { [weak self] _ in
      guard let self, !self.url.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaLinkOpener.open(self.url)
    }, for: .touchUpInside)
    contentView.addSubview(button)
    NSLayoutConstraint.activate([
      button.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      button.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      button.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.s),
      button.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.s),
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func applyConfiguration() {
    var config = UIButton.Configuration.plain()
    config.title = linkTitle.isEmpty ? url : linkTitle
    config.image = UIImage(systemName: "link")
    config.imagePadding = TiebaDesignSystem.Space.s
    config.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.ms, leading: TiebaDesignSystem.Space.ms,
      bottom: TiebaDesignSystem.Space.ms, trailing: TiebaDesignSystem.Space.ms)
    config.baseForegroundColor = TiebaChromeTheme.current.tint
    config.background.backgroundColor = TiebaChromeTheme.current.surface(.secondary)
    config.background.cornerRadius = TiebaDesignSystem.Radius.media
    config.titleLineBreakMode = .byWordWrapping
    config.titleAlignment = .leading
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = TiebaSimpleText.font(
        size: TiebaDesignSystem.Typography.body, weight: .medium)
      return outgoing
    }
    button.configuration = config
    button.accessibilityHint = "打开链接"
  }

  func refreshAppearance() {
    applyConfiguration()
  }

  func configure(url: String, title: String) {
    self.url = url
    linkTitle = title
    applyConfiguration()
  }
}

/// 空行（原 lineBreak：12pt 段落间隔）。
private final class TiebaRuleSpacerCell: UITableViewCell {
  static let reuseID = "TiebaRuleSpacerCell"

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    let spacer = UIView()
    spacer.backgroundColor = .clear
    spacer.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(spacer)
    NSLayoutConstraint.activate([
      spacer.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Space.ms),
      spacer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      spacer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      spacer.topAnchor.constraint(equalTo: contentView.topAnchor),
      spacer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// 尾注（居中 caption）。
private final class TiebaRuleFooterCell: UITableViewCell {
  static let reuseID = "TiebaRuleFooterCell"
  private let label = UILabel()

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    label.adjustsFontForContentSizeCategory = true
    label.textAlignment = .center
    label.numberOfLines = 0
    label.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      label.topAnchor.constraint(equalTo: contentView.topAnchor, constant: TiebaDesignSystem.Space.l),
      label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -TiebaDesignSystem.Space.l),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func refreshAppearance() {
    label.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.meta, weight: .regular)
    label.textColor = TiebaAccessibleColors.metadata
  }

  func configure(text: String) {
    label.text = text
    refreshAppearance()
  }
}
