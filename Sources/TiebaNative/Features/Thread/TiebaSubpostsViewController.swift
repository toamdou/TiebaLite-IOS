// 楼中楼（旧实现）：数据 TiebaThreadAPI.floor（pbFloor）。
// 视觉结构 = 父楼作为列表滚动头 + 子回复无连线列表：父楼随内容自然滚走（不再固定悬浮），
// 子回复用 TiebaPostRowView 的 reply role（头像列 + body 列 + 楼层徽标）渲染。
// 分页/点赞/父楼图片查看器/顶栏回顶全在原生；媒体互斥沿用 TiebaThreadMediaCoordinator。
import UIKit

/// 父楼滚动头：挂在列表 section header，随内容 1:1 滚动、滚出后不再拦截触摸。
/// 内含父楼行 + 「全部 N 条回复」计数条 + 发丝线 + 无子回复时的空态。
private final class TiebaSubpostsParentHeaderView: UIView, TiebaKindListHeaderView {
  var onAction: ((TiebaKindListHeaderAction, [String: Any]) -> Void)?
  let parentRow = TiebaPostRowView()
  let emptyView = UIContentUnavailableView(configuration: .empty())
  private let sectionHeader = UIView()
  private let sectionLabel = UILabel()
  private let divider = UIView()
  private var parentHeight: CGFloat = 0
  private var showsEmpty = false
  private weak var configuredModel: TiebaPostRowModel?
  private var configuredTotal: Int = -1
  private var configuredShowsEmpty = false
  private var configuredHasModel = false
  private var traitRegistration: UITraitChangeRegistration?

  private static let minSectionHeight: CGFloat = 48
  /// 空态最小高度（含上下内白）；大字号下按 UIContentUnavailableView 实测高度再长。
  private static let minEmptyHeight: CGFloat = 220
  private static let emptyTopInset: CGFloat = TiebaDesignSystem.Space.m
  private static let emptyBottomInset: CGFloat = TiebaDesignSystem.Space.l

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    clipsToBounds = false
    sectionHeader.backgroundColor = .clear
    sectionHeader.isUserInteractionEnabled = false
    sectionLabel.font = Self.sectionFont()
    sectionLabel.textColor = .label
    sectionLabel.text = "全部回复"
    sectionLabel.numberOfLines = 0
    sectionLabel.accessibilityTraits = .header
    sectionHeader.addSubview(sectionLabel)
    divider.backgroundColor = TiebaThreadReadingStyle.hairlineColor()
    divider.isUserInteractionEnabled = false
    emptyView.backgroundColor = .clear
    emptyView.isHidden = true
    for subview in [parentRow, sectionHeader, divider, emptyView] as [UIView] {
      addSubview(subview)
    }
    parentRow.isHidden = true
    sectionHeader.isHidden = true
    divider.isHidden = true
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self
    ]) { (view: TiebaSubpostsParentHeaderView, _: UITraitCollection) in
      view.sectionLabel.font = Self.sectionFont()
      view.setNeedsLayout()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// 回复区标题（「全部 N 条回复」）：16pt semibold 正文级，轻层级但不抢父楼主卡。
  private static func sectionFont() -> UIFont {
    TiebaSimpleText.bodyFont(
      size: TiebaDesignSystem.Typography.body,
      weight: .semibold
    )
  }

  private var hairline: CGFloat {
    TiebaPostRowLayout.hairline(traitCollection.displayScale)
  }

  /// 「全部 N 条回复」条高随 Dynamic Type 文字行高增长，定高 32 在 AX 档会裁字。
  private func sectionHeight(forWidth width: CGFloat) -> CGFloat {
    let available = max(width - TiebaDesignSystem.Space.m * 2, 1)
    let size = sectionLabel.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude))
    return max(Self.minSectionHeight, ceil(size.height) + 14)
  }

  private func emptyTotalHeight(forWidth width: CGFloat) -> CGFloat {
    let available = max(width - TiebaDesignSystem.Space.m * 2, 1)
    let fitted = emptyView.systemLayoutSizeFitting(
      CGSize(width: available, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    ).height
    let measured = fitted.isFinite && fitted > 0 ? ceil(fitted) : 0
    return max(Self.minEmptyHeight, measured + Self.emptyTopInset + Self.emptyBottomInset)
  }

  private func totalHeight(forWidth width: CGFloat) -> CGFloat {
    guard parentHeight > 0 else { return 0 }
    return parentHeight + sectionHeight(forWidth: width) + hairline
      + (showsEmpty ? emptyTotalHeight(forWidth: width) : 0)
  }

  func configure(model: TiebaPostRowModel?, totalCount: Int, showsEmpty: Bool) {
    // 普通翻页落地父楼模型/条数/空态都没变：不重设子视图、不触发额外布局。
    if configuredHasModel == (model != nil),
      configuredModel === model,
      configuredTotal == totalCount,
      configuredShowsEmpty == showsEmpty
    {
      return
    }
    configuredHasModel = model != nil
    configuredModel = model
    configuredTotal = totalCount
    configuredShowsEmpty = showsEmpty
    guard let model else {
      parentHeight = 0
      self.showsEmpty = false
      parentRow.isHidden = true
      sectionHeader.isHidden = true
      divider.isHidden = true
      emptyView.isHidden = true
      setNeedsLayout()
      return
    }
    parentHeight = model.measuredHeight
    self.showsEmpty = showsEmpty
    parentRow.isHidden = false
    sectionHeader.isHidden = false
    divider.isHidden = false
    parentRow.apply(model: model)
    parentRow.accessibilityContainerType = .semanticGroup
    sectionLabel.text = totalCount > 0 ? "全部 \(totalCount) 条回复" : "全部回复"
    emptyView.isHidden = !showsEmpty
    setNeedsLayout()
  }

  func headerHeight(forWidth width: CGFloat) -> CGFloat { totalHeight(forWidth: width) }

  func applyPalette(_ palette: TiebaSimpleRowPalette) {
    backgroundColor = .clear
    sectionHeader.backgroundColor = palette.base.card
    sectionLabel.textColor = palette.base.text
    divider.backgroundColor = TiebaThreadReadingStyle.hairlineColor()
    emptyView.backgroundColor = .clear
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let width = bounds.width
    guard parentHeight > 0, width > 0 else { return }
    let line = hairline
    let sectionH = sectionHeight(forWidth: width)
    let margin = TiebaDesignSystem.Space.m
    parentRow.frame = CGRect(x: 0, y: 0, width: width, height: parentHeight)
    sectionHeader.frame = CGRect(
      x: 0, y: parentHeight, width: width, height: sectionH
    )
    sectionLabel.frame = CGRect(
      x: margin,
      y: 0,
      width: max(0, width - margin * 2),
      height: sectionH
    )
    // 分隔线与标题文字左缘对齐（iPhone 16 边距 / iPad 700 列内 16pt 节奏）。
    divider.frame = CGRect(
      x: margin, y: parentHeight + sectionH, width: max(0, width - margin * 2), height: line
    )
    divider.backgroundColor = TiebaThreadReadingStyle.hairlineColor()
    if showsEmpty {
      let top = parentHeight + sectionH + line + Self.emptyTopInset
      let totalEmpty = emptyTotalHeight(forWidth: width)
      let height = max(0, totalEmpty - Self.emptyTopInset - Self.emptyBottomInset)
      emptyView.frame = CGRect(
        x: margin,
        y: top,
        width: max(0, width - margin * 2),
        height: height
      )
    }
  }
}

