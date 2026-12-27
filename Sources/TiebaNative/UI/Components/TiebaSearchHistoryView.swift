// 搜索历史/联想区（重构版）：连续列表，不再使用药丸云。
// 全站搜索与吧内搜索共用：保持 onSelect/onDelete/onClear/onToggleExpand、
// configure(suggestions:history:expanded:force:emptyText:)、键盘 frame 通知 /
// 底部安全区 / contentInsetTop / 长按删除 / VoiceOver 自定义动作 / 展开全部与收起兼容。
// 视觉：页面底 + 16pt 边距连续行（图标 18 + 标题 16 + 元信息 13 + 行底细线），
// 17pt 区块标题；无卡片、无阴影、无玻璃。输入中顶部展示「搜索“关键词”」直接搜索行。
import UIKit

final class TiebaSearchHistoryView: UIView {
  /// 可见历史条数（原 VISIBLE_HISTORY_COUNT）。
  private static let visibleHistoryCount = 6
  private static let sectionGap: CGFloat = TiebaDesignSystem.Space.l
  private static let historyRowMinHeight: CGFloat = 50
  private static let suggestionRowMinHeight: CGFloat = 44
  private static let separatorInset: CGFloat = 42

  var onSelect: ((String) -> Void)?
  var onDelete: ((String) -> Void)?
  var onClear: (() -> Void)?
  var onToggleExpand: (() -> Void)?
  /// 输入中的关键词：非空时顶部展示「搜索“关键词”」直接搜索行；空 = 不展示。
  /// 独立属性（不改 configure 签名），吧内搜索不设置时行为不变。
  var directSearchKeyword: String = ""
  var onDirectSearch: ((String) -> Void)?

  private let scroll = UIScrollView()
  /// 底部内白 = max(安全区, 键盘遮挡高度)：键盘弹出时历史/建议最后一行仍可滚到键盘上方。
  private var safeBottomInset: CGFloat = 0
  private var keyboardOverlap: CGFloat = 0

