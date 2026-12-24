// 吧规（旧实现）：系统 insetGrouped 列表 + PbContent
// 段落渲染（文本 / 图片 / 引用 / 链接 / 换行），数据来自 TiebaForumAPI.rules（proto 单源）。
import UIKit
import Nuke
import NukeExtensions

final class TiebaForumRulesViewController: UIViewController, TiebaNativeScreen {
  var screenTitle: String? { "吧规" }

  private let name: String
  private let forumId: String

  private let table = UITableView(frame: .zero, style: .insetGrouped)
  private let refreshControl = UIRefreshControl()
  private let stateView = UIContentUnavailableView(configuration: .loading())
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

  isolated deinit {
    reloadTask?.cancel()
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

  init(name: String, forumId: String) {
    // 吧名规范形 = 不带「吧」后缀，标题/尾注自己补「吧」，避免「XX吧吧吧规」。
    self.name = name.tiebaForumName
    self.forumId = forumId.trimmingCharacters(in: .whitespacesAndNewlines)
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private static let headerReuseID = "TiebaRuleSectionHeader"

  override func viewDidLoad() {
    super.viewDidLoad()
    applyTheme()
    table.dataSource = self
    table.delegate = self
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
    table.estimatedRowHeight = 60
    table.sectionHeaderTopPadding = 12
    refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    table.refreshControl = refreshControl
    stateView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(table)
    view.addSubview(stateView)
    TiebaForumReadableColumn.constrain(table, in: view)
    NSLayoutConstraint.activate([
      table.topAnchor.constraint(equalTo: view.topAnchor),
      table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: view.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaForumRulesViewController, _: UITraitCollection) in
      controller.handleContentSizeChange()
    }
    reload()
  }

  private func applyTheme() {
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    table.backgroundColor = TiebaListAppearance.pageBackground
    refreshControl.tintColor = TiebaChromeTheme.current.tint
  }

  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    applyTheme()
    if table.isHidden == false {
      table.reloadData()
    }
    switch currentState {
    case .content:
      break
    case .loading, .empty, .error, .unavailable:
      showState(currentState)
    }
  }

  private func handleContentSizeChange() {
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    rowHeightCache.removeAll(keepingCapacity: true)
    table.reloadData()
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
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !forumId.isEmpty else {
      isUserRefresh = false
      if rules == nil { showState(.unavailable("缺少吧名或吧 ID，无法加载")) }
      refreshControl.endRefreshing()
      return
    }
    isLoading = true
    if rules == nil { showState(.loading) }
    let knownId = forumId
    let name = self.name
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
      rawTitle = name.isEmpty ? "本吧吧规" : "\(name)吧规"
    } else {
      rawTitle = rules.title.replacingOccurrences(of: "吧吧规", with: "吧规")
    }
    let title = rawTitle
    var head: [Row] = [.title(title)]
    if !rules.authorName.isEmpty || !rules.publishTime.isEmpty {
      head.append(
        .author(
          name: rules.authorName.isEmpty
            ? (name.isEmpty ? "本吧吧务团队" : "\(name)吧吧务团队")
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
          title: section.title.isEmpty ? nil : section.title,
          number: index + 1,
          rows: section.segments.map(Row.segment)
        )
      )
    }
    built.append(
      Section(
        title: nil,
        number: 0,
        rows: [.footer("以上内容来自\(name.isEmpty ? "本" : name)吧吧务团队发布的管理规范")]
      )
    )
    sections = built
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

  /// 图片显示宽度 = 屏宽 − 页面左右 16×2 − 卡片内左右 16×2（原 RULE_IMAGE_INSET
  /// 同一算式）；下采样交给共享 Nuke options。屏宽/scale 从窗口场景取
  ///（UIScreen.main 自 iOS 26 废弃，多场景/外接屏下语义错误）。
  private func imageMaxPixel() -> CGFloat {
    let screen = view.window?.windowScene?.screen
    let screenWidth = screen?.bounds.width ?? view.bounds.width
    // 表格在 iPad 上封顶 700pt 居中列，图片按表格实际宽（而非全屏宽）下采样。
    let tableWidth = table.bounds.width > 0 ? table.bounds.width : view.bounds.width
    let width = tableWidth > 0 ? tableWidth : screenWidth
    return max(width - 64, 1) * traitCollection.displayScale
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
    switch state {
    case .content:
      stateView.isHidden = true
      table.isHidden = false
    case .loading:
      stateView.configuration = UIContentUnavailableConfiguration.loading()
      stateView.isHidden = false
      table.isHidden = true
    case .empty:
      stateView.showEmpty(
        image: "doc.text",
        text: "暂无吧规",
        secondaryText: "\(name.isEmpty ? "这个" : name)吧还没有设置吧规"
      )
      table.isHidden = true
    case .error(let message):
      stateView.showError(message) { [weak self] in self?.reload() }
      table.isHidden = true
    case .unavailable(let message):
      stateView.showEmpty(
        image: "exclamationmark.triangle",
        text: "无法打开",
        secondaryText: message
      )
      table.isHidden = true
    }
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
    sections[section].title == nil ? 8 : UITableView.automaticDimension
  }

  func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
    guard sections.indices.contains(indexPath.section),
          sections[indexPath.section].rows.indices.contains(indexPath.row)
    else { return UITableView.automaticDimension }
    let row = sections[indexPath.section].rows[indexPath.row]
    // 空行是固定 8pt（cell 内约束也是 8），直接给精确高度省掉一次自撑。
    if case .segment(.lineBreak) = row { return 8 }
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

// MARK: - 分组头（序号 chip + 标题）

private final class TiebaRuleSectionHeaderView: UITableViewHeaderFooterView {
  private let chip = UILabel()
  private let chipBox = UIView()
  private let titleLabel = UILabel()

  override init(reuseIdentifier: String?) {
    super.init(reuseIdentifier: reuseIdentifier)
    chip.font = TiebaSimpleText.font(size: 13, weight: .heavy)
    chip.adjustsFontForContentSizeCategory = true
    chip.textAlignment = .center
    chip.isAccessibilityElement = false
    chip.translatesAutoresizingMaskIntoConstraints = false
    chipBox.layer.cornerRadius = TiebaDesignSystem.Radius.media
    chipBox.translatesAutoresizingMaskIntoConstraints = false
    chipBox.addSubview(chip)
    titleLabel.font = TiebaSimpleText.uiFont(style: .headline)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 0
    applyTheme()

    let row = UIStackView(arrangedSubviews: [chipBox, titleLabel])
    row.axis = .horizontal
    row.alignment = .top
    row.spacing = 10
    row.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(row)
    NSLayoutConstraint.activate([
      // 最小 24pt 但允许随 Dynamic Type 撑开：此前定死 24×24，AX 档序号会被裁掉。
      chipBox.widthAnchor.constraint(greaterThanOrEqualToConstant: 24),
      chipBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
      chip.leadingAnchor.constraint(equalTo: chipBox.leadingAnchor, constant: 4),
      chip.trailingAnchor.constraint(equalTo: chipBox.trailingAnchor, constant: -4),
      chip.topAnchor.constraint(equalTo: chipBox.topAnchor, constant: 2),
      chip.bottomAnchor.constraint(equalTo: chipBox.bottomAnchor, constant: -2),
      row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 32),
      row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
      row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
      row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func applyTheme() {
    let tint = TiebaChromeTheme.current.tint
    chip.textColor = tint
    chipBox.backgroundColor = tint.withAlphaComponent(0.1)
  }

  func configure(number: Int, title: String) {
    applyTheme()
    chip.text = "\(number)"
    titleLabel.text = title
    titleLabel.accessibilityLabel = "第\(number)条，\(title)"
    titleLabel.accessibilityTraits = .header
  }
}

// MARK: - 单元格

/// 标题（原 27/800 可选中文本）。
private final class TiebaRuleTitleCell: UITableViewCell {
  static let reuseID = "TiebaRuleTitleCell"
  private let label = TiebaSelectableLabel(
    font: TiebaSimpleText.font(size: 27, weight: .heavy), color: .label
  )

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    label.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      label.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      label.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
      label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(text: String) {
    label.text = text
  }
}

/// 作者行（头像 40 + 昵称/发布时间）。
private final class TiebaRuleAuthorCell: UITableViewCell {
  static let reuseID = "TiebaRuleAuthorCell"
  private let avatar = TiebaForumAvatarView(size: 40)
  private let nameLabel = UILabel()
  private let timeLabel = UILabel()

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    nameLabel.font = UIFont.tiebaFormFont(TiebaSimpleText.uiFont(style: .subheadline), weight: .semibold)
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.numberOfLines = 0
    nameLabel.lineBreakMode = .byWordWrapping
    timeLabel.font = TiebaSimpleText.uiFont(style: .caption1)
    timeLabel.adjustsFontForContentSizeCategory = true
    timeLabel.textColor = TiebaAccessibleColors.metadata
    timeLabel.numberOfLines = 0
    timeLabel.lineBreakMode = .byWordWrapping
    let column = UIStackView(arrangedSubviews: [nameLabel, timeLabel])
    column.axis = .vertical
    column.spacing = 2
    let row = UIStackView(arrangedSubviews: [avatar, column])
    row.axis = .horizontal
    row.alignment = .center
    row.spacing = 11
    row.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      row.trailingAnchor.constraint(lessThanOrEqualTo: contentView.layoutMarginsGuide.trailingAnchor),
      row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
      row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(name: String, portrait: String, time: String) {
    // [N6] 同 Members：portrait 是裸 id，必须先过 avatarURL 归一化再下发。
    avatar.configure(url: TiebaSimpleRowParser.avatarURL(portrait)?.absoluteString ?? "", initial: name.isEmpty ? "吧" : name)
    nameLabel.text = name
    timeLabel.text = time
    timeLabel.isHidden = time.isEmpty
  }
}

/// 前言卡（引用图标 + 13 号说明，底 = 主色 6%）。
private final class TiebaRulePrefaceCell: UITableViewCell {
  static let reuseID = "TiebaRulePrefaceCell"
  private let label = TiebaSelectableLabel(
    font: TiebaSimpleText.uiFont(style: .subheadline), color: TiebaAccessibleColors.metadata
  )
  private let icon = UIImageView(image: UIImage(systemName: "text.quote"))

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    icon.setContentHuggingPriority(.required, for: .horizontal)
    icon.setContentCompressionResistancePriority(.required, for: .horizontal)
    let stack = UIStackView(arrangedSubviews: [icon, label])
    stack.axis = .horizontal
    stack.alignment = .top
    stack.spacing = 9
    stack.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(stack)
    contentView.layer.cornerRadius = TiebaDesignSystem.Radius.card
    contentView.layer.cornerCurve = .continuous
    applyTheme()
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
      stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func applyTheme() {
    let tint = TiebaChromeTheme.current.tint
    icon.tintColor = tint
    contentView.backgroundColor = tint.withAlphaComponent(0.06)
  }

  func configure(text: String) {
    applyTheme()
    label.text = text
  }
}

/// 正文段（可选中；bold = 强调段）。
private final class TiebaRuleTextCell: UITableViewCell {
  static let reuseID = "TiebaRuleTextCell"
  private let label = TiebaSelectableLabel(
    font: TiebaSimpleText.uiFont(style: .subheadline), color: TiebaAccessibleColors.metadata
  )

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    label.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      label.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      label.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 3),
      label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -3),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(text: String, bold: Bool) {
    let base = TiebaSimpleText.uiFont(style: .subheadline)
    label.font = bold ? UIFont.tiebaFormFont(base, weight: .semibold) : base
    label.text = text
  }
}

/// 引用段（主色竖条 + 脚注文本，底 tertiarySystemFill）。
private final class TiebaRuleQuoteCell: UITableViewCell {
  static let reuseID = "TiebaRuleQuoteCell"
  private let label = TiebaSelectableLabel(
    font: TiebaSimpleText.uiFont(style: .footnote), color: TiebaAccessibleColors.metadata
  )
  private let bar = UIView()

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    bar.translatesAutoresizingMaskIntoConstraints = false
    bar.widthAnchor.constraint(equalToConstant: 3).isActive = true
    let row = UIStackView(arrangedSubviews: [bar, label])
    row.axis = .horizontal
    row.alignment = .fill
    row.spacing = 10
    row.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(row)
    contentView.backgroundColor = .tertiarySystemFill
    contentView.layer.cornerRadius = TiebaDesignSystem.Radius.micro
    bar.backgroundColor = TiebaChromeTheme.current.tint
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      row.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
      row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(text: String) {
    bar.backgroundColor = TiebaChromeTheme.current.tint
    label.text = text
  }
}

/// 图片段（src 为空 = 原页面的「[图片]」占位；有宽高按比例、高上限同单图，否则 180 兜底）。
private final class TiebaRuleImageCell: UITableViewCell {
  static let reuseID = "TiebaRuleImageCell"
  private let ruleImageView = UIImageView()
  private let placeholder = UILabel()
  private var aspectConstraint: NSLayoutConstraint?
  private var fallbackHeight: NSLayoutConstraint?

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    ruleImageView.contentMode = .scaleAspectFill
    ruleImageView.clipsToBounds = true
    ruleImageView.layer.cornerRadius = TiebaDesignSystem.Radius.media
    ruleImageView.backgroundColor = .secondarySystemFill
    ruleImageView.isAccessibilityElement = true
    ruleImageView.accessibilityLabel = "吧规图片"
    ruleImageView.accessibilityTraits = .image
    ruleImageView.translatesAutoresizingMaskIntoConstraints = false
    placeholder.text = "[图片]"
    placeholder.font = TiebaSimpleText.uiFont(style: .subheadline)
    placeholder.adjustsFontForContentSizeCategory = true
    placeholder.textColor = TiebaAccessibleColors.metadata
    placeholder.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(ruleImageView)
    contentView.addSubview(placeholder)
    NSLayoutConstraint.activate([
      ruleImageView.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      ruleImageView.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      // 高度上限与单图同值（TiebaPostRowLayout.singleImageMaxHeight）：吧规表在 iPad
      // 上不受内容列宽限制，一张 4:3 图能拉到上千 pt 高，一屏只放得下这一张。
      ruleImageView.heightAnchor.constraint(
        lessThanOrEqualToConstant: TiebaPostRowLayout.singleImageMaxHeight
      ),
      ruleImageView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
      ruleImageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),
      placeholder.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      placeholder.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func prepareForReuse() {
    super.prepareForReuse()
    cancelRequest(for: ruleImageView)
    ruleImageView.image = nil
  }

  func configure(src: String, width: CGFloat, height: CGFloat, maxPixel: CGFloat) {
    aspectConstraint?.isActive = false
    aspectConstraint = nil
    fallbackHeight?.isActive = false
    fallbackHeight = nil
    guard !src.isEmpty, let url = URL(string: src),
      let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
      url.host?.isEmpty == false
    else {
      ruleImageView.isHidden = true
      ruleImageView.image = nil
      placeholder.isHidden = false
      // 占位也要给图片视图一个确定高度，否则自适应高无解。
      let fixed = ruleImageView.heightAnchor.constraint(equalToConstant: 28)
      fixed.isActive = true
      fallbackHeight = fixed
      return
    }
    placeholder.isHidden = true
    ruleImageView.isHidden = false
    if width > 0, height > 0 {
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
      let fixed = ruleImageView.heightAnchor.constraint(equalToConstant: 180)
      fixed.isActive = true
      fallbackHeight = fixed
    }
    loadImage(
      with: TiebaNuke.secureURL(url),
      options: TiebaNuke.options(maxPixel: maxPixel),
      into: ruleImageView
    )
  }
}

/// 链接段（主色胶囊按钮）。
private final class TiebaRuleLinkCell: UITableViewCell {
  static let reuseID = "TiebaRuleLinkCell"
  private let button = TiebaForumHitTargetButton(type: .system)
  private var url = ""

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    button.contentHorizontalAlignment = .leading
    button.translatesAutoresizingMaskIntoConstraints = false
    button.addAction(UIAction { [weak self] _ in
      guard let self, !self.url.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaLinkOpener.open(self.url)
    }, for: .touchUpInside)
    contentView.addSubview(button)
    NSLayoutConstraint.activate([
      button.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      button.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      button.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
      button.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(url: String, title: String) {
    self.url = url
    var config = UIButton.Configuration.plain()
    config.title = title
    config.image = UIImage(systemName: "link")
    config.imagePadding = 4
    config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
    config.baseForegroundColor = TiebaChromeTheme.current.tint
    config.background.backgroundColor = TiebaChromeTheme.current.tint.withAlphaComponent(0.08)
    config.background.cornerRadius = TiebaDesignSystem.Radius.micro
    config.titleLineBreakMode = .byWordWrapping
    config.titleAlignment = .leading
    button.configuration = config
    button.titleLabel?.numberOfLines = 0
    button.accessibilityHint = "打开链接"
  }
}

/// 空行（原 lineBreak = 8pt）。
private final class TiebaRuleSpacerCell: UITableViewCell {
  static let reuseID = "TiebaRuleSpacerCell"

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    let spacer = UIView()
    spacer.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(spacer)
    NSLayoutConstraint.activate([
      spacer.heightAnchor.constraint(equalToConstant: 8),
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
    label.font = TiebaSimpleText.uiFont(style: .caption1)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = TiebaAccessibleColors.metadata
    label.textAlignment = .center
    label.numberOfLines = 0
    label.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      label.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      label.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
      label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(text: String) {
    label.text = text
  }
}