final class TiebaSubpostsViewController: TiebaPostListPageController, TiebaNativeScreen {
  var screenTitle: String? {
    displayFloor.isEmpty ? "楼中楼" : "第\(displayFloor)楼"
  }
  var screenRightBarItems: [UIBarButtonItem]? { openThreadBarItem() }

  private let threadId: String
  private let postId: String
  private let forumId: String
  private let threadAuthorId: String
  private let forumName: String
  private let threadTitle: String

  /// 父楼（pbFloor 的 floorPost；旧实现父帖缓存的权威替代）。
  private var floorPost: TiebaThreadPost?
  private var subPosts: [TiebaThreadPost] = []
  private var displayFloor = ""

  /// 父楼作为列表滚动头（自然滚走，不再固定悬浮）。
  private let parentHeaderView = TiebaSubpostsParentHeaderView()
  /// 父楼滚出后吸顶的紧凑上下文条（52pt，单层实色 + 1px 细线，可点回父楼）。
  private let contextBar = TiebaSubpostsContextBar(frame: .zero)
  /// 底部阅读工具栏：点赞 / 更多（只读客户端不提供回复入口）。
  private let bottomBar = TiebaSubpostsBottomBar(frame: .zero)
  private var showShortcut = true
  private var contextBarShown = false
  private var barsInstalled = false
  private var parentRow: TiebaPostRowView { parentHeaderView.parentRow }
  private var parentModel: TiebaPostRowModel?
  override var visibleParentPlan: TiebaPostRowPlan? {
    contextBarShown || list.isHidden ? nil : parentModel?.plan
  }
  /// 父楼最近一次单行更新的内容身份：并发点赞/回滚时只允许最新一次落地。
  private var parentRowIdentity: TiebaRowDiff.Entry.Identity?
  /// 父楼最近一次已算出的内容摘要：未改写的追加分页直接复用，避免每页重算父楼整段正文。
  private var parentFingerprint: String?
  /// E6 父楼展开态：父楼模型会因宽度/主题变化重建，用户点过「展开全文」不该被折回去。
  private var parentContextExpanded = false
  /// 转场（push/pop 动画）或离屏期间收到的主题变化不立刻整表刷新：只记一笔，
  /// 等下一次 viewDidAppear 再落地。刷新会重建行视图与富文本配色，叠在转场帧上就是
  /// 用户看到的「退出楼中楼时闪一下」；转场期间只允许等动画结束后补。
  private var pendingThemeRepublish = false
  /// 子回复行模型复用备忘（键 = post id）：与帖子页同口径，内容指纹/宽度/账号上下文
  /// 未变的行沿用上一份模型，翻页追加 400 楼时不再整页重装配富文本与重测。
  private var lastPublishedModels: [TiebaPostRowModel] = []
  private var lastPublishedFingerprints: [String: String] = [:]
  private var lastPublishedIdentityCache: [String: TiebaPostIdentityCacheEntry] = [:]
  private var lastPublishedWidth: CGFloat = 0
  /// 上一轮已发布行 id（过滤后与 rowPosts 同序）：appendOnly 前缀判定不再每次 map 全页。
  private var lastPublishedPostIds: [String] = []

  /// 楼中楼骨架依次显示父楼、回复标题与子回复。
  override var skeletonVariant: TiebaSkeletonVariant { .subpostsReading }
  override var skeletonCount: Int { 6 }
  override var skeletonInsetTop: CGFloat { 0 }
  override var readingToolbarHeight: CGFloat {
    showShortcut && parentModel != nil ? bottomBar.bounds.height : 0
  }

  override var reachEndThreshold: CGFloat { 0.5 }
  override var emptyTitleText: String { "还没有人回复这一楼" }
  override var emptySecondaryText: String { "成为第一个加入这场对话的人" }

  /// 类型化入口：floor = nil 表示楼层未知（显示「第?楼」，首包后由 floorPost.floor 补）。
  init(
    threadId: String,
    postId: String,
    forumId: String,
    floor: Int?,
    threadAuthorId: String,
    forumName: String,
    threadTitle: String
  ) {
    self.threadId = threadId
    self.postId = postId
    self.forumId = forumId
    // 深链可携带任意查询值：非正数楼层不是真实楼层，按未知处理（显示「第?楼」），
    // 不能让「第-1楼」之类脏值进标题。
    self.displayFloor = floor.flatMap { $0 > 0 ? String($0) : nil } ?? ""
    self.threadAuthorId = threadAuthorId
    self.forumName = forumName
    self.threadTitle = threadTitle
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func installParentContext() {
    parentRow.onEvent = { [weak self] event in
      self?.handleParentContextEvent(event)
    }
    // E6：父楼正文默认 5 行（截断与「展开全文」几何由 TiebaPostRowPlan 量），点展开时
    // 原地换成 contextExpanded 模型，不重新请求、不重建列表。
    parentRow.onExpandContext = { [weak self] in
      self?.expandParentContext()
    }
    parentHeaderView.emptyView.configuration = makeEmptyConfiguration()
    parentHeaderView.applyPalette(list.palette)
    list.customHeaderView = parentHeaderView
  }

  // MARK: - 阅读 chrome（吸顶上下文条 + 底部工具栏）

  /// 装配父楼滚出后的吸顶上下文条与底部阅读工具栏。
  private func installSubpostsChrome() {
    contextBar.isHidden = true
    contextBar.alpha = 0
    contextBar.transform = CGAffineTransform(translationX: 0, y: -6)
    contextBar.isUserInteractionEnabled = false
    contextBar.isAccessibilityElement = false
    contextBar.accessibilityElementsHidden = true
    contextBar.accessibilityHint = "点按返回父楼"
    contextBar.addTarget(self, action: #selector(handleContextBarTap), for: .touchUpInside)

    bottomBar.isHidden = true
    bottomBar.accessibilityElementsHidden = true
    bottomBar.isUserInteractionEnabled = false
    bottomBar.onAction = { [weak self] action in
      switch action {
      case .agree:
        self?.handleBottomBarAgree()
      }
    }
    bottomBar.onCopyLink = { [weak self] in self?.copyParentLink() }
    bottomBar.onCopyContent = { [weak self] in
      guard let self, let post = self.floorPost else { return }
      self.copyContent(post)
    }
    bottomBar.onShare = { [weak self] in
      guard let self, let post = self.floorPost else { return }
      self.share(post: post)
    }

    contextBar.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(contextBar)
    if #available(iOS 26.0, *) {
      let edge = UIScrollEdgeElementContainerInteraction()
      edge.edge = .top
      edge.scrollView = list.collectionView
      contextBar.addInteraction(edge)
    }
    bottomBar.pinToBottom(of: view)
    NSLayoutConstraint.activate([
      contextBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      contextBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      contextBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
    ])
    barsInstalled = true
    for name in [UIAccessibility.reduceTransparencyStatusDidChangeNotification,
                 UIAccessibility.darkerSystemColorsStatusDidChangeNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(refreshContextContrast(_:)), name: name, object: nil)
    }
    // 浮条/工具栏是阅读层；toast 必须始终在最上。
    view.bringSubviewToFront(bottomBar)
    view.bringSubviewToFront(pill)
    syncReadingBars()
  }