  /// 顶部内白（保留兼容：宿主按顶部分段需要下发时仍生效）。
  var contentInsetTop: CGFloat = 0 {
    didSet {
      guard contentInsetTop != oldValue else { return }
      let oldInset = max(oldValue, 0)
      let inset = max(contentInsetTop, 0)
      let wasAtTop = scroll.contentOffset.y <= -oldInset + 0.5
      scroll.contentInset.top = inset
      scroll.verticalScrollIndicatorInsets.top = inset
      if wasAtTop {
        scroll.contentOffset = CGPoint(x: scroll.contentOffset.x, y: -inset)
      }
    }
  }
  private let contentCanvas = UIView()
  private let content = UIStackView()
  private var expanded = false
  /// 最近一次下发的数据：Dynamic Type 档变化后据此重建。
  private var lastSuggestions: [String] = []
  private var lastHistory: [TiebaSearchHistory.Item] = []
  private var lastEmptyText = "搜索贴吧、帖子和用户"
  private var lastDirectSearchKeyword = ""
  private var hasConfigured = false
  private var traitRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    scroll.alwaysBounceVertical = true
    scroll.keyboardDismissMode = .onDrag
    // 本视图是外层页面里的滚动区（宿主另有自己的滚动/安全区管理）：
    // 不自动加安全区 inset、不抢状态栏点按回顶。
    scroll.contentInsetAdjustmentBehavior = .never
    scroll.scrollsToTop = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    addSubview(scroll)
    content.axis = .vertical
    content.spacing = Self.sectionGap
    content.alignment = .fill
    content.translatesAutoresizingMaskIntoConstraints = false
    contentCanvas.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(contentCanvas)
    contentCanvas.addSubview(content)
    let contentFill = content.widthAnchor.constraint(
      equalTo: contentCanvas.widthAnchor, constant: -32)
    contentFill.priority = UILayoutPriority(750)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
      scroll.topAnchor.constraint(equalTo: topAnchor),
      scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
      contentCanvas.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
      contentCanvas.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
      contentCanvas.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      contentCanvas.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      contentCanvas.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
      // iPad 可读宽度：内容列最宽 700 - 32，超出时居中（窄屏保持左右 16）。
      content.centerXAnchor.constraint(equalTo: contentCanvas.centerXAnchor),
      content.leadingAnchor.constraint(
        greaterThanOrEqualTo: safeAreaLayoutGuide.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      content.trailingAnchor.constraint(
        lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      content.widthAnchor.constraint(
        lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - TiebaDesignSystem.Space.m * 2),
      contentFill,
      content.topAnchor.constraint(equalTo: contentCanvas.topAnchor, constant: TiebaDesignSystem.Space.s),
      content.bottomAnchor.constraint(
        equalTo: contentCanvas.bottomAnchor, constant: -TiebaDesignSystem.Space.l),
    ])
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) {
      (view: TiebaSearchHistoryView, _: UITraitCollection) in
      guard view.hasConfigured else { return }
      view.configure(
        suggestions: view.lastSuggestions,
        history: view.lastHistory,
        expanded: view.expanded,
        force: true,
        emptyText: view.lastEmptyText
      )
    }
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
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func safeAreaInsetsDidChange() {
    super.safeAreaInsetsDidChange()
    // 本视图铺到屏幕底（含 Home Indicator 区域）：底部内白跟随安全区，
    // 滚到最后一行不会被横条压住；顶部由页面按需下发 contentInsetTop。
    safeBottomInset = safeAreaInsets.bottom
    applyBottomInset()
  }

  @objc private func handleKeyboardFrameChange(_ note: Notification) {
    guard window != nil,
      let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
    else { return }
    let converted = convert(frame, from: nil)
    // 只认贴底的停靠键盘：iPad 浮动/分屏键盘悬在屏幕中部，maxY < bounds.maxY，
    // 若按 minY 算会把整段屏幕高度误当成遮挡、给底部白塞一大块空白。
    let docked = converted.maxY >= bounds.maxY - 1
      && converted.maxX > bounds.minX && converted.minX < bounds.maxX
    keyboardOverlap = docked ? max(0, bounds.maxY - converted.minY) : 0
    applyBottomInset()
  }

  @objc private func handleKeyboardWillHide(_ note: Notification) {
    keyboardOverlap = 0
    applyBottomInset()
  }

  private func applyBottomInset() {
    let inset = max(safeBottomInset, keyboardOverlap)
    guard abs(scroll.contentInset.bottom - inset) > 0.5 else { return }
    scroll.contentInset.bottom = inset
    scroll.verticalScrollIndicatorInsets.bottom = inset
  }

  func configure(
    suggestions: [String],
    history: [TiebaSearchHistory.Item],
    expanded: Bool,
    force: Bool = false,
    emptyText: String = "搜索贴吧、帖子和用户"
  ) {
    // 每次输入都重排整块列表代价高：数据与展开态都没变时直接跳过，
    // 避免逐字输入/清空时的重复重建；字号档变化走 force 强制重建。
    if !force, hasConfigured, expanded == self.expanded,
      emptyText == lastEmptyText,
      directSearchKeyword == lastDirectSearchKeyword,
      suggestions == lastSuggestions,
      history.count == lastHistory.count,
      zip(history, lastHistory).allSatisfy({ $0.keyword == $1.keyword && $0.timestamp == $1.timestamp })
    {
      return
    }
    self.expanded = expanded
    lastSuggestions = suggestions
    lastHistory = history
    lastEmptyText = emptyText
    lastDirectSearchKeyword = directSearchKeyword
    hasConfigured = true
    for view in content.arrangedSubviews {
      content.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
    let keyword = directSearchKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
    if !keyword.isEmpty || !suggestions.isEmpty {
      content.addArrangedSubview(suggestionSection(suggestions, keyword: keyword))
    }
    if !history.isEmpty {
      content.addArrangedSubview(historySection(history))
    }
  }

  // MARK: - 区块

  private func suggestionSection(_ suggestions: [String], keyword: String) -> UIView {
    var rows: [UIView] = []
    if !keyword.isEmpty {
      let direct = makeRow(
        keyword: keyword,
        displayText: "搜索“\(keyword)”",
        iconName: "magnifyingglass",
        time: "",
        deletable: false,
        direct: true,
        isHistory: false,
        minHeight: Self.suggestionRowMinHeight
      )
      direct.onSelect = { [weak self] in self?.onDirectSearch?(keyword) }
      rows.append(direct)
    }
    for suggestion in suggestions {
      let row = makeRow(
        keyword: suggestion,
        displayText: suggestion,
        iconName: "magnifyingglass",
        time: "",
        deletable: false,
        direct: false,
        isHistory: false,
        minHeight: Self.suggestionRowMinHeight
      )
      row.onSelect = { [weak self] in self?.onSelect?(suggestion) }
      rows.append(row)
    }
    let stack = UIStackView()
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 0
    stack.addArrangedSubview(sectionTitle("搜索建议"))
    appendRows(rows, to: stack)
    return stack
  }

  private func historySection(_ history: [TiebaSearchHistory.Item]) -> UIView {
    let visible = expanded ? history : Array(history.prefix(Self.visibleHistoryCount))
    let stack = UIStackView()
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 0
    stack.addArrangedSubview(historyHeader(count: history.count))
    let rows: [UIView] = visible.map { item in
      let row = makeRow(
        keyword: item.keyword,
        displayText: item.keyword,
        iconName: "clock.fill",
        time: TiebaTimeText.label(ms: item.timestamp),
        deletable: true,
        direct: false,
        isHistory: true,
        minHeight: Self.historyRowMinHeight
      )
      row.onSelect = { [weak self] in self?.onSelect?(item.keyword) }
      row.onDelete = { [weak self] in self?.onDelete?(item.keyword) }
      return row
    }
    appendRows(rows, to: stack)
    return stack
  }

  private func appendRows(_ rows: [UIView], to stack: UIStackView) {
    for (index, row) in rows.enumerated() {
      stack.addArrangedSubview(row)
      if index < rows.count - 1 {
        stack.addArrangedSubview(separator())
      }
    }
  }

  private func makeRow(
    keyword: String,
    displayText: String,
    iconName: String,
    time: String,
    deletable: Bool,
    direct: Bool,
    isHistory: Bool,
    minHeight: CGFloat
  ) -> TiebaSearchRowControl {
    TiebaSearchRowControl(
      keyword: keyword,
      displayText: displayText,
      iconName: iconName,
      time: time,
      deletable: deletable,
      direct: direct,
      isHistory: isHistory,
      minHeight: minHeight
    )
  }

  private func separator() -> UIView {
    let holder = UIView()
    holder.translatesAutoresizingMaskIntoConstraints = false
    let line = UIView()
    line.translatesAutoresizingMaskIntoConstraints = false
    line.backgroundColor = .separator
    line.isUserInteractionEnabled = false
    holder.addSubview(line)
    NSLayoutConstraint.activate([
      line.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: Self.separatorInset),
      line.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
      line.topAnchor.constraint(equalTo: holder.topAnchor),
      line.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
      line.heightAnchor.constraint(equalToConstant: TiebaDesignSystem.Surface.hairline),
    ])
    return holder
  }

  private func sectionTitle(_ text: String) -> UIView {
    let label = UILabel()
    label.text = text
    label.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold
    )
    label.textColor = TiebaHomeAccessibleColor.primaryText
    label.accessibilityTraits = .header
    label.translatesAutoresizingMaskIntoConstraints = false
    let holder = UIView()
    holder.translatesAutoresizingMaskIntoConstraints = false
    holder.addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
      label.trailingAnchor.constraint(lessThanOrEqualTo: holder.trailingAnchor),
      label.topAnchor.constraint(equalTo: holder.topAnchor, constant: TiebaDesignSystem.Space.xs),
      label.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -TiebaDesignSystem.Space.xs),
    ])
    return holder
  }

  /// 历史标题行：[搜索历史 + chevron]占位[全部/收起][清空]，AX 字号下折两行。
  private func historyHeader(count: Int) -> UIView {
    let toggle = expandToggle()
    let clear = clearButton()
    let overflowButton: UIButton? = count > Self.visibleHistoryCount
      ? textButton(title: expanded ? "收起" : "全部") { [weak self] in
        TiebaSceneHaptics.fire("press")
        self?.onToggleExpand?()
      }
      : nil
    if traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
      let column = UIStackView()
      column.axis = .vertical
      column.alignment = .fill
      column.spacing = 0
      let titleRow = UIStackView(arrangedSubviews: [toggle, UIView(), clear])
      titleRow.axis = .horizontal
      titleRow.alignment = .center
      titleRow.spacing = TiebaDesignSystem.Space.s
      column.addArrangedSubview(titleRow)
      if let overflowButton {
        let actionRow = UIStackView(arrangedSubviews: [overflowButton, UIView()])
        actionRow.axis = .horizontal
        actionRow.alignment = .center
        column.addArrangedSubview(actionRow)
      }
      return column
    }
    let row = UIStackView()
    row.axis = .horizontal
    row.alignment = .center
    row.spacing = TiebaDesignSystem.Space.xs
    row.addArrangedSubview(toggle)
    row.addArrangedSubview(UIView())
    if let overflowButton { row.addArrangedSubview(overflowButton) }
    row.addArrangedSubview(clear)
    return row
  }

  /// 标题与 chevron 同属一个按钮：整块可点切换展开。
  private func expandToggle() -> UIButton {
    var container = AttributeContainer()
    container.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.title, weight: .semibold
    )
    container.foregroundColor = TiebaHomeAccessibleColor.primaryText
    var config = UIButton.Configuration.plain()
    config.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.s,
      leading: 0,
      bottom: TiebaDesignSystem.Space.s,
      trailing: 0)
    config.attributedTitle = AttributedString("搜索历史", attributes: container)
    config.image = UIImage(systemName: expanded ? "chevron.up" : "chevron.down")
    config.imagePlacement = .trailing
    config.imagePadding = TiebaDesignSystem.Space.xs
    config.titleLineBreakMode = .byWordWrapping
    config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 12, weight: .medium)
    config.baseForegroundColor = TiebaHomeAccessibleColor.tertiaryIcon
    let button = UIButton(type: .system)
    button.configuration = config
    button.titleLabel?.numberOfLines = 0
    button.titleLabel?.lineBreakMode = .byWordWrapping
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    button.addAction(UIAction { [weak self] _ in
      TiebaSceneHaptics.fire("press")
      self?.onToggleExpand?()
    }, for: .touchUpInside)
    button.accessibilityLabel = expanded ? "收起搜索历史" : "展开搜索历史"
    return button
  }

  private func textButton(title: String, action: @escaping () -> Void) -> UIButton {
    var container = AttributeContainer()
    container.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.action, weight: .medium
    )
    container.foregroundColor = TiebaHomeAccessibleColor.secondaryText
    var config = UIButton.Configuration.plain()
    config.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.s,
      leading: TiebaDesignSystem.Space.s,
      bottom: TiebaDesignSystem.Space.s,
      trailing: TiebaDesignSystem.Space.s)
    config.attributedTitle = AttributedString(title, attributes: container)
    let button = UIButton(type: .system)
    button.configuration = config
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    button.accessibilityLabel = title
    return button
  }

  private func clearButton() -> UIButton {
    var config = UIButton.Configuration.plain()
    config.image = UIImage(
      systemName: "trash",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
    )
    config.contentInsets = .zero
    config.baseForegroundColor = TiebaHomeAccessibleColor.tertiaryIcon
    let button = UIButton(type: .system)
    button.configuration = config
    button.translatesAutoresizingMaskIntoConstraints = false
    button.widthAnchor.constraint(equalToConstant: 44).isActive = true
    button.heightAnchor.constraint(equalToConstant: 44).isActive = true
    // 触觉由页面在 clearHistory 里发。
    button.addAction(UIAction { [weak self] _ in
      self?.onClear?()
    }, for: .touchUpInside)
    button.accessibilityLabel = "清空搜索历史"
    button.accessibilityHint = "清空所有搜索历史记录"
    return button
  }

  /// 无历史空态：顶对齐（与内容共享 16pt 边距，不制造居中大空白）。
  private func emptyState(text: String) -> UIView {
    let icon = UIImageView(image: UIImage(
      systemName: "clock.arrow.circlepath",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)
    ))
    icon.tintColor = TiebaHomeAccessibleColor.tertiaryIcon
    icon.contentMode = .scaleAspectFit
    icon.translatesAutoresizingMaskIntoConstraints = false
    icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
    icon.heightAnchor.constraint(equalToConstant: 24).isActive = true
    let label = UILabel()
    label.text = text
    label.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .regular
    )
    label.textColor = TiebaHomeAccessibleColor.secondaryText
    label.numberOfLines = 0
    let row = UIStackView(arrangedSubviews: [icon, label])
    row.axis = .horizontal
    row.alignment = .center
    row.spacing = TiebaDesignSystem.Space.ms
    row.translatesAutoresizingMaskIntoConstraints = false
    let holder = UIView()
    holder.translatesAutoresizingMaskIntoConstraints = false
    holder.addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
      row.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
      row.topAnchor.constraint(equalTo: holder.topAnchor, constant: TiebaDesignSystem.Space.l),
      row.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
    ])
    return holder
  }
}

