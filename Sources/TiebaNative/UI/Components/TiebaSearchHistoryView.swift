// 搜索历史/建议区（旧实现的原生等价）：全站搜索与
// 吧内搜索共用。建议与历史都是自动换行的药丸云（旧实现按内容自动换行），历史药丸
// 带相对时间；整块进竖向滚动区，头部「搜索历史 + chevron」整体可点切换展开。
import UIKit

final class TiebaSearchHistoryView: UIView {
  /// 可见历史条数（原 VISIBLE_HISTORY_COUNT）。
  private static let visibleHistoryCount = 6
  private static let sectionGap: CGFloat = 24
  private static let headerGap: CGFloat = 14
  private static let cloudGap: CGFloat = 10
  private static let suggestionMaxWidth: CGFloat = 200
  private static let historyMaxWidth: CGFloat = 220

  var onSelect: ((String) -> Void)?
  var onDelete: ((String) -> Void)?
  var onClear: (() -> Void)?
  var onToggleExpand: (() -> Void)?

  private let scroll = UIScrollView()
  /// 底部内白 = max(安全区, 键盘遮挡高度)：键盘弹出时历史/建议最后一行仍可滚到键盘上方。
  private var safeBottomInset: CGFloat = 0
  private var keyboardOverlap: CGFloat = 0

  /// 顶部内白（搜索页系统 scope 分段悬浮遮住内容时，由页面量出后下发）。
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
  private let palette = TiebaSimpleRowPalette.default
  private var expanded = false
  /// 最近一次下发的数据：Dynamic Type 档变化后据此重建（按钮 attributedTitle /
  /// 云内药丸尺寸都要按新档重排）。
  private var lastSuggestions: [String] = []
  private var lastHistory: [TiebaSearchHistory.Item] = []
  private var lastEmptyText = "搜索贴吧、帖子和用户"
  private var hasConfigured = false
  private var traitRegistration: UITraitChangeRegistration?