  @objc private func refreshContextContrast(_ notification: Notification) {
    contextBar.applyPalette(list.palette.base)
  }

  /// 同步父楼上下文条内容、底栏点赞态与显隐（数据落地/主题/偏好变化时调用）。
  private func syncReadingBars() {
    guard barsInstalled else { return }
    let palette = list.palette.base
    let parent = floorPost
    contextBar.applyPalette(palette)
    if let parent {
      let floorText = displayFloor.isEmpty
        ? (parent.floor > 0 ? String(parent.floor) : "")
        : displayFloor
      let displayName = parent.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
      let author = displayName.isEmpty ? parent.authorName : displayName
      contextBar.configure(
        floor: floorText,
        authorName: author,
        summary: Self.floorSummary(parent)
      )
    }
    bottomBar.configure(
      hasAgree: parent?.isAgree ?? false,
      zanNum: parent?.agreeNum ?? 0,
      canUseFloor: parent != nil,
      palette: palette
    )
    updateBottomBarVisibility()
    updateContextBarVisibility(force: true)
  }

  /// 底部工具栏：列表可见 + 偏好开启 + 有父楼才显示（骨架/状态页/无父楼时不压内容）。
  private func updateBottomBarVisibility() {
    guard barsInstalled else { return }
    let shouldShow = showShortcut && parentModel != nil && !list.isHidden
    guard bottomBar.isHidden == shouldShow else { return }
    bottomBar.isHidden = !shouldShow
    bottomBar.isUserInteractionEnabled = shouldShow
    bottomBar.accessibilityElementsHidden = !shouldShow
    if shouldShow {
      view.bringSubviewToFront(bottomBar)
      view.bringSubviewToFront(pill)
    }
  }

  /// 父楼完整滚出后显示吸顶上下文条；带 8pt 回滞避免在临界点抖动。滚动热路径只做
  /// 标量比较，目标状态变化时才起一次轻量 alpha + 位移过渡。
  private func updateContextBarVisibility(force: Bool = false) {
    guard barsInstalled, isViewLoaded else { return }
    let parentHeight = parentModel?.measuredHeight ?? 0
    let canShow = parentModel != nil && parentHeight > 0 && !list.isHidden
    let scrollView = list.collectionView
    let distance = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
    let target: Bool
    if canShow {
      target = contextBarShown
        ? distance >= parentHeight - 8
        : distance >= parentHeight
    } else {
      target = false
    }
    if !force, target == contextBarShown { return }
    setContextBarVisible(target, animated: true)
  }

  private func setContextBarVisible(_ visible: Bool, animated: Bool) {
    guard barsInstalled else { return }
    if contextBarShown == visible, contextBar.isHidden == !visible { return }
    contextBarShown = visible
    parentRow.accessibilityElementsHidden = visible
    refreshMediaVisibility()
    let reduceMotion = TiebaReduceMotion.isEnabled
    let apply = {
      self.contextBar.alpha = visible ? 1 : 0
      self.contextBar.transform = visible
        ? .identity
        : CGAffineTransform(translationX: 0, y: -6)
    }
    if visible {
      contextBar.isHidden = false
      contextBar.isUserInteractionEnabled = true
      contextBar.isAccessibilityElement = true
      contextBar.accessibilityElementsHidden = false
    } else {
      contextBar.isUserInteractionEnabled = false
      contextBar.isAccessibilityElement = false
      contextBar.accessibilityElementsHidden = true
    }
    if animated, !reduceMotion {
      UIView.animate(
        withDuration: TiebaAnimationDuration.tapFeedback,
        delay: 0,
        options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
        animations: apply
      ) { [weak self] _ in
        guard let self, self.contextBarShown == false else { return }
        self.contextBar.isHidden = true
        self.contextBar.transform = CGAffineTransform(translationX: 0, y: -6)
      }
    } else {
      apply()
      contextBar.isHidden = !visible
    }
  }

  @objc private func handleContextBarTap() {
    TiebaSceneHaptics.fire("press")
    // 点吸顶条回到父楼（列表顶部），与「长按/回顶」同一滚动路径。
    scrollListToTop(animated: !TiebaReduceMotion.isEnabled)
  }

  private func handleBottomBarAgree() {
    guard let post = floorPost else { return }
    toggleAgree(post, objType: 1)
    syncReadingBars()
  }

  private func copyParentLink() {
    TiebaSceneHaptics.fire("press")
    let postId = floorPost?.id ?? ""
    TiebaClipboard.setString(threadURL(postId: postId))
    TiebaSceneHaptics.fire("action-success")
    pill.showResult(success: true, text: "已复制")
  }

  /// 父楼摘要落地（列表滚动头内容）：`nil` = 没有父楼（头高 0）。
  /// `fingerprint` 由调用方传入已算好的内容摘要，避免每次落地都重算父楼整段正文。
  private func applyParentContext(
    model: TiebaPostRowModel?,
    invalidateHeader: Bool = true,
    fingerprint: String? = nil
  ) {
    parentModel = model
    parentRowIdentity = model.map {
      TiebaPostRowIdentity.make(
        $0.post, fingerprint: fingerprint ?? TiebaPostRowFingerprint.make($0.post)
      )
    }
    // E6 计数条：条数优先取服务端的楼中楼总数，首包未回时退回已加载条数。
    let total = model.map { $0.post.subPostNum > 0 ? $0.post.subPostNum : subPosts.count } ?? 0
    // 有父楼但可见子回复全被屏蔽词/屏蔽用户过滤掉时，也必须展示空态（与 effective rows 同口径）。
    parentHeaderView.configure(
      model: model,
      totalCount: total,
      showsEmpty: model != nil && rowPosts.isEmpty
    )
    if invalidateHeader { list.invalidateHeaderHeightPreservingAnchor() }
    syncReadingBars()
  }

  /// E6：父楼正文默认 5 行（Plan 负责截断），点「展开全文」原地展开 ——
  /// 不重新请求、不重建列表，只把父楼模型换成 `contextExpanded` 版本并重算滚动头高度。
  private func expandParentContext() {
    guard let model = parentModel else { return }
    parentContextExpanded.toggle()
    let expanded = model.withContextExpanded(parentContextExpanded)
    parentModel = expanded
    refreshMediaVisibility()
    let total = expanded.post.subPostNum > 0 ? expanded.post.subPostNum : subPosts.count
    parentHeaderView.configure(model: expanded, totalCount: total, showsEmpty: rowPosts.isEmpty)
    list.invalidateHeaderHeightPreservingAnchor()
    updateContextBarVisibility(force: true)
    applyInsets()
    view.setNeedsLayout()
  }

  /// 有父楼但没有楼中楼：父楼滚动头里展示空态（仍随列表自然滚动，不固定悬浮）。
  private func showEmptyConversation() {
    if let parentModel {
      let total = parentModel.post.subPostNum > 0 ? parentModel.post.subPostNum : subPosts.count
      parentHeaderView.configure(model: parentModel, totalCount: total, showsEmpty: true)
      list.invalidateHeaderHeightPreservingAnchor()
    }
    commitPresentation(listVisible: true, stateVisible: false, skeletonVisible: false)
    syncContentScrollView()
    applyChromeVisibility()
  }