// MARK: - 连续列表行

/// 连续历史/联想/直接搜索行：左侧图标 + 16pt 标题（历史行带 13pt 等宽时间），
/// 历史行右侧删除按钮；整行可点、长按弹删除菜单、VoiceOver 带自定义删除动作。
/// 无卡面/无圆角/无阴影，按压只做轻量背景反馈，不做缩放/回弹。
private final class TiebaSearchRowControl: UIControl {
  var onSelect: (() -> Void)?
  var onDelete: (() -> Void)?

  private let keyword: String
  private let deletable: Bool

  private let iconView = UIImageView()
  private let titleLabel = UILabel()
  private let timeLabel = UILabel()
  private let deleteButton = UIButton(type: .system)

  init(
    keyword: String,
    displayText: String,
    iconName: String,
    time: String,
    deletable: Bool,
    direct: Bool,
    isHistory: Bool,
    minHeight: CGFloat
  ) {
    self.keyword = keyword
    self.deletable = deletable
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .clear
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityLabel = direct ? "搜索“\(keyword)”" : displayText
    if !time.isEmpty {
      accessibilityValue = time
    }
    accessibilityHint = deletable
      ? "长按或使用操作删除，双击搜索"
      : "双击搜索"

    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.image = UIImage(
      systemName: iconName,
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)
    )
    let tint: UIColor = isHistory ? .systemBlue : (direct ? .systemIndigo : .systemTeal)
    iconView.tintColor = TiebaChromeTheme.accessibleForeground(from: tint, on: TiebaChromeTheme.current.pageBackground)
    iconView.backgroundColor = tint.withAlphaComponent(0.12)
    iconView.layer.cornerRadius = TiebaDesignSystem.Radius.icon
    iconView.layer.cornerCurve = .continuous
    iconView.contentMode = .center
    iconView.isAccessibilityElement = false

    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.text = displayText
    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: direct ? .medium : .regular)
    titleLabel.textColor = TiebaHomeAccessibleColor.primaryText
    titleLabel.numberOfLines = 1
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    addSubview(iconView)
    addSubview(titleLabel)

    let preferredHeight = heightAnchor.constraint(equalToConstant: minHeight)
    // 常规字号走 minHeight；大字号下被上下 8pt 内边距与标签高度撑开（优先级低可被打断）。
    preferredHeight.priority = UILayoutPriority(750)
    var constraints: [NSLayoutConstraint] = [
      heightAnchor.constraint(greaterThanOrEqualToConstant: minHeight),
      preferredHeight,
      iconView.leadingAnchor.constraint(equalTo: leadingAnchor),
      iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
      iconView.widthAnchor.constraint(equalToConstant: 30),
      iconView.heightAnchor.constraint(equalToConstant: 30),

      titleLabel.leadingAnchor.constraint(
        equalTo: iconView.trailingAnchor, constant: TiebaDesignSystem.Space.ms),
      titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
      titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: TiebaDesignSystem.Space.s),
      titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -TiebaDesignSystem.Space.s),
    ]

    let hasTime = !time.isEmpty
    if hasTime {
      timeLabel.translatesAutoresizingMaskIntoConstraints = false
      timeLabel.text = time
      timeLabel.font = TiebaHomeAccessibleColor.tabular(
        TiebaDesignSystem.Typography.footnote, .regular, .footnote)
      timeLabel.textColor = TiebaHomeAccessibleColor.secondaryText
      timeLabel.numberOfLines = 1
      timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
      timeLabel.setContentHuggingPriority(.required, for: .horizontal)
      timeLabel.isAccessibilityElement = false
      addSubview(timeLabel)
      constraints += [
        timeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        timeLabel.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: TiebaDesignSystem.Space.s),
        timeLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -TiebaDesignSystem.Space.s),
        titleLabel.trailingAnchor.constraint(
          lessThanOrEqualTo: timeLabel.leadingAnchor, constant: -TiebaDesignSystem.Space.s),
      ]
    }

    if deletable {
      deleteButton.translatesAutoresizingMaskIntoConstraints = false
      var config = UIButton.Configuration.plain()
      config.image = UIImage(
        systemName: "xmark",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium)
      )
      config.contentInsets = .zero
      config.baseForegroundColor = TiebaHomeAccessibleColor.tertiaryIcon
      deleteButton.configuration = config
      deleteButton.accessibilityLabel = "删除搜索记录"
      deleteButton.isAccessibilityElement = false
      addSubview(deleteButton)
      constraints += [
        deleteButton.trailingAnchor.constraint(equalTo: trailingAnchor),
        deleteButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        deleteButton.widthAnchor.constraint(equalToConstant: 44),
        deleteButton.heightAnchor.constraint(equalToConstant: 44),
      ]
      deleteButton.addAction(UIAction { [weak self] _ in
        guard let self else { return }
        TiebaSceneHaptics.fire("press")
        self.onDelete?()
      }, for: .touchUpInside)
      if hasTime {
        constraints.append(
          timeLabel.trailingAnchor.constraint(
            equalTo: deleteButton.leadingAnchor, constant: -TiebaDesignSystem.Space.xs)
        )
      } else {
        constraints.append(
          titleLabel.trailingAnchor.constraint(
            lessThanOrEqualTo: deleteButton.leadingAnchor, constant: -TiebaDesignSystem.Space.xs)
        )
      }
    } else if hasTime {
      constraints += [
        timeLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
      ]
    } else {
      constraints.append(
        titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor)
      )
    }
    NSLayoutConstraint.activate(constraints)

    addAction(UIAction { [weak self] _ in
      TiebaSceneHaptics.fire("press")
      self?.onSelect?()
    }, for: .touchUpInside)

    if deletable {
      addInteraction(UIContextMenuInteraction(delegate: self))
      accessibilityCustomActions = [
        UIAccessibilityCustomAction(
          name: "删除",
          target: self,
          selector: #selector(handleAccessibilityDelete)
        )
      ]
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  @objc private func handleAccessibilityDelete() -> Bool {
    guard let onDelete else { return false }
    onDelete()
    return true
  }

  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      backgroundColor = isHighlighted
        ? UIColor.label.withAlphaComponent(0.055)
        : .clear
    }
  }

  override func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configurationForMenuAtLocation location: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard let onDelete else { return nil }
    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
      UIMenu(children: [
        UIAction(
          title: "删除",
          image: UIImage(systemName: "trash"),
          attributes: .destructive
        ) { _ in
          TiebaSceneHaptics.fire("long-press")
          onDelete()
        },
      ])
    }
  }
}