  override init(frame: CGRect) {
    super.init(frame: frame)
    scroll.alwaysBounceVertical = true
    scroll.keyboardDismissMode = .onDrag
    // 本视图是外层页面里的滚动区（搜索页宿主另有自己的滚动/安全区管理）：
    // 不自动加安全区 inset、不抢状态栏点按回顶（scrollsToTop 默认 true 会与
    // 外层列表冲突）。
    scroll.contentInsetAdjustmentBehavior = .never
    scroll.scrollsToTop = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    addSubview(scroll)
    content.axis = .vertical
    content.spacing = Self.sectionGap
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
        greaterThanOrEqualTo: safeAreaLayoutGuide.leadingAnchor, constant: 16),
      content.trailingAnchor.constraint(
        lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -16),
      content.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - 32),
      contentFill,
      // 搜索栏与历史区之间留呼吸（原 contentContainer paddingTop: 12）。
      content.topAnchor.constraint(equalTo: contentCanvas.topAnchor, constant: 12),
      content.bottomAnchor.constraint(equalTo: contentCanvas.bottomAnchor, constant: -24),
    ])
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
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
    // 滚到最后的药丸不会被横条压住；顶部由页面按 scope bar 单独下发。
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
    // 每次输入都重排整块药丸云（含时间文案/文本测量）代价高：数据与展开态都没变时
    // 直接跳过，避免逐字输入/清空时的重复重建；字号档变化走 force 强制重建。
    if !force, hasConfigured, expanded == self.expanded,
      emptyText == lastEmptyText,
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
    hasConfigured = true
    for view in content.arrangedSubviews {
      content.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
    if !suggestions.isEmpty {
      content.addArrangedSubview(suggestionSection(suggestions))
    }
    if history.isEmpty {
      // 正在展示联想词时不叠「搜索贴吧、帖子和用户」的空白占位，避免建议区下方像空结果。
      if suggestions.isEmpty { content.addArrangedSubview(emptyState(text: emptyText)) }
    } else {
      content.addArrangedSubview(historySection(history))
    }
  }

  // MARK: - 区块

  private func suggestionSection(_ suggestions: [String]) -> UIView {
    let cloud = TiebaPillCloudView(gap: Self.cloudGap)
    cloud.setPills(suggestions.map { text in
      makePill(text: text, time: "", maxWidth: Self.suggestionMaxWidth, deletable: false)
    })
    return section([sectionTitle("搜索建议"), cloud])
  }

  private func historySection(_ history: [TiebaSearchHistory.Item]) -> UIView {
    let visible = expanded ? history : Array(history.prefix(Self.visibleHistoryCount))
    let cloud = TiebaPillCloudView(gap: Self.cloudGap)
    cloud.setPills(visible.map { item in
      makePill(
        text: item.keyword,
        time: TiebaTimeText.label(ms: item.timestamp),
        maxWidth: Self.historyMaxWidth,
        deletable: true
      )
    })
    return section([historyHeader(count: history.count), cloud])
  }

  /// 区块 = 标题行 + 药丸云，间距 14（原 historyHeader marginBottom）。
  private func section(_ views: [UIView]) -> UIView {
    let stack = UIStackView(arrangedSubviews: views)
    stack.axis = .vertical
    stack.spacing = Self.headerGap
    return stack
  }

  private func sectionTitle(_ text: String) -> UILabel {
    let label = UILabel()
    label.text = text
    // 定值 systemFont 不随 Dynamic Type：历史区会变成全屏唯一不缩放的区域（同屏空态
    // 文案用 preferredFont）。走 TiebaSimpleText（应用界面字号 × Dynamic Type）。
    label.font = TiebaSimpleText.font(size: 18, weight: .bold)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = palette.base.text
    label.accessibilityTraits = .header
    return label
  }

  /// 标题行：[搜索历史 + chevron]占位[全部/收起][清空]（原 historyHeader）。
  /// AX 字号下「搜索历史 + 全部 + 清空」并排会互相挤压截断，改为两行：标题+清空在上，
  /// 展开/收起单独一行左对齐。
  private func historyHeader(count: Int) -> UIView {
    let toggle = expandToggle()
    let clear = clearButton()
    let overflowButton: UIButton? = count > Self.visibleHistoryCount
      ? textButton(title: expanded ? "收起" : "全部") { [weak self] in
        guard let self else { return }
        TiebaSceneHaptics.fire("press")
        onToggleExpand?()
      }
      : nil
    if traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
      let column = UIStackView()
      column.axis = .vertical
      column.alignment = .fill
      column.spacing = 8
      let titleRow = UIStackView(arrangedSubviews: [toggle, UIView(), clear])
      titleRow.axis = .horizontal
      titleRow.alignment = .center
      titleRow.spacing = 8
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
    row.spacing = 8
    row.addArrangedSubview(toggle)
    row.addArrangedSubview(UIView())
    if let overflowButton { row.addArrangedSubview(overflowButton) }
    row.addArrangedSubview(clear)
    return row
  }

  /// 标题与 chevron 同属一个按钮：整块可点切换展开（原 historyTitleRow）。
  private func expandToggle() -> UIButton {
    var container = AttributeContainer()
    container.font = TiebaSimpleText.font(size: 18, weight: .bold)
    container.foregroundColor = palette.base.text
    var config = UIButton.Configuration.plain()
    config.contentInsets = .zero
    config.attributedTitle = AttributedString("搜索历史", attributes: container)
    config.image = UIImage(systemName: expanded ? "chevron.up" : "chevron.down")
    config.imagePlacement = .trailing
    config.imagePadding = 6
    config.titleLineBreakMode = .byWordWrapping
    config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 14)
    config.baseForegroundColor = palette.base.textTertiary
    let button = TiebaSearchHitButton(type: .system)
    button.configuration = config
    button.titleLabel?.numberOfLines = 0
    button.titleLabel?.lineBreakMode = .byWordWrapping
    button.addAction(UIAction { [weak self] _ in
      self?.onToggleExpand?()
    }, for: .touchUpInside)
    button.accessibilityLabel = expanded ? "收起搜索历史" : "展开搜索历史"
    return button
  }

  private func textButton(title: String, action: @escaping () -> Void) -> UIButton {
    var config = UIButton.Configuration.plain()
    config.title = title
    config.buttonSize = .small
    config.baseForegroundColor = palette.base.textTertiary
    let button = TiebaSearchHitButton(type: .system)
    button.configuration = config
    button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    button.accessibilityLabel = title
    return button
  }

  private func clearButton() -> UIButton {
    var config = UIButton.Configuration.plain()
    config.image = UIImage(
      systemName: "trash",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 16)
    )
    config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
    config.baseForegroundColor = palette.base.textTertiary
    // 触觉由页面在 clearHistory 里发（原 onClearHistory 内 hapticForScene('destructive')）。
    let button = TiebaSearchHitButton(type: .system)
    button.configuration = config
    button.addAction(UIAction { [weak self] _ in
      self?.onClear?()
    }, for: .touchUpInside)
    button.accessibilityLabel = "清空搜索历史"
    return button
  }

  /// 无历史空态（原 emptyWrap：tray 40 + 文案，居顶 80）。
  private func emptyState(text: String) -> UIView {
    let icon = UIImageView(image: UIImage(systemName: "tray"))
    icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 40)
    icon.tintColor = palette.textDisabled
    icon.contentMode = .scaleAspectFit
    let label = UILabel()
    label.text = text
    label.font = .preferredFont(forTextStyle: .subheadline)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = palette.base.textSecondary
    label.numberOfLines = 0
    label.textAlignment = .center
    let column = UIStackView(arrangedSubviews: [icon, label])
    column.axis = .vertical
    column.alignment = .center
    column.spacing = 12
    let box = UIView()
    column.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(column)
    NSLayoutConstraint.activate([
      icon.heightAnchor.constraint(equalToConstant: 40),
      column.centerXAnchor.constraint(equalTo: box.centerXAnchor),
      column.topAnchor.constraint(equalTo: box.topAnchor, constant: 80),
      column.bottomAnchor.constraint(equalTo: box.bottomAnchor),
      column.leadingAnchor.constraint(greaterThanOrEqualTo: box.leadingAnchor),
      column.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor),
    ])
    return box
  }

  // MARK: - 药丸

  private func makePill(
    text: String,
    time: String,
    maxWidth: CGFloat,
    deletable: Bool
  ) -> TiebaSearchPill {
    let pill = TiebaSearchPill(text: text, time: time, maxWidth: maxWidth)
    pill.addAction(UIAction { [weak self] _ in
      TiebaSceneHaptics.fire("press")
      self?.onSelect?(text)
    }, for: .touchUpInside)
    if deletable {
      // 长按删除走药丸自己的原生 UIContextMenuInteraction（见 TiebaSearchPill）：
      // 系统负责长按高亮/触觉反馈/菜单浮层，菜单只有「删除」一项，点选后回调 onDelete。
      let delete: () -> Void = { [weak self] in
        TiebaSceneHaptics.fire("long-press")
        self?.onDelete?(text)
      }
      pill.onLongPress = delete
      // VoiceOver 无法长按弹菜单：补自定义「删除」动作并提示可删。
      pill.installDeleteAccessibilityAction(delete)
    }
    return pill
  }
}