  override func applyPalette() {
    super.applyPalette()
    // 分组页面底 + 透明列表：父楼滚动头与「全部回复」条内部底色透明，由页面底承托。
    parentHeaderView.applyPalette(list.palette)
    // 空态刷新键是配置值，主题切换后要重建配置才会换 tint。
    parentHeaderView.emptyView.configuration = makeEmptyConfiguration()
    syncReadingBars()
  }

  /// 空态配置（含跟随主题 tint 的刷新键）：装配与换主题两处共用，色值不漂移。
  private func makeEmptyConfiguration() -> UIContentUnavailableConfiguration {
    var empty = UIContentUnavailableConfiguration.empty()
    empty.image = UIImage(systemName: "bubble.left.and.bubble.right")
    empty.text = "还没有人回复这一楼"
    empty.secondaryText = emptySecondaryText
    var retry = UIButton.Configuration.filled()
    retry.title = "刷新"
    // E6：空态刷新键跟随主题 tint，前景用主题 onTint（对比度随主题保证）。
    retry.baseBackgroundColor = TiebaChromeTheme.current.tint
    retry.baseForegroundColor = TiebaChromeTheme.current.onTint
    empty.button = retry
    empty.buttonProperties.primaryAction = UIAction { [weak self] _ in
      TiebaSceneHaptics.fire("press")
      self?.reload()
    }
    return empty
  }

  // MARK: - 生命周期

  override func viewDidLoad() {
    super.viewDidLoad()
    showShortcut = TiebaPreferenceSnapshot.bool("showShortcutInThread", default: true)
    applyPalette()
    installSharedSubviews()
    configureSharedList()
    installParentContext()
    // 吸顶上下文条/底部阅读工具栏（在列表与状态层之上、toast 之下）。
    installSubpostsChrome()
    // conversation 行自带克制 hairline；关闭 list 的卡片档行距缝隙，避免双分隔。
    list.separatorHeight = 0
    reload()
  }

  /// 偏好实时刷新：底栏显隐跟随 showShortcutInThread（与帖子页同一偏好）。
  override func refreshPreferences() {
    showShortcut = TiebaPreferenceSnapshot.bool("showShortcutInThread", default: true)
  }

  /// 状态/骨架/列表切换后同步底栏与上下文条（基类 applyChromeVisibility 钩子）。
  override func applyChromeVisibility() {
    updateBottomBarVisibility()
    updateContextBarVisibility(force: true)
  }

  override func handleSharedScroll(_ scrollView: UIScrollView) {
    updateContextBarVisibility()
  }

  /// 程序化回顶（切排序/翻页/点吸顶条）：didScroll 被掐掉时同步收起上下文条。
  override func scrollListToTop(animated: Bool) {
    super.scrollListToTop(animated: animated)
    setContextBarVisible(false, animated: animated)
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    TiebaPerformanceCenter.shared.setScene(.reading, owner: self, visible: false)
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    TiebaPerformanceCenter.shared.setScene(.reading, owner: self, visible: true)
    // 转场期间挂起的主题刷新在这里落地：此时 push/pop 动画已结束，刷新不会闪转场帧。
    flushPendingThemeRepublishIfNeeded()
  }

  /// 主题变化：重刷页面/列表/父楼滚动头色板；转场或离屏期间只记账，等 viewDidAppear 落地。
  func screenThemeDidChange() {
    applyPalette()
    let transitioning =
      view.window == nil
      || navigationController?.transitionCoordinator?.isAnimated == true
      || transitionCoordinator?.isAnimated == true
    guard !transitioning else {
      pendingThemeRepublish = true
      return
    }
    pendingThemeRepublish = false
    republishForTheme()
  }

  private func flushPendingThemeRepublishIfNeeded() {
    guard pendingThemeRepublish else { return }
    pendingThemeRepublish = false
    republishForTheme()
  }

  private func republishForTheme() {
    guard isViewLoaded else { return }
    parentHeaderView.applyPalette(list.palette)
    parentHeaderView.emptyView.configuration = makeEmptyConfiguration()
    guard floorPost != nil || !subPosts.isEmpty else { return }
    // 行模型的色板是发布期烘进模型的：清复用备忘并换页键重测，避免旧色板残留。
    discardReuseMemoForAppearance()
    publish(fresh: true)
  }

  // MARK: - 数据

  override func reload() {
    guard !isLoading else {
      isUserRefresh = false
      list.endRefreshing()
      return
    }
    guard !threadId.isEmpty, !postId.isEmpty else {
      isUserRefresh = false
      list.endRefreshing()
      showState(.unavailable("缺少帖子或楼层 ID"))
      return
    }
    isLoading = true
    loadGeneration += 1
    let generation = loadGeneration
    if rowPosts.isEmpty, parentModel == nil {
      showState(.loading)
    }
    let threadId = self.threadId
    let postId = self.postId
    let forumId = self.forumId
    let isUserRefresh = self.isUserRefresh
    cancelLoadTasks()
    reloadTask = TiebaLoadTrace.run("subposts", owner: self) { [weak self] in
      defer {
        if let self, generation == self.loadGeneration {
          self.isLoading = false
          self.isUserRefresh = false
          self.list.endRefreshing()
        }
      }
      do {
        let page = try await TiebaThreadAPI.floor(
          threadId: threadId,
          postId: postId,
          forumId: forumId,
          page: 1
        )
        guard !Task.isCancelled, let self, generation == self.loadGeneration else { return }
        self.apply(page, replacing: true, generation: generation)
        if generation == self.loadGeneration, isUserRefresh {
          TiebaSceneHaptics.fire("toggle")
          UIAccessibility.post(notification: .announcement, argument: "刷新完成")
        }
      } catch {
        TiebaLoadTrace.current?.finish(Task.isCancelled ? "cancelled" : "failure")
        guard !Task.isCancelled, let self, generation == self.loadGeneration else { return }
        let message = TiebaErrorCopy.message(for: error)
        if TiebaErrorAvailability.isPermanent(error) {
          self.showState(.unavailable(message))
          return
        }
        if self.rowPosts.isEmpty, self.parentModel == nil {
          self.showState(.error(message))
        } else {
          if self.rowPosts.isEmpty {
            self.showEmptyConversation()
          }
          self.pill.showResult(
            success: false,
            text: message
          )
        }
      }
    }
  }

  override func loadMore() {
    guard hasMore, !isLoading, !isLoadingMore, currentPage > 0 else { return }
    isLoadingMore = true
    list.footerState = .loading
    let generation = loadGeneration
    let threadId = self.threadId
    let postId = self.postId
    let forumId = self.forumId
    let targetPage = currentPage + 1
    loadMoreTask?.cancel()
    loadMoreTask = TiebaLoadTrace.run("subposts.more", owner: self) { [weak self] in
      var didFail = false
      defer {
        if let self, generation == self.loadGeneration {
          // 成功保持 isLoadingMore 到后台测量真正 land（publish land 收口）；失败显示 .retry。
          if didFail {
            self.isLoadingMore = false
            self.loadMoreAwaitingLand = false
            self.list.footerState = .retry
          }
        }
      }
      do {
        let page = try await TiebaThreadAPI.floor(
          threadId: threadId,
          postId: postId,
          forumId: forumId,
          page: targetPage
        )
        guard !Task.isCancelled, let self, generation == self.loadGeneration else { return }
        self.loadMoreAwaitingLand = true
        self.apply(page, replacing: false, generation: generation)
      } catch {
        TiebaLoadTrace.current?.finish(Task.isCancelled ? "cancelled" : "failure")
        guard !Task.isCancelled, let self, generation == self.loadGeneration else { return }
        didFail = true
        self.pill.showResult(
          success: false,
          text: TiebaErrorCopy.message(for: error)
        )
      }
    }
  }

