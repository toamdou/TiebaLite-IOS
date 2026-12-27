// 消息中心自建列表容器（回复 / 提到 / 收到的赞共用）：
// UITableView(.plain) + 自动行高 + 连续列表表面 + 下拉刷新 + 自建 footer 状态。
// 行内卡片列宽走 TiebaLayout.horizontalContentInset（两侧 >=16、iPad 居中 700），
// 内容列白面由 cell 的 cardView 连续拼接（首行上圆角 / 末行下圆角 / 行间发丝线）。
import UIKit

@MainActor
final class TiebaMessageListView: UIView, UITableViewDataSource, UITableViewDelegate {
  enum FooterState {
    case hidden
    case more
    case loading
    case none
    case retry
  }

  let tableView = UITableView(frame: .zero, style: .plain)

  var onRefresh: (() -> Void)?
  var onLoadMore: (() -> Void)?
  var onFooterRetry: (() -> Void)?
  var onScroll: ((UIScrollView) -> Void)?
  var onRowSelected: ((Int) -> Void)?
  var contextMenuForRow: ((Int) -> UIContextMenuConfiguration?)?

  var rowCount: () -> Int = { 0 }
  var cellForRow: (UITableView, IndexPath) -> UITableViewCell = { tableView, _ in
    UITableViewCell(style: .default, reuseIdentifier: nil)
  }

  private let refreshControl = UIRefreshControl()
  private let footerView = TiebaMessageFooterView()
  private var ignoreDidScroll = false
  private var lastLaidOutWidth: CGFloat = 0
  private var isUpdatingColumnLayout = false
  private var loadMoreScheduled = false

  private(set) var columnInset: CGFloat = TiebaDesignSystem.Space.m