// MARK: - 命中区外扩按钮

/// 搜索历史区的行内文字/图标按钮：视觉尺寸随配置（18pt 文字约 22pt 高、
/// 清除垃圾桶约 32pt 高），命中区外扩到至少 44pt 高而不改变视觉/布局。
/// 水平方向只外扩最多 6pt（按钮间距 8pt，避免相邻命中区互相抢占）。
private final class TiebaSearchHitButton: UIButton {
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return false }
    let minSide: CGFloat = 44
    let dx = min(max((minSide - bounds.width) / 2, 0), 6)
    let dy = max((minSide - bounds.height) / 2, 0)
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }
}

// MARK: - 药丸

/// 单颗药丸（原 tagPill / historyPill：胶囊底 + 14/8 内边距 + 内容宽度上限）。
/// 内容宽度上限靠 `widthAnchor <= maxWidth` 表达，压缩尺寸量出来就是夹取后的宽度。
final class TiebaSearchPill: UIControl {
  /// 长按删除回调要拿回原文（占用 accessibilityValue 会污染朗读）。
  let keyword: String
  /// 长按（由药丸自己的原生 UIContextMenuInteraction 驱动，菜单点「删除」才回调）。
  /// nil = 本药丸没有长按语义（建议药丸就是这一类），长按不弹菜单。
  var onLongPress: (() -> Void)?