  private func dedupedSubPosts(_ posts: [TiebaThreadPost]) -> [TiebaThreadPost] {
    var seen = Set([postId])
    if let id = floorPost?.id, !id.isEmpty { seen.insert(id) }
    return posts.filter { post in
      post.id.isEmpty || seen.insert(post.id).inserted
    }
  }

  private static let maxPosts = 400

  private func apply(_ page: TiebaThreadFloorPage, replacing: Bool, generation: Int) {
    guard generation == loadGeneration else { return }
    var trimmed = false
    /// 400 条窗口裁剪后按内容身份恢复阅读位置（旧位置下标会左移）。
    var trimAnchor: TiebaListContentAnchor?
    if replacing {
      // 整页替换（刷新/首次/换页）：内容可能已变，清掉旧摘要，由后台按新内容重算。
      lastPublishedFingerprints = [:]
      parentFingerprint = nil
      floorPost = page.floorPost
      subPosts = dedupedSubPosts(page.subPosts)
      if displayFloor.isEmpty, let floor = page.floorPost?.floor, floor > 0 {
        displayFloor = String(floor)
        if let host = parent as? TiebaRouteHostViewController { host.syncNativeScreenChrome() }
      }
    } else {
      // 服务端每页会回吐楼层本体：仅在本页缺父楼时补上（跨页与页内都按 id 去重回复）。
      if floorPost == nil { floorPost = page.floorPost }
      var seen = Set(subPosts.map(\.id))
      let fresh = dedupedSubPosts(page.subPosts).filter { post in
        post.id.isEmpty || seen.insert(post.id).inserted
      }
      subPosts.append(contentsOf: fresh)
      // 长楼中楼保留上限与帖子页一致，避免连续翻页无限累积行/模型。
      if subPosts.count > Self.maxPosts {
        trimAnchor = list.captureContentScrollAnchor()
        subPosts = Array(subPosts.suffix(Self.maxPosts))
        // 裁尾丢头会整体前移行下标（行身份含位置），必须按整页替换重测。
        trimmed = true
      }
    }
    currentPage = page.current
    hasMore = page.hasMore
    // 翻页空页直接收口 hasMore，防触底无限请求。
    if !replacing, page.subPosts.isEmpty {
      hasMore = false
    }
    // 父楼是滚动头：没有父楼才走整页空态；有父楼但没有楼中楼时在滚动头内展示空态，
    // 父楼摘要不能消失。
    if floorPost == nil, subPosts.isEmpty {
      applyParentContext(model: nil)
      showState(.empty)
      return
    }
    // 翻页先保持 .loading，待后台测量落地后再切 footer 终态。
    if replacing {
      list.footerState = subPosts.isEmpty ? .hidden : (hasMore ? .more : .none)
    }
    // 只有整页替换才换页键；loadMore 同页键追加，避免重绑可见子回复。
    publish(fresh: replacing || trimmed, anchor: trimAnchor)
  }

  /// 外观/字号/网格开关变化后重推之前：父楼模型单独挂在列表之外，它的重建判据
  /// 只有宽度与帖子 id，看不见这些偏好 —— 不清掉就会拿旧几何顶回去。
  override func discardReuseMemoForAppearance() {
    parentModel = nil
    lastPublishedModels = []
    // 内容指纹缓存不随外观/字号失效（仅在内容替换/单行 patch 时失效）。
    lastPublishedPostIds = []
    lastPublishedWidth = 0
  }

  override func sessionDidChange() {
    // 子回复/父楼模型带 canDelete/账号态与当前色板：换号后清空内容并丢复用，
    // 由 reload 按新账号重新拉取（旧账号响应按代际丢弃）。
    discardReuseMemoForAppearance()
    parentContextExpanded = false
    floorPost = nil
    subPosts = []
    rowPosts = []
    rowIdentities = []
    rowIndexById = [:]
    lastPublishedFingerprints = [:]
    lastPublishedIdentityCache = [:]
    parentFingerprint = nil
    currentPage = 1
    hasMore = false
    parentRowIdentity = nil
    parentHeaderView.configure(model: nil, totalCount: 0, showsEmpty: false)
    list.invalidateHeaderHeightPreservingAnchor()
    super.sessionDidChange()
  }

  override var driverKeyPrefix: String { "subposts-\(threadId)-\(postId)" }

  private struct PreparedSubpostsPage: Sendable {
    let models: [TiebaPostRowModel]
    let posts: [TiebaThreadPost]
    let postIds: [String]
    let parent: TiebaPostRowModel?
    let parentFingerprint: String?
    let identities: [TiebaRowDiff.Entry.Identity]
    let fingerprints: [String: String]
    let identityCache: [String: TiebaPostIdentityCacheEntry]
    let indexById: [String: Int]
  }