  var contentInsetTop: CGFloat = 0 {
    didSet {
      guard abs(contentInsetTop - oldValue) > 0.5 else { return }
      let wasAtTop = tableView.contentOffset.y <= -tableView.adjustedContentInset.top + 0.5
      applyContentInsets()
      if wasAtTop {
        withoutScrollCallbacks {
          tableView.setContentOffset(
            CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
        }
      }
    }
  }

  var contentInsetBottom: CGFloat = 0 {
    didSet {
      guard abs(contentInsetBottom - oldValue) > 0.5 else { return }
      applyContentInsets()
    }
  }

  var footerState: FooterState = .hidden {
    didSet {
      guard footerState != oldValue else { return }
      let oldHeight = footerView.bounds.height
      let wasNearBottom = isNearBottom
      let baselineOffset = tableView.contentOffset.y
      footerView.configure(state: footerState)
      updateFooterLayout()
      let newHeight = footerView.bounds.height
      // 页脚长高且用户原本贴底（触底加载 spinner / 失败重试）时把视口抬到新底部，
      // 否则 footer 落到屏幕外看不见；缩短时保持原位，让新行自然填进来。
      // 延迟一拍等 table 完成 footer 布局/更新 contentSize 后再校正，避免被旧 maxY 截断。
      guard newHeight > oldHeight + 0.5, wasNearBottom, !isTouchInteractionActive else { return }
      let delta = newHeight - oldHeight
      DispatchQueue.main.async { [weak self] in
        guard let self, self.footerState != .more, self.footerState != .hidden else { return }
        // 确保表格已吸收新 footer 高度并更新 contentSize，再按新 maxY 抬贴底视口。
        self.tableView.layoutIfNeeded()
        guard abs(self.tableView.contentOffset.y - baselineOffset) < 1 else { return }
        let minY = -self.tableView.adjustedContentInset.top
        let maxY = max(
          minY,
          self.tableView.contentSize.height - self.tableView.bounds.height
            + self.tableView.adjustedContentInset.bottom
        )
        let target = min(max(baselineOffset + delta, minY), maxY)
        guard abs(self.tableView.contentOffset.y - target) > 0.5 else { return }
        self.withoutScrollCallbacks {
          self.tableView.setContentOffset(
            CGPoint(x: self.tableView.contentOffset.x, y: target), animated: false)
        }
      }
    }
  }

  var isTouchInteractionActive: Bool {
    tableView.isDragging || tableView.isDecelerating || tableView.isTracking
  }

  private var isNearBottom: Bool {
    let contentHeight = tableView.contentSize.height
    guard contentHeight > 0 else { return false }
    let visibleBottom =
      tableView.contentOffset.y + tableView.bounds.height - tableView.adjustedContentInset.bottom
    return visibleBottom >= contentHeight - 24
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    setUp()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func setUp() {
    backgroundColor = .clear
    tableView.translatesAutoresizingMaskIntoConstraints = false
    tableView.backgroundColor = .clear
    tableView.separatorStyle = .none
    tableView.rowHeight = UITableView.automaticDimension
    tableView.estimatedRowHeight = 112
    tableView.estimatedSectionHeaderHeight = 0
    tableView.estimatedSectionFooterHeight = 0
    tableView.sectionHeaderHeight = 0
    tableView.sectionFooterHeight = 0
    tableView.contentInsetAdjustmentBehavior = .never
    tableView.allowsSelection = true
    tableView.showsVerticalScrollIndicator = true
    tableView.sectionHeaderTopPadding = 0
    tableView.dataSource = self
    tableView.delegate = self
    tableView.register(
      TiebaMessageNotificationCell.self,
      forCellReuseIdentifier: TiebaMessageNotificationCell.reuseIdentifier
    )
    tableView.register(
      TiebaMessageAgreeCell.self,
      forCellReuseIdentifier: TiebaMessageAgreeCell.reuseIdentifier
    )

    refreshControl.tintColor = TiebaMessageStyle.accent
    refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
    tableView.refreshControl = refreshControl

    footerView.onRetry = { [weak self] in self?.onFooterRetry?() }
    addSubview(tableView)
    NSLayoutConstraint.activate([
      tableView.leadingAnchor.constraint(equalTo: leadingAnchor),
      tableView.trailingAnchor.constraint(equalTo: trailingAnchor),
      tableView.topAnchor.constraint(equalTo: topAnchor),
      tableView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    applyContentInsets()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard bounds.width > 0 else { return }

    let newInset = TiebaLayout.horizontalContentInset(for: bounds.width)
    if abs(newInset - columnInset) > 0.5 {
      columnInset = newInset
      updateColumnLayout()
    }
    if abs(bounds.width - lastLaidOutWidth) > 0.5 {
      lastLaidOutWidth = bounds.width
      if let header = tableView.tableHeaderView { setRefreshHeader(header) }
      updateFooterLayout()
    }
  }

  // MARK: - 接口

  func showRefreshFailure(_ reason: String) {
    let button = UIButton(type: .system)
    var config = UIButton.Configuration.plain()
    config.title = "刷新失败，重试"
    config.subtitle = reason
    config.subtitleLineBreakMode = .byWordWrapping
    config.titleAlignment = .center
    button.configuration = config
    button.accessibilityLabel = "刷新失败，\(reason)"
    button.accessibilityHint = "重新加载消息，保留现有内容"
    button.addAction(UIAction { [weak self] _ in self?.onRefresh?() }, for: .touchUpInside)
    setRefreshHeader(button)
  }

  func clearRefreshFailure() {
    if tableView.tableHeaderView != nil { setRefreshHeader(nil) }
  }

  private func setRefreshHeader(_ header: UIView?) {
    let previous = tableView.tableHeaderView?.bounds.height ?? 0
    let offset = tableView.contentOffset
    let width = max(1, bounds.width)
    if let header {
      let size = header.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      header.frame = CGRect(x: 0, y: 0, width: width, height: max(44, ceil(size.height)))
    }
    withoutScrollCallbacks {
      tableView.tableHeaderView = header
      if offset.y > -tableView.adjustedContentInset.top + previous, !isTouchInteractionActive {
        tableView.contentOffset.y = offset.y + (header?.bounds.height ?? 0) - previous
      }
    }
  }

  func reloadData() {
    tableView.reloadData()
  }

  /// 仅重配指定行（本地状态变化，如消息点开后置为已读），不整表重载。
  func reloadRows(_ rows: [Int]) {
    let count = rowCount()
    let valid = rows.filter { $0 >= 0 && $0 < count }
    guard !valid.isEmpty else { return }
    let paths = valid.map { IndexPath(row: $0, section: 0) }
    UIView.performWithoutAnimation {
      tableView.reloadRows(at: paths, with: .none)
    }
  }

  /// 原地重配已有 cell（保留头像/图片与当前布局，不重建行）。
  func reconfigureRows(_ rows: [Int]) {
    let count = rowCount()
    let valid = Array(Set(rows.filter { $0 >= 0 && $0 < count })).sorted()
    guard !valid.isEmpty else { return }
    let paths = valid.map { IndexPath(row: $0, section: 0) }
    UIView.performWithoutAnimation {
      tableView.reconfigureRows(at: paths)
    }
  }

  /// 尾部追加行的快路径：保留旧行（可顺带重配旧末行去掉底部圆角），仅插入新行。
  @discardableResult
  func appendRows(
    from previousCount: Int,
    to newCount: Int,
    reloadingRows: [Int] = []
  ) -> Bool {
    guard newCount > previousCount, previousCount >= 0 else { return false }
    let change = TiebaMessageRowChange(
      deletes: [],
      inserts: Array(previousCount..<newCount),
      reloads: reloadingRows
    )
    return TiebaMessageListUpdate.apply(
      change, from: previousCount, to: newCount, on: tableView)
  }

  /// 应用通用增量行变化；行数/下标与表格当前状态不一致时返回 false，调用方应退回整表重载。
  @discardableResult
  func applyRowChanges(
    from previousCount: Int,
    to newCount: Int? = nil,
    deletes: [Int] = [],
    inserts: [Int] = [],
    reloads: [Int] = []
  ) -> Bool {
    let change = TiebaMessageRowChange(
      deletes: deletes,
      inserts: inserts,
      reloads: reloads
    )
    return TiebaMessageListUpdate.apply(
      change, from: previousCount, to: newCount ?? rowCount(), on: tableView)
  }

  @discardableResult
  func applyRowChanges(
    from previousCount: Int,
    to newCount: Int? = nil,
    change: TiebaMessageRowChange
  ) -> Bool {
    TiebaMessageListUpdate.apply(
      change, from: previousCount, to: newCount ?? rowCount(), on: tableView)
  }

  /// 同步更新上下 contentInset（保持原 contentInsetTop/Bottom 的贴顶校正语义）。
  func updateInsets(top: CGFloat, bottom: CGFloat) {
    contentInsetTop = top
    contentInsetBottom = bottom
  }

  /// 按当前 footerState 重配页脚并按当前宽度重算高度。
  func reloadFooter() {
    footerView.configure(state: footerState)
    updateFooterLayout()
  }

  func refreshChrome() {
    refreshControl.tintColor = TiebaMessageStyle.accent
    reloadFooter()
  }

  func scrollToTop(animated: Bool) {
    let effectiveAnimated = animated && !TiebaReduceMotion.isEnabled
    tableView.setContentOffset(
      CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: effectiveAnimated)
  }

  func endRefreshing() {
    guard refreshControl.isRefreshing else { return }
    refreshControl.endRefreshing()
    if !tableView.isDragging, !tableView.isDecelerating,
      tableView.contentOffset.y < -tableView.adjustedContentInset.top - 0.5
    {
      withoutScrollCallbacks {
        tableView.setContentOffset(
          CGPoint(x: 0, y: -tableView.adjustedContentInset.top),
          animated: !TiebaReduceMotion.isEnabled
        )
      }
    }
  }

  func withoutScrollCallbacks(_ body: () -> Void) {
    let wasIgnoring = ignoreDidScroll
    ignoreDidScroll = true
    body()
    ignoreDidScroll = wasIgnoring
  }

  // MARK: - 布局内部

  private func applyContentInsets() {
    let insets = UIEdgeInsets(
      top: max(contentInsetTop, 0),
      left: 0,
      bottom: max(contentInsetBottom, 0),
      right: 0
    )
    if tableView.contentInset != insets {
      tableView.contentInset = insets
    }
    if tableView.verticalScrollIndicatorInsets != insets {
      tableView.verticalScrollIndicatorInsets = insets
    }
  }

  private func updateColumnLayout() {
    guard !isUpdatingColumnLayout else { return }
    isUpdatingColumnLayout = true
    defer { isUpdatingColumnLayout = false }
    let offset = tableView.contentOffset
    for case let cell as TiebaMessageCardCell in tableView.visibleCells {
      cell.applyColumnInset(columnInset)
    }
    tableView.beginUpdates()
    tableView.endUpdates()
    tableView.layoutIfNeeded()
    guard tableView.bounds.height > 0 else { return }
    let minY = -tableView.adjustedContentInset.top
    let maxY = max(
      minY,
      tableView.contentSize.height - tableView.bounds.height + tableView.adjustedContentInset.bottom
    )
    let targetY = min(max(offset.y, minY), maxY)
    if abs(tableView.contentOffset.y - targetY) > 0.5 {
      withoutScrollCallbacks {
        tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: targetY), animated: false)
      }
    }
  }

  private func updateFooterLayout() {
    let width = max(tableView.bounds.width, bounds.width)
    guard width > 0 else { return }
    let height = footerView.preferredHeight(forWidth: width)
    guard height > 0.5 else {
      footerView.frame = .zero
      if tableView.tableFooterView != nil {
        tableView.tableFooterView = nil
      }
      return
    }
    footerView.frame = CGRect(x: 0, y: 0, width: width, height: height)
    footerView.setNeedsLayout()
    footerView.layoutIfNeeded()
    // 同实例重复赋值在 UITableView 上不一定重算 footer 高度：先摘再挂，保证每次状态/宽度
    // 变化都触发 footer 重新量高（同帧完成，无闪动）。
    if tableView.tableFooterView === footerView {
      tableView.tableFooterView = nil
    }
    tableView.tableFooterView = footerView
  }

  // MARK: - UITableView

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    rowCount()
  }

  func tableView(
    _ tableView: UITableView,
    cellForRowAt indexPath: IndexPath
  ) -> UITableViewCell {
    cellForRow(tableView, indexPath)
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    onRowSelected?(indexPath.row)
  }

  func tableView(
    _ tableView: UITableView,
    willDisplay cell: UITableViewCell,
    forRowAt indexPath: IndexPath
  ) {
    guard footerState == .more else { return }
    let count = rowCount()
    guard count > 0, indexPath.row >= count - 2 else { return }
    scheduleLoadMore()
  }

  func tableView(
    _ tableView: UITableView,
    contextMenuConfigurationForRowAt indexPath: IndexPath,
    point: CGPoint
  ) -> UIContextMenuConfiguration? {
    contextMenuForRow?(indexPath.row)
  }

  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    guard !ignoreDidScroll else { return }
    onScroll?(scrollView)
    // 内容不足一屏时最后几行可能早已显示过、不会再触发 willDisplay：
    // 滚动近底且 footer 仍为 .more 时补一次触底加载（loadMore 自带在途/游标守卫）。
    guard footerState == .more, !isUpdatingColumnLayout else { return }
    let contentHeight = tableView.contentSize.height
    guard contentHeight > 0 else { return }
    let top = -tableView.adjustedContentInset.top
    guard tableView.contentOffset.y > top + 0.5 else { return }
    let visibleBottom =
      tableView.contentOffset.y + tableView.bounds.height - tableView.adjustedContentInset.bottom
    let threshold = max(tableView.bounds.height * 0.25, 120)
    if visibleBottom >= contentHeight - threshold {
      scheduleLoadMore()
    }
  }