  private let palette = TiebaSimpleRowPalette.default
  private let label = UILabel()
  private let timeLabel = UILabel()
  private var deleteActionHandler: (() -> Void)?

  init(text: String, time: String, maxWidth: CGFloat) {
    self.keyword = text
    super.init(frame: .zero)
    backgroundColor = palette.base.chip
    isAccessibilityElement = true
    accessibilityLabel = text
    accessibilityTraits = .button
    if !time.isEmpty { accessibilityValue = time }
    label.text = text
    label.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 14))
    label.adjustsFontForContentSizeCategory = true
    label.textColor = palette.base.text
    label.numberOfLines = 1
    label.lineBreakMode = .byTruncatingTail
    // 收窄时截断关键词，时间标签保持完整（旧实现单行截断 + 可收缩，同序）。
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let row = UIStackView(arrangedSubviews: [label])
    row.axis = .horizontal
    row.alignment = .center
    row.spacing = 6
    row.isUserInteractionEnabled = false
    if !time.isEmpty {
      timeLabel.text = time
      timeLabel.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 10))
      timeLabel.adjustsFontForContentSizeCategory = true
      timeLabel.textColor = palette.base.textTertiary
      timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
      row.addArrangedSubview(timeLabel)
    }
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
      row.topAnchor.constraint(equalTo: topAnchor, constant: 8),
      row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
      widthAnchor.constraint(lessThanOrEqualToConstant: maxWidth),
    ])
    // 长按删除：交互实例由视图自己持有（UIContextMenuInteraction.delegate 是弱引用 → 代理为 self）。
    addInteraction(UIContextMenuInteraction(delegate: self))
  }

  /// 给可删除的历史药丸补 VoiceOver 自定义「删除」动作（长按菜单对读屏不可达）。
  func installDeleteAccessibilityAction(_ handler: @escaping () -> Void) {
    deleteActionHandler = handler
    accessibilityHint = "长按或使用操作菜单删除"
    accessibilityCustomActions = [
      UIAccessibilityCustomAction(
        name: "删除",
        target: self,
        selector: #selector(handleAccessibilityDelete)
      )
    ]
  }

  @objc private func handleAccessibilityDelete() -> Bool {
    guard let deleteActionHandler else { return false }
    deleteActionHandler()
    return true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// C2（报告 37）：按下**即时**、松开才走 0.2s 缓出（配方见 TiebaPhotoBrowserCircleButton）。
  /// 按下先 removeAnimation("opacity") —— 上一次松开的回弹还在跑时会把 alpha 拉回去，
  /// 表现就是"按了不变暗"；按压档位 0.6 保持本仓原值，只改时序。
  /// （报告 40 C2 的第二个落点原是列表段头按钮，该文件已被零调用方清理删除，这里重建。）
  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      if isHighlighted {
        layer.removeAnimation(forKey: "opacity")
        alpha = 0.6
      } else {
        alpha = 1.0
        if TiebaReduceMotion.isEnabled {
          layer.removeAnimation(forKey: "opacity")
        } else {
          layer.animateAlpha(from: 0.6, to: 1.0, duration: TiebaAnimationDuration.tapFeedback)
        }
      }
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    // 胶囊圆角 = 半高（原 Radius.capsule：半尺寸时连续曲线与圆弧等价，不加 borderCurve）。
    layer.cornerRadius = bounds.height / 2
  }

  /// 药丸默认视觉高约 33pt：命中区外扩到至少 44pt（水平最多 5pt，避免与相邻药丸抢命中）。
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return false }
    let minSide: CGFloat = 44
    let dx = min(max((minSide - bounds.width) / 2, 0), 5)
    let dy = max((minSide - bounds.height) / 2, 0)
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }
}