  /// 行模型构建：父楼模型单独挂在固定上下文宿主上，主列表只承载子回复。
  ///
  /// 页键 / 宽度闸门 / 发布序号 / 回主守卫归 `TiebaRowPageDriver.publishPrepared`。
  override func publish(fresh: Bool, anchor: TiebaListContentAnchor? = nil) {
    let source = subPosts
    // 纯追加判据同帖子页：新行以已发布行为前缀（只比 id），复用上一次已缓存的 id 列表
    // 不再每次发布 map 整页；完整模型/指纹计算在后台 prepare 里做。
    let previousPostIds = lastPublishedPostIds
    let previousIds = previousPostIds
    let appendOnly =
      !previousIds.isEmpty
      && source.count >= previousIds.count
      && zip(source, previousIds).allSatisfy { $0.id == $1 }
    let parentPost = floorPost
    let authorId = threadAuthorId
    let forum = forumName
    let preferences = TiebaPostPreferences.load(displayScale: view.traitCollection.displayScale)
    let viewportHeight = view.safeAreaLayoutGuide.layoutFrame.height.rounded(.down)
    let blockFilter = TiebaPostBlockFilter.load()
    let palette = list.palette.base
    let accountUid = TiebaBackgroundSnapshot.shared.uid
    let hideBlocked = TiebaPreferenceSnapshot.bool("hideBlockedContent", default: false)
    let shouldStickToTop = list.isHidden || list.isAtTop
    let existingParent = parentModel
    let previousParentFingerprint = parentFingerprint
    let previousModels = lastPublishedModels
    let previousFingerprints = lastPublishedFingerprints
    let previousIdentityCache = lastPublishedIdentityCache
    let identityContext = TiebaPostRowFingerprint.identityContext
    let previousWidth = lastPublishedWidth
    // E6：父楼展开态是用户选择，跨「宽度/主题重建」保留（重建判据只看 id/宽度/内容）。
    let contextExpanded = parentContextExpanded
    let revision = postRevision
    let restoreAnchor = anchorRestorer(anchor)
    let epoch = sessionEpoch
    let prepare: @Sendable (String, CGFloat) -> PreparedSubpostsPage? = { key, width in
      guard !Task.isCancelled else { return nil }
      let parentKey = "\(key)-parent"
      let previousById = Dictionary(
        previousModels.map { ($0.post.id, $0) },
        uniquingKeysWith: { first, _ in first }
      )
      // 父楼摘要缓存：仅首次/内容变更（整页替换、patch、单行落地）后重算；
      // 追加分页与外观/宽度重推沿用上一次摘要，不再每页重算父楼整段正文。
      let newParentFingerprint: String?
      if let parentPost {
        if let previousParentFingerprint,
          existingParent == nil || existingParent?.post.id == parentPost.id
        {
          newParentFingerprint = previousParentFingerprint
        } else {
          newParentFingerprint = TiebaPostRowFingerprint.make(parentPost)
        }
      } else {
        newParentFingerprint = nil
      }
      let rebuildParent: Bool = {
        guard let parentPost, let existingParent else { return true }
        return existingParent.post.id != parentPost.id
          || existingParent.containerWidth != width
          || existingParent.viewportHeight != viewportHeight
          || existingParent.contextExpanded != contextExpanded
          || newParentFingerprint != previousParentFingerprint
      }()
      var models: [TiebaPostRowModel] = []
      var kept: [TiebaThreadPost] = []
      var keptIds: [String] = []
      var identities: [TiebaRowDiff.Entry.Identity] = []
      var fingerprints: [String: String] = [:]
      var identityCache: [String: TiebaPostIdentityCacheEntry] = [:]
      var indexById: [String: Int] = [:]
      for post in source {
        if Task.isCancelled { return nil }
        if hideBlocked {
          if blockFilter.users.isEmpty == false,
            blockFilter.isUserBlocked(uid: post.authorId, name: post.authorName)
          { continue }
          // U+FE0F 变体选择符可插进关键词中间绕过屏蔽词，与行内文本过滤同口径先剥掉。
          if blockFilter.isEmpty == false,
            blockFilter.isContentBlocked(post.plainText.strippedEmoji)
          { continue }
        }
        // 已发布且未改写/替换的行复用上次摘要；追加分页只对新尾部帖子计算。
        // 空 id 的子楼不进 id 键缓存，避免重复占位数据互串摘要/模型。
        let cacheable = !post.id.isEmpty
        let previousFingerprint = cacheable ? previousFingerprints[post.id] : nil
        let fingerprint = previousFingerprint ?? TiebaPostRowFingerprint.make(post)
        if cacheable { fingerprints[post.id] = fingerprint }
        let identity: TiebaRowDiff.Entry.Identity
        if cacheable,
          let cached = previousIdentityCache[post.id],
          cached.fingerprint == fingerprint, cached.context == identityContext
        {
          identity = cached.identity
        } else {
          identity = TiebaPostRowIdentity.make(post, fingerprint: fingerprint)
        }
        if cacheable {
          identityCache[post.id] = TiebaPostIdentityCacheEntry(
            fingerprint: fingerprint, context: identityContext, identity: identity
          )
        }
        let canDelete = accountUid.isEmpty == false && post.authorId == accountUid
        // 未变行复用上一份模型（富文本/plan/测量全部继承，零重装配）；宽度、账号态、
        // 帖子作者上下文任一变化即重建。
        if cacheable, width == previousWidth,
           let prev = previousById[post.id],
           previousFingerprint == fingerprint,
           prev.canDelete == canDelete,
           prev.viewportHeight == viewportHeight,
           prev.threadAuthorId == authorId,
           prev.forumName == forum,
           prev.compactReply,
           prev.isMain == false
        {
          models.append(prev)
          kept.append(post)
          keptIds.append(post.id)
          identities.append(identity)
          indexById[post.id] = models.count - 1
          continue
        }
        models.append(TiebaPostRowModel(
          pageKey: key,
          index: models.count,
          post: post,
          isMain: false,
          canDelete: canDelete,
          threadAuthorId: authorId,
          toolbar: nil,
          preferences: preferences,
          blockFilter: blockFilter,
          palette: palette,
          forumName: forum,
          containerWidth: width,
          viewportHeight: viewportHeight,
          compactReply: true
        ))
        kept.append(post)
        keptIds.append(post.id)
        identities.append(identity)
        indexById[post.id] = models.count - 1
      }
      if Task.isCancelled { return nil }
      let parent: TiebaPostRowModel?
      if let parentPost {
        if rebuildParent {
          parent = TiebaPostRowModel(
            pageKey: parentKey,
            index: 0,
            post: parentPost,
            isMain: true,
            canDelete: false,
            threadAuthorId: authorId,
            toolbar: nil,
            preferences: preferences,
            blockFilter: blockFilter,
            palette: palette,
            forumName: forum,
            containerWidth: width,
            viewportHeight: viewportHeight,
            title: "",
            // E6：父楼正文默认 5 行；用户点过「展开全文」后重建也保持展开。
            contextExpanded: contextExpanded
          )
        } else {
          parent = existingParent
        }
      } else {
        parent = nil
      }
      if Task.isCancelled { return nil }
      return PreparedSubpostsPage(
        models: models,
        posts: kept,
        postIds: keptIds,
        parent: parent,
        parentFingerprint: newParentFingerprint,
        identities: identities,
        fingerprints: fingerprints,
        identityCache: identityCache,
        indexById: indexById
      )
    }
    let land: @MainActor (String, PreparedSubpostsPage) -> Void = { [weak self] key, box in
      guard let self, self.sessionEpoch == epoch else { return }
      guard revision == self.postRevision else {
        self.publish(fresh: false, anchor: self.list.captureContentScrollAnchor())
        return
      }
      guard identityContext == TiebaPostRowFingerprint.identityContext else {
        self.discardReuseMemoForAppearance()
        self.publish(fresh: false, anchor: self.list.captureContentScrollAnchor())
        return
      }
      let oldParent = self.parentModel
      let wasShowingEmpty = oldParent != nil && self.rowPosts.isEmpty
      self.rowPosts = box.posts
      self.rowIdentities = box.identities
      self.rowIndexById = box.indexById
      self.lastPublishedModels = box.models
      self.lastPublishedFingerprints = box.fingerprints
      self.lastPublishedIdentityCache = box.identityCache
      self.parentFingerprint = box.parentFingerprint
      self.lastPublishedWidth = self.driver.publishedWidth
      self.lastPublishedPostIds = box.postIds
      // 后台准备期间用户点了「展开全文」：不能让迟到的折起模型把父楼折回去。
      let landedParent: TiebaPostRowModel? = {
        if let parent = box.parent, parent.contextExpanded != self.parentContextExpanded {
          return parent.withContextExpanded(self.parentContextExpanded)
        }
        return box.parent
      }()
      let nowShowingEmpty = landedParent != nil && box.posts.isEmpty
      let headerNeedsInvalidate = oldParent !== landedParent || wasShowingEmpty != nowShowingEmpty
      self.applyParentContext(
        model: landedParent, invalidateHeader: false, fingerprint: box.parentFingerprint
      )
      TiebaPostRowMetrics.shared.prepare(pageKey: key, models: box.models)
      TiebaKindRowPages.shared.publish(
        pageKey: key,
        kinds: Array(repeating: .post, count: box.models.count)
      )
      self.list.setPage(pageKey: key, identities: box.identities)
      restoreAnchor()
      if self.loadMoreAwaitingLand {
        self.loadMoreAwaitingLand = false
        self.isLoadingMore = false
        self.list.footerState = box.models.isEmpty ? .hidden : (self.hasMore ? .more : .none)
      } else if box.models.isEmpty {
        self.list.footerState = .hidden
      } else if self.list.footerState == .loading {
        self.list.footerState = self.hasMore ? .more : .none
      }
      if headerNeedsInvalidate {
        self.list.invalidateHeaderHeightPreservingAnchor()
      }
      self.showList()
      self.applyInsets()
      // 异步落地时重新检查：用户期间若开始拖动/已滚走，不要强行把列表拽回顶部。
      if shouldStickToTop, !self.list.isTouchInteractionActive,
         self.list.isHidden || self.list.isAtTop {
        self.scrollListToTop(animated: false)
      }
      self.view.setNeedsLayout()
      self.refreshMediaVisibility()
    }
    driver.publishPostRows(fresh: fresh, appendOnly: appendOnly, prepare: prepare, land: land)
  }