  /// 触底加载延后一帧：willDisplay/滚动回调可能正处表格布局/滚动事务中，直接改 footer
  /// （tableFooterView 换高）会重入布局；排到主队列下一轮再交给页面 loadMore。
  private func scheduleLoadMore() {
    guard footerState == .more, !loadMoreScheduled else { return }
    loadMoreScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.loadMoreScheduled = false
      guard self.footerState == .more else { return }
      self.onLoadMore?()
    }
  }

  @objc private func handleRefresh() {
    onRefresh?()
  }
}

// MARK: - 页脚

fileprivate func tiebaMessageTextHeight(
  _ text: String,
  font: UIFont,
  maxWidth: CGFloat
) -> CGFloat {
  let width = max(maxWidth, 1)
  let rect = (text as NSString).boundingRect(
    with: CGSize(width: width, height: .greatestFiniteMagnitude),
    options: [.usesLineFragmentOrigin, .usesFontLeading],
    attributes: [.font: font],
    context: nil
  )
  return ceil(rect.height)
}

@MainActor
private final class TiebaMessageFooterView: UIView {
  var onRetry: (() -> Void)?

  private let spinner = UIActivityIndicatorView(style: .medium)
  private let label = UILabel()
  private let retryButton = TiebaMessageFooterRetryButton()
  private var state: TiebaMessageListView.FooterState = .hidden

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    spinner.isAccessibilityElement = false
    spinner.hidesWhenStopped = true
    spinner.isHidden = true
    label.isHidden = true
    label.numberOfLines = 0
    label.lineBreakMode = .byWordWrapping
    label.textAlignment = .center
    retryButton.isHidden = true
    for subview in [spinner, label, retryButton] as [UIView] {
      addSubview(subview)
    }
    retryButton.onTap = { [weak self] in self?.onRetry?() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func configure(state: TiebaMessageListView.FooterState) {
    self.state = state
    spinner.stopAnimating()
    spinner.isHidden = true
    label.isHidden = true
    label.text = nil
    retryButton.isHidden = true

    let textColor = TiebaMessageStyle.textTertiary
    switch state {
    case .loading:
      spinner.isHidden = false
      spinner.color = TiebaMessageStyle.accent
      spinner.startAnimating()
      label.isHidden = false
      label.font = TiebaMessageStyle.footerFont
      label.textColor = textColor
      label.text = "加载中..."
    case .none:
      label.isHidden = false
      label.font = TiebaMessageStyle.footerFont
      label.textColor = textColor
      label.text = "没有更多了"
    case .retry:
      retryButton.isHidden = false
      retryButton.configure(title: "加载失败，点击重试")
      retryButton.accessibilityHint = "重新加载下一页消息"
    case .more, .hidden:
      break
    }
    setNeedsLayout()
  }

  func preferredHeight(forWidth width: CGFloat) -> CGFloat {
    guard state != .hidden, state != .more else { return 0 }
    let column = TiebaLayout.centeredContentFrame(
      in: CGRect(x: 0, y: 0, width: max(width, 0), height: 1)
    ).width
    guard column > 0 else { return 0 }
    let verticalPadding = TiebaDesignSystem.Space.l
    switch state {
    case .loading:
      let maxLabelWidth = max(column - 28, 1)
      let labelHeight = tiebaMessageTextHeight(
        "加载中...", font: TiebaMessageStyle.footerFont, maxWidth: maxLabelWidth)
      return ceil(max(max(labelHeight, 20) + verticalPadding * 2, 48))
    case .none:
      let labelHeight = tiebaMessageTextHeight(
        "没有更多了", font: TiebaMessageStyle.footerFont, maxWidth: column)
      return ceil(max(labelHeight + verticalPadding * 2, 48))
    case .retry:
      let titleHeight = tiebaMessageTextHeight(
        "加载失败，点击重试",
        font: TiebaMessageStyle.footerButtonFont,
        maxWidth: max(column - 32, 1)
      )
      return ceil(max(max(44, titleHeight + 16) + verticalPadding * 2, 48))
    case .more, .hidden:
      return 0
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard bounds.width > 0, bounds.height > 0 else { return }
    let column = TiebaLayout.centeredContentFrame(in: bounds)
    switch state {
    case .loading:
      let text = "加载中..."
      let singleWidth = ceil(
        (text as NSString).size(withAttributes: [.font: TiebaMessageStyle.footerFont]).width)
      let labelWidth = min(singleWidth, max(column.width - 28, 1))
      let labelHeight = tiebaMessageTextHeight(
        text, font: TiebaMessageStyle.footerFont, maxWidth: labelWidth)
      let totalWidth = 20 + TiebaDesignSystem.Space.s + labelWidth
      let startX = bounds.midX - totalWidth / 2
      spinner.frame = CGRect(x: startX, y: bounds.midY - 10, width: 20, height: 20)
      label.frame = CGRect(
        x: spinner.frame.maxX + TiebaDesignSystem.Space.s,
        y: bounds.midY - labelHeight / 2,
        width: labelWidth,
        height: labelHeight
      )
    case .none:
      let labelHeight = tiebaMessageTextHeight(
        "没有更多了", font: TiebaMessageStyle.footerFont, maxWidth: column.width)
      label.frame = CGRect(
        x: column.minX,
        y: bounds.midY - labelHeight / 2,
        width: column.width,
        height: labelHeight
      )
    case .retry:
      let size = retryButton.preferredSize(maxWidth: column.width)
      retryButton.frame = CGRect(
        x: bounds.midX - size.width / 2,
        y: bounds.midY - size.height / 2,
        width: size.width,
        height: size.height
      )
      retryButton.setNeedsLayout()
    case .more, .hidden:
      break
    }
  }
}

@MainActor
private final class TiebaMessageFooterRetryButton: UIControl {
  var onTap: (() -> Void)?
  private let titleLabel = UILabel()

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = TiebaMessageStyle.badgeBackground
    layer.cornerRadius = TiebaMessageStyle.microRadius
    layer.cornerCurve = .continuous
    clipsToBounds = true
    isAccessibilityElement = true
    accessibilityTraits = .button
    titleLabel.isAccessibilityElement = false
    titleLabel.textAlignment = .center
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    addSubview(titleLabel)
    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func configure(title: String) {
    titleLabel.text = title
    titleLabel.font = TiebaMessageStyle.footerButtonFont
    titleLabel.textColor = TiebaMessageStyle.accent
    backgroundColor = TiebaMessageStyle.badgeBackground
    accessibilityLabel = title
    setNeedsLayout()
  }

  func preferredSize(maxWidth: CGFloat) -> CGSize {
    let text = titleLabel.text ?? ""
    let maxTextWidth = max(maxWidth - 32, 1)
    let singleWidth = ceil(
      (text as NSString).size(withAttributes: [.font: TiebaMessageStyle.footerButtonFont]).width)
    let labelWidth = min(singleWidth, maxTextWidth)
    let labelHeight = tiebaMessageTextHeight(
      text, font: TiebaMessageStyle.footerButtonFont, maxWidth: labelWidth)
    return CGSize(
      width: min(maxWidth, labelWidth + 32),
      height: max(44, labelHeight + 16)
    )
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let width = max(bounds.width - 32, 1)
    let height = min(
      max(bounds.height - 16, 1),
      tiebaMessageTextHeight(
        titleLabel.text ?? "", font: TiebaMessageStyle.footerButtonFont, maxWidth: width)
    )
    titleLabel.frame = CGRect(
      x: 16,
      y: (bounds.height - height) / 2,
      width: width,
      height: height
    )
  }

  override func accessibilityActivate() -> Bool {
    guard isEnabled else { return false }
    sendActions(for: .touchUpInside)
    return true
  }

  @objc private func handleTap() {
    onTap?()
  }
}