// MARK: - 药丸长按菜单

/// 只替换「长按触发删除」这一环：系统负责高亮/触觉/浮层，菜单只有「删除」一项。
/// onLongPress 为 nil（搜索建议药丸）时不提供菜单，长按无行为，与接线前一致。
extension TiebaSearchPill {
  override func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configurationForMenuAtLocation location: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard let onLongPress else { return nil }
    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
      UIMenu(children: [
        UIAction(
          title: "删除",
          image: UIImage(systemName: "trash"),
          attributes: .destructive
        ) { _ in onLongPress() }
      ])
    }
  }
}

// MARK: - 药丸云

/// 自动换行的药丸云（原 tagWrap：row + wrap + gap）。
/// 药丸压缩尺寸在 setPills 时量一次，布局期只做宽度夹取与按行摆放；高度经
/// intrinsicContentSize 上报给外层竖向栈。
///
/// 药丸直接作为子视图摆放；长按删除是药丸自己的原生 UIContextMenuInteraction
/// （没有长按语义的搜索建议药丸不弹菜单）。药丸本身是 UIControl，tap 选中不受影响。
final class TiebaPillCloudView: UIView {
  private let gap: CGFloat
  private var pills: [TiebaSearchPill] = []
  private var sizes: [CGSize] = []
  private var measuredHeight: CGFloat = 0
  /// 上次测量时的内容尺寸档：档位变化后 sizes 必须重测（标签字体已随档重缩放）。
  private var measuredCategory: UIContentSizeCategory?

  init(gap: CGFloat) {
    self.gap = gap
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func setPills(_ pills: [TiebaSearchPill]) {
    for old in self.pills { old.removeFromSuperview() }
    self.pills = pills
    sizes = pills.map { $0.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize) }
    measuredCategory = traitCollection.preferredContentSizeCategory
    for pill in pills { addSubview(pill) }
    measuredHeight = 0
    setNeedsLayout()
    invalidateIntrinsicContentSize()
  }

  override var intrinsicContentSize: CGSize {
    CGSize(width: UIView.noIntrinsicMetric, height: measuredHeight)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    // 字号档变了（药丸标签字体由 adjustsFontForContentSizeCategory 重缩放）：框尺寸要跟着
    // 重测，否则字号变大而药丸框不变、文字被裁。
    if measuredCategory != traitCollection.preferredContentSizeCategory {
      measuredCategory = traitCollection.preferredContentSizeCategory
      sizes = pills.map { $0.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize) }
    }
    let width = bounds.width
    guard width > 0, !pills.isEmpty else { return }
    var x: CGFloat = 0
    var y: CGFloat = 0
    var rowHeight: CGFloat = 0
    for index in pills.indices {
      let size = sizes[index]
      let w = min(size.width, width)
      if x > 0, x + w > width {
        x = 0
        y += rowHeight + gap
        rowHeight = 0
      }
      // 药丸与云同坐标系：按行摆放，宽度夹取到云宽。
      pills[index].frame = CGRect(x: x, y: y, width: w, height: size.height)
      x += w + gap
      rowHeight = max(rowHeight, size.height)
    }
    if abs(y + rowHeight - measuredHeight) > 0.5 {
      measuredHeight = y + rowHeight
      invalidateIntrinsicContentSize()
    }
  }
}