  // MARK: - 列表事件

  override func handlePostEvent(_ index: Int, _ event: TiebaPostRowEvent) {
    guard rowPosts.indices.contains(index) else { return }
    let post = rowPosts[index]
    switch event {
    case .avatar:
      guard post.authorId.isEmpty == false else { return }
      TiebaNavigator.shared.navigate(.user(uid: post.authorId))
    case .agree:
      toggleAgree(post, objType: 2)
    case .replyDraft:
      TiebaLocalDraftEditor.open(from: self, thread: threadId, post: post)
    case .copyContent:
      copyContent(post)
    case .copyTitle:
      copyTitle()
    case .share:
      share(post: post)
    case .copyLink:
      TiebaClipboard.setString(threadURL(postId: post.id))
      TiebaSceneHaptics.fire("action-success")
      pill.showResult(success: true, text: "已复制")
    case .delete:
      // 只读客户端：保留事件兼容，无写动作。
      break
    case .subPosts:
      break
    case .image(let mediaIndex, let rect):
      openImageBrowser(post: post, index: mediaIndex, rect: rect)
    case .link(let url):
      TiebaLinkOpener.open(url)
    case .user(let uid):
      guard uid.isEmpty == false else { return }
      TiebaNavigator.shared.navigate(.user(uid: uid))
    case .toggleSeeLz, .selectSort:
      break
    }
  }

  /// 固定父楼摘要是独立的阅读上下文，事件仍走同一组语义闭包。
  private func handleParentContextEvent(_ event: TiebaPostRowEvent) {
    guard let post = floorPost else { return }
    switch event {
    case .avatar:
      guard post.authorId.isEmpty == false else { return }
      TiebaNavigator.shared.navigate(.user(uid: post.authorId))
    case .user(let uid):
      guard uid.isEmpty == false else { return }
      TiebaNavigator.shared.navigate(.user(uid: uid))
    case .agree:
      toggleAgree(post, objType: 1)
    case .replyDraft:
      TiebaLocalDraftEditor.open(from: self, thread: threadId, post: post)
    case .copyContent:
      copyContent(post)
    case .copyTitle:
      copyTitle()
    case .share:
      share(post: post)
    case .copyLink:
      TiebaClipboard.setString(threadURL(postId: post.id))
      TiebaSceneHaptics.fire("action-success")
      pill.showResult(success: true, text: "已复制")
    case .image(let mediaIndex, let rect):
      openParentImageBrowser(index: mediaIndex, rect: rect)
    case .link(let url):
      TiebaLinkOpener.open(url)
    case .delete, .subPosts, .toggleSeeLz, .selectSort:
      break
    }
  }

  private func copyContent(_ post: TiebaThreadPost) {
    TiebaClipboard.setString(TiebaPostRowText.orderedText(post, filter: .load()))
    TiebaSceneHaptics.fire("action-success")
    pill.showResult(success: true, text: "已复制")
  }

  /// 本页没有标题块（父楼是 context 角色、不画标题），标题取自进页时带的 threadTitle。
  private func copyTitle() {
    let title = threadTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard title.isEmpty == false else { return }
    TiebaClipboard.setString(title)
    TiebaSceneHaptics.fire("action-success")
    pill.showResult(success: true, text: "已复制标题")
  }

  // MARK: - 动作

  /// 单行重发（点赞用）：只重建这一行的模型并替换页内那一条，**不整页 publish**。
  /// 改前点赞走 publish(fresh: false)：整页行会被重新测量一遍（几十行 TextKit），
  /// 而这次改动只有红心与计数两个字段。与帖子页 republishRow 同一通道。
  private func republishChildRow(postId: String) {
    guard let visibleIndex = rowIndexById[postId] ?? rowPosts.firstIndex(where: { $0.id == postId }),
      let current = TiebaPostRowMetrics.shared.row(pageKey: pageKey, index: visibleIndex),
      let updated = subPosts.first(where: { $0.id == postId })
    else { return }
    if rowIndexById[postId] == nil { rowIndexById[postId] = visibleIndex }
    let fingerprint = TiebaPostRowFingerprint.make(updated)
    let identity = TiebaPostRowIdentity.make(updated, fingerprint: fingerprint)
    rowPosts[visibleIndex] = updated
    if rowIdentities.indices.contains(visibleIndex) {
      rowIdentities[visibleIndex] = identity
    }
    let key = pageKey
    let epoch = sessionEpoch
    Task { @MainActor [weak self] in
      let model = await Task.detached(priority: .userInitiated) {
        TiebaPostRowModel(replacing: current, post: updated)
      }.value
      guard !Task.isCancelled, let self, self.sessionEpoch == epoch,
            self.pageKey == key,
            self.rowPosts.indices.contains(visibleIndex),
            self.rowPosts[visibleIndex].id == postId,
            self.rowIdentities.indices.contains(visibleIndex),
            self.rowIdentities[visibleIndex] == identity,
            TiebaPostRowMetrics.shared.row(pageKey: key, index: visibleIndex) === current
      else { return }
      TiebaPostRowMetrics.shared.replace(pageKey: key, index: visibleIndex, model: model)
      // 与帖子页同口径：只有上一轮发布槽位仍是出发时的模型才回写摘要/模型缓存，
      // 避免并发落地的换主题/换宽整页重推被旧输入模型覆盖。
      if self.lastPublishedModels.indices.contains(visibleIndex),
        self.lastPublishedModels[visibleIndex] === current
      {
        self.lastPublishedModels[visibleIndex] = model
        self.lastPublishedFingerprints[postId] = fingerprint
        self.lastPublishedIdentityCache[postId] = TiebaPostIdentityCacheEntry(
          fingerprint: fingerprint,
          context: TiebaPostRowFingerprint.identityContext,
          identity: identity
        )
      }
      self.list.reconfigureRow(pageKey: key, index: visibleIndex, identity: identity)
    }
  }

  private func republishParentRow() {
    guard let current = parentModel, let updated = floorPost else { return }
    let fingerprint = TiebaPostRowFingerprint.make(updated)
    let identity = TiebaPostRowIdentity.make(updated, fingerprint: fingerprint)
    parentRowIdentity = identity
    let key = pageKey
    let epoch = sessionEpoch
    Task { @MainActor [weak self] in
      let model = await Task.detached(priority: .userInitiated) {
        TiebaPostRowModel(replacing: current, post: updated)
      }.value
      guard !Task.isCancelled, let self, self.sessionEpoch == epoch,
            self.pageKey == key,
            self.floorPost?.id == updated.id,
            self.parentModel === current,
            self.parentRowIdentity == identity else { return }
      self.parentFingerprint = fingerprint
      self.applyParentContext(model: model, fingerprint: fingerprint)
      self.applyInsets()
      self.view.setNeedsLayout()
    }
  }

  private func refreshRow(postId: String) {
    if floorPost?.id == postId {
      republishParentRow()
    } else {
      republishChildRow(postId: postId)
    }
  }

  private func currentPost(id: String) -> TiebaThreadPost? {
    if let child = subPosts.first(where: { $0.id == id }) { return child }
    if let parent = floorPost, parent.id == id { return parent }
    return nil
  }

  /// 点赞：乐观翻转 + 失败回滚。父楼与子回复共用网络路径，但分别刷新固定摘要
  /// 与 conversation 行，避免父楼重建时连带重绑整页子回复。
  private func toggleAgree(_ post: TiebaThreadPost, objType: Int) {
    guard !post.id.isEmpty, let post = currentPost(id: post.id),
          requireLogin(), runOnce("agree:\(post.id)") else { return }
    let next = post.isAgree == false
    patchPost(post.id) {
      $0.isAgree = next
      $0.agreeNum = max(0, $0.agreeNum + (next ? 1 : -1))
    }
    refreshRow(postId: post.id)
    let targetThreadId = threadId
    let targetPostId = post.id
    let epoch = sessionEpoch
    Task { @MainActor [weak self] in
      defer { self?.finishOnce("agree:\(targetPostId)", epoch: epoch) }
      do {
        try await TiebaThreadActionAPI.setAgree(
          threadId: targetThreadId,
          postId: targetPostId,
          agree: next,
          objType: objType
        )
        guard !Task.isCancelled, let self, self.sessionEpoch == epoch else { return }
        if self.viewIfLoaded?.window != nil { TiebaSceneHaptics.fire("like") }
      } catch {
        guard !Task.isCancelled, let self, self.sessionEpoch == epoch else { return }
        if let current = self.currentPost(id: targetPostId), current.isAgree == next {
          self.patchPost(targetPostId) {
            $0.isAgree = post.isAgree
            $0.agreeNum = max(0, post.agreeNum)
          }
          self.refreshRow(postId: targetPostId)
        }
        guard self.viewIfLoaded?.window != nil else { return }
        self.pill.showResult(success: false, text: "点赞失败，请稍后重试")
      }
    }
  }

  private func patchPost(_ postId: String, _ patch: (inout TiebaThreadPost) -> Void) {
    postRevision &+= 1
    lastPublishedFingerprints[postId] = nil
    lastPublishedIdentityCache[postId] = nil
    if let index = subPosts.firstIndex(where: { $0.id == postId }) {
      patch(&subPosts[index])
    } else if var parent = floorPost, parent.id == postId {
      patch(&parent)
      floorPost = parent
      parentFingerprint = nil
    }
  }

  private func share(post: TiebaThreadPost) {
    TiebaSceneHaptics.fire("press")
    let url = threadURL(postId: post.id)
    // 分享文案 = 标题 + 吧名 + 链接（与帖子页同一口径）。
    var lines: [String] = []
    let title = threadTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    if title.isEmpty == false { lines.append(title) }
    let forum = forumName.trimmingCharacters(in: .whitespacesAndNewlines)
    if forum.isEmpty == false {
      let display = forum.tiebaForumDisplayName
      if display.isEmpty == false { lines.append(display) }
    }
    lines.append(url)
    TiebaShareSheet.present(text: lines.joined(separator: "\n"), from: presenterViewController)
  }

  private func threadURL(postId: String) -> String {
    let tid = threadId.trimmingCharacters(in: .whitespacesAndNewlines)
      .addingPercentEncoding(withAllowedCharacters: .tiebaThreadPathSegmentAllowed) ?? threadId
    let pid = postId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !pid.isEmpty else { return "https://tieba.baidu.com/p/\(tid)" }
    let encodedPid = pid.addingPercentEncoding(withAllowedCharacters: .tiebaURLQueryValueAllowed) ?? pid
    return "https://tieba.baidu.com/p/\(tid)?pid=\(encodedPid)"
  }

  private func openImageBrowser(post: TiebaThreadPost, index: Int, rect: CGRect) {
    presentImageBrowser(
      post: post,
      index: index,
      rect: rect,
      contextTitle: Self.floorSummary(post)
    )
  }

  /// 固定父楼不在 list 里，查看器来源几何直接问父楼行视图；退出时仍按该行现算。
  private func openParentImageBrowser(index: Int, rect: CGRect) {
    guard let post = floorPost, let model = parentModel else { return }
    // 非法 URL 条目会被丢弃 ⇒ 查看器页号 ≠ 行内图片下标；双向映射初始页与退出几何。
    var items: [TiebaPhotoItem] = []
    var indexMap: [Int: Int] = [:]
    var reverseMap: [Int] = []
    for (rawIndex, image) in model.images.enumerated() {
      guard let item = TiebaPhotoItem(image: image, preferences: model.preferences) else { continue }
      indexMap[rawIndex] = items.count
      reverseMap.append(rawIndex)
      items.append(item)
    }
    guard items.isEmpty == false else { return }
    guard let initialIndex = indexMap[index] else { return }
    let contextTitle = threadTitle.isEmpty ? Self.floorSummary(post) : threadTitle
    let pageToRaw = reverseMap
    let source: TiebaPhotoBrowser.SourceFrameProvider = { [weak self] pageIndex in
      guard let self else { return nil }
      guard pageToRaw.indices.contains(pageIndex) else { return nil }
      let rawIndex = pageToRaw[pageIndex]
      guard self.parentModel?.post.id == post.id, let local = self.parentRow.imageRect(at: rawIndex) else { return nil }
      return self.parentRow.convert(local, to: nil)
    }
    TiebaPhotoBrowser.present(
      items: items,
      initialIndex: initialIndex,
      transition: TiebaPhotoTransition(frame: rect, contextTitle: contextTitle),
      sourceImage: parentRow.image(at: index),
      sourceFrameProvider: source,
      sourceCornerRadius: TiebaPostRowLayout.imageRadius
    )
  }

  private func openThread() {
    guard !threadId.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.thread(id: threadId))
  }

  // MARK: - 顶栏

  private func openThreadBarItem() -> [UIBarButtonItem]? {
    guard !threadId.isEmpty else { return nil }
    let item = UIBarButtonItem(
      image: UIImage(systemName: "doc.text"),
      style: .plain,
      target: nil,
      action: nil
    )
    item.accessibilityLabel = "打开原帖"
    item.accessibilityHint = "返回帖子详情上下文"
    item.primaryAction = UIAction { [weak self] _ in self?.openThread() }
    item.tintColor = TiebaChromeTheme.current.navTint
    return [item]
  }
}
